import SwiftUI
import UIKit
import VaultCore

/// 미디어 뷰어 위쪽 막대(닫기·파일명·툴바)를 손가락으로 쓸어 숨기거나 보여 주는 제스처입니다.
///
/// 내비게이션 막대 위에서 시작한 손길은 SwiftUI 콘텐츠로 오지 않고, 사진 확대·페이지 넘기기·
/// 동영상 쓸어 닫기 같은 제스처와 부딪히므로 창에 팬 인식기를 하나 답니다. 판정은
/// `ViewerChromeSwipe`가 맡고, 이 파일은 그 판정을 UIKit 손길에 연결하기만 합니다.
struct ChromeSwipeGestureView: UIViewRepresentable {
    /// 시트가 열렸거나 작은 화면일 때처럼 이 동작을 받지 않을 때 `false`입니다.
    let isEnabled: Bool
    /// 지금 위쪽 막대가 숨겨져 있는지 여부입니다.
    let isChromeHidden: Bool
    /// 사진이 확대되어 있는지 여부입니다. 확대 중에는 사진 이동에 맡깁니다.
    let isZoomed: Bool
    /// 판정된 동작이 있을 때 부릅니다.
    let onAction: (ViewerChromeSwipe) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> ChromeSwipeHostView {
        let view = ChromeSwipeHostView()
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ view: ChromeSwipeHostView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.isChromeHidden = isChromeHidden
        context.coordinator.isZoomed = isZoomed
        context.coordinator.onAction = onAction
        view.attachToWindowIfPossible()
    }

    static func dismantleUIView(_ view: ChromeSwipeHostView, coordinator: Coordinator) {
        view.coordinator = nil
        coordinator.attach(to: nil)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = true
        var isChromeHidden = false
        var isZoomed = false
        var onAction: (ViewerChromeSwipe) -> Void = { _ in }

        private let recognizer = UIPanGestureRecognizer()
        private var startPoint = CGPoint.zero

        override init() {
            super.init()
            recognizer.addTarget(self, action: #selector(didPan))
            recognizer.maximumNumberOfTouches = 1
            // 다른 제스처와 함께 인식하고 버튼 누르기도 막지 않습니다.
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
        }

        /// 손길을 받을 창에 인식기를 답니다. 창이 없어지면 뗍니다.
        func attach(to window: UIWindow?) {
            guard recognizer.view !== window else {
                return
            }
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
        }

        @objc private func didPan(_ recognizer: UIPanGestureRecognizer) {
            guard let window = recognizer.view as? UIWindow else {
                return
            }
            switch recognizer.state {
            case .began:
                let translation = recognizer.translation(in: window)
                let location = recognizer.location(in: window)
                startPoint = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            case .ended, .cancelled:
                let translation = recognizer.translation(in: window)
                let action = ViewerChromeSwipe.action(
                    start: ViewerChromeSwipePoint(x: Double(startPoint.x), y: Double(startPoint.y)),
                    translation: ViewerChromeSwipePoint(x: Double(translation.x), y: Double(translation.y)),
                    safeAreaTop: Double(window.safeAreaInsets.top),
                    isChromeHidden: isChromeHidden,
                    isZoomed: isZoomed
                )
                if action != .none {
                    onAction(action)
                }
            default:
                break
            }
        }

        /// 화면 맨 위 영역에서 시작한 손길만 받습니다. 확대 중이거나 시트가 열렸으면 받지 않습니다.
        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isEnabled, !isZoomed, let window = recognizer.view as? UIWindow else {
                return false
            }
            let point = touch.location(in: window)
            return ViewerChromeSwipe.isInTopZone(
                start: ViewerChromeSwipePoint(x: Double(point.x), y: Double(point.y)),
                safeAreaTop: Double(window.safeAreaInsets.top)
            )
        }

        /// 지금 상태에서 의미 있는 방향(보이면 위로, 숨겼으면 아래로)의 세로 쓸기만 시작합니다.
        /// 옆으로 넘기기와 반대 방향 쓸기는 다른 제스처에 그대로 맡깁니다.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, !isZoomed,
                  let window = recognizer.view as? UIWindow,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer
            else {
                return false
            }
            let velocity = pan.velocity(in: window)
            guard abs(velocity.y) > abs(velocity.x) * 1.2 else {
                return false
            }
            return isChromeHidden ? velocity.y > 0 : velocity.y < 0
        }

        /// 위쪽 영역에서 시작한 세로 쓸기는 다른 팬 제스처(쓸어 닫기 등)보다 먼저 봅니다.
        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            other is UIPanGestureRecognizer || other is UIScreenEdgePanGestureRecognizer
        }

        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

/// 자신이 창에 붙으면 코디네이터의 인식기를 그 창에 다는 작은 표지 뷰입니다.
final class ChromeSwipeHostView: UIView {
    weak var coordinator: ChromeSwipeGestureView.Coordinator? {
        didSet {
            attachToWindowIfPossible()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachToWindowIfPossible()
    }

    func attachToWindowIfPossible() {
        coordinator?.attach(to: window)
    }
}
