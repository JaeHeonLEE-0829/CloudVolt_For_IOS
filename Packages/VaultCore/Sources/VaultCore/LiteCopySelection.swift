import Foundation

/// 동영상 재생 화질입니다. 원본과 경량 사본(720p / 480p) 중 고릅니다.
public enum PlaybackQuality: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case original
    case p720
    case p480

    /// 화질 이름입니다(짧게).
    public var koreanTitle: String {
        switch self {
        case .original: "원본"
        case .p720: "720p"
        case .p480: "480p"
        }
    }

    /// 화질 메뉴에 보여 줄 설명입니다.
    public var menuTitle: String {
        switch self {
        case .original: "원본 (4K/1080p 그대로)"
        case .p720: "720p — 더 선명하게"
        case .p480: "480p — 가볍게"
        }
    }

    /// 경량 사본 화질 값입니다. 원본이면 `nil`입니다.
    public var liteQuality: LiteCopyName.Quality? {
        switch self {
        case .original: nil
        case .p720: .p720
        case .p480: .p480
        }
    }

    /// 경량 사본 화질에서 재생 화질로 바꿉니다.
    public init?(liteQuality: LiteCopyName.Quality) {
        switch liteQuality {
        case .p480: self = .p480
        case .p720: self = .p720
        }
    }
}

public extension LiteCopyName {
    /// 기본 재생과 메뉴가 기대하는 경량 사본 화질 순서입니다(선명한 쪽부터).
    static let playbackQualityOrder: [PlaybackQuality] = [.p720, .p480]

    /// 원본 동영상과 같은 폴더에서 이름 규칙에 맞고 아직 유효한 경량 사본을 화질별로 찾습니다.
    ///
    /// `items`에는 폴더의 모든 직속 항목(숨긴 사본 포함)이 올 수 있습니다. 이름이
    /// `companionName(원본 이름, 화질, 원본 크기)`와 정확히 같고 같은 폴더에 있으며
    /// 크기·수정 시각이 낡지 않았고 빈 파일이 아닌 것만 돌려줍니다.
    static func validCompanions(
        for source: VaultBrowserItem,
        in items: [VaultBrowserItem],
        now: Date = Date()
    ) -> [PlaybackQuality: VaultBrowserItem] {
        guard !source.isDirectory,
              !isCompanionName(source.name),
              source.kind == .video,
              source.size > 0
        else {
            return [:]
        }
        let folder = VaultPath.parent(of: source.path)
        var found: [PlaybackQuality: VaultBrowserItem] = [:]
        for quality in playbackQualityOrder {
            guard let liteQuality = quality.liteQuality else {
                continue
            }
            let expected = companionName(
                sourceName: source.name,
                quality: liteQuality,
                sourceSize: source.size
            )
            let copy = items.first { item in
                !item.isDirectory
                    && item.name == expected
                    && VaultPath.parent(of: item.path) == folder
                    && item.size > 0
                    && companionStanding(copy: item, source: source, now: now) == .current
            }
            if let copy {
                found[quality] = copy
            }
        }
        return found
    }
}
