# Plan: fix the launch stress-test findings

Temporary file. It is removed, with the progress comments, when every step below is done.

12 issues in 4 groups. Issues are together when they change the same code or need the same build. Each group goes
through three steps, and each step is one commit and one progress comment:

1. **Plan**: read the code, settle the design, write it here.
2. **Build**: make the fix.
3. **Test**: prove the bug is gone and nothing next to it broke. Results go here.

| Group | Issues | Where | Plan | Build | Test |
|---|---|---|---|---|---|
| A. Sidebar | #333 #334 #335 #338 | `MacModel`, `BrowserState`, `Sidebar` | [x] | [x] | [ ] |
| B. Passwords and sign-in | #331 #332 #341 | BoazKit passwords, iPhone page code | [x] | [x] | [x] |
| C. History storage | #336 #337 | BoazKit `Library.swift` | [x] | [x] | [x] |
| D. Chromium | #330 #339 #340 | Chromium host, build and release scripts | [x] | [ ] | [ ] |

Order: A, B, C, D. D is last because it needs a Chromium rebuild, and the build disk isn't connected to the build Mac
today. #330 is the only launch blocker, so D has to be finished before launch.

## A. Sidebar

**#334, sidebar falls behind.** Two causes, both in `MacModel.observeSidebar`:

1. Library copies queue up and are applied one by one, so the sidebar replays old states. Keep only the newest one
   waiting.
2. A copy can be older than changes already shown. `UnsavedItems` (new, in BoazKit, so it can be unit tested) remembers
   each changed item until a copy arrives that has it or something newer, by `modifiedAt`. Until then the change is put
   back on top of the copy.

**#335, cost per page event.**

- `Sidebar` keeps an index by id and by parent, so `item(_:)`, `children(of:)` and `container(of:)` stop scanning.
- Skip the assignment when a library copy equals what is shown. Today every change redraws the sidebar twice: once when
  made and once when it comes back.

**#338, failed archive.** `archiveEntry` writes first and removes the row after, as `archiveBatch` does.

**#333, Move to Space.** From the code there are two faults:

- The window stays on the old space with the moved page showing. If the moved tab is the open one, the window goes with
  it, as the "Open in ..." toast already does (`sendBack`).
- Moving to a space of another profile leaves the tab on its old profile, so its page keeps running in the old
  profile's session. That breaks must-have 3. The tab takes the new space's profile and its page reloads there.

**Test:** unit tests for `UnsavedItems` and the index; a Mac UI test for Move to Space (run in CI); the stress run from
the issues, before and after.

## B. Passwords and sign-in

**#332, shared hosting.** `SiteDomain.of` follows the Public Suffix List, private entries included (`github.io`,
`myshopify.com`). The rules are generated into a Swift file by `Tools/update-public-suffixes.py`, not a bundled
resource: the AutoFill extension and the Mac interface library both use BoazKit, and neither carries its resources. The
rules load on first use. The list is MPL 2.0, so it gets a third-party notice.

**#331, HTTP sign-in on iPhone.** `BoazNavigationDecider` answers Basic, Digest and NTLM challenges with a prompt that
names the site. Proxies and certificates keep the system's handling.

- The prompt shows only over its own tab. One in the background waits until its tab is opened.
- Requests for the same sign-in share one prompt.
- After Cancel the site's own 401 page shows, and that page doesn't ask again until it is loaded again.
- A wrong password asks again and says so. On `http` the prompt says the password is sent without encryption.
- The sign-in lasts for the session. It isn't saved to Boaz's passwords.

**#341, skipped rows.** `PasswordCSV` also returns how many rows it left out. The result says "3 rows skipped", for a
finished import and for a file with nothing to import.

**Test:** unit tests for the hosts in the issue, wildcard and exception rules, and the skipped count; an iPhone UI test
against a local page that asks for a sign-in (cancel, wrong, right).

**Result:** the unit tests pass, and so do all 17 iPhone UI tests in the simulator, the new sign-in test among them. It
caught iOS offering to save a password the site had just refused. The first fix for that didn't hold; the second passes twice
on a wiped simulator. The import's skipped count is unit tested, and
its message was built but not looked at in the app.

## C. History storage

**#337.** `recordVisit` compares the address with the latest visit of the same profile, not of any profile.

**#336.** Suggestions read visits newest first and stop at the fifth address. Today SQLite groups every match by address
first, which is where the time goes. The results are the same, nothing is deleted, and the database doesn't change.
Removing old visits isn't needed for speed, and would take history from people who want it.

**Test:** unit tests for both, and the 50,000 / 200,000 / 500,000 visit timings from the issue, for a common word, a rare
one and one that isn't there.

**Result:** 424 unit tests pass. Median time for one suggestion lookup, old code and new, release build:

| Visits stored | Common word | Rare word or no match |
|---|---|---|
| 50,000 | 29 → 0.1 ms | 17 → 13 ms |
| 200,000 | 127 → 0.1 ms | 84–98 → 50 ms |
| 500,000 | 1,056 → 0.2 ms | 529–543 → 181–232 ms |

## D. Chromium

**#330, deleted history.** The host watches each regular profile's history (`HistoryServiceObserver`) and reports what a
person deleted: everything, a time range, or named pages. History that Chromium expires by itself after 90 days is not
reported, so Boaz keeps it. Boaz then deletes the same visits, plus what page memory kept of those pages on this Mac,
because Ask reads both. The host ABI goes to 62.

Pages deleted in `chrome://history` before this update can't be recognised, so they stay until deleted again.

**#339, symbols.** The framework is built with a dSYM (function names, no line numbers: those would mean recompiling all of Chromium). `chromium-base.py pack --upload` stores it
beside the base, and `docs/release.md` says how to use it. The app people download doesn't change size.

**#340, disk writes.** The cause is unknown, so it is measured first: an hour of which files grow during normal use. A fix
follows only from what that shows.

**Needs:** the external drive with the Chromium build, for everything but the Swift half.

**Test:** delete one page, a time range and everything in `chrome://history`, then check both copies, address
suggestions and a restart; read a test crash; measure an hour of disk writes.

## Not in this PR

- #198 and #192: the code is done. Each needs a check by hand (a real Duo; the Reduce Motion setting).
- #326: waiting for details of what doesn't match.

## Rules

- `docs/must-haves.md` holds. No new controls, windows or layout changes; the sign-in prompt in #331 is the one new prompt,
  and it is the fix that issue asks for.
- Merging starts a Mac release, and a Chromium change stops that release until the new base is uploaded. So D's base
  is uploaded before this merges.
