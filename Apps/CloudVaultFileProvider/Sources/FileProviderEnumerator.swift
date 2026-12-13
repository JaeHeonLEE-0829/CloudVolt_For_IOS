// swiftlint:disable opening_brace
@preconcurrency import FileProvider
import Foundation
import VaultCore

/// 루트·폴더·작업 집합 열거자입니다.
///
/// 코어 `children(of:)`가 돌려준 목록을
/// `FileProviderMemoryBudget.maxEnumerationPageSize`개씩 나눠 전달해
/// 익스텐션 메모리 상한을 지킵니다. 다음 페이지는 오프셋을 담은
/// `NSFileProviderPage`로 이어집니다. 작업 집합은 루트 목록으로
/// 근사합니다(최근 항목 추적은 코어 제공자 실연동 지점입니다).
/// 제공자가 없으면(인증 전) `NSFileProviderError(.notAuthenticated)`로
/// 실패합니다.
final class FileProviderEnumerator: NSObject, NSFileProviderEnumerator {
    private let containerItemIdentifier: NSFileProviderItemIdentifier
    private let provider: (any VaultFileProviding)?
    private let invalidated = InvalidatedFlag()

    init(
        containerItemIdentifier: NSFileProviderItemIdentifier,
        provider: (any VaultFileProviding)?
    ) {
        self.containerItemIdentifier = containerItemIdentifier
        self.provider = provider
        super.init()
    }

    func invalidate() {
        invalidated.set()
    }

    func enumerateItems(
        for observer: NSFileProviderEnumerationObserver,
        startingAt page: NSFileProviderPage
    ) {
        guard let provider else {
            observer.finishEnumeratingWithError(NSFileProviderError(.notAuthenticated))
            return
        }
        let container = containerItemIdentifier
        let offset = Self.offset(from: page)
        let pageSize = max(FileProviderMemoryBudget.maxEnumerationPageSize, 1)
        let invalidated = invalidated
        let observerBox = SendableBox(observer)
        Task {
            do {
                let parentID: String? = switch FileProviderIdentifierMapping.coreIdentifier(from: container) {
                case .root, .workingSet:
                    nil
                case let .item(id):
                    id
                }
                let models = try await provider.children(of: parentID)
                guard !invalidated.isSet else { return }
                let sorted = models.sorted {
                    $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                let pageModels = Array(sorted.dropFirst(offset).prefix(pageSize))
                observerBox.value.didEnumerate(pageModels.map(VaultFileProviderItem.init(model:)))
                if offset + pageModels.count < sorted.count {
                    observerBox.value.finishEnumerating(
                        upTo: Self.page(forOffset: offset + pageModels.count)
                    )
                } else {
                    observerBox.value.finishEnumerating(upTo: nil)
                }
            } catch {
                observerBox.value.finishEnumeratingWithError(FileProviderKoreanError.map(error))
            }
        }
    }

    func enumerateChanges(
        for observer: NSFileProviderChangeObserver,
        from syncAnchor: NSFileProviderSyncAnchor
    ) {
        // 변경 추적(Drive Changes API 연동)은 코어 제공자가 준비되면
        // 이 지점에서 델타를 전달합니다. 지금은 변경 없음으로 보고합니다.
        observer.finishEnumeratingChanges(upTo: syncAnchor, moreComing: false)
    }

    func currentSyncAnchor(
        completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void
    ) {
        completionHandler(
            NSFileProviderSyncAnchor(Data("cloudvault-anchor-v1".utf8))
        )
    }

    // MARK: - 페이지 오프셋 인코딩

    static func page(forOffset offset: Int) -> NSFileProviderPage {
        NSFileProviderPage(Data(String(offset).utf8))
    }

    static func offset(from page: NSFileProviderPage) -> Int {
        if page == NSFileProviderPage.initialPageSortedByDate as NSFileProviderPage
            || page == NSFileProviderPage.initialPageSortedByName as NSFileProviderPage
        {
            return 0
        }
        let text = String(bytes: page.rawValue, encoding: .utf8) ?? ""
        return max(Int(text) ?? 0, 0)
    }
}

/// 열거자 무효화 플래그입니다(어느 큐에서든 안전하게 읽고 씁니다).
final class InvalidatedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}

// swiftlint:enable opening_brace
