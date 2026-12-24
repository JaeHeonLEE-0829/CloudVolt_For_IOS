import SwiftUI
import VaultCore

extension SafetyView {
    var lockSection: some View {
        Section {
            Toggle(isOn: biometricLockBinding) {
                Label("Face ID / Touch ID 잠금", systemImage: "faceid")
            }
            Picker(selection: autoLockBinding) {
                ForEach(AutoLockInterval.safetyOptions, id: \.self) { interval in
                    Text(interval.safetyKoreanTitle).tag(interval)
                }
            } label: {
                Label("자동 잠금 시간", systemImage: "timer")
            }
            .disabled(!viewModel.settings.isBiometricLockEnabled)
        } header: {
            Text("앱 잠금")
        } footer: {
            Text("잠금을 켜면 앱을 다시 열 때 Face ID나 Touch ID로 본인 확인을 해요. 백그라운드에서는 화면이 가려져요.")
        }
    }

    var biometricLockBinding: Binding<Bool> {
        Binding(
            get: { viewModel.settings.isBiometricLockEnabled },
            set: { newValue in
                Task { await viewModel.setBiometricLockEnabled(newValue) }
            }
        )
    }

    var autoLockBinding: Binding<AutoLockInterval> {
        Binding(
            get: { viewModel.settings.autoLockInterval },
            set: { newValue in
                Task { await viewModel.setAutoLockInterval(newValue) }
            }
        )
    }

    // MARK: - 화면 설정

    var appearanceSection: some View {
        Section("화면 설정") {
            Picker(selection: themeBinding) {
                ForEach(SafetyTheme.allCases, id: \.self) { theme in
                    Text(theme.koreanTitle).tag(theme)
                }
            } label: {
                Label("테마", systemImage: "circle.lefthalf.filled")
            }
            Picker(selection: fontSizeBinding) {
                ForEach(SafetyFontSize.allCases, id: \.self) { fontSize in
                    Text(fontSize.koreanTitle).tag(fontSize)
                }
            } label: {
                Label("글자 크기", systemImage: "textformat.size")
            }
            Picker(selection: noteAutoHideBinding) {
                ForEach(SafetySettings.noteAutoHideOptions, id: \.self) { seconds in
                    Text("\(seconds)초").tag(seconds)
                }
            } label: {
                Label("알림 자동 닫힘", systemImage: "bell.badge")
            }
            if let browserViewModel {
                Picker(selection: deleteUndoBinding(browserViewModel)) {
                    ForEach(DeleteUndoDuration.allCases, id: \.self) { duration in
                        Text(duration.koreanTitle).tag(duration)
                    }
                } label: {
                    Label("지운 뒤 되돌릴 수 있는 시간", systemImage: "arrow.uturn.backward")
                }
            }
        }
    }

    var themeBinding: Binding<SafetyTheme> {
        Binding(
            get: { viewModel.settings.theme },
            set: { newValue in
                Task { await viewModel.setTheme(newValue) }
            }
        )
    }

    var fontSizeBinding: Binding<SafetyFontSize> {
        Binding(
            get: { viewModel.settings.fontSize },
            set: { newValue in
                Task { await viewModel.setFontSize(newValue) }
            }
        )
    }

    var noteAutoHideBinding: Binding<Int> {
        Binding(
            get: { viewModel.settings.noteAutoHideSeconds },
            set: { newValue in
                Task { await viewModel.setNoteAutoHideSeconds(newValue) }
            }
        )
    }

    var receivesTestReleasesBinding: Binding<Bool> {
        Binding(
            get: { viewModel.settings.receivesTestReleases },
            set: { newValue in
                Task { await viewModel.setReceivesTestReleases(newValue) }
            }
        )
    }

    func deleteUndoBinding(_ browserViewModel: BrowserViewModel) -> Binding<DeleteUndoDuration> {
        Binding(
            get: { browserViewModel.deleteUndoDuration },
            set: { browserViewModel.deleteUndoDuration = $0 }
        )
    }

    func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
