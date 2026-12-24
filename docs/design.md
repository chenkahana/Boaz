# Mac sidebar design rules

The Mac sidebar and its tab list follow these rules. The tokens live in `SidebarStyle`
([`Sidebar.swift`](../Apps/macOS/Views/Sidebar.swift)); change them there, not per view.

## Type

- The system font (SF Pro), never the rounded design.
- Rows 15 pt regular; the selected row 15 pt medium. Settings › General › Sidebar text size sets rows to 14, 15 or
  17 pt; headers and the title keep their offset (-3 pt, +1 pt).
- Section headers 12 pt semibold. The space title 16 pt semibold.
- Every other chrome size comes from the same base through `ChromeType` (`Sidebar.swift`): sidebar glyphs base − 3
  semibold, the command bar field base + 4, its rows base − 1 and captions base − 4, Library panel labels
  base − 4 but never under 11 pt. The iPhone uses text styles only, never fixed sizes for text.

## Spacing

- Rows are 34 pt tall with 2 pt between them, 8 pt side padding, and 8 pt between sections. The line above Today
  has 8 pt above and below it; the space buttons at the bottom sit 10 pt apart.
- Elsewhere, spacing and corners come from `Spacing` (2, 4, 6, 8, 12, 16, 20, 24, 32) and `Radius` (Mac: icon 6, row
  8, tile 10, card 12, panel 16; iPhone: 8, 12, 16, 20, 28) in `Apps/Shared/Theme/Layout.swift`. A container inset in
  another takes `Radius.concentric(in:inset:)`.

## Fills

- Outside the glass sidebar (flyouts, lists, Settings), selection is one flat fill: the label color at 12% (24% with
  Increase Contrast). Hover is half that, 6%. No glow, shadow or border on a selected row. A drop target may outline
  itself in the space's tint.
- In the glass sidebar, tab rows stay flat, and favorites, the address field, the rail and the space bead are glass
  beads with a rim and a small shadow: see [Glass sidebar](#glass-sidebar).

## Contrast

- Text and icons read at 4.5:1 (WCAG AA) or better, in Light and Dark, on every space theme, including over the hover
  and selection fills. Primary text is `SpaceStyle.foreground`; dimmer text and icons use the secondary foreground
  style (`SpaceStyle.secondaryOnFills`), never a lowered opacity.
- Disabled controls are the only exception.

## Backdrop

- The window wears the space's theme (Customize Space) and nothing else: pages never tint the sidebar. The one thing
  in it that wears a page's color is the open tab's selection, which belongs to the page (see
  [Glass sidebar](#glass-sidebar)).
- On the Mac a space looks the same in Light and Dark: the system's appearance never changes its colors. It draws the
  color Customize Space picks (the theme's light palette) unless the theme pins Dark, and its text and glass take the
  appearance that color reads as (white text where white reads better than black), or the one the theme pins
  (`SpaceStyle`). Pages keep following the system. The iPhone follows the system.
- Grain and the light streak from the top corner are theme options (Customize Space), off by default.

## Full address

- The sidebar's address pill shows only the site. A space can keep a page's whole address in view instead: Customize
  Space › Show the full address takes a regular expression, matched anywhere in the address (host, path or query).
  While the page in front matches, a slim bar above it shows the full address, edited or not; clicking it edits the
  address (`FullAddressBar`, [`SpaceFullAddress.swift`](../Apps/macOS/Model/SpaceFullAddress.swift)). Arc's Dev Tabs,
  per space. Only the pattern is kept, on this Mac; never the addresses it matched.

## Glass sidebar

- The sidebar is a glass card floating 6 pt in from the window's edges, its corners concentric with the window's
  (`glassPanel`, [`GlassSidebar.swift`](../Apps/macOS/Views/GlassSidebar.swift)). The glass is in the lighting, not
  in more blur: the space's own backdrop exactly as the window draws it (its colors, texture and light streak, as
  see-through as the theme asks, over a thin material), a 2 pt rim lit from the top and a deep two-layer shadow. Never add a blur view per row. 6 pt, not the page card's 8, keeps the
  card's corner curve clear of the traffic lights.
- Tab rows are flat; under the pointer they take a faint wash (`SidebarStyle.hover`). The open tab wears its site's
  own background where it meets the page, `SiteEdges.left` (the page-sized layers at the page's left edge, so it
  holds still while the page scrolls past cards and sections), and runs
  out to the page, over the sidebar's edge and the resize gap, with concave 12 pt fillets where it meets the card,
  so tab and page read as one surface (`MergingTabShape`). Until the page is read it takes the page card's color.
  Floating over the page (the rail's sidebar, the peek) it can't reach the page, so it's a glass pill in the site's
  color (white until the page is read). In a split, each open tab wears its own page's color.
- Tabs picked with ⌘ or ⇧ take the flat selection fill (`SidebarStyle.selection`), a picked favorite a ring in the
  space's tint; the open tab keeps its site's color. Dragged together, the card carries their count and the rest dim.
- The Mac reads a page's colors when it settles, when its title changes on the same document (a single-page app's
  route), when it comes into view and when the appearance changes (`BrowserState.followSiteEdges`); a page or site
  seen before shows its last colors at once. Incognito's are never remembered. Error pages keep the card's color.
- The open tab's text is chosen against its fill: the fill's own appearance (`SiteColor.colorScheme`), with the
  title and its dimmer text passed through `Contrast.legible(_, on: [fill], minimum: 4.5)` (`selectedInk`).
- The sidebar draws the selection (`OpenTabIndicator`), not the row: the tab list's scroll view clips its rows, and
  one selection can travel. When the open tab changes it travels to the new row: the edge ahead leads on a spring
  (response 0.30, damping 0.62), the edge behind follows on a softer one (response 0.42, damping 0.70), so it
  stretches toward the row, overshoots once by at most 4 pt and settles within about 0.4 s. It stretches to at most
  2.5 rows, however far it goes. Its color crossfades on the way (`SiteEdges.fade`), and the new row's text takes
  its ink 120 ms in, over 0.18 s, as the selection arrives. Scrolling, resizing and text size move it with its row,
  never behind it; a row that moves while the selection is still on its way (the list scrolling it into view) is
  followed on the same springs. It appears with a 0.18 s scale and fade when there's nothing to travel from or either
  row is off the list; a split's tabs snap. Reduce Motion crossfades position and color in 0.15 s instead.
- Favorites and the address field are glass (`GlassBead`): a white sheen top to bottom, a rim lit from the top and a
  small shadow. Favorites are washed with the site's color.
- The spaces sit in one Liquid Glass pill (`SpacePill`, `.glassEffect`). Each slot is 30 pt tall and up to 42 pt
  wide (30 when crowded, 22 when that doesn't fit, then only the current space; never a scroll view, since a
  sideways scroll over the sidebar switches spaces); the other spaces' icons are gray at 55%, the current one's in color, on a white bead that
  slides behind the icons to the space you pick (spring, response 0.38, damping 0.86; Reduce Motion cuts).
- Text is measured on the backdrop as drawn; a see-through theme's over both black and white, since any desktop can
  show under it.
- A space switch moves the card's colors and cross-fades the rows in one 0.28 s ease-out
  (`SidebarGlass.switchAnimation`). Incognito is violet glass (`SidebarTint` over a thin material). Reduce
  Transparency makes the sidebar solid, the theme at full strength; Increase Contrast adds a 2 pt edge and takes the
  label color.
- The header's chevron opens the space switcher. Flyouts and tooltips are glass too and close when the space
  changes; tooltips wait 300 ms.
- Settings › Theme › Sidebar: Expanded (the default) or Auto-collapse, an 80 pt rail of 40 pt glass beads (the selected one white) that opens over the page after
  the pointer rests on it for 300 ms and closes 200 ms after it leaves (the keyboard works the rail's own buttons). The rail and the
  sidebar it opens to are one glass card, which widens with a spring (response 0.35, damping 0.86, `AutoCollapseSidebar.spring`) and then shows its rows; closing, the rows go
  first. A click in the rail just does what it asks, without opening it.

## Motion

- Curves come from the tokens in `Apps/Shared/Theme/Motion.swift`, never from literals: `quick` for hover, press and
  selection (`SidebarStyle.motion`, smooth 0.2 s on the Mac), `standard` for panels, list changes and toasts (smooth
  0.2 s), `emphasized` for presenting a hero and the space switch (a 0.25 s spring; the sidebar's own re-tint is the
  glass sidebar's 0.28 s ease-out), and `gesture(velocity:)` for
  anything a finger lets go of, carrying its speed. A transition takes about 0.2 s: longer reads as the app being slow.
- With Reduce Motion, nothing moves or scales: hover lifts stay put, and the space switch and the auto-collapse
  rail cut instead of moving. The tokens
  read the setting themselves (`withMotion(_:)` in models, `.motion(_:value:)` in views).

## Haptics

- One haptic per meaningful moment (a commit, a threshold crossed, a snap), never on scrolling, hover or a plain tap.
  Call sites name the moment from `Apps/Shared/Theme/Haptics.swift`: `.sensoryFeedback(Haptics.tabChanged.feedback,
  trigger:)` on the iPhone, `Haptics.snap.play()` on the Mac trackpad.
