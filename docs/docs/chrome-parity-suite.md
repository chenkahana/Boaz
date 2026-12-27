# Chrome parity suite

Status: plan, not built. Nothing in this document exists in the repo yet.

Chen, 2026-12-27: some flows work in Chrome and not in Boaz, the edge cases matter, and Google Meet was one of
them ("Think of a chrome compatibility test that include all those edge cases for Boaz"). This is that test.

## Why this exists

Boaz ships two engines: WebKit on iPhone, Chromium on the Mac DMG. Chromium is the engine Chrome runs, but Boaz
replaces the browser around it: permission prompts, downloads, popups, notifications, extensions, the clipboard,
profiles, the password manager. On iPhone, WebKit's own permission callbacks and the app extensions sit in the same
place. Every one of those is somewhere a page's flow can work in Chrome and break in Boaz, and none of them is
visible to a build, a unit test or a page-load check.

Every serious Boaz bug of this class so far was found by a person, after shipping: Google Meet camera and mic on the
Mac build (2026-12-27, not reproduced yet), PayPal-style `window.open` checkouts (#159), the Bezeq blank page on
iPhone (#235), the Chrome Web Store's "Switch to Chrome to install extensions" banner (#200), extension behaviour on
cnn.com, the Yad2 map freeze. The suite's job is to find the next one before a user does.

## What "works in Chrome" means here

Not "the page loads". For each case the suite records three things:

1. what Chrome does, on this machine, with this fixture;
2. what Boaz does, with the same fixture and the same build;
3. the difference, with a severity and the build SHA.

A case with a difference is a bug. A case with none is a pass. That is the same ledger discipline as
[docs/chromium/parity.md](chromium/parity.md), applied to page-facing browser behaviour instead of engine features.

## The matrix

Every row is a place where Chrome's behaviour is the reference. "Layer" says how it gets checked: **P** is a
capability probe (JavaScript, no human), **F** is a flow that needs a real page and sometimes a real account, **N** is
a native dialog that needs real clicks in the app.

| Area | What Chrome does, and Boaz must match | Layer |
|---|---|---|
| Camera | `getUserMedia({video})` resolves after one per-app and one per-site prompt; a denial is remembered per origin | P + N |
| Microphone | Same, and a mixed camera+mic request shows one prompt | P + N |
| Device choice | `enumerateDevices` lists every camera and mic after permission; labels appear only after a grant | P |
| Screen share | `getDisplayMedia` shows the system picker, and the track ends when the user stops sharing | P + N |
| WebRTC | `RTCPeerConnection` completes over a loopback STUN-less pair; a data channel round-trips | P |
| Media playback | A local H.264/AAC file plays, seeks and reports `readyState` 4 | P |
| DRM | `requestMediaKeySystemAccess('com.widevine.alpha')` answers the same way as Chrome (see [widevine.md](chromium/widevine.md)) | P |
| Downloads | `Content-Disposition: attachment` saves the file, a `blob:` download saves too, and the download list shows both | P + F |
| Download actions | Open, Show in Finder, and a failed download show an error rather than vanishing | N |
| Popups | A `window.open` on a click opens a window; without a click it is blocked with a visible banner, never silently dropped | P + F |
| Popup handoff | A checkout that opens a popup and posts back with `postMessage` completes (the #159 case) | F |
| Notifications | `Notification.requestPermission` prompts; `show` displays; a denial is remembered | P + N |
| Push | A service worker subscribes with a test VAPID key and receives a synthetic message | P |
| Clipboard | `navigator.clipboard.writeText` and `readText` work on a user gesture, and are refused without one | P + N |
| Permissions API | `navigator.permissions.query` state matches what the prompt actually did, before and after | P |
| Geolocation | `getCurrentPosition` prompts and returns a position, or fails the way Chrome fails | P + N |
| Storage access | Two profiles, and an incognito window, keep cookies and IndexedDB separate; a third-party frame behaves as Chrome does | P |
| Quota | `navigator.storage.estimate` reports a real quota, and a large IndexedDB write succeeds | P |
| Service workers | Registration survives a relaunch; the page loads from cache with the network off | P |
| Extensions | An unpacked extension loads, its popup opens, its content script runs, `runtime.sendMessage` round-trips, and an optional permission prompt appears | F + N |
| Passwords | Boaz's save sheet appears on a sign-in, Chromium's own store stays empty (already asserted in `Tools/acceptance/runtime.py`) | P + N |
| Passkeys | `navigator.credentials.create/get` reaches the Apple sheet (Mac entitlement landed 2026-12-07, no real flow recorded) | F |
| Autofill | Address and card autofill do not fight Boaz's password sheet | F |
| Files | `<input type=file>` opens the panel, accepts a drop, and a drag from Finder lands the file | N |
| PDF | A PDF link opens in the viewer, not as a download; print and save work | F |
| Print | ⌘P prints the page and "Save as PDF" produces a file | N |
| Fullscreen and PiP | Page fullscreen, then Escape; video picture-in-picture | P + F |
| Text and RTL | Hebrew and Arabic render right-to-left, no clipped diacritics; the page's own zoom persists per site | P |
| Graphics | WebGL2 context, `webgpu` where Chrome has it, and a canvas readback matches | P |
| Isolation | COOP/COEP headers give `crossOriginIsolated` and `SharedArrayBuffer` as in Chrome | P |
| Before unload | A page's `beforeunload` prompt appears on a close with unsaved input, and Cancel keeps the tab | N |
| Sign-in popups | A Google or Apple OAuth popup completes and posts its token back | F |

## How it runs

**Fixture.** A static site under `Tools/parity/`, served by Python's `http.server` on loopback, the same way the
acceptance fixture is served today on 127.0.0.1. One page per probe, each leaving its result in
`window.__parityResult` as JSON: `{probe, outcome, detail, chromeExpected}`. No network, no third-party assets, no
real credentials. Probes that need a permission report whether the prompt appeared, was granted, and by which route.

**Runner.** A new `parity` check in `Tools/acceptance/runtime.py`, using the Local Automation client that already
drives a published DMG (`Tools/chromium/automation_client.py`, `evaluate(port, token, url, script, settle)`): open the
probe page, read `__parityResult`, move on. Native dialogs that need real clicks belong in `BoazAcceptanceUITests`,
which already drives a real DMG, or `ChromiumExtensionsUITests` for Chromium-only UI; the existing suite proves the
pattern works.

**Reference run.** The same fixture and the same probes in real Chrome on the same machine, with Chrome's version
recorded. The runner diffs the two JSON files field by field and writes a markdown table of differences. Without the
reference run this is a self-assessment, not a parity test.

**Where it runs.** Inside the existing `runtime-acceptance` workflow, on a `release/**` push or a `workflow_dispatch`
with a tag, plus a local `make parity` for a working build. It does not add a Mac CI job: the factory runs under a
five-Mac-job cap, and both CI splits measured this morning lost on exactly that.

**Output.** `parity.json` per run, a diff table in the run summary, and a hand-maintained ledger in the repo (never
auto-committed) whose rows are the cases in the matrix above.

## Permission states

Every prompt probe runs in three states: never asked, allowed, denied. On macOS the camera, microphone and screen
recording grants are per app, so Boaz starts from "never asked" even when Chrome is allowed; the runner resets them
with `tccutil` on a disposable runner and records the state it started from, so a pass can't be a leftover grant. On
iPhone the same probe set runs through WebKit's permission callbacks and the per-site Website Settings, with the
simulator's privacy reset before each run.

The known gap to test first: [docs/chromium/spikes/direct-permissions.md](chromium/spikes/direct-permissions.md)
records that the native Chromium prompt covers camera, microphone and notifications only. Geolocation, clipboard,
storage access, MIDI, local network, exclusive access and OS-level media consent have no native prompt and are listed
there as explicit blockers. Pages that need them are expected to fail in Boaz today. The suite turns that from "we
think so" into a named row with evidence.

## What this is not

- Not [docs/qa.md](../qa.md): that is the manual pass over every screen and menu, half a day, run before a release.
- Not [docs/chromium/parity.md](chromium/parity.md): that ledger tracks engine and packaging features, not what a page
  can do.
- Not a replacement for the real-Mac acceptance run: upgrade with data, private windows, extension cohorts.

## Seeded ledger

The first run should fill this in; these rows are what we already know or suspect.

| Case | Chrome | Boaz today | Evidence | Next |
|---|---|---|---|---|
| Google Meet with camera and mic, Mac | Works | Reported broken 2026-12-27 | Chen's report; worked on 0.5.0 on 2026-12-02 | Reproduce on the current DMG, capture the console and the permission sheet |
| Widevine playback (Netflix and similar) | Works | Waits on Google | [widevine.md](chromium/widevine.md) | Blocked upstream, keep the probe |
| Chrome Web Store install | Works | Told users to switch to Chrome once | #200 | Probe the install path, assert no "Switch to Chrome" |
| Extension popup and messaging | Works | Verified for the fixture cohort | `ChromiumExtensionsUITests` | Fold the fixture into the matrix |
| `window.open` checkout handoff | Works | Fixed in #159 | #159, PayPal-style flow | Keep a fixture row so it can't regress |
| Geolocation | Prompts | No native prompt | direct-permissions.md | Named row, expected fail |
| Clipboard read on a gesture | Works | Not verified | none | Probe first, then fix |

## Done when

- A failing case names the area, what Chrome did, what Boaz did, the build SHA, and carries a screenshot or trace.
- The suite runs on every release candidate DMG and on demand, inside the existing runtime acceptance job.
- The first full run's ledger is committed, with Google Meet either reproduced with a cause or cleared on the current
  build.
- No new Mac CI job, and no real user data or account touched by a probe.

## First three PRs

1. Fixture plus the probe layer for media, clipboard, downloads, popups and storage, the `parity` runner check, and
   the Chrome reference diff. No native dialogs, so it can land green on its own.
2. The permission-state matrix: `tccutil` reset and per-state recording on macOS, WebKit callbacks and Website
   Settings rows on iPhone.
3. The account-bound flows: Meet, Zoom and a Google sign-in popup, on a dedicated test account. Which account is
   Chen's call, and it is the one part of this that can't be anonymous.
