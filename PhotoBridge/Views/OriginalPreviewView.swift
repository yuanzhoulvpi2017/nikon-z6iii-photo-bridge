import QuickLook
import SwiftUI
import UIKit

struct OriginalPreviewView: View {
    let file: ImportedFile
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if QLPreviewController.canPreview(file.url as NSURL) {
                    OriginalQuickLook(url: file.url)
                } else {
                    ContentUnavailableView(
                        "当前无法预览",
                        systemImage: "doc",
                        description: Text("可以通过分享按钮打开或保存原文件。")
                    )
                }
            }
            .navigationTitle(file.filename)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: file.url) {
                        Label("分享原文件", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }
}

private struct OriginalQuickLook: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}
