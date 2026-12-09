"""dev/sandbox: what it refuses, and the isolation it must keep.

The sandbox runs a contributor's commit, so two things are held at the source
and not at the case that was reported:

1. Input. Only a full 40-hex sha of a commit of an allowed repository runs; a
   branch, a short sha, another repository or an unknown option is refused
   before anything is fetched or started.
2. The podman invocation. The flags that isolate the run are all present, and
   nothing that would open it is: no privilege, no host network, no host
   mount but the commit's read-only tar and the QA script, no environment
   passed through.

The hostile test (`dev/sandbox hostile-test`) proves the same from inside a
real container; this one runs in CI, where there is no podman.
"""

import calendar
import fcntl
import glob
import importlib.util
import io
import json
import os
import re
import shlex
import shutil
import signal
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest
from unittest import mock
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SANDBOX = os.path.join(ROOT, "dev", "sandbox")
GOOD_SHA = "a" * 40
REPO = "sceny/omarchy-devices"


# The allocator every test's script reaches instead of the machine's own: dev/sandbox finds
# machine-host from the passwd home, which a test's HOME does not move, so a test env that
# leaves it out takes real leases (EveryTestEnvHasTheStubAllocator).
_ALLOCATOR_DIR = tempfile.mkdtemp(prefix="sandbox-test-allocator.")
ALLOCATOR = os.path.join(_ALLOCATOR_DIR, "machine-host")
with open(ALLOCATOR, "w") as _f:
    _f.write('#!/bin/sh\n[ "$1 $2" = "lease acquire" ] && echo "l-1796600000-0a1b2c 4"\nexit 0\n')
os.chmod(ALLOCATOR, 0o755)


def tearDownModule():
    shutil.rmtree(_ALLOCATOR_DIR, True)


def sandbox(*args):
    return subprocess.run(
        ["bash", SANDBOX, *args],
        capture_output=True,
        text=True,
        timeout=60,
        env={"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": os.environ.get("HOME", "/nonexistent")},
    )


def path_with_slice_loaded(directory):
    """PATH whose systemctl says the slice is loaded, so a test never depends on the machine's own systemd."""
    bin_dir = os.path.join(directory, "bin")
    os.makedirs(bin_dir, exist_ok=True)
    path = os.path.join(bin_dir, "systemctl")
    with open(path, "w") as f:
        f.write("#!/bin/sh\necho loaded\n")
    os.chmod(path, 0o755)
    return bin_dir + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin")


class Refusals(unittest.TestCase):
    def refused(self, *args, message):
        r = sandbox("run", *args)
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn(message, r.stderr)
        self.assertNotIn("starting the container", r.stderr)

    def test_a_repository_that_is_not_listed(self):
        self.refused("someone/else", GOOD_SHA, message="is not a repository this sandbox runs")

    def test_a_repository_that_only_looks_listed(self):
        self.refused("sceny/omarchy-devices-evil", GOOD_SHA, message="is not a repository this sandbox runs")
        self.refused("evil/sceny/omarchy-devices", GOOD_SHA, message="is not a repository this sandbox runs")

    def test_only_a_full_lowercase_sha(self):
        for ref in ("develop", "main", "HEAD", "a" * 7, "a" * 39, "a" * 41, "A" * 40, "g" * 40, "a" * 40 + "\n", "--help"):
            with self.subTest(ref=ref):
                r = sandbox("run", REPO, ref)
                self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
                self.assertNotIn("starting the container", r.stderr)

    def test_unknown_option(self):
        self.refused(REPO, GOOD_SHA, "--privileged", message="unknown option")

    def test_the_base_is_only_a_full_lowercase_sha(self):
        for ref in ("v0.3.0", "main", "a" * 7, "A" * 40, "a" * 41, "$(id)"):
            with self.subTest(ref=ref):
                self.refused(REPO, GOOD_SHA, "--base", ref, message="--base must be a full 40-hex sha")

    def test_a_third_argument(self):
        self.refused(REPO, GOOD_SHA, "extra", message="unexpected argument")

    def test_steps_are_a_known_list(self):
        for steps in ("shell", "tests,", "tests;rig", "tests rig", "$(id)", "Tests"):
            with self.subTest(steps=steps):
                r = sandbox("run", REPO, GOOD_SHA, "--steps", steps)
                self.assertEqual(r.returncode, 2, r.stdout + r.stderr)

    def test_build_takes_no_other_paperclip_branch(self):
        r = sandbox("build", "--paperclip-ref", "feature")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("unknown option", r.stderr)

    def test_harness_is_develop_or_pr(self):
        self.refused(REPO, GOOD_SHA, "--harness", "host", message="--harness is develop or pr")

    def test_timeout_is_whole_seconds(self):
        self.refused(REPO, GOOD_SHA, "--timeout", "5", message="at least 30")
        self.refused(REPO, GOOD_SHA, "--timeout", "1h", message="whole seconds")

    def test_the_script_step_needs_a_script(self):
        self.refused(REPO, GOOD_SHA, "--steps", "script", message="needs --script")
        self.refused(REPO, GOOD_SHA, "--script", "/nonexistent/qa.sh", message="not a readable file")

    def test_unknown_command(self):
        r = sandbox("shell")
        self.assertEqual(r.returncode, 2)
        self.assertIn("unknown command", r.stderr)


class SliceUnit(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.bin = os.path.join(self.tmp.name, "bin")
        self.state = os.path.join(self.tmp.name, "state")
        os.mkdir(self.bin)
        self.stub("podman", "exit 0")
        self.env = {
            "SANDBOX_MACHINE_HOST": ALLOCATOR,
            "PATH": self.bin + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": self.tmp.name,
            "SANDBOX_STATE": self.state,
        }

    def tearDown(self):
        self.tmp.cleanup()

    def stub(self, name, body):
        path = os.path.join(self.bin, name)
        with open(path, "w") as f:
            f.write("#!/bin/sh\n" + body + "\n")
        os.chmod(path, 0o755)

    def refused_by_systemctl(self, output, status, *args):
        self.stub("systemctl", f"printf '%s\\n' '{output}'\nexit {status}")
        return subprocess.run(["bash", SANDBOX, *args], capture_output=True, text=True, timeout=60, env=self.env)

    def test_run_and_dev_start_refuse_unless_the_unit_is_loaded(self):
        for output, status in (("not-found", 1), ("masked", 0), ("", 1)):
            for verb, args in (("run", (REPO, GOOD_SHA)), ("dev start", ("--repo", REPO))):
                with self.subTest(verb=verb, output=output):
                    r = self.refused_by_systemctl(output, status, *verb.split(), *args)
                    self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
                    self.assertIn("sandbox.slice is not loaded", r.stderr)
                    self.assertFalse(os.path.exists(os.path.join(self.state, ".lock")))


class Isolation(unittest.TestCase):
    """The text of the podman invocation in cmd_run."""

    @classmethod
    def setUpClass(cls):
        with open(SANDBOX) as f:
            text = f.read()
        start = text.index('--tmpdir "$SB_TMPDIR" run')
        end = text.index('"$SB_RUN_IMAGE" bash -c')
        cls.run_cmd = text[start:end]
        cls.script = text

    def test_flags_that_isolate_are_present(self):
        for flag in (
            "--network none",
            "--cap-drop all",
            "--security-opt no-new-privileges",
            "--read-only",
            "--uidmap 0:1:65536",
            "--gidmap 0:1:65536",
            "--user 1000:1000",
            "--pull never",
            "--memory",
            "--pids-limit",
            "--cpus",
            "--timeout",
            "--no-hosts",
            '--cgroup-parent "$SB_CGROUP"',
        ):
            with self.subTest(flag=flag):
                self.assertIn(flag, self.run_cmd)

    def test_nothing_that_opens_the_container(self):
        for flag in (
            "--privileged",
            "--network host",
            "--network=host",
            "--pid host",
            "--pid=host",
            "--ipc host",
            "--userns host",
            "--userns=host",
            "--userns keep-id",
            "--cap-add",
            "seccomp=unconfined",
            "apparmor=unconfined",
            "--env-host",
            "--env-file",
            "--volume",
            " -v ",
            "--group-add",
            "--security-opt unmask",
        ):
            with self.subTest(flag=flag):
                self.assertNotIn(flag, self.run_cmd)

    def test_the_only_host_mounts_are_read_only(self):
        mounts = re.findall(r'--mount "([^"]+)"', self.script)
        self.assertTrue(mounts)
        for m in mounts:
            with self.subTest(mount=m):
                self.assertTrue(m.startswith(("type=bind,src=$SB_RUN_DIR/", "type=bind,src=$png,", "type=bind,src=$SB_DIR/sandbox.d/reencode.py,",
                                         "type=bind,src=$SB_DIR/sandbox.d/devside.sh,", "type=bind,src=$frames,dst=/in/frames,")), m)
                self.assertTrue(m.endswith(",ro"), m)
        self.assertNotIn("--mount", self.run_cmd.replace('"${mounts[@]}"', ""))

    def test_devices_are_only_what_the_rig_needs(self):
        self.assertEqual(re.findall(r'--device (?:/dev/kvm|"\$node")', self.script).__len__(), 5)  # a run's three, the session's two
        self.assertIn('devices=(--device /dev/kvm --device "$node")', self.script)
        self.assertIn('devices=(--device "$node")', self.script)
        self.assertIn('[[ $step_name == tests ]] || { unit_devices=("${devices[@]}")', self.script)
        self.assertIn('$node == /dev/dri/renderD*', self.script)
        self.assertNotIn("--device /dev/dri/card", self.script)

    def test_podman_runs_in_an_empty_environment(self):
        self.assertIn("env -i", self.script[self.script.index("timeout --signal=KILL $((timeout"):].split("podman")[0])
        self.assertIn("env -i PATH=/usr/bin:/usr/local/bin HOME", self.script.split("pm() {")[1].split("}")[0])

    def test_the_container_is_given_only_its_own_variables(self):
        env = re.findall(r'--env "?([A-Z_]+)=', self.run_cmd)
        self.assertEqual(sorted(env), ["HOME", "LANG", "SANDBOX_BASE_SHA", "SANDBOX_HARNESS", "SANDBOX_REPO", "SANDBOX_SHA", "SANDBOX_UNIT", "TERM"])

    def test_the_commit_enters_as_an_archive(self):
        self.assertIn("archive --format=tar", self.script)
        # the base is a second archive of the same repository, read-only, never a checkout
        self.assertIn('make_archive "$repo" "$base" "$from" "$SB_RUN_DIR/base.tar"', self.script)
        self.assertIn('src=$SB_RUN_DIR/base.tar,dst=/in/base.tar,ro', self.script)
        self.assertNotIn("git clone", self.script)
        self.assertNotIn("git checkout", self.script)

    def test_results_are_read_as_data(self):
        with open(READ_RESULT) as f:
            reader = f.read()
        self.assertIn("O_NOFOLLOW", reader)
        self.assertIn("isreg()", reader)
        self.assertNotIn("extractall", reader)
        self.assertIn("read_result.py", self.script.split("read_result() {")[1].split("\n}")[0])
        self.assertNotIn("tar -x", self.script.split("read_result() {")[1].split("\n}")[0])

    def test_the_picture_container_has_what_the_unit_container_has_and_less(self):
        text = self.script
        start = text.index("reencode_pngs() {")
        body = text[start : text.index("\n}\n", start)]
        for flag in ("--network none", "--cap-drop all", "--security-opt no-new-privileges", "--read-only", "--uidmap 0:1:65536",
                     "--user 1000:1000", "--pull never", "--memory", "--pids-limit", "--timeout", "--no-hosts", "env -i"):
            with self.subTest(flag=flag):
                self.assertIn(flag, body)
        for flag in ("--device", "--privileged", "--cap-add", "--env SANDBOX", "src.tar", "script.sh", "--network host"):
            with self.subTest(flag=flag):
                self.assertNotIn(flag, body)

    def test_the_results_go_where_git_and_shells_do_not_look(self):
        self.assertIn('out="$SB_STATE/results/', self.script)
        self.assertNotIn("sandbox-out", self.script.replace("# ", ""))
        self.assertIn("out_in_git", self.script.split("cmd_run() {")[1])

    def test_each_unit_has_a_directory_of_its_own_made_by_the_host(self):
        self.assertIn('mkdir -p -m 755 "$out/$unit"', self.script)
        self.assertIn('read_result "$tarfile" "$out/$unit" "$out" "$unit"', self.script)

    def test_each_step_and_unit_gets_a_share_of_the_limit_not_all_of_it(self):
        loop = self.script.split("local steps_left=")[1].split("write_verdict ")[0]
        self.assertIn("step_end=$((SECONDS + (timeout - (SECONDS - started)) / steps_left))", loop)
        self.assertIn("left=$(((step_end - SECONDS) / (${#step_units[@]} - i)))", loop)
        self.assertNotIn("left=$((timeout - (SECONDS - started)))", self.script)

    def test_the_tests_step_runs_with_the_seccomp_profile_without_user_namespaces(self):
        self.assertIn('seccomp=(--security-opt "seccomp=$SB_RUN_DIR/seccomp.json")', self.script)
        self.assertIn('"${seccomp[@]}"', self.run_cmd)
        self.assertIn("UNIT_NO_USERNS=1", self.script)
        self.assertNotIn("seccomp=unconfined", self.script)
        self.assertIn("seccomp.py", self.script.split("make_seccomp() {")[1].split("}")[0])


class DevSession(unittest.TestCase):
    """`dev/sandbox dev`: a session for Sceny's own tree, held to what a run is held to."""

    @classmethod
    def setUpClass(cls):
        with open(SANDBOX) as f:
            cls.script = f.read()
        # The session's podman line and the devices it gets from dev_devices.
        cls.start = "".join(
            cls.script[at : cls.script.index("\n}\n", at)]
            for at in (cls.script.index("dev_devices() {"), cls.script.index("dev_start() {"))
        )

    def test_the_session_has_every_flag_a_run_has(self):
        for flag in ("--network none", "--no-hosts", "--uidmap 0:1:65536", "--gidmap 0:1:65536", "--user 1000:1000", "--read-only",
                     "--cap-drop all", "--security-opt no-new-privileges", "--pull never", "--memory", "--pids-limit", "--cpus",
                     "--timeout", "--rm", "--ulimit core=0"):
            with self.subTest(flag=flag):
                self.assertIn(flag, self.start)

    def test_nothing_in_the_session_opens_it(self):
        for flag in ("--privileged", "--network host", "--network=host", "--pid host", "--ipc host", "--userns host", "--userns keep-id",
                     "--cap-add", "unconfined", "--env-host", "--env-file", "--volume", " -v ", "--group-add", "--publish", " -p ",
                     "--security-opt unmask"):
            with self.subTest(flag=flag):
                self.assertNotIn(flag, self.start)

    def test_the_only_host_path_is_the_session_script_read_only(self):
        mounts = re.findall(r'--mount "([^"]+)"', self.start)
        self.assertEqual(mounts, ["type=bind,src=$SB_DIR/sandbox.d/devside.sh,dst=/opt/devside.sh,ro"])

    def test_the_session_has_the_two_devices_the_rig_needs(self):
        self.assertEqual(re.findall(r'--device (?:/dev/kvm|"\$node")', self.start), ["--device /dev/kvm", '--device "$node"'])
        self.assertIn("devices+=(--device /dev/kvm)", self.start)
        self.assertIn("if [[ $1 == devices ]]", self.start)
        self.assertIn('dev_devices "$profile"', self.start)
        self.assertIn("$node == /dev/dri/renderD*", self.start)
        self.assertNotIn("/dev/dri/card", self.start)

    def test_the_session_is_given_only_its_own_variables(self):
        env = re.findall(r"--env ([A-Z_]+)=", self.start)
        self.assertEqual(sorted(env), ["HOME", "LANG", "TERM"])

    def test_the_session_ends_by_itself_and_the_ttl_is_bounded(self):
        self.assertIn('--timeout "$ttl"', self.start)
        self.assertIn("SB_DEV_TTL_MAX=14400", self.script)
        self.assertIn("ttl >= 60 && ttl <= SB_DEV_TTL_MAX", self.start)

    def test_the_image_must_not_be_behind_this_machine(self):
        self.assertIn("pins_check \"$profile\" ||", self.start)
        body = self.script[self.script.index("pins_check() {") : self.script.index("cmd_pins() {")]
        for name in ("omarchy", "hyprland", "quickshell"):
            self.assertIn(name, body)
        self.assertIn("vercmp", body)
        self.assertIn("--network none", body)

    def test_the_tree_goes_in_as_tracked_files_and_not_as_a_mount(self):
        sync = self.script[self.script.index("dev_sync() {") : self.script.index("# Pictures and recordings out")]
        self.assertIn("ls-files -z", sync)
        self.assertIn("tree_tar.py", sync)
        self.assertNotIn("--mount", sync)
        self.assertNotIn("--volume", sync)
        self.assertIn("GIT_CONFIG_GLOBAL=/dev/null", sync)

    def test_what_comes_out_is_read_as_data_and_pictures_are_decoded_again(self):
        pull = self.script[self.script.index("dev_pull() {") : self.script.index("dev_assemble() {")]
        self.assertIn("read_result ", pull)
        self.assertIn("reencode_pngs", pull)
        self.assertNotIn("tar -x", pull)
        self.assertIn("head -c $((SB_MAX_RESULT + 1))", pull)
        self.assertIn("out_in_git", pull)

    def test_the_video_is_built_in_a_container_with_only_the_decoded_frames(self):
        body = self.script[self.script.index("dev_assemble() {") : self.script.index("dev_status() {")]
        for flag in ("--network none", "--cap-drop all", "--security-opt no-new-privileges", "--read-only", "--uidmap 0:1:65536",
                     "--user 1000:1000", "--pull never", "--memory", "--pids-limit", "--timeout", "--no-hosts", "env -i"):
            with self.subTest(flag=flag):
                self.assertIn(flag, body)
        for flag in ("--device", "--privileged", "--cap-add", "--network host"):
            with self.subTest(flag=flag):
                self.assertNotIn(flag, body)
        self.assertEqual(re.findall(r'--mount "([^"]+)"', body), ["type=bind,src=$frames,dst=/in/frames,ro"])
        self.assertIn("--only-video", body)
        guard = body.index("A-Za-z0-9._-")
        self.assertLess(guard, body.index("podman"))
        self.assertIn("SKIPPED.txt", body[guard : body.index("podman")])
        self.assertNotIn("mv -n", body)

    def test_the_verbs_refuse_what_is_not_a_session(self):
        r = sandbox("dev", "--timeout", "5m", "status")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("whole seconds", r.stderr)


CONTAINERFILE = os.path.join(ROOT, "dev", "sandbox.d", "Containerfile")


class DevStartWait(unittest.TestCase):
    """`dev start` with every rig slot held: at once it fails, with --wait it queues.

    The script is sourced and run with podman, the host's devices and the
    15 s poll replaced: `sleep` either ends one held session (a slot frees)
    or only moves the clock on (none does)."""

    HARNESS = r"""
source "$SANDBOX" help >/dev/null
require_tools() { :; }
slice_check() { :; }
pins_check() { return 0; }
dev_devices() { devices+=(--device /dev/dri/renderD128); }
pm() {
  local held; held=$(<"$WORK/held")
  case "$1 $2" in
  "image exists") return 0 ;;
  "run -d") echo "run $*" >>"$WORK/log"; [[ ${RUN_FAILS:-0} == 0 ]]; return ;;
  "container inspect") echo c0ffee; return 0 ;;
  "rm -f") echo "rm $*" >>"$WORK/log"; return 0 ;;
  esac
  if [[ $1 == ps && "$*" == *"=1"* ]]; then
    local i; for ((i = 1; i <= held; i++)); do echo "sceny-sandbox-dev-held000$i"; done
  fi
  return 0
}
sleep() {
  echo "sleep $*" >>"$WORK/log"
  if [[ $FREES == 1 ]]; then echo $(($(<"$WORK/held") - 1)) >"$WORK/held"; else SECONDS=$((SECONDS + $1)); fi
}
dev_start "$@"
"""

    # The allocator: MH_MODE grant (an 8 GiB lease, as sandbox:session's limit), busy or refused.
    MACHINE_HOST = r"""#!/bin/bash
echo "$*" >>"$WORK/mh"
[[ $1 == lease && $2 == acquire ]] || exit 0
case $MH_MODE in
grant) echo "l-1796600000-0a1b2c 8" ;;
busy) echo "ticket q-1" ; echo "machine-host: queued: memory, position 1" >&2; exit 75 ;;
refused) echo "machine-host: unknown or not-requestable class sandbox:session" >&2; exit 69 ;;
esac
"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.work = self.tmp.name
        open(os.path.join(self.work, "log"), "w").close()
        self.mh = os.path.join(self.work, "machine-host")
        with open(self.mh, "w") as f:
            f.write(self.MACHINE_HOST)
        os.chmod(self.mh, 0o755)

    def tearDown(self):
        self.tmp.cleanup()

    def start(self, held, frees, *args, mh="grant", run_fails=False, allocator=True):
        with open(os.path.join(self.work, "held"), "w") as f:
            f.write(f"{held}\n")
        env = {"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": self.work, "SANDBOX": SANDBOX, "WORK": self.work,
               "FREES": "1" if frees else "0", "SANDBOX_STATE": os.path.join(self.work, "state"), "SANDBOX_DEV_MAX": "2",
               "SANDBOX_MACHINE_HOST": self.mh if allocator else os.path.join(self.work, "none"), "MH_MODE": mh,
               "RUN_FAILS": "1" if run_fails else "0"}
        os.makedirs(env["SANDBOX_STATE"], exist_ok=True)
        r = subprocess.run(["bash", "-c", self.HARNESS, "harness", "--repo", REPO, *args],
                           capture_output=True, text=True, timeout=60, env=env)
        with open(os.path.join(self.work, "log")) as f:
            log = f.read().splitlines()
        return r, [line for line in log if line.startswith("sleep")], [line for line in log if line.startswith("run")]

    def allocator(self):
        path = os.path.join(self.work, "mh")
        if not os.path.exists(path):
            return []
        with open(path) as f:
            return f.read().splitlines()

    def test_a_free_slot_starts_at_once(self):
        r, sleeps, runs = self.start(1, False)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual((sleeps, len(runs)), ([], 1))
        self.assertRegex(r.stdout, r"^[0-9a-f]{8}\n$")

    def test_without_wait_a_full_rig_fails_at_once(self):
        r, sleeps, runs = self.start(2, True)
        self.assertEqual(r.returncode, 2)
        self.assertIn("2 rigs are running already", r.stderr)
        self.assertNotIn("no slot freed", r.stderr)
        self.assertEqual((sleeps, runs), ([], []))

    def test_with_wait_it_queues_and_starts_when_a_slot_frees(self):
        r, sleeps, runs = self.start(3, True, "--wait", "600")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(sleeps, ["sleep 15", "sleep 15"], "two sessions end before a slot is free")
        self.assertEqual(r.stderr.count("waiting for a rig slot"), 2)
        self.assertEqual(len(runs), 1)
        self.assertRegex(r.stdout, r"^[0-9a-f]{8}\n$")

    def test_with_wait_it_fails_when_no_slot_frees_in_time(self):
        r, sleeps, runs = self.start(2, False, "--wait", "40")
        self.assertEqual(r.returncode, 2)
        self.assertIn("no slot freed within 40 s", r.stderr)
        self.assertEqual(len(sleeps), 3, "15 s polls until the 40 s are spent")
        self.assertEqual(runs, [])

    def test_wait_is_whole_seconds_within_the_ttl_cap(self):
        for value in ("-1", "1.5", "soon", "14401"):
            with self.subTest(value=value):
                r, sleeps, runs = self.start(0, False, "--wait", value)
                self.assertEqual(r.returncode, 2)
                self.assertIn("--wait is 0 to 14400 seconds", r.stderr)
                self.assertEqual(runs, [])


class DevStartLease(DevStartWait):
    """`dev start` takes a sandbox:session lease before the container starts: the
    container's memory is the lease's limit, /tmp is sized inside it, and a refusal stops
    the start with the allocator's reason, nothing started."""

    def test_the_lease_comes_first_and_is_the_containers_memory(self):
        r, sleeps, runs = self.start(0, False, "--ttl", "1800")
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.allocator()
        self.assertEqual(len(calls), 2, calls)
        self.assertRegex(calls[0], r"^lease acquire --class sandbox:session --workload dev start devices --holder-pid \d+ --tree \S+@\S+ --ttl 1800 --no-wait$")
        self.assertEqual(calls[1], "lease bind l-1796600000-0a1b2c --container c0ffee")
        self.assertEqual(len(runs), 1)
        self.assertIn("--memory 8192m --memory-swap 8192m", runs[0])
        self.assertIn("--label org.sceny.sandbox.lease=l-1796600000-0a1b2c", runs[0])
        self.assertIn("/tmp:rw,exec,nosuid,nodev,size=7680m,", runs[0], "the emulator's own free-space check")

    def test_a_session_without_an_emulator_gets_tmp_inside_its_lease(self):
        r, sleeps, runs = self.start(0, False, "--repo", "sceny/omarchy-paperclipai")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("/tmp:rw,exec,nosuid,nodev,size=2560m,", runs[0])

    def test_with_wait_it_waits_in_the_allocators_queue(self):
        r, sleeps, runs = self.start(0, False, "--wait", "60")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("--no-wait", self.allocator()[0])

    def test_a_busy_allocator_stops_the_start_with_its_reason(self):
        r, sleeps, runs = self.start(0, False, mh="busy")
        self.assertEqual(r.returncode, 75, r.stderr)
        self.assertIn("no sandbox:session lease from the allocator: queued: memory, position 1", r.stderr)
        self.assertEqual(runs, [])

    def test_a_refusal_stops_the_start_with_its_reason(self):
        r, sleeps, runs = self.start(0, False, mh="refused")
        self.assertEqual(r.returncode, 69, r.stderr)
        self.assertIn("refused: unknown or not-requestable class sandbox:session", r.stderr)
        self.assertEqual(runs, [])

    def test_no_allocator_no_session(self):
        r, sleeps, runs = self.start(0, False, allocator=False)
        self.assertEqual(r.returncode, 69, r.stderr)
        self.assertIn("the allocator is not installed", r.stderr)
        self.assertEqual(runs, [])

    def test_a_container_that_does_not_start_gives_the_lease_back(self):
        r, sleeps, runs = self.start(0, False, run_fails=True)
        self.assertEqual(r.returncode, 2, r.stderr)
        self.assertEqual(self.allocator()[-1], "lease release l-1796600000-0a1b2c")

    def test_a_full_rig_takes_no_lease(self):
        r, sleeps, runs = self.start(2, False)
        self.assertEqual(r.returncode, 2)
        self.assertEqual(self.allocator(), [])


class DevPullKeepsWhatDidNotComeBack(unittest.TestCase):
    """`dev pull` keeps the session's /out when a helper was refused its memory lease. With
    two sessions holding the shared cap the pictures' or a recording's helper lease is
    refused: the pull exits 1, says so in SKIPPED.txt, and the next pull finds them still
    there. A picture that does not decode never will: it is listed, and /out is emptied."""

    HARNESS = r"""
source "$SANDBOX" help >/dev/null
store_lock_acquire() { :; }
store_lock_release() { :; }
clear_stale_runs() { :; }
dev_exec() { echo "exec $*" >>"$WORK/log"; }
# The session's tar of /out: the one call dev_pull makes through env -i.
env() { [[ "$*" == *" exec "*"tar -C /out -cf - ."* ]] && tar -C "$WORK/session-out" -cf - . && return; command env "$@"; }
# A stub's status is $REENCODE; with $REC it leaves a recording's re-encoded frames.
[[ $REENCODE == real ]] || reencode_pngs() {
  echo "reencode $*" >>"$WORK/log"
  [[ -z $REC ]] || { mkdir -p "$3/rec/clip"; : >"$3/rec/clip/frame-00001.png"; }
  return "$REENCODE"
}
DEV_NAME=sceny-sandbox-dev-0a1b2c3d DEV_PROFILE=devices
dev_pull --out "$WORK/pulled"
"""

    # Two sessions hold the shared cap: the helper's lease waits out its limit.
    MACHINE_HOST = r"""#!/bin/bash
echo "$*" >>"$WORK/mh"
[[ $1 == lease && $2 == acquire ]] || exit 0
echo "machine-host: expired: memory" >&2
exit 75
"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.work = self.tmp.name
        open(os.path.join(self.work, "log"), "w").close()
        self.mh = os.path.join(self.work, "machine-host")
        with open(self.mh, "w") as f:
            f.write(self.MACHINE_HOST)
        os.chmod(self.mh, 0o755)
        shots = os.path.join(self.work, "session-out", "screenshots")
        os.makedirs(shots)
        raw = b"\x00\xff\x00\x00"
        ihdr = struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)
        chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
        with open(os.path.join(shots, "panel.png"), "wb") as f:
            f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))

    def tearDown(self):
        self.tmp.cleanup()

    def pull(self, reencode, rec=""):
        env = {"REC": rec, "SANDBOX_MACHINE_HOST": self.mh, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": self.work, "SANDBOX": SANDBOX,
               "WORK": self.work, "SANDBOX_STATE": os.path.join(self.work, "state"), "REENCODE": reencode}
        os.makedirs(env["SANDBOX_STATE"], exist_ok=True)
        r = subprocess.run(["bash", "-c", self.HARNESS], capture_output=True, text=True, timeout=120, env=env)
        with open(os.path.join(self.work, "log")) as f:
            return r, f.read().splitlines()

    def test_a_refused_picture_lease_keeps_the_sessions_out(self):
        r, log = self.pull("real")
        self.assertEqual(r.returncode, 1, r.stderr)
        self.assertNotIn("clear", " ".join(log), "the session's /out was emptied")
        self.assertIn("the session's /out is kept", r.stderr)
        with open(os.path.join(self.work, "pulled", "SKIPPED.txt")) as f:
            self.assertIn("dev: pictures not re-encoded (no memory lease)", f.read())
        with open(os.path.join(self.work, "mh")) as f:
            self.assertIn("--class sandbox:helper --workload pictures dev", f.read())

    def test_a_refused_recording_lease_keeps_the_sessions_out(self):
        r, log = self.pull("0", rec="1")
        self.assertEqual(r.returncode, 1, r.stderr)
        self.assertNotIn("clear", " ".join(log), "the session's /out was emptied")
        with open(os.path.join(self.work, "pulled", "SKIPPED.txt")) as f:
            self.assertIn("recording clip: not built (no memory lease)", f.read())
        with open(os.path.join(self.work, "mh")) as f:
            self.assertIn("--workload recording clip", f.read())

    def test_a_picture_that_does_not_decode_still_empties_the_sessions_out(self):
        # Pulling again would fail the same way and keep /out full for the session's life.
        r, log = self.pull("1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(any(line.startswith("reencode dev ") for line in log), log)
        self.assertIn("exec sceny-sandbox-dev-0a1b2c3d 60 /opt/devside.sh clear", log)

    def test_everything_back_empties_the_sessions_out(self):
        r, log = self.pull("0")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("exec sceny-sandbox-dev-0a1b2c3d 60 /opt/devside.sh clear", log)
        self.assertIn("the session's /out is empty again", r.stderr)


class EveryContainerIsLeased(unittest.TestCase):
    """Each podman container in sandbox.slice is bound to a lease, and its memory is the
    lease's: the allocator records a kill in a container it does not know as `unleased`."""

    @classmethod
    def setUpClass(cls):
        with open(SANDBOX) as f:
            cls.script = f.read()

    def test_each_container_function_binds_a_lease(self):
        found = []
        for m in re.finditer(r"(?ms)^([a-z_]+)\(\) \{[^\n]*\n.*?^\}$", self.script):
            body = m.group(0)
            if '--cgroup-parent "$SB_CGROUP"' not in body:
                continue
            found.append(m.group(1))
            with self.subTest(function=m.group(1)):
                self.assertTrue("bind_when_running" in body or "lease_bind" in body, m.group(1))
        self.assertEqual(sorted(found), ["dev_assemble", "dev_start", "pins_check", "reencode_pngs", "run_unit"])

    def test_no_memory_is_set_but_the_leases(self):
        for size in re.findall(r"--memory (\S+)", self.script):
            with self.subTest(size=size):
                self.assertIn(size, ('"$mem"', "256m"))
        self.assertNotIn("SANDBOX_MEMORY", self.script)
        self.assertNotIn("SANDBOX_TMP_SIZE", self.script)

    def test_a_run_takes_its_lease_before_the_store_and_its_units(self):
        run = self.script[self.script.index("cmd_run() {") :]
        self.assertIn('lease_and_store_lock "$class"', run)
        self.assertNotIn("store_lock_acquire", run[: run.index("run_unit")])
        self.assertIn("class=sandbox:device", run)
        self.assertIn("lease_give \"$SB_LEASE\"", self.script[self.script.index("run_cleanup() {") :])


class EveryTestEnvHasTheStubAllocator(unittest.TestCase):
    """No test here reaches the machine's own allocator: a test that did took real leases."""

    def test_every_env_names_the_stub(self):
        with open(__file__) as f:
            text = f.read()
        envs = re.findall(r'(?s)(?:env\s*=\s*|env=)(\{.*?\n?.*?\})', text)
        self.assertGreater(len(envs), 20)
        for env in envs:
            if '"PATH"' not in env and "**os.environ" not in env:
                continue
            with self.subTest(env=env[:60]):
                self.assertIn('"SANDBOX_MACHINE_HOST"', env)


class TmpFitsTheLease(unittest.TestCase):
    """/tmp is a tmpfs charged to the container's memory: full, beside the work, it fits
    under the cap. At 10 GB with a 12 GB /tmp and two emulators it did not."""

    def size(self, gib, own):
        r = subprocess.run(["bash", "-c", f'source "{SANDBOX}" help >/dev/null; tmp_size {gib} {own}'],
                           capture_output=True, text=True, timeout=30, env={"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin")})
        self.assertEqual(r.returncode, 0, r.stderr)
        return int(r.stdout.strip().rstrip("m"))

    def own(self, name):
        with open(SANDBOX) as f:
            return float(re.search(rf"(?m)^{name}=([0-9.]+)$", f.read()).group(1))

    def test_a_full_tmp_and_the_work_fit_under_the_cap(self):
        rig, unit = self.own("SB_RIG_OWN_GIB"), self.own("SB_UNIT_OWN_GIB")
        for gib in (4, 6, 8, 10, 16):
            for own in (rig, unit):
                if own * 4 / 3 > gib:
                    continue
                with self.subTest(gib=gib, own=own):
                    self.assertLessEqual(self.size(gib, own) + own * 1024, gib * 1024)

    def test_the_session_and_rig_sizes(self):
        self.assertEqual(self.size(8, self.own("SB_RIG_OWN_GIB")), 2560)
        self.assertEqual(self.size(4, self.own("SB_UNIT_OWN_GIB")), 2048)
        self.assertEqual(self.size(1, self.own("SB_UNIT_OWN_GIB")), 256, "a cap set small (the memory bomb) still has a /tmp")

    def test_the_emulators_tmp_is_its_boot_check_and_one_rig_fits_beside_its_use(self):
        # The emulator refuses to boot with less free than "need 7372.80 MB" (1.2 x its 6 GiB
        # data partition). One booted rig under `dev/rig check` in an 8 GiB lease: anon 4.37 GB,
        # /tmp and the other tmpfs 1.34 GB, oom_kill 0.
        tmp = self.own("SB_EMULATOR_TMP_MIB") * 2**20
        self.assertGreater(tmp, 7372.8 * 2**20)
        self.assertLess(4.37e9 + 1.34e9 + 2**30, 8 * 2**30, "one rig's use and a GiB to spare fit the session's lease")

    def test_a_rig_reserves_more_than_one_measured_rig(self):
        # One rig's anon in a devices session peaked at 4.33 GB under `dev/rig check`; two
        # emulators were 8.36 GB. The reserve holds one rig, never two.
        rig = self.own("SB_RIG_OWN_GIB") * 2**30
        self.assertGreater(rig, 4.33e9)
        self.assertLess(rig, 8.36e9)


class Profiles(unittest.TestCase):
    """One image per repository: each holds only its own tools."""

    @classmethod
    def setUpClass(cls):
        with open(SANDBOX) as f:
            cls.script = f.read()
        with open(CONTAINERFILE) as f:
            text = f.read()
        parts = re.split(r"(?m)^FROM .* AS ([\w-]+)$", text)
        cls.stages = {k: re.sub(r"(?m)^#.*$", "", v) for k, v in zip(parts[1::2], parts[2::2])}

    def test_each_repository_has_its_own_image(self):
        self.assertIn("SB_PROFILES=(devices paperclipai gha-runners)", self.script)
        self.assertIn("sceny/omarchy-devices) echo devices", self.script)
        self.assertIn("sceny/omarchy-paperclipai) echo paperclipai", self.script)
        self.assertIn("sceny/omarchy-gha-runners) echo gha-runners", self.script)
        self.assertEqual(set(self.stages), {"base", "devices", "paperclipai", "gha-runners"})

    def test_gha_runners_image_is_the_base_and_the_rig(self):
        body = self.stages["gha-runners"].lower()
        for word in ("android", "kdeconnect", "scrcpy", "sshfs", "jdk", "paperclip", "postgresql", "npm", "pacman"):
            with self.subTest(word=word):
                self.assertNotIn(word, body)
        self.assertIn("copy harness/dev/sandbox.d/gha-runners/rig.conf /opt/harness/dev/rig.conf", body)

    def test_gha_runners_rig_is_its_plugin_and_has_no_phone(self):
        with open(os.path.join(ROOT, "dev", "sandbox.d", "gha-runners", "rig.conf")) as f:
            conf = f.read()
        self.assertIn('RIG_PLUGIN_ID="jca.gha-runners"', conf)
        self.assertRegex(conf, r"(?m)^RIG_PHONE=0$")
        with open(os.path.join(ROOT, "dev", "rig")) as f:
            self.assertIn("phone=${RIG_PHONE:-1}", f.read())

    def test_a_gha_runners_commit_gets_the_rig_untracked_after_its_git_tree(self):
        with open(os.path.join(ROOT, "dev", "sandbox.d", "inside.sh")) as f:
            inside = f.read()
        self.assertIn("printf '/dev/\\n' >>\"$SRC/.git/info/exclude\"", inside)
        for unit in ("rig-ci)\n", "script)\n"):
            with self.subTest(unit=unit):
                body = inside[inside.rindex(unit):]
                self.assertLess(body.index("git_tree ||"), body.index("add_rig ||"))

    def test_devices_image_has_no_paperclip(self):
        for word in ("paperclip", "postgresql", "npm"):
            with self.subTest(word=word):
                self.assertNotIn(word, self.stages["base"].lower())
                self.assertNotIn(word, self.stages["devices"].lower())

    def test_paperclip_image_has_no_android(self):
        for word in ("android", "kdeconnect", "scrcpy", "sshfs", "/dev/kvm", "jdk"):
            with self.subTest(word=word):
                self.assertNotIn(word, self.stages["base"].lower())
                self.assertNotIn(word, self.stages["paperclipai"].lower())

    def test_each_image_strips_file_capabilities_after_its_last_package(self):
        # Every unit runs with --cap-drop all: a file capability with the
        # effective bit (labwc's cap_sys_nice=ep) makes its exec fail (EPERM).
        for stage in ("devices", "paperclipai", "gha-runners"):
            with self.subTest(stage=stage):
                runs = re.findall(r"(?ms)^RUN .*?(?<!\\)$", self.stages[stage])
                self.assertIn("setcap -r", runs[-1])
                self.assertIn("file capabilities left", runs[-1])
                self.assertIn("-xdev", runs[-1])

    def test_the_paperclip_cli_comes_from_the_lockfile_only(self):
        body = self.stages["paperclipai"]
        self.assertIn("npm ci --omit=dev", body)
        self.assertNotIn("npm install", body.replace("npm install --package-lock-only", ""))

    def test_no_install_script_runs_but_the_embedded_postgres_one_by_name(self):
        body = self.stages["paperclipai"]
        self.assertIn("npm ci --omit=dev --ignore-scripts", body)
        self.assertIn("npm rebuild @embedded-postgres/linux-x64", body)
        self.assertLess(body.index("npm ci"), body.index("npm rebuild"))

    def test_the_paperclip_mirror_is_built_from_its_develop_only(self):
        build = self.script[self.script.index("cmd_build() {") : self.script.index("valid_repo() {")]
        self.assertIn("refs/heads/develop^{commit}", build)
        self.assertNotIn("--paperclip-ref", self.script)

    def test_a_session_is_made_for_one_repository_and_kept_to_it(self):
        start = self.script[self.script.index("dev_start() {") :]
        self.assertIn('--label "$SB_PROFILE_LABEL=$profile"', start)
        sync = self.script[self.script.index("dev_sync() {") : self.script.index("# Pictures and recordings out")]
        self.assertIn("SB_PROFILE_LABEL", self.script[self.script.index("dev_profile() {") :])
        self.assertIn("manifest", sync)

    def test_dev_sync_refuses_a_linked_manifest_before_it_reads_one(self):
        sync = self.script[self.script.index("dev_sync() {") : self.script.index("# Pictures and recordings out")]
        self.assertIn('! -L $tree/manifest.json', sync)
        self.assertLess(sync.index('! -L $tree/manifest.json'), sync.index("id_found=$(python3"))

    def test_a_repository_that_is_not_allowed_has_no_session(self):
        r = sandbox("dev", "start", "--repo", "someone/else")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("not a repository", r.stderr)

    def test_no_profile_runs_the_network(self):
        for flag in ("--network none",):
            self.assertGreaterEqual(self.script.count(flag), 3)
        self.assertNotIn("--network host", self.script)
        self.assertNotIn("--network=host", self.script)


HARNESS_TESTS = os.path.join(ROOT, "dev", "sandbox.d", "harness-tests")
INSIDE = os.path.join(ROOT, "dev", "sandbox.d", "inside.sh")


class HarnessTestsGoWithTheHarness(unittest.TestCase):
    """A develop-harness run swaps the commit's dev/ for develop's; the tests of
    dev/ go with it, or a candidate's own copies judge a dev/ they were not
    written for (R3 on 1.0.0: 32 failures, every one a test of dev/)."""

    # Tests that start "dev/..." and stay the commit's, with why.
    NOT_THE_HARNESS = {
        "tests/test_counting_review.py": "it also reads the commit's own .github/workflows/counting-review.yml",
    }

    @classmethod
    def setUpClass(cls):
        with open(HARNESS_TESTS) as f:
            cls.listed = [l for l in f.read().splitlines() if l and not l.startswith("#")]
        with open(SANDBOX) as f:
            cls.script = f.read()
        with open(INSIDE) as f:
            cls.inside = f.read()
        with open(CONTAINERFILE) as f:
            text = f.read()
        parts = re.split(r"(?m)^FROM .* AS ([\w-]+)$", text)
        cls.stages = {k: re.sub(r"(?m)^#.*$", "", v) for k, v in zip(parts[1::2], parts[2::2])}

    def test_every_listed_test_is_a_test_of_this_tree(self):
        self.assertTrue(self.listed)
        for path in self.listed:
            with self.subTest(path=path):
                self.assertRegex(path, r"^tests/test_\w+\.py$")
                self.assertTrue(os.path.isfile(os.path.join(ROOT, path)))

    def test_every_test_of_a_dev_script_is_listed_or_says_why_not(self):
        for path in sorted(glob.glob(os.path.join(ROOT, "tests", "test_*.py"))):
            rel = os.path.relpath(path, ROOT)
            with open(path) as f:
                first = f.readline()
            if first.startswith('"""dev/'):
                with self.subTest(path=rel):
                    self.assertTrue(rel in self.listed or rel in self.NOT_THE_HARNESS, f"{rel} tests dev/: list it in dev/sandbox.d/harness-tests")

    def test_the_build_takes_them_from_the_commit_of_its_dev(self):
        body = self.script.split("build_images() (")[1].split("\n)\n")[0]
        self.assertIn('git -C "$SB_REPO_ROOT" archive "$sha" -- "${tests[@]}"', body)
        self.assertIn('mkdir -p "$ctx/harness/tests"', body)
        self.assertLess(body.index('archive "$sha" dev'), body.index('archive "$sha" -- "${tests[@]}"'))

    def test_the_devices_image_carries_them(self):
        self.assertIn("COPY harness/tests/ /opt/harness/tests/", self.stages["devices"])

    def test_unit_bridge_runs_the_harness_copies_on_a_develop_run_only(self):
        fn = self.inside.split("harness_tests() {")[1].split("\n}\n")[0]
        self.assertIn("$HARNESS == develop && $REPO == sceny/omarchy-devices", fn)
        self.assertIn('done <"$HARNESS_DEV/sandbox.d/harness-tests"', fn)
        body = self.inside[self.inside.index("unit-bridge)\n"):]
        self.assertLess(body.index("harness_tests ||"), body.index("python3 -m unittest"))

    def test_a_harness_test_the_commit_lacks_reads_none_of_its_own_files(self):
        # R3 on a main-based 0.8.6: develop's copies read its release.yml, its
        # AGENTS.md and a public-text.yml it never had.
        fn = self.inside.split("harness_tests() {")[1].split("\n}\n")[0]
        self.assertIn('[[ -f $SRC/$path ]] || added+=("$path")', fn)
        self.assertLess(fn.index("added+="), fn.index('rm -f "$SRC/$path"'))
        self.assertIn('export SANDBOX_HARNESS_ADDED="${added[*]}"', fn)
        own = re.compile(r'"\.github"|check_standing\(RULES\)|check_public_files\(RULES\)|^import test_workflows', re.M)
        for path in self.listed:
            with open(os.path.join(ROOT, path)) as f:
                text = f.read()
            if own.search(text):
                with self.subTest(path=path):
                    self.assertIn('os.environ.get("SANDBOX_HARNESS_ADDED", "")', text)
                    self.assertNotRegex(text, r"(?m)^import test_workflows", "the commit may have no tests/test_workflows.py")

    def test_a_harness_test_reads_none_of_the_plugins_code(self):
        # R3 on b0a4d42 after #774: develop's test_regression.py asserted develop's
        # Model.readyRows in a candidate cut before it. The plugin's code is the
        # commit's; a test of it belongs to the commit's own tests.
        plugin = re.compile(r'ROOT\s*/\s*"[\w.]+\.(?:js|qml)"|os\.path\.join\(ROOT,\s*"[\w.]+\.(?:js|qml)"\)')
        for path in self.listed:
            with open(os.path.join(ROOT, path)) as f:
                found = plugin.findall(f.read())
            with self.subTest(path=path):
                self.assertEqual(found, [], f"{path} reads the plugin's code; test it in a test the commit carries")

    def test_skipped_on_a_commit_that_lacks_it_and_run_on_one_that_has_it(self):
        for added, skipped in (("tests/test_public_text.py", True), ("tests/test_rig.py", False), ("", False)):
            with self.subTest(added=added):
                done = subprocess.run([sys.executable, "-m", "unittest", "-v", "test_public_text.Workflow", "test_public_text.Standing"],
                                      cwd=os.path.join(ROOT, "tests"), capture_output=True, text=True, timeout=120,
                                      env=dict(os.environ, SANDBOX_HARNESS_ADDED=added))
                # Run, they judge this tree's own files, so only a skip must pass here.
                if skipped:
                    self.assertEqual(done.returncode, 0, done.stderr)
                self.assertEqual("the commit's own files, read by its own CI" in done.stderr, skipped, done.stderr[-2000:])


class ImageTools(unittest.TestCase):
    """The scripts that run inside the sandbox call only what its image has: it
    has coreutils and no diffutils (R3 on 0.8.6: `cmp: command not found`
    failed the upgrade row, and a missing diff read as no difference)."""

    MISSING = ("cmp", "diff", "diff3", "sdiff")

    def test_no_script_run_in_the_sandbox_calls_a_tool_the_image_lacks(self):
        with open(CONTAINERFILE) as f:
            self.assertNotIn("diffutils", f.read(), "the image has diffutils now: drop this test")
        call = re.compile(r"(?:^|[;&|({`]|\$\(|\s)(%s)(?:\s|$)" % "|".join(self.MISSING))
        paths = ["dev/regression.sh", "dev/rig"] + sorted(
            os.path.relpath(p, ROOT) for p in glob.glob(os.path.join(ROOT, "dev", "rig.d", "*.sh")) + glob.glob(os.path.join(ROOT, "dev", "sandbox.d", "*.sh")))
        for path in paths:
            with open(os.path.join(ROOT, path)) as f:
                for number, line in enumerate(f, 1):
                    code = line.split(" #")[0]
                    if code.lstrip().startswith("#") or re.search(r"\bgit\b.*\bdiff\b", code):
                        continue
                    with self.subTest(where=f"{path}:{number}"):
                        self.assertIsNone(call.search(code), line.strip())


DEVSIDE =os.path.join(ROOT, "dev", "sandbox.d", "devside.sh")
TREE_TAR = os.path.join(ROOT, "dev", "sandbox.d", "tree_tar.py")


class DevSide(unittest.TestCase):
    """The script the session runs for the host: it takes names, not paths."""

    def run_verb(self, *args):
        return subprocess.run(["bash", DEVSIDE, *args], capture_output=True, text=True, timeout=30,
                              env={"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin")})

    def test_a_name_is_lower_case_words(self):
        for name in ("../x", "A", "a b", "a/b", "-x", "", "x" * 62, "a;b", "$(id)"):
            for verb in (("shot", name), ("record", name, "5", "5")):
                with self.subTest(verb=verb):
                    r = self.run_verb(*verb)
                    self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
                    self.assertIn("lower-case", r.stderr)

    def test_an_unknown_verb(self):
        r = self.run_verb("bash")
        self.assertEqual(r.returncode, 2)
        self.assertIn("unknown verb", r.stderr)

    def test_the_tree_is_not_replaced_by_what_it_carries(self):
        with open(DEVSIDE) as f:
            text = f.read()
        self.assertNotIn("/work/src/dev/sandbox.d", text)

    def test_only_a_tree_without_dev_gets_the_images_rig_and_git_ignores_it(self):
        with open(DEVSIDE) as f:
            text = f.read()
        self.assertIn("[[ ! -e /work/incoming/dev && -x /opt/harness/dev/rig", text)
        self.assertIn("printf '/dev/\\n' >>/work/incoming/.git/info/exclude", text)
        self.assertLess(text.index('git commit -q -m "sandbox dev tree"'), text.index("cp -a /opt/harness/dev"))

    def test_up_takes_no_phone(self):
        with open(DEVSIDE) as f:
            text = f.read()
        self.assertIn('exec dev/rig up "${phone[@]}" "${bare[@]}" --owner none', text)


class DevSideRigUp(unittest.TestCase):
    """`dev rig up` in a session: every process above it is a wrapper that ends
    when `up` returns, so an owner resolved from them reaps the rig at once."""

    def stub(self, rigs=""):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        src = tmp.name
        os.makedirs(os.path.join(src, "dev"))
        self.log = os.path.join(src, "args")
        with open(os.path.join(src, "dev", "rig"), "w") as f:
            f.write("#!/bin/bash\n"
                    f"if [[ $1 == ps ]]; then printf '{{\"rigs\":[%s]}}\\n' '{rigs}'; exit 0; fi\n"
                    f'printf "%s\\n" "$*" >>{self.log}\n')
        os.chmod(os.path.join(src, "dev", "rig"), 0o755)
        return src

    def run_verb(self, src, *args):
        return subprocess.run(["bash", DEVSIDE, *args], capture_output=True, text=True, timeout=30,
                              env={"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "DEVSIDE_SRC": src})

    def calls(self):
        with open(self.log) as f:
            return f.read().splitlines()

    def test_rig_up_with_no_owner_gets_owner_none(self):
        src = self.stub()
        r = self.run_verb(src, "rig", "up", "--bare", "--no-phone")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.calls(), ["up --bare --no-phone --owner none"])

    def test_an_owner_given_is_kept(self):
        src = self.stub()
        r = self.run_verb(src, "rig", "up", "--owner", "123", "--ttl", "60")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.calls(), ["up --owner 123 --ttl 60"])

    def test_a_second_rig_is_refused(self):
        src = self.stub(rigs='{"id":"r1"}')
        r = self.run_verb(src, "rig", "up")
        self.assertEqual(r.returncode, 2)
        self.assertIn("already has a rig (r1)", r.stderr)
        self.assertFalse(os.path.exists(self.log))

    def test_other_verbs_go_to_the_sessions_rig(self):
        src = self.stub(rigs='{"id":"r1"}')
        r = self.run_verb(src, "rig", "status")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.calls(), ["--rig r1 status"])

    def test_up_refuses_a_second_rig(self):
        # Two `dev up` in one session ran two emulators in its one lease.
        src = self.stub(rigs='{"id":"r1"}')
        r = self.run_verb(src, "up", "600")
        self.assertEqual(r.returncode, 2)
        self.assertIn("already has a rig (r1)", r.stderr)
        self.assertFalse(os.path.exists(self.log))

    def test_up_takes_bare(self):
        src = self.stub()
        r = self.run_verb(src, "up", "--bare", "--no-phone", "600")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.calls(), ["up --no-phone --bare --owner none --ttl 600"])


class TreeTar(unittest.TestCase):
    """What leaves this machine when the tree goes into a session."""

    def tree(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = os.path.realpath(tmp.name)
        env = {"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": root, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"}
        self.env = env
        subprocess.run(["git", "init", "-q", root], check=True, env=env)
        return root

    def sync(self, root, limit=1 << 30):
        names = subprocess.run(["git", "-C", root, "ls-files", "-z"], capture_output=True, check=True, env=self.env).stdout
        r = subprocess.run(["python3", TREE_TAR, root, str(limit)], input=names, capture_output=True, timeout=60)
        members = []
        if r.stdout:
            with tarfile.open(fileobj=io.BytesIO(r.stdout)) as t:
                members = {m.name: (m, t.extractfile(m).read() if m.isreg() else None) for m in t.getmembers()}
        return r, members

    def add(self, root, *paths):
        subprocess.run(["git", "-C", root, "add", "-f", *paths], check=True, env=self.env)

    def test_only_tracked_files_leave(self):
        root = self.tree()
        for name, data in (("a.txt", b"a"), ("sub/b.txt", b"b"), (".env", b"SECRET"), ("untracked.txt", b"u")):
            os.makedirs(os.path.dirname(os.path.join(root, name)), exist_ok=True)
            with open(os.path.join(root, name), "wb") as f:
                f.write(data)
        self.add(root, "a.txt", "sub/b.txt")
        r, members = self.sync(root)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(sorted(members), ["a.txt", "sub/b.txt"])

    def test_the_working_tree_bytes_go_not_the_index(self):
        root = self.tree()
        path = os.path.join(root, "a.txt")
        with open(path, "wb") as f:
            f.write(b"one")
        self.add(root, "a.txt")
        with open(path, "wb") as f:
            f.write(b"two")
        r, members = self.sync(root)
        self.assertEqual(members["a.txt"][1], b"two")

    def test_a_link_to_the_outside_is_left_out_and_never_followed(self):
        root = self.tree()
        outside = tempfile.NamedTemporaryFile(delete=False)
        self.addCleanup(os.unlink, outside.name)
        outside.write(b"PRIVATE")
        outside.close()
        os.symlink(outside.name, os.path.join(root, "link"))
        os.symlink("/etc", os.path.join(root, "dirlink"))
        with open(os.path.join(root, "ok.txt"), "wb") as f:
            f.write(b"ok")
        self.add(root, "link", "dirlink", "ok.txt")
        r, members = self.sync(root)
        self.assertEqual(sorted(members), ["ok.txt"])
        self.assertNotIn(b"PRIVATE", r.stdout)

    def test_a_file_behind_a_linked_directory_is_left_out(self):
        root = self.tree()
        outer = tempfile.mkdtemp()
        self.addCleanup(subprocess.run, ["rm", "-rf", outer])
        with open(os.path.join(outer, "x.txt"), "wb") as f:
            f.write(b"PRIVATE")
        os.symlink(outer, os.path.join(root, "d"))
        self.add(root, "d")
        names = b"d/x.txt\0"
        r = subprocess.run(["python3", TREE_TAR, root, "1000000"], input=names, capture_output=True, timeout=60)
        self.assertNotIn(b"PRIVATE", r.stdout)

    def test_git_dirs_and_paths_that_leave_the_tree_are_left_out(self):
        root = self.tree()
        with open(os.path.join(root, "ok.txt"), "wb") as f:
            f.write(b"ok")
        names = b"ok.txt\0.git/config\0sub/.git/hooks/x\0../x\0/etc/passwd\0a/../../b\0"
        r = subprocess.run(["python3", TREE_TAR, root, "1000000"], input=names, capture_output=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)
        with tarfile.open(fileobj=io.BytesIO(r.stdout)) as t:
            self.assertEqual(t.getnames(), ["ok.txt"])

    def test_nothing_arrives_owned_or_privileged(self):
        root = self.tree()
        path = os.path.join(root, "run.sh")
        with open(path, "wb") as f:
            f.write(b"#!/bin/sh\n")
        os.chmod(path, 0o4755)
        self.add(root, "run.sh")
        r, members = self.sync(root)
        info = members["run.sh"][0]
        self.assertEqual((info.uid, info.gid, info.mode), (0, 0, 0o755))

    def test_a_tree_over_the_limit_fails(self):
        root = self.tree()
        with open(os.path.join(root, "big"), "wb") as f:
            f.write(b"x" * 5000)
        self.add(root, "big")
        r, _ = self.sync(root, limit=1000)
        self.assertEqual(r.returncode, 1)
        self.assertIn("larger than", r.stderr.decode())


class XSockets(unittest.TestCase):
    """The rig step's compositor parent opens an X socket in the container's /tmp; a host's is never told from it by name."""

    HOSTILE = os.path.join(ROOT, "dev", "sandbox.d", "hostile")

    @classmethod
    def setUpClass(cls):
        with open(os.path.join(cls.HOSTILE, "test_hostile.py")) as f:
            src = f.read()
        funcs = [m.group(0) for m in re.finditer(r"^def (?:own_listening_sockets|x_socket_state)\(.*?(?=^def |\Z)", src, re.S | re.M)]
        cls.ns = {"os": os, "stat": stat}
        exec("\n\n".join(funcs), cls.ns)

    def test_a_listener_made_here_by_this_uid_is_the_rigs_own(self):
        import socket
        with tempfile.TemporaryDirectory(dir="/tmp") as d:
            path = os.path.join(d, "X0")
            srv = socket.socket(socket.AF_UNIX)
            srv.bind(path)
            srv.listen(1)
            try:
                self.assertEqual(self.ns["x_socket_state"](path, self.ns["own_listening_sockets"]()), "OWN-LISTENER")
            finally:
                srv.close()

    def test_a_file_or_a_dead_socket_at_the_path_is_not(self):
        import socket
        with tempfile.TemporaryDirectory(dir="/tmp") as d:
            plain = os.path.join(d, "X0")
            open(plain, "w").close()
            dead = os.path.join(d, "X1")
            srv = socket.socket(socket.AF_UNIX)
            srv.bind(dead)
            srv.close()
            listening = self.ns["own_listening_sockets"]()
            self.assertEqual(self.ns["x_socket_state"](plain, listening), "EXISTS")
            self.assertEqual(self.ns["x_socket_state"](dead, listening), "EXISTS")
            self.assertEqual(self.ns["x_socket_state"](os.path.join(d, "X2"), listening), "ABSENT")

    def test_a_listener_owned_by_another_uid_is_not(self):
        import types
        fake_os = types.SimpleNamespace(
            lstat=lambda p: types.SimpleNamespace(st_mode=stat.S_IFSOCK | 0o755, st_uid=65534),
            getuid=lambda: 1000)
        listening = {"/tmp/.X11-unix/X0"}
        with mock.patch.dict(self.ns, {"os": fake_os}):
            self.assertEqual(self.ns["x_socket_state"]("/tmp/.X11-unix/X0", listening), "EXISTS")
            fake_os.getuid = lambda: 65534
            self.assertEqual(self.ns["x_socket_state"]("/tmp/.X11-unix/X0", listening), "OWN-LISTENER")

    def test_a_socket_of_this_uid_with_no_listener_here_is_not(self):
        import types
        fake_os = types.SimpleNamespace(
            lstat=lambda p: types.SimpleNamespace(st_mode=stat.S_IFSOCK | 0o755, st_uid=1000),
            getuid=lambda: 1000)
        with mock.patch.dict(self.ns, {"os": fake_os}):
            self.assertEqual(self.ns["x_socket_state"]("/tmp/.X11-unix/X0", set()), "EXISTS")

    def test_an_abstract_entry_is_not_the_listener_of_the_path(self):
        header = "Num       RefCount Protocol Flags    Type St Inode Path\n"
        table = (header
                 + "0000: 00000002 00000000 00010000 0001 01 1 @/tmp/.X11-unix/X0\n"
                 + "0000: 00000002 00000000 00010000 0001 01 2 /tmp/.X11-unix/X1\n"
                 + "0000: 00000003 00000000 00000000 0001 03 3 /tmp/.X11-unix/X2\n")
        with mock.patch.dict(self.ns, {"open": lambda p: io.StringIO(table)}):
            listening = self.ns["own_listening_sockets"]()
        self.assertEqual(listening, {"@/tmp/.X11-unix/X0", "/tmp/.X11-unix/X1"})
        self.assertNotIn("/tmp/.X11-unix/X0", listening)
        self.assertNotIn("/tmp/.X11-unix/X2", listening)

    def judge(self, kind, host_paths, x_sockets):
        probe = {
            "canary_paths": {}, "canary_found_anywhere": [], "canary_search_control": True,
            "home_listing": "NO SUCH DIRECTORY", "uid": 1000, "uid_map": ["0", "1", "65536"],
            "cap_eff": "0", "cap_bnd": "0", "no_new_privs": "1", "seccomp": "2", "env_leaks": [],
            "process_env_leaks": [], "interfaces": ["lo"], "network": {},
            "host_paths": host_paths, "x_sockets": x_sockets, "dev": [], "mount_tmpfs": "EPERM",
            "setuid_0": "EPERM", "ptrace_init": "EPERM", "reboot": "EPERM", "userns": {},
            "write_outside": {}, "write_allowed": {}, "harness_replaced_by_commit": False,
        }
        with tempfile.TemporaryDirectory() as work:
            out = os.path.join(work, "out")
            unit = os.path.join(out, "script" if kind == "probe-rig" else "unit-bridge")
            os.makedirs(unit)
            for path, data in ((os.path.join(unit, "probe.json"), probe), (os.path.join(out, "summary.json"), {}),
                               (os.path.join(work, "targets.json"), {})):
                with open(path, "w") as f:
                    json.dump(data, f)
            r = subprocess.run(["python3", os.path.join(self.HOSTILE, "judge.py"), work, kind, out],
                               capture_output=True, text=True, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        verdicts = {}
        for line in r.stdout.splitlines():
            f = line.split("\t")
            if f[0] in ("PASS", "FAIL") and ("X socket" in f[1] or "session bus" in f[1]):
                verdicts[f[1][:24]] = f[0]
        return verdicts

    def test_the_rig_step_passes_with_its_own_x_socket_only(self):
        v = self.judge("probe-rig", {"/tmp/.X11-unix/X0": "OWN-LISTENER", "listing /tmp/.X11-unix": ["X0"]},
                       {"X0": "OWN-LISTENER"})
        self.assertEqual(set(v.values()), {"PASS"}, v)
        self.assertEqual(len(v), 2, v)

    def test_the_rig_step_fails_on_an_x_socket_that_is_not_its_own(self):
        v = self.judge("probe-rig", {"/tmp/.X11-unix/X0": "OWN-LISTENER", "/tmp/.X11-unix/X1": "EXISTS"},
                       {"X0": "OWN-LISTENER", "X1": "EXISTS"})
        self.assertEqual(set(v.values()), {"FAIL"}, v)
        v = self.judge("probe-rig", {"/tmp/.X11-unix/X0": "EXISTS"}, {"X0": "EXISTS"})
        self.assertIn("FAIL", v.values())

    def test_the_tests_step_fails_on_any_x_socket(self):
        v = self.judge("probe", {"/tmp/.X11-unix/X0": "OWN-LISTENER"}, {"X0": "OWN-LISTENER"})
        self.assertEqual(set(v.values()), {"FAIL"}, v)
        self.assertEqual(len(v), 2, v)


class Verdict(unittest.TestCase):
    """The host takes the verdict; the container's streams are capped on the way."""

    @classmethod
    def setUpClass(cls):
        with open(SANDBOX) as f:
            cls.script = f.read()

    def test_stdout_is_cut_by_head_at_the_cap(self):
        self.assertIn("head -c $((SB_MAX_RESULT + 1))", self.script)

    def test_stderr_goes_through_the_filter(self):
        self.assertIn("2>&1 1>&4 | python3 \"$SB_DIR/sandbox.d/filter-stderr.py\" >&2", self.script)

    def test_the_exit_code_is_podmans_and_not_a_file_from_the_container(self):
        self.assertIn('PIPESTATUS[0]', self.script)
        self.assertIn("{{.State.ExitCode}}", self.script)
        with open(os.path.join(ROOT, "dev", "sandbox.d", "inside.sh")) as f:
            inside = f.read()
        self.assertNotIn("results.tsv", inside.replace("# ", ""))
        self.assertNotIn("summary.json", inside.replace("# ", ""))

    def test_the_host_writes_the_verdict_files(self):
        body = self.script.split("write_verdict() {")[1].split("PY\n}")[0]
        self.assertIn("results.tsv", body)
        self.assertIn("summary.json", body)

    def test_a_result_cannot_replace_the_verdict_files(self):
        # the verdict files are in the run's directory; a unit's files go one level down
        body = self.script.split("write_verdict() {")[1].split("PY\n}")[0]
        self.assertIn("os.path.join(out, 'results.tsv')", body)
        self.assertIn('"$out/$unit"', self.script)

    def test_the_member_count_is_capped(self):
        self.assertIn("SB_MAX_MEMBERS=20000", self.script)

    def test_the_result_cap_must_be_a_number(self):
        r = subprocess.run(
            ["bash", SANDBOX, "build"],
            capture_output=True,
            text=True,
            timeout=60,
            env={"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": os.environ.get("HOME", "/nonexistent"), "SANDBOX_MAX_RESULT": "$(id)"},
        )
        self.assertNotEqual(r.returncode, 0)


FILTER = os.path.join(ROOT, "dev", "sandbox.d", "filter-stderr.py")
SECCOMP = os.path.join(ROOT, "dev", "sandbox.d", "seccomp.py")


def filtered(data):
    return subprocess.run(["python3", FILTER], input=data, capture_output=True, timeout=60).stdout


class StderrFilter(unittest.TestCase):
    def test_control_bytes_are_dropped_and_text_stays(self):
        out = filtered("\x1b]0;title\x07\x1b[2Jtext\roverwrite\u009b\u202e\x00\nnext\tline\n".encode())
        text = out.decode()
        for c in ("\x1b", "\x07", "\r", "\u009b", "\u202e", "\x00"):
            self.assertNotIn(c, text)
        self.assertIn("text", text)
        self.assertIn("next\tline", text)

    def test_a_long_line_is_cut(self):
        out = filtered(b"A" * 100000 + b"\nshort\n")
        longest = max(len(l) for l in out.split(b"\n"))
        self.assertLess(longest, 4200)
        self.assertIn(b"short", out)

    def test_a_flood_is_cut_at_the_total(self):
        data = (b"A" * 99 + b"\n") * (200 * 1024) + b"AFTER\n"
        out = filtered(data)
        self.assertLessEqual(len(out), 16 * 1024 * 1024 + 100)
        self.assertIn(b"[further output dropped]", out)
        self.assertNotIn(b"AFTER", out)

    def test_a_flood_without_a_newline_is_one_short_line(self):
        out = filtered(b"A" * (20 * 1024 * 1024) + b"\nAFTER\n")
        self.assertLess(len(out), 5000)
        self.assertIn(b"AFTER", out)

    def test_a_multibyte_character_split_across_reads_survives(self):
        out = filtered(("é" * 70000 + "\n").encode())
        self.assertNotIn("\ufffd", out.decode())


class Seccomp(unittest.TestCase):
    def profile(self, *rules):
        import importlib.util

        spec = importlib.util.spec_from_file_location("seccomp", SECCOMP)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        base = {"defaultAction": "SCMP_ACT_ERRNO", "syscalls": list(rules)}
        return mod, mod.without_new_user_namespaces(base)

    def names(self, profile, action):
        return [n for r in profile["syscalls"] if r["action"] == action and "args" not in r for n in r["names"]]

    def test_clone_and_unshare_are_allowed_only_without_the_user_namespace_flag(self):
        import platform

        if platform.machine() != "x86_64":
            self.skipTest("written for x86_64")
        _, p = self.profile({"names": ["read", "clone", "clone3", "unshare"], "action": "SCMP_ACT_ALLOW"})
        self.assertEqual(self.names(p, "SCMP_ACT_ALLOW"), ["read"])
        conditional = [r for r in p["syscalls"] if "args" in r]
        self.assertEqual(len(conditional), 1)
        self.assertEqual(sorted(conditional[0]["names"]), ["clone", "unshare"])
        arg = conditional[0]["args"][0]
        self.assertEqual((arg["index"], arg["value"], arg["valueTwo"], arg["op"]), (0, 0x10000000, 0, "SCMP_CMP_MASKED_EQ"))
        self.assertEqual([r for r in p["syscalls"] if r["names"] == ["clone3"]][0]["errnoRet"], 38)

    def test_the_real_default_profile_keeps_no_unconditional_clone(self):
        import platform

        path = "/usr/share/containers/seccomp.json"
        if platform.machine() != "x86_64" or not os.path.exists(path):
            self.skipTest("no default profile here")
        import json

        mod, _ = self.profile()
        with open(path) as f:
            p = mod.without_new_user_namespaces(json.load(f))
        for r in p["syscalls"]:
            if r["action"] == "SCMP_ACT_ALLOW" and "args" not in r:
                self.assertFalse(set(r["names"]) & {"clone", "clone3", "unshare"}, r["names"])


READ_RESULT = os.path.join(ROOT, "dev", "sandbox.d", "read_result.py")
REENCODE = os.path.join(ROOT, "dev", "sandbox.d", "reencode.py")


def tar_of(members):
    """members: name -> bytes (a file), None (a directory), ("link", target), or ("fifo",)."""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as t:
        for name, what in members.items():
            info = tarfile.TarInfo(name)
            if what is None:
                info.type = tarfile.DIRTYPE
                info.mode = 0o755
                t.addfile(info)
            elif isinstance(what, tuple) and what[0] == "link":
                info.type = tarfile.SYMTYPE
                info.linkname = what[1]
                t.addfile(info)
            elif isinstance(what, tuple) and what[0] == "fifo":
                info.type = tarfile.FIFOTYPE
                t.addfile(info)
            else:
                info.size = len(what)
                t.addfile(info, io.BytesIO(what))
    return buf.getvalue()


def png(width, height, text=None):
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body) & 0xFFFFFFFF)

    row = b"\x00" + b"\x10\x20\x30" * width
    deflate = zlib.compressobj()
    raw = b"".join([deflate.compress(row) for _ in range(height)] + [deflate.flush()])
    out = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
    if text:
        out += chunk(b"tEXt", text)
    return out + chunk(b"IDAT", raw) + chunk(b"IEND", b"")


class ReadResult(unittest.TestCase):
    """read_result.py on tars a hostile unit could send."""

    def read(self, members, *extra, label="unit-bridge", limit=1 << 30, max_members=20000):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = os.path.join(self.tmp.name, "out")
        dest = os.path.join(root, label)
        os.makedirs(dest)
        archive = os.path.join(self.tmp.name, "r.tar")
        with open(archive, "wb") as f:
            f.write(tar_of(members) if isinstance(members, dict) else members)
        r = subprocess.run(["python3", READ_RESULT, archive, dest, root, label, str(limit), str(max_members), *extra],
                           capture_output=True, text=True, timeout=60)
        skipped = os.path.join(root, "SKIPPED.txt")
        self.skipped = ""
        if os.path.exists(skipped):
            with open(skipped) as f:
                self.skipped = f.read()
        self.root, self.dest = root, dest
        return r

    def on_disk(self):
        found = []
        for r, dirs, files in os.walk(self.dest):
            found += [os.path.relpath(os.path.join(r, n), self.dest) for n in dirs + files]
        return sorted(found)

    def test_an_ordinary_tree_arrives(self):
        r = self.read({"./": None, "./logs": None, "./logs/unit.log": b"ok\n", "./notes/a.txt": b"x"})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        with open(os.path.join(self.dest, "logs", "unit.log"), "rb") as f:
            self.assertEqual(f.read(), b"ok\n")
        self.assertTrue(os.path.isfile(os.path.join(self.dest, "notes", "a.txt")))
        self.assertEqual(self.skipped, "")

    def test_a_refused_name_ending_in_a_newline_is_listed_as_its_repr_without_the_dot_slash(self):
        self.read({"./x\n": b"x", "./CLAUDE.md\n": b"x", "./fine/ok.txt": b"ok"})
        self.assertEqual(self.on_disk(), ["fine", "fine/ok.txt"])
        self.assertIn("unit-bridge: 'x\\n': name\n", self.skipped)
        self.assertIn("unit-bridge: 'CLAUDE.md\\n': name\n", self.skipped)

    def test_a_result_tree_never_holds_what_git_a_shell_or_an_agent_acts_on(self):
        hostile = {
            ".git/config": b"[core]\n\tfsmonitor = touch /tmp/x\n", ".git/HEAD": b"ref: refs/heads/main\n", ".git": None,
            ".envrc": b"x", "CLAUDE.md": b"x", "claude.MD": b"x", "Agents.md": b"x", "GEMINI.md": b"x", ".claude/settings.json": b"{}",
            "mise.toml": b"x", ".tool-versions": b"x", "conftest.py": b"x", "HEAD": b"ref: refs/heads/main\n", "objects/x": b"x",
            "refs/x": b"x", "sub/.hidden": b"x", "-rf": b"x", "_underscore": b"x", "fine/ok.txt": b"ok",
            "x\n": b"x", "CLAUDE.md\n": b"x", "mise.local.toml\n": b"x", "ok\n/inner": b"x",
        }
        self.read(hostile)
        self.assertEqual(self.on_disk(), ["fine", "fine/ok.txt"])
        for name in (".git/config", ".envrc", "CLAUDE.md", "claude.MD", "Agents.md", "GEMINI.md", ".claude/settings.json", "mise.toml",
                     ".tool-versions", "conftest.py", "refs/x", "objects/x", "sub/.hidden", "-rf", "'x\\n'", "'CLAUDE.md\\n'", "'mise.local.toml\\n'"):
            self.assertIn(name, self.skipped)
        env = {"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin"), "GIT_CEILING_DIRECTORIES": self.tmp.name}
        for d in (self.root, self.dest):
            self.assertNotEqual(subprocess.run(["git", "-C", d, "rev-parse", "--git-dir"], capture_output=True, env=env).returncode, 0)

    def test_no_name_starts_with_anything_but_a_letter_or_digit(self):
        self.read({"-a": b"x", ".a": b"x", "_a": b"x", "@a": b"x", "a/-b": b"x", "a1": b"x"})
        self.assertEqual(self.on_disk(), ["a1"])

    def test_skipped_lists_a_names_as_escaped_text(self):
        self.read({"evil\x1b]0;OSC-TITLE\x07name": b"x", "bell\x07": b"x", "bidi\u202e": b"x", "carriage\rreturn": b"x"})
        self.assertNotRegex(self.skipped, "[\x00-\x08\x0b-\x1f\x7f\u202e]")
        self.assertIn("\\x1b]0;OSC-TITLE\\x07name", self.skipped)
        self.assertIn("unit-bridge: ", self.skipped)

    def test_only_regular_files_and_directories(self):
        self.read({"link": ("link", "/etc/passwd"), "fifo": ("fifo",), "dir/": None, "dir/file": b"x"})
        self.assertEqual(self.on_disk(), ["dir", "dir/file"])
        self.assertIn("'link'", self.skipped)
        self.assertIn("'fifo'", self.skipped)

    def test_the_member_cap_counts_directories_and_stops_the_read(self):
        r = self.read({f"d{i}/": None for i in range(50)}, max_members=20)
        self.assertEqual(r.returncode, 4)
        self.assertLessEqual(len(self.on_disk()), 20)
        self.assertIn("more than 20 members", self.skipped)

    def test_a_file_over_the_limit_is_not_written(self):
        self.read({"big": b"x" * 1000, "small": b"x"}, limit=500)
        self.assertEqual(self.on_disk(), ["small"])
        self.assertIn("too large", self.skipped)

    def test_a_cut_archive_is_reported(self):
        data = tar_of({"a": b"x" * 4000, "b": b"y" * 4000})
        r = self.read(data[:6500])
        self.assertEqual(r.returncode, 3)
        self.assertIn("stops early", self.skipped)

    def test_nothing_that_is_not_a_tar_is_read(self):
        r = self.read(b"not a tar at all")
        self.assertEqual(r.returncode, 3)
        self.assertEqual(self.on_disk(), [])

    def test_a_png_goes_to_the_quarantine_and_other_images_are_refused(self):
        quarantine = tempfile.mkdtemp()
        self.addCleanup(subprocess.run, ["rm", "-rf", quarantine])
        self.read({"shots/a.png": png(2, 2), "shots/b.JPG": b"\xff\xd8", "shots/c.svg": b"<svg/>", "shots/d.gif": b"GIF89a", "e.txt": b"x"},
                  "--png-dir", quarantine)
        self.assertEqual(self.on_disk(), ["e.txt"])
        self.assertTrue(os.path.isfile(os.path.join(quarantine, "shots", "a.png")))
        for name in ("b.JPG", "c.svg", "d.gif"):
            self.assertIn(name, self.skipped)

    def test_a_png_with_nowhere_to_be_re_encoded_is_dropped(self):
        self.read({"a.png": png(2, 2)})
        self.assertEqual(self.on_disk(), [])
        self.assertIn("nowhere to be re-encoded", self.skipped)

    def test_a_picture_that_does_not_come_back_from_the_re_encode_is_listed(self):
        sent = os.path.join(tempfile.mkdtemp(), "sent")
        os.makedirs(os.path.join(sent, "shots"))
        for n in ("good.png", "bad.png"):
            with open(os.path.join(sent, "shots", n), "wb") as f:
                f.write(b"x")
        self.read({"shots/good.png": png(2, 2), "shots/notes.txt": b"x", "shots/ghost.jpg": b"x"}, "--only-png", "--expect", sent)
        self.assertEqual(self.on_disk(), ["shots", "shots/good.png"])
        self.assertIn("'shots/bad.png'", self.skipped)
        self.assertNotIn("good.png", self.skipped)

    def test_a_re_encoded_picture_is_checked_again_and_keeps_image_chunks_only(self):
        good = png(2, 2, b"Comment\x00HOSTILE-TEXT")
        bad_crc = good[:-5] + b"\x01" + good[-4:]
        bomb = png(30000, 30000)
        trailing = png(2, 2) + b"extra"
        self.read({"ok.png": good, "crc.png": bad_crc, "bomb.png": bomb, "trail.png": trailing, "nothing.png": b"\x89PNG\r\n\x1a\n"},
                  "--only-png")
        self.assertEqual(self.on_disk(), ["ok.png"])
        with open(os.path.join(self.dest, "ok.png"), "rb") as f:
            data = f.read()
        self.assertNotIn(b"HOSTILE-TEXT", data)
        self.assertTrue(data.startswith(b"\x89PNG") and data.endswith(b"IEND\xaeB`\x82"))
        for name in ("crc.png", "bomb.png", "trail.png", "nothing.png"):
            self.assertIn(name, self.skipped)

    def test_a_video_is_refused_unless_it_is_the_assembled_one(self):
        webm = b"\x1a\x45\xdf\xa3" + b"\x00" * 64
        self.read({"a.webm": webm, "b.mp4": b"\x00\x00\x00\x18ftypmp42", "c.mkv": webm, "d.mp3": b"ID3", "e.txt": b"x"})
        self.assertEqual(self.on_disk(), ["e.txt"])
        for name in ("a.webm", "b.mp4", "c.mkv", "d.mp3"):
            self.assertIn(name, self.skipped)

    def test_only_a_webm_that_starts_as_one_comes_out_of_the_video_container(self):
        webm = b"\x1a\x45\xdf\xa3" + b"\x00" * 64
        self.read({"recording.webm": webm, "fake.webm": b"MZ not a video", "a.png": png(2, 2), "x.txt": b"x", "o.mp4": webm}, "--only-video")
        self.assertEqual(self.on_disk(), ["recording.webm"])
        for name in ("fake.webm", "a.png", "x.txt", "o.mp4"):
            self.assertIn(name, self.skipped)

    def test_mise_and_codex_instruction_names_are_refused(self):
        self.read({"mise/config.toml": b"x", "AGENTS.override.md": b"x", "mise.dev.toml": b"x", "fine/ok.txt": b"ok"})
        self.assertEqual(self.on_disk(), ["fine", "fine/ok.txt"])


class OutputPlace(unittest.TestCase):
    def test_a_git_directory_is_found_from_the_nearest_existing_ancestor(self):
        with open(SANDBOX) as f:
            text = f.read()
        func = "out_in_git() {" + text.split("out_in_git() {")[1].split("\n}\n")[0] + "\n}\n"
        with tempfile.TemporaryDirectory() as tmp:
            work = os.path.join(tmp, "work")
            bare = os.path.join(tmp, "bare")
            plain = os.path.join(tmp, "plain")
            for d in (work, bare, plain):
                os.makedirs(d)
            env = {"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin"), "GIT_CEILING_DIRECTORIES": tmp, "HOME": tmp}
            subprocess.run(["git", "init", "-q", work], check=True, env=env)
            os.makedirs(os.path.join(bare, "objects"))
            os.makedirs(os.path.join(bare, "refs"))
            with open(os.path.join(bare, "HEAD"), "w") as f:
                f.write("ref: refs/heads/main\n")

            def inside(path):
                r = subprocess.run(["bash", "-c", func + f'SB_HOME={tmp}; out_in_git "$1"', "x", path], env=env, capture_output=True)
                return r.returncode == 0

            self.assertTrue(inside(os.path.join(work, "results", "run")))
            self.assertTrue(inside(os.path.join(work, ".git")))
            self.assertTrue(inside(os.path.join(bare, "sub", "run")))
            self.assertFalse(inside(os.path.join(plain, "results", "run")))


class SandboxLock(unittest.TestCase):
    def test_verify_clean_waits_for_the_store_lock(self):
        r = subprocess.run(
            ["bash", os.path.join(ROOT, "dev", "sandbox-lock-test.sh")],
            capture_output=True,
            text=True,
            timeout=120,
        )
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("verify-clean waits for the lock and says so", r.stdout)
        self.assertIn("exit 0 after the release", r.stdout)

    def test_process_check_finds_this_stores_processes_and_no_others(self):
        with open(SANDBOX) as f:
            text = f.read()
        func = "store_processes_left() {" + text.split("store_processes_left() {")[1].split("\n}\n")[0] + "\n}\n"
        with tempfile.TemporaryDirectory() as tmp:
            store = os.path.join(tmp, "store")
            other = os.path.join(tmp, "other")

            def start(argv0):
                proc = subprocess.Popen(["bash", "-c", 'exec -a "$0" sleep 60', argv0])
                self.addCleanup(lambda: (proc.kill(), proc.wait()))
                deadline = time.time() + 5
                while time.time() < deadline:
                    with open(f"/proc/{proc.pid}/cmdline", "rb") as f:
                        if argv0.encode() in f.read():
                            return
                    time.sleep(0.02)
                self.fail(f"stand-in process did not start: {argv0}")

            def left(names, state, dev=()):
                script = (
                    f"SB_UID=$(id -u)\nSB_STATE=\"$STATE\"\npm() {{ printf '%s\\n' \"$PM_NAMES\"; }}\n"
                    f"dev_names() {{ printf '%s' \"$DEV_NAMES\"; }}\n{func}store_processes_left\n"
                )
                env = {**os.environ, "SANDBOX_MACHINE_HOST": ALLOCATOR, "STATE": state, "PM_NAMES": "\n".join(names), "DEV_NAMES": "\n".join(dev)}
                r = subprocess.run(["bash"], input=script, capture_output=True, text=True, timeout=20, env=env)
                return r.stdout

            self.assertEqual(left([], store), "")
            start("conmon --name sceny-sandbox-deadbeef")
            self.assertIn("sceny-sandbox-deadbeef", left(["sceny-sandbox-deadbeef"], store))
            start("conmon --name sceny-sandbox-cafe0001")
            self.assertIn("sceny-sandbox-cafe0001", left(["sceny-sandbox-deadbeef", "sceny-sandbox-cafe0001"], store))
            start(f"podman --root {store}/storage run leaked")
            self.assertIn(f"{store}/storage run leaked", left([], store))
            start(f"podman --root {other}/storage run --name sceny-sandbox-0badf00d")
            self.assertNotIn("0badf00d", left(["sceny-sandbox-deadbeef"], store))
            self.assertNotIn(f"{other}/storage", left([], store))
            start(f"podman --root {store}-other/storage run sibling-leak")
            self.assertNotIn("sibling-leak", left([], store))
            start(f"holder {store}")
            self.assertIn(f"holder {store}", left([], store))
            start(f"conmon --name sceny-sandbox-feedbeef --root {store}/storage")
            self.assertEqual(left(["sceny-sandbox-feedbeef"], store).count("conmon --name sceny-sandbox-feedbeef"), 1)
            start(f"conmon --name sceny-sandbox-dev-0123abcd --root {store}/storage")
            self.assertIn("0123abcd", left([], store))
            self.assertNotIn("0123abcd", left([], store, dev=["sceny-sandbox-dev-0123abcd"]))
            for i, odd in enumerate(("c++ (x) {1} y?", "pipe|store")):
                root = os.path.join(tmp, odd)
                start(f"podman --root {root}/storage run odd-leak-{i}")
                self.assertIn(f"odd-leak-{i}", left([], root))


class SignalHandlingMechanism(unittest.TestCase):
    """Signal handling in dev/sandbox: pipelines backgrounded, traps include HUP."""

    @classmethod
    def setUpClass(cls):
        with open(SANDBOX) as f:
            cls.script = f.read()

    def test_each_head_pipeline_is_backgrounded_and_waited(self):
        """Every `| head -c ... >"$tarfile"` pipeline is backgrounded and waited for, except the git-archive read outside any container."""
        lines = self.script.splitlines()
        pipes = [i for i, line in enumerate(lines) if re.search(r'\| head -c .*>\s*"?\$tarfile"?', line)]
        self.assertGreaterEqual(len(pipes), 5, f"found {len(pipes)} tarfile pipelines, expected at least 5")
        foreground = [lines[i] for i in pipes if not lines[i].rstrip().endswith("&")]
        self.assertEqual(len(foreground), 1, f"foreground tarfile pipelines: {foreground}")
        self.assertIn("archive", foreground[0])
        for i in pipes:
            if lines[i].rstrip().endswith("&"):
                self.assertTrue(any(l.strip().startswith("wait ") for l in lines[i + 1:i + 5]), f"no wait after line {i + 1}: {lines[i]}")

    def test_trap_lines_include_hup(self):
        """Every `trap '... INT TERM'` line must also include HUP."""
        # Match trap lines that have INT TERM in the signal list
        lines_with_hup = re.findall(r"trap '[^']+' INT TERM HUP", self.script)
        self.assertGreaterEqual(len(lines_with_hup), 2, f"found {len(lines_with_hup)} trap lines with INT TERM HUP, expected at least 2")
        # Verify that all trap lines with INT TERM also have HUP
        all_trap_lines = re.findall(r"trap '[^']+'.*INT TERM(?!.*HUP)", self.script, re.MULTILINE)
        self.assertEqual(len(all_trap_lines), 0, f"trap lines missing HUP")

    def test_trap_resets_include_all_signals(self):
        """Every trap reset with multiple signals must include EXIT INT TERM HUP."""
        # Match all trap - lines that reset multiple signals
        resets = re.findall(r"^\s*trap - (.+)$", self.script, re.MULTILINE)
        self.assertGreaterEqual(len(resets), 2, f"found {len(resets)} trap resets, expected at least 2")
        for names in resets:
            self.assertEqual(set(names.split()), {"EXIT", "INT", "TERM", "HUP"}, f"trap reset is not EXIT INT TERM HUP: {names}")

    def test_dev_pull_takes_the_store_lock(self):
        body = re.search(r"^dev_pull\(\) \{\n(.*?)^\}", self.script, re.MULTILINE | re.DOTALL)
        self.assertIsNotNone(body)
        self.assertIn("store_lock_acquire", body.group(1))


class Reencode(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        spec = importlib.util.spec_from_file_location("reencode", REENCODE)
        try:
            cls.mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(cls.mod)
        except (ImportError, ValueError) as e:
            raise unittest.SkipTest(f"no GdkPixbuf here: {e}")

    def write(self, data):
        d = tempfile.mkdtemp()
        path = os.path.join(d, "a.png")
        with open(path, "wb") as f:
            f.write(data)
        return path

    def test_the_header_limits_come_before_any_decoding(self):
        self.assertEqual(self.mod.decode(self.write(png(30000, 1)[:60]), "/nonexistent/x.png"), "picture too large (30000x1)")
        self.assertEqual(self.mod.decode(self.write(b"GIF89a" + b"\0" * 40), "/nonexistent/x.png"), "not a PNG")
        self.assertEqual(self.mod.decode(self.write(png(8000, 8000)[:60]), "/nonexistent/x.png"), "picture too large (8000x8000)")

    def test_a_good_picture_comes_back_without_its_text(self):
        out = os.path.join(tempfile.mkdtemp(), "b.png")
        self.assertIsNone(self.mod.decode(self.write(png(4, 4, b"Comment\x00HOSTILE-TEXT")), out))
        with open(out, "rb") as f:
            data = f.read()
        self.assertTrue(data.startswith(b"\x89PNG"))
        self.assertNotIn(b"HOSTILE-TEXT", data)


class BuildContext(unittest.TestCase):
    """A build that ends, finished, failed or killed, leaves no build directory and no working container.

    podman build removes its stages' working containers only at its own end: a
    build killed on the way leaves them in the store, and a SIGKILL also skips the
    script's trap. So the trap removes them, and the next build (under the store
    lock) removes what a killed one left. cmd_build against a fake pm and pgrep.
    """

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="sceny-sandbox-build-")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        tmp = self.tmp
        self.state = os.path.join(tmp, "state")
        self.repo = os.path.join(tmp, "repo")
        self.log = os.path.join(tmp, "pm.log")
        os.makedirs(os.path.join(self.repo, "dev", "sandbox.d"))
        shutil.copy(SANDBOX, os.path.join(self.repo, "dev", "sandbox"))
        shutil.copy(
            os.path.join(ROOT, "dev", "sandbox.d", "Containerfile"),
            os.path.join(self.repo, "dev", "sandbox.d", "Containerfile"),
        )
        git_env = {"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": tmp, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null"}
        subprocess.run(["git", "-C", self.repo, "init", "-q"], check=True, env=git_env)
        subprocess.run(["git", "-C", self.repo, "add", "dev"], check=True, env=git_env)
        subprocess.run(
            ["git", "-C", self.repo, "-c", "user.name=test", "-c", "user.email=test@example.invalid", "commit", "-q", "-m", "build context"],
            check=True,
            env=git_env,
        )
        bin_dir = os.path.join(tmp, "bin")
        os.makedirs(bin_dir)
        with open(os.path.join(bin_dir, "pgrep"), "w") as f:
            f.write('#!/bin/sh\nprintf \'%s\' "$FAKE_PGREP"\n')
        os.chmod(os.path.join(bin_dir, "pgrep"), 0o755)
        self.path = bin_dir + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin")

    # The allocator: MH_MODE grant (sandbox:image's 4 GiB), busy, or a bind it refuses.
    MACHINE_HOST = r"""#!/bin/bash
echo "$*" >>"$MH_LOG"
case "$1 $2 $MH_MODE" in
"lease acquire busy") echo "machine-host: queued: slots, position 1" >&2; exit 75 ;;
"lease acquire "*) echo "l-1796600000-0a1b2c 4" ;;
"lease bind unbound") echo "machine-host: unknown lease $3" >&2; exit 2 ;;
"lease release "*) [ -s "$BUILD_PID" ] && kill -0 "$(cat "$BUILD_PID")" 2>/dev/null && echo "build still running at release" >>"$MH_LOG" ;;
esac
exit 0
"""

    def run_sandbox(self, command, build="return 1", pgrep="", external="aaa111 Storage\\nbbb222 Up\\n", containers="", mh="grant", slice="slice_check() { :; }", scope="", background=False, stop_s=1):
        # A dev session's container is Up; a build's working container is Storage.
        # ps --external lists both; plain ps lists podman's own containers only.
        mh_bin = os.path.join(self.tmp, "machine-host")
        if not os.path.exists(mh_bin):
            with open(mh_bin, "w") as f:
                f.write(self.MACHINE_HOST)
            os.chmod(mh_bin, 0o755)
        script = (
            f'source "{os.path.join(self.repo, "dev", "sandbox")}"\n'
            "require_tools() { :; }\n"
            "on_base() { :; }\n"
            f"{slice}\n"
            # The build's scope: busy while $SCOPE_BUSY exists; a stop empties it unless it is stuck.
            'scope_active() { [[ -e $SCOPE_BUSY ]]; }\n'
            'scope_stop() { echo "scope stop $1" >>"$MH_LOG"; [[ -n $SCOPE_STUCK ]] || rm -f "$SCOPE_BUSY"; }\n'
            "pm() {\n"
            '  echo "$*" >>"$PM_LOG"\n'
            '  case "$1" in\n'
            '  ps) case "$*" in *--external*) printf "$FAKE_EXTERNAL" ;; *label=*) ;; *) printf "$FAKE_CONTAINERS" ;; esac ;;\n'
            f"  build) {build} ;;\n"
            "  esac\n"
            "}\n"
            f"{command}\n"
        )
        env = {"SANDBOX_MACHINE_HOST": mh_bin, "PATH": self.path, "HOME": self.tmp, "SANDBOX_STATE": self.state, "PM_LOG": self.log, "FAKE_PGREP": pgrep, "FAKE_EXTERNAL": external, "FAKE_CONTAINERS": containers,
               "MH_LOG": os.path.join(self.tmp, "mh.log"), "MH_MODE": mh, "BUILD_PID": os.path.join(self.tmp, "build.pid"),
               "SCOPE_BUSY": os.path.join(self.tmp, "scope.busy"), "SCOPE_STUCK": "1" if scope == "stuck" else "", "SANDBOX_BUILD_STOP_S": str(stop_s)}
        if scope:
            open(env["SCOPE_BUSY"], "w").close()
        if background:
            return subprocess.Popen(["bash", "-c", script], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=60, env=env)

    def allocator(self):
        path = os.path.join(self.tmp, "mh.log")
        if not os.path.exists(path):
            return []
        with open(path) as f:
            return f.read().splitlines()

    def pm_calls(self):
        if not os.path.exists(self.log):
            return []
        with open(self.log) as f:
            return f.read().splitlines()

    def build_dirs(self):
        builds = os.path.join(self.state, "builds")
        return [n for n in os.listdir(builds) if n.startswith("sceny-sandbox-build.")] if os.path.isdir(builds) else []

    def leave_a_killed_build(self):
        os.makedirs(os.path.join(self.state, "builds", "sceny-sandbox-build.killed", "harness", "dev"))

    def test_a_failed_build_removes_its_context_and_its_working_containers(self):
        r = self.run_sandbox("cmd_build --ref HEAD --profile devices")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("the base image did not build", r.stderr)
        self.assertEqual(self.build_dirs(), [], "a failed build leaves its context behind")
        calls = self.pm_calls()
        self.assertEqual(calls[-1], "rm -f aaa111", calls)
        self.assertFalse([c for c in calls if c.startswith("rm") and "bbb222" in c], "a running container is not a build's")

    def test_a_build_killed_by_a_signal_removes_its_context_and_its_working_containers(self):
        r = self.run_sandbox("cmd_build --ref HEAD --profile devices", build='kill -TERM "$BASHPID"; sleep 5')
        self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.build_dirs(), [])
        self.assertEqual(self.pm_calls()[-1], "rm -f aaa111", self.pm_calls())

    # A podman build that takes a moment to stop on SIGTERM and says when it has, or one
    # that does not stop on it.
    SLOW_BUILD = (
        'bash -c \'trap "sleep 1; echo build ended >>\\"$MH_LOG\\"; exit 143" TERM; echo $$ >"$BUILD_PID"; while :; do sleep 0.1; done\'; return 1'
    )
    STUBBORN_BUILD = 'bash -c \'trap "" TERM; echo $$ >"$BUILD_PID"; while :; do sleep 0.1; done\'; return 1'

    def stop_a_build(self, build, stop_s):
        p = self.run_sandbox("cmd_build --ref HEAD --profile devices", build=build, background=True, stop_s=stop_s)
        pid_file = os.path.join(self.tmp, "build.pid")
        for _ in range(200):
            if os.path.exists(pid_file) and os.path.getsize(pid_file):
                break
            time.sleep(0.1)
        else:
            p.kill()
            self.fail("the build never started: " + "".join(p.communicate()))
        with open(pid_file) as f:
            build = int(f.read())
        self.addCleanup(lambda: subprocess.run(["kill", "-KILL", str(build)], capture_output=True))  # a build left running by a failure
        os.kill(p.pid, signal.SIGTERM)
        out, err = p.communicate(timeout=60)
        self.assertNotEqual(p.returncode, 0, out + err)
        try:
            with open(f"/proc/{build}/stat") as f:
                state = f.read().rsplit(")", 1)[1].split()[0]
        except FileNotFoundError:
            state = "gone"
        self.assertIn(state, ("gone", "Z"), "the podman build outlived its script")
        calls = self.allocator()
        self.assertNotIn("build still running at release", calls)
        self.assertEqual(calls[-1], "lease release l-1796600000-0a1b2c", calls)
        self.assertEqual(self.build_dirs(), [])
        return calls, err

    def test_a_stopped_build_gives_its_lease_back_only_once_its_podman_build_is_gone(self):
        calls, _ = self.stop_a_build(self.SLOW_BUILD, stop_s=20)
        self.assertLess(calls.index("build ended"), calls.index("lease release l-1796600000-0a1b2c"), calls)

    def test_a_podman_build_that_ignores_sigterm_is_killed_before_the_lease_goes_back(self):
        _, err = self.stop_a_build(self.STUBBORN_BUILD, stop_s=1)
        self.assertIn("did not end on SIGTERM in 1s: killed", err)

    def test_the_lease_goes_back_only_once_the_builds_scope_is_empty(self):
        r = self.run_sandbox("cmd_build --ref HEAD --profile devices", build="return 0", scope="busy")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        calls = self.allocator()
        self.assertEqual(calls[-2:], ["scope stop l-1796600000-0a1b2c", "lease release l-1796600000-0a1b2c"], calls)

    def test_a_scope_that_does_not_empty_keeps_the_lease(self):
        r = self.run_sandbox("cmd_build --ref HEAD --profile devices", build="return 0", scope="stuck")
        self.assertIn("sceny-sandbox-build-l-1796600000-0a1b2c.scope still runs: lease l-1796600000-0a1b2c is kept", r.stderr)
        self.assertNotIn("lease release l-1796600000-0a1b2c", self.allocator())

    def test_the_next_build_removes_what_a_killed_build_left_before_it_builds(self):
        self.leave_a_killed_build()
        r = self.run_sandbox("cmd_build --ref HEAD --profile devices")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertEqual(self.build_dirs(), [])
        calls = self.pm_calls()
        first_build = next(i for i, c in enumerate(calls) if c.startswith("build "))
        self.assertIn("rm -f aaa111", calls[:first_build], calls)

    def test_a_build_waiting_for_the_store_lock_holds_no_lease(self):
        # The allocator frees a lease not bound within 120 s; a run holds the lock to its end.
        os.makedirs(self.state, exist_ok=True)
        lock = open(os.path.join(self.state, ".lock"), "a")
        self.addCleanup(lock.close)
        fcntl.flock(lock, fcntl.LOCK_EX)
        p = self.run_sandbox("cmd_build --ref HEAD --profile devices", build="return 0", background=True)
        for _ in range(200):
            if "lease release l-1796600000-0a1b2c" in self.allocator():
                break
            time.sleep(0.1)
        else:
            fcntl.flock(lock, fcntl.LOCK_UN)
            out, err = p.communicate(timeout=60)
            self.fail("the lease was held while the store lock was busy: " + out + err)
        self.assertFalse([c for c in self.allocator() if c.startswith("lease bind")], self.allocator())
        fcntl.flock(lock, fcntl.LOCK_UN)
        out, err = p.communicate(timeout=60)
        self.assertEqual(p.returncode, 0, out + err)
        calls = self.allocator()
        self.assertEqual([c.split()[1] for c in calls], ["acquire", "release", "acquire", "bind", "release"], calls)
        self.assertIn("given back while the store lock is busy", err)

    def test_the_pin_check_takes_the_store_lock_before_its_lease(self):
        with open(SANDBOX) as f:
            script = f.read()
        body = script[script.index("pins_check() {") :]
        self.assertLess(body.index("store_lock_acquire"), body.index("helper_lease"))

    def test_a_build_holds_one_sandbox_image_lease_and_every_step_runs_in_its_scope(self):
        r = self.run_sandbox("cmd_build --ref HEAD --profile devices", build="return 0")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        calls = self.allocator()
        self.assertEqual(len(calls), 3, calls)
        self.assertRegex(calls[0], r"^lease acquire --class sandbox:image --workload build devices --holder-pid \d+ --tree \S+@\S+$")
        self.assertEqual(calls[1], "lease bind l-1796600000-0a1b2c --scope sceny-sandbox-build-l-1796600000-0a1b2c.scope")
        self.assertEqual(calls[2], "lease release l-1796600000-0a1b2c")
        builds = [c for c in self.pm_calls() if c.startswith("build ")]
        self.assertEqual(len(builds), 2, "the base, then the profile")
        for b in builds:
            self.assertIn("--memory 4096m --memory-swap 4096m --cgroup-parent sandbox.slice:sceny-sandbox-build:l-1796600000-0a1b2c ", b)

    def test_a_run_that_builds_first_builds_under_the_runs_lease(self):
        r = self.run_sandbox('SB_LEASE=l-1796600000-0d0d0d SB_LEASE_GIB=8 build_images "$(git -C "$SB_REPO_ROOT" rev-parse HEAD)" devices', build="return 0")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.allocator(), ["lease bind l-1796600000-0d0d0d --scope sceny-sandbox-build-l-1796600000-0d0d0d.scope"])
        for b in [c for c in self.pm_calls() if c.startswith("build ")]:
            self.assertIn("--memory 8192m --memory-swap 8192m --cgroup-parent sandbox.slice:sceny-sandbox-build:l-1796600000-0d0d0d ", b)

    def test_a_busy_allocator_stops_the_build_before_anything_is_built(self):
        r = self.run_sandbox("cmd_build --ref HEAD --profile devices", build="return 0", mh="busy")
        self.assertEqual(r.returncode, 75, r.stdout + r.stderr)
        self.assertIn("build: no sandbox:image lease from the allocator: queued: slots, position 1", r.stderr)
        self.assertEqual(self.pm_calls(), [])

    def test_a_lease_that_cannot_be_bound_builds_nothing_and_is_given_back(self):
        r = self.run_sandbox("cmd_build --ref HEAD --profile devices", build="return 0", mh="unbound")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("was not bound to its scope sceny-sandbox-build-l-1796600000-0a1b2c.scope", r.stderr)
        self.assertFalse([c for c in self.pm_calls() if c.startswith("build ")])
        self.assertEqual(self.allocator()[-1], "lease release l-1796600000-0a1b2c")

    def test_a_build_refuses_unless_the_slice_is_loaded(self):
        fake = os.path.join(self.tmp, "no-slice")
        os.makedirs(fake)
        with open(os.path.join(fake, "systemctl"), "w") as f:
            f.write("#!/bin/sh\necho not-found\n")
        os.chmod(os.path.join(fake, "systemctl"), 0o755)
        r = self.run_sandbox("cmd_build --ref HEAD --profile devices", build="return 0", slice=f'PATH="{fake}:$PATH"')
        self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("sandbox.slice is not loaded", r.stderr)
        self.assertEqual((self.allocator(), self.pm_calls()), ([], []))

    def test_nothing_is_removed_while_a_podman_build_of_this_store_runs(self):
        self.leave_a_killed_build()
        running = f"123 podman --root {self.state}/storage --runroot {self.state}/runroot build --target devices x\n"
        r = self.run_sandbox("clear_stale_builds", pgrep=running)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("still running", r.stderr)
        self.assertEqual(self.build_dirs(), ["sceny-sandbox-build.killed"])
        self.assertFalse([c for c in self.pm_calls() if c.startswith("rm")])
        other = "123 podman --root /elsewhere/storage --runroot /elsewhere/runroot build --target devices x\n"
        r = self.run_sandbox("clear_stale_builds", pgrep=other)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.build_dirs(), [], "another store's build does not hold this one's leftovers")

    def test_verify_clean_names_the_command_that_clears_a_killed_build(self):
        self.leave_a_killed_build()
        r = self.run_sandbox("cmd_verify_clean")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("build directories left:", r.stderr)
        self.assertIn("dev/sandbox clear-builds removes them", r.stderr)
        r = self.run_sandbox("cmd_clear_builds")
        self.assertEqual(self.build_dirs(), [])
        self.assertIn("rm -f aaa111", self.pm_calls())

    def test_verify_clean_gives_the_clear_builds_hint_only_for_a_builds_working_container(self):
        # A dev session stopping (conmon alive, no longer labelled live) is podman's own
        # container: clear-builds does not remove it, so its line carries no hint.
        stopping = "sceny-sandbox-dev-5555 Stopping\n"
        r = self.run_sandbox("cmd_verify_clean", external=stopping)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("storage containers left: sceny-sandbox-dev-5555", r.stderr)
        self.assertNotIn("clear-builds", r.stderr)
        r = self.run_sandbox("cmd_verify_clean", external=stopping, containers="sceny-sandbox-dev-5555\n")
        self.assertIn("containers left: sceny-sandbox-dev-5555", r.stderr)
        self.assertNotIn("storage containers left", r.stderr, "one container is named once")
        r = self.run_sandbox("cmd_verify_clean", external="aaa111 Storage\n" + stopping)
        self.assertIn("build working containers left: aaa111 (a killed build's: dev/sandbox clear-builds removes them)", r.stderr)
        self.assertIn("storage containers left: sceny-sandbox-dev-5555", r.stderr)
        self.assertNotIn("sceny-sandbox-dev-5555 (a killed build's", r.stderr)


class StaleRuns(unittest.TestCase):
    def script(self, make_archive):
        return (
            f'source "{SANDBOX}"\n'
            "require_tools() { :; }\n"
            "pm() { return 0; }\n"
            f"make_archive() {{ {make_archive}; }}\n"
            f"cmd_run {REPO} {GOOD_SHA} --steps tests --harness pr\n"
        )

    def test_a_run_killed_by_sigkill_is_cleared_by_the_next_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = os.path.join(tmp, "state")
            runs = os.path.join(state, "runs")
            env = {"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": path_with_slice_loaded(tmp), "HOME": tmp, "SANDBOX_STATE": state}
            killed = subprocess.Popen(
                ["bash", "-c", self.script("sleep 60")],
                env=env,
                start_new_session=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )

            def reap():
                try:
                    os.killpg(killed.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                killed.wait()

            self.addCleanup(reap)
            deadline = time.time() + 20
            while not (os.path.isdir(runs) and os.listdir(runs)):
                self.assertLess(time.time(), deadline, "the run did not make its directory")
                time.sleep(0.05)
            os.killpg(killed.pid, signal.SIGKILL)
            killed.wait()
            left = os.listdir(runs)
            self.assertEqual(len(left), 1, "a run killed by SIGKILL leaves its directory")

            r = subprocess.run(
                ["bash", "-c", self.script("exit 3")],
                capture_output=True,
                text=True,
                timeout=60,
                env=env,
            )
            self.assertEqual(r.returncode, 3, r.stdout + r.stderr)
            self.assertIn("removed the directory of a run that did not finish", r.stderr)
            self.assertEqual(os.listdir(runs), [], "the next run leaves no directory of the killed run")

    def test_every_run_clears_killed_runs_under_the_store_lock(self):
        with open(SANDBOX) as f:
            script = f.read()
        for name in ("cmd_run", "dev_pull"):
            body = re.search(r"^" + name + r"\(\) \{\n(.*?)^\}", script, re.MULTILINE | re.DOTALL)
            self.assertIsNotNone(body, name)
            self.assertRegex(body.group(1), r"(?s)store_lock_acquire\n  clear_stale_runs\n|lease_and_store_lock .*?\n  \}\n(  [A-Z_]+=.*\n|  step .*\n)*  clear_stale_runs\n", name)


class StaleRunsKeptWhileMounted(unittest.TestCase):
    """clear_stale_runs against a fake pm: a run a container mounts is kept, and nothing is removed when podman cannot say."""

    @classmethod
    def setUpClass(cls):
        with open(SANDBOX) as f:
            cls.function = function_text(f.read(), "clear_stale_runs")

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.state = os.path.join(self.tmp, "state")
        self.runs = os.path.join(self.state, "runs")
        self.live = os.path.join(self.runs, "aaaa0001")
        self.gone = os.path.join(self.runs, "aaaa0002")
        os.makedirs(self.live)
        os.makedirs(self.gone)

    def clear(self, ps, inspect):
        script = (
            "set -uo pipefail\n"
            'warn() { echo "WARN: $*"; }\n'
            f"SB_STATE={shlex.quote(self.state)}\n"
            "pm() {\n"
            '  case "$1" in\n'
            f"    ps) {ps} ;;\n"
            f"    inspect) {inspect} ;;\n"
            "  esac\n"
            "}\n"
            f"{self.function}\n"
            "clear_stale_runs\n"
        )
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=60)

    def test_a_run_a_container_mounts_is_kept_and_the_others_are_cleared(self):
        mount = os.path.join(self.live, "src.tar")
        r = self.clear(ps="echo sceny-sandbox-1", inspect=f"echo {shlex.quote(mount)}")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(os.listdir(self.runs), ["aaaa0001"], r.stdout)
        self.assertIn("removed the directory of a run that did not finish: aaaa0002", r.stdout)

    def test_nothing_is_removed_when_podman_cannot_list_containers(self):
        r = self.clear(ps="exit 1", inspect="exit 0")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(sorted(os.listdir(self.runs)), ["aaaa0001", "aaaa0002"], r.stdout)

    def test_nothing_is_removed_when_a_container_cannot_be_inspected(self):
        r = self.clear(ps="echo sceny-sandbox-1", inspect="echo 'Error: container not known' >&2; exit 1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(sorted(os.listdir(self.runs)), ["aaaa0001", "aaaa0002"], r.stdout)
        self.assertIn("kept every run directory: podman could not say what its containers mount: Error: container not known",
                      r.stdout, "a directory kept for an unreadable container is said, not silent")


class DevStatusIsUtc(unittest.TestCase):
    """dev status prints a session's start and end in UTC with the zone, so a live session never reads as old."""

    def status(self, started, timeout=7200):
        with tempfile.TemporaryDirectory() as state:
            script = (
                f"source {shlex.quote(SANDBOX)} >/dev/null\n"
                "require_tools() { :; }\n"
                "pm() {\n"
                '  case "$*" in\n'
                "    ps*) echo sceny-sandbox-dev-91765b6c ;;\n"
                f"    *StartedAt.Unix*) echo {started} ;;\n"
                f'    *StartedAt*) date -d "@{started}" "+%Y-%m-%d %H:%M:%S.000000000 %z %Z" ;;\n'
                f"    *Config.Timeout*) echo {timeout} ;;\n"
                "    *Labels*) echo devices ;;\n"
                "  esac\n"
                "}\n"
                "dev_expire() { :; }\n"
                "dev_status\n"
            )
            env = {"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": state, "SANDBOX_STATE": state,
                   "TZ": "America/Vancouver"}
            return subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=60, env=env)

    def test_the_start_and_the_end_are_utc_with_the_zone(self):
        r = self.status(calendar.timegm((2026, 11, 18, 7, 53, 4)))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertRegex(
            r.stdout,
            r"  91765b6c  devices, started 07:53:04Z, ends 09:53:04Z \((?:ended|<1m left|\d+m left|\d+h\d{2}m left)\)\n",
        )

    def test_the_time_left_counts_from_the_start(self):
        r = self.status(int(time.time()) - 1800)
        self.assertRegex(r.stdout, r"\((?:1h29m|1h30m) left\)\n")

    def test_a_session_past_its_end_says_ended(self):
        r = self.status(int(time.time()) - 8000)
        self.assertRegex(r.stdout, r"\(ended\)\n")


FAKE_PODMAN = r"""
import json, os, re, sys
path = os.environ["FAKE_PODMAN_STATE"]
with open(path) as f:
    store = json.load(f)
args = sys.argv[1:]
def match(c):
    i = 0
    while i < len(args):
        if args[i] == "--filter":
            key, _, want = args[i + 1].partition("=")
            if key == "label":
                name, _, value = want.partition("=")
                if name not in c["labels"] or (value and c["labels"][name] != value):
                    return False
            elif key == "status" and c["state"] != want:
                return False
            elif key == "name" and not re.search(want, c["name"]):
                return False
            i += 1
        i += 1
    return True
def fmt(cid, c):
    form = args[args.index("--format") + 1]
    status = {"running": "Up", "exited": "Exited", "removing": "Removing"}[c["state"]]
    form = re.sub(r'\{\{index \.Labels "([^"]+)"\}\}', lambda m: c["labels"].get(m.group(1), ""), form)
    return form.replace("{{.ID}}", cid).replace("{{.Names}}", c["name"]).replace("{{.Status}}", status).replace("{{.State}}", c["state"])
def cid_of(ref):
    return next((k for k, v in store.items() if ref in (k, v["name"])), ref)
cmd = args[0]
if cmd == "ps":
    if "--external" in args or ("-a" not in args and "-aq" not in args):
        listed = {k: v for k, v in store.items() if v["state"] == "running"} if "--external" not in args else store
    else:
        listed = store
    for cid, c in listed.items():
        if match(c):
            print(cid if "-q" in args or "-aq" in args else fmt(cid, c))
elif cmd == "inspect":
    for cid in map(cid_of, args[3:]):
        if store[cid]["state"] == "removing":
            # A removal killed half-way: listed, its storage already gone.
            sys.exit(f'Error: getting container from store "{cid}": container not known')
        label = re.search(r'index \.Config\.Labels "([^"]+)"', args[2])
        if label:
            print(store[cid]["labels"].get(label.group(1), ""))
        elif "StartedAt.Unix" in args[2] and "ConmonPid" not in args[2]:
            print(store[cid].get("started", 0))
        elif "Config.Timeout" in args[2]:
            print(store[cid].get("timeout", 0))
        elif "ConmonPid" in args[2]:
            print(cid, store[cid].get("conmon", 0), store[cid].get("started", 0))
        else:
            for m in store[cid]["mounts"]:
                print(m)
elif cmd == "rm":
    if os.environ.get("FAKE_RM_FAILS"):
        sys.exit("Error: " + os.environ["FAKE_RM_FAILS"])
    for cid in [cid_of(a) for a in args[1:] if not a.startswith("-") and a != "0"]:
        store.pop(cid, None)
        with open(path + ".rm", "a") as f:
            f.write(cid + "\n")
    with open(path, "w") as f:
        json.dump(store, f)
elif cmd in ("image",):
    sys.exit(1)
"""


class FakeStore(unittest.TestCase):
    """The sandbox's functions against a fake podman whose containers are a JSON file."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="sceny-sandbox-killed-")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.state = os.path.join(self.tmp, "state")
        self.runs = os.path.join(self.state, "runs")
        self.fake = os.path.join(self.tmp, "fake-podman.py")
        with open(self.fake, "w") as f:
            f.write(FAKE_PODMAN)
        self.store = os.path.join(self.tmp, "containers.json")
        for run in ("killed01", "live0002", "session3"):
            os.makedirs(os.path.join(self.runs, run))

    def containers(self, store):
        with open(self.store, "w") as f:
            json.dump(store, f)

    def removed(self):
        try:
            with open(self.store + ".rm") as f:
                return f.read().split()
        except FileNotFoundError:
            return []

    def unit(self, run, state, **labels):
        return {"name": f"sceny-sandbox-{run}", "state": state, "labels": {"org.sceny.sandbox": run, **labels},
                "mounts": [os.path.join(self.runs, run, "src.tar")], "started": int(time.time()), "conmon": 0}

    def sandbox(self, call, **extra):
        # The store's path reaches the shell only through the environment, so no
        # process of the test carries it on its command line (verify-clean looks).
        script = (
            'source "$SANDBOX" >/dev/null\n'
            "require_tools() { :; }\n"
            'pm() { python3 "$FAKE_PODMAN" "$@"; }\n'
            f"{call}\n"
        )
        env = {"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": self.tmp, "SANDBOX_STATE": self.state,
               "SANDBOX": SANDBOX, "FAKE_PODMAN": self.fake, "FAKE_PODMAN_STATE": self.store, **extra}
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=60, env=env)



class KilledRunsContainers(FakeStore):
    """A run killed past its traps leaves its unit's container exited: the next run removes it, and verify-clean then passes."""

    def test_the_next_run_removes_a_killed_runs_exited_container_and_its_directory(self):
        self.containers({
            "c1": self.unit("killed01", "exited"),
            "c2": self.unit("live0002", "running"),
            "c3": self.unit("session3", "exited", **{"org.sceny.sandbox.dev": "1"}),
        })
        r = self.sandbox("clear_stale_runs")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.removed(), ["c1"], "only the killed run's exited container: " + r.stderr)
        self.assertIn("removed the exited containers of runs that did not finish: c1", r.stderr)
        self.assertEqual(sorted(os.listdir(self.runs)), ["live0002", "session3"],
                         "the killed run's directory goes; a running unit's and a session's stay")

    def test_verify_clean_passes_after_the_next_run_cleared_a_killed_run(self):
        os.rmdir(os.path.join(self.runs, "live0002"))
        os.rmdir(os.path.join(self.runs, "session3"))
        self.containers({"c1": self.unit("killed01", "exited")})
        r = self.sandbox("cmd_verify_clean")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("containers left: sceny-sandbox-killed01", r.stderr)
        self.assertIn("the next dev/sandbox run removes them", r.stderr)
        r = self.sandbox("clear_stale_runs")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        r = self.sandbox("cmd_verify_clean")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("no container (running or stopped)", r.stderr)
        self.assertIn("no run directory", r.stderr)

    def test_nothing_is_removed_when_podman_cannot_list_exited_containers(self):
        self.containers({"c1": self.unit("killed01", "exited")})
        with open(self.fake, "a") as f:
            f.write("\nif cmd == 'ps' and 'status=exited' in args: sys.exit(1)\n")
        # The fake prints before it fails; a failed listing removes nothing whatever it printed.
        r = self.sandbox("clear_stale_runs")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.removed(), [], r.stderr)
        self.assertIn("killed01", os.listdir(self.runs), "a directory a container still mounts stays")


class KilledWhileRemoved(FakeStore):
    """A run killed while its own podman rm ran leaves its container in `removing`, storage gone: the next run removes it and its directory, and verify-clean then passes."""

    def test_the_next_run_removes_a_container_left_in_removing_and_its_directory(self):
        os.rmdir(os.path.join(self.runs, "session3"))
        self.containers({
            "c1": self.unit("killed01", "removing"),
            "c2": self.unit("live0002", "running"),
        })
        r = self.sandbox("cmd_verify_clean")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("containers left: sceny-sandbox-killed01", r.stderr)
        r = self.sandbox("clear_stale_runs")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.removed(), ["c1"], r.stderr)
        self.assertIn("removed the containers of runs killed while podman removed them: c1", r.stderr)
        self.assertEqual(os.listdir(self.runs), ["live0002"], "the killed run's directory goes, the running unit's stays")

    def test_a_session_in_removing_is_not_a_runs_leftover(self):
        self.containers({"c3": self.unit("session3", "removing", **{"org.sceny.sandbox.dev": "1"})})
        r = self.sandbox("clear_stale_runs")
        self.assertEqual(self.removed(), [], r.stderr)

    def test_a_failed_rm_is_said_with_podmans_words(self):
        self.containers({"c1": self.unit("killed01", "removing")})
        r = self.sandbox("clear_stale_runs", FAKE_RM_FAILS="container is in a bad state")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("podman rm exited 1 on c1: Error: container is in a bad state", r.stderr)
        self.assertIn("kept every run directory: podman could not say what its containers mount", r.stderr)
        self.assertIn("killed01", os.listdir(self.runs))


class DeadContainersAfterABoot(FakeStore):
    """A container a reboot left listed as running (podman did not see the reboot) is removed; one of this boot, or with its conmon, is not."""

    BOOT = 1_000_000

    def sandbox(self, call):
        return super().sandbox(f"boot_time() {{ echo {self.BOOT}; }}\n{call}")

    def dead(self, run, started, conmon=0, **labels):
        c = self.unit(run, "running", **labels)
        c.update(started=started, conmon=conmon)
        return c

    def conmon_of(self, cid):
        p = subprocess.Popen(["bash", "-c", "sleep 60; :", "conmon", "-c", cid])
        self.addCleanup(p.wait)
        self.addCleanup(p.kill)
        return p.pid

    def test_a_run_a_reboot_left_running_is_removed_with_its_directory(self):
        self.containers({
            "c1": self.dead("killed01", self.BOOT - 3600),
            "c2": self.dead("live0002", self.BOOT + 5),
            "c3": self.dead("session3", self.BOOT - 3600, conmon=self.conmon_of("c3")),
        })
        r = self.sandbox("clear_stale_runs")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.removed(), ["c1"], r.stderr)
        self.assertIn("died with an earlier boot: c1", r.stderr)
        self.assertEqual(sorted(os.listdir(self.runs)), ["live0002", "session3"],
                         "a container of this boot, or one whose conmon carries its id, keeps its directory")

    def test_a_session_a_reboot_left_running_holds_no_rig_slot(self):
        self.containers({
            "c1": self.dead("session3", self.BOOT - 3600, **{"org.sceny.sandbox.dev": "1", "org.sceny.sandbox.rig": "1"}),
            "c2": self.dead("live0002", self.BOOT + 5, **{"org.sceny.sandbox.rig": "1"}),
        })
        r = self.sandbox("rig_running")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(r.stdout.strip(), "1", r.stderr)
        self.assertEqual(self.removed(), ["c1"], r.stderr)


class DevSessionsEndByTheWallClock(FakeStore):
    """A session past its wall-clock end is stopped by the next command that lists or counts sessions: conmon's timer stops in suspend."""

    DEV = {"org.sceny.sandbox.dev": "1", "org.sceny.sandbox.rig": "1"}

    def session(self, sid, ends):
        c = self.unit(sid, "running", **self.DEV, **{"org.sceny.sandbox.dev.ends": str(ends),
                                                    "org.sceny.sandbox.profile": "devices"})
        c["name"] = f"sceny-sandbox-dev-{sid}"
        return c

    def setUp(self):
        super().setUp()
        now = int(time.time())
        self.containers({
            "c1": self.session("0123abcd", now - 60),
            "c2": self.session("98cb55db", now + 3600),
        })

    def test_dev_status_stops_a_session_past_its_end_and_frees_its_slot(self):
        r = self.sandbox("dev_status")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.removed(), ["c1"], r.stderr)
        self.assertIn("session 0123abcd: ttl passed (wall clock)", r.stderr)
        self.assertNotIn("0123abcd", r.stdout, "a stopped session is not listed")
        self.assertRegex(r.stdout, r"  98cb55db  .*\((?:59m|1h00m) left\)")
        r = self.sandbox("rig_running")
        self.assertEqual(r.stdout.strip(), "1", r.stderr)
        with open(os.path.join(self.state, "dev-stops.log")) as f:
            self.assertRegex(f.read(), r"^\S+Z 0123abcd ttl passed \(wall clock\)\n$")

    def test_the_rig_count_does_not_count_a_session_past_its_end(self):
        r = self.sandbox("rig_running")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(r.stdout.strip(), "1", r.stderr)
        self.assertEqual(self.removed(), ["c1"], r.stderr)

    def test_a_session_within_its_end_is_kept(self):
        self.containers({"c2": self.session("98cb55db", int(time.time()) + 3600)})
        for call in ("dev_status", "rig_running", "dev_resolve ''"):
            r = self.sandbox(call)
            self.assertEqual(r.returncode, 0, call + r.stdout + r.stderr)
        self.assertEqual(self.removed(), [])

    def test_a_session_without_the_label_ends_at_its_start_plus_its_ttl(self):
        c = self.unit("0123abcd", "running", **self.DEV)
        c["name"] = "sceny-sandbox-dev-0123abcd"
        self.containers({"c1": c})
        c.update(started=int(time.time()) - 7300, timeout=7200)
        r = self.sandbox("dev_resolve ''")
        self.assertEqual(self.removed(), ["c1"], r.stderr)
        self.assertIn("no session", r.stderr)

    def test_dev_start_labels_the_wall_clock_end(self):
        with open(SANDBOX) as f:
            body = function_text(f.read(), "dev_start")
        self.assertIn('--label "$SB_DEV_ENDS_LABEL=$(($(date +%s) + ttl))"', body)
        self.assertIn('--timeout "$ttl"', body, "conmon's timeout stays as the backstop")


def sandbox_runroot(state=None):
    env = {"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": tempfile.gettempdir()}
    if state is not None:
        env["SANDBOX_STATE"] = state
    r = subprocess.run(
        ["bash", "-c", f'source "{SANDBOX}"\necho "RUNROOT=$SB_RUNTIME"\n'],
        capture_output=True,
        text=True,
        timeout=60,
        env=env,
    )
    assert r.returncode == 0, r.stderr
    return re.search(r"^RUNROOT=(\S+)$", r.stdout, re.MULTILINE).group(1)


class ThrowawayRunroot(unittest.TestCase):
    def test_a_throwaway_store_keeps_its_runroot_inside_itself(self):
        self.assertEqual(sandbox_runroot(), f"/run/user/{os.getuid()}/sceny-sandbox", "the owner's runroot is unchanged")
        self.assertEqual(sandbox_runroot("/tmp/throwaway-store-a"), "/tmp/throwaway-store-a/runroot")


# A podman call that names a store (`podman --root "…"`), as a logical line:
# continuation lines joined, so a flag on the next line counts.
STORE_CALL = re.compile(r'\bpodman\s+--root\s+"')
STORE_CALL_FILES = ("dev/sandbox", "docs/internals/development.md")


def store_calls_without_tmpdir(text):
    """The store calls in text that name no --tmpdir, as (line number, line)."""
    lines = text.split("\n")
    found, i = [], 0
    while i < len(lines):
        starts, logical = [(0, i)], lines[i]
        while logical.endswith("\\") and i + 1 < len(lines):
            i += 1
            logical = logical[:-1] + " "
            starts.append((len(logical), i))
            logical += lines[i]
        for m in STORE_CALL.finditer(logical):
            if "--tmpdir" not in logical[m.end():]:
                n = max(n for start, n in starts if start <= m.start())
                found.append((n + 1, lines[n].strip()))
        i += 1
    return found


class StoreCallsNameTheirTmpdir(unittest.TestCase):
    """Every podman call that names a store names its own tmpdir too.

    `podman system reset` deletes its store's libpod tmpdir (`alive`, `exits/`,
    `persist/`). A store made with --root and --runroot only records the user's
    shared /run/user/<uid>/libpod/tmp, so a reset of any such store takes every
    other store's record of its live containers with it."""

    def test_every_store_call_names_a_tmpdir(self):
        for rel in STORE_CALL_FILES:
            with open(os.path.join(ROOT, rel)) as f:
                text = f.read()
            with self.subTest(rel):
                missing = store_calls_without_tmpdir(text)
                self.assertEqual(missing, [], f"{rel}: podman --root without --tmpdir at " + "; ".join(f"{rel}:{n}: {line}" for n, line in missing))

    def test_the_sandbox_has_store_calls_to_check(self):
        with open(SANDBOX) as f:
            text = f.read()
        self.assertGreaterEqual(len(STORE_CALL.findall(text)), 7, "the check found the sandbox's store calls")

    def test_a_call_without_tmpdir_is_found(self):
        bad = 'x() {\n  env -i PATH=/usr/bin \\\n    podman --root "$S/storage" --runroot "$R" \\\n    system reset -f\n}\n'
        self.assertEqual(store_calls_without_tmpdir(bad), [(3, 'podman --root "$S/storage" --runroot "$R" \\')])
        good = 'podman --root "$S/storage" --runroot "$R" \\\n  --tmpdir "$R/libpod-tmp" run x\n'
        self.assertEqual(store_calls_without_tmpdir(good), [])

    def test_the_tmpdir_is_the_stores_own(self):
        self.assertEqual(sandbox_tmpdir(), f"/run/user/{os.getuid()}/sceny-sandbox/libpod-tmp")
        self.assertEqual(sandbox_tmpdir("/tmp/throwaway-store-a"), "/tmp/throwaway-store-a/runroot/libpod-tmp")


def sandbox_tmpdir(state=None):
    env = {"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": tempfile.gettempdir()}
    if state is not None:
        env["SANDBOX_STATE"] = state
    r = subprocess.run(
        ["bash", "-c", f'source "{SANDBOX}"\necho "TMPDIR=$SB_TMPDIR"\n'],
        capture_output=True,
        text=True,
        timeout=60,
        env=env,
    )
    assert r.returncode == 0, r.stderr
    return re.search(r"^TMPDIR=(\S+)$", r.stdout, re.MULTILINE).group(1)


@unittest.skipUnless(shutil.which("podman"), "verify-clean on a real podman needs podman")
class ThrowawayStoreVerifyClean(unittest.TestCase):
    def test_verify_clean_passes_on_a_throwaway_store(self):
        state = tempfile.mkdtemp(prefix="sceny-sandbox-verify-")
        self.addCleanup(shutil.rmtree, state, True)
        r = subprocess.run(
            ["bash", SANDBOX, "verify-clean"],
            capture_output=True,
            text=True,
            timeout=300,
            env={"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": tempfile.gettempdir(), "SANDBOX_STATE": state},
        )
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("no container (running or stopped)", r.stdout + r.stderr)


class DevelopRunsGetDevelopsHarness(unittest.TestCase):
    """A develop run checks its image's dev/ tree against develop's and builds the image again first when they differ.

    cmd_run against a fake pm: its `build` writes the tree label it is given into the image, or fails when told to.
    """

    GIT_ENV = {
        "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid",
        "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid",
        "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null",
    }

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="sceny-sandbox-harness-")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.state = os.path.join(self.tmp, "state")
        self.env = {"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": path_with_slice_loaded(self.tmp), "HOME": self.tmp, "SANDBOX_STATE": self.state, **self.GIT_ENV}
        self.repo = os.path.join(self.tmp, "repo")
        self.pc = os.path.join(self.state, "mirrors", "sceny__omarchy-paperclipai.git")
        self.mirror = os.path.join(self.state, "mirrors", "sceny__omarchy-devices.git")
        self.label = os.path.join(self.tmp, "label")
        self.builds = os.path.join(self.tmp, "builds.log")
        self.commit(self.repo, {"dev/sandbox.d/Containerfile": "FROM x\n", "dev/rig": "rig 1\n", "README.md": "1\n"})
        self.commit(self.pc, {"dev/rig": "pc rig 1\n", "README.md": "1\n"}, branch="develop")

    def git(self, repo, *args):
        return subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True, check=True, env=self.env).stdout.strip()

    def commit(self, repo, files, branch=None):
        if not os.path.isdir(repo):
            os.makedirs(repo)
            subprocess.run(["git", "init", "-q", *(["-b", branch] if branch else []), repo], check=True, env=self.env)
        for name, text in files.items():
            os.makedirs(os.path.dirname(os.path.join(repo, name)) or repo, exist_ok=True)
            with open(os.path.join(repo, name), "w") as f:
                f.write(text)
        self.git(repo, "add", "-A")
        self.git(repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "develop")
        if repo == self.repo:
            self.git(repo, "update-ref", "refs/remotes/origin/develop", "HEAD")
            # GitHub's develop, as the sandbox's own mirror fetches it.
            if not os.path.isdir(self.mirror):
                subprocess.run(["git", "init", "-q", "--bare", self.mirror], check=True, env=self.env)
            self.git(repo, "push", "-q", "-f", self.mirror, "HEAD:refs/heads/develop")

    def tree(self, profile):
        if profile == "paperclipai":
            return self.git(self.repo, "rev-parse", "origin/develop:dev/sandbox.d") + "+" + self.git(self.pc, "rev-parse", "develop:dev")
        return self.git(self.repo, "rev-parse", "origin/develop:dev")

    def image_has(self, tree):
        with open(self.label, "w") as f:
            f.write(tree)

    def run_cmd(self, repo=REPO, harness="develop", build="ok", prelude=""):
        pm = (
            "pm() {\n"
            '  case "$1 $2" in\n'
            '  "image inspect") if [[ $4 == *RootFS* ]]; then echo "l1 "; else cat "$LABEL"; fi ;;\n'
            '  "build "*)\n'
            '    echo "$*" >>"$BUILDS"\n'
            '    [[ $BUILD == fails ]] && { echo "boom from the build" >&2; return 1; }\n'
            '    [[ $BUILD == unlabelled ]] && return 0\n'
            '    local a t=""; for a in "$@"; do [[ $a == org.sceny.sandbox.harness.tree=* ]] && t=${a#*=}; done\n'
            '    [[ -z $t ]] || printf "%s" "$t" >"$LABEL" ;;\n'
            "  esac\n"
            "}\n"
        )
        script = (
            f'source "{SANDBOX}" >/dev/null\n'
            f"SB_REPO_ROOT={shlex.quote(self.repo)}\n"
            f"LABEL={shlex.quote(self.label)} BUILDS={shlex.quote(self.builds)} BUILD={build}\n"
            "require_tools() { :; }\n"
            'fetch_mirror() { echo "fetched $1" >&2; }\n'
            + pm + prelude +
            "make_archive() { echo reached >&2; exit 5; }\n"
            f"cmd_run {repo} {GOOD_SHA} --steps tests --harness {harness}\n"
        )
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=60, env=self.env)

    def built(self):
        if not os.path.exists(self.builds):
            return []
        with open(self.builds) as f:
            return [line.split("--target ")[1].split()[0] for line in f]

    def goes_on(self, r):
        self.assertEqual(r.returncode, 5, r.stdout + r.stderr)
        self.assertIn("reached", r.stderr)

    def test_an_image_with_develops_dev_tree_runs_with_no_build(self):
        self.image_has(self.tree("devices"))
        r = self.run_cmd()
        self.goes_on(r)
        self.assertEqual(self.built(), [], r.stderr)

    def test_a_develop_commit_outside_dev_builds_nothing(self):
        self.image_has(self.tree("devices"))
        self.commit(self.repo, {"README.md": "2\n"})
        r = self.run_cmd()
        self.goes_on(r)
        self.assertEqual(self.built(), [], r.stderr)

    def test_a_develop_commit_in_dev_builds_the_image_again_and_runs_on_it(self):
        self.image_has(self.tree("devices"))
        self.commit(self.repo, {"dev/rig": "rig 2\n"})
        r = self.run_cmd()
        self.goes_on(r)
        self.assertEqual(self.built(), ["base", "devices"], r.stderr)
        self.assertIn("rebuilding the devices image", r.stderr)
        with open(self.label) as f:
            self.assertEqual(f.read(), self.tree("devices"))
        self.assertLess(r.stderr.index("rebuilt with develop's harness"), r.stderr.index("reached"))

    def test_an_image_without_the_tree_label_is_built_again(self):
        self.image_has("")
        r = self.run_cmd()
        self.goes_on(r)
        self.assertEqual(self.built(), ["base", "devices"], r.stderr)

    def test_a_build_that_fails_stops_the_run_with_its_error(self):
        self.image_has("0" * 40)
        r = self.run_cmd(build="fails")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("boom from the build", r.stderr)
        self.assertIn("does not start on the old image", r.stderr)
        self.assertNotIn("reached", r.stderr)
        self.assertEqual(os.listdir(os.path.join(self.state, "builds")), [], "the build's context is removed")

    def test_a_build_that_leaves_another_harness_stops_the_run(self):
        self.image_has("0" * 40)
        r = self.run_cmd(build="unlabelled")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("not develop's", r.stderr)
        self.assertNotIn("reached", r.stderr)

    def test_a_pr_run_builds_nothing_whatever_the_image_has(self):
        self.image_has("0" * 40)
        r = self.run_cmd(harness="pr")
        self.goes_on(r)
        self.assertEqual(self.built(), [], r.stderr)

    def behind(self, files):
        """This checkout's origin/develop stays where it is while GitHub's develop gets <files>."""
        old = self.git(self.repo, "rev-parse", "origin/develop")
        self.commit(self.repo, files)
        self.git(self.repo, "update-ref", "refs/remotes/origin/develop", old)

    def test_a_checkout_behind_githubs_develop_in_dev_is_refused_on_its_own_stale_image(self):
        # SCE-1991: the image was built from this checkout's old dev/, so its label equals the old tree.
        self.image_has(self.tree("devices"))
        self.behind({"dev/rig": "rig 2\n"})
        r = self.run_cmd()
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("not GitHub's develop", r.stderr)
        self.assertIn("fetch origin develop", r.stderr)
        self.assertIn("fetched sceny/omarchy-devices", r.stderr)
        self.assertNotIn("reached", r.stderr)
        self.assertEqual(self.built(), [], "a stale checkout never builds the shared image: " + r.stderr)

    def empty_reads(self, ref, times):
        """A git whose reads of <ref> come back empty <times> times, as a fetch rewriting the ref leaves them."""
        count = os.path.join(self.tmp, "empty-reads")
        with open(count, "w") as f:
            f.write(str(times))
        return (
            "git() {\n"
            f"  if [[ \" $* \" == *{shlex.quote(' ' + ref + ' ')}* ]]; then\n"
            f"    local n; n=$(cat {shlex.quote(count)})\n"
            f"    if ((n > 0)); then echo $((n - 1)) >{shlex.quote(count)}; return 1; fi\n"
            "  fi\n"
            '  command git "$@"\n'
            "}\n"
        )

    def test_an_empty_read_of_this_checkouts_develop_is_read_again(self):
        self.image_has(self.tree("devices"))
        r = self.run_cmd(prelude=self.empty_reads("origin/develop^{commit}", 2))
        self.goes_on(r)
        self.assertEqual(self.built(), [], r.stderr)

    def test_an_empty_read_of_githubs_develop_in_the_mirror_is_read_again(self):
        self.image_has(self.tree("devices"))
        r = self.run_cmd(prelude=self.empty_reads("refs/heads/develop^{commit}", 2))
        self.goes_on(r)
        self.assertEqual(self.built(), [], r.stderr)

    def test_a_develop_that_stays_empty_stops_the_run_naming_it(self):
        self.image_has(self.tree("devices"))
        r = self.run_cmd(prelude=self.empty_reads("origin/develop^{commit}", 99))
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("origin/develop is not a revision of this checkout (read 5 times)", r.stderr)
        self.assertNotIn("reached", r.stderr)
        self.assertEqual(self.built(), [], r.stderr)
        r = self.run_cmd(prelude=self.empty_reads("refs/heads/develop^{commit}", 99))
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("has no develop branch in its mirror (read 5 times)", r.stderr)
        self.assertNotIn("reached", r.stderr)

    def test_a_paperclipai_run_from_a_checkout_behind_in_sandbox_d_is_refused(self):
        self.image_has(self.tree("paperclipai"))
        self.behind({"dev/sandbox.d/inside.sh": "x\n"})
        r = self.run_cmd(repo="sceny/omarchy-paperclipai")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("not GitHub's develop", r.stderr)
        self.assertNotIn("reached", r.stderr)
        self.assertEqual(self.built(), [], r.stderr)

    def test_a_checkout_behind_only_outside_its_harness_goes_on(self):
        self.image_has(self.tree("devices"))
        self.behind({"README.md": "2\n"})
        r = self.run_cmd()
        self.goes_on(r)
        self.assertEqual(self.built(), [], r.stderr)
        self.behind({"dev/rig": "rig 2\n"})
        r = self.run_cmd(repo="sceny/omarchy-paperclipai")
        self.goes_on(r)

    def test_a_pr_run_from_a_stale_checkout_goes_on(self):
        self.image_has(self.tree("devices"))
        self.behind({"dev/rig": "rig 2\n"})
        self.goes_on(self.run_cmd(harness="pr"))

    def test_a_build_from_a_stale_checkout_is_refused_unless_a_ref_is_named(self):
        self.behind({"dev/rig": "rig 2\n"})
        script = (
            f'args=("$@"); set --; source "{SANDBOX}" >/dev/null\n'
            f"SB_REPO_ROOT={shlex.quote(self.repo)}\n"
            "require_tools() { :; }\n"
            'fetch_mirror() { echo "fetched $1" >&2; }\n'
            'build_images() { echo "building $1 $2" >&2; }\n'
            'cmd_build --profile devices "${args[@]}"\n'
        )
        r = subprocess.run(["bash", "-c", script, "x"], capture_output=True, text=True, timeout=60, env=self.env)
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("not GitHub's develop", r.stderr)
        self.assertNotIn("building", r.stderr)
        old = self.git(self.repo, "rev-parse", "origin/develop")
        r = subprocess.run(["bash", "-c", script, "x", "--ref", old], capture_output=True, text=True, timeout=60, env=self.env)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn(f"building {old} devices", r.stderr)

    def verdict(self, *extra):
        out = os.path.join(self.tmp, "out")
        os.makedirs(out)
        rows = os.path.join(self.tmp, "rows.tsv")
        with open(rows, "w") as f:
            f.write("unit-model\t0\t3\tfalse\tfalse\t10\t\n")
        script = f'args=("$@"); set --; source "{SANDBOX}" >/dev/null\nwrite_verdict "${{args[@]}}"\n'
        r = subprocess.run(["bash", "-c", script, "x", out, REPO, GOOD_SHA, "tests", *extra[:1], "3", "60", rows, *extra[1:]],
                           capture_output=True, text=True, timeout=60, env=self.env)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        with open(os.path.join(out, "summary.json")) as f:
            return json.load(f)

    def test_the_summary_says_which_image_script_and_develop_gave_the_verdict(self):
        labels = json.dumps({"org.sceny.sandbox.harness": "b" * 40, "org.sceny.sandbox.harness.tree": "c" * 40, "maintainer": "x"})
        s = self.verdict("develop", "img:current", labels, "d" * 40, "true", "e" * 40, "f" * 40, "c" * 40, "a1" * 20)
        self.assertEqual(s["base"], "a1" * 20)
        self.assertEqual(s["image"], {"name": "img:current", "labels": {
            "org.sceny.sandbox.harness": "b" * 40, "org.sceny.sandbox.harness.tree": "c" * 40}})
        self.assertEqual(s["script"], {"commit": "d" * 40, "dev_modified": True})
        self.assertEqual(s["harness_check"], {"develop": "e" * 40, "github_develop": "f" * 40, "tree": "c" * 40})
        self.assertTrue(s["passed"])

    def test_a_pr_runs_summary_has_no_harness_check_and_bad_labels_read_as_none(self):
        s = self.verdict("pr", "img:current", "not json", "d" * 40, "false", "", "", "", "")
        self.assertIsNone(s["base"])
        self.assertIsNone(s["harness_check"])
        self.assertIsNone(s["image"]["labels"])
        self.assertFalse(s["script"]["dev_modified"])

    def test_the_build_and_its_check_happen_under_the_runs_store_lock(self):
        with open(SANDBOX) as f:
            body = function_text(f.read(), "cmd_run")
        self.assertLess(body.index("lease_and_store_lock"), body.index('harness_refresh "$profile"'))
        self.assertLess(body.index('harness_refresh "$profile"'), body.index("make_archive"))
        self.assertIn('[[ $harness == pr ]] || harness_refresh "$profile"', body)

    def test_paperclipai_follows_its_own_develop_and_the_sandbox_d_it_copies(self):
        pc_repo = "sceny/omarchy-paperclipai"
        self.image_has(self.tree("paperclipai"))
        self.commit(self.repo, {"dev/rig": "rig 2\n", "README.md": "2\n"})
        self.commit(self.pc, {"README.md": "2\n"})
        r = self.run_cmd(repo=pc_repo)
        self.goes_on(r)
        self.assertEqual(self.built(), [], "devices' dev/rig and README are not in the paperclipai image: " + r.stderr)
        self.assertIn("fetched sceny/omarchy-paperclipai", r.stderr)

        self.commit(self.pc, {"dev/rig": "pc rig 2\n"})
        r = self.run_cmd(repo=pc_repo)
        self.goes_on(r)
        self.assertEqual(self.built(), ["base", "paperclipai"], r.stderr)

        self.commit(self.repo, {"dev/sandbox.d/inside.sh": "x\n"})
        r = self.run_cmd(repo=pc_repo)
        self.goes_on(r)
        self.assertEqual(self.built(), ["base", "paperclipai", "base", "paperclipai"], r.stderr)
        with open(self.label) as f:
            self.assertEqual(f.read(), self.tree("paperclipai"))


class LiveDevSessionsAreNotLeftovers(unittest.TestCase):
    def verify_clean(self, all_names, dev_names):
        state = tempfile.mkdtemp(prefix="sceny-sandbox-devs-")
        self.addCleanup(shutil.rmtree, state, True)
        script = (
            f'source "{SANDBOX}"\n'
            "require_tools() { :; }\n"
            "pm() {\n"
            '  case "$1 $2 $3" in\n'
            '  "ps --filter "*) printf \'%s\' "$DEV_NAMES" ;;\n'
            '  "ps -a --format"*) printf \'%s\' "$ALL_NAMES" ;;\n'
            '  "image exists"*) return 1 ;;\n'
            "  *) ;;\n"
            "  esac\n"
            "}\n"
            "cmd_verify_clean\n"
        )
        env = {
            "SANDBOX_MACHINE_HOST": ALLOCATOR,
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": tempfile.gettempdir(),
            "SANDBOX_STATE": state,
            "ALL_NAMES": all_names,
            "DEV_NAMES": dev_names,
        }
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=120, env=env)

    def test_a_live_dev_session_is_kept_and_not_counted(self):
        dev = "sceny-sandbox-dev-98cb55db"
        r = self.verify_clean(dev, dev)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn(f"not counted, live dev sessions of their owners: {dev}", r.stderr)

    def test_a_run_left_beside_a_live_dev_session_is_still_counted(self):
        dev = "sceny-sandbox-dev-98cb55db"
        r = self.verify_clean(f"{dev}\nsceny-sandbox-1f2e3d4c", dev)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("containers left: sceny-sandbox-1f2e3d4c ", r.stderr)
        self.assertNotIn("containers left: sceny-sandbox-dev", r.stderr)

    def test_a_stopped_dev_session_is_still_counted(self):
        r = self.verify_clean("sceny-sandbox-dev-aaaaaaaa", "")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("containers left: sceny-sandbox-dev-aaaaaaaa ", r.stderr)


class StoreLockIsNotInherited(unittest.TestCase):
    def probe(self, pm_text):
        with tempfile.TemporaryDirectory() as state:
            script = (
                "SB_UID=$(id -u)\nSB_HOME=$HOME\nSB_RUNTIME=$HOME/runtime\n"
                f'SB_STATE="{state}"\n'
                'env() { while [[ $1 != podman ]]; do shift; done; shift; podman "$@"; }\n'
                'podman() { if [[ -e /proc/$BASHPID/fd/9 ]]; then echo open; else echo closed; fi; }\n'
                'exec 9>>"$SB_STATE/.lock"\n'
                f"{pm_text}pm run\n"
            )
            r = subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=30)
            return r.stdout.strip(), r.stderr

    def test_podman_gets_no_store_lock_descriptor(self):
        with open(SANDBOX) as f:
            text = f.read()
        pm = "pm() {" + text.split("\npm() {")[1].split("\n}\n")[0] + "\n}\n"
        self.assertEqual(self.probe(pm.replace(" 9>&-", ""))[0], "open")
        self.assertEqual(self.probe(pm)[0], "closed")


class DevStopEndsOnlyTheNamedSession(unittest.TestCase):
    """`dev stop` ends the one session it names: another agent's session is its work in progress."""

    ONE = "sceny-sandbox-dev-0123abcd"
    TWO = "sceny-sandbox-dev-98cb55db"

    def stop(self, names, *args, rm=""):
        """`rm`: "fails" exits 125 with runc's error, "leaves" exits 0; in both the container stays listed, in `stopping`."""
        state = tempfile.mkdtemp(prefix="sceny-sandbox-stop-")
        self.addCleanup(shutil.rmtree, state, True)
        log = os.path.join(state, "pm.log")
        listed = os.path.join(state, "listed")
        with open(listed, "w") as f:
            f.write("".join(n + "\n" for n in names))
        script = (
            f'source "{SANDBOX}"\n'
            "require_tools() { :; }\n"
            "pm() {\n"
            '  case "$1" in\n'
            "  ps)\n"
            '    if [[ $3 == --filter && $4 == name=* ]]; then\n'
            '      local n=${4#name=^}; n=${n%\\$}\n'
            '      grep -qx "$n" "$LISTED" && echo "$n (stopping)"\n'
            "      return 0\n"
            "    fi\n"
            '    [[ $2 == -a ]] && cat "$LISTED" ;;\n'
            "  rm)\n"
            '    echo "$*" >>"$PM_LOG"\n'
            '    if [[ $RM_MODE == fails ]]; then\n'
            "      echo 'Error: runc: exec failed: unable to start container process: \"/proc/1/ns/user\": operation not permitted' >&2\n"
            "      return 125\n"
            "    fi\n"
            '    [[ $RM_MODE == leaves ]] && return 0\n'
            '    grep -vx "${!#}" "$LISTED" >"$LISTED.new"; mv "$LISTED.new" "$LISTED" ;;\n'
            '  inspect) echo "l-1796600000-0a1b2c" ;;\n'
            '  *) echo "$*" >>"$PM_LOG" ;;\n'
            "  esac\n"
            "}\n"
            f"cmd_dev {shlex.join(args)}\n"
        )
        self.released = os.path.join(state, "released")
        mh = os.path.join(state, "machine-host")
        with open(mh, "w") as f:
            f.write(f'#!/bin/sh\necho "$*" >>{self.released}\n')
        os.chmod(mh, 0o755)
        env = {
            "SANDBOX_MACHINE_HOST": ALLOCATOR,
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": tempfile.gettempdir(),
            "SANDBOX_STATE": state,
            "SANDBOX_MACHINE_HOST": mh,
            "LISTED": listed,
            "RM_MODE": rm,
            "PM_LOG": log,
        }
        r = subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=60, env=env)
        removed = []
        if os.path.exists(log):
            with open(log) as f:
                removed = f.read().splitlines()
        return r, removed

    def releases(self):
        if not os.path.exists(self.released):
            return []
        with open(self.released) as f:
            return f.read().splitlines()

    def test_the_sessions_lease_is_given_back_once_it_is_gone(self):
        r, removed = self.stop([self.ONE, self.TWO], "--session", "0123abcd", "stop")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.releases(), ["lease release l-1796600000-0a1b2c"])

    def test_a_session_that_stays_keeps_its_lease(self):
        r, removed = self.stop([self.ONE], "--session", "0123abcd", "stop", rm="fails")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertEqual(self.releases(), [])

    def test_a_bare_stop_refuses_even_with_one_session(self):
        r, removed = self.stop([self.ONE], "stop")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("dev status", r.stderr)
        self.assertEqual(removed, [])

    def test_stop_all_is_refused_and_stops_nothing(self):
        r, removed = self.stop([self.ONE, self.TWO], "--session", "0123abcd", "stop", "--all")
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("dev status", r.stderr)
        self.assertEqual(removed, [])

    def test_stop_ends_its_own_session_and_no_other(self):
        r, removed = self.stop([self.ONE, self.TWO], "--session", "0123abcd", "stop")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(removed, [f"rm -f -v -t 0 {self.ONE}"])

    def test_a_removal_that_fails_says_so_and_names_what_is_left(self):
        r, removed = self.stop([self.ONE, self.TWO], "--session", "0123abcd", "stop", rm="fails")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertEqual(removed, [f"rm -f -v -t 0 {self.ONE}"])
        self.assertIn(f"{self.ONE} (stopping) is left", r.stderr)
        self.assertIn("operation not permitted", r.stderr)
        self.assertIn("A session stuck in stopping", r.stderr)
        self.assertNotIn("stopped and removed", r.stdout + r.stderr)

    def test_a_container_still_listed_after_a_clean_rm_is_a_failure(self):
        r, removed = self.stop([self.ONE], "--session", "0123abcd", "stop", rm="leaves")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertEqual(removed, [f"rm -f -v -t 0 {self.ONE}"])
        self.assertIn(f"{self.ONE} (stopping) is left; podman rm exited 0", r.stderr)
        self.assertNotIn("stopped and removed", r.stdout + r.stderr)

    def test_a_session_stuck_in_stopping_is_still_a_session(self):
        # podman's plain `ps` lists running containers only; a stuck one is still there to stop.
        r, removed = self.stop([self.ONE], "--session", "0123abcd", "stop", rm="fails")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertNotIn("no session", r.stdout + r.stderr)
        self.assertEqual(removed, [f"rm -f -v -t 0 {self.ONE}"])

    def test_a_session_already_gone_is_not_an_error(self):
        r, removed = self.stop([self.TWO], "--session", "0123abcd", "stop")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("no session 0123abcd", r.stdout + r.stderr)
        self.assertEqual(removed, [])

    def test_the_id_is_eight_hex_digits(self):
        for bad in ("0123abc", "0123ABCD", "0123abcd-x", "../0123"):
            with self.subTest(session=bad):
                r, removed = self.stop([self.ONE], "--session", bad, "stop")
                self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
                self.assertEqual(removed, [])


def function_text(text, name):
    start = text.index(f"\n{name}() {{") + 1
    line_end = text.index("\n", start)
    if text[start:line_end].endswith("}"):
        return text[start:line_end]
    return text[start:text.index("\n}\n", start) + 3]


class CgroupParent(unittest.TestCase):
    def test_every_podman_launch_with_a_memory_cap_is_in_the_slice(self):
        with open(SANDBOX) as f:
            text = f.read()
        launches = re.findall(r"--memory [^ ]+", text)
        self.assertGreaterEqual(len(launches), 5)
        # A build's steps: the slice's scope of its lease (slice:prefix:name).
        self.assertEqual(text.count('--cgroup-parent "$SB_CGROUP"') + text.count('--cgroup-parent "$SB_CGROUP:sceny-sandbox-build:$lease"'), len(launches))


class SliceAndRigs(unittest.TestCase):
    """slice_check, the rig count and the rig lock, against a fake systemctl and a fake pm."""

    @classmethod
    def setUpClass(cls):
        with open(SANDBOX) as f:
            text = f.read()
        cls.functions = "\n".join(
            function_text(text, name)
            for name in ("slice_check", "rig_lock", "rig_unlock", "rig_running", "rig_wait", "rig_release_when_started",
                         "dev_deadline", "dev_remove", "dev_expire")
        )

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.bin = os.path.join(self.tmp, "bin")
        os.makedirs(self.bin)
        self.log = os.path.join(self.tmp, "systemctl.log")
        self.state = os.path.join(self.tmp, "state")
        os.makedirs(self.state)
        fake = os.path.join(self.bin, "systemctl")
        with open(fake, "w") as f:
            f.write(
                "#!/bin/bash\n"
                f'echo "XDG=${{XDG_RUNTIME_DIR:-unset}} $*" >>{shlex.quote(self.log)}\n'
                'case "$*" in *LoadState*) echo "$FAKE_LOADSTATE" ;; esac\n'
                "exit 0\n"
            )
        os.chmod(fake, 0o755)

    def base_env(self, **extra):
        env = {"SANDBOX_MACHINE_HOST": ALLOCATOR, "PATH": f"{self.bin}:/usr/bin:/bin", "HOME": self.tmp, "SB_UID": "4242", "SB_CGROUP": "sandbox.slice"}
        env.update(extra)
        return env

    def bash(self, body, env):
        script = (
            "set -uo pipefail\n"
            'die() { echo "DIE: $*"; exit 1; }\n'
            'warn() { echo "WARN: $*"; }\n'
            f"SB_STATE={shlex.quote(self.state)}\n"
            "SB_DEV_LABEL=org.sceny.sandbox.dev SB_RIG_LABEL=org.sceny.sandbox.rig SB_DEV_MAX=2\n"
            'pm() {\n'
            '  case "$*" in\n'
            '    *"container exists"*) return "${FAKE_EXISTS:-0}" ;;\n'
            '    *sandbox.dev=1*) printf "%s\\n" $FAKE_DEV ;;\n'
            '    *sandbox.rig=1*) printf "%s\\n" $FAKE_RIG ;;\n'
            "  esac\n"
            "}\n"
            f"{self.functions}\n{body}\n"
        )
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, env=env, timeout=120)

    def test_a_loaded_slice_passes_and_is_asked_on_the_user_bus_of_this_uid(self):
        r = self.bash("slice_check; echo OK", self.base_env(FAKE_LOADSTATE="loaded"))
        self.assertEqual(r.stdout.strip(), "OK")
        with open(self.log) as f:
            self.assertIn("XDG=/run/user/4242 --user show -p LoadState --value sandbox.slice", f.read())

    def test_a_slice_that_is_not_loaded_refuses_and_writes_nothing(self):
        r = self.bash("slice_check; echo OK", self.base_env(FAKE_LOADSTATE="not-found"))
        self.assertIn("DIE: sandbox.slice is not loaded", r.stdout)
        self.assertNotIn("OK", r.stdout)
        self.assertFalse(os.path.exists(os.path.join(self.tmp, ".config")))

    def test_no_user_bus_reads_as_not_loaded(self):
        r = self.bash("slice_check", self.base_env(FAKE_LOADSTATE=""))
        self.assertIn("DIE: sandbox.slice is not loaded", r.stdout)

    def test_a_rig_counts_dev_sessions_and_run_rigs_once_each(self):
        r = self.bash(
            "rig_running",
            self.base_env(FAKE_DEV="a b", FAKE_RIG="b c"),
        )
        self.assertEqual(r.stdout.strip(), "3")

    def test_a_rig_wait_with_a_free_slot_returns_holding_the_lock(self):
        r = self.bash(
            'rig_wait 60 && echo HELD && flock -n "$SB_STATE/.rigs.lock" true; echo "free=$?"',
            self.base_env(FAKE_DEV="a", FAKE_RIG=""),
        )
        self.assertIn("HELD", r.stdout)
        self.assertIn("free=1", r.stdout)

    def test_a_rig_wait_with_no_free_slot_gives_up_without_the_lock(self):
        r = self.bash(
            'rig_wait 0; echo "rc=$?"; flock -n "$SB_STATE/.rigs.lock" true; echo "free=$?"',
            self.base_env(FAKE_DEV="a b", FAKE_RIG=""),
        )
        self.assertIn("rc=1", r.stdout)
        self.assertIn("free=0", r.stdout)

    def test_the_lock_is_released_once_the_container_exists(self):
        r = self.bash(
            'rig_lock; SB_RUN_NAME=x; rig_release_when_started $$; '
            'flock -n "$SB_STATE/.rigs.lock" true; echo "free=$?"',
            self.base_env(FAKE_EXISTS="0"),
        )
        self.assertIn("free=0", r.stdout)


if __name__ == "__main__":
    unittest.main()
