import Foundation

// MARK: - 갤러리 페이지 쓸기 판정

/// 갤러리 `TabView(.page)`에서 손가락으로 넘긴 페이지 방향입니다.
public enum GallerySwipeDirection: Equatable, Sendable {
    /// 왼쪽으로 쓸어 다음 페이지로 넘겼습니다.
    case next
    /// 오른쪽으로 쓸어 이전 페이지로 넘겼습니다.
    case previous
}

/// 페이지 넘김 스크롤 뷰의 손가락 이동에서 페이지 넘김 방향을 판정합니다.
///
/// `TabView(selection:)`은 화면이 사라지거나 크기가 바뀌는 순간 사용자가 넘기지 않았는데도
/// 선택 값을 이웃 페이지로 되돌려 쓰는 일이 있습니다(1.0.14 실기기: 작은 화면으로 내리자
/// 다른 영상으로 바뀜). 그래서 선택 값 변화를 그대로 믿지 않고, 실제 가로 쓸기가 있었고
/// 그 방향의 이웃 페이지일 때만 항목 전환으로 받아들입니다(`GallerySwipeGate`).
/// 1.0.16부터 갤러리는 `TabView(.page)`를 쓰지 않고 현재 페이지 하나만 마운트하며,
/// 가로 쓸기를 직접 받아 `MediaViewModel.swipeGallery(_:)`로 이웃 페이지에만 옮깁니다.
public enum GallerySwipeDetector {
    /// 가로 쓸기로 인정하는 최소 이동 거리(페이지 폭 대비 비율)입니다.
    public static let minimumTranslationFraction: Double = 0.2
    /// 짧게 툭 밀어 넘기는 쓸기(flick)로 인정하는 최소 가로 속도(pt/s)입니다.
    public static let minimumFlingSpeed: Double = 450
    /// 가로 이동이 세로 이동보다 이 배수 이상 커야 페이지 쓸기로 봅니다.
    public static let horizontalDominance: Double = 1.5

    /// 손가락이 움직이기 시작할 때 페이지 넘김 인식기를 시작할 만한 가로 쓸기인지 판정합니다.
    ///
    /// 세로 쓸기(동영상 닫기·위쪽 막대 꺼내기)와 확대한 사진 옮기기를 방해하지 않도록
    /// 가로 이동이 세로 이동보다 큰 경우에만 시작합니다. 최종 페이지 넘김 여부와 방향은
    /// 손을 뗀 뒤 `direction(translation:velocity:pageWidth:)`로 다시 판정합니다.
    public static func shouldBegin(
        translation: ViewerChromeSwipePoint,
        velocity: ViewerChromeSwipePoint = ViewerChromeSwipePoint(x: 0, y: 0)
    ) -> Bool {
        let horizontalDrag = abs(translation.x) >= 6 && abs(translation.x) > abs(translation.y)
        let horizontalFling = abs(velocity.x) >= 120 && abs(velocity.x) > abs(velocity.y)
        return horizontalDrag || horizontalFling
    }

    /// 손가락 이동과 속도에서 페이지 넘김 방향을 정합니다. 페이지 쓸기가 아니면 `nil`입니다.
    ///
    /// - 손닿은 곳에서 페이지 폭의 20% 이상 가로로 끌었거나,
    /// - 페이지 폭보다 짧아도 가로로 빠르게 밀어 넘겼고(초당 450pt 이상),
    /// - 두 경우 모두 가로 이동이 세로 이동의 1.5배를 넘을 때만 받아들입니다.
    public static func direction(
        translation: ViewerChromeSwipePoint,
        velocity: ViewerChromeSwipePoint = ViewerChromeSwipePoint(x: 0, y: 0),
        pageWidth: Double
    ) -> GallerySwipeDirection? {
        guard pageWidth.isFinite, pageWidth > 0 else {
            return nil
        }
        let dragged = abs(translation.x) >= pageWidth * minimumTranslationFraction
            && abs(translation.x) >= abs(translation.y) * horizontalDominance
        let flung = abs(velocity.x) >= minimumFlingSpeed
            && abs(velocity.x) >= abs(velocity.y) * horizontalDominance
            && translation.x * velocity.x >= 0
        guard dragged || flung else {
            return nil
        }
        let horizontal = abs(translation.x) > 0 ? translation.x : velocity.x
        return horizontal < 0 ? .next : .previous
    }
}

// MARK: - 갤러리 선택 값 문(Gate)

/// 사용자가 실제로 페이지를 쓴 뒤에 도착한 선택 값 변화만 통과시키는 문입니다.
///
/// 문은 손가락 쓸기가 끝날 때 방향과 함께 열리고, 그 방향의 **바로 이웃 페이지**로 가는
/// 선택 값 변화 하나만 소비한 뒤 닫힙니다. 문이 닫혀 있을 때 오는 선택 값 변화
/// (화면 전환·크기 변화 때 프레임워크가 되돌려 쓰는 값)는 모두 버립니다.
public struct GallerySwipeGate: Equatable, Sendable {
    /// 문을 연 뒤 이 시간(초) 안에 도착한 선택 값 변화만 사용자 쓸기의 결과로 봅니다.
    public let validity: TimeInterval
    /// 지금 문을 연 쓸기 방향입니다. 닫혀 있으면 `nil`입니다.
    public private(set) var armedDirection: GallerySwipeDirection?
    /// 문을 연 시각입니다.
    public private(set) var armedAt: Date?

    public init(validity: TimeInterval = 1.5) {
        self.validity = validity
    }

    /// 문이 열려 있는지 여부입니다.
    public var isArmed: Bool {
        armedDirection != nil
    }

    /// 손가락 페이지 쓸기가 끝났을 때 방향과 함께 문을 엽니다.
    public mutating func arm(_ direction: GallerySwipeDirection, at now: Date) {
        armedDirection = direction
        armedAt = now
    }

    /// 문을 닫습니다. 작은 화면으로 내리거나 뷰어를 닫을 때, 선택 값이 바뀐 뒤 부릅니다.
    public mutating func clear() {
        armedDirection = nil
        armedAt = nil
    }

    /// 이 선택 값 변화를 사용자 쓸기의 결과로 받아들일 수 있는지 여부입니다. 문은 소비하지 않습니다.
    public func accepts(targetIndex: Int, currentIndex: Int, now: Date) -> Bool {
        guard let direction = armedDirection, let armedAt else {
            return false
        }
        let elapsed = now.timeIntervalSince(armedAt)
        guard elapsed >= 0, elapsed <= validity else {
            return false
        }
        switch direction {
        case .next:
            return targetIndex == currentIndex + 1
        case .previous:
            return targetIndex == currentIndex - 1
        }
    }

    /// 받아들이고 문을 닫습니다. 실제 항목 전환은 한 번만 일어납니다.
    @discardableResult
    public mutating func consume(targetIndex: Int, currentIndex: Int, now: Date) -> Bool {
        guard accepts(targetIndex: targetIndex, currentIndex: currentIndex, now: now) else {
            return false
        }
        clear()
        return true
    }
}

// MARK: - 재생 시작 실패 분류와 재시도

/// 재생 시작(길이 읽기)이 실패했을 때 다음에 할 일입니다.
public enum PlaybackStartRetryAction: Equatable, Sendable {
    /// 잠시 뒤 다시 시도합니다.
    case retry(after: TimeInterval)
    /// 다시 시도해도 실패했습니다. 이제 사용자에게 알립니다.
    case reportFailure
    /// 취소로 인한 정상 종료입니다. 알리지 않고 멈춥니다.
    case giveUpSilently
}

/// 재생 준비가 일시적으로 실패했을 때 다시 시도할 시점과, 정말 실패했는지를 정합니다.
///
/// 스트림 서버가 바뀌거나 앱이 앞뒤로 오가는 순간 AVFoundation의 첫 자산 읽기가
/// 일시적으로 실패할 수 있습니다. 한 번 실패를 곧바로 사용자 오류 창으로 띄우지 않고
/// 몇 번 다시 시도한 뒤, 현재 세션에서 끝내 실패했을 때만 알립니다.
public struct PlaybackStartRetry: Equatable, Sendable {
    /// 처음부터 다시 시도까지 포함한 최대 시도 횟수입니다.
    public static let maximumAttempts = 3
    /// n번째 시도가 실패한 뒤 다시 시도까지 기다리는 시간(초)입니다.
    public static func delay(afterFailedAttempt attempt: Int) -> TimeInterval {
        attempt <= 1 ? 0.35 : 0.8
    }

    /// 지금까지 실패한 횟수입니다.
    public private(set) var failedAttempts = 0

    public init() {}

    /// 시도 하나가 오류로 끝났을 때 다음 할 일을 정합니다.
    public mutating func recordFailure(domain: String, code: Int) -> PlaybackStartRetryAction {
        if PlaybackFailurePolicy.isCancellation(domain: domain, code: code) {
            return .giveUpSilently
        }
        failedAttempts += 1
        guard failedAttempts < Self.maximumAttempts else {
            return .reportFailure
        }
        return .retry(after: Self.delay(afterFailedAttempt: failedAttempts))
    }
}

/// 재생 오류 영역·코드를 분류합니다.
public enum PlaybackFailurePolicy {
    /// `NSURLErrorDomain`입니다.
    public static let urlErrorDomain = "NSURLErrorDomain"
    /// `NSURLErrorCancelled`(-999)입니다.
    public static let cancelledCode = -999
    /// `NSURLErrorTimedOut`(-1001)입니다.
    public static let timedOutCode = -1_001
    /// `NSURLErrorCannotConnectToHost`(-1004)입니다.
    public static let cannotConnectCode = -1_004
    /// `NSURLErrorNetworkConnectionLost`(-1005)입니다.
    public static let connectionLostCode = -1_005

    /// 취소로 봐야 하는 오류인지 여부입니다(사용자가 화면을 넘기거나 뷰가 사라져 생긴 정상 취소).
    public static func isCancellation(domain: String, code: Int) -> Bool {
        domain == urlErrorDomain && code == cancelledCode
    }

    /// 연결이 잠시 끊겨 다시 시도할 가치가 있는 오류인지 여부입니다.
    public static func isTransientNetworkFailure(domain: String, code: Int) -> Bool {
        guard domain == urlErrorDomain else {
            return false
        }
        return code == timedOutCode || code == cannotConnectCode || code == connectionLostCode
    }
}
