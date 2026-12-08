"""dev/loaded-code: the functions the files declare against the functions the
running shell lists. The shell's `ipc show` is replaced by a file, or `qs` by a
fake that selects shells as quickshell 0.3 does."""

import importlib.machinery
import importlib.util
import json
import os
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "dev", "loaded-code")

QML = """Item {
  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.go() }
    function status(): string { return JSON.stringify({a: 1}) }
    function newOne(): string { return "x" }
  }
  function notIpc(): void {}
}
"""

SHOW = """target other
  function open(): void
target sceny.test
  function open(): void
  function status(): string
"""


def run(qml, show):
    with tempfile.TemporaryDirectory() as d:
        open(os.path.join(d, "manifest.json"), "w").write(json.dumps({"id": "sceny.test"}))
        open(os.path.join(d, "Panel.qml"), "w").write(qml)
        shown = os.path.join(d, "show.txt")
        open(shown, "w").write(show)
        env = dict(os.environ, LOADED_CODE_SHOW_CMD=f"cat {shown}")
        return subprocess.run(["python3", SCRIPT, d], env=env, capture_output=True, text=True)


class LoadedCode(unittest.TestCase):
    def test_older_running_code_is_reported(self):
        done = run(QML, SHOW)
        self.assertEqual(done.returncode, 1)
        self.assertIn("newOne", done.stdout)
        self.assertNotIn("notIpc", done.stdout)

    def test_matching_code(self):
        done = run(QML.replace("    function newOne(): string { return \"x\" }\n", ""), SHOW)
        self.assertEqual(done.returncode, 0, done.stdout)

    def test_removed_function_is_reported(self):
        done = run(QML.replace("newOne", "status"), SHOW)
        self.assertEqual(done.returncode, 0, done.stdout)
        done = run(QML.replace("    function status(): string { return JSON.stringify({a: 1}) }\n", "")
                   .replace("    function newOne(): string { return \"x\" }\n", ""), SHOW)
        self.assertEqual(done.returncode, 1)
        self.assertIn("no longer have: status", done.stdout)

    def test_missing_target(self):
        done = run(QML, "target other\n  function open(): void\n")
        self.assertEqual(done.returncode, 2)


# quickshell 0.3's selection, as measured on a rig's shell (#723): `-p` (with
# or without -n) and `--id` see only shells on the caller's display
# ("wayland/$WAYLAND_DISPLAY", "unk" with none set) unless `--any-display`;
# `--pid` sees every shell. A miss exits 255 with this text on stdout.
FAKE_QS = r"""#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
shells = json.load(open(os.environ["FAKE_QS_SHELLS"]))
show = open(os.environ["FAKE_QS_SHOW"]).read()
if "--pid" in args:
    pid = int(args[args.index("--pid") + 1])
    hits = [s for s in shells if s["pid"] == pid]
else:
    here = "wayland/" + os.environ["WAYLAND_DISPLAY"] if os.environ.get("WAYLAND_DISPLAY") else "unk"
    hits = [s for s in shells if s["display"] == here or "--any-display" in args]
    if not hits:
        sys.stdout.write('No running instances for "/usr/share/omarchy/shell/shell.qml"  present on the '
                         f'current display "{here}"\n')
        if shells:
            sys.stdout.write("Some instances on other displays match:\n")
            for s in shells:
                sys.stdout.write(f" - {s['id']} ({s['display']})\n")
        sys.exit(255)
if not hits:
    sys.exit(255)
sys.stdout.write(show)
"""


def run_qs(shells, wayland_display, qml=QML.replace("    function newOne(): string { return \"x\" }\n", "")):
    with tempfile.TemporaryDirectory() as d:
        open(os.path.join(d, "manifest.json"), "w").write(json.dumps({"id": "sceny.test"}))
        open(os.path.join(d, "Panel.qml"), "w").write(qml)
        bin_dir = os.path.join(d, "bin")
        os.mkdir(bin_dir)
        qs = os.path.join(bin_dir, "qs")
        open(qs, "w").write(FAKE_QS)
        os.chmod(qs, 0o755)
        open(os.path.join(d, "shells.json"), "w").write(json.dumps(shells))
        open(os.path.join(d, "show.txt"), "w").write(SHOW)
        env = {k: v for k, v in os.environ.items() if k not in ("LOADED_CODE_SHOW_CMD", "WAYLAND_DISPLAY")}
        env.update(PATH=bin_dir + os.pathsep + env.get("PATH", ""), OMARCHY_PATH="/usr/share/omarchy",
                   FAKE_QS_SHELLS=os.path.join(d, "shells.json"), FAKE_QS_SHOW=os.path.join(d, "show.txt"))
        if wayland_display:
            env["WAYLAND_DISPLAY"] = wayland_display
        by_pid = subprocess.run([qs, "ipc", "--pid", str(shells[0]["pid"]), "show"] if shells else ["true"],
                                env=env, capture_output=True, text=True)
        return by_pid, subprocess.run(["python3", SCRIPT, d], env=env, capture_output=True, text=True)


ONE = [{"id": "aaaa1111", "pid": 4938, "display": "wayland/wayland-1"}]


class DefaultFindsTheShell(unittest.TestCase):
    """The default command reads every shell the `--pid` form reads, or says
    why not and what to run (#723)."""

    def test_same_display(self):
        by_pid, done = run_qs(ONE, "wayland-1")
        self.assertEqual(by_pid.returncode, 0)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)

    def test_no_display_set(self):
        # an agent's run, ssh, cron: no WAYLAND_DISPLAY, and quickshell sees "unk"
        by_pid, done = run_qs(ONE, None)
        self.assertEqual(by_pid.returncode, 0, "the --pid form reads the shell")
        self.assertEqual(done.returncode, 0, "the default misses a shell the --pid form reads:\n"
                         + done.stdout + done.stderr)
        self.assertIn("aaaa1111", done.stderr)

    def test_another_display(self):
        by_pid, done = run_qs(ONE, "wayland-9")
        self.assertEqual(by_pid.returncode, 0)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)

    def test_several_shells_elsewhere_are_named_not_guessed(self):
        shells = ONE + [{"id": "bbbb2222", "pid": 5000, "display": "wayland/wayland-2"}]
        by_pid, done = run_qs(shells, None)
        self.assertEqual(by_pid.returncode, 0)
        self.assertEqual(done.returncode, 2)
        self.assertIn("WAYLAND_DISPLAY=wayland-1 dev/loaded-code", done.stderr)
        self.assertIn("WAYLAND_DISPLAY=wayland-2 dev/loaded-code", done.stderr)
        self.assertIn('current display "unk"', done.stderr)

    def test_no_shell(self):
        _, done = run_qs([], None)
        self.assertEqual(done.returncode, 2)
        self.assertIn("cannot read the running shell", done.stderr)


if __name__ == "__main__":
    unittest.main()
