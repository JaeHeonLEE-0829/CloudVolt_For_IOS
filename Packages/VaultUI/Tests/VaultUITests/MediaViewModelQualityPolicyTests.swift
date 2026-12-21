import Foundation
import VaultCore
import VaultUI
import XCTest

/// 스트리밍 요청이 어느 항목으로 나갔는지 기록합니다.
private actor QualityPolicyStreamRecorder {
    private var requestedIDs: [String] = []

    func url(for item: VaultBrowserItem) throws -> URL {
        requestedIDs.append(item.id)
        return URL(string: "http://127.0.0.1:1/\(item.id).mp4")!
    }

    struct Failure: Error {}

    func recordedIDs() -> [String] {
        requestedIDs
    }
}

/// 파일별 화질 기억과 폴더별 화질 정책이 `MediaViewModel`에서 동작하는지 확인합니다.
@MainActor
final class MediaViewModelQualityPolicyTests: XCTestCase {
    private let sourceDate = Date(timeIntervalSince1970: 5_000)

    private var source: VaultBrowserItem {
        VaultBrowserItem(
            id: "video",
            name: "기록 영상.mp4",
            isDirectory: false,
            size: 1_000,
            modifiedAt: sourceDate,
            path: "/영상/기록 영상.mp4"
        )
    }

    private func companion(
        id: String,
        quality: LiteCopyName.Quality,
        of source: VaultBrowserItem,
        modifiedAt: Date
    ) -> VaultBrowserItem {
        let name = LiteCopyName.companionName(
            sourceName: source.name,
            quality: quality,
            sourceSize: source.size
        )
        return VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: false,
            size: 300,
            modifiedAt: modifiedAt,
            path: VaultPath.appending(name, to: VaultPath.parent(of: source.path))
        )
    }

    private func viewModel(
        recorder: QualityPolicyStreamRecorder,
        companions: @escaping @Sendable (VaultBrowserItem) async -> [VaultBrowserItem],
        defaults: UserDefaults? = nil
    ) -> MediaViewModel {
        let actions = MediaActions(
            streamURL: { item in try await recorder.url(for: item) },
            liteCopyItems: companions
        )
        return MediaViewModel(actions: actions, defaults: defaults)
    }

    func testChosenQualityIsRememberedAndReopensWithIt() async throws {
        let suiteName = "cloudvault.qualitypolicy.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let video = source
        let copy720 = companion(id: "copy720", quality: .p720, of: video, modifiedAt: sourceDate.addingTimeInterval(10))
        let copy480 = companion(id: "copy480", quality: .p480, of: video, modifiedAt: sourceDate.addingTimeInterval(10))
        let recorder = QualityPolicyStreamRecorder()

        let first = viewModel(
            recorder: recorder,
            companions: { _ in [video, copy720, copy480] },
            defaults: defaults
        )
        first.open(item: video, in: [video])
        await first.loadCurrentContent()
        // 처음에는 앱 기본값(경량 사본 우선)으로 720p를 고르고, 사용자가 고르기 전에는 기억하지 않습니다.
        XCTAssertEqual(first.quality, .p720)
        XCTAssertNil(first.rememberedQuality(forItemID: video.id))

        await first.setQuality(.p480)
        XCTAssertEqual(first.rememberedQuality(forItemID: video.id), .p480)

        // 앱을 다시 연 것처럼 새 뷰 모델로 같은 파일을 열면 기억한 480p로 열립니다.
        let second = viewModel(
            recorder: recorder,
            companions: { _ in [video, copy720, copy480] },
            defaults: defaults
        )
        second.open(item: video, in: [video])
        await second.loadCurrentContent()
        XCTAssertEqual(second.quality, .p480)
        XCTAssertEqual(second.currentPlaybackItem?.id, "copy480")

        // 원본을 고르면 원본도 기억합니다.
        await second.setQuality(.original)
        let third = viewModel(
            recorder: recorder,
            companions: { _ in [video, copy720, copy480] },
            defaults: defaults
        )
        third.open(item: video, in: [video])
        await third.loadCurrentContent()
        XCTAssertEqual(third.quality, .original)
        XCTAssertEqual(third.currentPlaybackItem?.id, video.id)

        // 기억을 지우면 다시 앱 기본값(720p)을 따릅니다.
        third.clearRememberedQuality(forItemID: video.id)
        XCTAssertNil(third.rememberedQuality(forItemID: video.id))
        third.close()
        third.open(item: video, in: [video])
        await third.loadCurrentContent()
        XCTAssertEqual(third.quality, .p720)
    }

    func testFolderPolicyAppliesToNestedFolderAndNearestPolicyWins() async {
        let nested = VaultBrowserItem(
            id: "nested-video",
            name: "가족 영상.mp4",
            isDirectory: false,
            size: 1_000,
            modifiedAt: sourceDate,
            path: "/영상/가족/가족 영상.mp4"
        )
        let copy720 = companion(id: "copy720", quality: .p720, of: nested, modifiedAt: sourceDate.addingTimeInterval(10))
        let recorder = QualityPolicyStreamRecorder()
        let viewModel = viewModel(recorder: recorder) { _ in [nested, copy720] }
        viewModel.setFolderQualityPolicy(.originalPriority, forFolderAt: "/영상")
        XCTAssertEqual(viewModel.folderQualityPolicy(forFolderAt: "/영상"), .originalPriority)
        XCTAssertEqual(viewModel.effectiveFolderQualityPolicy(forItemAt: nested.path)?.path, "/영상")

        // 상위 폴더의 "항상 원본" 정책이 하위 폴더 파일에 상속됩니다.
        viewModel.open(item: nested, in: [nested])
        await viewModel.loadCurrentContent()
        XCTAssertEqual(viewModel.quality, .original)
        XCTAssertEqual(viewModel.currentPlaybackItem?.id, "nested-video")

        // 가까운 하위 폴더의 "경량 사본 우선"이 상위 폴더 정책을 이깁니다.
        viewModel.setFolderQualityPolicy(.litePriority, forFolderAt: "/영상/가족")
        viewModel.close()
        viewModel.open(item: nested, in: [nested])
        await viewModel.loadCurrentContent()
        XCTAssertEqual(viewModel.quality, .p720)
        XCTAssertEqual(viewModel.currentPlaybackItem?.id, "copy720")

        // 하위 폴더 정책을 지우면 다시 상위 폴더 정책을 따릅니다.
        viewModel.setFolderQualityPolicy(nil, forFolderAt: "/영상/가족")
        XCTAssertNil(viewModel.folderQualityPolicy(forFolderAt: "/영상/가족"))
        viewModel.close()
        viewModel.open(item: nested, in: [nested])
        await viewModel.loadCurrentContent()
        XCTAssertEqual(viewModel.quality, .original)
    }

    func testRememberedQualityFallsBackWhenItsCompanionIsGone() async throws {
        let suiteName = "cloudvault.qualitypolicy.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let video = source
        let copy720 = companion(id: "copy720", quality: .p720, of: video, modifiedAt: sourceDate.addingTimeInterval(10))
        let copy480 = companion(id: "copy480", quality: .p480, of: video, modifiedAt: sourceDate.addingTimeInterval(10))
        let recorder = QualityPolicyStreamRecorder()

        let first = viewModel(
            recorder: recorder,
            companions: { _ in [video, copy720, copy480] },
            defaults: defaults
        )
        first.open(item: video, in: [video])
        await first.loadCurrentContent()
        await first.setQuality(.p480)
        XCTAssertEqual(first.rememberedQuality(forItemID: video.id), .p480)

        // 480p 사본이 사라진 뒤 다시 열면 기억 대신 남은 720p 사본으로 안전하게 내려갑니다.
        let without480 = viewModel(
            recorder: recorder,
            companions: { _ in [video, copy720] },
            defaults: defaults
        )
        without480.open(item: video, in: [video])
        await without480.loadCurrentContent()
        XCTAssertEqual(without480.quality, .p720)
        XCTAssertEqual(without480.currentPlaybackItem?.id, "copy720")
        XCTAssertEqual(without480.rememberedQuality(forItemID: video.id), .p480)

        // 폴더가 "항상 원본"이면, 기억한 사본이 없을 때 원본으로 내려갑니다.
        without480.setFolderQualityPolicy(.originalPriority, forFolderAt: "/영상")
        without480.clearRememberedQuality(forItemID: video.id)
        without480.close()
        without480.open(item: video, in: [video])
        await without480.loadCurrentContent()
        XCTAssertEqual(without480.quality, .original)
    }

    func testFolderPoliciesAndRememberedQualitiesPersistAndCanBeCleared() async throws {
        let suiteName = "cloudvault.qualitypolicy.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let video = source
        let copy720 = companion(id: "copy720", quality: .p720, of: video, modifiedAt: sourceDate.addingTimeInterval(10))
        let copy480 = companion(id: "copy480", quality: .p480, of: video, modifiedAt: sourceDate.addingTimeInterval(10))
        let recorder = QualityPolicyStreamRecorder()
        let initial = viewModel(
            recorder: recorder,
            companions: { _ in [video, copy720, copy480] },
            defaults: defaults
        )

        initial.setFolderQualityPolicy(.originalPriority, forFolderAt: "/영상")
        initial.setFolderQualityPolicy(.litePriority, forFolderAt: "/문서")
        initial.open(item: video, in: [video])
        await initial.loadCurrentContent()
        XCTAssertEqual(initial.quality, .original)
        await initial.setQuality(.p480)
        XCTAssertEqual(initial.rememberedQuality(forItemID: video.id), .p480)
        XCTAssertEqual(initial.folderQualityPolicyEntries.map(\.path), ["/문서", "/영상"])
        XCTAssertEqual(initial.rememberedQualityCount, 1)

        // 저장한 값을 새 뷰 모델이 그대로 읽어, 같은 파일을 기억한 화질로 엽니다.
        let reloaded = viewModel(
            recorder: recorder,
            companions: { _ in [video, copy720, copy480] },
            defaults: defaults
        )
        XCTAssertEqual(reloaded.folderQualityPolicy(forFolderAt: "/영상"), .originalPriority)
        XCTAssertEqual(reloaded.folderQualityPolicyEntries.map(\.path), ["/문서", "/영상"])
        XCTAssertEqual(reloaded.rememberedQuality(forItemID: video.id), .p480)
        reloaded.open(item: video, in: [video])
        await reloaded.loadCurrentContent()
        XCTAssertEqual(reloaded.quality, .p480)

        reloaded.clearAllFolderQualityPolicies()
        XCTAssertTrue(reloaded.folderQualityPolicyEntries.isEmpty)
        XCTAssertEqual(reloaded.rememberedQuality(forItemID: video.id), .p480)
        reloaded.clearAllRememberedQualities()
        XCTAssertEqual(reloaded.rememberedQualityCount, 0)

        let afterClearing = viewModel(
            recorder: recorder,
            companions: { _ in [video, copy720, copy480] },
            defaults: defaults
        )
        XCTAssertTrue(afterClearing.folderQualityPolicyEntries.isEmpty)
        XCTAssertEqual(afterClearing.rememberedQualityCount, 0)
    }
}
