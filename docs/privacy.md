# Boaz Privacy Policy

Effective November 8, 2026.

Boaz is a web browser for iPhone and Mac. It is built so that your data stays yours: the developer does not
collect, see or sell any of it.

## What Boaz stores, and where

- **Your library** (spaces, pinned tabs, favorites, Today tabs and the Archive) is stored on your device. If you
  are signed in to iCloud, Boaz keeps it in step between your devices through your own **private iCloud
  database**. Apple stores it under your Apple Account; the developer has no access to it. The library also
  records each of your devices' names (such as "MacBook Pro") and when Boaz was last used on it, so your iPhone can
  show which Mac a tab is open on.
- **Passwords** you save in Boaz, or import from a file, are kept in your **iCloud Keychain**, which Apple
  encrypts end to end. Only Boaz can read them, on your own devices: it asks for Face ID, Touch ID or your device
  passcode before it fills or shows one, and puts a password into a page only when you pick it. With iCloud
  Keychain on, they reach Boaz on your other iPhone and Mac; with it off, they stay on the device. They never go
  to the developer or any server of Boaz's. An imported file is read once on your device; delete it afterwards.
- **AutoFill on iPhone.** If you turn on Boaz for AutoFill, iOS keeps the site and username of each saved
  password (never the password) on your iPhone to suggest them above the keyboard. A password goes to Safari or
  another app only when you pick it and confirm it's you.
- **Browsing history, private (Incognito) tabs and page snapshots** stay on the device they were made on. They are
  never synced or uploaded. On the Mac, the last look of each tab is kept in Boaz's cache folder (at most 200 MB per
  profile) so it can show while the page reloads: an image, and for a page Boaz had to close to save memory, the page
  itself as an MHTML file, shown with its scripts and network off. Both are deleted when the tab is closed, and
  Incognito tabs never write either to disk.
- **Spotlight.** On iPhone, your pinned tabs and favorites (their titles and addresses) are added to the device's
  own Spotlight index so a system search finds them. Nothing else is indexed, and the index never leaves the device.
- **Page Memory and Ask (Mac).** Page Memory is on by default; turn it off in Settings › General › Page Memory.
  For each page you read, Boaz keeps an excerpt of its text, its title, its address, a short plain-language summary
  made on-device, and an embedding (a list of numbers that lets Ask find a page by meaning). They are kept on this
  Mac, in Boaz's local database, for 90 days by default (30 days or a year if you choose). The excerpt and the
  embedding are never synced or uploaded, and pages in Incognito windows are never remembered. Never Remember skips
  sites you list, and Forget Pages From… and Forget All Pages delete what was kept. Ask, in the ⌘T new-tab bar and
  the Ask Boaz panel, uses Apple's on-device model and reads the open tabs of every space and profile on this Mac
  (and the tabs your other devices sync), the local history of every profile and, when it's on, Page Memory with
  the page summaries from your other devices (below). Every result says which device and space it comes from, so a
  Work page can appear in an answer asked from a Personal space; keep that in mind when sharing your screen. Ask's
  conversations are kept in memory only and end when you close the window.
- **Page states (Mac and iPhone).** With Page Memory (Remember Pages I Read on the iPhone) on, a page that has been
  in view for 4 seconds gets a state: a short summary of what it showed, made on-device, with its title, address,
  when you first and last saw it, an embedding of the summary, and a fingerprint of its text (hashes from which the
  text can't be read back). A new state is added only when the page's content changes; the page's text and HTML are
  never kept. States stay on the device that made them, never for Incognito, for as long as Page Memory keeps pages
  (the newest 50,000 per profile at most). Forget Pages From… deletes a space's states (and their synced summaries, everywhere),
  Forget All Pages deletes them all, and adding a site to Never Remember deletes its states.
- **Synced page summaries (Mac and iPhone).** This is the only part of your reading that leaves a device. For each
  page state, the device that read it syncs one summary through your private iCloud database, end-to-end encrypted:
  the page's address, title, a short summary (at most 600 characters) and when you last saw it. Ask on every one of
  your devices can then find it, across spaces (each device keeps a copy of the others' summaries, with an
  embedding made there, in its own database). Only the ids of your Boaz profile and device are stored in the clear.
  Each record is named by a one-way hash of the profile, the device, the address, the day the content was first
  seen and a fingerprint of that content, so iCloud can't read any of them (it could confirm a guess only if it knew the exact
  page text). A page keeps at most one summary a day, and a summary changes at most once an hour, so a busy page
  doesn't fill your iCloud: at most 10,000 summaries per profile, about 20 MB. The page's text, its embedding, your
  history and Incognito tabs never leave the device, and summaries never go to a sync folder. Every summary is
  deleted everywhere 90 days after it was last seen (at each device's next check, at least hourly while Boaz runs), whatever the Mac's own Page Memory setting. Forget Pages Read on
  This iPhone, the Mac's Forget Pages From… › Pages Read on Other Devices, and Forget All Pages delete them on every
  device, and the device that read a forgotten page also forgets its states of it. A page on a site a Mac lists
  under Never Remember is deleted, everywhere, the next time that Mac syncs, and it's never kept there.
- **Ask (iPhone).** Typing `..` in the address bar asks your tabs. It uses Apple's on-device model and reads, read
  only, the tabs open on this iPhone and the tabs your other devices sync, this iPhone's page states and its last 90 days of
  history, the synced summaries above, and, when the question is about it, the page you're looking at. It never runs in Private tabs or
  with Show AI features off, never sends your question to the search engine, and keeps nothing once you leave it.
- **Optional sync folder.** If iCloud isn't available you can choose a folder (for example in iCloud Drive) to sync
  through. Boaz writes your library there and nowhere else.

## What Boaz does not do

- No accounts, sign-in, analytics, advertising, tracking or crash-reporting services.
- Report a Problem opens a public GitHub bug report form with your Boaz version, build, device model and OS filled
  in. Nothing is posted unless you submit it.
- No third-party SDKs that collect data.
- No sale or sharing of data with anyone.

## Websites and searches

- Pages you open are loaded directly from those websites, which have their own privacy policies.
- What you type in the address bar goes to the search engine you choose in Settings (DuckDuckGo by default) only
  when you search. With Search Engine Suggestions on (the default), what you have typed so far is also sent to that
  search engine as you type, to suggest searches. This never happens in Incognito, for web addresses, or when you turn
  suggestions off.
- Site icons are fetched directly from each site, not through a third-party icon service.
- On iPhone, Boaz uses the same fraudulent-website warning Safari uses, built into iOS. It checks addresses against
  a list of known phishing and malware sites using partial fingerprints of the address, never the address itself.
  Depending on your region the check goes to Apple or Google, which see your IP address. Boaz adds no provider of its
  own and sends nothing about the pages you visit to the developer.
- On Mac, Boaz is built on Chromium. Like other Chromium browsers, it checks with Google's component update
  service shortly after it starts and every few hours after that. It downloads the security data a browser needs
  (lists of revoked certificates, certificate-transparency logs, lists of lookalike and abusive sites) and a few
  other Chromium data files. The check names Boaz's Chromium version, the macOS version, the processor type, the
  language and the files it already has. It contains no account, identifier, history or addresses you visit. As
  with any connection, Google sees your IP address.
- At startup, Boaz on Mac also asks Google for the current time, used to explain certificate errors caused by a
  wrong clock, and opens connections to www.google.com and www.gstatic.com before you browse. No browsing data is
  sent.
- Installing an extension from the Chrome Web Store downloads it from Google, as Chrome does, and installed
  extensions are checked with Google for updates every few hours.
- Boaz blocks known ad and tracking requests and, on iPhone, can decline non-essential cookies on cookie banners. A
  banner with no button to decline is hidden instead, which gives no consent.

## Device permissions

Websites can ask to use your camera, microphone or location (for example for a video call or a map). Your device
asks you first, and you can change the answer at any time in Settings.

On iPhone, saving an image or video from a website to Photos asks for permission to add to your photo library.
Boaz can only add to it, never read it.

## Importing from Arc and other browsers (Mac)

When you choose to import, Boaz reads the files in the folder you select (such as Arc's data folder or a
bookmarks file) on your Mac. If you also choose to import Arc's cookies, macOS asks your permission before Boaz
reads the key Arc uses to protect them. Imported cookies stay on that Mac and are never synced or uploaded.

## Deleting your data

Delete Boaz to remove everything it stored on a device, except saved passwords: they stay in your iCloud Keychain.
Delete them first in Boaz › Settings › Passwords; on a device with iCloud Keychain on, that removes them from
your other devices too. To remove the synced library, delete Boaz's data in
Settings › [your name] › iCloud › Manage Account Storage on iPhone, or System Settings › [your name] › iCloud on
Mac.

## Children

Boaz is not directed at children and collects no personal information from anyone.

## Changes and contact

Changes to this policy will be posted on this page. Questions: open an issue at
https://github.com/chenkahana/Boaz/issues.
