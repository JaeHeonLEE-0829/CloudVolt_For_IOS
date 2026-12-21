import AVKit
import SwiftUI
import VaultCore

/// 시스템 플레이어(AVPlayer) 동영상 화면의 재생 조절 막대입니다.
///
/// `AVPlayerViewController`의 기본 재생 컨트롤은 뷰어 위쪽 막대(`ViewerTopBar`)와 같은 자리에
/// 자기 단추(X·PiP·AirPlay·음소거)를 그려 겹쳤습니다. 그래서 기본 컨트롤을 끄고 이 막대가
/// 위쪽 막대와 함께 숨고 나옵니다. 모양은 시스템 플레이어의 유리 재질 단추와 재생 막대를
/// 따른 capsule 패널과 재질 원형 단추로 맞추고, 재생·일시정지, 10초 건너뛰기, 재생 위치 막대,
/// 배속, 음소거, AirPlay, 화면 속 화면을 다룹니다.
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
            // 단추 뒤를 위아래로만 살짝 어둡게 해 밝은 영상 위에서도 읽히게 합니다.
            // 화면 한가운데는 그대로 두어 영상이 어둡게 덮이지 않습니다.
            controlsShade
                .allowsHitTesting(false)
            playbackButtons
            VStack {
                Spacer()
                timelinePanel
            }
        }
        .foregroundStyle(.white)
        .tint(.white)
    }

    private var controlsShade: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0.42), location: 0),
                .init(color: .black.opacity(0.12), location: 0.3),
                .init(color: .clear, location: 0.52),
                .init(color: .black.opacity(0.18), location: 0.76),
                .init(color: .black.opacity(0.58), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    @ViewBuilder
    private var playbackButtons: some View {
        if pictureInPicture.isActive {
            // PiP 창이 영상을 가져가는 동안 인라인 화면은 비므로, 어디서 재생 중인지 알려 줍니다.
            VStack(spacing: 12) {
                Label("화면 속 화면에서 재생 중", systemImage: "pip.enter")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.28), radius: 14, y: 5)
                    .allowsHitTesting(false)
                // PiP 중 영상이 바뀌거나 시간이 어긋날 때 바로 누를 수 있는 플랜 B 복구 단추입니다.
                Button {
                    _ = viewModel.recoverPlayback(reason: .userRequested)
                } label: {
                    Label("재생 문제 복구", systemImage: "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                }
                .accessibilityLabel("재생 문제 복구 (재동기화)")
            }
        } else {
            HStack(spacing: 34) {
                skipButton("10초 뒤로", systemImage: "gobackward.10", seconds: -10)
                Button {
                    viewModel.togglePlay()
                } label: {
                    Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .frame(width: 76, height: 76)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
                        .contentShape(Circle())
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
                .font(.system(size: 22, weight: .semibold))
                .frame(width: 54, height: 54)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
                .contentShape(Circle())
        }
        .accessibilityLabel(title)
    }

    /// 아래쪽 재생 막대와 음소거·AirPlay·PiP·배속 단추를 한 유리 패널에 모읍니다.
    private var timelinePanel: some View {
        VStack(spacing: 4) {
            scrubber
            HStack(spacing: 2) {
                Text(MediaViewModel.timeText(position))
                    .accessibilityLabel("지난 시간 \(MediaViewModel.timeText(position))")
                Spacer(minLength: 4)
                speedMenu
                muteButton
                AirPlayRouteButton()
                    .frame(width: 40, height: 40)
                    .accessibilityLabel("AirPlay")
                if pictureInPicture.isSupported {
                    pictureInPictureButton
                }
                if viewModel.duration > 0 {
                    Text("-" + MediaViewModel.timeText(viewModel.duration - position))
                        .accessibilityLabel("남은 시간 \(MediaViewModel.timeText(viewModel.duration - position))")
                }
            }
            .font(.footnote.weight(.semibold).monospacedDigit())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.3), radius: 18, y: 6)
        // 갤러리가 안전 영역을 무시하므로 다이나믹 아일랜드와 홈 막대·카메라 자리를 직접 비웁니다.
        .padding(.horizontal, verticalSizeClass == .compact ? 64 : 16)
        .padding(.bottom, verticalSizeClass == .compact ? 24 : 72)
    }

    /// 재생 위치 막대입니다. 막대 어디를 누르거나 끌어도 그 위치로 옮깁니다.
    /// 기본 막대는 손잡이를 정확히 잡아야 움직이고, 빗나가면 다음 동영상으로 넘어가 버립니다.
    private var scrubber: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let fraction = progressFraction(width: width)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.24))
                    .frame(height: 6)
                Capsule()
                    .fill(.white)
                    .frame(width: max(6, width * fraction), height: 6)
                Circle()
                    .fill(.white)
                    .frame(width: 16, height: 16)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .offset(x: min(max(0, width * fraction - 8), max(0, width - 16)))
            }
            .frame(maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($scrubPosition) { value, position, _ in
                        guard viewModel.duration > 0 else {
                            return
                        }
                        position = time(at: value.location.x, width: width)
                    }
                    .onEnded { value in
                        guard viewModel.duration > 0 else {
                            return
                        }
                        viewModel.seek(to: time(at: value.location.x, width: width))
                    }
            )
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("재생 위치")
        .accessibilityValue(MediaViewModel.timeText(position))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                viewModel.seek(to: position + 10)
            case .decrement:
                viewModel.seek(to: position - 10)
            @unknown default:
                break
            }
        }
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
                .font(.caption.weight(.bold).monospacedDigit())
                .frame(minWidth: 40, minHeight: 40)
                .background(.white.opacity(0.12), in: Capsule())
                .contentShape(Capsule())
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
                .frame(width: 40, height: 40)
                .background(.white.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .accessibilityLabel(streamPlayer.isMuted ? "음소거 끄기" : "음소거")
    }

    private var pictureInPictureButton: some View {
        Button {
            pictureInPicture.toggle()
        } label: {
            Image(systemName: pictureInPicture.isActive ? "pip.exit" : "pip.enter")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 40, height: 40)
                .background(.white.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .accessibilityLabel(pictureInPicture.isActive ? "화면 속 화면 끝내기" : "화면 속 화면으로 보기")
    }

    private func progressFraction(width: CGFloat) -> CGFloat {
        guard viewModel.duration > 0, width > 0 else {
            return 0
        }
        return CGFloat(min(max(position / viewModel.duration, 0), 1))
    }

    private func time(at x: CGFloat, width: CGFloat) -> TimeInterval {
        min(max(x / max(width, 1), 0), 1) * viewModel.duration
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
