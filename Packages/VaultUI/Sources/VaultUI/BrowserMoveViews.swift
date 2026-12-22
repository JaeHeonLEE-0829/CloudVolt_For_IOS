import SwiftUI
import VaultCore

/// 이동/복사 대상 폴더 선택 요청입니다.
struct MoveDestinationRequest: Identifiable {
    var operation: VaultJobOperation
    var items: [VaultBrowserItem]

    var id: String {
        operation.rawValue + "|" + items.map(\.id).joined(separator: ",")
    }
}

/// 이동/복사할 대상 폴더를 고르는 시트입니다. 폴더를 열 때마다 그 안만 불러옵니다.
struct MoveDestinationPickerView: View {
    @Bindable var viewModel: BrowserViewModel
    let request: MoveDestinationRequest
    @Environment(\.dismiss) private var dismiss
    @State private var openedPaths: [String] = []

    var body: some View {
        NavigationStack(path: $openedPaths) {
            folderList(path: VaultPath.root)
                .navigationDestination(for: String.self) { folderList(path: $0) }
        }
    }

    private func folderList(path: String) -> some View {
        let movingIDs = Set(request.items.map(\.id))
        let folders = viewModel.children(of: path)
            .filter { $0.isDirectory && !movingIDs.contains($0.id) && !viewModel.isHidden($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return VaultList {
            Section {
                Text(
                    "\(request.items.count)개 항목을 \(request.operation.koreanTitle)할 폴더를 여세요. "
                        + "같은 이름이 있으면 덮어쓰지 않고 어떻게 할지 먼저 물어봐요."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Section("폴더") {
                ForEach(folders) { folder in
                    NavigationLink(value: folder.path) {
                        Label(folder.name, systemImage: "folder.fill")
                    }
                }
                if viewModel.folderLoadStates[path] == .loading {
                    ProgressView("불러오는 중…")
                } else if viewModel.folderLoadStates[path] == .failed {
                    Text("이 폴더를 불러오지 못했어요. 연결을 확인하고 다시 열어 주세요.")
                        .foregroundStyle(.secondary)
                } else if folders.isEmpty {
                    Text("안에 폴더가 없어요.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(VaultPath.lastComponent(of: path))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("취소") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("여기로 \(request.operation.koreanTitle)") {
                    dismiss()
                    viewModel.requestMoveOrCopy(items: request.items, to: path, operation: request.operation)
                }
            }
        }
        .task {
            if viewModel.folderLoadStates[path] != .loaded {
                await viewModel.loadFolderDirectly(path: path)
            }
        }
    }
}

/// 이동/복사 충돌 해결 다이얼로그입니다.
///
/// 자동 덮어쓰기 선택지는 없습니다. `둘 다 유지`는 충돌 항목이
/// 어떤 새 이름(`이름 (1).ext`)이 되는지, `폴더 병합`은 어떤
/// 폴더가 합쳐지는지 미리 보여줍니다.
struct MoveConflictDialogView: View {
    @Bindable var viewModel: BrowserViewModel
    let conflict: PendingMoveConflict

    var body: some View {
        NavigationStack {
            VaultList {
                Section {
                    Text(
                        "'\(conflict.destinationTitle)' 폴더에 같은 이름이 "
                            + "\(conflict.conflictEntries.count)개 있어요. "
                            + "기존 항목은 덮어쓰지 않아요."
                    )
                    .font(.subheadline)
                }
                Section("겹치는 항목") {
                    ForEach(conflict.conflictEntries, id: \.itemID) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.sourceName)
                            Text("둘 다 유지하면 '\(entry.destinationName)'이 돼요.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if conflict.hasFolderMerge {
                    Section("폴더 병합") {
                        ForEach(mergeEntries, id: \.itemID) { entry in
                            Text("'\(entry.sourceName)' 폴더의 내용을 기존 폴더와 합쳐요.")
                                .font(.subheadline)
                        }
                        Text("파일 이름이 겹치면 둘 다 유지로 새 이름을 붙여요.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button {
                        viewModel.resolvePendingMoveConflict(policy: .keepBoth)
                    } label: {
                        Label("둘 다 유지", systemImage: "doc.on.doc")
                    }
                    if conflict.hasFolderMerge {
                        Button {
                            viewModel.resolvePendingMoveConflict(policy: .merge)
                        } label: {
                            Label("폴더 병합", systemImage: "folder.badge.plus")
                        }
                    }
                    Button(role: .cancel) {
                        viewModel.cancelPendingMoveConflict()
                    } label: {
                        Text("취소")
                    }
                }
            }
            .navigationTitle("같은 이름이 있어요")
            .interactiveDismissDisabled(false)
        }
    }

    private var mergeEntries: [MovePlanEntry] {
        conflict.mergePlan.filter { entry in
            if case .mergeIntoFolder = entry.action {
                return true
            }
            return false
        }
    }
}

/// 대량 이동/복사 작업 진행 배너입니다. 멈추기·재개·취소를 제공합니다.
struct MoveJobBannerView: View {
    @Bindable var viewModel: BrowserViewModel
    let job: VaultJob

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: job.operation == .move ? "arrow.right.doc.on.clipboard" : "doc.on.doc")
                    .accessibilityHidden(true)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(job.doneCount + job.failedCount)/\(job.totalCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: job.progress)
                .accessibilityLabel("\(job.operation.koreanTitle) 진행률")
                .accessibilityValue("\(Int(job.progress * 100))퍼센트")
            if let current = job.currentEntry {
                Text("'\(current.item.name)' 처리 중이에요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if job.state == .paused {
                Text("멈춰 있어요. 남은 \(job.remainingCount)개 항목은 계속하기를 누르면 이어서 처리해요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if job.failedCount > 0, !job.state.isActive {
                Text("\(job.failedCount)개 항목을 처리하지 못했어요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                if job.canPause {
                    Button("멈추기") {
                        viewModel.pauseMoveJob()
                    }
                }
                if job.canResume {
                    Button("계속하기") {
                        viewModel.resumeMoveJob()
                    }
                    .fontWeight(.semibold)
                }
                if job.canCancel {
                    Button("취소", role: .destructive) {
                        viewModel.cancelMoveJob()
                    }
                }
                if job.state == .failed {
                    Button("실패한 항목 다시 시도") {
                        viewModel.retryFailedMoveJob()
                    }
                    .fontWeight(.semibold)
                }
                if !job.state.isActive {
                    Button("닫기") {
                        viewModel.dismissMoveJob()
                    }
                }
                Spacer()
            }
            .font(.subheadline)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(radius: 8)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        switch job.state {
        case .ready:
            "\(job.operation.koreanTitle) 대기 중"
        case .running:
            "\(job.operation.koreanTitle) 중"
        case .paused:
            "\(job.operation.koreanTitle) 멈춤"
        case .completed:
            "\(job.operation.koreanTitle) 완료"
        case .failed:
            "\(job.operation.koreanTitle) 일부 실패"
        case .cancelled:
            "\(job.operation.koreanTitle) 취소됨"
        }
    }
}
