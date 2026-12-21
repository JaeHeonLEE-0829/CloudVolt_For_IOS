import AVFoundation
import AVKit
import Observation

/// 시스템 플레이어(AVPlayer) 화면의 화면 속 화면(PiP)을 맡습니다.
///
/// 기본 재생 컨트롤을 끄고 조절 막대를 직접 그리므로 PiP 단추도 직접 두고,
/// 영상을 그리는 `AVPlayerLayer`에 `AVPictureInPictureController`를 연결해 켜고 끕니다.
/// 앱을 내릴 때 저절로 PiP로 넘어가는 동작(`canStartPictureInPictureAutomaticallyFromInline`)도
/// 기본 플레이어와 똑같이 유지합니다.
@MainActor
@Observable
final class VideoPictureInPicture {
    /// 이 기기에서 PiP를 쓸 수 있는지 여부입니다.
    let isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    /// 지금 PiP 창이 떠 있는지 여부입니다.
    private(set) var isActive = false

    @ObservationIgnored
    private var controller: AVPictureInPictureController?
    @ObservationIgnored
    private var observer: PictureInPictureDelegate?
    /// PiP 컨트롤러를 연결한 영상 레이어입니다. 화면이 다시 만들어지면 새 레이어에 다시 연결합니다.
    @ObservationIgnored
    private weak var layer: AVPlayerLayer?

    /// 영상 레이어에 PiP 컨트롤러를 연결합니다.
    func attach(to layer: AVPlayerLayer) {
        guard isSupported, self.layer !== layer else {
            return
        }
        self.layer = layer
        guard let controller = AVPictureInPictureController(playerLayer: layer) else {
            return
        }
        let observer = PictureInPictureDelegate { [weak self] isActive in
            self?.isActive = isActive
        }
        controller.delegate = observer
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        self.controller = controller
        self.observer = observer
        if isActive {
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
            controller.startPictureInPicture()
        }
    }
}

/// AVKit이 알려 주는 PiP 시작·종료를 `VideoPictureInPicture` 상태에 반영합니다.
///
/// AVKit의 델리게이트 메서드는 메인 액터 표시가 없어 `nonisolated`로 받고,
/// 메인 액터로 건너가 상태를 바꿉니다.
@MainActor
private final class PictureInPictureDelegate: NSObject, AVPictureInPictureControllerDelegate {
    private let onChange: @MainActor (Bool) -> Void

    init(onChange: @escaping @MainActor (Bool) -> Void) {
        self.onChange = onChange
        super.init()
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_: AVPictureInPictureController) {
        notify(true)
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_: AVPictureInPictureController) {
        notify(false)
    }

    nonisolated func pictureInPictureController(
        _: AVPictureInPictureController,
        failedToStartPictureInPictureWithError _: any Error
    ) {
        notify(false)
    }

    private nonisolated func notify(_ isActive: Bool) {
        Task { @MainActor [weak self] in
            self?.onChange(isActive)
        }
    }
}
