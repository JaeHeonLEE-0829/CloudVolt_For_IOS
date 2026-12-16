/// 같은 폴더 음악의 재생 순서입니다.
public struct MusicQueue: Equatable, Sendable {
    public enum RepeatMode: CaseIterable, Sendable {
        case off
        case all
        case one
    }

    public private(set) var currentID: String
    public private(set) var isShuffled = false
    public var repeatMode = RepeatMode.off

    private let folderOrder: [String]
    private var order: [String]

    /// 목록에 없는 곡을 시작 곡으로 주면 그 곡만 재생합니다.
    public init(ids: [String], currentID: String) {
        folderOrder = ids.contains(currentID) ? ids : [currentID]
        order = folderOrder
        self.currentID = currentID
    }

    /// 지금 곡은 그대로 두고 나머지 순서만 섞거나 폴더 순서로 되돌립니다.
    public mutating func setShuffled(_ shuffled: Bool) {
        isShuffled = shuffled
        order = shuffled
            ? [currentID] + folderOrder.filter { $0 != currentID }.shuffled()
            : folderOrder
    }

    /// 다음 곡으로 옮깁니다. 더 없으면 그대로 두고 `false`를 돌려줍니다.
    ///
    /// `automatic`은 곡이 끝나서 넘어가는 경우입니다. 한 곡 반복은 이때만 적용합니다.
    public mutating func advance(automatic: Bool) -> Bool {
        if automatic, repeatMode == .one {
            return true
        }
        return move(by: 1)
    }

    /// 이전 곡으로 옮깁니다. 더 없으면 그대로 두고 `false`를 돌려줍니다.
    public mutating func goBack() -> Bool {
        move(by: -1)
    }

    private mutating func move(by step: Int) -> Bool {
        guard let index = order.firstIndex(of: currentID) else {
            return false
        }
        var target = index + step
        if !order.indices.contains(target) {
            guard repeatMode != .off else {
                return false
            }
            target = step > 0 ? 0 : order.count - 1
        }
        currentID = order[target]
        return true
    }
}
