# Plan: fix the launch stress-test findings

Temporary file. It is removed, with the progress comments, when every step below is done.

12 issues in 4 groups. Issues are together when they change the same code or need the same build. Each group goes
through three steps, and each step is one commit and one progress comment:

1. **Plan**: read the code, settle the design, write it here.
2. **Build**: make the fix.
3. **Test**: prove the bug is gone and nothing next to it broke. Results go here.

| Group | Issues | Where | Plan | Build | Test |
|---|---|---|---|---|---|
| A. Sidebar | #333 #334 #335 #338 | `MacModel`, `BrowserState`, `Sidebar` | [ ] | [ ] | [ ] |
| B. Passwords and sign-in | #331 #332 #341 | BoazKit passwords, iPhone page code | [ ] | [ ] | [ ] |
| C. History storage | #336 #337 | BoazKit `Library.swift` | [ ] | [ ] | [ ] |
| D. Chromium | #330 #339 #340 | Chromium host, build and release scripts | [ ] | [ ] | [ ] |

Order: A, B, C, D. D is last because it needs a Chromium rebuild, and the build disk isn't connected to the build Mac
today. #330 is the only launch blocker, so D has to be finished before launch.

## A. Sidebar

- **#334** An older copy of the library replaces newer changes in memory. Keep changes that aren't saved yet on top of
  each copy that arrives.
- **#335** Finding an item searches the whole list, once or more per row, on every page event. Make lookups direct and
  stop redrawing rows that didn't change.
- **#338** Save first, then take the tab off the sidebar.
- **#333** Reproduce it first. If it's real, moving the open tab to another space takes the window along.
- **Test:** the stress run from the issues (60 and 150 tabs at once; one a second up to 200), before and after.

## B. Passwords and sign-in

- **#332** Use the Public Suffix List to decide what one site is.
- **#331** Show a name and password prompt on the iPhone for HTTP sign-in.
- **#341** Count skipped rows and say so in the import result.
- **Test:** unit tests with the hosts from the issue; a local sign-in page on the simulator (right, wrong and cancelled
  password); a CSV with rows that can't be read.

## C. History storage

- **#337** Compare the profile as well as the address before updating the last visit.
- **#336** Remove old visits, and keep suggestions quick.
- **Test:** unit tests, and the 50,000 / 200,000 / 500,000 visit timings from the issue.

## D. Chromium

- **#330** Have the Chromium host report deleted history, and delete the same visits from Boaz's copy.
- **#339** Build with symbols, and keep them with each Chromium base so crash reports can be read.
- **#340** Use those symbols to find what writes to disk in the background, then fix it.
- **Test:** delete one page, a time range and everything in `chrome://history`, then check both copies, address
  suggestions and a restart; read a test crash; measure an hour of disk writes.

## Not in this PR

- #198 and #192: the code is done. Each needs a check by hand (a real Duo; the Reduce Motion setting).
- #326: waiting for details of what doesn't match.

## Rules

- `docs/must-haves.md` holds. No new controls, windows or layout changes; the sign-in prompt in #331 is the one new prompt,
  and it is the fix that issue asks for.
- Merging starts a Mac release, and a Chromium change stops that release until the new base is uploaded. So D's base
  is uploaded before this merges.
