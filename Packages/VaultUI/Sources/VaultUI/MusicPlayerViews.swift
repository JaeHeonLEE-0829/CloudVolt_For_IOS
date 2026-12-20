import AVKit
import SwiftUI
import VaultCore

/// 음악 전체 화면입니다. 아래로 쓸어내리면 작은 재생 막대로 바뀌고 계속 재생합니다.
struct NowPlayingView: View {
    @Bindable var player: MusicPlayer

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @GestureState private var scrubPosition: Double?
    @State private var downloadLocation: String?
    @State private var downloadFailed = false

    var body: some View {
        let layout = verticalSizeClass == .compact
            ? AnyLayout(HStackLayout(spacing: 32))
            : AnyLayout(VStackLayout(spacing: 32))
        layout {
            MusicArtworkView(artwork: player.artwork, cornerRadius: 12)
                .frame(maxWidth: 360, maxHeight: 360)
                .scaleEffect(player.isPlaying ? 1 : 0.85)
                .animation(.spring(duration: 0.4), value: player.isPlaying)
                .shadow(radius: player.isPlaying ? 20 : 8, y: 8)
            VStack(spacing: 24) {
                titles
                seekBar
                controls
                options
            }
            .frame(maxWidth: 480)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { background }
        .alert("내려받기를 시작했어요", isPresented: downloadNotice) {
            Button("확인", role: .cancel) {}
        } message: {
            Text("저장 위치: \(downloadLocation ?? "")\n전송 탭에서 진행 상황을 볼 수 있어요.")
        }
        .alert("내려받지 못했어요", isPresented: $downloadFailed) {
            Button("확인", role: .cancel) {}
        } message: {
            Text("잠시 후 다시 시도해 주세요.")
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(player.title)
                .font(.title2.bold())
                .lineLimit(2)
            Text(player.errorMessage ?? (player.isBusy ? "불러오는 중…" : player.artist ?? " "))
                .font(.title3)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var seekBar: some View {
        let shown = scrubPosition ?? player.position
        return VStack(spacing: 4) {
            Slider(
                // 손으로 누르고 끄는 것은 `scrubArea`가 받으므로 VoiceOver로 조절할 때만 불립니다.
                value: Binding(get: { shown }, set: { player.seek(to: $0) }),
                in: 0 ... max(player.duration, 1)
            )
            .disabled(player.duration <= 0)
            .frame(height: 44)
            .overlay { scrubArea }
            .accessibilityLabel("재생 위치")
            .accessibilityValue(MediaViewModel.timeText(shown))
            HStack {
                Text(MediaViewModel.timeText(shown))
                Spacer()
                Text(player.duration > 0 ? "-" + MediaViewModel.timeText(player.duration - shown) : "--:--")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }

    /// 막대 어디를 누르거나 끌어도 그 위치로 옮깁니다(동영상 막대와 같은 방식).
    /// 끌다가 취소되면 `scrubPosition`이 저절로 비워져 막대가 굳지 않습니다.
    private var scrubArea: some View {
        GeometryReader { proxy in
            let time = { (x: CGFloat) in min(max(x / max(proxy.size.width, 1), 0), 1) * player.duration }
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($scrubPosition) { value, position, _ in position = time(value.location.x) }
                        .onEnded { player.seek(to: time($0.location.x)) }
                )
        }
        .allowsHitTesting(player.duration > 0)
        .accessibilityHidden(true)
    }

    private var controls: some View {
        let needsRetry = player.errorMessage != nil
        return HStack {
            controlButton("이전 곡", systemImage: "backward.fill", size: 30) { player.previous() }
            Spacer()
            controlButton(
                needsRetry ? "다시 시도" : player.isPlaying ? "일시정지" : "재생",
                systemImage: needsRetry ? "arrow.clockwise" : player.isPlaying ? "pause.fill" : "play.fill",
                size: 44
            ) { player.togglePlay() }
                .keyboardShortcut(.space, modifiers: [])
                .opacity(player.isLoading ? 0 : 1)
                .overlay {
                    if player.isLoading {
                        ProgressView()
                            .controlSize(.large)
                            .accessibilityLabel("불러오는 중")
                    }
                }
            Spacer()
            controlButton("다음 곡", systemImage: "forward.fill", size: 30) { player.next() }
        }
        .padding(.horizontal, 24)
    }

    private var options: some View {
        HStack {
            let isShuffled = player.queue?.isShuffled == true
            controlButton("셔플", systemImage: "shuffle", size: 20) { player.toggleShuffle() }
                .foregroundStyle(isShuffled ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .accessibilityValue(isShuffled ? "켬" : "끔")
            Spacer()
            let mode = player.queue?.repeatMode ?? .off
            controlButton("반복", systemImage: mode == .one ? "repeat.1" : "repeat", size: 20) {
                player.cycleRepeatMode()
            }
            .foregroundStyle(mode == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
            .accessibilityValue(mode == .off ? "끔" : mode == .all ? "전체" : "한 곡")
            Spacer()
            AirPlayButton()
                .frame(width: 44, height: 44)
            if let download = player.actions.download, let item = player.currentItem {
                Spacer()
                controlButton("내려받기", systemImage: "arrow.down.circle", size: 20) {
                    Task {
                        do {
                            downloadLocation = try await download(item)
                        } catch {
                            downloadFailed = true
                        }
                    }
                }
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var background: some View {
        if let artwork = player.artwork {
            Image(uiImage: artwork)
                .resizable()
                .scaledToFill()
                .blur(radius: 60)
                .overlay(.background.opacity(0.6))
                .ignoresSafeArea()
                .accessibilityHidden(true)
        } else {
            VaultFileKind.audio.tintColor.opacity(0.12)
                .ignoresSafeArea()
        }
    }

    private var downloadNotice: Binding<Bool> {
        Binding(get: { downloadLocation != nil }, set: { if !$0 { downloadLocation = nil } })
    }

    private func controlButton(
        _ title: String,
        systemImage: String,
        size: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// 탐색하는 동안 아래에 떠 있는 작은 재생 막대입니다.
struct MiniMusicBar: View {
    @Bindable var player: MusicPlayer
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    MusicArtworkView(artwork: player.artwork, cornerRadius: 6)
                        .frame(width: 40, height: 40)
                    Text(player.errorMessage ?? player.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel("재생 화면 열기, \(player.title)")
            if player.isBusy {
                ProgressView()
                    .accessibilityLabel("불러오는 중")
            }
            let needsRetry = player.errorMessage != nil
            barButton(
                needsRetry ? "다시 시도" : player.isPlaying ? "일시정지" : "재생",
                systemImage: needsRetry ? "arrow.clockwise" : player.isPlaying ? "pause.fill" : "play.fill"
            ) { player.togglePlay() }
            barButton("다음 곡", systemImage: "forward.fill") { player.next() }
            barButton("재생 끝내기", systemImage: "xmark") { player.stop() }
        }
        .buttonStyle(.plain)
        .padding(8)
        .background(CloudVaultDesignTokens.raisedSurface, in: RoundedRectangle(cornerRadius: 20))
        .shadow(radius: 6, y: 2)
    }

    private func barButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body)
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }
}

private struct MusicArtworkView: View {
    let artwork: UIImage?
    let cornerRadius: CGFloat

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let artwork {
                    Image(uiImage: artwork)
                        .resizable()
                        .scaledToFill()
                } else {
                    GeometryReader { proxy in
                        Image(systemName: "music.note")
                            .font(.system(size: proxy.size.width * 0.4))
                            .foregroundStyle(VaultFileKind.audio.tintColor)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(VaultFileKind.audio.tintColor.opacity(0.2))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
    }
}

private struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context _: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .secondaryLabel
        return view
    }

    func updateUIView(_: AVRoutePickerView, context _: Context) {}
}
