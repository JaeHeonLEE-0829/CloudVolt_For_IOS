import SwiftUI
import VaultUI

/// VLCKit 동영상의 재생 조절 막대입니다. 재생 중에는 잠시 뒤 스스로 숨습니다.
struct VLCPlayerControls: View {
    let viewModel: MediaViewModel
    let engine: VLCVideoEngine
    @Binding var isVisible: Bool

    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverEnabled
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// 막대를 끄는 동안의 위치(초)입니다. 손을 뗄 때 한 번만 옮깁니다.
    @State private var scrubPosition: TimeInterval?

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
            isActive: isVisible && engine.hasStarted && viewModel.isPlaying && scrubPosition == nil,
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
            try? await Task.sleep(for: .seconds(4))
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
        VStack(spacing: 4) {
            HStack {
                Text(MediaViewModel.timeText(position))
                    .accessibilityLabel("지난 시간 \(MediaViewModel.timeText(position))")
                Spacer()
                trackMenu
                if viewModel.duration > 0 {
                    Text("-" + MediaViewModel.timeText(viewModel.duration - position))
                        .accessibilityLabel("남은 시간 \(MediaViewModel.timeText(viewModel.duration - position))")
                }
            }
            .font(.footnote.monospacedDigit())
            Slider(value: sliderValue, in: 0 ... max(viewModel.duration, 1)) { isEditing in
                if isEditing {
                    scrubPosition = viewModel.position
                } else if let scrubPosition {
                    viewModel.seek(to: scrubPosition)
                    self.scrubPosition = nil
                }
            }
            .disabled(viewModel.duration <= 0)
            .accessibilityLabel("재생 위치")
            .accessibilityValue(MediaViewModel.timeText(position))
        }
        // 갤러리가 안전 영역을 무시하므로 홈 막대와 카메라 자리를 직접 비웁니다.
        .padding(.horizontal, verticalSizeClass == .compact ? 64 : 20)
        .padding(.bottom, verticalSizeClass == .compact ? 24 : 44)
    }

    private var sliderValue: Binding<Double> {
        Binding(
            get: { min(position, max(viewModel.duration, 1)) },
            set: { newValue in
                // VoiceOver로 조절하면 끄는 동작 없이 값만 바뀝니다.
                if scrubPosition == nil {
                    viewModel.seek(to: newValue)
                } else {
                    scrubPosition = newValue
                }
            }
        )
    }

    @ViewBuilder
    private var trackMenu: some View {
        if engine.audioTracks.count > 1 || engine.subtitleTracks.count > 1 {
            Menu {
                if engine.audioTracks.count > 1 {
                    Picker("오디오", selection: audioSelection) {
                        ForEach(engine.audioTracks) { Text($0.title).tag($0.id) }
                    }
                }
                if engine.subtitleTracks.count > 1 {
                    Picker("자막", selection: subtitleSelection) {
                        ForEach(engine.subtitleTracks) { Text($0.title).tag($0.id) }
                    }
                }
            } label: {
                Image(systemName: "captions.bubble")
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .pickerStyle(.menu)
            .accessibilityLabel("오디오와 자막")
        }
    }

    private var audioSelection: Binding<Int32> {
        Binding(get: { engine.audioTrackID }, set: { engine.selectAudioTrack($0) })
    }

    private var subtitleSelection: Binding<Int32> {
        Binding(get: { engine.subtitleTrackID }, set: { engine.selectSubtitleTrack($0) })
    }
}
