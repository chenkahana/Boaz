import PDFKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// A PDF the page opened (a link, a download button, a `blob:` URL), shown in Boaz's own viewer instead of WebKit's
/// bare in-page one, which has no Save, Share or Print.
struct PDFDocumentItem: Identifiable {
    let id = UUID()
    let data: Data
    /// Always ends in `.pdf`.
    let name: String
    /// A copy in the temp folder under that name, so the share sheet offers the file, not anonymous data.
    let fileURL: URL

    init(data: Data, name: String) throws {
        self.data = data
        self.name = name
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Boaz PDF \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent(name)
        do { try data.write(to: fileURL, options: .atomic) } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Deletes the temporary copy once the viewer (and any share sheet opened from it) is gone.
    func removeFiles() { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

    /// A readable file name: the server's suggestion, else the page title, else "Document"; never a bare blob UUID.
    static func displayName(suggested: String?, url: URL?, pageTitle: String?) -> String {
        var base = suggested ?? ""
        if base.isEmpty || base.lowercased().hasPrefix("blob") || (base as NSString).deletingPathExtension.lowercased() == "unknown" || UUID(uuidString: (base as NSString).deletingPathExtension) != nil {
            let last = url?.lastPathComponent ?? ""
            let fromURL = url?.scheme == "blob" ? "" : last
            let title = (pageTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            base = !fromURL.isEmpty && UUID(uuidString: (fromURL as NSString).deletingPathExtension) == nil
                ? fromURL : (title.isEmpty ? "Document" : title)
        }
        let cleaned = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return cleaned.lowercased().hasSuffix(".pdf") ? cleaned : cleaned + ".pdf"
    }
}

/// Boaz's PDF viewer: the system's own Quick Look preview of the PDF, so Share (which carries Save to Files, AirDrop,
/// Copy and Print), Markup and the page thumbnails are the native iOS ones, not our own buttons and file browser.
struct PDFViewerSheet: View {
    let item: PDFDocumentItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        QuickLookPDF(url: item.fileURL, title: item.name, onDone: { dismiss() }).ignoresSafeArea()
    }
}

/// Quick Look inside a navigation controller: that is what gives it the system bar (title, Share, Markup) when it is
/// shown in a sheet, with our Done button to close.
private struct QuickLookPDF: UIViewControllerRepresentable {
    let url: URL
    let title: String
    let onDone: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(url: url, title: title, onDone: onDone) }

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .done, primaryAction: UIAction { _ in context.coordinator.onDone() })
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let item: Item
        let onDone: () -> Void
        init(url: URL, title: String, onDone: @escaping () -> Void) { item = Item(url: url, title: title); self.onDone = onDone }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { item }

        /// Names the document in the bar, so a PDF opened from a blob address reads as its file name, not "Unknown".
        final class Item: NSObject, QLPreviewItem {
            let previewItemURL: URL?
            let previewItemTitle: String?
            init(url: URL, title: String) { previewItemURL = url; previewItemTitle = title }
        }
    }
}

enum PDFPrint {
    @MainActor
    static func present(_ item: PDFDocumentItem) {
        guard UIPrintInteractionController.canPrint(item.data) else { return }
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = item.name
        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.printingItem = item.data
        controller.present(animated: true, completionHandler: nil)
    }
}
