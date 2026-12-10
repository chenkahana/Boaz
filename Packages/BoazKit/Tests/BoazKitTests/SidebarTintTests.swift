import Foundation
import Testing
@testable import BoazKit

@Suite("Sidebar tint")
struct SidebarTintTests {
    typealias RGBA = WindowTheme.RGBA

    private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.0001 }

    @Test func fourStopsFromTheSpaceColor() {
        let tint = SidebarTint(color: RGBA(red: 0.2, green: 0.4, blue: 1))
        #expect(tint.stops.map(\.location) == [0, 0.30, 0.62, 1])
        #expect(tint.stops.map(\.color.alpha) == [0.24, 0.13, 0.12, 0.36])
        // Top: the color itself.
        #expect(close(tint.stops[0].color.blue, 1) && close(tint.stops[0].color.red, 0.2))
        // 30%: 40% toward neutral gray.
        #expect(close(tint.stops[1].color.red, 0.2 + (0.5 - 0.2) * 0.4))
        // 62% and the bottom: 70% and 85% toward black.
        #expect(close(tint.stops[2].color.blue, 0.3))
        #expect(close(tint.stops[3].color.blue, 0.15))
    }

    @Test func extendedComponentsAreClamped() {
        let tint = SidebarTint(color: RGBA(red: 1.3, green: -0.2, blue: 0.5))
        #expect(tint.stops[0].color.red == 1)
        #expect(tint.stops[0].color.green == 0)
    }

    @Test func switchingSpacesInterpolatesEveryStop() {
        let work = SidebarTint(color: RGBA(red: 1, green: 0, blue: 0))
        let home = SidebarTint(color: RGBA(red: 0, green: 0, blue: 1))
        #expect(work.interpolated(to: home, amount: 0) == work)
        #expect(work.interpolated(to: home, amount: 1) == home)
        let half = work.interpolated(to: home, amount: 0.5)
        #expect(close(half.stops[0].color.red, 0.5) && close(half.stops[0].color.blue, 0.5))
        #expect(close(half.stops[3].color.alpha, 0.36))
        #expect(work.interpolated(to: home, amount: 3) == home)
    }

    @Test func distinctSpacesGetDistinctTints() {
        let tints = SpacePalette.all.map { palette in
            SidebarTint(color: RGBA(red: palette.accentRGB.red, green: palette.accentRGB.green, blue: palette.accentRGB.blue))
        }
        #expect(Set(tints).count == tints.count)
    }

    @Test func reduceTransparencyIsTheBackgroundEightPercentTowardTheSpace() {
        let solid = SidebarTint.solid(color: RGBA(red: 1, green: 0, blue: 0), over: RGBA(red: 0, green: 0, blue: 0))
        #expect(close(solid.red, 0.08) && solid.green == 0 && solid.alpha == 1)
    }
}
