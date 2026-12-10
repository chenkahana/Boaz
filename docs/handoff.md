# Handoff: Boaz 0.5.0 blockers and perceived speed

**History.** Boaz 0.5.0 shipped on 2026-12-08 (#212, fb622a7); the NO-GO items below were settled for that release. Current work is in the CHANGELOG.

Last updated: 2026-12-03, acceptance pass done on d4b3d2a (code = 364e58a): verdict NO-GO. Update after each landed step, and right before any usage limit.

Rules that hold throughout:
- PRs go into `release/0.5.0` only, never `master`.
- Never merge #212: it publishes the DMG and needs Chen's explicit call.
- Don't change `docs/must-haves.md`.
- Add commits only: no force-push, no amend.
- The developer never signs off their own work: the acceptance pass gives the GO or NO-GO.
- Keep personal data out of the repo: no screenshots, tabs or history of Chen's.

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
- **#231**: this note. Merged as d4b3d2a.

Each PR's own CI passed before it merged. Its CHANGELOG conflict was settled with an added merge commit.

**Acceptance pass on the tip**
- **CI** on d4b3d2a (run 47086137019): green.
- **Release dry run** on 364e58a (run 47070684813): success. Artifact `Boaz-0.5.0`, 252 MB.
- **Runtime acceptance** on that DMG (run 47088521130):
  - Now pass: the `passwords:` quit rows, and the fixture's ⌥⇧Y shortcut.
  - The runner showed no save-password offer, so the #217 path itself was **not** exercised.
  - Still fail:
    - the side panel's ✕ does not close it (a real bug, must-have #4; evidence on #218);
    - the 1Password popup;
    - "parity fixture loaded unpacked under its store ID" (baseline);
    - "uBlock Origin Lite blocked the known ad script" (baseline);
    - the Chrome Web Store rows: "store unreachable", which is inconclusive on CI.
- **Upgrade acceptance** v0.4.48 → dry-run DMG (run 47088526687): identical to the GO baseline (46952286390), plus one more pass. No regressions.

**Verdict: NO-GO.**
1. #216 Safe Browsing is not built (no API key).
2. #200 Web Store install is not fixed.
3. The extension side panel's close button doesn't close it (#218, must-have #4).
4. #217 is fixed in code but not runtime-verified: no save offer appeared on the runner.
5. 1Password popup (#218), unverified.

**Not verified**
- The new behavior of #223, #224, #226–#229 on a running build. CI and unit tests cover compilation and pure logic only.

## 2. In flight

Every PR here is open into `release/0.5.0`, with its worktree under `~/.worktrees/Boaz/`.

| PR | Branch | Worktree | What | State |
|---|---|---|---|---|
No PRs are open. The scratch branch `accept/0.5.0-candidate-2` (worktree `accept-050-candidate-2`) is the tip plus c0c5616, so acceptance reads a dry-run DMG. Never merge it.

## 3. Next steps, in order

Steps 1–7 are done (verdict NO-GO). Next:

- **A.** Fix the side panel close in a live dev build. Start at `ChromiumAppWindow.sidePanel.close` → `close_extension_side_panel(front.handle)` → `NativeSidePanel::Hide`. This is a Chromium host change, so it needs a new Chromium base after the fix.
- **B.** #216: when Chen adds the Safe Browsing key secret, wire it into the build. That also needs a new base.
- **C.** #200: investigate what the store checks, in a headed, non-automated build.
- **D.** Verify #217 by hand on a dev build: sign in on the `/login` fixture, get the save offer, press ⌘Q.
- **E.** Then repeat steps 4–7 below.

Steps 1–7, for the next round of PRs:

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
- **#217:** fixed in code by #225 (merged). The quit rows pass, but no save offer appeared on the runner, so the fix still needs a manual check (step D).
- **#218:** #230 fixed the two test mistakes, and ⌥⇧Y now passes. Still open:
  - The side panel ✕ doesn't close the panel: a real bug (comment on #218).
  - 1Password opens its welcome tab, not a popup: probably first-run behavior without the desktop app.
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
