// BGTask는 Sendable이 아닙니다. 메인 큐에서만 씁니다.
@preconcurrency import BackgroundTasks
import UIKit
import VaultCore

/// 앱이 화면에서 사라져도 전송이 이어지게 합니다.
///
/// 전송이 시작되면 iOS 26의 계속 작업(`BGContinuedProcessingTask`)을 요청합니다. iOS가 진행률을
/// 잠금 화면에 보여 주고, 전송이 끝날 때까지 앱을 재우지 않습니다. 그보다 옛 iOS이거나 요청이
/// 거절되면 iOS가 주는 짧은 시간(약 30초)만 이어집니다.
@MainActor
final class TransferBackgroundKeeper {
    private struct TaskBox: @unchecked Sendable {
        let task: BGTask
    }

    private var batches: [TransferBatch] = []
    private var identifier: String?
    private var task: BGTask?
    private var shownSubtitle = ""
    /// iOS나 사용자가 작업을 끝냈습니다. 앱을 다시 열 때까지 새로 요청하지 않습니다.
    private var isStopped = false
    private var graceTask = UIBackgroundTaskIdentifier.invalid

    /// 전송 상태를 반영합니다. 0.5초마다 불립니다.
    func apply(_ snapshot: TransferQueueSnapshot) {
        batches = snapshot.movingBatches
        guard !batches.isEmpty else {
            finish()
            return
        }
        if #available(iOS 26.0, *) {
            if identifier == nil, !isStopped, UIApplication.shared.applicationState == .active {
                request()
            }
            reportProgress()
        }
    }

    func didEnterBackground() {
        guard !batches.isEmpty, graceTask == .invalid else {
            return
        }
        graceTask = UIApplication.shared.beginBackgroundTask(withName: "transfer") { [weak self] in
            self?.endGrace()
        }
    }

    func didBecomeActive() {
        isStopped = false
        endGrace()
    }

    @available(iOS 26.0, *)
    private func request() {
        // SideStore가 설치할 때 번들 ID와 허용 목록의 앞부분을 함께 바꾸므로 실행 중인 번들 ID를 씁니다.
        // 같은 식별자를 두 번 등록하면 앱이 꺼지므로 매번 새로 만듭니다.
        let identifier = "\(Bundle.main.bundleIdentifier ?? "").transfer-continuation.\(UUID().uuidString)"
        let isRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: .main
        ) { @Sendable [weak self] task in
            let box = TaskBox(task: task)
            MainActor.assumeIsolated {
                guard let self else {
                    box.task.setTaskCompleted(success: false)
                    return
                }
                self.begin(box.task, identifier: identifier)
            }
        }
        guard isRegistered else {
            isStopped = true
            AppActivityLog.log(category: .transfer, level: .warning, message: "백그라운드 전송 등록 거절됨")
            return
        }
        do {
            // 잠금 화면에 보이므로 파일 이름은 넣지 않습니다.
            try BGTaskScheduler.shared.submit(BGContinuedProcessingTaskRequest(
                identifier: identifier,
                title: Self.title,
                subtitle: subtitle
            ))
            self.identifier = identifier
        } catch {
            isStopped = true
            AppActivityLog.logFailure(category: .transfer, action: "백그라운드 전송 요청", error: error)
        }
    }

    private func begin(_ task: BGTask, identifier: String) {
        guard identifier == self.identifier else {
            // 시작을 기다리는 사이 전송이 끝났습니다.
            task.setTaskCompleted(success: true)
            return
        }
        self.task = task
        shownSubtitle = ""
        task.expirationHandler = { @Sendable [weak self] in
            Task { @MainActor [weak self] in
                self?.expire(identifier: identifier)
            }
        }
        AppActivityLog.log(category: .transfer, message: "백그라운드 전송 준비됨")
    }

    /// 전송은 멈추지 않습니다. 앱이 잠들었다가 다시 열리면 이어집니다.
    private func expire(identifier: String) {
        guard identifier == self.identifier else {
            return
        }
        task?.setTaskCompleted(success: false)
        task = nil
        self.identifier = nil
        isStopped = true
        AppActivityLog.log(category: .transfer, level: .warning, message: "백그라운드 전송을 iOS나 사용자가 끝냄")
    }

    private func finish() {
        if let identifier {
            if let task {
                task.setTaskCompleted(success: true)
                AppActivityLog.log(category: .transfer, message: "백그라운드 전송 마침")
            } else {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            }
            task = nil
            self.identifier = nil
        }
        endGrace()
    }

    private func endGrace() {
        if graceTask != .invalid {
            UIApplication.shared.endBackgroundTask(graceTask)
            graceTask = .invalid
        }
    }

    @available(iOS 26.0, *)
    private func reportProgress() {
        guard let task = task as? BGContinuedProcessingTask else {
            return
        }
        task.progress.totalUnitCount = max(1, batches.reduce(0) { $0 + $1.totalBytes })
        task.progress.completedUnitCount = batches.reduce(0) { $0 + $1.transferredBytes }
        if subtitle != shownSubtitle {
            shownSubtitle = subtitle
            task.updateTitle(Self.title, subtitle: subtitle)
        }
    }

    private static let title = "CloudVault 전송"

    private var subtitle: String {
        "남은 파일 \(batches.flatMap(\.items).count { !$0.state.isTerminal })개"
    }
}
