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
/// - 숨긴 막대는 화면 위쪽 절반의 상태 표시줄 아래 어디에서든 **아래로** 쓸면 다시 보여 줍니다.
///   화면 맨 위 끝(상태 표시줄·알림 센터 가장자리)은 건드리지 않습니다.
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
    ///
    /// 세로 화면에서는 상태 표시줄(예: 59pt) 아래부터 약 160pt까지 잡아, 막대 바로
    /// 아래나 주변 빈 곳에서 시작한 위로 쓸기도 다음 페이지로 넘어가지 않게 합니다.
    public static let barAllowance: Double = 100
    /// 안전 영역이 0인 가로 화면에서도 보이는 막대 주변을 넉넉히 잡는 최소 높이(pt)입니다.
    ///
    /// 가로 화면의 위쪽 막대는 화면 맨 위 0~56pt 안팎에 있고 손가락은 막대 가장자리나
    /// 바로 아래에서 쓸기 시작할 수 있어, 막대보다 충분히 큰 100pt를 잡습니다.
    public static let minimumTopZone: Double = 100
    /// 화면 높이를 모를 때 숨긴 막대를 꺼내는 영역으로 쓰는 최소 높이(pt)입니다.
    public static let minimumShowZone: Double = 132
    /// 안전 영역 위쪽이 0인 화면(가로 등)에서도 시스템 상태 표시줄·알림 센터 가장자리
    /// 손길을 피하려고 맨 위에 비워 두는 여백(pt)입니다.
    public static let showEdgeMargin: Double = 24
    /// 숨긴 막대를 꺼내는 아래 쓸기 시작 영역은 화면 높이의 이 비율(위쪽 절반)까지입니다.
    public static let showZoneHeightRatio: Double = 0.5
    /// 숨긴 막대를 아래로 쓸어 꺼내는 쓸기로 인정할 최소 세로 이동 거리(pt)입니다.
    public static let minimumDistance: Double = 20
    /// 보이는 막대를 위로 쓸어 숨기는 쓸기로 인정할 최소 세로 이동 거리(pt)입니다.
    ///
    /// 위쪽 영역에서 손가락이 조금만 위로 움직여도(`dy < -12`) 막대를 숨겨, 그 흔들림이
    /// `TabView` 페이지 넘기기로 이어지지 않게 합니다.
    public static let hideMinimumDistance: Double = 12
    /// 막대와 복귀 손잡이의 `DragGesture`가 쓸기로 인정할 최소 세로 이동 거리(pt)입니다.
    public static let barMinimumDistance: Double = 12
    /// 보이는 막대를 위로 쓸거나 숨긴 막대를 아래로 쓸 때 허용하는 대각선 비율입니다.
    ///
    /// 세로 이동이 가로 이동의 이 비율 이상이면 손가락이 조금 옆으로 기울어도 받습니다.
    /// 예전처럼 세로가 가로보다 커야(|dy| > |dx|) 한다고 요구하면, 살짝 대각선인 위로
    /// 쓸기가 판정에서 빠져 `TabView`의 페이지 넘기기에 뺏깁니다.
    public static let diagonalRatio: Double = 0.65
    /// 막대 위 `DragGesture`가 허용하는 대각선 비율입니다.
    public static let barDiagonalRatio: Double = 0.6

    /// 안전 영역 위쪽 높이에 막대 높이를 더한, 보이는 막대 주변 영역의 높이입니다.
    public static func topZoneHeight(safeAreaTop: Double) -> Double {
        max(max(0, safeAreaTop) + barAllowance, minimumTopZone)
    }

    /// 숨긴 막대를 꺼내는 아래 쓸기 시작 영역의 **위쪽 경계**입니다.
    /// 이 경계보다 아래에서 시작해야 시스템 알림 센터를 건드리지 않습니다.
    /// 상태 표시줄이 있는 화면에서는 안전 영역 위쪽 높이 아래에서, 가로처럼 안전 영역 위쪽이
    /// 0이면 맨 위 가장자리에서 `showEdgeMargin`만큼 내려온 곳에서 시작합니다.
    public static func showZoneTopEdge(safeAreaTop: Double) -> Double {
        max(max(0, safeAreaTop), showEdgeMargin)
    }

    /// 숨긴 막대를 꺼내는 아래 쓸기 시작 영역의 **아래쪽 경계**입니다.
    /// 화면 높이의 절반(화면 중앙)까지 받습니다. 화면 높이를 모르면(0 이하) 예전처럼
    /// 위쪽 가장자리 기준(`max(안전 영역 위쪽 + 100, 132)`)으로 좁혀 잡습니다.
    public static func showZoneBottomEdge(safeAreaTop: Double, screenHeight: Double) -> Double {
        let halfHeight = max(0, screenHeight) * showZoneHeightRatio
        guard halfHeight > 0 else {
            return max(max(0, safeAreaTop) + barAllowance, minimumShowZone)
        }
        return max(halfHeight, showZoneTopEdge(safeAreaTop: safeAreaTop))
    }

    /// 화면 맨 위에서 시작한 손길인지 여부입니다(좌표는 화면 기준, y가 아래로 증가).
    public static func isInTopZone(start: ViewerChromeSwipePoint, safeAreaTop: Double) -> Bool {
        isWithin(start: start, height: topZoneHeight(safeAreaTop: safeAreaTop))
    }

    /// 숨긴 막대를 꺼내는 영역(상태 표시줄 아래 ~ 화면 위쪽 절반)에서 시작한 손길인지 여부입니다.
    public static func isInShowZone(
        start: ViewerChromeSwipePoint,
        safeAreaTop: Double,
        screenHeight: Double
    ) -> Bool {
        start.y > showZoneTopEdge(safeAreaTop: safeAreaTop)
            && start.y <= showZoneBottomEdge(safeAreaTop: safeAreaTop, screenHeight: screenHeight)
    }

    /// 지금 막대 상태에서 쓸기를 시작해도 되는 영역인지 여부입니다.
    ///
    /// 보이는 막대를 숨길 때는 막대 주변(top zone)만, 숨긴 막대를 꺼낼 때는
    /// 화면 위쪽 절반의 상태 표시줄 아래(show zone) 어디에서든 받습니다.
    public static func acceptsStart(
        start: ViewerChromeSwipePoint,
        safeAreaTop: Double,
        screenHeight: Double,
        isChromeHidden: Bool
    ) -> Bool {
        if isChromeHidden {
            return isInShowZone(start: start, safeAreaTop: safeAreaTop, screenHeight: screenHeight)
        }
        return isInTopZone(start: start, safeAreaTop: safeAreaTop)
    }

    /// 손을 대고 움직이기 시작할 때 이 쓸기로 볼지 정합니다.
    ///
    /// 지금 상태에서 의미 있는 방향(보이면 위로, 숨겼으면 아래로)으로 움직이고, 세로
    /// 이동이 가로 이동의 `diagonalRatio`(0.65) 이상이면 대각선이어도 시작합니다.
    /// 대각선 위로 쓸기를 여기서 잡아 두어야 `TabView` 페이지 넘기기에 뺏기지 않습니다.
    /// 처음 움직임(translation)이 아직 0이면 속도로 대신합니다.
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
        guard abs(dy) >= abs(dx) * diagonalRatio else {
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
    ///   - screenHeight: 화면 높이입니다. 숨긴 막대를 꺼내는 영역(위쪽 절반)을 정합니다.
    ///   - isChromeHidden: 지금 위쪽 막대가 숨겨져 있는지 여부입니다.
    ///   - isZoomed: 사진을 확대해 보고 있는지 여부입니다.
    /// - Returns: `.hide`, `.show` 또는 바꾸지 않을 때 `.none`입니다.
    ///
    /// 보이는 막대를 숨길 때는 최소 세로 이동(`hideMinimumDistance`, 12pt) 이상,
    /// 숨긴 막대를 꺼낼 때는 `minimumDistance`(20pt) 이상이고, 세로 이동이 가로 이동의
    /// `diagonalRatio`(0.65) 이상이면 손가락이 살짝 대각선이어도 바를 숨기거나 꺼냅니다.
    public static func action(
        start: ViewerChromeSwipePoint,
        translation: ViewerChromeSwipePoint,
        safeAreaTop: Double,
        screenHeight: Double,
        isChromeHidden: Bool,
        isZoomed: Bool = false
    ) -> ViewerChromeSwipe {
        let minimumVertical = isChromeHidden ? minimumDistance : hideMinimumDistance
        guard !isZoomed,
              acceptsStart(
                  start: start,
                  safeAreaTop: safeAreaTop,
                  screenHeight: screenHeight,
                  isChromeHidden: isChromeHidden
              ),
              abs(translation.y) >= minimumVertical,
              abs(translation.y) >= abs(translation.x) * diagonalRatio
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

    /// 위쪽 막대나 그 주변 스트립 위에서 시작한 쓸기를 판정합니다.
    ///
    /// 시작점이 이미 위쪽 막대 영역 안이므로 위치는 다시 보지 않고, 지금 상태에서
    /// 의미 있는 방향(보이면 위로, 숨겼으면 아래로)과 최소 거리(`barMinimumDistance`,
    /// 12pt)·대각선 허용폭(`barDiagonalRatio`, 0.6)만 봅니다. 이 판정은 막대 위에
    /// 직접 붙인 SwiftUI `DragGesture`와 숨긴 막대의 복귀 손잡이가 그대로 씁니다.
    public static func barSwipe(
        translation: ViewerChromeSwipePoint,
        isChromeHidden: Bool
    ) -> ViewerChromeSwipe {
        guard abs(translation.y) >= barMinimumDistance,
              abs(translation.y) >= abs(translation.x) * barDiagonalRatio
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
