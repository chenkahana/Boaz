# Boaz safe: writing a password is free, reading one needs Touch ID

Status: plan. The current behaviour is checked against master on 2026-12-27; the changes below are not built.

The rule, in Chen's words (2026-12-27): writing a password into the safe is free, reading it needs permission. In
practice: Boaz never asks for a fingerprint to keep a password it just saw you sign in with, and always asks for one
before it hands a saved password back, on screen or into a page.

## What the code does today

Read on master on 2026-12-27. "Gated" means the user has to pass Touch ID, Face ID or the device passcode first.

| Path | Where | Today | Wanted |
|---|---|---|---|
| Save, WebKit app (iPhone, and the Mac WebKit build) | `PasswordAutofill.save` in `Apps/Browser/PasswordAutofill.swift` | Free: the save sheet's own button is the only confirmation | Free. Correct |
| Fill, WebKit app | `PasswordAutofill.fill`, which calls `PasswordAutofill.authenticate` | Gated, once per fill | Gated. Correct |
| Settings › Passwords | `PasswordsSettings` in `Apps/Browser/PasswordViews.swift` | One gate when the page opens (`.task { await unlock() }`); after that the whole list is open until the page closes | Gate the read, not only the visit |
| Reveal a saved password | The eye button in `PasswordsSettings.row` | Free once the page is unlocked: it reads `SavedPasswords.password(for:)` with no further check | Gated per reveal |
| Fill, Mac Chromium build | `ChromiumPasswordFill` line 52 | Gated, once per fill | Gated. Correct |
| **Save, Mac Chromium build** | `ChromiumPasswordSave` line 52, `PasswordAutofill.authenticate("save your password for …")` | **Gated: Touch ID for every save** | **Free** |
| AutoFill extension (other apps, iPhone) | `DeviceOwner.authenticate` in `Apps/Extensions/AutoFill/CredentialProviderViewController.swift` | Gated, once per credential | Gated. Correct |
| Chromium's own password store | `Tools/acceptance/runtime.py`, `passwords()` | Empty by design: no Google account signed in, no rows in Login Data | Keep, it is what stops a second ungated read path |
| UI tests | `PasswordsSettings` skips the gate under `-BoazUITest YES` | Bypass, in the shipped binary | Keep, and keep it tied to that launch argument only |

So the only outright mismatch is the Mac save path: it asks for Touch ID to *write*. Everything else is either right
already or asks once where it should ask per read.

## What to change

**R1. Saving stops asking.** Remove the `PasswordAutofill.authenticate` call in `ChromiumPasswordSave`. The "Save the
password for example.com?" sheet stays the confirmation, and every safety check around it stays: the trusted-document
check against the captured page, the private-profile refusal, the navigation and profile identity checks, the size
limits, and no `user:password@` in the URL. This is the one change Chen asked for and it is small.

**R2. Reading is gated at the read, not the visit.** In `PasswordsSettings`, the eye button authenticates before it
reads, with the site in the reason ("show your password for example.com"). A successful unlock buys 60 seconds for
the row it was asked about, so tapping the eye twice in a row doesn't prompt twice; anything else, or 60 seconds
later, asks again.

**R3. The page locks behind you.** The unlocked state already resets `.onDisappear`. Add a 2-minute idle lock while
the page is open, so a phone left on Settings › Passwords doesn't sit open. Leaving the app locks it immediately.

**R4. One door.** Every read of a saved password goes through one type (`PasswordAccess`), which owns the gate and
the lease: `PasswordAutofill.fill`, `ChromiumPasswordFill`, the AutoFill extension and the Settings reveal all call
it, and `SavedPasswords.password(for:)` becomes internal to that type so a new call site can't quietly skip the gate.
`SavedPasswords.all()` (the list without passwords) stays open, as it is today.

**R5. No-passcode devices say so.** `authenticate` currently returns true when the device has no passcode, because
there is nothing to ask for. Keep that, and make it visible: the first time the safe is opened on such a device, the
footer says passwords are not protected by a passcode. Never let this path be silent.

**R6. Private windows.** Filling is gated as everywhere else; saving stays off in a private window, which it already
is on both engines.

## Why the gate stays in the app

The Keychain could enforce this itself: a `SecAccessControl` with `.userPresence` on each item would make the OS ask
for Touch ID on every read, including from code that forgets to. It is the wrong tool here, because these items are
`kSecAttrSynchronizable` so they reach Boaz on the user's other devices through iCloud Keychain, and a per-item
biometric ACL can't travel that way. Wrapping each password with a key that requires user presence would sync the
ciphertext but still need a per-device key, and a new device would have to unwrap everything. Apple's own Passwords
app gates in the app for the same reason.

So the gate is the app's job, and the protection against a missed call site is R4 (one door) plus the tests below,
not the Keychain.

## Tests

- `BoazKitTests`: a `DeviceOwnerAuthenticating` seam with a test double, so the policy is testable without a person
  at the machine. Assert save never authenticates on either engine, fill always does, and the reveal asks once per
  row per lease and again after it expires.
- Mac UI tests: the save sheet on a fixture sign-in completes with no authentication (test double), and a fill shows
  the gate first. The existing `-BoazUITest YES` bypass already keeps system prompts out of CI.
- `Tools/acceptance/runtime.py`: the `passwords` check's note currently reads "Saving needs Touch ID or the login
  password". It should read "saving is free" once R1 lands, and the check should assert the save sheet closes without
  an authentication prompt where the runner can see one.

## Proof for done

On the current build, with the changes in:

- iPhone: sign in to the fixture site, save with no prompt; focus the field again, pick the saved sign-in, and get
  Face ID or the passcode; open Settings › Passwords, unlock once, tap the eye and get asked again.
- Mac (Chromium DMG): the same three, with Touch ID on save absent and Touch ID on fill present.
- A screen recording of both, on a build whose SHA is in the ticket.

## Decisions for Chen

1. The 60-second reveal lease and the 2-minute idle lock are my numbers, not his. Say the word and they change.
2. A Mac with no login password can't ask for anything. R5 shows that in Settings; the alternative is refusing to
   save at all, which locks the safe for people who don't use a passcode.

## Order of work

R1 on its own first: one small PR, no new UI, and it is the change Chen actually asked for. Then R2 and R3 together
(they touch the same view), then R4 as the refactor that makes the guarantee hold, then the tests with it, then the
recording.
