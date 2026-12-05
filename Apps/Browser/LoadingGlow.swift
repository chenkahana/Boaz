import SwiftUI

/// Thin gradient progress line with a glow while a page loads: the one loading signal, since the page area belongs to
/// the page. It never moves backwards during a load, and when the engine's estimate stalls (a server that hasn't
/// answered) it keeps creeping toward 90%, so a stuck site never reads as a stuck browser.
struct LoadingGlow: View {
    let progress: Double
    let isLoading: Bool
    var height: CGFloat = 3
    @State private var shown = 0.0

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(Theme.glow)
                .frame(width: proxy.size.width * shown, height: height)
                .shadow(color: Theme.violet.opacity(0.8), radius: 6)
                .opacity(isLoading ? 1 : 0)
                .motion(.quick, value: shown)
                .motion(.standard, value: isLoading)
        }
        .frame(height: 3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: progress) { if isLoading { shown = max(shown, progress) } }
        .task(id: isLoading) {
            guard isLoading else { shown = 1; return }
            withTransaction(Transaction(animation: nil)) { shown = progress }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                shown = max(shown, progress)
                if shown < 0.9 { shown += (0.9 - shown) * 0.04 }
            }
        }
    }
}
