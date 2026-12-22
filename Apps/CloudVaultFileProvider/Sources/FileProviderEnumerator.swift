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
        let parentID: String? = switch FileProviderIdentifierMapping.coreIdentifier(from: container) {
        case .root, .workingSet:
            nil
        case let .item(id):
            id
        }
        Task {
            do {
                let models = try await provider.children(of: parentID)
                guard !invalidated.isSet else { return }
                let sorted = models.sorted {
                    $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                let pageModels = Array(sorted.dropFirst(offset).prefix(pageSize))
                observerBox.value.didEnumerate(pageModels.map(VaultFileProviderItem.init(model:)))
                if offset + pageModels.count < sorted.count {
                    observerBox.value.finishEnumerating(
                        upTo: FileProviderEnumerator.page(forOffset: offset + pageModels.count)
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
        guard let provider else {
            observer.finishEnumeratingWithError(NSFileProviderError(.notAuthenticated))
            return
        }
        guard let token = Self.changesToken(from: syncAnchor) else {
            observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
            return
        }
        let container = containerItemIdentifier
        let invalidated = invalidated
        let observerBox = SendableBox(observer)
        Task {
            do {
                let changes = try await provider.changes(after: token)
                guard !invalidated.isSet else { return }
                // 폴더에서는 그 폴더의 항목만, 작업 집합에서는 보관함 전체의 변경을 알립니다.
                let items = changes.updated.map(VaultFileProviderItem.init(model:)).filter {
                    container == .workingSet || $0.parentItemIdentifier == container
                }
                observerBox.value.didUpdate(items)
                observerBox.value.didDeleteItems(
                    withIdentifiers: changes.deletedIDs.map { NSFileProviderItemIdentifier($0) }
                )
                observerBox.value.finishEnumeratingChanges(
                    upTo: FileProviderEnumerator.syncAnchor(forToken: changes.nextToken),
                    moreComing: changes.hasMore
                )
            } catch {
                observerBox.value.finishEnumeratingWithError(FileProviderKoreanError.map(error))
            }
        }
    }

    func currentSyncAnchor(
        completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void
    ) {
        guard let provider else {
            completionHandler(nil)
            return
        }
        let completionBox = SendableBox(completionHandler)
        Task {
            let token = try? await provider.changesToken()
            completionBox.value(token.map(FileProviderEnumerator.syncAnchor(forToken:)))
        }
    }

    // MARK: - 동기화 기준점 인코딩

    private static let anchorPrefix = "drive-changes:"

    static func syncAnchor(forToken token: String) -> NSFileProviderSyncAnchor {
        NSFileProviderSyncAnchor(Data((anchorPrefix + token).utf8))
    }

    /// 예전 버전이 만든 기준점이면 `nil`이며, 처음부터 다시 나열하게 합니다.
    static func changesToken(from anchor: NSFileProviderSyncAnchor) -> String? {
        let text = String(bytes: anchor.rawValue, encoding: .utf8) ?? ""
        return text.hasPrefix(anchorPrefix) ? String(text.dropFirst(anchorPrefix.count)) : nil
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
