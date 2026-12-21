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
/// - 보이는 막대는 위쪽 영역에서 **위로** 쓸면 숨깁니다.
/// - 숨긴 막대는 화면 맨 위 가장자리에서 **아래로** 쓸면 다시 보여 줍니다.
/// - 가로(안전 영역 위쪽이 0인 화면)에서도 넉넉한 높이를 씁니다. 세로는 안전 영역 위쪽
///   높이에 막대 높이를 더합니다.
/// - 사진이 확대되어 있으면 사진 이동에 맡기고 이 동작을 받지 않습니다.
public enum ViewerChromeSwipe: Equatable, Sendable {
    /// 막대를 숨깁니다.
    case hide
    /// 숨긴 막대를 다시 보여 줍니다.
    case show
    /// 이 쓸기로는 바꾸지 않습니다.
    case none

    /// 위쪽 막대 영역에 더 여유를 주는 높이(pt)입니다(내비게이션 막대 높이 포함).
    public static let barAllowance: Double = 64
    /// 안전 영역이 0인 가로 화면에서도 보이는 막대 주변을 넉넉히 잡는 최소 높이(pt)입니다.
    ///
    /// 가로 화면의 위쪽 막대는 화면 맨 위 0~56pt 안팎에 있고 손가락은 막대 가장자리나
    /// 바로 아래에서 쓸기 시작할 수 있어, 막대보다 충분히 큰 96pt를 잡습니다.
    public static let minimumTopZone: Double = 96
    /// 숨긴 막대를 꺼내기 위해 화면 맨 위 가장자리에서 아래로 쓸기 시작할 수 있는 최소 높이(pt)입니다.
    public static let minimumShowZone: Double = 132
    /// 쓸었다고 인정할 최소 세로 이동 거리(pt)입니다.
    public static let minimumDistance: Double = 20
    /// 세로 쓸기로 보려면 가로 이동보다 이만큼 커야 합니다.
    public static let verticalDominance: Double = 1.2

    /// 안전 영역 위쪽 높이에 막대 높이를 더한, 보이는 막대 주변 영역의 높이입니다.
    public static func topZoneHeight(safeAreaTop: Double) -> Double {
        max(max(0, safeAreaTop) + barAllowance, minimumTopZone)
    }

    /// 숨긴 막대를 아래로 쓸어 꺼낼 때 받는 위쪽 가장자리 영역의 높이입니다.
    /// 숨긴 뒤에는 막대가 없어 손가락이 가장자리 아래쪽에서 시작할 수 있으므로 더 넉넉합니다.
    public static func showZoneHeight(safeAreaTop: Double) -> Double {
        max(max(0, safeAreaTop) + barAllowance, minimumShowZone)
    }

    /// 화면 맨 위에서 시작한 손길인지 여부입니다(좌표는 화면 기준, y가 아래로 증가).
    public static func isInTopZone(start: ViewerChromeSwipePoint, safeAreaTop: Double) -> Bool {
        isWithin(start: start, height: topZoneHeight(safeAreaTop: safeAreaTop))
    }

    /// 숨긴 막대를 꺼내는 위쪽 가장자리 영역에서 시작한 손길인지 여부입니다.
    public static func isInShowZone(start: ViewerChromeSwipePoint, safeAreaTop: Double) -> Bool {
        isWithin(start: start, height: showZoneHeight(safeAreaTop: safeAreaTop))
    }

    /// 지금 막대 상태에서 쓸기를 시작해도 되는 위쪽 영역인지 여부입니다.
    ///
    /// 보이는 막대를 숨길 때는 막대 주변(top zone)만, 숨긴 막대를 꺼낼 때는
    /// 더 넉넉한 위쪽 가장자리(show zone)에서 받습니다.
    public static func acceptsStart(
        start: ViewerChromeSwipePoint,
        safeAreaTop: Double,
        isChromeHidden: Bool
    ) -> Bool {
        isWithin(
            start: start,
            height: isChromeHidden
                ? showZoneHeight(safeAreaTop: safeAreaTop)
                : topZoneHeight(safeAreaTop: safeAreaTop)
        )
    }

    /// 손을 대고 움직이기 시작할 때 이 쓸기로 볼지 정합니다.
    ///
    /// 세로로 더 움직인 것만 받고, 지금 상태에서 의미 있는 방향(보이면 위로, 숨겼으면
    /// 아래로)만 시작합니다. 처음 움직임(translation)이 아직 0이면 속도로 대신합니다.
    public static func begins(
        translation: ViewerChromeSwipePoint,
        velocity: ViewerChromeSwipePoint,
        isChromeHidden: Bool,
        isEnabled: Bool = true,
        isZoomed: Bool = false
    ) -> Bool {
        guard isEnabled, !isZoomed else {
            return false
        }
        let moved = abs(translation.x) + abs(translation.y) > 0
        let dx = moved ? translation.x : velocity.x
        let dy = moved ? translation.y : velocity.y
        guard abs(dy) > abs(dx) else {
            return false
        }
        return isChromeHidden ? dy > 0 : dy < 0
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
              acceptsStart(start: start, safeAreaTop: safeAreaTop, isChromeHidden: isChromeHidden),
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

    private static func isWithin(start: ViewerChromeSwipePoint, height: Double) -> Bool {
        start.y >= 0 && start.y <= height
    }
}
