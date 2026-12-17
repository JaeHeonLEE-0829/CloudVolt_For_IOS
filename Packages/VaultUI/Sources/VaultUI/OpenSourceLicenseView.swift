import SwiftUI

extension SafetyView {
    var licenseSection: some View {
        Section("정보") {
            NavigationLink {
                OpenSourceLicenseView()
            } label: {
                Label("오픈소스 라이선스", systemImage: "doc.text")
            }
        }
    }
}

/// LGPL이 요구하는 고지, 소스 위치, 라이선스 전문입니다.
private struct OpenSourceLicenseView: View {
    private static let sourceURL = URL(string: "https://code.videolan.org/videolan/VLCKit/-/tree/3.7.5")

    @State private var licenseText = ""

    var body: some View {
        VaultList {
            Section {
                Text("MKV, AVI, WMV, FLV, WEBM 동영상은 VideoLAN의 MobileVLCKit 3.7.5로 재생해요. GNU LGPL 2.1 라이선스를 따르고, 코드를 고치지 않고 별도 프레임워크로 넣었어요.")
                if let sourceURL = Self.sourceURL {
                    Link("소스 코드 보기", destination: sourceURL)
                }
            } header: {
                Text("MobileVLCKit (VLC)")
            }
            Section("GNU LGPL 2.1") {
                Text(licenseText)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
        }
        .navigationTitle("오픈소스 라이선스")
        .task {
            if let url = Bundle.main.url(forResource: "MobileVLCKit-LICENSE", withExtension: "txt") {
                licenseText = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            }
        }
    }
}
