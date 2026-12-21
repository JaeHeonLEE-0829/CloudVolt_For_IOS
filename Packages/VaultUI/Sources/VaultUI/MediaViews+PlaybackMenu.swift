import SwiftUI
import VaultCore

/// 동영상 화질을 고르는 상단 막대 메뉴입니다. 유효한 경량 사본이 있을 때만 보입니다.
///
/// 고르면 재생 위치를 그대로 둔 채 스트림 주소만 바꿔, 시스템 플레이어와 VLCkit 모두
/// 같은 경로로 이어서 재생합니다.
struct QualityMenu: View {
    @Bindable var viewModel: MediaViewModel

    var body: some View {
        if viewModel.currentItem?.kind == .video, viewModel.hasLiteCopies {
            Menu {
                Picker("화질", selection: quality) {
                    ForEach(viewModel.availableQualities, id: \.self) { quality in
                        Text(quality.menuTitle).tag(quality)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("화질", systemImage: "tv")
            }
            .accessibilityLabel("화질 \(viewModel.quality.koreanTitle)")
        }
    }

    private var quality: Binding<PlaybackQuality> {
        Binding(
            get: { viewModel.quality },
            set: { newValue in
                Task { @MainActor in await viewModel.setQuality(newValue) }
            }
        )
    }
}

/// 동영상 뷰어 위쪽 막대의 재생 설정입니다. 화질, 배속, 끝났을 때 할 일, 화면 크기를 고릅니다.
///
/// 메뉴는 열려 있는지 알 수 없어 막대가 숨을 때 함께 닫혔습니다. 그래서 아래에서 올라오는 창으로 띄우고,
/// 창이 떠 있는 동안(`isChromePinned`)에는 막대와 재생 단추를 숨기지 않습니다.
///
/// 시스템 플레이어와 VLC 플레이어가 같은 설정을 씁니다.
struct PlaybackOptionsMenu: View {
    @Bindable var viewModel: MediaViewModel

    var body: some View {
        Button {
            viewModel.isChromePinned = true
        } label: {
            Label("재생 설정", systemImage: "slider.horizontal.3")
        }
        .accessibilityLabel("재생 설정")
        .sheet(isPresented: $viewModel.isChromePinned) {
            options
                .presentationDetents(detents)
                .presentationDragIndicator(.visible)
        }
    }

    private var detents: Set<PresentationDetent> {
        [.height(viewModel.hasLiteCopies ? 660 : 600), .large]
    }

    private var options: some View {
        Form {
            Section {
                if viewModel.hasLiteCopies {
                    Picker(selection: quality) {
                        ForEach(viewModel.availableQualities, id: \.self) { quality in
                            Text(quality.menuTitle).tag(quality)
                        }
                    } label: {
                        Label("화질", systemImage: "tv")
                    }
                }
                if viewModel.currentItem?.kind == .video {
                    Picker(selection: folderQualityPolicy) {
                        Text(FolderQualityPolicy.defaultMenuTitle).tag(FolderQualityPolicy?.none)
                        ForEach(FolderQualityPolicy.allCases, id: \.self) { policy in
                            Text(policy.koreanTitle).tag(Optional(policy))
                        }
                    } label: {
                        Label("폴더 화질 정책", systemImage: "folder")
                    }
                }
            } footer: {
                Text("화질을 바꾸면 이 파일의 선택을 기억해 다음에 열 때도 같은 화질로 열어요. 폴더 화질 정책은 이 폴더 동영상의 기본 화질이에요.")
            }
            Section {
                if let remembered = currentRememberedQuality {
                    Button(role: .destructive) {
                        if let item = viewModel.currentItem {
                            viewModel.clearRememberedQuality(forItemID: item.id)
                        }
                    } label: {
                        Label(
                            "이 파일의 화질 기억 지우기 (\(remembered.koreanTitle))",
                            systemImage: "arrow.uturn.backward"
                        )
                    }
                }
                Picker(selection: rate) {
                    ForEach(PlaybackPreferences.supportedRates, id: \.self) { rate in
                        Text(Self.rateText(rate)).tag(rate)
                    }
                } label: {
                    Label("재생 속도", systemImage: "speedometer")
                }
                Picker(selection: endBehavior) {
                    ForEach(PlaybackEndBehavior.allCases, id: \.self) { behavior in
                        Text(behavior.koreanTitle).tag(behavior)
                    }
                } label: {
                    Label("끝나면", systemImage: "repeat")
                }
                Picker(selection: scaleMode) {
                    ForEach(VideoScaleMode.allCases, id: \.self) { mode in
                        Text(mode.koreanTitle).tag(mode)
                    }
                } label: {
                    Label("화면 크기", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                Picker(selection: subtitleSize) {
                    ForEach(SubtitleSize.allCases, id: \.self) { size in
                        Text(size.koreanTitle).tag(size)
                    }
                } label: {
                    Label("자막 크기", systemImage: "textformat.size")
                }
            }
            Section {
                // PiP가 반복되며 영상이 바뀌거나 시간이 어긋날 때 바로 복구하는 플랜 B입니다.
                Button {
                    _ = viewModel.recoverPlayback(reason: .userRequested)
                } label: {
                    Label("재생 문제 복구 (재동기화)", systemImage: "arrow.clockwise")
                }
                Toggle(isOn: pipSafeMode) {
                    Label("PiP 안전 모드", systemImage: "pip")
                }
            } footer: {
                Text(
                    "화면 속 화면(PiP)에서 영상이 바뀌거나 시간이 어긋날 때 '재생 문제 복구'를 누르면"
                        + " 지금 영상과 위치 그대로 플레이어를 새로 연결해요. PiP 안전 모드는 자동 PiP와"
                        + " 주기적 동기화를 끄고 PiP가 끝날 때마다 플레이어를 깨끗하게 다시 연결해요."
                )
            }
            Section {
                // 동영상을 아래로 쓸어내린 것과 같습니다.
                Button {
                    viewModel.minimize()
                } label: {
                    Label("작은 화면으로 보기", systemImage: "pip.enter")
                }
            }
        }
    }

    private var currentRememberedQuality: PlaybackQuality? {
        guard let item = viewModel.currentItem else {
            return nil
        }
        return viewModel.rememberedQuality(forItemID: item.id)
    }

    private var folderQualityPolicy: Binding<FolderQualityPolicy?> {
        Binding(
            get: {
                guard let item = viewModel.currentItem else {
                    return nil
                }
                return viewModel.folderQualityPolicy(forFolderAt: VaultPath.parent(of: item.path))
            },
            set: { newValue in
                guard let item = viewModel.currentItem else {
                    return
                }
                viewModel.setFolderQualityPolicy(newValue, forFolderAt: VaultPath.parent(of: item.path))
            }
        )
    }

    static func rateText(_ rate: Double) -> String {
        rate == 1 ? "1배 (보통)" : "\(rate.formatted())배"
    }

    private var rate: Binding<Double> {
        Binding(get: { viewModel.preferences.rate }, set: { viewModel.setRate($0) })
    }

    private var quality: Binding<PlaybackQuality> {
        Binding(
            get: { viewModel.quality },
            set: { newValue in
                Task { @MainActor in await viewModel.setQuality(newValue) }
            }
        )
    }

    private var endBehavior: Binding<PlaybackEndBehavior> {
        Binding(get: { viewModel.preferences.endBehavior }, set: { viewModel.setEndBehavior($0) })
    }

    private var subtitleSize: Binding<SubtitleSize> {
        Binding(get: { viewModel.preferences.subtitleSize }, set: { viewModel.setSubtitleSize($0) })
    }

    private var scaleMode: Binding<VideoScaleMode> {
        Binding(get: { viewModel.preferences.scaleMode }, set: { viewModel.setScaleMode($0) })
    }

    private var pipSafeMode: Binding<Bool> {
        Binding(get: { viewModel.preferences.pipSafeMode }, set: { viewModel.setPiPSafeMode($0) })
    }
}
