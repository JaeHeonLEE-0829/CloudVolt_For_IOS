import SwiftUI
import VaultCore

/// Google 저장 공간 사용량입니다.
public struct VaultStorageUsage: Equatable, Sendable {
    public var usedBytes: Int64
    /// 무제한이면 `nil`입니다.
    public var totalBytes: Int64?

    public init(usedBytes: Int64, totalBytes: Int64?) {
        self.usedBytes = usedBytes
        self.totalBytes = totalBytes
    }

    var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else {
            return nil
        }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }
}

/// 보관함 첫 화면 위쪽입니다. 암호화 상태와 저장 공간, 자주 쓰는 기능을 둡니다.
struct VaultHomeHeader: View {
    let viewModel: BrowserViewModel
    let usage: VaultStorageUsage?
    let activeTransferCount: Int
    let onCreateFolder: () -> Void
    let onSearch: () -> Void
    let onShowTransfers: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusCard
            HStack(spacing: 8) {
                if viewModel.canUpload {
                    Menu {
                        BrowserUploadButtons(viewModel: viewModel)
                    } label: {
                        tile("올리기", systemImage: "arrow.up")
                    }
                }
                Button(action: onCreateFolder) { tile("새 폴더", systemImage: "folder.badge.plus") }
                Button(action: onSearch) { tile("검색", systemImage: "magnifyingglass") }
                Button(action: onShowTransfers) {
                    tile(
                        activeTransferCount > 0 ? "전송 \(activeTransferCount)" : "전송",
                        systemImage: "arrow.up.arrow.down"
                    )
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("모두 암호화되어 있어요")
                    .font(.headline)
            } icon: {
                Image(systemName: "lock.fill")
                    .foregroundStyle(CloudVaultDesignTokens.favoriteStar)
            }
            if let usage {
                if let fraction = usage.fraction {
                    ProgressView(value: fraction)
                        .tint(CloudVaultDesignTokens.primaryAccent)
                        .accessibilityLabel("Google 저장 공간 사용률")
                }
                HStack {
                    Text("\(Self.text(usage.usedBytes)) 사용")
                    Spacer()
                    if let totalBytes = usage.totalBytes {
                        Text("Google 저장 공간 \(Self.text(totalBytes))")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CloudVaultDesignTokens.surface, in: RoundedRectangle(cornerRadius: 20))
    }

    private func tile(_ title: String, systemImage: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                .frame(height: 24)
            Text(title)
                .font(.footnote)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(CloudVaultDesignTokens.surface, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle())
    }

    private static func text(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }
}

/// 사진첩과 파일 앱에서 골라 올리는 메뉴 항목입니다.
struct BrowserUploadButtons: View {
    let viewModel: BrowserViewModel

    var body: some View {
        Button("사진·동영상 올리기", systemImage: "photo.on.rectangle") {
            Task { await viewModel.upload(from: .photos) }
        }
        Button("파일 올리기", systemImage: "doc.badge.plus") {
            Task { await viewModel.upload(from: .files) }
        }
    }
}

/// 폴더 안 화면 위쪽입니다. 경로와 개수, 종류 고르기를 둡니다.
struct BrowserFolderHeader: View {
    let viewModel: BrowserViewModel
    @Binding var kindFilter: VaultFileKind?

    var body: some View {
        let items = viewModel.currentItems
        let counts = Dictionary(items.map { ($0.kind, 1) }, uniquingKeysWith: +)
        VStack(alignment: .leading, spacing: 4) {
            if viewModel.breadcrumbs.count > 2 {
                pathScroller
            }
            Text(summary(counts: counts, bytes: items.reduce(0) { $0 + $1.size }))
                .font(.footnote)
                .foregroundStyle(.secondary)
            if counts[.image] != nil, counts[.video] != nil {
                HStack(spacing: 8) {
                    VaultChip(title: "모두", isSelected: kindFilter == nil) { kindFilter = nil }
                    VaultChip(title: "사진", isSelected: kindFilter == .image) { kindFilter = .image }
                    VaultChip(title: "영상", isSelected: kindFilter == .video) { kindFilter = .video }
                }
                // 고른 항목이 안 보이는 채로 지워지지 않게, 선택하는 동안에는 바꾸지 않습니다.
                .disabled(viewModel.selection.isSelectionMode)
            }
        }
        // 목록 줄의 둥근 모서리에 첫 글자가 잘리지 않게 합니다.
        .padding(.horizontal, viewModel.preferences.viewMode == .list ? 12 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func summary(counts: [VaultFileKind: Int], bytes: Int64) -> String {
        var rest = counts
        var parts: [String] = []
        for (kind, title) in [(VaultFileKind.folder, "폴더"), (.image, "사진"), (.video, "영상")] {
            if let count = rest.removeValue(forKey: kind) {
                parts.append("\(title) \(count.formatted())")
            }
        }
        let others = rest.values.reduce(0, +)
        if others > 0 {
            parts.append("파일 \(others.formatted())")
        }
        if bytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    /// 경로가 길면 가로로 밀어 볼 수 있고, 지금 폴더가 보이도록 끝에 맞춥니다.
    private var pathScroller: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(viewModel.breadcrumbs.dropLast()) { segment in
                    Button {
                        viewModel.navigate(to: segment.path)
                    } label: {
                        Text(segment.title)
                            .font(.footnote)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(segment.title) 폴더로 이동")
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(.secondary)
        }
        .defaultScrollAnchor(.trailing)
    }
}

/// 폴더 줄의 설명입니다. 안의 파일 수를 색인에서 세어 보여 줍니다.
struct BrowserFolderDetail: View {
    let viewModel: BrowserViewModel
    let folder: VaultBrowserItem
    @State private var fileCount: Int?

    var body: some View {
        Text(text)
            .task(id: folder.path) {
                fileCount = await viewModel.fileCount(inFolder: folder.path)
            }
    }

    private var text: String {
        guard let count = fileCount ?? viewModel.listingCache.fileCounts[folder.path] else {
            return folder.detailText
        }
        return count == 0 ? "파일 없음" : "파일 \(count.formatted())개"
    }
}
