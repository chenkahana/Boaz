#!/usr/bin/env python3
"""Launch an isolated development fixture, never on the maintainer's login.

Default is a non-executing plan. Actual runs require a separate disposable
macOS account or VM and a copied development bundle. The Chromium mock covers
OSCrypt Safe Storage, not AppKit/Boaz/native platform credential APIs.
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import pwd
import subprocess
import tempfile

DEV_ID = "com.chenkahana.boaz.chromium.dev"
PRODUCT = "Boaz Chromium Development"


def executable_for(app):
    app = app.resolve(strict=True)
    account_home = Path(pwd.getpwuid(os.getuid()).pw_dir).resolve()
    if app.is_relative_to("/Applications") or app.is_relative_to(account_home / "Applications"):
        raise ValueError("Use a disposable copy, not an installed application")
    if app.suffix != ".app":
        raise ValueError("Expected an application bundle")
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if (info.get("CFBundleIdentifier"), info.get("BoazDistributionChannel"),
        info.get("BoazNativeApplication"), info.get("CrProductDirName")) != (
        DEV_ID, "development", True, PRODUCT
    ):
        raise ValueError("Only a development-channel packaged Boaz bundle is supported")
    name = info.get("CFBundleExecutable")
    if not name or Path(name).name != name or name in (".", ".."):
        raise ValueError("Invalid bundle executable name")
    executable = app / "Contents/MacOS" / name
    if executable.resolve(strict=True) != executable or not os.access(executable, os.X_OK):
        raise ValueError("Expected a real executable inside the bundle, not a symlink")
    return executable


def launch_plan(executable, scratch):
    home = scratch / "home"
    data = home / "Library/Application Support" / PRODUCT
    # Use the location the packaged host requires. Do not weaken its CHECK.
    argv = [str(executable), f"--user-data-dir={data}", "--use-mock-keychain",
            "-ApplePersistenceIgnoreState", "YES", "-BoazUITest", "YES",
            "-BoazAutomationControl", "YES", "-boaz.chromium.automation.enabled", "YES"]
    env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home),
           "BOAZ_UITEST_STORE_DIR": scratch.name,
           "BOAZ_UITEST_DOWNLOADS_DIR": str(scratch / "downloads")}
    return argv, env


def require_disposable_user(protected, fixture, actual_uid, console_uid):
    protected_account = pwd.getpwnam(protected)
    fixture_account = pwd.getpwnam(fixture)
    if (fixture_account.pw_uid == 0 or fixture_account.pw_uid != actual_uid
        or fixture_account.pw_uid != console_uid
        or fixture_account.pw_uid == protected_account.pw_uid
        or Path(fixture_account.pw_dir).resolve() == Path(protected_account.pw_dir).resolve()):
        raise ValueError("Run in the separate disposable account’s active GUI session, not the protected login")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--fixture", type=Path, help="Optional synthetic UI-test seed JSON")
    parser.add_argument("--protected-user", help="macOS account whose login must not be touched")
    parser.add_argument("--disposable-user", help="Separate test-only macOS account running this command")
    parser.add_argument("--execute", action="store_true", help="Execute only in that separate account")
    args = parser.parse_args()
    try:
        executable = executable_for(args.app)
        if args.fixture:
            fixture = args.fixture.resolve(strict=True)
            if not fixture.is_file():
                raise ValueError("Expected a synthetic fixture JSON file")
        if not args.execute:
            argv, env = launch_plan(executable, Path("/private/tmp/boaz-fixture-EXAMPLE"))
            if args.fixture:
                env["BOAZ_UITEST_FIXTURES"] = str(fixture)
            print(json.dumps({"argv": argv, "environment": env, "ran": False}, indent=2))
            return
        if not args.protected_user or not args.disposable_user:
            raise ValueError("Execution needs both --protected-user and --disposable-user")
        if os.getuid() != os.geteuid():
            raise ValueError("Setuid execution is forbidden")
        # A second account invoked from the owner's graphical session is insufficient:
        # the GUI/Security Services session must also belong to the disposable account.
        require_disposable_user(args.protected_user, args.disposable_user,
                                os.getuid(), Path("/dev/console").stat().st_uid)
        scratch = Path(tempfile.mkdtemp(prefix="boaz-fixture-", dir="/private/tmp")).resolve()
        argv, env = launch_plan(executable, scratch)
        Path(env["HOME"]).mkdir(mode=0o700)
        Path(env["BOAZ_UITEST_DOWNLOADS_DIR"]).mkdir(mode=0o700)
        if args.fixture:
            env["BOAZ_UITEST_FIXTURES"] = str(fixture)
        # Do not inherit BOAZ_*, DYLD_*, or arbitrary Chromium environment overrides.
        launch_env = {"PATH": os.defpath, **env}
        with (scratch / "app.log").open("xb") as log:
            with subprocess.Popen(argv, env=launch_env, cwd=scratch, stdout=log,
                                  stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL) as process:
                print(json.dumps({"pid": process.pid, "scratch": str(scratch)}), flush=True)
                try:
                    raise SystemExit(process.wait())
                except KeyboardInterrupt:
                    process.terminate()
                    process.wait(timeout=10)
                    raise SystemExit(130)
    except (KeyError, OSError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
