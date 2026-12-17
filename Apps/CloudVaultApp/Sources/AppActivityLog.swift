import DriveClient
import Foundation
import os
import VaultAppleAdapters
import VaultCore

/// 앱 계층 활동 로그 진입점입니다(이슈 #7).
///
/// - 저장 위치는 App Group이 아닌 앱 전용 Application Support라,
///   재서명 설치로 App Group 이름이 바뀌어도 본 앱 로그는 남습니다.
/// - 같은 항목을 `os.Logger`에도 보내 Xcode·콘솔에서 볼 수 있습니다.
/// - 메시지에는 개수·상태·오류 영역/코드만 적습니다. 파일 이름,
///   토큰, 복구키트 본문, 계정 이메일은 절대 넣지 않습니다.
///   기록 시점 마스킹은 코어 `ActivityLogStore`가 한 번 더 합니다.
enum AppActivityLog {
    static let store: ActivityLogStore = {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent(
            "CloudVault",
            isDirectory: true
        )
        return ActivityLogStore(
            fileURL: directory.appendingPathComponent("activity-log.json")
        )
    }()

    private static let logger = Logger(
        subsystem: "local.cloudvault",
        category: "activity"
    )

    /// 마스킹된 메시지를 파일 로그와 `os.Logger`에 함께 남깁니다.
    static func record(
        category: ActivityLogCategory,
        level: ActivityLogLevel = .info,
        message: String
    ) async {
        let masked = DiagnosticReportBuilder().maskedText(message)
        switch level {
        case .info:
            logger.info("[\(category.rawValue, privacy: .public)] \(masked, privacy: .public)")
        case .warning:
            logger.warning("[\(category.rawValue, privacy: .public)] \(masked, privacy: .public)")
        case .error:
            logger.error("[\(category.rawValue, privacy: .public)] \(masked, privacy: .public)")
        }
        await store.record(category: category, level: level, message: masked)
    }

    /// 로그에 적을 파일 종류입니다. 이미지는 흔적을 남기지 않도록 "일반"과 구분하지 않습니다.
    static func kindText(_ item: VaultBrowserItem) -> String {
        (item.kind == .image ? VaultFileKind.unknown : item.kind).koreanTitle
    }

    /// 호출 쪽 흐름을 막지 않는 기록입니다.
    static func log(
        category: ActivityLogCategory,
        level: ActivityLogLevel = .info,
        message: String
    ) {
        Task {
            await record(category: category, level: level, message: message)
        }
    }

    /// 오류는 영역·코드와 안정 식별자만 남깁니다(본문·식별자 제외).
    static func logFailure(
        category: ActivityLogCategory,
        action: String,
        error: Error
    ) {
        log(category: category, level: .error, message: "\(action) 실패 (\(describe(error)))")
    }

    /// 시작과 결과를 짝지어 남깁니다. 시작만 있고 결과가 없으면 그 사이에 앱이 꺼졌거나 멈춘 것입니다.
    ///
    /// - Parameter detail: 성공했을 때 덧붙일 개수 같은 정보입니다. 이름이나 검색어는 넣지 않습니다.
    static func logged<Value: Sendable>(
        category: ActivityLogCategory,
        action: String,
        detail: @Sendable (Value) -> String = { _ in "" },
        operation: @Sendable () async throws -> Value
    ) async throws -> Value {
        await record(category: category, message: "\(action) 시작")
        let startedAt = Date()
        do {
            let value = try await operation()
            let seconds = String(format: "%.2f", Date().timeIntervalSince(startedAt))
            log(category: category, message: "\(action) 성공 (\(seconds)초\(detail(value)))")
            return value
        } catch {
            if error is CancellationError || error as? GoogleOAuthError == .cancelled {
                log(category: category, message: "\(action) 취소됨")
            } else {
                logFailure(category: category, action: action, error: error)
            }
            throw error
        }
    }

    /// Drive 요청의 최종 실패를 남깁니다. 같은 실패가 되풀이되면 1, 2, 4, 8…번째만 남깁니다.
    static func logDriveFailure(_ failure: DriveRequestFailure) {
        let detail = failure.detail.map { ", \($0)" } ?? ""
        let text = "Drive 요청 실패 (종류 \(failure.kind.rawValue), 시도 \(failure.attempts)회"
            + "\(detail), \(describe(failure.error)))"
        Task {
            guard let count = await DriveFailureGate.shared.countToLog(text) else {
                return
            }
            let suffix = count > 1 ? ", 이번 실행에서 \(count)번째" : ""
            await record(category: .drive, level: .error, message: text + suffix)
        }
    }

    /// 영역/코드만으로는 원인을 알 수 없어(이슈 #28) 케이스 이름과 숫자를 함께 적습니다.
    ///
    /// 오류에 딸린 글은 파일 이름이나 경로일 수 있어 넣지 않습니다.
    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        let name: String? = switch error {
        case let driveError as DriveError:
            driveError.diagnosticSummary
        case let appError as AppServiceError:
            appError.diagnosticSummary
        default:
            ErrorDiagnostics.caseText(error)
        }
        // Google이 준 사유(예: invalid_grant)는 다시 로그인해야 하는지를 가릅니다.
        let googleCode: String? = switch error as? GoogleOAuthError {
        case let .authorizationFailed(code):
            ErrorDiagnostics.identifier(code)
        case let .tokenRequestFailed(_, errorCode):
            errorCode.flatMap(ErrorDiagnostics.identifier)
        default:
            nil
        }
        let underlying = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError)
            .map { "원인 \($0.domain) \($0.code)" }
        return ["영역 \(nsError.domain)", "코드 \(nsError.code)", name, googleCode, underlying]
            .compactMap(\.self)
            .joined(separator: ", ")
    }
}

private actor DriveFailureGate {
    static let shared = DriveFailureGate()

    private var gate = RepeatedLogGate()

    func countToLog(_ key: String) -> Int? {
        gate.countToLog(key)
    }
}
