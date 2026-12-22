import SwiftUI
import VaultUI

/// VLCKit 동영상의 재생 조절 막대입니다. 재생 중에는 잠시 뒤 스스로 숨습니다.
struct VLCPlayerControls: View {
    let viewModel: MediaViewModel
    let engine: VLCVideoEngine
    @Binding var isVisible: Bool

    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverEnabled
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// 막대를 끄는 동안의 위치(초)입니다. 손을 뗄 때 한 번만 옮기고, 끌기가 취소되면 저절로 비워집니다.
    @GestureState private var scrubPosition = TimeInterval?.none

    private struct AutoHideKey: Equatable {
        let isActive: Bool
        let seekCount: Int
    }

    private var showsControls: Bool {
        isVisible || isVoiceOverEnabled
    }

    private var position: TimeInterval {
        scrubPosition ?? viewModel.position
    }

    private var autoHideKey: AutoHideKey {
        AutoHideKey(
            isActive: isVisible && engine.hasStarted && viewModel.isPlaying && scrubPosition == nil
                && !viewModel.isChromePinned && !viewModel.isInfoSheetPresented && !isVoiceOverEnabled,
            seekCount: viewModel.seekCount
        )
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.3)
                .allowsHitTesting(false)
            playbackButtons
            VStack {
                Spacer()
                timeline
            }
        }
        .foregroundStyle(.white)
        .tint(.white)
        .opacity(showsControls ? 1 : 0)
        .allowsHitTesting(showsControls)
        .accessibilityHidden(!showsControls)
        .task(id: autoHideKey) {
            guard autoHideKey.isActive else {
                return
            }
            // 위쪽 막대도 함께 숨깁니다. 다른 동영상과 같게 10초를 기다립니다.
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled {
                withAnimation { isVisible = false }
            }
        }
    }

    private var playbackButtons: some View {
        HStack(spacing: 48) {
            skipButton("10초 뒤로", systemImage: "gobackward.10", seconds: -10)
            if viewModel.isPlaying, !engine.hasStarted {
                ProgressView()
                    .controlSize(.large)
                    .frame(width: 64, height: 64)
                    .accessibilityLabel("동영상을 여는 중")
            } else {
                Button {
                    viewModel.togglePlay()
                } label: {
                    Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 44))
                        .frame(width: 64, height: 64)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(viewModel.isPlaying ? "일시정지" : "재생")
            }
            skipButton("10초 앞으로", systemImage: "goforward.10", seconds: 10)
        }
    }

    private func skipButton(_ title: String, systemImage: String, seconds: TimeInterval) -> some View {
        Button {
            viewModel.seek(to: viewModel.position + seconds)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 30))
                .frame(width: 56, height: 56)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }

    private var timeline: some View {
        VStack(spacing: 0) {
            HStack {
                Text(MediaViewModel.timeText(position))
                    .accessibilityLabel("지난 시간 \(MediaViewModel.timeText(position))")
                Spacer()
                VLCTrackMenu(engine: engine, isAudio: true)
                VLCTrackMenu(engine: engine, isAudio: false)
                if viewModel.duration > 0 {
                    Text("-" + MediaViewModel.timeText(viewModel.duration - position))
                        .accessibilityLabel("남은 시간 \(MediaViewModel.timeText(viewModel.duration - position))")
                }
            }
            .font(.footnote.monospacedDigit())
            Slider(value: sliderValue, in: 0 ... max(viewModel.duration, 1))
                .disabled(viewModel.duration <= 0)
                .accessibilityLabel("재생 위치")
                .accessibilityValue(MediaViewModel.timeText(position))
                .frame(height: 44)
                .overlay { scrubArea }
        }
        // 갤러리가 안전 영역을 무시하므로 홈 막대와 카메라 자리를 직접 비웁니다.
        .padding(.horizontal, verticalSizeClass == .compact ? 64 : 20)
        .padding(.bottom, verticalSizeClass == .compact ? 44 : 96)
    }

    /// 기본 막대는 손잡이를 정확히 잡아야 움직이고, 빗나가면 다음 동영상으로 넘어가 버립니다.
    /// 막대 어디를 누르거나 끌어도 그 위치로 옮깁니다.
    private var scrubArea: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($scrubPosition) { value, position, _ in
                            position = time(at: value.location.x, width: proxy.size.width)
                        }
                        .onEnded { viewModel.seek(to: time(at: $0.location.x, width: proxy.size.width)) }
                )
        }
        .allowsHitTesting(viewModel.duration > 0)
        .accessibilityHidden(true)
    }

    private func time(at x: CGFloat, width: CGFloat) -> TimeInterval {
        min(max(x / max(width, 1), 0), 1) * viewModel.duration
    }

    private var sliderValue: Binding<Double> {
        Binding(
            get: { min(position, max(viewModel.duration, 1)) },
            // 손으로 끄는 것은 `scrubArea`가 받으므로 VoiceOver로 조절할 때만 불립니다.
            set: { viewModel.seek(to: $0) }
        )
    }
}

/// 음성·자막을 고르는 메뉴입니다.
///
/// 조절 막대는 재생 시간 때문에 0.5초마다 다시 그려집니다. 메뉴를 그 안에서 만들면 열어 둔 목록도
/// 그때마다 새로 만들어져 스크롤이 맨 위로 돌아가므로, 시간을 읽지 않는 뷰로 따로 둡니다.
private struct VLCTrackMenu: View {
    let engine: VLCVideoEngine
    let isAudio: Bool

    var body: some View {
        let tracks = isAudio ? engine.audioTracks : engine.subtitleTracks
        if tracks.count > 1 {
            Menu {
                Picker(isAudio ? "음성" : "자막", selection: selection) {
                    ForEach(tracks) { Text($0.title).tag($0.id) }
                }
                .pickerStyle(.inline)
            } label: {
                Label(isAudio ? "음성" : "자막", systemImage: isAudio ? "waveform" : "captions.bubble")
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, 8)
                    .frame(height: 44)
                    .contentShape(Rectangle())
            }
        }
    }

    private var selection: Binding<Int32> {
        isAudio
            ? Binding(get: { engine.audioTrackID }, set: { engine.selectAudioTrack($0) })
            : Binding(get: { engine.subtitleTrackID }, set: { engine.selectSubtitleTrack($0) })
    }
}
