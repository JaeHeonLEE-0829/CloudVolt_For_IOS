import Foundation
import MetricKit
import UIKit
import VaultCore

/// 앱이 켜지고 꺼지는 흐름과 기기 경고를 활동 로그에 남깁니다(이슈 #21, #28).
///
/// 주기적으로 재지 않고 iOS가 보내는 알림이 올 때만 기록합니다.
@MainActor
enum AppDiagnosticEvents {
    private static let runStateKey = "diagnostics.runState"
    private static let metricSubscriber = DiagnosticMetricSubscriber()
    /// 이전 실행이 어떻게 끝났는지입니다. 진단 리포트에도 넣습니다.
    private(set) static var previousRunText = "기록 없음"

    /// 앱 실행마다 한 번, 가장 먼저 호출합니다. 그래야 켜지다가 꺼진 것도 다음에 알 수 있습니다.
    static func start() {
        let previous = UserDefaults.standard.string(forKey: runStateKey).flatMap(AppRunState.init(rawValue:))
        setRunState(.launching)
        AppRecovery.shared.begin()
        if let previous {
            previousRunText = previous.previousRunText
        }
        // 발열 상태를 한 번 읽어야 iOS가 바뀔 때 알려 줍니다.
        AppActivityLog.log(
            category: .app,
            level: previous?.endedAbnormally == true ? .warning : .info,
            message: "앱 켜짐, 이전 실행: \(previousRunText), \(conditionText())"
        )
        observeRunState()
        observeWarnings()
        MXMetricManager.shared.add(metricSubscriber)
    }

    private static func observeRunState() {
        observe(UIApplication.didBecomeActiveNotification) {
            setRunState(.foreground)
        }
        observe(UIApplication.willEnterForegroundNotification) {
            AppActivityLog.log(category: .app, message: "앱이 앞으로 나옴")
        }
        observe(UIApplication.didEnterBackgroundNotification) {
            setRunState(.background)
            AppRecovery.shared.markStable()
            AppActivityLog.log(category: .app, message: "앱이 뒤로 감, \(conditionText())")
        }
        observe(UIApplication.willTerminateNotification) {
            setRunState(.terminated)
            AppRecovery.shared.markStable()
        }
    }

    private static func observeWarnings() {
        observe(UIApplication.didReceiveMemoryWarningNotification) {
            // 메모리 경고는 강제 종료 직전 신호라 사용량과 함께 남깁니다(이슈 #12, #21).
            AppActivityLog.log(category: .app, level: .warning, message: "메모리 경고 받음, \(conditionText())")
            Task { await AppThumbnailCache.shared.releaseMemory() }
        }
        observe(ProcessInfo.thermalStateDidChangeNotification) {
            AppActivityLog.log(category: .app, level: .warning, message: "발열 상태 바뀜, \(conditionText())")
        }
    }

    private static func conditionText() -> String {
        let memoryText = AppDiagnosticsEnvironment.memoryFootprintMB().map { "\($0)MB" } ?? "알 수 없음"
        return "앱 메모리 \(memoryText), 발열 \(AppDiagnosticsEnvironment.thermalStateText())"
    }

    private static func setRunState(_ state: AppRunState) {
        UserDefaults.standard.set(state.rawValue, forKey: runStateKey)
    }

    private static func observe(_ name: Notification.Name, _ handler: @escaping @MainActor @Sendable () -> Void) {
        // 발열 알림은 다른 스레드에서 오므로 메인 큐로 받습니다.
        _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }
}

/// iOS가 모아 주는 크래시·멈춤 기록과 종료 횟수를 활동 로그에 요약합니다.
///
/// 종료 사유의 설명 글과 호출 스택에는 경로나 이름이 섞일 수 있어 코드와 숫자만 남깁니다.
final class DiagnosticMetricSubscriber: NSObject, MXMetricManagerSubscriber {
    /// 한 번에 받은 기록 중 종류마다 남기는 개수의 상한입니다.
    private static let maximumPerKind = 5

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            var lines = (payload.crashDiagnostics ?? []).prefix(Self.maximumPerKind).map(Self.crashText)
            lines += (payload.hangDiagnostics ?? []).prefix(Self.maximumPerKind).map { hang in
                "화면 멈춤 \(Int(hang.hangDuration.converted(to: .milliseconds).value))ms, 앱 \(hang.applicationVersion)"
            }
            lines += (payload.cpuExceptionDiagnostics ?? []).prefix(Self.maximumPerKind).map { exception in
                "CPU 과다 사용 \(Int(exception.totalCPUTime.converted(to: .seconds).value))초, 앱 \(exception.applicationVersion)"
            }
            let period = Self.periodText(payload.timeStampBegin, payload.timeStampEnd)
            for line in lines {
                AppActivityLog.log(category: .app, level: .error, message: "iOS 진단 기록: \(line), \(period)")
            }
        }
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            guard let exits = payload.applicationExitMetrics else {
                continue
            }
            let front = exits.foregroundExitData
            let back = exits.backgroundExitData
            let texts = [
                "앞 화면 정상 \(front.cumulativeNormalAppExitCount)",
                "메모리 초과 \(front.cumulativeMemoryResourceLimitExitCount)",
                "응답 없음 \(front.cumulativeAppWatchdogExitCount)",
                "잘못된 접근 \(front.cumulativeBadAccessExitCount)",
                "비정상 \(front.cumulativeAbnormalExitCount)",
                "뒤 정상 \(back.cumulativeNormalAppExitCount)",
                "메모리 초과 \(back.cumulativeMemoryResourceLimitExitCount)",
                "메모리 부족 정리 \(back.cumulativeMemoryPressureExitCount)",
                "비정상 \(back.cumulativeAbnormalExitCount)",
                Self.periodText(payload.timeStampBegin, payload.timeStampEnd),
            ]
            AppActivityLog.log(category: .app, message: "iOS 종료 통계: \(texts.joined(separator: ", "))")
        }
    }

    private static func crashText(_ crash: MXCrashDiagnostic) -> String {
        let codes = [
            crash.exceptionType.map { "예외 \($0.intValue)" },
            crash.signal.map { "신호 \($0.intValue)" },
            crash.terminationReason.flatMap(ErrorDiagnostics.terminationCode),
            (crash.exceptionReason?.exceptionName).flatMap(ErrorDiagnostics.identifier),
        ].compactMap(\.self)
        return "크래시 (\(codes.joined(separator: ", "))), 앱 \(crash.applicationVersion)"
    }

    private static func periodText(_ begin: Date, _ end: Date) -> String {
        "기간 \(begin.formatted(.iso8601))~\(end.formatted(.iso8601))"
    }
}
