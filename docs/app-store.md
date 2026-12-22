# Boaz on the App Store

Everything needed to submit Boaz for iPhone. New Mac builds no longer go to the App Store: the Mac browser is the
Chromium DMG from GitHub. The Mac 1.0 listing stays on the Store, frozen, because App Store Connect holds one
universal record (iPhone and Mac) and pulling the Mac listing would pull iPhone too. Facts here match the code as of
version 1.5.0 (build 10), the iPhone half of the 0.5.0 release.

## App record

| Field | Value |
|---|---|
| Name | Boaz Browser ("Boaz" is taken) |
| Bundle ID | `com.chenkahana.boaz` |
| Platforms | iOS (iPhone; runs on iPad in compatibility mode) |
| SKU | `boaz` |
| Primary / secondary category | Productivity / Utilities |
| Minimum OS | iOS 27.1 |
| Version / build | 1.5.0 / 10 (Mac 1.0 stays on the Store, frozen; no new Mac builds; the DMG takes its version from CHANGELOG, not from these) (`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION` in `project.yml`) |
| Price | Free |
| Support URL | https://github.com/chenkahana/Boaz/issues |
| Privacy Policy URL | https://github.com/chenkahana/Boaz/blob/master/docs/privacy.md |

## Listing text

**Subtitle** (30 max): `Calm browsing on iPhone & Mac`

**Promotional text** (170 max):
Opens right where you left off, follows every posture of iPhone Duo, and keeps your tabs in step with your Mac. No
ads, no trackers, no accounts.

**Description**:

Boaz is a calm, fast browser that keeps your web organized the way you think.

PICK UP WHERE YOU LEFT OFF
On iPhone, Boaz opens on the last page you had open. A bar at the bottom, within thumb reach, holds your recent tabs,
New Tab and the page menu. Tap the tabs to flip through all of them.

MADE FOR IPHONE DUO
Folded, the page fills the screen. Open it and a sidebar with search and your tabs sits next to the page. Half-open
like a laptop, the page stays on top and the controls move below. The page never reloads as the hinge moves.

SEARCH THAT KNOWS YOUR TABS
Suggestions from your search engine, mixed with your open tabs and history. Nothing is sent from Incognito.

SPACES ON THE MAC
Keep work, home and projects apart. Each space has its own color, pinned tabs and favorites.

TABS THAT TIDY THEMSELVES
New tabs land in Today. Ones you haven't opened in a while move to the Archive on their own, so the clutter never
builds up. Pin what matters and it stays.

IN STEP ON IPHONE AND MAC
Pins, favorites and tabs sync through your private iCloud. Each device keeps its own Today list, and your iPhone
can open the tabs on your Mac.

ON-DEVICE INTELLIGENCE
Summarize a page, ask it questions, or sort your tabs into folders, using Apple's on-device model on supported
devices. Nothing leaves your device.

BRING ARC WITH YOU
On Mac, import your Arc spaces, pinned folders, favorites, themes and keyboard shortcuts as they are. Chrome, Brave,
Edge and Safari bookmarks come in too.

PRIVATE BY DESIGN
Ads and trackers are blocked. On iPhone, cookie banners can be declined or hidden for you. Incognito tabs leave nothing
behind. No accounts, no analytics, no data collected.

Arc is a trademark of The Browser Company. Boaz is not affiliated with or endorsed by The Browser Company.

**Keywords** (100 max): `browser,tabs,spaces,sidebar,web,private,ad blocker,sync,bookmarks,foldable,incognito` (no "arc": Guideline 2.3.7 bars other apps' trademarks in keywords)

## App Privacy (questionnaire)

Answer **"No, we do not collect data from this app."** Rationale: no analytics or third-party SDKs; the library
syncs through the user's private CloudKit database, which Apple does not treat as developer collection; history
stays on device. The bundled privacy manifest (`Apps/Shared/PrivacyInfo.xcprivacy`) declares no tracking and no
collected data, plus required-reason APIs (UserDefaults CA92.1/1C8F.1, file timestamps C617.1/3B52.1).

## Age rating

Answer **Unrestricted Web Access: Yes** (it's a browser); everything else None. App Store Connect then rates it 18+.

## Export compliance

`ITSAppUsesNonExemptEncryption = NO` is in both Info.plists, so builds skip the encryption question (HTTPS through
the system only).

## Notes for App Review (paste into "Notes")

No account or sign-in is needed, and iCloud sync is optional during the short first-run setup.

- iPhone: tap **+** (New Tab) in the bar at the bottom to search or enter an address. The fan of tabs at its left
  opens the tab carousel: tap a card to open that tab, swipe it up to archive it; the gear button there opens Settings. **…**
  opens the page menu (Back, Forward, Reload, Share, Pin, Reader and more). On iPhone Duo the layout follows the
  hinge (folded, the controls move to a rail beside the page; a sidebar next to the page when open; page above
  controls when half-open).
- Mac: links from other apps open in a small Quick Window; "Open in Boaz" moves them into the main window.
- Import from Arc (Mac, optional) needs Arc installed: File › Import from Arc… asks you to choose Arc's data folder
  (~/Library/Application Support/Arc). "Keep me signed in" (copy Arc's cookies) is a separate, opt-in checkbox; macOS then asks
  permission to read Arc's "Arc Safe Storage" key, used only to decrypt Arc's cookie file on this Mac. Cookies are
  never uploaded or synced. Saved passwords are not imported.
- iCloud is optional; without it Boaz works fully on one device.
- Camera, microphone and location prompts appear only when a website asks for them.
- The iPhone asks to add to the photo library only when you save an image or video from a website; Boaz can't
  read the library (add-only access).

## Screenshots

Generated into `docs/screenshots/` (not part of the app build).

| Display | Required size | Files |
|---|---|---|
| iPhone 6.3" (Dynamic Island, required) | 1206 × 2622 portrait | `iphone-63-*.png` |
| iPhone Duo | 1398 × 2034 portrait | `duo-1-page.png` … `duo-4-menu.png` |
| Mac | 1440 × 900 | `mac-*.png` |

The `iphone-63-*` images are an iPhone 17 Pro simulator showing boazbrowser.com with the bottom bar, captioned on the brand
gradient. The iOS 27.1 simulator only offers iPhone Duo, so they came from a throwaway iOS 26.4 build of the app
whose iOS 27-only hinge and screen-region APIs were stubbed out. The Duo slot takes the raw folded Duo screenshots
as they are. The Mac images are the app window on the same gradient.

iPad screenshots aren't needed for an iPhone-only app.

## Owner checklist (in order)

1. **CloudKit Console** (icloud.developer.apple.com) › container `iCloud.com.chenkahana.boaz` › *Deploy Schema
   Changes* to Production. Without this, App Store builds can't sync (they use the production environment).
   Development only knows the fields a Debug build has saved with a value, and Production rejects records with
   fields it doesn't know, so first check that each record type has every field its `write(to:)` in
   `Packages/BoazKit/Sources/BoazKit/Sync/SyncMapping.swift` sets (add missing ones in Development).
   Deployed to Production on 2026-11-30 for 0.5.0 / iPhone 1.5.0, in one deploy with nothing else in the diff:
   - Record type `SpaceRoute` (site rules): `profileID`, `spaceID`, `position`, `modifiedAt`, `deletedAt`, plus
     encrypted `host` and `pathPrefix`, from `Sync/SpaceRouteRecord.swift`.
   - Record type `PageSummary` (iPhone page summaries for Ask on the Mac): plain `profileID`, `deviceID` (String);
     encrypted `url`, `title`, `summary` (String) and `visitedAt`, `modifiedAt` (Encrypted Timestamp), from
     `Sync/PageSummaryRecord.swift`. It has no `deletedAt`.

   Production now has 9 record types. Builds that ran before the deploy keep a refused type queued until their next
   launch, then upload it.
2. **App Store Connect** › Apps › New App: iOS, name Boaz Browser, bundle ID `com.chenkahana.boaz`, SKU `boaz`.
3. **Upload builds**: double-click `build/archives/Boaz-iOS.xcarchive` (opens it in
   Xcode's Organizer) › Distribute App › App Store Connect › Upload. To rebuild it first, run `make archive`.
   Raise `CURRENT_PROJECT_VERSION` in `project.yml` for every new upload, and add the release to `CHANGELOG.md`.
4. Fill the listing from this file, upload the screenshots, answer App Privacy and Age Rating as above.
5. Add the build to the version and **Submit for Review**.

## TestFlight

Boaz has been on TestFlight since 2026-12-02 (1.5.0 build 10), and the 2026-11-30 no-TestFlight note no longer applies. An earlier upload workflow lived only on the branch `work/ios-upload` (run 2026-12-04, build 202612042008); the lane below is the same steps on the release branch, so it is the one to use. The lane is
`.github/workflows/ios-testflight.yml` (iPhone TestFlight): run it from Actions, choosing the branch in "Use workflow
from". It archives `Boaz-iOS` on a hosted Mac, signs automatically with the App Store Connect API key in the repo
secrets (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`) and uploads the build to TestFlight. The build number is the UTC
timestamp (`YYYYMMDDHHMM`), always above build 10 and every earlier upload; `MARKETING_VERSION` stays as in
`project.yml`. The lane never submits for App Review: that step stays Chen's word (the owner checklist above). Builds appear in the TestFlight app for the testers listed in App Store
Connect after Apple finishes processing, usually within about 15 minutes.

The `Boaz-iOS` Xcode Cloud workflow stays off. `ci_scripts/` is left in the repo unused.

## Crash review

Every release has a crash review step, and the release ships only if it finds no new crash cluster
([release.md](release.md#automatic-releases-on-github) defines the gate). For the App Store builds, Apple collects
the crashes. It only gets them from users who share analytics with app developers.

1. **App Store Connect** › Apps › Boaz Browser › App Analytics › Crashes for the counts from App Store builds.
   Check the iPhone version that is out now.
2. **Xcode** › Window › Organizer › Crashes, signed in with the team account. It groups the same reports by signature
   and shows them symbolicated, because `make archive` uploads include the dSYMs (keep "Upload
   your app's symbols" checked when you upload by hand).
3. A report that only shows addresses came from a build whose symbols weren't uploaded. Find its archive in
   Organizer › Archives, and run `Tools/symbolicate REPORT.ips path/to/Boaz-iOS.xcarchive/dSYMs`.
