import SwiftUI
import VaultCore

/// 최근 버전을 골라 설치하거나 되돌리는 화면입니다.
struct AppVersionListView: View {
    let viewModel: SafetyViewModel
    /// 릴리스와 커밋마다 나오는 시험판을 따로 보여 줍니다.
    @State private var showsTestReleases = false

    private var releases: [AppRelease] {
        viewModel.releases.filter { $0.isTest == showsTestReleases }
    }

    var body: some View {
        VaultList {
            Section {
                Picker("버전 종류", selection: $showsTestReleases) {
                    Text("릴리스(정식)").tag(false)
                    Text("커밋(시험판)").tag(true)
                }
                .pickerStyle(.segmented)
            }
            if let message = viewModel.releaseListMessage {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    Button("다시 불러오기", systemImage: "arrow.clockwise") {
                        Task { await viewModel.loadReleases() }
                    }
                }
            } else if viewModel.releases.isEmpty {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("버전 목록을 불러오고 있어요.")
                }
            }
            if !viewModel.releases.isEmpty {
                Section {
                    if releases.isEmpty {
                        Text("고를 수 있는 버전이 없어요.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(releases) { release in
                        NavigationLink {
                            AppVersionDetailView(viewModel: viewModel, release: release)
                        } label: {
                            row(release)
                        }
                    }
                } footer: {
                    Text("\(AppReleaseNumber.oldestInstallable.description)까지 되돌릴 수 있어요.")
                }
            }
        }
        .navigationTitle("버전 고르기")
        .task { await viewModel.loadReleases() }
        .refreshable {
            // 당겨서 새로 고칠 때 화면이 바뀌어도 요청이 취소되지 않게 합니다.
            await Task { await viewModel.loadReleases() }.value
        }
    }

    private func row(_ release: AppRelease) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(release.title)
                .font(.headline)
            if let lastCommit = release.lastCommit {
                Text(lastCommit)
                    .font(.subheadline)
            }
            if let publishedAt = release.publishedAt {
                Text(publishedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if release.number == viewModel.currentRelease {
                Label("지금 쓰는 버전", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// 고른 버전의 바뀐 내용과 설치 단추입니다.
struct AppVersionDetailView: View {
    let viewModel: SafetyViewModel
    let release: AppRelease
    @State private var showsDowngradeConfirmation = false
    @Environment(\.colorScheme) private var colorScheme

    private var downgradeWarning: String? {
        viewModel.currentRelease.flatMap { release.number.downgradeWarning(from: $0) }
    }

    var body: some View {
        VaultList {
            Section {
                if let downgradeWarning {
                    Label(downgradeWarning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(CloudVaultDesignTokens.warning(for: colorScheme))
                }
                Button {
                    if downgradeWarning == nil {
                        install()
                    } else {
                        showsDowngradeConfirmation = true
                    }
                } label: {
                    if viewModel.isInstallingRelease {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("백업하고 SideStore를 열고 있어요.")
                        }
                    } else {
                        Label("SideStore로 설치", systemImage: "square.and.arrow.down")
                    }
                }
                .disabled(viewModel.isInstallingRelease)
            } footer: {
                Text(
                    "누르면 앱 설정과 즐겨찾기를 백업한 뒤 SideStore가 열려요. "
                        + "설치 파일은 \(ByteCountFormatter.string(fromByteCount: release.ipaBytes, countStyle: .file))예요."
                )
            }
            Section {
                Text("1. 먼저 WireGuard를 켜고 위의 SideStore로 설치를 눌러요.")
                Text("2. SideStore의 Install App 창에서 Install을 눌러요.")
                Text(
                    "3. App Contains Extensions 창에서 맨 위의 Keep App Extensions (Use Main Profile)를 눌러요. "
                        + "Remove App Extensions를 누르면 공유 기능이 빠져요."
                )
                Text("4. 끝났다는 창은 뜨지 않아요. 왼쪽 위의 회전 표시가 +로 돌아오면 CloudVault를 다시 열어 주세요.")
            } header: {
                Text("설치 순서")
            } footer: {
                if downgradeWarning != nil {
                    Text("옛 버전을 설치하면 SideStore의 My Apps에 UPDATE가 바로 떠요. 누르면 최신 정식 버전으로 돌아가요.")
                }
            }
            Section("바뀐 내용") {
                Text(release.notes.isEmpty ? "적어 둔 내용이 없어요." : release.notes)
                    .textSelection(.enabled)
            }
        }
        .navigationTitle(release.title)
        .alert("옛 버전으로 되돌릴까요?", isPresented: $showsDowngradeConfirmation) {
            Button("되돌리기", role: .destructive) { install() }
            Button("취소", role: .cancel) {}
        } message: {
            Text(downgradeWarning ?? "")
        }
        .alert("SideStore로 설치하지 못했어요", isPresented: installMessagePresented) {
            Button("확인") { viewModel.dismissReleaseInstallMessage() }
        } message: {
            Text(viewModel.releaseInstallMessage ?? "")
        }
    }

    private var installMessagePresented: Binding<Bool> {
        Binding(
            get: { viewModel.releaseInstallMessage != nil },
            set: { if !$0 { viewModel.dismissReleaseInstallMessage() } }
        )
    }

    private func install() {
        Task { await viewModel.installRelease(release) }
    }
}
