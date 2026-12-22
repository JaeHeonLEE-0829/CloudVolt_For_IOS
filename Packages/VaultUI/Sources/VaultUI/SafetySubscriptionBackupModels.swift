import Foundation
import VaultCore

/// 전체 복호화 백업 진행 상태의 표시 모델입니다.
public struct SafetyDecryptedBackupProgress: Equatable, Sendable {
    public var completedFileCount: Int
    public var totalFileCount: Int
    public var completedBytes: Int64
    public var totalBytes: Int64
    public var currentRelativePath: String?

    public init(
        completedFileCount: Int = 0,
        totalFileCount: Int = 0,
        completedBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        currentRelativePath: String? = nil
    ) {
        self.completedFileCount = max(completedFileCount, 0)
        self.totalFileCount = max(totalFileCount, 0)
        self.completedBytes = max(completedBytes, 0)
        self.totalBytes = max(totalBytes, 0)
        self.currentRelativePath = currentRelativePath
    }

    public init(progress: DecryptedBackupProgress) {
        self.init(
            completedFileCount: progress.completedFileCount,
            totalFileCount: progress.totalFileCount,
            completedBytes: progress.completedBytes,
            totalBytes: progress.totalBytes,
            currentRelativePath: progress.currentRelativePath
        )
    }

    /// 0...1 진행률입니다.
    public var fraction: Double {
        if totalBytes > 0 {
            return min(1, max(0, Double(completedBytes) / Double(totalBytes)))
        }
        guard totalFileCount > 0 else { return 1 }
        return min(1, Double(completedFileCount) / Double(totalFileCount))
    }
}

/// 전체 복호화 백업 결과의 표시 모델입니다.
public struct SafetyDecryptedBackupResult: Equatable, Sendable {
    public var writtenFileCount: Int
    public var skippedFileCount: Int
    public var writtenBytes: Int64
    public var failureCount: Int
    public var wasCancelled: Bool

    public init(
        writtenFileCount: Int = 0,
        skippedFileCount: Int = 0,
        writtenBytes: Int64 = 0,
        failureCount: Int = 0,
        wasCancelled: Bool = false
    ) {
        self.writtenFileCount = max(writtenFileCount, 0)
        self.skippedFileCount = max(skippedFileCount, 0)
        self.writtenBytes = max(writtenBytes, 0)
        self.failureCount = max(failureCount, 0)
        self.wasCancelled = wasCancelled
    }

    public init(result: DecryptedBackupResult) {
        self.init(
            writtenFileCount: result.writtenFileCount,
            skippedFileCount: result.skippedFileCount,
            writtenBytes: result.writtenBytes,
            failureCount: result.failures.count,
            wasCancelled: result.wasCancelled
        )
    }

    public var koreanSummary: String {
        if wasCancelled {
            return "백업을 취소했어요. 파일 \(writtenFileCount)개까지 복사됐어요."
        }
        if failureCount == 0 {
            return "파일 \(writtenFileCount)개를 복사했어요."
        }
        return "파일 \(writtenFileCount)개를 복사했지만 \(failureCount)개는 실패했어요."
    }
}

/// 백업 스냅샷 한 건의 표시 모델입니다(`BackupSnapshotMetadata` 매핑 대상).
public struct SafetySnapshot: Equatable, Identifiable, Sendable {
    public var id: String
    public var createdAt: Date
    public var reason: BackupReason
    public var sizeBytes: Int64
    public var fileCount: Int
    /// SHA-256 매니페스트 검증 통과 여부입니다.
    public var isVerified: Bool

    public init(
        id: String,
        createdAt: Date,
        reason: BackupReason,
        sizeBytes: Int64,
        fileCount: Int,
        isVerified: Bool
    ) {
        self.id = id
        self.createdAt = createdAt
        self.reason = reason
        self.sizeBytes = max(sizeBytes, 0)
        self.fileCount = max(fileCount, 0)
        self.isVerified = isVerified
    }
}

/// 목 데이터입니다. 실제 식별자·토큰을 담지 않습니다.
public enum SafetyMockData {
    public static var snapshots: [SafetySnapshot] {
        let now = Date()
        return [
            SafetySnapshot(
                id: "mock-snapshot-daily",
                createdAt: now.addingTimeInterval(-3_600),
                reason: .daily,
                sizeBytes: 2_097_152,
                fileCount: 12,
                isVerified: true
            ),
            SafetySnapshot(
                id: "mock-snapshot-manual",
                createdAt: now.addingTimeInterval(-86_400),
                reason: .manual,
                sizeBytes: 1_572_864,
                fileCount: 11,
                isVerified: true
            ),
            SafetySnapshot(
                id: "mock-snapshot-new-build",
                createdAt: now.addingTimeInterval(-172_800),
                reason: .newBuild,
                sizeBytes: 1_048_576,
                fileCount: 10,
                isVerified: false
            ),
        ]
    }

    public static let diagnosticReport = """
    CloudVault 진단 리포트 (민감정보 마스킹됨)
    앱 버전: 0.1.0
    계정: •••@•••
    Drive 폴더 ID: •••
    토큰: •••
    로컬 상태 파일: 정상
    """

    public static var subscriptionStatus: SafetySubscriptionStatus {
        SafetySubscriptionStatus(
            alert: .endingSoon(daysLeft: 5),
            endsAt: Date().addingTimeInterval(5 * 86_400),
            usedBytes: 1_610_612_736_000,
            totalBytes: 2_199_023_255_552
        )
    }

    public static let decryptedBackupPlan = SafetyDecryptedBackupPlan(
        itemCount: 1_248,
        totalBytes: 48_318_382_080,
        destinationDescription: "파일 앱에서 고른 폴더"
    )
}
