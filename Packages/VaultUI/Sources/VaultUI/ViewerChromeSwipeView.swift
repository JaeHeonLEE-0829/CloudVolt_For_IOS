import SwiftUI
import UIKit
import VaultCore

/// 미디어 뷰어 위쪽 막대를 손가락으로 쓸어 숨기거나 다시 꺼내는 UIKit 인식기를
/// 뷰어를 담은 컨테이너 뷰에 다는 표지 뷰입니다.
///
/// SwiftUI의 `.gesture(UIGestureRecognizerRepresentable)`는 SwiftUI가 관리하는 제스처
/// 호스트 뷰에 인식기를 다는데, `TabView(.page)`·`UIScrollView`·`AVPlayerViewController`·
/// VLC 화면처럼 UIKit으로 그려지는 본문 위의 손길은 그 호스트 뷰를 거치지 않아 인식기가
/// 받지 못합니다(1.0.8·1.0.9에서 막대 숨기기는 막대 위에서, 꺼내기는 본문 위에서
/// 동작하지 않던 원인). 그래서 이 표지 뷰가 창이 아니라 **이 뷰어를 담은 컨테이너 뷰**
/// (표지 뷰에서 창 직전까지 올라간 가장 바깥 조상 뷰)를 찾아 그 뷰에 팬 인식기를 직접
/// 답니다. 그러면 사진·동영상 본문에서 시작한 손길도 UIKit이 그대로 전달합니다.
/// 판정은 `ViewerChromeSwipe`가 맡고, 이 파일은 그 판정을 UIKit 손길에 연결하기만 합니다.
struct ViewerChromeSwipeProbe: UIViewRepresentable {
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

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.isChromeHidden = isChromeHidden
        context.coordinator.isZoomed = isZoomed
        context.coordinator.onAction = onAction
        view.attachIfPossible()
    }

    static func dismantleUIView(_ view: ProbeView, coordinator: Coordinator) {
        view.detach()
        coordinator.attach(to: nil)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = true {
            didSet {
                recognizer.isEnabled = isEnabled
                if isEnabled, let container = recognizer.view {
                    requireDeferredPansToWait(in: container)
                }
            }
        }

        var isChromeHidden = false
        var isZoomed = false
        var onAction: (ViewerChromeSwipe) -> Void = { _ in }

        private let recognizer = UIPanGestureRecognizer()
        /// 이미 `require(toFail:)`로 묶어 둔 스크롤 뷰 팬들입니다. 같은 팬을 다시 묶지 않게 합니다.
        private var requiredPanIDs = Set<ObjectIdentifier>()
        private var startPoint = CGPoint.zero
        /// 손을 댄 순간의 막대 상태입니다. 쓸기가 끝나기 전에 다른 동작으로 상태가 바뀌어도
        /// 시작할 때의 의도대로 판정합니다.
        private var startedChromeHidden = false
        private var startedZoomed = false

        override init() {
            super.init()
            recognizer.addTarget(self, action: #selector(didPan))
            recognizer.maximumNumberOfTouches = 1
            // 다른 제스처와 함께 인식하고 버튼 누르기도 막지 않습니다.
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
        }

        /// 손길을 받을 뷰어 컨테이너에 인식기를 답니다. `nil`이면 뗍니다.
        ///
        /// 컨테이너 안의 스크롤 뷰(특히 `TabView(.page)`의 페이지 넘김 스크롤 뷰) 팬은
        /// 이 바 쓸기가 실패해야만 인식하도록 묶어, 바 쓸기가 잡히면 같은 손길로 다음
        /// 사진·동영상으로 넘어가지 않게 합니다.
        func attach(to container: UIView?) {
            if recognizer.view !== container {
                recognizer.view?.removeGestureRecognizer(recognizer)
                container?.addGestureRecognizer(recognizer)
                requiredPanIDs.removeAll()
            }
            if isEnabled, let container {
                requireDeferredPansToWait(in: container)
            }
        }

        /// 컨테이너 안의 스크롤 뷰 팬에 이 인식기가 실패할 때까지 기다리라고 묶습니다.
        /// 사진 확대용 스크롤 뷰(`ZoomingImageScrollView`)는 확대한 사진을 옮기는 데
        /// 쓰므로 제외하고, 페이지를 넘기는 `TabView` 스크롤 뷰를 포함합니다.
        private func requireDeferredPansToWait(in container: UIView) {
            for scrollView in Self.deferredScrollViews(in: container) {
                let pan = scrollView.panGestureRecognizer
                let id = ObjectIdentifier(pan)
                guard !requiredPanIDs.contains(id) else {
                    continue
                }
                pan.require(toFail: recognizer)
                requiredPanIDs.insert(id)
            }
        }

        /// 컨테이너 안에서 이 바 쓸기가 실패할 때까지 기다리게 묶을 스크롤 뷰들입니다.
        /// 확대한 사진을 옮기는 `ZoomingImageScrollView`는 사진 이동에 맡기려고 뺍니다.
        static func deferredScrollViews(in root: UIView) -> [UIScrollView] {
            var result: [UIScrollView] = []
            if let scrollView = root as? UIScrollView, !(scrollView is ZoomingImageScrollView) {
                result.append(scrollView)
            }
            for subview in root.subviews {
                result.append(contentsOf: deferredScrollViews(in: subview))
            }
            return result
        }

        @objc private func didPan(_ recognizer: UIPanGestureRecognizer) {
            switch recognizer.state {
            case .began:
                // 시작점은 창 좌표로 잡아 화면 맨 위 어디에서 손을 댔는지 봅니다.
                let translation = recognizer.translation(in: nil)
                let location = recognizer.location(in: nil)
                startPoint = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
                startedChromeHidden = isChromeHidden
                startedZoomed = isZoomed
            case .ended, .cancelled:
                if let action = handlePan(recognizer) {
                    onAction(action)
                }
            default:
                break
            }
        }

        /// 창 좌표로 잰 시작점이 지금 상태에서 받을 수 있는 영역 안인지 봅니다.
        static func accepts(
            point: CGPoint,
            safeAreaTop: CGFloat,
            screenHeight: CGFloat,
            isChromeHidden: Bool,
            isEnabled: Bool = true,
            isZoomed: Bool = false
        ) -> Bool {
            guard isEnabled, !isZoomed else {
                return false
            }
            return ViewerChromeSwipe.acceptsStart(
                start: ViewerChromeSwipePoint(x: Double(point.x), y: Double(point.y)),
                safeAreaTop: Double(safeAreaTop),
                screenHeight: Double(screenHeight),
                isChromeHidden: isChromeHidden
            )
        }

        /// 지금 상태에서 의미 있는 방향(보이면 위로, 숨겼으면 아래로)의 세로 쓸기만 시작합니다.
        static func allowsBegin(
            translation: CGPoint,
            velocity: CGPoint,
            isChromeHidden: Bool,
            isEnabled: Bool = true,
            isZoomed: Bool = false
        ) -> Bool {
            ViewerChromeSwipe.begins(
                translation: ViewerChromeSwipePoint(x: Double(translation.x), y: Double(translation.y)),
                velocity: ViewerChromeSwipePoint(x: Double(velocity.x), y: Double(velocity.y)),
                isChromeHidden: isChromeHidden,
                isEnabled: isEnabled,
                isZoomed: isZoomed
            )
        }

        /// 손가락을 뗐을 때(또는 끊겼을 때) 위쪽 막대를 숨길지 다시 보여 줄지 정합니다.
        func handlePan(_ recognizer: UIPanGestureRecognizer) -> ViewerChromeSwipe? {
            let translation = recognizer.translation(in: nil)
            let window = recognizer.view?.window
            let safeAreaTop = window?.safeAreaInsets.top ?? 0
            let screenHeight = window?.bounds.height ?? 0
            let action = ViewerChromeSwipe.action(
                start: ViewerChromeSwipePoint(x: Double(startPoint.x), y: Double(startPoint.y)),
                translation: ViewerChromeSwipePoint(x: Double(translation.x), y: Double(translation.y)),
                safeAreaTop: Double(safeAreaTop),
                screenHeight: Double(screenHeight),
                isChromeHidden: startedChromeHidden,
                isZoomed: startedZoomed
            )
            return action == .none ? nil : action
        }

        /// 화면 위쪽 영역(보이는 막대 주변) 또는 숨긴 막대를 꺼내는 화면 위쪽 절반
        /// (상태 표시줄 아래)에서 시작한 손길만 받습니다. 확대 중이거나 꺼져 있으면 받지 않습니다.
        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let view = recognizer.view, let window = view.window ?? touch.window else {
                return false
            }
            let accepted = Self.accepts(
                point: touch.location(in: window),
                safeAreaTop: window.safeAreaInsets.top,
                screenHeight: window.bounds.height,
                isChromeHidden: isChromeHidden,
                isEnabled: isEnabled,
                isZoomed: isZoomed
            )
            // 페이지 넘김 스크롤 뷰가 뒤늦게 붙더라도 이 손길을 받기 전에 묶어 둡니다.
            if accepted {
                requireDeferredPansToWait(in: view)
            }
            return accepted
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                return false
            }
            return Self.allowsBegin(
                translation: pan.translation(in: nil),
                velocity: pan.velocity(in: nil),
                isChromeHidden: isChromeHidden,
                isEnabled: isEnabled,
                isZoomed: isZoomed
            )
        }

        /// 위쪽 영역에서 시작한 세로 쓸기는 다른 팬 제스처(페이지 넘기기·사진 확대 스크롤·쓸어 닫기 등)보다 먼저 봅니다.
        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            other is UIPanGestureRecognizer || other is UIScreenEdgePanGestureRecognizer
        }

        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            // 페이지 넘김·확대 스크롤 뷰의 팬과는 동시에 인식하지 않습니다. 바 쓸기가
            // 잡히면 같은 손길로 다음 사진·동영상으로 넘어가지 않게 합니다.
            if other is UIPanGestureRecognizer, other.view is UIScrollView {
                return false
            }
            return true
        }
    }

    /// 자신이 화면에 붙으면 뷰어 컨테이너를 찾아 인식기를 답니다.
    final class ProbeView: UIView {
        weak var coordinator: Coordinator? {
            didSet {
                attachIfPossible()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachIfPossible()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            attachIfPossible()
        }

        /// 창 바로 아래의 가장 바깥 조상(이 뷰어를 담은 화면 컨테이너)에 인식기를 답니다.
        /// 화면에서 빠지면 뗍니다. 창 전체에는 달지 않습니다.
        func attachIfPossible() {
            guard let coordinator else {
                return
            }
            guard window != nil else {
                coordinator.attach(to: nil)
                return
            }
            var container: UIView?
            var current = superview
            while let view = current, !(view is UIWindow) {
                container = view
                current = view.superview
            }
            coordinator.attach(to: container)
        }

        func detach() {
            coordinator?.attach(to: nil)
        }
    }
}
