import Foundation

// MARK: - 재생 세션 세대(토큰)

/// 재생 세션 한 세대를 가리키는 토큰입니다.
///
/// 항목 ID와 세대 번호가 한 쌍으로 맞아야만 지금 세션의 콜백으로 인정합니다.
/// PiP 복귀·시간 관찰·길이 알림처럼 늦게 도착할 수 있는 모든 콜백이 이 토큰을 들고 와,
/// 항목이 바뀌었거나 다시 묶인 뒤에는 현재 뷰 모델 상태를 건드리지 못하게 합니다.
public struct PlaybackSessionToken: Equatable, Hashable, Sendable {
    public let itemID: String
    public let generation: Int

    public init(itemID: String, generation: Int) {
        self.itemID = itemID
        self.generation = generation
    }
}

/// 지금 재생 중인 항목과 세대를 관리하고, 오래된 세션의 콜백을 걸러 냅니다.
public struct PlaybackSessionGuard: Equatable, Sendable {
    /// 지금 열려 있는 항목 ID입니다. 뷰어가 닫혀 있으면 `nil`입니다.
    public private(set) var currentItemID: String?
    /// 항목이 바뀌거나 다시 묶일 때마다 1씩 오르는 세대 번호입니다.
    public private(set) var generation: Int = 0

    public init() {}

    /// 지금 유효한 세션 토큰입니다. 열린 항목이 없으면 `nil`입니다.
    public var currentToken: PlaybackSessionToken? {
        guard let currentItemID else {
            return nil
        }
        return PlaybackSessionToken(itemID: currentItemID, generation: generation)
    }

    /// 새 항목을 열거나 항목을 넘길 때 새 세대를 엽니다. 이전 세대 토큰은 모두 무효가 됩니다.
    @discardableResult
    public mutating func begin(itemID: String?) -> PlaybackSessionToken? {
        generation &+= 1
        currentItemID = itemID
        return currentToken
    }

    /// 같은 항목을 다시 묶을 때(화질 변경·재동기화·자가 복구) 새 세대를 엽니다.
    @discardableResult
    public mutating func renew() -> PlaybackSessionToken? {
        guard currentItemID != nil else {
            return nil
        }
        generation &+= 1
        return currentToken
    }

    /// 뷰어를 닫거나 재생을 끝낼 때 모든 토큰을 무효로 만듭니다.
    public mutating func invalidate() {
        generation &+= 1
        currentItemID = nil
    }

    /// 토큰이 지금 세대인지 여부입니다.
    public func isCurrent(_ token: PlaybackSessionToken?) -> Bool {
        guard let token, let current = currentToken else {
            return false
        }
        return token == current
    }

    /// 토큰과 항목 ID가 모두 지금 세션과 맞는지 여부입니다.
    public func isCurrent(_ token: PlaybackSessionToken?, itemID: String?) -> Bool {
        isCurrent(token) && itemID == currentItemID
    }
}

// MARK: - 재생 상태 자가 점검(플랜 B)

/// 재생 문제를 감지한 이유입니다.
public enum PlaybackRecoveryReason: String, CaseIterable, Equatable, Sendable {
    /// 사용자가 "재생 문제 복구"를 눌렀습니다.
    case userRequested
    /// 이전 항목·이전 세대의 플레이어나 콜백입니다.
    case staleSession
    /// 플레이어가 실제로 들고 있는 영상 자산이 묶어 둔 주소와 다릅니다.
    case itemMismatch
    /// 지금 항목의 스트림 주소와 플레이어에 묶인 주소가 다릅니다.
    case streamMismatch
    /// 재생 시간이 유한한 수가 아니거나 음수입니다(NaN 포함).
    case invalidTime
    /// 재생 시간이 영상 길이를 크게 벗어났습니다.
    case outOfRangeTime
    /// 화면 속 화면에서 복귀한 직후 위치가 비정상적으로 뛰었습니다.
    case restoreJump
    /// 화면 속 화면 안전 모드에서 PiP가 끝난 뒤 깨끗하게 다시 묶습니다.
    case pictureInPictureSafeMode

    public var koreanTitle: String {
        switch self {
        case .userRequested: "수동 복구"
        case .staleSession: "이전 재생 세션"
        case .itemMismatch: "재생 항목 불일치"
        case .streamMismatch: "스트림 주소 불일치"
        case .invalidTime: "잘못된 재생 시간"
        case .outOfRangeTime: "재생 길이를 벗어난 시간"
        case .restoreJump: "화면 속 화면 복귀 뒤 위치 어긋남"
        case .pictureInPictureSafeMode: "화면 속 화면 안전 모드 재연결"
        }
    }
}

/// 자가 점검 결과에 따라 플레이어·뷰 모델을 어떻게 할지 정한 처리입니다.
public enum PlaybackHealthDecision: Equatable, Sendable {
    /// 문제가 없습니다.
    case healthy
    /// 더 이상 현재 세션이 아닌 플레이어이므로 소리를 멈추고 놓기만 합니다.
    case releaseStale(reason: PlaybackRecoveryReason)
    /// 잘못된 재생을 멈추고 신뢰하는 위치로 다시 맞춥니다.
    case resync(reason: PlaybackRecoveryReason, position: TimeInterval)
    /// 잘못된 재생을 멈추고 현재 항목·위치로 플레이어를 완전히 새로 묶습니다.
    case rebind(reason: PlaybackRecoveryReason, position: TimeInterval)
}

/// 플레이어가 어떤 항목·세션·주소에 묶여 있는지, 알려 온 재생 시간이 정상인지 판정합니다.
public enum PlaybackHealthEvaluator {
    /// 끝에서 이만큼(초) 안쪽은 정상 재생으로 봅니다.
    public static let endTolerance: TimeInterval = 0.25
    /// PiP 복귀 직후 이만큼 넘게 움직였으면 흔들림으로 볼지 판단하는 최소 여유(초)입니다.
    public static let restoreJumpTolerance: TimeInterval = 3
    /// 마지막 동기화 뒤 지난 시간에 곱해 정상 이동으로 허용할 비율입니다.
    public static let restoreJumpRateFactor: TimeInterval = 1.5

    /// 플레이어·세션·주소가 지금 항목과 맞는지 확인합니다.
    ///
    /// - 이전 세대 토큰이거나 항목 ID가 다르면 `.releaseStale`
    /// - 플레이어 자산 주소가 묶어 둔 주소와 다르면 `.rebind(.itemMismatch)`
    /// - 지금 스트림 주소가 묶어 둔 주소와 다르면 `.rebind(.streamMismatch)`
    public static func evaluateBinding( // swiftlint:disable:this function_parameter_count
        currentToken: PlaybackSessionToken?,
        currentItemID: String?,
        currentURL: URL?,
        boundToken: PlaybackSessionToken?,
        boundItemID: String?,
        boundURL: URL?,
        playerAssetURL: URL?,
        viewModelPosition: TimeInterval,
        duration: TimeInterval
    ) -> PlaybackHealthDecision {
        guard let currentToken, let boundToken, currentToken == boundToken,
              let currentItemID, boundItemID == currentItemID
        else {
            return .releaseStale(reason: .staleSession)
        }
        let target = clampedPosition(viewModelPosition, duration: duration)
        if let playerAssetURL, let boundURL, playerAssetURL != boundURL {
            return .rebind(reason: .itemMismatch, position: target)
        }
        if let currentURL, let boundURL, currentURL != boundURL {
            return .rebind(reason: .streamMismatch, position: target)
        }
        return .healthy
    }

    /// 플레이어가 알려 준 시간이 정상인지, PiP 복귀 직후 비정상 점프인지 판정합니다.
    ///
    /// - `NaN`·무한·음수는 `.resync(.invalidTime)`
    /// - 길이를 0.25초 넘게 벗어나면 `.resync(.outOfRangeTime)`
    /// - `justRestoredFromPiP`이고 마지막 위치에서 `경과 시간 × 배속 + 여유` 넘게 뛰었으면 `.resync(.restoreJump)`
    public static func evaluateTimeline( // swiftlint:disable:this function_parameter_count
        position: TimeInterval,
        duration: TimeInterval,
        lastKnownPosition: TimeInterval,
        rate: TimeInterval,
        elapsedSinceLastSync: TimeInterval,
        justRestoredFromPiP: Bool
    ) -> PlaybackHealthDecision {
        let safeTarget = clampedPosition(lastKnownPosition, duration: duration)
        guard position.isFinite, position >= 0 else {
            return .resync(reason: .invalidTime, position: safeTarget)
        }
        if duration.isFinite, duration > 0, position > duration + endTolerance {
            return .resync(reason: .outOfRangeTime, position: safeTarget)
        }
        if justRestoredFromPiP, duration.isFinite, duration > 0 {
            let elapsed = elapsedSinceLastSync.isFinite ? max(0, elapsedSinceLastSync) : 0
            let safeRate = rate.isFinite ? max(0.5, rate) : 1
            let allowed = max(restoreJumpTolerance, safeRate * (elapsed + restoreJumpRateFactor))
            if (position - lastKnownPosition).magnitude > allowed {
                return .resync(reason: .restoreJump, position: safeTarget)
            }
        }
        return .healthy
    }

    /// 길이 안으로 보정한 위치입니다. 길이를 모르면 음수만 0으로 맞춥니다.
    public static func clampedPosition(_ position: TimeInterval, duration: TimeInterval) -> TimeInterval {
        guard position.isFinite else {
            return 0
        }
        let base = max(0, position)
        guard duration.isFinite, duration > 0 else {
            return base
        }
        return min(base, duration)
    }
}

// MARK: - 화면 속 화면(PiP) 생명 주기 세션

/// AVKit이 알려 주는 화면 속 화면 생명 주기 사건입니다.
public enum PictureInPictureLifecycleEvent: Equatable, Sendable {
    case willStart
    case didStart
    case willStop
    case didStop
    case failedToStart
}

/// PiP 단추를 눌렀을 때 해야 할 일입니다.
public enum PictureInPictureToggleAction: Equatable, Sendable {
    /// PiP를 시작합니다.
    case start
    /// 아직 시작 전인 요청을 취소합니다.
    case cancelPendingStart
    /// 떠 있는 PiP를 끝냅니다.
    case stop
    /// 연결된 컨트롤러가 없어 아무것도 할 수 없습니다.
    case unavailable
}

/// PiP 컨트롤러 한 세대의 상태와 사건 필터입니다.
///
/// 컨트롤러를 새로 만들거나 떼어 낼 때마다 세대가 올라가, 이전 컨트롤러에서 늦게 도착한
/// 시작·종료·복귀 알림이 새 세션의 상태를 덮어쓰지 못합니다. 빠르게 여러 번 누를 때도
/// 시작 요청이 겹치지 않게 합니다.
public struct PictureInPictureSession: Equatable, Sendable {
    /// 지금 컨트롤러의 세대 번호입니다. `attach`·`rebind`·`invalidate`·`detach`마다 오릅니다.
    public private(set) var generation: Int = 0
    /// PiP 창이 실제로 떠 있는지 여부입니다(AVKit의 didStart~didStop 사이).
    public private(set) var isActive = false
    /// 시작을 요청했고 아직 didStart·실패 알림을 받지 못한 상태입니다.
    public private(set) var isStarting = false
    /// 컨트롤러가 레이어·플레이어에 연결되어 있는지 여부입니다.
    public private(set) var hasController = false
    /// 이 컨트롤러가 묶인 재생 세션 토큰입니다(있으면).
    public private(set) var boundToken: PlaybackSessionToken?
    /// 시작 중에 사용자가 다시 눌러 취소했는데, AVKit이 이미 시작해 버린 경우 didStart 직후 바로 멈춥니다.
    public private(set) var pendingStopAfterStart = false

    public init() {}

    /// 새 컨트롤러를 레이어·플레이어에 연결합니다. 세대가 올라가 이전 컨트롤러의 늦은 콜백은 무시됩니다.
    @discardableResult
    public mutating func attach(token: PlaybackSessionToken?) -> Int {
        generation &+= 1
        hasController = true
        boundToken = token
        isActive = false
        isStarting = false
        pendingStopAfterStart = false
        return generation
    }

    /// 컨트롤러를 완전히 떼어 냅니다. 이후 어떤 콜백도 받지 않습니다.
    public mutating func detach() {
        generation &+= 1
        hasController = false
        boundToken = nil
        isActive = false
        isStarting = false
        pendingStopAfterStart = false
    }

    /// 컨트롤러 연결은 유지한 채 세대만 올리고 상태를 비웁니다(늦은 콜백 무효화).
    public mutating func invalidate() {
        generation &+= 1
        isActive = false
        isStarting = false
        pendingStopAfterStart = false
    }

    /// 같은 컨트롤러를 새 항목·새 플레이어 세션에 다시 묶습니다.
    @discardableResult
    public mutating func rebind(token: PlaybackSessionToken?) -> Int {
        generation &+= 1
        hasController = true
        boundToken = token
        isActive = false
        isStarting = false
        pendingStopAfterStart = false
        return generation
    }

    /// PiP 단추를 눌렀을 때 할 일을 정합니다. 빠른 연속 누르기에서 시작 요청이 겹치지 않습니다.
    public mutating func toggle() -> PictureInPictureToggleAction {
        guard hasController else {
            return .unavailable
        }
        if isActive {
            return .stop
        }
        if isStarting {
            isStarting = false
            pendingStopAfterStart = true
            return .cancelPendingStart
        }
        isStarting = true
        pendingStopAfterStart = false
        return .start
    }

    /// `toggle()`이 `.cancelPendingStart`를 돌려준 뒤 AVKit이 늦게 시작을 완료했을 때,
    /// 그 직후 바로 PiP를 멈춰야 하는지 한 번만 돌려줍니다.
    public mutating func takeStopAfterStartIfNeeded() -> Bool {
        guard pendingStopAfterStart else {
            return false
        }
        pendingStopAfterStart = false
        return true
    }

    /// 시작을 기다리다 시간이 다 되어 포기하거나 취소했을 때 시작 중 표시를 내립니다.
    public mutating func cancelStart() {
        isStarting = false
    }

    /// AVKit이 알려 준 사건을 받습니다. 세대가 다르거나 컨트롤러가 없으면 `false`입니다.
    @discardableResult
    public mutating func receive(_ event: PictureInPictureLifecycleEvent, generation: Int) -> Bool {
        guard generation == self.generation, hasController else {
            return false
        }
        switch event {
        case .willStart:
            isStarting = true
        case .didStart:
            isStarting = false
            isActive = true
        case .willStop:
            break
        case .didStop, .failedToStart:
            isStarting = false
            isActive = false
            pendingStopAfterStart = false
        }
        return true
    }

    /// 복귀 요청을 받아들여도 되는지 판단합니다. 세대와 컨트롤러가 맞고, 묶인 재생 세션도
    /// 아직 현재일 때만 받아들입니다. 이전 항목·이전 세션의 PiP 복귀는 거절해야 합니다.
    public func acceptsRestore(generation: Int, tokenMatchesCurrent: Bool) -> Bool {
        generation == self.generation && hasController && tokenMatchesCurrent && isActive
    }
}

// MARK: - 영상 표면(레이어) 생명 주기

/// 앱이 앞뒤로 오가거나 PiP가 시작·종료될 때 영상 레이어에 전달하는 사건입니다.
public enum VideoSurfaceEvent: Equatable, Sendable {
    case enteredBackground
    case willEnterForeground
    case becameActive
    case pictureInPictureWillStart
    case pictureInPictureDidStart
    case pictureInPictureDidStop
    case recoveryRequested
}

/// 영상 레이어(`AVPlayerLayer`)의 플레이어 연결에 대해 해야 할 일입니다.
public enum VideoSurfaceAction: Equatable, Sendable {
    case none
    /// `playerLayer.player = nil`로 떼어 냅니다. AVPlayer는 오디오를 계속 재생합니다.
    case detachPlayer
    /// `playerLayer.player = player`로 다시 붙이고 레이아웃을 갱신합니다.
    case attachPlayer
    /// 다시 붙이고 PiP 컨트롤러 연결도 새로 맞춥니다(플랜 B 복구).
    case attachPlayerAndRefreshPictureInPicture
}

/// 배경 전환과 PiP가 서로 꼬이지 않게 영상 레이어 연결을 관리하는 상태 기계입니다.
///
/// 핵심 규칙:
/// - 배경으로 갈 때 PiP가 떠 있지 않으면 레이어에서 플레이어를 떼어 낸다
///   (AVPlayer는 `audiovisualBackgroundPlaybackPolicy = .continuesIfPossible`로 오디오만 계속 재생).
/// - PiP가 떠 있거나 PiP가 시작되면 레이어에 플레이어를 붙여 둔다(떼면 PiP 영상이 끊김).
/// - 배경 중에 PiP가 끝나면 다시 떼고, 앞으로 나오면 다시 붙인다.
/// - 복구 요청(플랜 B)은 상태와 관계없이 다시 붙이고 PiP 연결도 새로 맞춘다.
public struct VideoSurfaceState: Equatable, Sendable {
    public private(set) var isInBackground = false
    public private(set) var isPlayerDetached = false
    public private(set) var isPictureInPictureActive = false

    public init() {}

    public mutating func handle(_ event: VideoSurfaceEvent, hasPlayer: Bool = true) -> VideoSurfaceAction {
        switch event {
        case .enteredBackground:
            handleEnteredBackground(hasPlayer: hasPlayer)
        case .willEnterForeground, .becameActive:
            handleForeground(hasPlayer: hasPlayer)
        case .pictureInPictureWillStart, .pictureInPictureDidStart:
            handlePictureInPictureStart(hasPlayer: hasPlayer)
        case .pictureInPictureDidStop:
            handlePictureInPictureStop(hasPlayer: hasPlayer)
        case .recoveryRequested:
            handleRecovery(hasPlayer: hasPlayer)
        }
    }

    private mutating func handleEnteredBackground(hasPlayer: Bool) -> VideoSurfaceAction {
        isInBackground = true
        guard hasPlayer, !isPictureInPictureActive, !isPlayerDetached else {
            return .none
        }
        isPlayerDetached = true
        return .detachPlayer
    }

    private mutating func handleForeground(hasPlayer: Bool) -> VideoSurfaceAction {
        isInBackground = false
        // PiP가 떠 있으면 이미 레이어에 붙어 있으므로 건드리지 않습니다.
        guard !isPictureInPictureActive, hasPlayer, isPlayerDetached else {
            return .none
        }
        isPlayerDetached = false
        return .attachPlayer
    }

    private mutating func handlePictureInPictureStart(hasPlayer: Bool) -> VideoSurfaceAction {
        isPictureInPictureActive = true
        // 배경에서 레이어를 떼어 둔 뒤 AVKit이 뒤늦게 PiP를 시작했다면 영상을 보여 줄 레이어를
        // 다시 붙여야 PiP가 빈 화면이 되지 않습니다.
        guard isPlayerDetached, hasPlayer else {
            return .none
        }
        isPlayerDetached = false
        return .attachPlayer
    }

    private mutating func handlePictureInPictureStop(hasPlayer: Bool) -> VideoSurfaceAction {
        isPictureInPictureActive = false
        // 아직 배경이면 영상 표면을 다시 떼어 오디오만 남깁니다.
        guard isInBackground, hasPlayer, !isPlayerDetached else {
            return .none
        }
        isPlayerDetached = true
        return .detachPlayer
    }

    private mutating func handleRecovery(hasPlayer: Bool) -> VideoSurfaceAction {
        guard hasPlayer else {
            return .none
        }
        isPlayerDetached = false
        return .attachPlayerAndRefreshPictureInPicture
    }

    /// 플레이어 인스턴스가 바뀔 때(화질 변경·재바인딩) 레이어에 어떻게 붙일지 정합니다.
    public mutating func handlePlayerReplaced(hasPlayer: Bool) -> VideoSurfaceAction {
        guard hasPlayer else {
            isPlayerDetached = false
            return .none
        }
        if isInBackground, !isPictureInPictureActive {
            isPlayerDetached = true
            return .detachPlayer
        }
        isPlayerDetached = false
        return .attachPlayer
    }
}
