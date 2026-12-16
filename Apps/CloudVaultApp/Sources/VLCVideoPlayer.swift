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
    @State private var showsControls = true
    @State private var resumesAfterInterruption = false

    var body: some View {
        ZStack {
            if engine.hasStarted {
                Color.black
            }
            VLCSurface(view: engine.surface)
                .allowsHitTesting(false)
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation { showsControls.toggle() }
                }
                .accessibilityHidden(true)
            VLCPlayerControls(viewModel: viewModel, engine: engine, isVisible: $showsControls)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            // 백그라운드에서는 프록시 소켓이 끊길 수 있어, 닫아 두고 다시 재생할 때 새로 엽니다.
            if phase == .background {
                pause()
                engine.stop()
            }
        }
        .onReceive(notifications(AVAudioSession.interruptionNotification)) { interruptionChanged($0) }
        .onReceive(notifications(AVAudioSession.routeChangeNotification)) { routeChanged($0) }
        .onDisappear {
            engine.stop()
        }
    }

    private func play(_ url: URL?) async {
        guard let url else {
            engine.stop()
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

private struct VLCSurface: UIViewRepresentable {
    let view: UIView

    func makeUIView(context _: Context) -> UIView {
        view
    }

    func updateUIView(_: UIView, context _: Context) {}
}
