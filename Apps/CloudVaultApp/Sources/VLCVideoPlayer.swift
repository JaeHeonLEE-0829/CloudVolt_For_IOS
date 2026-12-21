import AVFoundation
import Combine
import SwiftUI
import UIKit
import VaultMedia
import VaultUI

extension FallbackVideoPlayer {
    /// MKV, AVI, WMV, FLV, WEBM을 VLCKit으로 재생합니다.
    static let vlc = FallbackVideoPlayer(
        supports: { VideoThumbnailService.requiresFallback(fileName: $0.name) },
        content: { AnyView(VLCVideoPlayerView(viewModel: $0)) }
    )
}

/// VLCKit 동영상 화면입니다. 시스템 플레이어 대신 갤러리 페이지 위에 얹습니다.
struct VLCVideoPlayerView: View {
    let viewModel: MediaViewModel

    @Environment(\.scenePhase) private var scenePhase
    @State private var engine = VLCVideoEngine()
    @State private var resumesAfterInterruption = false
    /// 두 손가락으로 벌려 정한 배율입니다.
    @State private var pinchZoom = 1.0
    /// 지금 벌리고 있는 동안의 배율입니다.
    @State private var pinchChange = 1.0

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if engine.hasStarted {
                    Color.black
                }
                VLCSurface(view: engine.surface)
                    .scaleEffect(zoom(in: proxy.size))
                    .allowsHitTesting(false)
                // 누르면 단추를 숨기거나 보이고, 누르고 있으면 빠르게 재생하고, 벌리면 확대하고, 아래로 쓸면 닫습니다.
                VLCTouchSurface(
                    onTap: {
                        if viewModel.isMiniPlayer {
                            viewModel.expand()
                        } else {
                            withAnimation { viewModel.hidesChrome.toggle() }
                        }
                    },
                    onClose: { viewModel.minimize() },
                    isChromeHidden: viewModel.hidesChrome,
                    onHoldChanged: { viewModel.setRateBoosted($0 && !viewModel.isMiniPlayer) },
                    onPinch: { scale, ended in
                        pinchChange = ended ? 1 : scale
                        if ended {
                            pinchZoom = min(max(pinchZoom * scale, 1), 5)
                        }
                    }
                )
                .accessibilityHidden(true)
                // 작은 화면에는 큰 재생 단추와 막대를 올리지 않습니다.
                if !viewModel.isMiniPlayer {
                    VLCPlayerControls(viewModel: viewModel, engine: engine, isVisible: showsControls)
                }
                if viewModel.isRateBoosted {
                    boostBadge
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .onChange(of: viewModel.effectiveRate, initial: true) { _, rate in
            engine.setRate(rate)
        }
        .onChange(of: viewModel.preferences.subtitleSize, initial: true) { _, size in
            engine.setSubtitleSize(size.relativeSize)
        }
        .task(id: viewModel.currentStreamURL) {
            await play(viewModel.currentStreamURL)
        }
        .onChange(of: viewModel.isPlaying) { _, isPlaying in
            playingChanged(isPlaying)
        }
        .onChange(of: viewModel.seekCount) { _, _ in
            engine.seek(to: viewModel.position)
        }
        .onChange(of: scenePhase) { _, phase in
            // 재생 중이면 소리를 이어 냅니다. 멈춘 채로 나가면 앱이 잠들어 프록시 소켓이 끊길 수 있어,
            // 닫아 두고 다시 재생할 때 새로 엽니다.
            if phase == .background, !viewModel.isPlaying {
                engine.stop()
            }
        }
        .onReceive(notifications(AVAudioSession.interruptionNotification)) { interruptionChanged($0) }
        .onReceive(notifications(AVAudioSession.routeChangeNotification)) { routeChanged($0) }
        .onDisappear {
            engine.stop()
        }
    }

    /// 재생 단추는 뷰어 위쪽 막대와 함께 숨고 나옵니다.
    private var showsControls: Binding<Bool> {
        Binding(get: { !viewModel.hidesChrome }, set: { viewModel.hidesChrome = !$0 })
    }

    /// 화면 채움이면 빈 곳이 없어질 만큼 키우고, 손가락으로 벌린 배율을 곱합니다.
    private func zoom(in size: CGSize) -> Double {
        let video = engine.videoSize
        var fill = 1.0
        if viewModel.preferences.scaleMode == .fill, video.width > 0, video.height > 0, size.width > 0, size.height > 0 {
            let ratio = (size.width / size.height) / (video.width / video.height)
            fill = Double(max(ratio, 1 / ratio))
        }
        return fill * min(max(pinchZoom * pinchChange, 1), 5)
    }

    private var boostBadge: some View {
        Label("\(viewModel.effectiveRate.formatted())배속", systemImage: "forward.fill")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.6), in: Capsule())
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 72)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func play(_ url: URL?) async {
        guard let url else {
            engine.stop()
            return
        }
        engine.subtitleURLs = await viewModel.externalSubtitleURLs()
        engine.trackKey = viewModel.currentItem?.id
        guard !Task.isCancelled else {
            return
        }
        engine.start(url: url)
        // 기본 앱처럼 열면 바로 재생합니다.
        if !viewModel.isPlaying {
            viewModel.togglePlay()
        }
        while !Task.isCancelled {
            engine.tick(viewModel: viewModel)
            engine.refreshLayout()
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// 끝까지 봤거나 백그라운드에 다녀와 플레이어가 없으면 주소부터 다시 받습니다.
    private func playingChanged(_ isPlaying: Bool) {
        if engine.isReady {
            engine.setPlaying(isPlaying, position: viewModel.position)
        } else if isPlaying, !viewModel.isLoading {
            Task {
                await viewModel.loadCurrentContent()
                if viewModel.errorMessage != nil {
                    pause()
                }
            }
        }
    }

    private func pause() {
        if viewModel.isPlaying {
            viewModel.togglePlay()
        }
    }

    private func notifications(_ name: Notification.Name) -> some Publisher<Notification, Never> {
        NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main)
    }

    private func interruptionChanged(_ notification: Notification) {
        let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
        if AVAudioSession.InterruptionType(rawValue: type) == .began {
            resumesAfterInterruption = viewModel.isPlaying
            pause()
            return
        }
        let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let shouldResume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
        if resumesAfterInterruption, !viewModel.isPlaying, shouldResume {
            viewModel.togglePlay()
        }
        resumesAfterInterruption = false
    }

    /// 이어폰을 빼면 스피커로 소리가 나지 않도록 멈춥니다.
    private func routeChanged(_ notification: Notification) {
        let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
        if AVAudioSession.RouteChangeReason(rawValue: reason) == .oldDeviceUnavailable {
            pause()
        }
    }
}

/// 영상 위에서 손길을 받는 투명한 판입니다.
private struct VLCTouchSurface: UIViewRepresentable {
    let onTap: () -> Void
    let onClose: () -> Void
    /// 위쪽 막대가 숨겨져 있는지 여부입니다. 숨겨져 있으면 화면 위쪽 절반의 아래 쓸기를
    /// 동영상 닫기가 아니라 위쪽 막대 꺼내기로 넘깁니다.
    let isChromeHidden: Bool
    let onHoldChanged: (Bool) -> Void
    let onPinch: (Double, Bool) -> Void

    func makeCoordinator() -> PlayerGestures {
        PlayerGestures()
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        context.coordinator.attach(to: view, holdAndPinch: true)
        return view
    }

    func updateUIView(_: UIView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onClose = onClose
        context.coordinator.isChromeHidden = isChromeHidden
        context.coordinator.onHoldChanged = onHoldChanged
        context.coordinator.onPinch = onPinch
    }
}

private struct VLCSurface: UIViewRepresentable {
    let view: UIView

    func makeUIView(context _: Context) -> UIView {
        view
    }

    func updateUIView(_: UIView, context _: Context) {}
}
