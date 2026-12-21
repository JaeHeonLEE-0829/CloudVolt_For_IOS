/// 화면 위의 한 점이나 손가락이 움직인 거리입니다(단위 pt, 화면 좌표).
///
/// `VaultCore`는 Apple 전용 `CoreGraphics` 없이 모든 플랫폼에서 시험되므로
/// `CGPoint` 대신 이 값을 씁니다. 화면 계층이 `CGPoint`에서 바꿔 넘깁니다.
public struct ViewerChromeSwipePoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// 미디어 뷰어 위쪽 막대(닫기·파일명·툴바)를 손가락으로 쓸어 숨기거나 보이는 동작입니다.
///
/// 화면 맨 위 영역에서 시작한 세로 쓸기만 받습니다. 위로 쓸면 보이는 막대를 숨기고,
/// 아래로 쓸면 숨긴 막대를 다시 보여 줍니다. 사진이 확대되어 있으면 사진 이동에 맡기고
/// 이 동작을 받지 않습니다.
public enum ViewerChromeSwipe: Equatable, Sendable {
    /// 막대를 숨깁니다.
    case hide
    /// 숨긴 막대를 다시 보여 줍니다.
    case show
    /// 이 쓸기로는 바꾸지 않습니다.
    case none

    /// 위쪽 막대 영역에 더 여유를 주는 높이(pt)입니다(내비게이션 막대 높이 포함).
    public static let barAllowance: Double = 64
    /// 쓸었다고 인정할 최소 세로 이동 거리(pt)입니다.
    public static let minimumDistance: Double = 24
    /// 세로 쓸기로 보려면 가로 이동보다 이만큼 커야 합니다.
    public static let verticalDominance: Double = 1.5

    /// 안전 영역 위쪽 높이에 막대 높이를 더한 손잡이 영역 높이입니다.
    public static func topZoneHeight(safeAreaTop: Double) -> Double {
        max(0, safeAreaTop) + barAllowance
    }

    /// 화면 맨 위에서 시작한 손길인지 여부입니다(좌표는 화면 기준, y가 아래로 증가).
    public static func isInTopZone(start: ViewerChromeSwipePoint, safeAreaTop: Double) -> Bool {
        start.y >= 0 && start.y <= topZoneHeight(safeAreaTop: safeAreaTop)
    }

    /// 손가락을 댄 위치와 움직인 거리로 위쪽 막대를 어떻게 할지 정합니다.
    ///
    /// - Parameters:
    ///   - start: 손가락을 댄 지점(화면 기준).
    ///   - translation: 손가락이 움직인 거리(오른쪽·아래쪽이 +).
    ///   - safeAreaTop: 화면 위쪽 안전 영역 높이입니다.
    ///   - isChromeHidden: 지금 위쪽 막대가 숨겨져 있는지 여부입니다.
    ///   - isZoomed: 사진을 확대해 보고 있는지 여부입니다.
    /// - Returns: `.hide`, `.show` 또는 바꾸지 않을 때 `.none`입니다.
    public static func action(
        start: ViewerChromeSwipePoint,
        translation: ViewerChromeSwipePoint,
        safeAreaTop: Double,
        isChromeHidden: Bool,
        isZoomed: Bool = false
    ) -> ViewerChromeSwipe {
        guard !isZoomed,
              isInTopZone(start: start, safeAreaTop: safeAreaTop),
              abs(translation.y) >= minimumDistance,
              abs(translation.y) > abs(translation.x) * verticalDominance
        else {
            return .none
        }
        if translation.y < 0, !isChromeHidden {
            return .hide
        }
        if translation.y > 0, isChromeHidden {
            return .show
        }
        return .none
    }
}
