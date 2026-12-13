// swiftlint:disable cyclomatic_complexity opening_brace
import Foundation
import VaultCrypto

/// 무결성 검증 단계입니다.
public enum IntegrityVerifyLevel: String, Codable, CaseIterable, Sendable {
    /// 크기만 비교합니다.
    case size
    /// 크기와, 있으면 MD5 메타데이터를 비교합니다.
    case quick
    /// 실제로 내려받아 계산한 MD5까지 비교합니다.
    case download

    public var koreanTitle: String {
        switch self {
        case .size: "크기 확인"
        case .quick: "빠른 확인"
        case .download: "다운로드 확인"
        }
    }

    public var koreanDescription: String {
        switch self {
        case .size: "파일 크기만 비교합니다."
        case .quick: "크기와 MD5 정보를 비교합니다."
        case .download: "파일을 내려받아 내용까지 비교합니다."
        }
    }
}

/// 검증 기준값입니다. 경로는 NFC로 정규화됩니다.
public struct VerifyExpectation: Codable, Equatable, Sendable {
    public var path: String
    public var size: Int64
    public var md5: String?

    public init(path: String, size: Int64, md5: String? = nil) {
        self.path = VaultNameNormalizer().normalizedName(path)
        self.size = size
        self.md5 = VerifyMD5.normalized(md5)
    }
}

/// 실제 관찰값입니다. 파일 ID 같은 불투명 식별자는 담지 않습니다.
public struct VerifyObservation: Codable, Equatable, Sendable {
    public var path: String
    public var size: Int64
    /// 메타데이터 MD5입니다.
    public var md5: String?
    /// 다운로드해 계산한 MD5입니다. download 단계에서만 채워집니다.
    public var downloadedMD5: String?
    /// 관찰 자체가 실패했을 때의 한국어 메시지입니다.
    public var errorMessage: String?

    public init(
        path: String,
        size: Int64,
        md5: String? = nil,
        downloadedMD5: String? = nil,
        errorMessage: String? = nil
    ) {
        self.path = VaultNameNormalizer().normalizedName(path)
        self.size = size
        self.md5 = VerifyMD5.normalized(md5)
        self.downloadedMD5 = VerifyMD5.normalized(downloadedMD5)
        self.errorMessage = errorMessage
    }
}

enum VerifyMD5 {
    static func normalized(_ md5: String?) -> String? {
        guard let md5 else {
            return nil
        }
        let trimmed = md5.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// 관찰값을 제공하는 어댑터 경계입니다.
///
/// Drive 조회·다운로드는 어댑터가 수행하고, 코어는 판정만 합니다.
public protocol IntegrityVerifyProviding: Sendable {
    func observations(level: IntegrityVerifyLevel) async throws -> [VerifyObservation]
}

/// 항목별 진행률을 보고할 수 있는 제공자입니다. 주로 download 단계용입니다.
public protocol IntegrityVerifyProgressReporting: IntegrityVerifyProviding {
    func observations(
        level: IntegrityVerifyLevel,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [VerifyObservation]
}

/// 항목별 판정입니다.
public enum IntegrityVerdict: String, Codable, CaseIterable, Sendable {
    case ok
    case missing
    case mismatch
    case error
    case extra

    public var koreanTitle: String {
        switch self {
        case .ok: "정상"
        case .missing: "없음"
        case .mismatch: "다름"
        case .error: "오류"
        case .extra: "예상 외 항목"
        }
    }
}

/// 항목 하나의 검증 결과입니다.
public struct VerifyItemResult: Codable, Equatable, Sendable {
    public var path: String
    public var verdict: IntegrityVerdict
    public var expectedSize: Int64?
    public var observedSize: Int64?
    public var message: String?

    public init(
        path: String,
        verdict: IntegrityVerdict,
        expectedSize: Int64? = nil,
        observedSize: Int64? = nil,
        message: String? = nil
    ) {
        self.path = VaultNameNormalizer().normalizedName(path)
        self.verdict = verdict
        self.expectedSize = expectedSize
        self.observedSize = observedSize
        self.message = message
    }
}

/// 판정별 개수입니다.
public struct VerifyCounts: Codable, Equatable, Sendable {
    public var ok: Int
    public var missing: Int
    public var mismatch: Int
    public var error: Int
    public var extra: Int

    public init(ok: Int = 0, missing: Int = 0, mismatch: Int = 0, error: Int = 0, extra: Int = 0) {
        self.ok = ok
        self.missing = missing
        self.mismatch = mismatch
        self.error = error
        self.extra = extra
    }

    public var total: Int {
        ok + missing + mismatch + error + extra
    }

    public var problemCount: Int {
        missing + mismatch + error + extra
    }
}

/// 무결성 검증 리포트입니다. 경로만 표시하고 파일 ID는 담지 않습니다.
public struct IntegrityVerifyReport: Codable, Equatable, Sendable {
    public var level: IntegrityVerifyLevel
    public var items: [VerifyItemResult]
    public var counts: VerifyCounts

    public init(level: IntegrityVerifyLevel, items: [VerifyItemResult]) {
        self.level = level
        self.items = items
        var counts = VerifyCounts()
        for item in items {
            switch item.verdict {
            case .ok:
                counts.ok += 1
            case .missing:
                counts.missing += 1
            case .mismatch:
                counts.mismatch += 1
            case .error:
                counts.error += 1
            case .extra:
                counts.extra += 1
            }
        }
        self.counts = counts
    }

    /// 모든 항목이 정상인지 여부입니다.
    public var isClean: Bool {
        counts.problemCount == 0
    }

    public var koreanSummary: String {
        if isClean {
            return "\(level.koreanTitle) 완료: \(counts.ok)개 모두 정상입니다."
        }
        var parts = ["정상 \(counts.ok)개"]
        if counts.missing > 0 {
            parts.append("없음 \(counts.missing)개")
        }
        if counts.mismatch > 0 {
            parts.append("다름 \(counts.mismatch)개")
        }
        if counts.error > 0 {
            parts.append("오류 \(counts.error)개")
        }
        if counts.extra > 0 {
            parts.append("예상 외 항목 \(counts.extra)개")
        }
        return "\(level.koreanTitle) 완료: " + parts.joined(separator: ", ")
    }

    /// 내보내기용 텍스트입니다. 경로와 판정만 포함합니다.
    public func exportText() -> String {
        var lines: [String] = [
            "CloudVault 무결성 검증 리포트",
            "단계: \(level.koreanTitle)",
            koreanSummary,
            "",
        ]
        for item in items {
            var line = "[\(item.verdict.koreanTitle)] \(item.path)"
            if let message = item.message {
                line += " — \(message)"
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

/// 무결성 검증 판정 로직입니다.
public enum IntegrityVerifier {
    /// 기준값과 관찰값을 대조해 리포트를 만듭니다.
    ///
    /// - Parameter progress: 0...1 진행률 콜백입니다. 제공자가 진행률을
    ///   보고하면 그 값을, 아니면 판정 진행률을 전달합니다.
    public static func verify(
        level: IntegrityVerifyLevel,
        expected: [VerifyExpectation],
        provider: any IntegrityVerifyProviding,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> IntegrityVerifyReport {
        try Task.checkCancellation()
        let observations: [VerifyObservation] = if let reporting = provider as? any IntegrityVerifyProgressReporting, let progress {
            try await reporting.observations(level: level, progress: progress)
        } else {
            try await provider.observations(level: level)
        }
        try Task.checkCancellation()
        return try judge(level: level, expected: expected, observations: observations, progress: progress)
    }

    /// 관찰값을 직접 넣어 판정합니다. 테스트와 오프라인 대조용입니다.
    public static func judge(
        level: IntegrityVerifyLevel,
        expected: [VerifyExpectation],
        observations: [VerifyObservation],
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> IntegrityVerifyReport {
        var observationByPath: [String: VerifyObservation] = [:]
        var duplicatePaths: Set<String> = []
        for observation in observations {
            if observationByPath[observation.path] != nil {
                duplicatePaths.insert(observation.path)
            } else {
                observationByPath[observation.path] = observation
            }
        }

        var items: [VerifyItemResult] = []
        let expectedPaths = Set(expected.map(\.path))
        let totalSteps = max(1, expected.count + observations.count)
        var processed = 0
        func reportProgress() {
            processed += 1
            progress?(min(1, Double(processed) / Double(totalSteps)))
        }

        for expectation in expected {
            try Task.checkCancellation()
            items.append(verdict(
                level: level,
                expectation: expectation,
                observation: observationByPath[expectation.path],
                isDuplicate: duplicatePaths.contains(expectation.path)
            ))
            reportProgress()
        }
        for observation in observations where !expectedPaths.contains(observation.path) {
            try Task.checkCancellation()
            if duplicatePaths.contains(observation.path),
               items.contains(where: { $0.path == observation.path && $0.verdict == .extra })
            {
                reportProgress()
                continue
            }
            items.append(VerifyItemResult(
                path: observation.path,
                verdict: .extra,
                observedSize: observation.size,
                message: "기준 목록에 없는 항목입니다."
            ))
            reportProgress()
        }
        progress?(1)
        return IntegrityVerifyReport(level: level, items: items)
    }

    private static func verdict(
        level: IntegrityVerifyLevel,
        expectation: VerifyExpectation,
        observation: VerifyObservation?,
        isDuplicate: Bool
    ) -> VerifyItemResult {
        func result(_ verdict: IntegrityVerdict, _ message: String? = nil) -> VerifyItemResult {
            VerifyItemResult(
                path: expectation.path,
                verdict: verdict,
                expectedSize: expectation.size,
                observedSize: observation?.size,
                message: message
            )
        }
        guard let observation else {
            return result(.missing, "항목을 찾을 수 없습니다.")
        }
        if isDuplicate {
            return result(.error, "같은 경로의 항목이 여러 개 관찰됐습니다.")
        }
        if let errorMessage = observation.errorMessage {
            return result(.error, errorMessage)
        }
        if observation.size != expectation.size {
            return result(.mismatch, "크기가 다릅니다.")
        }
        switch level {
        case .size:
            return result(.ok)
        case .quick:
            guard let expectedMD5 = expectation.md5 else {
                return result(.ok)
            }
            guard let observedMD5 = observation.md5 else {
                return result(.error, "MD5 정보를 확인할 수 없습니다.")
            }
            return observedMD5 == expectedMD5
                ? result(.ok)
                : result(.mismatch, "MD5가 다릅니다.")
        case .download:
            guard let expectedMD5 = expectation.md5 else {
                return result(.error, "기준 MD5가 없어 내용을 비교할 수 없습니다.")
            }
            guard let downloadedMD5 = observation.downloadedMD5 else {
                return result(.error, "다운로드한 내용의 MD5를 확인할 수 없습니다.")
            }
            return downloadedMD5 == expectedMD5
                ? result(.ok)
                : result(.mismatch, "다운로드한 내용의 MD5가 다릅니다.")
        }
    }
}

// swiftlint:enable cyclomatic_complexity opening_brace
