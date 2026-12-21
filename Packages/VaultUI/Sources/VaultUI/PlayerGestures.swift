import UIKit
import VaultCore

/// 동영상 화면에 붙이는 터치 인식기 묶음입니다. 시스템 플레이어와 VLC 화면이 함께 씁니다.
///
/// SwiftUI 제스처는 뷰어를 쓸어서 닫는 시스템 동작과 페이지 넘기기를 막을 수 있어 UIKit 인식기를
/// 쓰고, 모두 다른 인식기와 함께 인식하게 둡니다. 동영상 화면은 플레이어가 손길을 먼저 받아
/// 시스템의 쓸어 닫기가 닿지 않으므로, 아래로(또는 왼쪽 가장자리에서 오른쪽으로) 쓸면 직접 닫습니다.
@MainActor
public final class PlayerGestures: NSObject, UIGestureRecognizerDelegate {
    public var onTap: () -> Void = {}
    public var onClose: () -> Void = {}
    /// 누르고 있기 시작하면 `true`, 떼면 `false`입니다.
    public var onHoldChanged: (Bool) -> Void = { _ in }
    /// 두 손가락으로 벌린 배율과, 손을 뗐는지 여부입니다.
    public var onPinch: (_ scale: Double, _ ended: Bool) -> Void = { _, _ in }
    /// 지금 위쪽 막대가 숨겨져 있는지 여부입니다. 숨겨져 있으면 화면 위쪽 절반에서 시작한
    /// 아래 쓸기는 동영상을 닫지 않고 위쪽 막대를 다시 꺼내는 데 씁니다.
    public var isChromeHidden = false

    private var panStart = CGPoint.zero
    /// 쓸기 시작 순간의 막대 상태입니다. 위쪽 막대를 꺼내는 동작이 같은 쓸기 안에서
    /// 먼저 반영되어도 시작할 때의 의도대로 판정합니다.
    private var panStartedWithChromeHidden = false

    override public init() {
        super.init()
    }

    /// `holdAndPinch`는 누르고 있기(빠르게 재생)와 벌려서 확대도 받을지 여부입니다.
    public func attach(to view: UIView, holdAndPinch: Bool) {
        let tap = UITapGestureRecognizer(target: self, action: #selector(didTap))
        tap.cancelsTouchesInView = false
        let pan = UIPanGestureRecognizer(target: self, action: #selector(didPan))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        var recognizers: [UIGestureRecognizer] = [tap, pan]
        if holdAndPinch {
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(didHold))
            hold.minimumPressDuration = 0.4
            // 누르고 있다가 뗀 것은 한 번 누른 것으로 치지 않습니다.
            tap.require(toFail: hold)
            recognizers += [hold, UIPinchGestureRecognizer(target: self, action: #selector(didPinch))]
        }
        for recognizer in recognizers {
            recognizer.delegate = self
            view.addGestureRecognizer(recognizer)
        }
    }

    /// 쓸어 낸 거리로 닫을지 판단합니다. 시험할 수 있게 따로 둡니다.
    ///
    /// 화면 맨 위 영역에서 시작한 아래로 쓸기는 위쪽 막대를 다시 꺼내는 데 쓰므로 닫지 않습니다.
    /// 바가 숨겨져 있을 때는 그 영역이 화면 위쪽 절반(상태 표시줄 아래)으로 넓어져,
    /// 그 안에서 시작한 아래 쓸기는 `.show`에 양보하고 닫지 않습니다. 바가 보일 때는
    /// 기존처럼 위쪽 막대 영역 밖에서 시작한 아래 쓸기로 닫습니다.
    public nonisolated static func closes(
        start: CGPoint,
        translation: CGPoint,
        safeAreaTop: CGFloat = 0,
        screenHeight: CGFloat = 0,
        isChromeHidden: Bool = false
    ) -> Bool {
        // 100pt 넘게 쓸어야 닫고, 왼쪽 40pt 안에서 시작한 것만 가장자리로 칩니다.
        let closeDistance: CGFloat = 100
        let edgeWidth: CGFloat = 40
        let startPoint = ViewerChromeSwipePoint(x: Double(start.x), y: Double(start.y))
        let inTopZone = ViewerChromeSwipe.isInTopZone(start: startPoint, safeAreaTop: Double(safeAreaTop))
        let showsChrome = isChromeHidden
            && ViewerChromeSwipe.isInShowZone(
                start: startPoint,
                safeAreaTop: Double(safeAreaTop),
                screenHeight: Double(screenHeight)
            )
        let isDownward = !inTopZone && !showsChrome
            && translation.y > closeDistance
            && translation.y > abs(translation.x) * 1.5
        let isFromLeftEdge = start.x < edgeWidth
            && translation.x > closeDistance && translation.x > abs(translation.y) * 1.5
        return isDownward || isFromLeftEdge
    }

    @objc private func didTap() {
        onTap()
    }

    @objc private func didPan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            // 시작점을 창 좌표로 기억해 화면 위쪽 영역인지 판단합니다.
            let translation = recognizer.translation(in: nil)
            let location = recognizer.location(in: nil)
            panStart = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            panStartedWithChromeHidden = isChromeHidden
        case .ended, .cancelled:
            // 화면이 손가락을 따라 움직여도 거리가 줄지 않게 창 기준으로 잽니다.
            let window = recognizer.view?.window
            let safeAreaTop = window?.safeAreaInsets.top ?? 0
            let screenHeight = window?.bounds.height ?? 0
            let translation = recognizer.translation(in: nil)
            if Self.closes(
                start: panStart,
                translation: translation,
                safeAreaTop: safeAreaTop,
                screenHeight: screenHeight,
                isChromeHidden: panStartedWithChromeHidden
            ) {
                onClose()
            }
        default:
            break
        }
    }

    @objc private func didHold(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began: onHoldChanged(true)
        case .ended, .cancelled, .failed: onHoldChanged(false)
        default: break
        }
    }

    @objc private func didPinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .changed: onPinch(Double(recognizer.scale), false)
        case .ended, .cancelled, .failed: onPinch(Double(recognizer.scale), true)
        default: break
        }
    }

    public func gestureRecognizer(
        _: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
    ) -> Bool {
        true
    }

    /// 재생 단추나 막대를 만진 것은 화면을 만진 것으로 치지 않습니다.
    public func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view {
            if current is UIControl {
                return false
            }
            view = current.superview
        }
        return true
    }
}
