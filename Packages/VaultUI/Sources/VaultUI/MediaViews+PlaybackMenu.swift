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
                .presentationDetents([.height(viewModel.hasLiteCopies ? 440 : 380)])
                .presentationDragIndicator(.visible)
        }
    }

    private var options: some View {
        Form {
            if viewModel.hasLiteCopies {
                Picker(selection: quality) {
                    ForEach(viewModel.availableQualities, id: \.self) { quality in
                        Text(quality.menuTitle).tag(quality)
                    }
                } label: {
                    Label("화질", systemImage: "tv")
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
            // 동영상을 아래로 쓸어내린 것과 같습니다.
            Button {
                viewModel.minimize()
            } label: {
                Label("작은 화면으로 보기", systemImage: "pip.enter")
            }
        }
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
}
