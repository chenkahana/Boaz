# Architecture

Boaz is two native SwiftUI apps (iPhone and Mac) and two iOS extensions over one Swift package, **BoazKit**. This
document explains how the pieces fit together and the rules each layer follows.

## Targets

| Target | Platform | Sources | Bundle ID |
|---|---|---|---|
| Boaz-iOS | iOS 27.1+ (iPhone; iPad in compatibility mode) | `Apps/iOS`, `Apps/Shared`, `Apps/Browser` | `com.chenkahana.boaz` |
| Boaz-macOS | macOS 26+ | `Apps/macOS`, `Apps/Shared`, `Apps/Browser` | `com.chenkahana.boaz` |
| ShareExtension | iOS | `Apps/Extensions/ShareExtension`, `Apps/Shared` | `com.chenkahana.boaz.share` |
| Widgets | iOS | `Apps/Extensions/Widgets`, `Apps/Shared` | `com.chenkahana.boaz.widgets` |
| BoazKit | iOS 17+, macOS 14+ (Swift package) | `Packages/BoazKit` | — |

The iPhone app is Boaz's only App Store product; the Mac browser is the Chromium DMG distributed on GitHub (the Mac
App Store app was retired 2026-11-27). The iOS app and its extensions share the app group `group.com.chenkahana.boaz`, where the library database
lives. Targets, entitlements and Info.plist keys are defined in [`project.yml`](../project.yml); the Xcode project is
generated from it.

## Concurrency

App targets use Swift 6 with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`: views and models are main-actor by default.
BoazKit has no default isolation. Everything that touches SQLite, CloudKit or the file system runs off the main
actor through BoazKit's `async` API, so the UI never blocks on I/O. When several reloads race, a generation counter
makes sure only the newest result is applied.

## Data model

All records are GRDB value types in `Model/Records.swift`:

- **Profile**: a browsing profile, with its own `WKWebsiteDataStore` (cookies and site data). In the Chromium DMG
  it is a Chromium profile too: a window (`ChromiumAppWindow`) shows the spaces of every profile and keeps one
  Chromium browser per profile it has shown, opened the first time one of that profile's spaces shows there. The
  current space's browser is in front, and the toolbar's extensions, downloads and chrome://extensions are its.
- **Space**: belongs to a profile; has a name, icon, color theme (`WindowTheme`) and order.
- **SidebarItem**: a tree per space. Containers (`pinned`, `unpinned` = Today, `favorites`) hold folders and tabs.
  Order is explicit, so every device shows the same sequence. An iPhone's tabs are its **mobile stack**: tabs with
  its `deviceID`, in no space and under no container (`isMobileTab`), listed newest first. They sync like any item,
  but the Mac, which lists tabs by their containers, never shows them, and space edits on the Mac never touch them.
- **ArchiveItem**: a closed or auto-archived tab.
- **HistoryVisit**: local only. History is never synced.
- **PageMemory**, **PageMemoryState**: local only. **PageSummary**: the one synced summary database. Each device
  writes one entry per page state it keeps (address, title, a short summary, when it was last seen), named by a
  fingerprint of the profile, device, address, capture day and content hash, at most one per page per day; every other
  device copies the others' entries into its page memory for Ask, across spaces. Deleted everywhere after 90 days
  or when forgotten; a forget that reaches the device that read the page also drops its states. iCloud only, never
  the sync folder.

`BoazStore` is the single source of truth on each device. It opens a `DatabasePool` (WAL mode) in the app group,
runs versioned migrations (`v1`, `v2-history`, `v3-sync`, …) and exposes reads such as `loadSidebar()` and writes
such as `archiveStaleTabs()`. A shipped migration is never edited; schema changes add a new one.

`StarterLibrary` seeds a new library with fixed IDs, so two devices that start fresh merge into one library instead
of duplicating it.

## Sync

```mermaid
sequenceDiagram
    participant UI as App
    participant Store as BoazStore (SQLite)
    participant Queue as Pending changes
    participant Engine as CKSyncEngine
    participant CK as Private iCloud DB
    UI->>Store: write (pin, move, close…)
    Store->>Queue: trigger records the change
    Engine->>Queue: drain
    Engine->>CK: upload in batches
    CK-->>Engine: server changes
    Engine->>Store: applyServerChanges (3-way merge)
    Store-->>UI: sidebarUpdates()
```

- **Transport.** `LibrarySync` is the only sync object the apps use. When the build has the iCloud entitlement and
  an account is signed in, `CloudKitSync` mirrors the store to the private database (zone `Boaz`) with
  `CKSyncEngine`. Otherwise a folder the user picks (`FolderSync`) is the fallback. Only one transport runs at a time;
  both drain the same queue.
- **Change capture.** Database triggers write every local change to `SyncPendingChange`, so no write path can forget
  to sync.
- **Conflicts.** `SyncMerge` does a per-field three-way merge against the last server copy (`SyncRecordMeta`). A field
  changed on one side keeps that change; a field changed on both sides goes to the newer edit. The folder transport
  uses per-field timestamps (`RecordState`) so devices converge without a server.
- **Repairs.** Merging record by record can part a space from its sections and tabs when one device deletes it while
  another uses it. Once a fetch has brought everything, `repairSpaces` archives such tabs, gives a live space its
  sections back and never leaves the library without a space.
- **Deletes** are kept as tombstones for 30 days so slower devices learn about them, then purged; the purge is
  queued like any change, so the CloudKit record goes too. Arc-imported rows keep their tombstones, so re-importing
  from Arc doesn't bring back what was removed in Boaz.
- **What syncs:** profiles, spaces, sidebar items, the archive and the device list (`SyncRecordType`). Each Today
  tab records the device it was opened on; each device lists and archives only its own, the iPhone its mobile stack.
  History, Incognito tabs, page snapshots, page memory and cookies never leave the device. Page summaries
  (`PageSummary`, both directions) are the one exception, for Ask on every device.

## Browsing

Both apps render pages with WebKit. Shared glue in `Apps/Browser` handles:

- **Content blocking:** EasyList compiled into `WKContentRuleList`s, on by default for every page.
- **Downloads**, **favicons** (fetched from each site directly) and **site colors** for the iPhone's tinted
  edges.
- **Tab resume** (`PageState`): a script in its own `WKContentWorld` notes the elements the user scrolls and reports
  where the window and those scrollers settle. A tab's page loaded again (unloaded past the live-page limit, its
  process ended, or after a relaunch) is put back there, retrying while the site renders. Kept per tab for a week in
  `Page States.json` in Application Support; private tabs' only in memory.

Platform specifics live in each app: on iPhone, declining or hiding cookie banners, the reader view, pull to refresh and the
navigation policy; on Mac, the sidebar window, split view, command bar, rebindable shortcuts and Chrome extensions
([extensions.md](extensions.md)).

**Picture in Picture** (`Apps/Browser/PictureInPicture.swift`). A script in every frame, in its own
`WKContentWorld`, reports each frame's best video (playing, at least 120×68 pt, not a muted backdrop loop; the last
played first, then sound, then size). Floating calls into that frame through the page's `WKWebView`
(`backingWebView`, read through reflection), which WebKit counts as a user action, so embedded players in other
sites' frames float too. Each app floats a playing video when its tab leaves view or the app or window does, and
brings back what it floated when the user returns. On the Mac, WebKit floats video only with the preference
`_allowsPictureInPictureMediaPlayback`, which has no public setter: only the DMG build (`DIRECT_DISTRIBUTION`) sets it,
so a build without that condition has no Picture in Picture and no menu item or setting for it. If a WebKit update renames that
preference or the `WKWebView` property, Picture in Picture stops and nothing else does. The iPhone app declares the
`audio` background mode, which iOS needs for a video to keep playing, or float, once the app is left.

**Passkeys.** WebKit handles WebAuthn (`navigator.credentials.create` and `get`) itself and shows the system's
passkey sheet, so neither app has passkey code of its own. For any site beyond the app's associated domains, the
system requires the managed entitlement `com.apple.developer.web-browser.public-key-credential`, which Apple grants
per App ID. Both apps get it from [`passkeys.yml`](../passkeys.yml), which
`project.yml` includes with `enable: false` until the grant: signing with an entitlement the App ID lacks fails. To
turn passkeys on, set `enable: true` and run `make project`, which writes it into the iPhone and Mac entitlements
(the DMG build includes `project.yml`, so it follows). `ASAuthorizationWebBrowserPublicKeyCredentialManager` isn't
needed: it lists saved passkeys for browsers that draw their own sign-in suggestions.

**Default browser on iPhone.** iOS only offers "Default Browser App" to apps holding the managed entitlement
`com.apple.developer.web-browser`, which Apple grants per App ID through its default browser entitlement request
form. The iPhone app gets it from [`web-browser.yml`](../web-browser.yml), which `project.yml` includes (Apple
granted it to Boaz's App ID); the same file compiles the Settings › Default Browser
section (`DEFAULT_BROWSER`). The iPhone app already declares the `http` and `https` schemes Apple requires, and
`DeepLink` opens those links in a new tab, or switches to the tab already showing that URL. The steps to get the
entitlement and verify it are in [default-browser.md](default-browser.md). The Mac needs no entitlement to be the
default browser.

**Pop-ups.** A sign-in pop-up ("Sign in with Google", Apple or Microsoft) posts its result to `window.opener`, which
only survives if the pop-up lives in the `WKWebView` WebKit creates for it. `WebPage` has no new-window hook (checked
through the macOS 27.2 and iOS 27.2 SDKs), so `Apps/Browser/PagePopups.swift` reaches the `WKWebView` behind a tab's
`WebPage` with `Mirror` (`backingWebView(of:)`, a stored property, no private selector) and puts a UI delegate in
front of WebPage's own one, forwarding every method it doesn't implement. WebPage creates its WKWebView lazily and
WebKit asks for a `window.open` view without a navigation decision first, so the delegate goes in on the page's
first navigation decision, before any of its scripts run. A `window.open` that asks for a size, a position or no
toolbars (Safari's rule for a window) opens in a sheet, with the opener's configuration as WebKit passes it, so the
data store (incognito stays in memory), content blockers and extensions carry over. It closes on `window.close()`,
its close button, or when the opener's view goes. Any other new window (a `target=_blank` link, `window.open`
without features) opens in a tab below the opener on Mac (a peek for pinned tabs) and in place on iPhone — but
only for links. A window a script opens is a pop-up even when it asks for no features: `window.opener` lives only
in the `WKWebView` WebKit makes, and checkout flows (PayPal, a bank's 3-D Secure step) post their result back over
it and close, so placement gives way to keeping the page and its window able to talk. On a site whose pop-ups are
blocked a script window gets no view, but the block is never invisible: a toast says Boaz blocked a pop-up and
offers to open it once, in place. WebPage's own delegate doesn't create windows, so before this a `window.open`
got `null` on both apps and a `target=_blank` link did nothing on iPhone. A window a pop-up opens loads in the
pop-up when it's a link, and stacks as its own pop-up — with the pop-up as its opener — when a script opens it.

When the SDK changes, check, on both apps:

- `WebPage` or `WebView` gained a new-window API: switch to it and delete `PagePopups`' delegate.
- `backingWebView(of:)` still finds the view, and the tab's `uiDelegate` is still a `WebKit.`-prefixed class. If
  either fails, new windows keep their old placement and the app logs `No pop-up host` once (subsystem
  `com.chenkahana.boaz`, category `popups`); Mac extensions lose per-tab scripting the same way.
- Settings ▸ About in the WebKit build (iPhone) shows a "WebKit internals" line: "No problems seen",
  or "Degraded: pop-ups" once a fallback has happened this launch (`WebKitInternals`). `ScreenTests.testWebKitInternalsStillWorkAfterAScriptWindow` fails when
  it reads Degraded after a script window; CI runs it on every change, so an SDK bump that breaks it is caught there.
- JavaScript alert, confirm and prompt, file inputs, camera and microphone prompts and fullscreen still work on a
  page that has opened a pop-up: those go through the forwarded delegate.

## iPhone Duo postures

`RootView` picks a layout from the size class and the hinge **state**; the raw hinge angle only drives effects such
as the fold glow.

| Posture | Layout |
|---|---|
| Folded (cover screen) | `CompactShell`: the page, with the tab stack opening into the tab carousel |
| Open, wide | Sidebar beside the page; the sidebar can be hidden |
| Open, narrow | Page full width; the sidebar floats over it as a card |
| Book (fold vertical) | Sidebar fills the left half up to the fold, page on the right |
| Laptop (fold horizontal) | Page on the upper half, Today tabs and the address bar on the lower half |

Every open posture uses the same view tree (`UnfoldedShell`), so the web view is never rebuilt as the device folds.
The fold position comes from the system's reserved regions rather than from hard-coded sizes. Standard iPhones use
the folded layout.

Unfolded, the system squeezes its status into a ring in the top corner, so Boaz hides it and draws its own:
upright, a bar across the top like other iPhones' (`PortraitStatusBar`: time left, network and battery right);
landscape, a floating, collapsible pill (`LandscapeStatusPill`). Both read `DeviceStatus`, which follows the
battery's charge and charging state, Low Power Mode, the network path (Wi-Fi, cellular) and the cellular technology
from the system's notifications. iOS exposes no signal strength, so the bars and the Wi-Fi fan always show full.

## Importers (Mac)

- **Arc sidebar:** reads `StorableSidebar.json` and recreates profiles, spaces, pinned folders, favorites and themes
  in the same order.
- **Arc shortcuts:** maps `StorableKeyBindings.json` overrides onto Boaz's commands.
- **Arc cookies (opt-in):** decrypts Arc's cookie database with the "Arc Safe Storage" Keychain key (macOS asks the
  user first) and writes the cookies only into the matching profile's local `WKWebsiteDataStore`. They are never
  stored in the Boaz database or synced.
- **Bookmarks:** Chrome, Brave, Edge and Safari bookmark files become pinned tabs and folders.

- **Passwords (CSV only):** Boaz never reads another browser's password store. Saved passwords come in through the
  CSV file a browser or password manager exports, which `PasswordCSV` parses and the Passwords screen imports. There
  is no Arc password importer; the old `ArcPasswordImporter.swift` no longer exists.

## Privacy and security

- Boaz uses no analytics, crash reporting or third-party SDKs that collect data. `PrivacyInfo.xcprivacy` declares no
  tracking and no collected data, plus the required-reason APIs used.
- The Mac app is sandboxed. It reads other browsers' data only from folders the user selects, through
  security-scoped bookmarks.
- See [privacy.md](privacy.md) for the user-facing policy and [SECURITY.md](../SECURITY.md) for vulnerability
  reporting.
