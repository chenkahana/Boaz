#if BOAZ_CHROMIUM
import BoazKit
import Foundation

extension PageText {
    private struct ChromiumPayload: Decodable {
        struct Block: Decodable { let text: String? }
        let title: String
        let blocks: [Block]
        let jsonLD: [String]
    }

    @MainActor
    static func extract(from page: ChromiumEnginePageAdapter) async -> PageText? {
        try? await extractThrowing(from: page)
    }

    @MainActor
    static func extractThrowing(from page: ChromiumEnginePageAdapter) async throws -> PageText? {
            for _ in 0..<50 {
                try Task.checkCancellation()
                guard page.state.isLoading else { break }
                try await Task.sleep(for: .milliseconds(200))
            }
            try Task.checkCancellation()
            let original = page.state
            guard original.lifecycle == .active else { return nil }
            func unchanged() -> Bool {
                !Task.isCancelled && page.state.lifecycle == .active &&
                    page.state.navigationID == original.navigationID && page.state.url == original.url
            }
            var title = original.title
            var text = ""
            var jsonLD: [String] = []
            let raw = try await ChromiumTextTransfer.read(from: page, body: extractionScript)
            guard unchanged() else { return nil }
            if let payload = try? JSONDecoder().decode(ChromiumPayload.self, from: Data(raw.utf8)) {
                text = payload.blocks.compactMap(\.text).joined(separator: "\n")
                jsonLD = payload.jsonLD
                if title.isEmpty { title = payload.title }
            }
            if text.count < 400 {
                guard unchanged() else { return nil }
                let body = try await ChromiumTextTransfer.read(from: page,
                    body: "return document.body ? document.body.innerText : '';")
                guard unchanged() else { return nil }
                if body.count > text.count { text = body }
            }
            text = text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard unchanged(), !text.isEmpty else { return nil }
            let host = original.url?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""
            return PageText(title: title.trimmingCharacters(in: .whitespacesAndNewlines), host: host,
                            text: PageStructuredData.text(text, jsonLD: jsonLD))
    }
}
#endif
