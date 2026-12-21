import AVFoundation
import AVKit
import Observation

/// 시스템 플레이어(AVPlayer) 화면의 화면 속 화면(PiP)을 맡습니다.
///
/// 기본 재생 컨트롤을 끄고 조절 막대를 직접 그리므로 PiP 단추도 직접 두고,
/// 영상을 그리는 `AVPlayerLayer`에 `AVPictureInPictureController`를 연결해 켜고 끕니다.
/// 앱을 내릴 때 저절로 PiP로 넘어가는 동작(`canStartPictureInPictureAutomaticallyFromInline`)도
/// 기본 플레이어와 똑같이 유지합니다.
///
/// 1.0.12에서는 `AVPictureInPictureControllerDelegate`의 복귀 알림
/// (`restoreUserInterfaceForPictureInPictureStopWithCompletionHandler`)과 종료 전 알림을
/// 구현하지 않았습니다. Apple 문서에 따르면 복귀 알림을 구현하지 않으면 PiP 창에서
/// "앱으로 복귀"를 눌렀을 때 AVKit이 기본 동작으로 재생을 끊어 버리고, PiP 창을 쓰는 동안
/// 바뀐 재생 상태(일시정지·재개·건너뛰기)가 앱에 전혀 전해지지 않아 원래 화면으로 돌아왔을 때
/// 시각과 재생 상태가 어긋났습니다. 이제 시작·종료·복귀를 모두 델리게이트로 받아
/// 플레이어와 뷰어 상태를 그때그때 맞춥니다.
@MainActor
@Observable
final class VideoPictureInPicture {
    /// 이 기기에서 PiP를 쓸 수 있는지 여부입니다.
    let isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    /// 지금 PiP 창이 떠 있는지 여부입니다.
    private(set) var isActive = false

    /// PiP가 시작된 뒤 부릅니다. PiP 창의 단추가 플레이어를 직접 움직이므로 그 변화를 듣기 시작합니다.
    @ObservationIgnored
    var onStart: (() -> Void)?
    /// PiP가 끝나기 직전에 부릅니다. 그 시점의 실제 재생 위치와 상태를 뷰어에 맞춥니다.
    @ObservationIgnored
    var onWillStop: (() -> Void)?
    /// PiP가 끝난 뒤 부릅니다.
    @ObservationIgnored
    var onStop: (() -> Void)?
    /// PiP 창에서 원래 영상으로 복귀할 때 부릅니다. 원래 영상 화면을 다시 보여 주고
    /// 재생 위치·상태를 이어 받습니다. 화면을 되돌렸으면 `true`를 돌려줍니다.
    @ObservationIgnored
    var onRestore: (() -> Bool)?

    @ObservationIgnored
    private var controller: AVPictureInPictureController?
    @ObservationIgnored
    private var observer: PictureInPictureObserver?
    /// PiP 컨트롤러를 연결한 영상 레이어입니다. 화면이 다시 만들어지면 새 레이어에 다시 연결합니다.
    @ObservationIgnored
    private weak var layer: AVPlayerLayer?
    /// PiP 컨트롤러가 보고 있는 플레이어입니다. 화질을 바꾸면 플레이어가 새로 만들어집니다.
    @ObservationIgnored
    private weak var player: AVPlayer?
    /// PiP가 아직 준비되지 않았을 때 잠깐 기다리며 시작을 다시 시도하는 작업입니다.
    @ObservationIgnored
    private var startTask: Task<Void, Never>?

    /// 영상 레이어와 플레이어에 PiP 컨트롤러를 연결합니다.
    ///
    /// 레이어나 플레이어가 바뀌면(화질 변경 등) 이전 컨트롤러를 버리고 새로 만듭니다.
    func attach(to layer: AVPlayerLayer, player: AVPlayer) {
        guard isSupported else {
            return
        }
        if self.layer === layer, self.player === player, controller != nil {
            return
        }
        self.layer = layer
        self.player = player
        startTask?.cancel()
        guard let controller = AVPictureInPictureController(playerLayer: layer) else {
            return
        }
        let observer = PictureInPictureObserver(
            onEvent: { [weak self] event in
                self?.handle(event)
            },
            onRestore: { [weak self] in
                self?.restore() ?? false
            }
        )
        controller.delegate = observer
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        self.controller = controller
        self.observer = observer
        if !controller.isPictureInPictureActive {
            isActive = false
        }
    }

    /// 화면 속 화면을 켜거나 끕니다. 사용자가 단추를 눌렀을 때만 부릅니다.
    func toggle() {
        guard let controller else {
            return
        }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else {
            start()
        }
    }

    /// 뷰어가 닫힐 때 떠 있던 PiP 창도 정리합니다.
    func stopIfActive() {
        startTask?.cancel()
        startTask = nil
        guard let controller, controller.isPictureInPictureActive else {
            return
        }
        controller.stopPictureInPicture()
    }

    private func start() {
        guard let controller else {
            return
        }
        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
            return
        }
        // 오디오 세션을 막 활성화한 직후처럼 PiP를 시작할 수 있게 되기까지 잠깐 걸릴 수 있어
        // 2초까지 기다리며 한 번만 시작합니다.
        startTask?.cancel()
        startTask = Task { @MainActor [weak self] in
            for _ in 0 ..< 20 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, let controller = self.controller else {
                    return
                }
                if controller.isPictureInPicturePossible {
                    controller.startPictureInPicture()
                    return
                }
            }
        }
    }

    /// PiP 창의 복귀 요청을 처리합니다. 화면을 되돌렸는지 여부를 돌려줍니다.
    private func restore() -> Bool {
        onRestore?() ?? false
    }

    private func handle(_ event: PictureInPictureEvent) {
        switch event {
        case .willStart:
            break
        case .didStart:
            startTask = nil
            isActive = true
            onStart?()
        case .willStop:
            onWillStop?()
        case .didStop:
            startTask?.cancel()
            startTask = nil
            isActive = false
            onStop?()
        case .failedToStart:
            startTask?.cancel()
            startTask = nil
            isActive = false
        }
    }
}

/// AVKit이 알려 주는 PiP 생명 주기 사건입니다.
enum PictureInPictureEvent: Sendable {
    case willStart
    case didStart
    case willStop
    case didStop
    case failedToStart
}

/// AVKit이 알려 주는 PiP 시작·종료·복귀를 `VideoPictureInPicture`에 전합니다.
///
/// AVKit의 델리게이트 메서드는 메인 액터 표시가 없어 `nonisolated`로 받고,
/// 메인 액터로 건너가 상태를 바꿉니다. PiP 복귀는 AVKit이 완료를 기다리므로
/// 그 자리에서 화면을 되돌리고 완료를 바로 알립니다.
@MainActor
private final class PictureInPictureObserver: NSObject, AVPictureInPictureControllerDelegate {
    private let onEvent: @MainActor (PictureInPictureEvent) -> Void
    private let onRestore: @MainActor () -> Bool

    init(
        onEvent: @escaping @MainActor (PictureInPictureEvent) -> Void,
        onRestore: @escaping @MainActor () -> Bool
    ) {
        self.onEvent = onEvent
        self.onRestore = onRestore
        super.init()
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_: AVPictureInPictureController) {
        notify(.willStart)
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_: AVPictureInPictureController) {
        notify(.didStart)
    }

    nonisolated func pictureInPictureControllerWillStopPictureInPicture(_: AVPictureInPictureController) {
        notify(.willStop)
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_: AVPictureInPictureController) {
        notify(.didStop)
    }

    nonisolated func pictureInPictureController(
        _: AVPictureInPictureController,
        failedToStartPictureInPictureWithError _: any Error
    ) {
        notify(.failedToStart)
    }

    nonisolated func pictureInPictureController(
        _: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        // AVKit은 이 델리게이트를 메인 스레드에서 부릅니다.
        // 화면을 되돌린 뒤 그 자리에서 완료를 알려야 PiP 창이 원래 영상 자리로 돌아옵니다.
        // 완료 알림은 보내지 않고(메인 액터 밖) 이 스레드에서 그대로 부릅니다.
        let restored = MainActor.assumeIsolated {
            onRestore()
        }
        completionHandler(restored)
    }

    private nonisolated func notify(_ event: PictureInPictureEvent) {
        Task { @MainActor [weak self] in
            self?.onEvent(event)
        }
    }
}
