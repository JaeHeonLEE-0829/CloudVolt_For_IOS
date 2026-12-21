import AVFoundation
import AVKit
import Observation
import VaultCore

/// 시스템 플레이어(AVPlayer) 화면의 화면 속 화면(PiP)을 맡습니다.
///
/// 기본 재생 컨트롤을 끄고 조절 막대를 직접 그리므로 PiP 단추도 직접 두고,
/// 영상을 그리는 `AVPlayerLayer`에 `AVPictureInPictureController`를 연결해 켜고 끕니다.
/// 앱을 내릴 때 저절로 PiP로 넘어가는 동작(`canStartPictureInPictureAutomaticallyFromInline`)도
/// 기본 플레이어와 똑같이 유지합니다(PiP 안전 모드에서는 끕니다).
///
/// PiP 컨트롤러는 연결할 때마다 세대(`PictureInPictureSession`)가 올라갑니다. 이전 컨트롤러에서
/// 늦게 도착한 시작·종료·복귀 알림은 세대가 달라 모두 무시되므로, 항목을 넘기거나 플레이어를
/// 새로 묶은 뒤 이전 세션이 지금 화면과 뷰 모델을 건드리지 못합니다. 빠르게 여러 번 눌러도
/// 시작 요청이 겹치지 않습니다.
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
    /// PiP 생명 주기 사건이 지금 세대에서 받아들여졌을 때 영상 레이어 상태를 맡는 곳에 알립니다.
    /// 배경에서 레이어를 떼어 둔 뒤 자동 PiP가 시작되거나 PiP가 끝날 때 레이어를 다시 붙이는 데 씁니다.
    @ObservationIgnored
    var onSurfaceEvent: ((PictureInPictureLifecycleEvent) -> Void)?

    @ObservationIgnored
    private var session = PictureInPictureSession()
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
    /// 앱을 내릴 때 저절로 PiP로 넘어가는 동작을 쓸지 여부입니다(PiP 안전 모드에서는 끕니다).
    @ObservationIgnored
    private var allowsAutomaticStart = true

    /// 영상 레이어와 플레이어에 PiP 컨트롤러를 연결합니다.
    ///
    /// 레이어나 플레이어가 바뀌면(화질 변경·재바인딩) 이전 컨트롤러를 끊고 새 세대로 만듭니다.
    func attach(to layer: AVPlayerLayer, player: AVPlayer) {
        guard isSupported else {
            return
        }
        if self.layer === layer, self.player === player, controller != nil {
            return
        }
        // 이전 레이어·플레이어에 묶였던 컨트롤러는 먼저 끊습니다. 그 컨트롤러에서 늦게 오는
        // 알림은 세대가 달라 모두 무시됩니다.
        stopControllerForReplacement()
        self.layer = layer
        self.player = player
        let generation = session.attach(token: nil)
        guard let controller = AVPictureInPictureController(playerLayer: layer) else {
            session.detach()
            return
        }
        let observer = PictureInPictureObserver(
            generation: generation,
            onEvent: { [weak self] event, generation in
                self?.handle(event, generation: generation)
            },
            onRestore: { [weak self] generation in
                self?.restore(generation: generation) ?? false
            }
        )
        controller.delegate = observer
        controller.canStartPictureInPictureAutomaticallyFromInline = allowsAutomaticStart
        self.controller = controller
        self.observer = observer
        syncPublishedState()
    }

    /// PiP 안전 모드에서 자동 PiP를 켜거나 끕니다.
    func setAutomaticStartAllowed(_ allowed: Bool) {
        allowsAutomaticStart = allowed
        controller?.canStartPictureInPictureAutomaticallyFromInline = allowed
    }

    /// 화면 속 화면을 켜거나 끕니다. 사용자가 단추를 눌렀을 때만 부릅니다.
    func toggle() {
        guard let controller else {
            return
        }
        switch session.toggle() {
        case .unavailable:
            break
        case .start:
            start(controller: controller)
        case .cancelPendingStart:
            // 대기 중이던 시작을 취소합니다. AVKit이 이미 시작해 버렸으면 didStart에서 바로 멈춥니다.
            startTask?.cancel()
            startTask = nil
            if controller.isPictureInPictureActive {
                controller.stopPictureInPicture()
            }
        case .stop:
            startTask?.cancel()
            startTask = nil
            controller.stopPictureInPicture()
        }
    }

    /// 뷰어가 닫힐 때 떠 있던 PiP 창도 정리합니다.
    func stopIfActive() {
        startTask?.cancel()
        startTask = nil
        guard let controller, controller.isPictureInPictureActive || session.isActive else {
            return
        }
        // 이 세대의 늦은 didStop은 무시되도록 세대를 먼저 올리고 PiP를 멈춥니다.
        session.invalidate()
        controller.stopPictureInPicture()
        syncPublishedState()
    }

    /// 플레이어를 새로 묶거나 다른 항목으로 바뀔 때 PiP 세션을 끊고 이전 콜백을 모두 무효화합니다.
    func resetForRebind() {
        startTask?.cancel()
        startTask = nil
        if let controller {
            if controller.isPictureInPictureActive {
                controller.stopPictureInPicture()
            }
            controller.delegate = nil
        }
        observer = nil
        controller = nil
        layer = nil
        player = nil
        session.detach()
        syncPublishedState()
    }

    private func stopControllerForReplacement() {
        startTask?.cancel()
        startTask = nil
        if let controller {
            controller.delegate = nil
            if controller.isPictureInPictureActive {
                controller.stopPictureInPicture()
            }
        }
        observer = nil
        controller = nil
        session.detach()
        syncPublishedState()
    }

    private func start(controller: AVPictureInPictureController) {
        if controller.isPictureInPictureActive {
            session.cancelStart()
            controller.stopPictureInPicture()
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
                guard !Task.isCancelled, let self, let current = self.controller,
                      session.isStarting
                else {
                    return
                }
                if current.isPictureInPicturePossible {
                    current.startPictureInPicture()
                    return
                }
            }
            self?.session.cancelStart()
        }
    }

    /// PiP 창의 복귀 요청을 처리합니다. 세대가 맞고 화면을 되돌렸으면 `true`입니다.
    private func restore(generation: Int) -> Bool {
        guard session.acceptsRestore(generation: generation, tokenMatchesCurrent: true) else {
            // 이전 세대·이미 끝난 PiP의 복귀 요청입니다. 화면을 되돌리지 않고 거절합니다.
            return false
        }
        return onRestore?() ?? false
    }

    private func handle(_ event: PictureInPictureLifecycleEvent, generation: Int) {
        let accepted = session.receive(event, generation: generation)
        guard accepted else {
            return
        }
        onSurfaceEvent?(event)
        switch event {
        case .willStart:
            syncPublishedState()
        case .didStart:
            startTask = nil
            syncPublishedState()
            onStart?()
            if session.takeStopAfterStartIfNeeded() {
                controller?.stopPictureInPicture()
            }
        case .willStop:
            onWillStop?()
        case .didStop:
            startTask?.cancel()
            startTask = nil
            syncPublishedState()
            onStop?()
        case .failedToStart:
            startTask?.cancel()
            startTask = nil
            syncPublishedState()
        }
    }

    private func syncPublishedState() {
        isActive = session.isActive
    }
}

/// AVKit이 알려 주는 PiP 시작·종료·복귀를 `VideoPictureInPicture`에 전합니다.
///
/// AVKit의 델리게이트 메서드는 메인 액터 표시가 없어 `nonisolated`로 받고,
/// 메인 액터로 건너가 상태를 바꿉니다. PiP 복귀는 AVKit이 완료를 기다리므로
/// 그 자리에서 화면을 되돌리고 완료를 바로 알립니다.
@MainActor
private final class PictureInPictureObserver: NSObject, AVPictureInPictureControllerDelegate {
    /// 이 옵저버가 맡은 컨트롤러 세대입니다. 이전 세대의 늦은 콜백을 거르는 데 씁니다.
    nonisolated let generation: Int
    private let onEvent: @MainActor (PictureInPictureLifecycleEvent, Int) -> Void
    private let onRestore: @MainActor (Int) -> Bool

    init(
        generation: Int,
        onEvent: @escaping @MainActor (PictureInPictureLifecycleEvent, Int) -> Void,
        onRestore: @escaping @MainActor (Int) -> Bool
    ) {
        self.generation = generation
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
        let generation = generation
        let restored = MainActor.assumeIsolated {
            onRestore(generation)
        }
        completionHandler(restored)
    }

    private nonisolated func notify(_ event: PictureInPictureLifecycleEvent) {
        let generation = generation
        if Thread.isMainThread {
            // AVKit은 보통 메인 스레드에서 알립니다. 시작 직후 배경 전환과 겹치지 않도록
            // 메인 스레드에서는 그 자리에서 바로 전합니다.
            MainActor.assumeIsolated {
                self.onEvent(event, generation)
            }
            return
        }
        Task { @MainActor [weak self] in
            self?.onEvent(event, generation)
        }
    }
}
