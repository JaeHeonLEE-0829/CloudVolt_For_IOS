import DriveClient
import Foundation
import os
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
    ///
    /// 영역/코드만으로는 원인을 알 수 없어(이슈 #28), 알려진 오류
    /// 타입은 케이스 이름과 HTTP 상태를 담은 `diagnosticSummary`를
    /// 함께 적습니다. 요약에는 토큰·파일 ID가 들어가지 않습니다.
    static func logFailure(
        category: ActivityLogCategory,
        action: String,
        error: Error
    ) {
        let nsError = error as NSError
        let summary: String? = switch error {
        case let driveError as DriveError:
            driveError.diagnosticSummary
        case let appError as AppServiceError:
            appError.diagnosticSummary
        default:
            nil
        }
        let detail = summary.map { ", \($0)" } ?? ""
        log(
            category: category,
            level: .error,
            message: "\(action) 실패 (영역 \(nsError.domain), 코드 \(nsError.code)\(detail))"
        )
    }
}
