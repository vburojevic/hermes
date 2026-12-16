"""Scripts/run-mac-dev.sh: it runs a copy of a Mac build under a throwaway bundle id and
CFFIXED_USER_HOME, hands the app its arguments and exit status, refuses a real Hermes's bundle id,
and leaves nothing behind: not the copy, not the home folder it made, not the throwaway id's
settings.

Most tests run anywhere, with stand-ins for plutil, codesign and defaults on PATH, a fake app whose
executable records what it was given, and a throwaway HOME and TMPDIR. The last runs only on a
Mac, with the real tools and cfprefsd. Standard library only:
    python3 -I -m unittest discover -s Scripts/tests
"""

import json
import os
import pathlib
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "run-mac-dev.sh"
SOURCE_ID = "co.caffeinatedcode.hermes.dev.selftest"
REAL_IDS = ("co.caffeinatedcode.hermes", "co.caffeinatedcode.hermes.dev")
# The only ids the script runs a copy under, since it deletes their settings afterwards.
RUN = "co.caffeinatedcode.hermes.dev.run."
ENTITLEMENTS = (
    b'<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
    b"<key>com.apple.security.application-groups</key><array><string>group.test</string></array>"
    b"</dict></plist>\n"
)

# Stand-ins for the Mac's tools. Each records its arguments as one JSON line in $FAKE_LOG.
FAKE_PLUTIL = """
args = sys.argv[1:]
log("plutil", args)
if args[0] == "-extract":
    key, path = args[1], args[-1]
    with open(path, "rb") as f:
        print(plistlib.load(f)[key])
elif args[0] == "-replace":
    key, value, path = args[1], args[3], args[4]
    with open(path, "rb") as f:
        info = plistlib.load(f)
    info[key] = value
    with open(path, "wb") as f:
        plistlib.dump(info, f)
"""

FAKE_CODESIGN = """
args = sys.argv[1:]
entry = {"tool": "codesign", "args": args}
if "-d" not in args and "--entitlements" in args:
    entry["entitlements"] = open(args[args.index("--entitlements") + 1]).read()
with open(os.environ["FAKE_LOG"], "a") as f:
    f.write(json.dumps(entry) + "\\n")
if os.environ.get("FAKE_CODESIGN_FAIL") and "-d" not in args:
    sys.exit(1)
if "-d" in args:
    source = os.environ.get("FAKE_ENTITLEMENTS")
    if source:
        sys.stdout.write(open(source).read())
"""

FAKE_DEFAULTS = """
log("defaults", sys.argv[1:])
"""

# The app's executable: records what it ran with, writes its settings where cfprefsd would (the
# real home's Preferences, named by the copy's bundle id) and a file into its own home.
FAKE_APP = """
contents = pathlib.Path(sys.argv[0]).resolve().parent.parent
with open(contents / "Info.plist", "rb") as f:
    bundle_id = plistlib.load(f)["CFBundleIdentifier"]
home = os.environ.get("CFFIXED_USER_HOME")
prefs = pathlib.Path(os.environ["HOME"], "Library", "Preferences")
prefs.mkdir(parents=True, exist_ok=True)
(prefs / (bundle_id + ".plist")).write_bytes(b"settings")
if home:
    pathlib.Path(home, "Library", "Caches").mkdir(parents=True, exist_ok=True)
    pathlib.Path(home, "Library", "Caches", "cache").write_text("cache")
record = {"args": sys.argv[1:], "home": home, "bundle_id": bundle_id, "path": str(contents)}
with open(os.environ["FAKE_APP_RECORD"], "w") as f:
    json.dump(record, f)
if os.environ.get("FAKE_APP_SLEEP"):
    def stop(signum, frame):
        pathlib.Path(os.environ["FAKE_APP_RECORD"] + ".signal").write_text(str(signum))
        sys.exit(143)
    signal.signal(signal.SIGTERM, stop)
    time.sleep(float(os.environ["FAKE_APP_SLEEP"]))
sys.exit(int(os.environ.get("FAKE_APP_EXIT", "0")))
"""

PRELUDE = """\
import json, os, pathlib, plistlib, signal, sys, time
def log(tool, args):
    with open(os.environ["FAKE_LOG"], "a") as f:
        f.write(json.dumps({"tool": tool, "args": args}) + "\\n")
"""


def write_tool(path, body):
    path.write_text(f"#!{sys.executable} -I\n" + PRELUDE + textwrap.dedent(body))
    path.chmod(0o755)


def make_app(folder, executable_body, bundle_id=SOURCE_ID, name="Hermes"):
    app = folder / "Hermes.app"
    (app / "Contents" / "MacOS").mkdir(parents=True)
    with open(app / "Contents" / "Info.plist", "wb") as f:
        plistlib.dump({"CFBundleIdentifier": bundle_id, "CFBundleExecutable": name}, f)
    exe = app / "Contents" / "MacOS" / name
    exe.write_text(executable_body)
    exe.chmod(0o755)
    return app


class Stubbed(unittest.TestCase):
    """The script against stand-ins for the Mac's tools, on any system."""

    def setUp(self):
        self.root = pathlib.Path(tempfile.mkdtemp(prefix="run-mac-dev-test."))
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)
        self.bin = self.root / "bin"
        self.home = self.root / "home"
        self.tmp = self.root / "tmp"
        for folder in (self.bin, self.home, self.tmp):
            folder.mkdir()
        write_tool(self.bin / "plutil", FAKE_PLUTIL)
        write_tool(self.bin / "codesign", FAKE_CODESIGN)
        write_tool(self.bin / "defaults", FAKE_DEFAULTS)
        self.app = make_app(self.root, f"#!{sys.executable} -I\n" + PRELUDE + textwrap.dedent(FAKE_APP))
        self.entitlements = self.root / "entitlements.plist"
        self.entitlements.write_bytes(ENTITLEMENTS)
        self.log = self.root / "log.jsonl"
        self.record = self.root / "record.json"
        self.prefs = self.home / "Library" / "Preferences"
        self.prefs.mkdir(parents=True)
        # The person's own Hermes Dev settings, in the throwaway HOME.
        self.own_settings = self.prefs / "co.caffeinatedcode.hermes.dev.plist"
        self.own_settings.write_bytes(b"own settings")
        self.env = {
            "PATH": f"{self.bin}{os.pathsep}{os.environ.get('PATH', '/usr/bin:/bin')}",
            "HOME": str(self.home),
            "TMPDIR": str(self.tmp),
            "FAKE_LOG": str(self.log),
            "FAKE_APP_RECORD": str(self.record),
            "FAKE_ENTITLEMENTS": str(self.entitlements),
        }

    def run_script(self, *args, env=None, **kwargs):
        return subprocess.run(
            ["bash", str(SCRIPT), "--app", str(self.app), *args],
            env={**self.env, **(env or {})}, capture_output=True, text=True, timeout=60, **kwargs)

    def calls(self, tool=None):
        if not self.log.exists():
            return []
        entries = [json.loads(line) for line in self.log.read_text().splitlines()]
        return [entry for entry in entries if tool is None or entry["tool"] == tool]

    def app_record(self):
        return json.loads(self.record.read_text())

    def assert_left_nothing(self, bundle_id):
        self.assertEqual(list(self.tmp.iterdir()), [], "the copy and the home it made are removed")
        self.assertFalse((self.prefs / (bundle_id + ".plist")).exists())
        self.assertIn(["delete", bundle_id], [call["args"] for call in self.calls("defaults")])
        self.assert_own_settings_untouched()

    def assert_own_settings_untouched(self):
        self.assertEqual(self.own_settings.read_bytes(), b"own settings")
        for call in self.calls("defaults"):
            self.assertNotIn(call["args"][-1].lower(), REAL_IDS)
        with open(self.app / "Contents" / "Info.plist", "rb") as f:
            self.assertEqual(plistlib.load(f)["CFBundleIdentifier"], SOURCE_ID)

    # Options

    def test_help_prints_the_options_and_does_nothing(self):
        result = subprocess.run(["bash", str(SCRIPT), "--help"], env=self.env,
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0)
        for option in ("--app", "--home", "--keep-home", "--bundle-id", "--keep-defaults", "--dry-run"):
            self.assertIn(option, result.stdout)
        self.assertEqual(self.calls(), [])

    def test_dry_run_says_what_it_would_do_and_changes_nothing(self):
        result = self.run_script("--dry-run", "--bundle-id", RUN + "dry", "-HERMES_OPEN", "bots")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(RUN + "dry", result.stdout)
        self.assertIn("-HERMES_OPEN bots", result.stdout)
        self.assertFalse(self.record.exists(), "the app doesn't run")
        self.assertEqual(list(self.tmp.iterdir()), [])
        self.assertEqual({call["tool"] for call in self.calls()}, {"plutil"})
        self.assertTrue(all(call["args"][0] == "-extract" for call in self.calls()))

    def test_refuses_a_real_hermes_bundle_id_in_any_case(self):
        for bundle_id in (*REAL_IDS, "CO.CaffeinatedCode.Hermes.Dev"):
            with self.subTest(bundle_id=bundle_id):
                result = self.run_script("--bundle-id", bundle_id)
                self.assertEqual(result.returncode, 2)
                self.assertIn("refusing", result.stderr)
        self.assertEqual(self.calls(), [], "nothing is read, copied, signed or deleted")
        self.assertFalse(self.record.exists())
        self.assert_own_settings_untouched()

    def test_refuses_any_id_but_a_throwaway_one(self):
        # Its settings are deleted afterwards, so another app's or an extension's id never runs.
        for bundle_id in ("com.apple.dock", "co.caffeinatedcode.hermes.dev.Widgets",
                          "group.co.caffeinatedcode.hermes.dev", RUN.rstrip("."), RUN,
                          RUN.upper() + "x", "co.caffeinatedcode.hermes.dev.runner.x"):
            with self.subTest(bundle_id=bundle_id):
                for extra in ((), ("--dry-run",)):
                    result = self.run_script(*extra, "--bundle-id", bundle_id)
                    self.assertEqual(result.returncode, 2)
                    self.assertIn("refusing", result.stderr)
                    self.assertIn(RUN, result.stderr)
        self.assertEqual(self.calls(), [], "nothing is read, copied, signed or deleted")
        self.assertFalse(self.record.exists())
        self.assert_own_settings_untouched()

    def test_refuses_the_bundle_id_of_the_app_it_copies(self):
        (self.root / "other").mkdir()
        other = make_app(self.root / "other", "#!/bin/sh\n", bundle_id=RUN + "source")
        result = self.run_script("--app", str(other), "--bundle-id", RUN + "source")
        self.assertEqual(result.returncode, 2)
        self.assertIn("the bundle id of the app it copies", result.stderr)
        self.assertEqual(self.calls("defaults"), [])
        self.assertEqual(self.calls("codesign"), [])

    def test_refuses_an_id_that_could_name_another_file(self):
        for bundle_id in ("../evil", "a/b", "-x", "a b", "a;b"):
            with self.subTest(bundle_id=bundle_id):
                result = self.run_script("--bundle-id", bundle_id)
                self.assertEqual(result.returncode, 2)
        self.assertEqual(self.calls(), [])

    def test_refuses_a_missing_app(self):
        result = subprocess.run(["bash", str(SCRIPT), "--app", str(self.root / "Nope.app")],
                                env=self.env, capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 2)
        self.assertIn("no app", result.stderr)

    def test_refuses_the_real_home_as_its_home(self):
        result = self.run_script("--home", str(self.home))
        self.assertEqual(result.returncode, 2)
        self.assertFalse(self.record.exists())

    # A run

    def test_runs_a_resigned_copy_under_a_throwaway_id_and_its_own_home(self):
        result = self.run_script("-HERMES_OPEN", "bots", "-HERMES_MAC_DRIVE", "look dark; frame 1200 760")
        self.assertEqual(result.returncode, 0, result.stderr)
        record = self.app_record()
        self.assertEqual(record["args"], ["-HERMES_OPEN", "bots", "-HERMES_MAC_DRIVE", "look dark; frame 1200 760",
                                          "-HERMES_WHATS_NEW", "NO"])
        self.assertTrue(record["bundle_id"].startswith("co.caffeinatedcode.hermes.dev.run."))
        self.assertNotEqual(pathlib.Path(record["path"]).parent.resolve(), self.app.resolve(),
                            "it runs a copy, never the build itself")
        self.assertTrue(pathlib.Path(record["home"]).resolve().is_relative_to(self.tmp.resolve()))
        self.assertIn("pid", result.stderr)
        self.assertIn(record["bundle_id"], result.stderr)

        replaced = [c["args"] for c in self.calls("plutil") if c["args"][0] == "-replace"]
        self.assertEqual(len(replaced), 1)
        self.assertEqual(replaced[0][:4], ["-replace", "CFBundleIdentifier", "-string", record["bundle_id"]])
        signs = [c for c in self.calls("codesign") if "-d" not in c["args"]]
        self.assertEqual(len(signs), 1)
        self.assertEqual(signs[0]["args"][:3], ["--force", "--sign", "-"])
        self.assertEqual(signs[0]["entitlements"].encode(), ENTITLEMENTS, "the entitlements stay")
        self.assertEqual(pathlib.Path(signs[0]["args"][-1]).name, "Hermes.app")
        self.assertNotEqual(pathlib.Path(signs[0]["args"][-1]), self.app)
        self.assert_left_nothing(record["bundle_id"])

    def test_everything_after_a_double_dash_goes_to_the_app(self):
        result = self.run_script("--bundle-id", RUN + "dash", "--", "--help", "-HERMES_X", "1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.app_record()["args"], ["--help", "-HERMES_X", "1", "-HERMES_WHATS_NEW", "NO"])
        self.assertEqual(self.app_record()["bundle_id"], RUN + "dash")
        self.assert_left_nothing(RUN + "dash")

    def test_whats_new_is_left_to_the_arguments_that_name_it(self):
        # A run's settings start empty, so What's New would show on every run and its sheet keeps
        # -HERMES_QUIT_AFTER from quitting; it is skipped unless the arguments ask for it.
        result = self.run_script("-HERMES_WHATS_NEW", "multi", "-HERMES_OPEN", "bots")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.app_record()["args"], ["-HERMES_WHATS_NEW", "multi", "-HERMES_OPEN", "bots"])

    def test_an_app_without_entitlements_is_signed_without_them(self):
        result = self.run_script(env={"FAKE_ENTITLEMENTS": ""})
        self.assertEqual(result.returncode, 0, result.stderr)
        signs = [c for c in self.calls("codesign") if "-d" not in c["args"]]
        self.assertNotIn("--entitlements", signs[0]["args"])

    def test_nested_code_is_signed_before_the_app(self):
        framework = self.app / "Contents" / "Frameworks" / "Sparkle.framework"
        framework.mkdir(parents=True)
        (framework / "Sparkle").write_text("code")
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        signed = [pathlib.Path(c["args"][-1]).name for c in self.calls("codesign") if "-d" not in c["args"]]
        self.assertEqual(signed, ["Sparkle.framework", "Hermes.app"])

    def test_the_copy_leaves_hardened_runtime_behind(self):
        # Library validation would refuse the ad hoc Sparkle.framework, and preserving "flags"
        # alone keeps the runtime flag, so no signature carries either over.
        framework = self.app / "Contents" / "Frameworks" / "Sparkle.framework"
        framework.mkdir(parents=True)
        (framework / "Sparkle").write_text("code")
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        signs = [c["args"] for c in self.calls("codesign") if "-d" not in c["args"]]
        self.assertEqual(len(signs), 2)
        for args in signs:
            self.assertNotIn("--options", args)
            self.assertNotIn("-o", args)
            for arg in args:
                if arg.startswith("--preserve-metadata="):
                    kept = arg.split("=", 1)[1].split(",")
                    self.assertNotIn("flags", kept)
                    self.assertNotIn("runtime", kept)

    def test_the_apps_exit_status_comes_back_and_it_still_cleans_up(self):
        result = self.run_script("--bundle-id", RUN + "fails", env={"FAKE_APP_EXIT": "3"})
        self.assertEqual(result.returncode, 3)
        self.assert_left_nothing(RUN + "fails")

    def test_a_failed_signature_stops_before_the_app_runs_and_cleans_up(self):
        result = self.run_script("--bundle-id", RUN + "unsigned", env={"FAKE_CODESIGN_FAIL": "1"})
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.record.exists())
        self.assert_left_nothing(RUN + "unsigned")

    def test_a_home_it_was_given_is_kept(self):
        given = self.root / "given-home"
        result = self.run_script("--home", str(given), "--bundle-id", RUN + "given")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(pathlib.Path(self.app_record()["home"]).resolve(), given.resolve())
        self.assertEqual((given / "Library" / "Caches" / "cache").read_text(), "cache")
        self.assert_left_nothing(RUN + "given")

    def test_keep_home_keeps_the_new_home_and_says_where(self):
        result = self.run_script("--keep-home")
        self.assertEqual(result.returncode, 0, result.stderr)
        home = pathlib.Path(self.app_record()["home"])
        self.assertTrue((home / "Library" / "Caches" / "cache").exists())
        self.assertIn(str(home), result.stderr)
        self.assertEqual([p.resolve() for p in self.tmp.iterdir()], [home.resolve()])

    def test_keep_defaults_leaves_the_throwaway_settings_and_says_how_to_delete_them(self):
        result = self.run_script("--bundle-id", RUN + "kept", "--keep-defaults")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.prefs / (RUN + "kept.plist")).exists())
        self.assertEqual(self.calls("defaults"), [])
        self.assertIn("defaults delete co.caffeinatedcode.hermes.dev.run.kept", result.stderr)
        self.assert_own_settings_untouched()

    def test_byhost_settings_and_saved_state_of_the_throwaway_id_go_too(self):
        byhost = self.prefs / "ByHost"
        byhost.mkdir()
        mine = byhost / (RUN + "host.0A1B2C3D-0000-1111-2222-333344445555.plist")
        mine.write_text("x")
        other = byhost / (RUN + "host.other.0A1B2C3D-0000-1111-2222-333344445555.plist")
        other.write_text("x")
        state = self.home / "Library" / "Saved Application State" / (RUN + "host.savedState")
        state.mkdir(parents=True)
        result = self.run_script("--bundle-id", RUN + "host")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(mine.exists())
        self.assertTrue(other.exists(), "another domain that starts with the same id stays")
        self.assertFalse(state.exists())

    def test_a_terminated_run_stops_the_app_and_cleans_up(self):
        process = subprocess.Popen(
            ["bash", str(SCRIPT), "--app", str(self.app), "--bundle-id", RUN + "stopped"],
            env={**self.env, "FAKE_APP_SLEEP": "30"}, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        deadline = time.monotonic() + 20
        while not self.record.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertTrue(self.record.exists(), "the app started")
        process.send_signal(signal.SIGTERM)
        process.communicate(timeout=20)
        self.assertNotEqual(process.returncode, 0)
        self.assertEqual(pathlib.Path(str(self.record) + ".signal").read_text(), str(int(signal.SIGTERM)))
        self.assert_left_nothing(RUN + "stopped")


SHELL_APP = """#!/bin/sh
# Writes one setting the way the app would: to the domain of its own bundle id, through cfprefsd.
info="$(cd "$(dirname "$0")/.." && pwd)/Info.plist"
id="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$info")"
/usr/bin/defaults write "$id" probe -int 1
/usr/bin/defaults read "$id" probe >/dev/null || exit 9
printf '%s\\n%s\\n' "$id" "$CFFIXED_USER_HOME" > "$RECORD"
[ -f "$REAL_PREFS/$id.plist" ] && echo real >> "$RECORD"
[ -f "$CFFIXED_USER_HOME/Library/Preferences/$id.plist" ] && echo fixed >> "$RECORD"
exit 0
"""


@unittest.skipUnless(sys.platform == "darwin", "needs macOS: plutil, codesign and cfprefsd")
class OnAMac(unittest.TestCase):
    """The real tools: settings written under CFFIXED_USER_HOME land in the real home's Preferences,
    under the copy's throwaway id, and are gone after the run; Hermes Dev's own are left alone."""

    def test_settings_go_to_the_throwaway_domain_and_are_deleted_after(self):
        root = pathlib.Path(tempfile.mkdtemp(prefix="run-mac-dev-mac."))
        self.addCleanup(shutil.rmtree, root, ignore_errors=True)
        tmp = root / "tmp"
        tmp.mkdir()
        app = make_app(root, SHELL_APP)
        entitlements = root / "entitlements.plist"
        entitlements.write_bytes(
            b'<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
            b"<key>com.apple.security.get-task-allow</key><true/></dict></plist>\n")
        subprocess.run(["codesign", "--force", "--sign", "-", "--entitlements", str(entitlements), str(app)],
                       check=True, capture_output=True)
        real_prefs = pathlib.Path(os.path.expanduser("~/Library/Preferences"))
        # Only the file's metadata: its contents are the person's and never read.
        own = real_prefs / "co.caffeinatedcode.hermes.dev.plist"
        own_before = (own.stat().st_size, own.stat().st_mtime_ns) if own.exists() else None
        record = root / "record"
        bundle_id = f"co.caffeinatedcode.hermes.dev.run.selftest-{os.getpid()}"
        self.addCleanup(subprocess.run, ["defaults", "delete", bundle_id], capture_output=True)

        result = subprocess.run(
            ["bash", str(SCRIPT), "--app", str(app), "--bundle-id", bundle_id],
            env={**os.environ, "TMPDIR": str(tmp), "RECORD": str(record), "REAL_PREFS": str(real_prefs)},
            capture_output=True, text=True, timeout=120)

        if result.returncode == 9 and "Could not write domain" in result.stderr:
            # A sandboxed shell (an agent's, say) may not write settings at all; the run still
            # has to leave nothing behind.
            self.assertEqual(list(tmp.iterdir()), [])
            self.skipTest("cfprefsd refused the write: run this test outside a sandbox")
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = record.read_text().splitlines()
        self.assertEqual(lines[0], bundle_id)
        self.assertTrue(pathlib.Path(lines[1]).resolve().is_relative_to(tmp.resolve()))
        self.assertIn("real", lines, "cfprefsd writes to the real home, which is why the copy is renamed")
        self.assertNotIn("fixed", lines)
        self.assertFalse((real_prefs / (bundle_id + ".plist")).exists())
        gone = subprocess.run(["defaults", "read", bundle_id], capture_output=True)
        self.assertNotEqual(gone.returncode, 0, "the throwaway domain is deleted")
        self.assertEqual(list(tmp.iterdir()), [])
        own_after = (own.stat().st_size, own.stat().st_mtime_ns) if own.exists() else None
        self.assertEqual(own_before, own_after)
        with open(app / "Contents" / "Info.plist", "rb") as f:
            self.assertEqual(plistlib.load(f)["CFBundleIdentifier"], SOURCE_ID)
        verify = subprocess.run(["codesign", "--verify", "--strict", str(app)], capture_output=True)
        self.assertEqual(verify.returncode, 0, "the build itself keeps its signature")


# A Mach-O app that loads a framework from Contents/Frameworks, the way Hermes loads Sparkle.
FRAMEWORK_C = "int answer(void) { return 42; }\n"
LOADER_C = "int answer(void);\nint main(void) { return answer() == 42 ? 0 : 7; }\n"


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "needs macOS and a compiler")
class HardenedRuntimeOnAMac(unittest.TestCase):
    """A build signed with Hardened Runtime has library validation, which refuses an ad hoc
    framework. The copy is signed without it, so it loads the framework the script re-signed."""

    def test_a_hardened_build_still_loads_its_framework(self):
        root = pathlib.Path(tempfile.mkdtemp(prefix="run-mac-dev-hr."))
        self.addCleanup(shutil.rmtree, root, ignore_errors=True)
        tmp = root / "tmp"
        tmp.mkdir()
        app = make_app(root, "")
        contents = app / "Contents"
        framework = contents / "Frameworks" / "Answer.framework"
        framework.mkdir(parents=True)
        with open(framework / "Info.plist", "wb") as f:
            plistlib.dump({"CFBundleIdentifier": "co.caffeinatedcode.answer", "CFBundleExecutable": "Answer",
                           "CFBundlePackageType": "FMWK"}, f)
        (root / "answer.c").write_text(FRAMEWORK_C)
        (root / "main.c").write_text(LOADER_C)
        build = [
            ["xcrun", "clang", "-dynamiclib", "-o", str(framework / "Answer"), str(root / "answer.c"),
             "-install_name", "@rpath/Answer.framework/Answer"],
            ["xcrun", "clang", "-o", str(contents / "MacOS" / "Hermes"), str(root / "main.c"),
             str(framework / "Answer"), "-Wl,-rpath,@executable_path/../Frameworks"],
        ]
        for command in build:
            compiled = subprocess.run(command, capture_output=True, text=True)
            if compiled.returncode != 0:
                self.skipTest("no working C compiler: " + compiled.stderr.strip()[:200])
        # Signed the way Xcode signs the Debug build: the framework first, then the app with the
        # runtime flag. A team signature isn't needed: an ad hoc framework fails either way.
        subprocess.run(["codesign", "--force", "--sign", "-", str(framework)], check=True, capture_output=True)
        subprocess.run(["codesign", "--force", "--sign", "-", "--options", "runtime", str(app)],
                       check=True, capture_output=True)
        hardened = subprocess.run([str(contents / "MacOS" / "Hermes")], capture_output=True, text=True)
        self.assertNotEqual(hardened.returncode, 0, "library validation refuses the ad hoc framework")
        self.assertIn("Library not loaded", hardened.stderr)

        bundle_id = f"co.caffeinatedcode.hermes.dev.run.hrtest-{os.getpid()}"
        self.addCleanup(subprocess.run, ["defaults", "delete", bundle_id], capture_output=True)
        result = subprocess.run(["bash", str(SCRIPT), "--app", str(app), "--bundle-id", bundle_id],
                                env={**os.environ, "TMPDIR": str(tmp)}, capture_output=True, text=True,
                                timeout=120)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("Library not loaded", result.stderr)
        self.assertEqual(list(tmp.iterdir()), [], "the copy and its home are removed")
        details = subprocess.run(["codesign", "-dv", str(app)], capture_output=True, text=True)
        self.assertIn("runtime", details.stderr, "the build itself keeps its signature")


if __name__ == "__main__":
    unittest.main()
