import SwiftUI

/// Chrome's status line for a slow site: after a second without the new page, which site Boaz is waiting on. It sits
/// on the old page, which stays readable, and goes the moment the new page arrives.
struct WaitingLine: View {
    let host: String

    var body: some View {
        Text("Waiting for \(host)…")
            .font(.caption).monospacedDigit().lineLimit(1).truncationMode(.middle)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.vertical, 4)
            // Opaque, not a material: nothing blurs the page. Inset so the chip's corner is concentric with the pane's.
            .background(Self.chip, in: .rect(cornerRadius: Radius.icon, style: .continuous))
            .padding(Radius.card - Radius.icon)
            .allowsHitTesting(false)
    }

    #if os(macOS)
    private static let chip = Color(nsColor: .windowBackgroundColor)
    #else
    private static let chip = Color(.systemBackground)
    #endif
}
