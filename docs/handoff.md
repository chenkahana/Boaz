# Handoff: Boaz 0.5.0 blockers and perceived speed

Last updated: 2026-12-03, after all eight PRs merged (tip 364e58a); acceptance in progress. Update after each landed step, and right before any usage limit.

Rules that hold throughout:
- PRs go into `release/0.5.0` only, never `master`.
- Never merge #212: it publishes the DMG and needs Chen's explicit call.
- Don't change `docs/must-haves.md`.
- Add commits only: no force-push, no amend.
- The developer never signs off their own work: the acceptance pass gives the GO or NO-GO.
- Keep personal data out of the repo: no screenshots, tabs or history of Chen's.

<!-- chromium-base:start -->
## Chromium base rebuild for #216 (Safe Browsing)

Building `chromium-base-c6e2c37ee63d600a` on the build Mac from `release/0.5.0` at 3bdd842 (includes #239), worktree `~/.worktrees/Boaz/release-0.5.0`.

- Started: 2026-12-04 11:16:40 IST
- Updated: 2026-12-04 11:19:11 IST
- Current step: `done` (apply-patches → install-host → build --jobs 10 → pack --upload)
- Step log:
  - 2026-12-04 11:16:22 START apply-patches
  - 2026-12-04 11:16:24 END rc=1
  - 2026-12-04 11:16:40 START apply-patches
  - 2026-12-04 11:16:42 END rc=0
  - 2026-12-04 11:16:42 START install-host
  - 2026-12-04 11:16:43 END rc=0
  - 2026-12-04 11:16:43 START build
  - 2026-12-04 11:18:00 END rc=0
  - 2026-12-04 11:18:00 START pack-upload
  - 2026-12-04 11:18:00 END rc=1
  - 2026-12-04 11:18:15 START pack-upload (--output build/chromium-base-c6e2c37ee63d600a)
  - 2026-12-04 11:18:55 END rc=0
- Note: Done. Build was incremental (only the framework relinked, 77 s). The first pack refused to overwrite a Nov 29 archive in build/chromium-base/, so it was packed with --output build/chromium-base-c6e2c37ee63d600a. Prerelease chromium-base-c6e2c37ee63d600a uploaded at 11:18:55 (target 3bdd842, chromium-base.tar.gz sha256 7f4594ac…6249). releases/latest is still v0.4.48. Next: re-run the failed release workflow.
- Errors: Build stopped: Command '['/Users/chenk/.worktrees/Boaz/release-0.5.0/Tools/cef/volume.sh', 'attach']' returned non-zero exit status 1.

Last log lines:

```
=== 2026-12-04 11:18:00 END rc=0
=== 2026-12-04 11:18:00 START pack-upload
Chromium base: Refusing to overwrite /Users/chenk/.worktrees/Boaz/release-0.5.0/build/chromium-base/chromium-base.tar.gz
=== 2026-12-04 11:18:00 END rc=1
=== 2026-12-04 11:18:15 START pack-upload (--output build/chromium-base-c6e2c37ee63d600a)
https://github.com/chenkahana/Boaz/releases/tag/chromium-base-c6e2c37ee63d600a
chromium-base-c6e2c37ee63d600a: /Users/chenk/.worktrees/Boaz/release-0.5.0/build/chromium-base-c6e2c37ee63d600a/chromium-base.tar.gz
=== 2026-12-04 11:18:55 END rc=0
```
<!-- chromium-base:end -->

## 1. Done

Merged into `release/0.5.0`:
- **#223** (#220): "summarize this page" never opens another tab or space. Merged as 223a048.
- **#224** (#221): the source chip is the page that was read; answers are grounded in that page; lists show bullets; a "couldn't finish" retry uses a smaller prompt. Merged as 7c6a194.
- **#225** (#217): quitting dismisses the save-password sheet and quits. Merged as d2cc529.
- **#226** (rule 21): the motion tokens are about 0.2 s, and the space switch and toasts use the tokens. Merged as cc8d990.
- **#227** (rule 18): spinners in Peek, Ask, page summaries and the extension installer wait 200 ms (`SpinnerGate`). Merged as ffa935f.
- **#228** (rules 14, 19, 20): the History window has no false "No History", and search narrows as you type, after 100 ms. Merged as 77da856.
- **#229** (rules 16, 17): Ask's iCloud catch-up starts when Ask opens, and a question waits at most 1 s for it. Merged as 0a2c0ff.
- **#230** (#218): the acceptance fixture's shortcut is ⌥⇧Y, and the side panel closes by its button. Merged as 364e58a.

How #224 and #225 landed: CI passed on its own head. It then got a merge commit to settle the CHANGELOG conflict with #223, and after that merge the BoazKit Ask tests passed (33). The combined tip has not had a full CI run yet (section 3, step 4).

**Not verified**
- Every PR's app behavior on a running build.
- The acceptance rows, until the acceptance pass runs (section 3).

## 2. In flight

Every PR here is open into `release/0.5.0`, with its worktree under `~/.worktrees/Boaz/`.

| PR | Branch | Worktree | What | State |
|---|---|---|---|---|
| — | `accept/0.5.0-candidate-2` | `accept-050-candidate-2` | scratch: 364e58a + c0c5616 (acceptance reads a dry-run DMG) | pushed; never merge |
| — | run 47070626709 | — | CI on the 364e58a push | queued |
| — | run 47070684813 | — | Release dry run on 364e58a | queued |
| this PR | `docs/handoff` | `docs-handoff` | this note | open |

Every PR except #230 and this one adds a line at the top of `### Fixed` or `### Changed` in `CHANGELOG.md`. After the first PR merges, the others will conflict there.

## 3. Next steps, in order

Steps 1–3 are done for all eight PRs. Resume at step 4.

1. **Merge each PR as soon as its CI is green.** Check it first:

   ```sh
   gh pr checks <n>
   gh pr view <n> --json state,mergeable
   ```

2. **Fix a CHANGELOG conflict with an added commit,** never a rebase. In that PR's worktree:

   ```sh
   git fetch origin
   git merge origin/release/0.5.0
   # keep both CHANGELOG lines: the release one, then this branch's
   git commit
   git push
   ```

3. **Merge:**

   ```sh
   gh pr merge <n> --squash
   ```

   If a review is required, approve the PR in Chrome as chenkahana. Then:

   ```sh
   git log origin/release/0.5.0
   ```

   and check that the change landed.

4. **Run CI on the new tip** once all are merged:

   ```sh
   gh workflow run ci.yml --ref release/0.5.0
   ```

   It must be green.

5. **Release dry run.** It builds, signs and notarizes, and publishes nothing:

   ```sh
   gh workflow run release.yml --ref release/0.5.0 -f dry_run=true
   ```

   None of the PRs change Chromium base inputs, so the existing base (`python3 Tools/chromium/chromium-base.py key`) is reused.

6. **Runtime and upgrade acceptance on that DMG.**
   - Make a new scratch branch from the new tip and cherry-pick `c0c5616`, which points the acceptance workflows at an unpublished dry-run DMG.
   - The branch is `accept/0.5.0-candidate-2`; never force-push the old one.
   - Run the acceptance workflows on that branch:

     ```sh
     gh workflow run runtime-acceptance.yml --ref accept/0.5.0-candidate-2 -f tag=v0.5.0-candidate -f cohort=all -f dmg_run=<dry-run id>
     gh workflow run upgrade-acceptance.yml --ref accept/0.5.0-candidate-2 -f from=v0.4.48 -f to=v0.5.0-candidate -f to_run=<dry-run id>
     ```

   - Rows to watch:
     - `passwords: … exit within 10 s of quitting` (#217)
     - `testExtensionControls` (#218)
     - the Chrome Web Store rows (#200)

   - Baseline from the earlier GO (upgrade run 46952286390): "no library after first launch", "could not seed the library", "library changed: 0 rows", "a second library appeared", "BoazLibraryLocation is not legacy" and the cookie rows also failed there. They are harness limits with v0.4.48, not new regressions. Compare against this list.
   - A push that touches the acceptance test file also starts a runtime acceptance run against the default tag v0.4.48. That run says nothing about 0.5.0; cancel it.

7. **Give a plain GO or NO-GO** with ranked issues. One line per landed PR.

## 4. Open PRs and issues that matter

**Release-blocking issues (label `release-blocking`)**
- **#220 and #221:** fixed by #223 and #224, both merged. Close the issues after the acceptance pass.
- **#217:** fixed by #225 (merged). The acceptance pass confirms it: the `passwords:` quit row.
- **#218:** #230 fixes the two test mistakes. The 1Password popup row still fails: its button opened its welcome tab. That is probably first-run behavior without the 1Password desktop app. Check it in a normal profile before calling it a Boaz bug.
- **#216 Safe Browsing:** blocked on Chen.
  - There is no Google Safe Browsing API key in the repo secrets.
  - Chen creates one in his Google Cloud account (Safe Browsing API enabled) and adds it as a secret.
  - Then the key gets wired into the Chromium build. Changing build inputs needs a new Chromium base (`docs/release.md`, "Chromium base").
- **#200 Web Store "Switch to Chrome":** not fixed.
  - Probed with Chrome for Testing: the banner and a disabled "Add to Chrome" show with and without a "Google Chrome" UA-CH brand, even though `chrome.webstorePrivate` and `chrome.management` exist on the page.
  - So the brand list is not the cause. The next lead is what the store checks beyond the brand, in a non-automated, headed build.
- **#212:** the launch PR. Don't merge it.
- **#222:** documents in `docs/ask.md` that Ask searching all spaces and profiles is intended (#219, closed).

## 5. How to resume

**Repo and worktrees**
- Repo: `/Users/chenk/Boaz`, remote `chenkahana/Boaz`. gh is signed in as `ChenK14`.
- Worktrees live in `~/.worktrees/Boaz/<name>`.

**Build and test**
- `make kit-test` runs the BoazKit unit tests. For a narrower run:

  ```sh
  cd Packages/BoazKit
  swift test --filter <Suite>
  ```

- `make mac` builds the Mac app.
- `make uitest` runs the UI tests.
- CI (`ci.yml`) builds BoazKit, the iPhone and Mac apps, and runs the Mac UI tests. A run takes about 40 minutes, and runners take one job at a time.

**Acceptance**
- `runtime-acceptance.yml` and `upgrade-acceptance.yml` run on a throwaway CI Mac against a release tag or a dry-run DMG; see section 3, step 6.
- Results are in the run artifact, in `results.md` and the `.xcresult` bundles:

  ```sh
  gh run download <id>
  xcrun xcresulttool export attachments --path <bundle> --output-path <dir>
  ```

**Chromium host changes**
- Build on the build Mac (`/Volumes/BoazBuild`), then upload a new base. The steps are in `docs/release.md` ("Chromium base").
- The release fails with "base not uploaded" until that's done.

**Steps that need Chen's Mac or phone**
- Any GUI check on the installed app.
  - First run `pgrep -x CptHost`. If a screen share is running, stop.
  - Don't touch the clipboard, and never type passwords or one-time codes.
- iPhone UI goes on the Simulator. The physical iPhone is only for Mac–iPhone sync.
- Demo shots of Ask use a clean profile with public pages only (`docs/ask.md`).

## 6. Known traps

**Ask**
- Ask searches every profile on purpose. A result list on Chen's real profile shows his own tabs and history, so never capture it for the site.
- On Chen's profile, opening the wrong tab can load a work sign-in tab, which raises the system's sign-in prompts. Cancel them; never type into them.

**Machine and GUI**
- Don't add a virtual display on Chen's Mac: it became the main display and mirrored a monitor.
- The lid is closed, so there is no native 2x capture.
- AppleScript control of Boaz from the terminal triggers a macOS automation prompt. Use keyboard or accessibility automation instead.

**Shell and git**
- zsh fails on `'"'"'` quoting inside long `gh pr create --body` strings. Write the body to a file and use `--body-file`.
- CHANGELOG entries from parallel PRs conflict. Resolve with an added merge commit, never a force-push.

**CI and access**
- The Chrome Web Store rows in CI can come back "store unreachable" (inconclusive). Re-run before judging.
- `chenkahana/design` (the craft rules) returns 404 for the `ChenK14` gh token and in Chrome, so the B2 audit used the rule names from Chen's message. Rule 15 (optimistic UI) has not been audited yet.

**Model**
- Apple's cloud model (`PrivateCloudComputeLanguageModel`) needs macOS 27, while the app targets macOS 26.
- If it's ever used, change the README and privacy wording in the same PR.
