import SwiftUI

extension EnvironmentValues {
    /// Present only inside Boaz-owned panels; never inherited by a page or the Duo's right rail.
    @Entry var phoneShellPalette: SuitePalette?
}

extension View {
    /// Local inks for native controls, without changing the window or the WebKit page's appearance.
    func phoneShellInks(_ palette: SuitePalette?) -> some View {
        modifier(PhoneShellInks(palette: palette))
    }

    /// Form and List draw their own opaque backgrounds by default. Replace only that fill for named themes.
    func phoneShellListBackdrop(_ palette: SuitePalette?) -> some View {
        modifier(PhoneShellListBackdrop(palette: palette))
    }
}

private struct PhoneShellInks: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let palette: SuitePalette?

    func body(content: Content) -> some View {
        // Keep one view identity while previewing, applying, or returning to System inside a live sheet.
        content
            .environment(\.phoneShellPalette, palette)
            .foregroundStyle(palette.map { AnyShapeStyle($0.ink(.text, contrast)) } ?? AnyShapeStyle(.foreground),
                             palette.map { AnyShapeStyle($0.ink(.muted, contrast)) } ?? AnyShapeStyle(.secondary))
            .tint(palette?.ink(.accent, contrast))
            .environment(\.colorScheme, palette?.colorScheme ?? scheme)
    }
}

private struct PhoneShellListBackdrop: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let palette: SuitePalette?

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(palette == nil ? .automatic : .hidden)
            .background {
                if let palette { palette.ink(.background, contrast).ignoresSafeArea(.container) }
            }
    }
}
