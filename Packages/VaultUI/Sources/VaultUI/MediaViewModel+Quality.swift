import Foundation
import VaultCore

/// 동영상 재생 화질(원본 / 720p / 480p) 고르기입니다.
///
/// 경량 사본은 일반 목록에 보이지 않으므로 `MediaActions.liteCopyItems`로 현재 항목이
/// 있는 폴더의 사본 항목을 찾습니다. 이름이 `companionName(원본 이름, 화질, 원본 크기)`와
/// 정확히 같고 같은 폴더에 있으며 낡지 않은 사본만 고를 수 있습니다.
@MainActor
public extension MediaViewModel {
    /// 지금 항목에 고를 수 있는 경량 사본이 있는지 여부입니다(화질 버튼 표시 기준).
    var hasLiteCopies: Bool {
        availableQualities.contains { $0 != .original }
    }

    /// 지금 재생 중인 화질의 항목입니다. 사본이 아니면 원본입니다.
    var currentPlaybackItem: VaultBrowserItem? {
        guard let source = currentItem else {
            return nil
        }
        return playbackItem(for: quality, source: source)
    }

    /// 다른 화질로 바꿉니다. 재생 위치·속도·자막 설정은 그대로 두고 스트림 주소만 바꿉니다.
    ///
    /// AVPlayer(`MediaStreamPlayer`)와 VLCKit(`VLCVideoPlayerView`)은 모두
    /// `currentStreamURL` 변화를 보고 새로 열면서 `position`으로 시크합니다.
    func setQuality(_ newQuality: PlaybackQuality) async {
        guard let source = currentItem, source.kind == .video, availableQualities.contains(newQuality), newQuality != quality else {
            return
        }
        let target = playbackItem(for: newQuality, source: source)
        let previousQuality = quality
        quality = newQuality
        do {
            let url = try await actions.streamURL(target)
            guard currentItem?.id == source.id, quality == newQuality else {
                return
            }
            replaceStreamURL(url)
            loadedStreamTargetID = target.id
            // 사용자가 고른 화질을 이 파일의 기억으로 남깁니다.
            rememberQuality(newQuality, forItemID: source.id)
            errorMessage = nil
        } catch is CancellationError {
            if quality == newQuality {
                quality = previousQuality
            }
        } catch {
            if currentItem?.id == source.id, quality == newQuality {
                quality = previousQuality
                errorMessage = Self.userMessage(
                    for: error,
                    fallback: "화질을 바꾸지 못했어요. 잠시 후 다시 시도해 주세요."
                )
            }
        }
    }

    /// 현재 동영상의 폴더에서 유효한 경량 사본을 찾아 고를 수 있는 화질을 정합니다.
    ///
    /// 처음 고를 화질은 파일별 기억 화질 > 가장 가까운 폴더 정책(상위 폴더 상속) >
    /// 앱 기본값(경량 사본 우선: 720p → 480p → 원본) 순으로 정합니다. 기억한 화질의
    /// 사본이 없거나 낡아 지금 고를 수 없으면 폴더 정책·기본값으로 내려갑니다.
    /// 고를 수 있는 화질이 원본뿐이면 원본입니다.
    func loadAvailableQualities(for item: VaultBrowserItem) async {
        guard item.kind == .video, !item.isDirectory, qualitiesLoadedItemID != item.id else {
            return
        }
        let fetched: [VaultBrowserItem] = if let lookup = actions.liteCopyItems {
            await lookup(item)
        } else {
            []
        }
        guard currentItem?.id == item.id else {
            return
        }
        let found = LiteCopyName.validCompanions(for: item, in: fetched, now: Date())
        companionItems = found
        availableQualities = [.original] + LiteCopyName.playbackQualityOrder.filter { found[$0] != nil }
        quality = qualityPolicyStore.resolveInitialQuality(
            itemID: item.id,
            filePath: item.path,
            available: availableQualities
        ).quality
        qualitiesLoadedItemID = item.id
    }

    /// 지정한 화질에 해당하는 항목입니다(원본 또는 경량 사본).
    func playbackItem(for quality: PlaybackQuality, source: VaultBrowserItem) -> VaultBrowserItem {
        guard let companion = companionItems[quality] else {
            return source
        }
        return companion
    }
}
