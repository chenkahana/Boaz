# Safe macOS fixture verification

The **Mac synthetic fixture preflight** runs on a GitHub-hosted macOS VM.
Its only input is the repository checkout at the tested SHA. It has no
profile, archive, path, secret, or existing application input. Python tests
create temporary synthetic data; the redirect test speaks only to an
in-process loopback HTTP server and substitutes the Boaz socket and trace.
It uploads no files and caches nothing. Workflow logs contain unittest
results, not trace rows or browser/profile storage. A preflight pass
establishes launcher guard behavior and trace assertion behavior, **not**
Chromium toolbar recovery.

A separate runtime job must remain blocked until it can assemble a verified
development-channel Chromium bundle with the Debug Swift UI at the exact
proposed SHA. The hosted release workflow imports production signing
credentials and builds Release Swift UI; a published/signed release DMG
cannot activate the development-only fixture launcher or Debug trace.
Do not run that release workflow as a substitute.

A prospective runtime job can reuse the existing content-keyed Chromium
base dependency from `chromium-base.py key` and the release workflow's
checksum/provenance checks without modifying or rebuilding the Chromium
base. Add a build-only Debug UI assembly entry point, verify the native
header/library compatibility and bundle identifiers, and use no Developer
ID or release credentials. Before enabling execution, add and test a
distinct hosted-runner path with disposable synthetic data; never weaken
the local launcher's separate-account check based solely on shell
environment variables. Use only fixture-generated loopback traffic, no
real sites, user files, code signing identities or reused HOME. Never
upload the checkout, temporary home, app, profile, screenshots, or raw
console. Summary output should be restricted to the two fixture results,
counts, and sanitized selected-tab trace state. A green run must record
real commits and the actual toolbar state for both the direct control
and cross-origin redirect.

The preflight push selector is a CI-only source branch pattern, not a
release branch. It does not authorize any push or open/merge a PR. Honor
the active approval and CI-green gate before sending any source to GitHub.
