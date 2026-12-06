import PDFKit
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
        try data.write(to: fileURL, options: .atomic)
    }

    /// A readable file name: the server's suggestion, else the page title, else "Document"; never a bare blob UUID.
    static func displayName(suggested: String?, url: URL?, pageTitle: String?) -> String {
        var base = suggested ?? ""
        if base.isEmpty || base.lowercased().hasPrefix("blob") || UUID(uuidString: (base as NSString).deletingPathExtension) != nil {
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

/// Boaz's PDF viewer: PDFKit's pages, with Save (to Files), Share and Print along the bottom. Print sends the PDF
/// itself, so it comes out as the document's pages, not as a rendering of a web page.
struct PDFViewerSheet: View {
    let item: PDFDocumentItem
    @Environment(\.dismiss) private var dismiss
    @State private var exporting = false

    var body: some View {
        NavigationStack {
            PDFKitView(data: item.data)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(item.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button { exporting = true } label: { Label("Save", systemImage: "square.and.arrow.down") }
                            .accessibilityIdentifier("Save PDF")
                        Spacer()
                        ShareLink(item: item.fileURL) { Label("Share", systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("Share PDF")
                        Spacer()
                        Button { PDFPrint.present(item) } label: { Label("Print", systemImage: "printer") }
                            .accessibilityIdentifier("Print PDF")
                    }
                }
                .fileExporter(isPresented: $exporting, document: PDFFile(data: item.data), contentType: .pdf,
                              defaultFilename: (item.name as NSString).deletingPathExtension) { _ in }
        }
    }
}

private struct PDFKitView: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = PDFDocument(data: data)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

private struct PDFFile: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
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
