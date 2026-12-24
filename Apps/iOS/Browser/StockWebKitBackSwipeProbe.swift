#if DEBUG
import Foundation
import SwiftUI
import WebKit

/// Acceptance branch only. Same SwiftUI WebKit view and gesture switch as Boaz, without its page hosting,
/// modifiers, observers, overlays, navigation policy or toolbar. Reproduce the measured Duo viewport.
struct StockWebKitBackSwipeProbe: View {
    let url: URL
    @State private var page = WebPage()
    @State private var started = false

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                WebView(page)
                    .webViewBackForwardNavigationGestures(.enabled)
                    .frame(width: proxy.size.width - 85, height: proxy.size.height)
                Button("Stock Back") {
                    if let previous = page.backForwardList.backList.last { _ = page.load(previous) }
                }
                .frame(width: 85)
            }
            .background(Color(.systemBackground))
        }
        .ignoresSafeArea()
        .task {
            guard !started else { return }
            started = true
            _ = page.load(URLRequest(url: url))
        }
    }
}
#endif
