import Foundation
import VaultCore

/// 파일별로 마지막에 고른 화질과 폴더별 기본 화질 정책입니다.
///
/// 화질을 고르면 그 파일의 선택을 기억하고, 폴더마다 "경량 사본 우선"·"항상 원본"을
/// 정해 둘 수 있습니다. 처음 고르는 화질의 우선순위는 파일별 기억 > 가장 가까운 폴더
/// 정책(상위 폴더 상속) > 앱 기본값(경량 사본 우선: 720p → 480p → 원본)입니다.
/// 해석 규칙 자체는 `VaultCore`의 `PlaybackQualityPolicyStore`가 맡습니다.
@MainActor
public extension MediaViewModel {
    /// 이 파일에 기억해 둔 화질입니다. 없으면 `nil`입니다.
    func rememberedQuality(forItemID itemID: String) -> PlaybackQuality? {
        qualityPolicyStore.itemQuality(forItemID: itemID)
    }

    /// 파일별로 기억한 화질의 개수입니다.
    var rememberedQualityCount: Int {
        qualityPolicyStore.rememberedQualityCount
    }

    /// 이 파일의 화질 기억을 지웁니다. 다음에 열 때부터 폴더 정책·기본값을 따릅니다.
    func clearRememberedQuality(forItemID itemID: String) {
        guard qualityPolicyStore.itemQuality(forItemID: itemID) != nil else {
            return
        }
        qualityPolicyStore.clearItemQuality(forItemID: itemID)
        saveQualityPolicyStore()
    }

    /// 파일별로 기억한 화질을 모두 지웁니다.
    func clearAllRememberedQualities() {
        guard qualityPolicyStore.rememberedQualityCount > 0 else {
            return
        }
        qualityPolicyStore.clearAllItemQualities()
        saveQualityPolicyStore()
    }

    /// 이 폴더 자체에 등록한 화질 정책입니다. 없으면 `nil`(상위 폴더·기본값을 따름)입니다.
    func folderQualityPolicy(forFolderAt path: String) -> FolderQualityPolicy? {
        qualityPolicyStore.folderPolicy(forFolderAt: path)
    }

    /// 지정한 폴더에 화질 정책을 등록합니다. `nil`이면 등록을 지웁니다.
    func setFolderQualityPolicy(_ policy: FolderQualityPolicy?, forFolderAt path: String) {
        guard qualityPolicyStore.folderPolicy(forFolderAt: path) != policy else {
            return
        }
        qualityPolicyStore.setFolderPolicy(policy, forFolderAt: path)
        saveQualityPolicyStore()
    }

    /// 이 파일에 실제로 적용되는 가장 가까운 폴더 정책입니다(상위 폴더 상속 포함).
    func effectiveFolderQualityPolicy(forItemAt path: String) -> FolderQualityPolicyMatch? {
        qualityPolicyStore.nearestFolderPolicy(forFileAt: path)
    }

    /// 등록한 폴더별 정책 목록입니다(경로 순).
    var folderQualityPolicyEntries: [FolderQualityPolicyEntry] {
        qualityPolicyStore.folderPolicyEntries
    }

    /// 폴더별 정책을 모두 지웁니다.
    func clearAllFolderQualityPolicies() {
        guard !qualityPolicyStore.folderPolicies.isEmpty else {
            return
        }
        qualityPolicyStore.clearAllFolderPolicies()
        saveQualityPolicyStore()
    }

    /// 화질을 바꿨을 때 그 파일의 선택을 기억합니다.
    func rememberQuality(_ quality: PlaybackQuality, forItemID itemID: String) {
        guard qualityPolicyStore.itemQuality(forItemID: itemID) != quality else {
            return
        }
        qualityPolicyStore.saveItemQuality(quality, forItemID: itemID)
        saveQualityPolicyStore()
    }

    /// 정책을 기기에 저장합니다. `UserDefaults`가 없으면 이 실행 동안만 유지합니다.
    func saveQualityPolicyStore() {
        guard let defaults else {
            return
        }
        defaults.set(try? qualityPolicyStore.encoded(), forKey: Self.qualityPolicyKey)
    }
}
