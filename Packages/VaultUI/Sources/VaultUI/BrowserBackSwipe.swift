import SwiftUI
import UIKit

/// 왼쪽에서 오른쪽으로 쓸어 이전 폴더로 돌아가는 동작입니다.
///
/// 한 화면 안에서 폴더를 바꾸므로 시스템의 뒤로 쓸기가 없습니다. 스크롤과 줄 밀기보다 먼저
/// 판단해야 해서 UIKit 인식기를 씁니다.
struct BackSwipeGesture: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    /// 줄을 밀어 즐겨찾기하는 목록 보기에서는 화면 왼쪽 끝에서 시작한 것만 받습니다.
    let startsAtEdge: Bool
    let onMove: (CGFloat) -> Void
    /// 손을 뗐을 때 돌아갈지 여부와 화면 너비를 알립니다.
    let onEnd: (_ goesBack: Bool, _ width: CGFloat) -> Void

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        updateUIGestureRecognizer(recognizer, context: context)
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
        context.coordinator.startsAtEdge = startsAtEdge
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context _: Context) {
        let distance = recognizer.translation(in: nil).x
        let width = recognizer.view?.window?.bounds.width ?? 0
        switch recognizer.state {
        case .changed:
            onMove(max(0, distance))
        case .ended:
            let speed = recognizer.velocity(in: nil).x
            onEnd(speed > -100 && (distance > width / 3 || speed > 600), width)
        case .cancelled, .failed:
            onEnd(false, width)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var startsAtEdge = false

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else {
                return false
            }
            return Self.isBackSwipe(
                velocity: pan.velocity(in: nil),
                startX: pan.location(in: nil).x - pan.translation(in: nil).x,
                startsAtEdge: startsAtEdge
            )
        }

        /// 위아래 스크롤과 왼쪽으로 밀기는 그대로 두고, 오른쪽으로 뚜렷하게 민 것만 받습니다.
        static func isBackSwipe(velocity: CGPoint, startX: CGFloat, startsAtEdge: Bool) -> Bool {
            velocity.x > abs(velocity.y) * 1.5 && (!startsAtEdge || startX <= 40)
        }

        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            other is UIPanGestureRecognizer
        }
    }
}
