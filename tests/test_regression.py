import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REGRESSION = ROOT / "dev" / "regression"

FEATURES_HEADER = "feature\trule\thow\tresult\tevidence\n"
CONFIG = {
    "script": "dev/regression.sh",
    "steps": "tests,rig,script",
    "marketplace": False,
    "owner_only": [{"what": "Bluetooth audio", "why": "No Bluetooth stack", "owner": "Checks it on a phone"}],
}


def git(cwd, *args):
    return subprocess.run(
        ["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args],
        cwd=cwd, capture_output=True, text=True, check=True,
    ).stdout.strip()


class RegressionTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.repo = self.tmp / "repo"
        self.repo.mkdir()
        git(self.repo, "init", "-q")
        (self.repo / "README").write_text("x\n")
        (self.repo / "dev").mkdir()
        (self.repo / "dev" / "regression.json").write_text(json.dumps(CONFIG))
        git(self.repo, "add", "README", "dev/regression.json")
        git(self.repo, "commit", "-q", "-m", "init")
        self.sha = git(self.repo, "rev-parse", "HEAD")
        self.output = self.tmp / "output"
        self.out = self.tmp / "record"
        self.issues = self.tmp / "issues.json"
        self.issues.write_text("[]")
        self.output.mkdir()
        self.write_sandbox()
        self.write_rig()
        self.write_features([
            ("Panel answers over IPC", "answers", "dev/rig ipc status", "pass", "ipc-status.log"),
            ("Upgrade", "keeps settings", "live tag", "not yet", "not automated"),
        ])

    def write_sandbox(self, exit_code=0, results=True):
        rows = [{"step": "unit-model", "exit": exit_code, "seconds": 3, "oom_killed": False,
                 "timed_out": False, "stdout_bytes": 10, "note": ""}] if results else []
        summary = {"repo": "sceny/omarchy-devices", "sha": self.sha, "steps": ["tests"],
                   "harness": "develop", "oom_killed": False, "seconds": 3, "timeout": 3000,
                   "timed_out": False, "results": rows,
                   "passed": bool(rows) and exit_code == 0}
        (self.output / "summary.json").write_text(json.dumps(summary))

    def write_rig(self, rig_result="pass", recap=False):
        rig = self.output / "rig-ci" / "rig"
        rig.mkdir(parents=True, exist_ok=True)
        lines = f"rig summary for test-rig\nmanifest  pass\ncold-install  {rig_result}\n"
        if recap:
            lines += f"cold-install  {rig_result}\n"
        (rig / "summary.txt").write_text(lines + "1 passed, 0 failed\n")

    def write_features(self, rows):
        text = FEATURES_HEADER + "".join("\t".join(row) + "\n" for row in rows)
        script = self.output / "script"
        script.mkdir(exist_ok=True)
        (script / "features.tsv").write_text(text)

    def run_regression(self, *extra, sha=None):
        return subprocess.run(
            ["python3", str(REGRESSION), sha or self.sha, "--from-output", str(self.output),
             "--out", str(self.out), "--owner-issues", str(self.issues), "--harness", "pr", *extra],
            cwd=self.repo, capture_output=True, text=True,
        )

    def record(self):
        return (self.out / "regression-record.md").read_text()

    def test_all_pass_and_nothing_not_yet_exits_zero(self):
        self.write_features([("Panel answers over IPC", "answers", "dev/rig ipc status", "pass", "ipc-status.log")])
        done = self.run_regression()
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("**PASS**", self.record())

    def test_not_yet_row_exits_two(self):
        done = self.run_regression()
        self.assertEqual(done.returncode, 2, done.stderr)
        self.assertIn("NOT PASS", self.record())

    def test_planted_fail_row_exits_one(self):
        self.write_features([
            ("Panel answers over IPC", "answers", "dev/rig ipc status", "fail", "ipc-status.log"),
            ("Upgrade", "keeps settings", "live tag", "not yet", "not automated"),
        ])
        done = self.run_regression()
        self.assertEqual(done.returncode, 1, done.stderr)
        self.assertIn("1 fail", self.record())

    def test_the_record_shows_the_planted_failure_caught(self):
        done = self.run_regression()
        self.assertEqual(done.returncode, 2, done.stderr)
        row = next(line for line in self.record().splitlines() if line.startswith("| Planted failure |"))
        self.assertIn("| pass |", row)

    def test_a_planted_fixture_that_is_not_caught_exits_one(self):
        harness = self.tmp / "harness" / "dev"
        (harness / "fixtures" / "regression").mkdir(parents=True)
        shutil.copy(REGRESSION, harness / "regression")
        (harness / "fixtures" / "regression" / "planted-features.tsv").write_text(
            FEATURES_HEADER + "Planted\trule\thow\tpass\tplanted-features.tsv\n")
        done = subprocess.run(
            ["python3", str(harness / "regression"), self.sha, "--from-output", str(self.output),
             "--out", str(self.out), "--owner-issues", str(self.issues), "--harness", "pr"],
            cwd=self.repo, capture_output=True, text=True,
        )
        self.assertEqual(done.returncode, 1, done.stderr)
        self.assertIn("| Planted failure |", self.record())
        self.assertIn("| fail |", self.record())

    def test_look_row_does_not_change_the_exit_status(self):
        self.write_features([
            ("Panel answers over IPC", "answers", "dev/rig ipc status", "pass", "ipc-status.log"),
            ("Section headers", "one height", "dev/rig screenshot", "look", "headers-open.png"),
        ])
        done = self.run_regression()
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("1 to look at", self.record())

    def test_unknown_result_value_counts_as_fail(self):
        self.write_features([("Panel answers over IPC", "answers", "dev/rig ipc status", "ok", "ipc-status.log")])
        done = self.run_regression()
        self.assertEqual(done.returncode, 1, done.stderr)

    def test_failing_sandbox_unit_exits_one(self):
        self.write_sandbox(exit_code=1)
        done = self.run_regression()
        self.assertEqual(done.returncode, 1, done.stderr)

    def test_failing_rig_check_exits_one(self):
        self.write_rig(rig_result="FAIL")
        done = self.run_regression()
        self.assertEqual(done.returncode, 1, done.stderr)

    def test_missing_sandbox_summary_exits_one(self):
        (self.output / "summary.json").unlink()
        done = self.run_regression()
        self.assertEqual(done.returncode, 1, done.stderr)
        self.assertIn("no summary.json", self.record())

    def test_missing_script_features_exits_one(self):
        (self.output / "script" / "features.tsv").unlink()
        done = self.run_regression()
        self.assertEqual(done.returncode, 1, done.stderr)

    def test_a_rig_recap_repeats_a_check_once(self):
        self.write_rig(recap=True)
        done = self.run_regression()
        self.assertEqual(done.returncode, 2, done.stderr)
        self.assertEqual(self.record().count("| Rig: cold-install |"), 1)

    def test_a_failing_rig_recap_line_fails_the_check(self):
        rig = self.output / "rig-ci" / "rig" / "summary.txt"
        rig.write_text(rig.read_text() + "cold-install  FAIL exit=1\n")
        done = self.run_regression()
        self.assertEqual(done.returncode, 1, done.stderr)

    def test_a_commit_without_config_exits_one(self):
        (self.repo / "dev" / "other").write_text("x\n")
        git(self.repo, "add", "dev/other")
        git(self.repo, "rm", "-q", "dev/regression.json")
        git(self.repo, "commit", "-q", "-m", "drop config")
        done = self.run_regression(sha=git(self.repo, "rev-parse", "HEAD"))
        self.assertEqual(done.returncode, 1)
        self.assertIn("has no dev/regression.json", done.stderr)

    def drop_dev(self):
        git(self.repo, "rm", "-q", "-r", "dev")
        git(self.repo, "commit", "-q", "-m", "a main-based candidate has no dev/")
        return git(self.repo, "rev-parse", "HEAD")

    def assert_harness_config(self, sha):
        summary = json.loads((self.output / "summary.json").read_text())
        summary["base"] = "b" * 40
        (self.output / "summary.json").write_text(json.dumps(summary))
        done = self.run_regression("--harness", "develop", sha=sha)
        self.assertEqual(done.returncode, 2, done.stderr)
        # The harness is this tree: a checkout names its commit, a tree without
        # .git (the sandbox's copy) cannot.
        head = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "HEAD"], capture_output=True, text=True)
        harness = head.stdout.strip()
        at = (f"[{harness[:7]}](https://github.com/sceny/omarchy-devices/commit/{harness})"
              if head.returncode == 0 else "its commit unknown")
        self.assertIn(f"- Configuration: `dev/regression.json` and `dev/regression.sh` from the harness, "
                      f"{at}: the checks are develop's, as the sandbox's `dev/`", self.record())
        owner_only = json.loads((ROOT / "dev" / "regression.json").read_text())["owner_only"]
        self.assertIn(f"| {owner_only[0]['what']} |", self.record())
        self.assertNotIn("| Bluetooth audio | No Bluetooth stack |", self.record())

    def test_a_candidate_without_dev_is_read_with_the_harness_config(self):
        self.assert_harness_config(self.drop_dev())

    def test_a_candidate_with_dev_on_develops_harness_is_read_with_the_harness_config(self):
        # A candidate cut before a check was added is judged by it all the same.
        self.assert_harness_config(self.sha)

    def test_the_harness_config_upgrades_from_the_live_tag(self):
        config = json.loads((ROOT / "dev" / "regression.json").read_text())
        self.assertEqual(config.get("upgrade_from"), "live-tag")

    def test_the_script_measures_the_upgrade_when_the_run_has_the_live_tag(self):
        text = (ROOT / "dev" / "regression.sh").read_text()
        measured, unmeasured = text.split("if [[ -n ${SANDBOX_BASE:-} ]]; then\n")[1].split("\nelse\n", 1)
        for row in ("Upgrade from the live tag", "Firewall rules across the upgrade"):
            with self.subTest(row=row):
                self.assertIn(f'measured "{row}"', measured)
                self.assertIn(f'not_yet "{row}"', unmeasured.split("\nfi\n")[0])
        body = text.split("upgrade_from_live_tag() {")[1].split("\n}\n")[0]
        to_live = 'dev/rig upgrade --tree "$SANDBOX_BASE"'
        # `dev/rig sync` removes and adds the plugin, which empties its shell.json
        # entry: the live tag comes in as an update does, which keeps it.
        code = "\n".join(line for line in body.splitlines() if not line.lstrip().startswith("#"))
        self.assertNotIn("dev/rig sync", code)
        # The sandbox image has no diffutils: a cmp or diff fails the row.
        script = "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))
        self.assertIsNone(re.search(r"(^|[\s|;&({])(cmp|diff)\s", script, re.M))
        self.assertLess(body.index(to_live), body.index("dev/rig upgrade || return 1"))
        # A live tag that does not load on this shell (v0.8.5 on Qt 6.12) still
        # upgrades: the setting carried is made before it is installed, and the
        # live tag's files are checked to be the ones installed.
        self.assertLess(body.index("dev/rig ipc fold notifications"), body.index(to_live))
        self.assertIn(f"if {to_live}; then", body)
        self.assertIn('"$SANDBOX_BASE/manifest.json"', body.split(f"if {to_live}; then")[1].split("\n    fi\n")[0])
        rig = (ROOT / "dev" / "rig").read_text()
        self.assertIn("rig_tree_option upgrade", rig.split("cmd_upgrade() {")[1].split("\n}\n")[0])
        # A stopped upgrade puts the candidate back, installed and running, for the rows after it.
        self.assertIn("upgraded=1", body)
        after = measured.split("firewall_kept", 1)[1]
        self.assertIn("if [[ $upgraded != 1 ]]", after)
        self.assertIn("dev/rig sync && dev/rig restart-shell", after)
        rig = (ROOT / "dev" / "rig").read_text()
        self.assertIn("rig_tree_option sync", rig.split("cmd_sync() {")[1].split("\n}\n")[0])

    def test_a_candidate_with_dev_names_its_own_config(self):
        self.run_regression()
        self.assertIn("- Configuration: `dev/regression.json` and `dev/regression.sh` from the candidate",
                      self.record())

    def test_a_candidate_without_dev_on_its_own_harness_exits_one(self):
        done = self.run_regression("--harness", "pr", sha=self.drop_dev())
        self.assertEqual(done.returncode, 1)
        self.assertIn("has no dev/", done.stderr)

    def test_another_plugin_without_dev_exits_one(self):
        done = self.run_regression("--repo", "sceny/omarchy-paperclipai", sha=self.drop_dev())
        self.assertEqual(done.returncode, 1)
        self.assertIn("has no dev/", done.stderr)

    def test_a_config_with_a_wrong_type_exits_one(self):
        (self.repo / "dev" / "regression.json").write_text(json.dumps({**CONFIG, "marketplace": "no"}))
        git(self.repo, "commit", "-q", "-am", "bad type")
        done = self.run_regression(sha=git(self.repo, "rev-parse", "HEAD"))
        self.assertEqual(done.returncode, 1)
        self.assertIn("needs marketplace, a bool", done.stderr)

    def test_an_owner_issue_is_listed_without_changing_the_status(self):
        self.write_features([("Panel answers over IPC", "answers", "dev/rig ipc status", "pass", "ipc-status.log")])
        self.issues.write_text(json.dumps([
            {"number": 7, "title": "Check the bar", "url": "https://github.com/sceny/omarchy-devices/issues/7"}]))
        done = self.run_regression()
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("[#7 Check the bar](https://github.com/sceny/omarchy-devices/issues/7)", self.record())
        self.assertIn("| Bluetooth audio | No Bluetooth stack | Checks it on a phone |", self.record())

    def run_with_gh(self, script, *extra):
        """The regression with gh replaced by script, reading the owner issues itself."""
        bin_dir = self.tmp / "bin"
        bin_dir.mkdir(exist_ok=True)
        (bin_dir / "gh").write_text(f"#!/bin/sh\necho \"$*\" >> {self.tmp / 'gh-calls'}\n{script}")
        (bin_dir / "gh").chmod(0o755)
        env = dict(os.environ, PATH=f"{bin_dir}:{os.environ['PATH']}")
        return subprocess.run(
            ["python3", str(REGRESSION), self.sha, "--out", str(self.out), "--harness", "pr", *extra],
            cwd=self.repo, capture_output=True, text=True, env=env,
        )

    def test_owner_issues_are_read_through_gh_and_kept_with_the_record(self):
        self.write_features([("Panel answers over IPC", "answers", "dev/rig ipc status", "pass", "ipc-status.log")])
        listed = [{"number": 7, "title": "Check the bar", "url": "https://github.com/sceny/omarchy-devices/issues/7"}]
        done = self.run_with_gh(f"echo '{json.dumps(listed)}'\n", "--from-output", str(self.output))
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("[#7 Check the bar](https://github.com/sceny/omarchy-devices/issues/7)", self.record())
        self.assertNotIn("Owner setup issues", self.record())
        self.assertEqual(json.loads((self.out / "owner-issues.json").read_text()), listed)
        calls = (self.tmp / "gh-calls").read_text()
        self.assertIn("issue list --repo sceny/omarchy-devices --label needs-owner-setup --state open", calls)

    def test_a_gh_without_login_stops_the_run_before_the_sandbox(self):
        done = self.run_with_gh(
            "echo 'To get started with GitHub CLI, please run:  gh auth login' >&2\nexit 4\n")
        self.assertEqual(done.returncode, 1, done.stderr)
        self.assertIn("cannot list the needs-owner-setup issues", done.stderr)
        self.assertIn("gh auth login", done.stderr)
        self.assertIn("--owner-issues FILE", done.stderr)
        self.assertNotIn("sandbox run", done.stderr)
        self.assertFalse((self.out / "regression-record.md").exists())

    def use_upgrade_config(self):
        config = dict(CONFIG, upgrade_from="live-tag")
        (self.repo / "dev" / "regression.json").write_text(json.dumps(config))
        git(self.repo, "commit", "-q", "-am", "upgrade")
        self.sha = git(self.repo, "rev-parse", "HEAD")
        self.write_features([("Panel answers over IPC", "answers", "dev/rig ipc status", "pass", "ipc-status.log")])

    def test_an_upgrade_run_without_a_base_exits_one(self):
        self.use_upgrade_config()
        self.write_sandbox()
        r = self.run_regression()
        self.assertEqual(r.returncode, 1, r.stderr)
        self.assertIn("| Upgrade base |", self.record())
        self.assertIn("summary.json names no base", self.record())

    def test_an_upgrade_run_with_its_base_names_it(self):
        self.use_upgrade_config()
        self.write_sandbox()
        summary = json.loads((self.output / "summary.json").read_text())
        summary["base"] = "b" * 40
        (self.output / "summary.json").write_text(json.dumps(summary))
        r = self.run_regression()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("- Upgrade from: [bbbbbbb](https://github.com/sceny/omarchy-devices/commit/" + "b" * 40 + ")", self.record())

    def test_a_config_without_upgrade_has_no_base_row(self):
        r = self.run_regression()
        self.assertNotIn("Upgrade base", self.record())
        self.assertNotIn("Upgrade from:", self.record())

    def test_an_unknown_upgrade_from_exits_one(self):
        config = dict(CONFIG, upgrade_from="v0.1.0")
        (self.repo / "dev" / "regression.json").write_text(json.dumps(config))
        git(self.repo, "commit", "-q", "-am", "bad")
        r = self.run_regression(sha=git(self.repo, "rev-parse", "HEAD"))
        self.assertEqual(r.returncode, 1)
        self.assertIn("upgrade_from", r.stderr)

    def test_a_bad_base_exits_one(self):
        r = self.run_regression("--base", "v0.3.0")
        self.assertEqual(r.returncode, 1)
        self.assertIn("--base must be 40", r.stderr)

    def test_bad_sha_exits_one(self):
        done = subprocess.run(
            ["python3", str(REGRESSION), "not-a-sha", "--from-output", str(self.output),
             "--out", str(self.out)],
            cwd=self.repo, capture_output=True, text=True,
        )
        self.assertEqual(done.returncode, 1)
        self.assertIn("40 lowercase hex", done.stderr)

    def write_versions(self, quickshell="0.3.2-15", qt="6.12.1-1"):
        self.write_features([("Panel answers over IPC", "answers", "dev/rig ipc status", "pass", "ipc-status.log")])
        (self.output / "script" / "versions.txt").write_text(
            f"Quickshell 0.3.2, revision 2b4501a\nquickshell {quickshell}\nqt6-base {qt}\n")
        shipped = self.tmp / "shipped.json"
        shipped.write_text(json.dumps({"quickshell": "0.3.2-15", "qt6-base": "6.12.1-1"}))
        return shipped

    def test_the_versions_omarchy_ships_pass_and_sit_beside_the_run(self):
        done = self.run_regression("--shipped", str(self.write_versions()))
        self.assertEqual(done.returncode, 0, done.stderr)
        record = self.record()
        self.assertIn("| Versions as Omarchy ships them |", record)
        self.assertIn("| qt6-base | 6.12.1-1 | 6.12.1-1 | same |", record)
        self.assertIn("| quickshell | 0.3.2-15 | 0.3.2-15 | same |", record)

    def test_a_version_omarchy_does_not_ship_fails_and_is_marked(self):
        done = self.run_regression("--shipped", str(self.write_versions(qt="6.11.0-1")))
        self.assertEqual(done.returncode, 1, done.stderr)
        record = self.record()
        self.assertIn("| qt6-base | 6.11.0-1 | 6.12.1-1 | **differs** |", record)
        self.assertIn("qt6-base 6.11.0-1 (Omarchy ships 6.12.1-1)", record)

    def test_a_run_without_a_package_version_fails_the_versions_row(self):
        shipped = self.write_versions()
        (self.output / "script" / "versions.txt").write_text("qt6-base 6.12.1-1\n")
        done = self.run_regression("--shipped", str(shipped))
        self.assertEqual(done.returncode, 1, done.stderr)
        self.assertIn("no version for quickshell", self.record())

    def test_a_run_that_recorded_no_versions_has_no_versions_row(self):
        self.run_regression()
        self.assertNotIn("Versions as Omarchy ships them", self.record())


class RegressionScript(unittest.TestCase):
    """What dev/regression.sh measures, read from its text (it runs only in the sandbox)."""

    text = (ROOT / "dev" / "regression.sh").read_text()

    def body(self, name):
        return self.text.split(f"\n{name}() {{\n")[1].split("\n}\n")[0]

    def test_section_headers_fold_every_section_with_no_toast(self):
        body = self.body("header_shots")
        self.assertIn(".sections[]", body)
        self.assertIn('fold_to "$key" true', body)
        self.assertIn('fold_to "$key" false', body)
        self.assertNotIn("fold_notifications", self.text)
        for shot in ("headers-folded.png", "headers-open.png", "headers-open-$key.png"):
            with self.subTest(shot=shot):
                before = body.split(shot)[0].rsplit("dev/rig screenshot", 1)[0]
                self.assertIn("clear_toasts", before.rsplit("fold_to", 1)[1])
        self.assertIn("notifications dismissAll", self.body("clear_toasts"))

    def test_the_fold_is_read_from_the_viewed_devices_own_entry(self):
        persist = self.body("settings_persist")
        self.assertNotIn("any(", persist)
        self.assertIn("viewed_folded notifications", persist)
        self.assertIn("dev/rig ipc tabs", self.body("viewed_device"))
        self.assertIn("$e.devices[$id].collapsed", self.body("folded_in"))

    def folded(self, shell, many, device):
        path = Path(tempfile.mkdtemp()) / "shell.json"
        path.write_text(json.dumps(shell))
        done = subprocess.run(
            ["bash", "-c", f"folded_in() {{\n{self.body('folded_in')}\n}}\nfolded_in \"$@\"", "folded_in",
             str(path), "notifications", many, device],
            capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stderr)
        return done.stdout.strip()

    def test_the_folded_entry_is_the_viewed_devices(self):
        """folded_in on shell.json shapes: two devices, one, and a profile with no folds of its own."""
        if shutil.which("jq") is None:
            self.skipTest("jq is not installed")
        entry = {"id": "sceny.devices", "collapsed": {},
                 "devices": {"a": {"collapsed": {"notifications": True}}, "b": {"collapsed": {}}, "c": {}}}
        shell = {"bar": {"layout": {"right": [{"id": "clock"}, entry]}}, "plugins": [{"id": "sceny.devices"}]}
        for many, device, want in (("true", "a", "true"), ("true", "b", "false"),
                                   ("true", "c", "false"), ("false", "-", "false")):
            with self.subTest(flat="open", many=many, device=device):
                self.assertEqual(self.folded(shell, many, device), want)
        entry["collapsed"] = {"notifications": True}
        for many, device, want in (("false", "-", "true"), ("true", "b", "false"), ("true", "c", "true")):
            with self.subTest(flat="folded", many=many, device=device):
                self.assertEqual(self.folded(shell, many, device), want)

    def test_the_first_runs_continue_is_measured(self):
        self.assertIn('measured "First run: Continue"', self.text)
        body = self.body("cold_continue")
        for step in ("pressSetting 0", "wtype -k Return", "PASSWORD #", "addDevice", "ASKED-AGAIN"):
            with self.subTest(step=step):
                self.assertIn(step, body)
        look = self.text.split('look "First-run card"')[1].split("\n\n")[0]
        self.assertNotIn("password", look)

    def test_a_candidate_without_the_first_run_card_is_not_yet_not_a_fail(self):
        """A candidate cut from main before the first-run card opens on this computer's checks:
        its Continue is not yet checked, never a fail; a candidate with the card is measured."""
        gate = "if grep -q '^function readyRows' Model.js; then"
        self.assertIn(gate, self.text)
        # The harness judges any candidate's Model.js, so it never reads one here:
        # the gate is run on both shapes, and tests/model.test.js holds Model.js to
        # the declaration the gate greps.
        test = gate.removeprefix("if ").removesuffix("; then")
        for text, has in (("function readyRows(checks) {\n", True), ("function deviceSetup(o) {\n", False),
                          ("  function readyRows(checks) {\n", False)):
            with self.subTest(text=text), tempfile.TemporaryDirectory() as d:
                (Path(d) / "Model.js").write_text(text)
                self.assertEqual(subprocess.run(["bash", "-c", test], cwd=d).returncode == 0, has)
        with_card, without = self.text.split(gate)[1].split("\nfi\n")[0].split("\nelse\n")
        self.assertIn('measured "First run: Continue"', with_card)
        self.assertIn('not_yet "First run: Continue"', without)
        self.assertNotIn("measured", without)

    def test_each_open_header_is_shot_on_its_own(self):
        """The open page can run past the screen's edge: each section is shot open alone (#713)."""
        body = self.body("header_shots")
        alone = body.split('headers-open.png"')[1]
        self.assertIn('fold_to "$key" true', alone.split('headers-open-$key.png')[0])
        self.assertIn('headers-open-$key.png', alone)
        self.assertIn("headers-open-<section>.png", self.text.split('look "Section headers"')[1].split("\nelse")[0])

    def test_the_versions_are_recorded_as_pacman_names_them(self):
        self.assertIn("pacman -Q quickshell qt6-base", self.body("versions_recorded"))
        row = self.text.split('measured "Versions recorded"')[1].split("versions_recorded")[0]
        self.assertIn("pacman -Q quickshell qt6-base", row)


if __name__ == "__main__":
    unittest.main()
