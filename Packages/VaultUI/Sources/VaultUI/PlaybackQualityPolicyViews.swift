import SwiftUI
import VaultCore

/// 동영상 화질 정책 설정 화면입니다.
///
/// 폴더마다 정해 둔 기본 화질(경량 사본 우선 / 항상 원본)을 보고 하나씩 지우거나
/// 한꺼번에 되돌릴 수 있습니다. 정하지 않은 폴더는 상위 폴더 정책을 따르고, 상위에도
/// 없으면 앱 기본값(경량 사본 우선: 720p → 480p → 원본)을 씁니다.
public struct PlaybackQualityPolicySettingsView: View {
    @Bindable var viewModel: MediaViewModel
    @State private var showsFolderResetConfirmation = false
    @State private var showsMemoryResetConfirmation = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(viewModel: MediaViewModel) {
        _viewModel = Bindable(wrappedValue: viewModel)
    }

    public var body: some View {
        VaultList {
            defaultSection
            folderPolicySection
            rememberedSection
        }
        .frame(maxWidth: horizontalSizeClass == .regular ? 640 : .infinity)
        .frame(maxWidth: .infinity)
        .navigationTitle("동영상 화질 정책")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .confirmationDialog(
                "폴더별 화질 정책을 모두 지울까요?",
                isPresented: $showsFolderResetConfirmation,
                titleVisibility: .visible
            ) {
                Button("모두 지우기", role: .destructive) {
                    viewModel.clearAllFolderQualityPolicies()
                }
                Button("취소", role: .cancel) {}
            } message: {
                Text(
                    "모든 폴더가 상위 폴더 정책이나 앱 기본값(경량 사본 우선)을 따르게 돼요. "
                        + "파일별로 기억한 화질은 그대로 남아요."
                )
            }
            .confirmationDialog(
                "파일별 화질 기억을 모두 지울까요?",
                isPresented: $showsMemoryResetConfirmation,
                titleVisibility: .visible
            ) {
                Button("모두 지우기", role: .destructive) {
                    viewModel.clearAllRememberedQualities()
                }
                Button("취소", role: .cancel) {}
            } message: {
                Text("다음에 동영상을 열 때부터 파일별 기억 대신 폴더 정책과 앱 기본값을 따릅니다.")
            }
    }

    // MARK: - 구역

    private var defaultSection: some View {
        Section {
            LabeledContent("앱 기본값", value: "경량 사본 우선 (720p → 480p → 원본)")
        } header: {
            Text("동영상 화질")
        } footer: {
            Text(
                "파일별로 마지막에 고른 화질이 가장 먼저 적용되고, 없으면 가장 가까운 폴더의 정책, "
                    + "그것도 없으면 앱 기본값을 따릅니다. 기억한 화질의 사본이 없거나 낡았으면 "
                    + "지금 고를 수 있는 화질로 안전하게 바뀌어요."
            )
        }
    }

    private var folderPolicySection: some View {
        Section {
            if folderEntries.isEmpty {
                Label("등록된 폴더별 화질 정책이 없어요.", systemImage: "folder")
                    .foregroundStyle(.secondary)
            }
            ForEach(folderEntries) { entry in
                folderPolicyRow(entry)
            }
            Button(role: .destructive) {
                showsFolderResetConfirmation = true
            } label: {
                Label("폴더별 정책 모두 지우기", systemImage: "trash")
            }
            .disabled(folderEntries.isEmpty)
            .accessibilityLabel("폴더별 화질 정책 모두 지우기")
        } header: {
            Text("폴더별 정책")
        } footer: {
            Text(
                "폴더 항목을 길게 눌러 '동영상 화질 정책'에서 정하거나, 동영상을 보다가 재생 설정에서도 정할 수 있어요. "
                    + "가장 가까운 폴더의 정책이 상위 폴더보다 먼저 적용돼요."
            )
        }
    }

    private var rememberedSection: some View {
        Section {
            LabeledContent("기억한 파일", value: "\(viewModel.rememberedQualityCount)개")
            Button(role: .destructive) {
                showsMemoryResetConfirmation = true
            } label: {
                Label("파일별 화질 기억 모두 지우기", systemImage: "trash")
            }
            .disabled(viewModel.rememberedQualityCount == 0)
            .accessibilityLabel("파일별 화질 기억 모두 지우기")
        } header: {
            Text("파일별 화질 기억")
        } footer: {
            Text(
                "동영상에서 화질을 바꾸면 그 파일의 선택을 기기에 기억해 다음에 열 때 같은 화질로 열어요. "
                    + "보관함에는 아무것도 올리지 않아요."
            )
        }
    }

    private var folderEntries: [FolderQualityPolicyEntry] {
        viewModel.folderQualityPolicyEntries
    }

    private func folderPolicyRow(_ entry: FolderQualityPolicyEntry) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayName)
                    .lineLimit(1)
                Text(entry.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(entry.policy.koreanTitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button(role: .destructive) {
                viewModel.setFolderQualityPolicy(nil, forFolderAt: entry.path)
            } label: {
                Label("정책 지우기", systemImage: "trash")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("\(entry.displayName) 폴더 화질 정책 지우기")
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                viewModel.setFolderQualityPolicy(nil, forFolderAt: entry.path)
            } label: {
                Label("지우기", systemImage: "trash")
            }
            .tint(.red)
        }
    }
}
