import SwiftUI
import UIKit

/// 공유 시트에 넘길 원본 파일입니다.
struct SharedOriginal: Identifiable {
    let url: URL

    var id: URL {
        url
    }
}

/// 시스템 공유 시트입니다. 공유가 끝나거나 취소되면 복호화된 임시 파일을 지웁니다.
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context _: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        let url = url
        controller.completionWithItemsHandler = { activity, completed, _, _ in
            // 앱만 고르고 취소하면 시트가 남아 다시 고를 수 있으므로 파일을 둡니다.
            if completed || activity == nil {
                try? FileManager.default.removeItem(at: url)
            }
        }
        return controller
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) {}
}
