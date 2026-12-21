import AVKit
import SwiftUI
import VaultCore

/// 시스템 플레이어(AVPlayer) 동영상 화면의 재생 조절 막대입니다.
///
/// `AVPlayerViewController`의 기본 재생 컨트롤은 뷰어 위쪽 막대(`ViewerTopBar`)와 같은 자리에
/// 자기 단추(X·PiP·AirPlay·음소거)를 그려 겹쳤습니다. 그래서 기본 컨트롤을 끄고 이 막대가
/// 위쪽 막대와 함께 숨고 나옵니다. VLC 동영상의 조절 막대(`VLCPlayerControls`)와 같은 모양과
/// 동작으로, 재생·일시정지, 10초 건너뛰기, 재생 위치 막대, 배속, 음소거, AirPlay, 화면 속 화면을 다룹니다.
struct VideoPlayerControls: View {
    let viewModel: MediaViewModel
    let streamPlayer: MediaStreamPlayer
    let pictureInPicture: VideoPictureInPicture

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// 막대를 끄는 동안의 위치(초)입니다. 손을 뗄 때 한 번만 옮기고, 끌기가 취소되면 저절로 비워집니다.
    @GestureState private var scrubPosition = TimeInterval?.none

    private var position: TimeInterval {
        scrubPosition ?? viewModel.position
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
    }

    @ViewBuilder
    private var playbackButtons: some View {
        if pictureInPicture.isActive {
            // PiP 창이 영상을 가져가는 동안 인라인 화면은 비므로, 어디서 재생 중인지 알려 줍니다.
            Label("화면 속 화면에서 재생 중", systemImage: "pip.enter")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.black.opacity(0.55), in: Capsule())
                .allowsHitTesting(false)
        } else {
            HStack(spacing: 48) {
                skipButton("10초 뒤로", systemImage: "gobackward.10", seconds: -10)
                Button {
                    viewModel.togglePlay()
                } label: {
                    Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 44))
                        .frame(width: 64, height: 64)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(viewModel.isPlaying ? "일시정지" : "재생")
                skipButton("10초 앞으로", systemImage: "goforward.10", seconds: 10)
            }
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
            HStack(spacing: 2) {
                Text(MediaViewModel.timeText(position))
                    .accessibilityLabel("지난 시간 \(MediaViewModel.timeText(position))")
                Spacer(minLength: 4)
                speedMenu
                muteButton
                AirPlayRouteButton()
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("AirPlay")
                if pictureInPicture.isSupported {
                    pictureInPictureButton
                }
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

    /// 재생 속도를 고르는 메뉴입니다. 기본 플레이어의 배속 단추 자리를 대신합니다.
    private var speedMenu: some View {
        Menu {
            Picker("재생 속도", selection: rate) {
                ForEach(PlaybackPreferences.supportedRates, id: \.self) { rate in
                    Text(PlaybackOptionsMenu.rateText(rate)).tag(rate)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text(rateText)
                .font(.footnote.weight(.semibold).monospacedDigit())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("재생 속도 \(rateText)")
    }

    private var rateText: String {
        let rate = viewModel.preferences.rate
        return rate == 1 ? "1×" : "\(rate.formatted())×"
    }

    private var rate: Binding<Double> {
        Binding(get: { viewModel.preferences.rate }, set: { viewModel.setRate($0) })
    }

    private var muteButton: some View {
        Button {
            streamPlayer.setMuted(!streamPlayer.isMuted)
        } label: {
            Image(systemName: streamPlayer.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(streamPlayer.isMuted ? "음소거 끄기" : "음소거")
    }

    private var pictureInPictureButton: some View {
        Button {
            pictureInPicture.toggle()
        } label: {
            Image(systemName: pictureInPicture.isActive ? "pip.exit" : "pip.enter")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(pictureInPicture.isActive ? "화면 속 화면 끝내기" : "화면 속 화면으로 보기")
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

/// 동영상을 AirPlay로 내보낼 기기를 고르는 시스템 단추입니다.
private struct AirPlayRouteButton: UIViewRepresentable {
    func makeUIView(context _: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .white
        // 동영상을 보는 중이므로 AirPlay 화면·스피커 기기를 먼저 보여 줍니다.
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_: AVRoutePickerView, context _: Context) {}
}
