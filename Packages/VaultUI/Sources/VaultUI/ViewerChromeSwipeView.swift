import SwiftUI
import UIKit
import VaultCore

/// 미디어 뷰어 위쪽 막대를 손가락으로 쓸어 숨기거나 다시 꺼내는 제스처입니다.
///
/// 뷰어 화면 전체(위쪽 막대를 직접 그린 오버레이 포함)에 붙여, 막대 위에서 시작한
/// 손길도 SwiftUI·UIKit 제스처와 따로 떨어뜨리지 않고 받습니다. 판정은
/// `ViewerChromeSwipe`가 맡고, 이 파일은 그 판정을 UIKit 손길에 연결하기만 합니다.
struct ChromeSwipeGesture: UIGestureRecognizerRepresentable {
    /// 시트가 열렸거나 작은 화면일 때처럼 이 동작을 받지 않을 때 `false`입니다.
    let isEnabled: Bool
    /// 지금 위쪽 막대가 숨겨져 있는지 여부입니다.
    let isChromeHidden: Bool
    /// 사진이 확대되어 있는지 여부입니다. 확대 중에는 사진 이동에 맡깁니다.
    let isZoomed: Bool
    /// 판정된 동작이 있을 때 부릅니다.
    let onAction: (ViewerChromeSwipe) -> Void

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        // 다른 제스처와 함께 인식하고 버튼 누르기도 막지 않습니다.
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = context.coordinator
        updateUIGestureRecognizer(recognizer, context: context)
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
        context.coordinator.isEnabled = isEnabled
        context.coordinator.isChromeHidden = isChromeHidden
        context.coordinator.isZoomed = isZoomed
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        if let action = context.coordinator.handlePan(recognizer) {
            onAction(action)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = true
        var isChromeHidden = false
        var isZoomed = false

        private var startPoint = CGPoint.zero
        /// 손을 댄 순간의 막대 상태입니다. 쓸기가 끝나기 전에 다른 동작으로 상태가 바뀌어도
        /// 시작할 때의 의도대로 판정합니다.
        private var startedChromeHidden = false
        private var startedZoomed = false

        /// 창 좌표로 잰 시작점이 지금 상태에서 받을 수 있는 위쪽 영역 안인지 봅니다.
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
            switch recognizer.state {
            case .began:
                // 시작점은 창 좌표로 잡아 화면 맨 위 어디에서 손을 댔는지 봅니다.
                let translation = recognizer.translation(in: nil)
                let location = recognizer.location(in: nil)
                startPoint = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
                startedChromeHidden = isChromeHidden
                startedZoomed = isZoomed
                return nil
            case .ended, .cancelled:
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
            default:
                return nil
            }
        }

        /// 화면 위쪽 영역에서 시작한 손길만 받습니다. 확대 중이거나 꺼져 있으면 받지 않습니다.
        /// 숨긴 막대는 상태 표시줄 아래 ~ 화면 위쪽 절반 어디에서든 아래로 쓸어 꺼냅니다.
        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window = touch.view?.window ?? touch.window else {
                return false
            }
            return Self.accepts(
                point: touch.location(in: window),
                safeAreaTop: window.safeAreaInsets.top,
                screenHeight: window.bounds.height,
                isChromeHidden: isChromeHidden,
                isEnabled: isEnabled,
                isZoomed: isZoomed
            )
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

        /// 위쪽 영역에서 시작한 세로 쓸기는 다른 팬 제스처(페이지 넘기기·쓸어 닫기 등)보다 먼저 봅니다.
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
