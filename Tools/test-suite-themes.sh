#!/usr/bin/env bash
# Foundation-only parity, validation and persistence checks. Can run on macOS or Linux with Swift 6.2+.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
shared=Apps/Shared/Theme/Suite
"${SWIFTC:-swiftc}" -swift-version 6 -default-isolation MainActor -D SUITE_THEME_CORE_TESTS \
    "$shared/SuiteThemeData.swift" "$shared/SuiteThemeStore.swift" Tests/SuiteThemeTests/main.swift -o "$tmp/theme-tests"
"$tmp/theme-tests" "$shared/suite-theme-catalog.json"
"$tmp/theme-tests" "$shared/suite-theme-catalog.json" write "$tmp/relaunch/theme-v1.json"
"$tmp/theme-tests" "$shared/suite-theme-catalog.json" read "$tmp/relaunch/theme-v1.json"
