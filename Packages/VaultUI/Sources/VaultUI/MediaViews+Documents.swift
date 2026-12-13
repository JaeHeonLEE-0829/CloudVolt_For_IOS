import SwiftUI
import VaultCore
#if canImport(PDFKit) && canImport(UIKit)
    import PDFKit
    import UIKit
#endif
#if canImport(QuickLook) && canImport(UIKit)
    import QuickLook
    import UIKit
#endif

/// PDF 뷰어입니다. `PDFKit`이 있는 플랫폼에서는 실제 `PDFView`를 쓰고,
/// 데이터가 비어 있으면(목) 자리 표시를 보여줍니다.
struct PDFViewerView: View {
    @Bindable var viewModel: MediaViewModel

    var body: some View {
        Group {
            if let data = viewModel.pdfData, !data.isEmpty {
                pdfSurface(data: data)
            } else if viewModel.isLoading {
                ProgressView("PDF를 불러오는 중…")
                    .accessibilityLabel("PDF를 불러오는 중")
            } else {
                ContentUnavailableView {
                    Label("PDF 미리보기", systemImage: "doc.richtext")
                } description: {
                    Text("PDF 내용을 불러오면 여기에 문서가 표시돼요.")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel("PDF 문서 \(viewModel.currentItem?.name ?? "")")
    }

    private func pdfSurface(data: Data) -> some View {
        #if canImport(PDFKit) && canImport(UIKit)
            PDFKitView(data: data)
        #else
            ContentUnavailableView {
                Label("PDF 미리보기", systemImage: "doc.richtext")
            } description: {
                Text("이 플랫폼에서는 PDF 미리보기를 지원하지 않아요. (\(data.count)바이트)")
            }
        #endif
    }
}

#if canImport(PDFKit) && canImport(UIKit)
    /// `PDFView`를 SwiftUI에 연결하는 경계입니다.
    struct PDFKitView: UIViewRepresentable {
        let data: Data

        func makeCoordinator() -> Coordinator {
            Coordinator()
        }

        func makeUIView(context: Context) -> PDFView {
            let pdfView = PDFView()
            pdfView.autoScales = true
            pdfView.displayMode = .singlePageContinuous
            pdfView.document = PDFDocument(data: data)
            context.coordinator.loadedData = data
            return pdfView
        }

        func updateUIView(_ pdfView: PDFView, context: Context) {
            // 항목이 바뀌어 데이터가 달라졌을 때만 문서를 교체합니다.
            if context.coordinator.loadedData != data {
                pdfView.document = PDFDocument(data: data)
                context.coordinator.loadedData = data
            }
        }

        final class Coordinator {
            var loadedData: Data?
        }
    }
#endif

/// 텍스트 뷰어입니다. 모노스페이스 글꼴과 줄바꿈 토글을 제공합니다.
struct TextViewerView: View {
    @Bindable var viewModel: MediaViewModel
    @State private var wrapsLines = true

    var body: some View {
        Group {
            if let text = viewModel.textContent, !text.isEmpty {
                ScrollView(wrapsLines ? .vertical : [.vertical, .horizontal]) {
                    Text(text)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .frame(
                            maxWidth: wrapsLines ? .infinity : nil,
                            alignment: .leading
                        )
                        .padding(16)
                }
            } else if viewModel.isLoading {
                ProgressView("텍스트를 불러오는 중…")
                    .accessibilityLabel("텍스트를 불러오는 중")
            } else {
                ContentUnavailableView {
                    Label("텍스트 미리보기", systemImage: "doc.text")
                } description: {
                    Text("텍스트 내용을 불러오면 여기에 표시돼요.")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $wrapsLines) {
                    Label("줄바꿈", systemImage: "text.word.spacing")
                }
                .toggleStyle(.button)
                .accessibilityLabel("줄바꿈")
                .accessibilityValue(wrapsLines ? "켬" : "끔")
            }
        }
        .accessibilityLabel("텍스트 문서 \(viewModel.currentItem?.name ?? "")")
    }
}

/// QuickLook 경계 뷰입니다. 로컬 파일 URL이 준비되면
/// `QLPreviewController`로 보여주고, 없으면(목) 자리 표시를 보여줍니다.
///
/// 복호화된 로컬 파일은 `MediaActions.localFileURL` 경계로 받습니다.
struct QuickLookBoundaryView: View {
    @Bindable var viewModel: MediaViewModel
    @State private var fileURL: URL?
    @State private var didLoad = false

    var body: some View {
        Group {
            #if canImport(QuickLook) && canImport(UIKit)
                if let fileURL {
                    QuickLookPreviewView(url: fileURL)
                } else {
                    placeholder
                }
            #else
                placeholder
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: viewModel.currentItem?.id) {
            didLoad = false
            fileURL = await viewModel.localFileURL()
            didLoad = true
        }
        .accessibilityLabel("미리보기 \(viewModel.currentItem?.name ?? "")")
    }

    private var placeholder: some View {
        ContentUnavailableView {
            Label(
                viewModel.currentItem?.name ?? "미리보기",
                systemImage: viewModel.currentItem?.kind.systemImage ?? "doc"
            )
        } description: {
            Text(
                didLoad
                    ? "이 파일은 QuickLook 미리보기로 열 수 있어요. 파일이 준비되면 여기에 표시돼요."
                    : "미리보기를 준비하고 있어요."
            )
        }
    }
}

#if canImport(QuickLook) && canImport(UIKit)
    /// `QLPreviewController`를 SwiftUI에 연결하는 경계입니다.
    struct QuickLookPreviewView: UIViewControllerRepresentable {
        let url: URL

        func makeCoordinator() -> Coordinator {
            Coordinator(url: url)
        }

        func makeUIViewController(context: Context) -> QLPreviewController {
            let controller = QLPreviewController()
            controller.dataSource = context.coordinator
            return controller
        }

        func updateUIViewController(_ controller: QLPreviewController, context: Context) {
            if context.coordinator.url != url {
                context.coordinator.url = url
                controller.reloadData()
            }
        }

        /// 미리보기 항목 하나를 제공하는 데이터 소스입니다.
        final class Coordinator: NSObject, QLPreviewControllerDataSource {
            var url: URL

            init(url: URL) {
                self.url = url
            }

            func numberOfPreviewItems(in _: QLPreviewController) -> Int {
                1
            }

            func previewController(
                _: QLPreviewController,
                previewItemAt _: Int
            ) -> QLPreviewItem {
                url as NSURL
            }
        }
    }
#endif
