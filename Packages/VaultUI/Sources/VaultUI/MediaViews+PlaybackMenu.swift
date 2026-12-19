import SwiftUI
import VaultCore

/// 동영상 뷰어 위쪽 막대의 재생 설정 메뉴입니다. 배속, 끝났을 때 할 일, 화면 크기를 고릅니다.
///
/// 시스템 플레이어와 VLC 플레이어가 같은 설정을 씁니다.
struct PlaybackOptionsMenu: View {
    let viewModel: MediaViewModel

    var body: some View {
        Menu {
            Picker(selection: rate) {
                ForEach(PlaybackPreferences.supportedRates, id: \.self) { rate in
                    Text(Self.rateText(rate)).tag(rate)
                }
            } label: {
                Label("재생 속도", systemImage: "speedometer")
            }
            .pickerStyle(.menu)
            // 메뉴를 연 동안에는 위쪽 막대가 저절로 숨지 않게 붙잡아 둡니다.
            .onAppear { viewModel.isChromePinned = true }
            .onDisappear { viewModel.isChromePinned = false }
            Picker(selection: endBehavior) {
                ForEach(PlaybackEndBehavior.allCases, id: \.self) { behavior in
                    Text(behavior.koreanTitle).tag(behavior)
                }
            } label: {
                Label("끝나면", systemImage: "repeat")
            }
            .pickerStyle(.menu)
            Picker(selection: scaleMode) {
                ForEach(VideoScaleMode.allCases, id: \.self) { mode in
                    Text(mode.koreanTitle).tag(mode)
                }
            } label: {
                Label("화면 크기", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .pickerStyle(.menu)
        } label: {
            Label("재생 설정", systemImage: "slider.horizontal.3")
        }
        .accessibilityLabel("재생 설정")
    }

    static func rateText(_ rate: Double) -> String {
        rate == 1 ? "1배 (보통)" : "\(rate.formatted())배"
    }

    private var rate: Binding<Double> {
        Binding(get: { viewModel.preferences.rate }, set: { viewModel.setRate($0) })
    }

    private var endBehavior: Binding<PlaybackEndBehavior> {
        Binding(get: { viewModel.preferences.endBehavior }, set: { viewModel.setEndBehavior($0) })
    }

    private var scaleMode: Binding<VideoScaleMode> {
        Binding(get: { viewModel.preferences.scaleMode }, set: { viewModel.setScaleMode($0) })
    }
}
