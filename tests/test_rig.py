"""The rig's gaps from the regressions (#281, #535), on its shell functions.

Each test sources dev/rig's files into a bash of its own with the parts that
reach a compositor, an emulator or a namespace replaced by recorders, so
nothing here starts a rig. `dev/rig selftest cold` runs the cold end's part
of the selftest the same way."""

import hashlib
import json
import os
import shutil
import signal
import subprocess
import tempfile
import textwrap
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, ".."))
DEV = os.path.join(ROOT, "dev")

SOURCE = textwrap.dedent(f"""\
    set -uo pipefail
    RIG_DIR={DEV}
    source "$RIG_DIR/rig.conf"
    RIG_PLUGIN_SRC_ABS={ROOT}
    for f in lib lease display selftest phone checks cold; do source "$RIG_DIR/rig.d/$f.sh"; done
    rig_no_cores() {{ :; }}
    rig_phone_export_env() {{ :; }}
    """)

GOOD = "a" * 64
BAD = "b" * 64


class Bash:
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="rig-test.")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.env = {
            "HOME": os.path.join(self.tmp, "home"),
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "TMPDIR": self.tmp,
            "PAPERCLIP_SCRATCH_DIR": self.tmp,
            "RIG_TMP_ROOT": os.path.join(self.tmp, "registry"),
            "RIG_RUNTIME_ROOT": self.tmp,
            "LANG": "C.UTF-8",
        }
        os.makedirs(self.env["HOME"])

    def session(self):
        """A stand-in rig: its paths defined and its folders made."""
        return textwrap.dedent("""\
            mkdir -p "$RIG_TMP_ROOT"
            rig_define_paths "$(rig_new_session_dir)"
            mkdir -p "$RIG_SESSION" "$RIG_LOGS" "$RIG_STUB_BIN" "$RIG_HOME" "$RIG_RUNTIME_DIR"
            """)

    def bash(self, body, env=None):
        script = os.path.join(self.tmp, "t.sh")
        with open(script, "w") as f:
            f.write(SOURCE + body)
        return subprocess.run(["bash", script], capture_output=True, text=True, timeout=60,
                              env=dict(self.env, **(env or {})))

    def tool(self, folder, name, text):
        os.makedirs(folder, exist_ok=True)
        path = os.path.join(folder, name)
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o755)
        return path


class ScreenChecksWithoutSound(Bash, unittest.TestCase):
    """scrcpy finds no sound device in the rig, so the rig gives SDL its dummy driver."""

    def test_the_rig_environment_has_the_dummy_audio_driver(self):
        out = self.bash(self.session() + 'rig_export_env; printf "%s\\n" "${SDL_AUDIODRIVER-unset}"')
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(out.stdout.strip(), "dummy")

    def test_a_child_the_rig_starts_inherits_it(self):
        out = self.bash(self.session() + "rig_export_env; env | grep '^SDL_AUDIODRIVER='")
        self.assertEqual(out.stdout.strip(), "SDL_AUDIODRIVER=dummy")


class PluginBindingLoops(Bash, unittest.TestCase):
    """A binding loop counts when the plugin can cause it: at its own file, at
    none, or inside Omarchy's shared components; never Omarchy's own plugins."""

    def has_loop(self, line):
        script = self.session() + textwrap.dedent("""\
            printf '%s\\n' "$LINE" | sed -e "s|@PLUGIN@|$RIG_PLUGINS_DIR/$RIG_PLUGIN_ID|" -e "s|@SHELL@|$RIG_OMARCHY_PATH/shell|" | rig_log_has_plugin_binding_loop
            """)
        return self.bash(script, env={"LINE": line}).returncode == 0

    def test_a_loop_in_the_plugin_counts(self):
        self.assertTrue(self.has_loop('WARN scene: QML Item at qs://@PLUGIN@/MessagesView.qml[12:5]: Binding loop detected for property "height":'))

    def test_a_loop_at_no_file_counts(self):
        self.assertTrue(self.has_loop('WARN scene: QML Item: Binding loop detected for property "height":'))

    def test_a_loop_in_omarchys_own_notifications_does_not(self):
        self.assertFalse(self.has_loop('WARN scene: QML Service at file:///usr/share/omarchy/shell/plugins/notifications/Service.qml[23:1]: Binding loop detected for property "layout":'))
        self.assertFalse(self.has_loop('WARN scene: QML Service at @plugins/notifications/Service.qml[23:1]: Binding loop detected for property "layout":\n'
                                       'qs:///usr/share/omarchy/shell/plugins/notifications/Service.qml:521:3'))

    def test_a_loop_our_binding_causes_inside_an_omarchy_component_counts(self):
        # Qt names the item that loops, inside the component, not our binding that drove it.
        self.assertTrue(self.has_loop('WARN scene: QML QQuickItem at @Ui/Button.qml[6:23]: Binding loop detected for property "width"'))
        self.assertTrue(self.has_loop('WARN scene: QML QQuickItem at file://@SHELL@/Ui/Button.qml[6:23]: Binding loop detected for property "width"'))
        self.assertTrue(self.has_loop('WARN scene: QML QtObject at @Commons/Style.qml[3:1]: Binding loop detected for property "radius":\n'
                                      'qs:@/qs/Commons/Style.qml:9:5'))

    def test_a_loop_at_omarchys_file_through_our_binding_counts(self):
        self.assertTrue(self.has_loop('WARN scene: QML Service at @plugins/notifications/Service.qml[23:1]: Binding loop detected for property "layout":\n'
                                      'qs://@PLUGIN@/Panel.qml:120:9'))

    def test_a_plugin_line_after_the_loops_own_binding_line_does_not_count(self):
        self.assertFalse(self.has_loop('WARN scene: QML Service at @plugins/notifications/Service.qml[23:1]: Binding loop detected for property "layout":\n'
                                       'qs:///usr/share/omarchy/shell/plugins/notifications/Service.qml:521:3\n'
                                       'qs://@PLUGIN@/Panel.qml:120:9'))

    def test_a_log_without_a_loop_has_none(self):
        self.assertFalse(self.has_loop("INFO qml: nothing here"))


class ApkSigner(Bash, unittest.TestCase):
    """The pinned APK's signer check: BASH_ENV cannot change the java it runs, and no JDK says so."""

    def setUp(self):
        super().setUp()
        self.sdk = os.path.join(self.tmp, "sdk")
        # apksigner is a shell script that runs java, as the SDK's is.
        self.tool(os.path.join(self.sdk, "build-tools", "34.0.0"), "apksigner",
                  '#!/bin/bash\nexec java -jar apksigner.jar "$@"\n')
        self.good = os.path.join(self.tmp, "good")
        self.tool(self.good, "java", f'#!/bin/sh\necho "Signer #1 certificate SHA-256 digest: {GOOD}"\n')
        self.bad = os.path.join(self.tmp, "bad")
        self.tool(self.bad, "java", f'#!/bin/sh\necho "Signer #1 certificate SHA-256 digest: {BAD}"\n')
        self.bash_env = os.path.join(self.tmp, "bash_env")
        with open(self.bash_env, "w") as f:
            f.write(f'PATH="{self.bad}:$PATH"\n')
        cache = os.path.join(self.env["RIG_TMP_ROOT"], "cache")
        os.makedirs(cache)
        self.apk = os.path.join(cache, "org.kde.kdeconnect_tp_13517.apk")
        with open(self.apk, "wb") as f:
            f.write(b"not an apk")
        self.sha = hashlib.sha256(b"not an apk").hexdigest()

    def check(self, before="", path=None, env=None):
        path = path or f"{self.good}:$PATH"
        return self.bash(self.session() + before + textwrap.dedent(f"""\
            RIG_ANDROID_SDK={self.sdk}
            RIG_KDC_APK_SHA256={self.sha}
            RIG_KDC_APK_SIGNER_SHA256={GOOD}
            PATH="{path}"
            unset JAVA_HOME
            rig_kdc_apk
            """), env=env)

    def test_bash_env_does_not_reach_the_signer_check(self):
        out = self.check(before="rig_export_env\n", env={"BASH_ENV": self.bash_env, "ENV": self.bash_env})
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(out.stdout.strip(), self.apk)

    def test_without_the_rig_environment_bash_env_would_change_the_java(self):
        # The control: the same check with BASH_ENV left in place fails, so the test above bites.
        out = self.check(env={"BASH_ENV": self.bash_env})
        self.assertNotEqual(out.returncode, 0)
        self.assertIn("is not the pinned one", out.stderr)

    def test_no_jdk_says_so_and_checks_the_hash(self):
        tools = os.path.join(self.tmp, "tools")
        os.makedirs(tools)
        for name in ("bash", "sha256sum", "cut", "ls", "tail", "sed", "head", "mkdir", "env"):
            found = shutil.which(name)
            self.assertTrue(found, name)
            os.symlink(found, os.path.join(tools, name))
        out = self.check(path=tools)
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(out.stdout.strip(), self.apk)
        self.assertIn("no JDK", out.stderr)
        self.assertNotIn("not the pinned one", out.stderr)

    def test_an_apksigner_that_reads_no_signer_says_what_it_printed(self):
        self.tool(self.good, "java", '#!/bin/sh\necho "ERROR: not a ZIP archive" >&2; exit 1\n')
        out = self.check()
        self.assertNotEqual(out.returncode, 0)
        self.assertIn("read no signer", out.stderr)
        self.assertIn("not a ZIP archive", out.stderr)

    def test_a_wrong_signer_fails(self):
        self.tool(self.good, "java", f'#!/bin/sh\necho "Signer #1 certificate SHA-256 digest: {BAD}"\n')
        out = self.check()
        self.assertNotEqual(out.returncode, 0)
        self.assertIn(f"signer {BAD} is not the pinned one", out.stderr)


class PhonePairAfterColdBegin(Bash, unittest.TestCase):
    """`phone pair` on a cleared app: the daemon must be there, the dialog answered, the app opened."""

    def pair(self, daemon=True):
        calls = os.path.join(self.tmp, "calls")
        out = self.bash(self.session() + textwrap.dedent(f"""\
            rig_select() {{ :; }}
            rig_export_env() {{ :; }}
            rig_guard_sandbox() {{ :; }}
            RIG_NETNS_PID=1
            rig_kdcd_up() {{ {"true" if daemon else "false"}; }}
            rig_adb_shell() {{ printf 'adb shell %s\\n' "$*" >>{calls}; }}
            rig_kdc_pair() {{ printf 'pair\\n' >>{calls}; }}
            : >{calls}
            cmd_phone pair
            """))
        with open(calls) as f:
            return out, f.read().splitlines()

    def test_pair_allows_notifications_and_opens_the_app_first(self):
        out, calls = self.pair()
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(calls, [
            "adb shell pm grant org.kde.kdeconnect_tp android.permission.POST_NOTIFICATIONS",
            "adb shell am start -n org.kde.kdeconnect_tp/org.kde.kdeconnect.ui.MainActivity",
            "pair",
        ])

    def test_pair_with_no_daemon_says_how_to_start_one(self):
        out, calls = self.pair(daemon=False)
        self.assertNotEqual(out.returncode, 0)
        self.assertIn("no kdeconnectd on the rig bus", out.stderr)
        self.assertIn("dev/rig cold daemon", out.stderr)
        self.assertEqual(calls, [])

    def test_pair_grants_nothing_the_plugin_grants_itself(self):
        with open(os.path.join(DEV, "rig.d", "phone.sh")) as f:
            text = f.read()
        body = text[text.index("rig_kdc_app_ready() {"):]
        body = body[:body.index("\n}\n")]
        for grant in ("allow_listener", "READ_SMS", "READ_CONTACTS", "MANAGE_EXTERNAL_STORAGE"):
            self.assertNotIn(grant, body)


class PairWaitsForTheDataLink(Bash, unittest.TestCase):
    """The redirect into the phone lands on eth0, which has no address until the
    emulator's data call: discovery starts only once it has one (SCE-3310). The
    app connects back to the rig's address through the phone's default network,
    so discovery also waits for a route there, and turns Wi-Fi off and on when
    Android lost it while bringing Wi-Fi up (SCE-3357)."""

    VIA = "10.255.0.2 via 10.0.2.2 dev wlan0 table 1016 src 10.0.2.16 uid 2000"

    def pair(self, up_after, route_after=1, route_after_restarts=0):
        calls = os.path.join(self.tmp, "calls")
        out = self.bash(self.session() + textwrap.dedent(f"""\
            RIG_PHONE_DATA_TIMEOUT=60
            sleep() {{ SECONDS=$((SECONDS + ${{1%.*}})); }}
            rig_adb_shell() {{
              printf 'adb shell %s\\n' "$*" >>{calls}
              case $* in
              "ip -4 addr show dev eth0")
                (($(grep -c '^adb shell ip -4' {calls}) >= {up_after})) &&
                  printf '    inet 10.0.2.15/24 brd 10.0.2.255 scope global eth0\\n' ;;
              "ip route get 10.255.0.2")
                if (($(grep -c 'set-wifi-enabled enabled' {calls}) >= {route_after_restarts} &&
                  $(grep -c '^adb shell ip route get' {calls}) >= {route_after})); then
                  echo "{self.VIA}"
                else
                  echo "RTNETLINK answers: Network is unreachable" >&2
                fi ;;
              esac
              return 0
            }}
            rig_adb() {{ printf 'adb %s\\n' "$*" >>{calls}; echo logcat-text; }}
            kdeconnect-cli() {{
              printf 'kdeconnect-cli %s\\n' "$*" >>{calls}
              [[ $* == "--list-devices --id-only" ]] && echo phone-id
              [[ $* == --list-devices ]] && echo "- phone: phone-id (paired and reachable)"
              return 0
            }}
            : >{calls}
            rig_kdc_pair
            """))
        with open(calls) as f:
            return out, f.read().splitlines()

    def before_discovery(self, calls):
        return calls[:next(i for i, c in enumerate(calls) if c.startswith("kdeconnect-cli"))]

    def test_discovery_starts_once_eth0_has_its_address(self):
        out, calls = self.pair(up_after=3)
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(self.before_discovery(calls),
                         ["adb shell ip -4 addr show dev eth0"] * 3 + ["adb shell ip route get 10.255.0.2"])
        self.assertIn("mobile data up (10.0.2.15 on eth0)", out.stderr)
        self.assertIn("already paired", out.stderr)

    def test_no_data_link_fails_by_name_and_keeps_the_phone_log(self):
        out, calls = self.pair(up_after=10**9)
        self.assertNotEqual(out.returncode, 0)
        self.assertIn("mobile data did not come up", out.stderr)
        self.assertFalse(any(c.startswith("kdeconnect-cli") for c in calls), calls)
        self.assertIn("adb -s emulator-5554 logcat -d -b all -v time", calls)
        self.assertIn("phone-logcat.log", out.stderr)

    def test_discovery_waits_for_a_route_to_the_rig(self):
        out, calls = self.pair(up_after=1, route_after=4)
        self.assertEqual(out.returncode, 0, out.stderr)
        before = self.before_discovery(calls)
        self.assertEqual(before.count("adb shell ip route get 10.255.0.2"), 4)
        self.assertFalse(any("set-wifi-enabled" in c for c in calls), calls)
        self.assertIn("the emulator routes to the rig (10.255.0.2)", out.stderr)

    def test_a_lost_route_turns_wifi_off_and_on_and_names_the_try(self):
        out, calls = self.pair(up_after=1, route_after=1, route_after_restarts=1)
        self.assertEqual(out.returncode, 0, out.stderr)
        before = self.before_discovery(calls)
        self.assertEqual([c for c in before if "set-wifi-enabled" in c],
                         ["adb shell cmd wifi set-wifi-enabled disabled",
                          "adb shell cmd wifi set-wifi-enabled enabled"])
        self.assertIn("turning its Wi-Fi off and on (try 1 of 3)", out.stderr)
        self.assertIn("routes to the rig (10.255.0.2), after 1 Wi-Fi restart(s)", out.stderr)

    def test_no_route_after_three_restarts_fails_by_name_and_keeps_the_phone_net(self):
        out, calls = self.pair(up_after=1, route_after=10**9)
        self.assertNotEqual(out.returncode, 0)
        self.assertFalse(any(c.startswith("kdeconnect-cli") for c in calls), calls)
        self.assertEqual(sum(c == "adb shell cmd wifi set-wifi-enabled enabled" for c in calls), 3)
        self.assertIn("try 3 of 3", out.stderr)
        self.assertIn("no route to the rig (10.255.0.2) after 3 Wi-Fi restarts", out.stderr)
        self.assertIn("adb shell ip route show table all", calls)
        self.assertIn("phone-net.log", out.stderr)


class ColdStatus(Bash, unittest.TestCase):
    """`cold status` reports a warm rig; it is not a failure."""

    def test_a_warm_rig_is_reported_and_succeeds(self):
        out = self.bash(self.session() + textwrap.dedent("""\
            rig_select() { :; }
            rig_export_env() { :; }
            rig_guard_sandbox() { :; }
            rig_guard_nested_display() { :; }
            RIG_NETNS_PID=1
            cmd_cold status
            """))
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertIn("warm", out.stderr)
        self.assertNotIn("✗", out.stderr)


class SelftestReadsAllOfPs(Bash, unittest.TestCase):
    """The selftest's ps checks read ps's whole output: grep -q quitting early is no failure."""

    def test_a_rig_listed_before_a_long_tail_is_found(self):
        # More than a pipe holds after the match, so `cmd_ps | grep -q` meets SIGPIPE.
        out = self.bash(textwrap.dedent("""\
            cmd_ps() { echo "rig-a live"; head -c 300000 /dev/zero | tr '\\0' x; echo; }
            st_listed rig-a && echo listed
            ! st_ps_says rig-z && echo absent
            """))
        self.assertEqual(out.stdout.split(), ["listed", "absent"], out.stderr)

    def test_the_selftest_never_pipes_ps_into_grep_q(self):
        with open(os.path.join(DEV, "rig.d", "selftest.sh")) as f:
            self.assertNotIn("cmd_ps | grep -q", f.read())


class SelftestLeavesRealRigsAlone(Bash, unittest.TestCase):
    """The selftest's reap sees only its own scope: a real rig beside it keeps its keeper and compositor."""

    def test_a_scoped_scan_skips_a_tagged_process_out_of_its_scope(self):
        tag = "bystander.20000101-000000.%s" % os.urandom(3).hex()
        env = dict(self.env, OPR_RIG_ID=tag)
        proc = subprocess.Popen(["sleep", "60"], env=env)
        self.addCleanup(proc.wait)
        self.addCleanup(proc.kill)
        out = self.bash(textwrap.dedent(f"""\
            [[ -n $(rig_tagged_pids {tag}) ]] && echo seen
            [[ -z $(OPR_RIG_SCOPE=/a/selftest rig_tagged_pids {tag}) ]] && echo skipped
            """))
        self.assertEqual(out.stdout.split(), ["seen", "skipped"], out.stderr)

    def test_the_selftest_scopes_its_processes(self):
        with open(os.path.join(DEV, "rig.d", "selftest.sh")) as f:
            text = f.read()
        self.assertIn("export RIG_TMP_ROOT RIG_RUNTIME_ROOT RIG_KEEPER_INTERVAL OPR_RIG_SCOPE", text)
        self.assertIn("a real rig's process outside the test's scope is left alone", text)

    def test_a_lost_keeper_is_named_before_the_missing_socket(self):
        out = self.bash(self.session() + textwrap.dedent("""\
            sleep 0 & dead=$!; wait $dead
            printf '%s\\n' "$dead" >"$RIG_SESSION/keeper.pid"
            XDG_RUNTIME_DIR=$RIG_RUNTIME_DIR WAYLAND_DISPLAY=wayland-1
            rig_guard_nested_display
            """))
        self.assertNotEqual(out.returncode, 0)
        self.assertIn("keeper", out.stderr)
        self.assertNotIn("is not a socket", out.stderr)


class OnePhone(Bash, unittest.TestCase):
    """A second emulator is refused before it starts: two did not fit in a
    10 GB sandbox session, and the kernel killed qemu three times."""

    def rig(self, name, phone, created_ago=0, ttl=0):
        d = os.path.join(self.env["RIG_TMP_ROOT"], name)
        os.makedirs(d)
        with open(os.path.join(d, "rig.state"), "w") as f:
            f.write(f"plugin_id=sceny.devices\nphone={phone}\nowner_pid=\ncreated={int(time.time()) - created_ago}\nttl={ttl}\n")

    def running(self):
        return self.bash("rig_phone_running; echo \"rc=$?\"\n").stdout.split()

    def test_a_live_rig_with_a_phone_is_found(self):
        self.rig("sceny.devices.20261207-000000.aaaaaa", 1)
        self.assertEqual(self.running(), ["sceny.devices.20261207-000000.aaaaaa", "rc=0"])

    def test_a_rig_without_a_phone_or_past_its_ttl_is_not(self):
        self.rig("sceny.devices.20261207-000000.bbbbbb", 0)
        self.rig("sceny.devices.20261207-000000.cccccc", 1, created_ago=600, ttl=60)
        self.assertEqual(self.running(), ["rc=1"])

    def test_up_asks_before_it_makes_anything(self):
        with open(os.path.join(DEV, "rig")) as f:
            up = f.read().split("cmd_up() {")[1].split("\n}\n")[0]
        self.assertIn("((phone)) && phoned=$(rig_phone_running)", up)
        self.assertLess(up.index("rig_phone_running"), up.index("rig_new_session_dir"))
        self.assertLess(up.index("rig_phone_running"), up.index("rig_create_sandbox"))


class ColdEnd(Bash, unittest.TestCase):
    """`dev/rig cold end` takes a cold rig back to warm (#535): the selftest's part for it."""

    def test_the_selftest_passes(self):
        out = subprocess.run([os.path.join(DEV, "rig"), "selftest", "cold"], capture_output=True,
                             text=True, timeout=120, env=self.env)
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertIn("passed, 0 failed", out.stderr)
        self.assertNotIn("✗", out.stderr)

    def test_the_usage_names_end(self):
        with open(os.path.join(DEV, "rig.d", "cold.sh")) as f:
            self.assertIn("begin | end | status", f.read())


class RestartWaitsForThePluginsTarget(Bash, unittest.TestCase):
    """`restart-shell` returns once the plugin's IPC target is registered, not at the shell's ping (SCE-3270)."""

    def restart(self, ready_after_ms, installed=True, enabled=True, timeout=None):
        bin_dir = os.path.join(self.tmp, "bin")
        started = os.path.join(self.tmp, "started")
        calls = os.path.join(self.tmp, "calls")
        # The shell answers from its start; the plugin's target appears only
        # `ready_after_ms` later (never when negative), as a plugin that loads slowly.
        self.tool(bin_dir, "qs", textwrap.dedent(f"""\
            #!/bin/bash
            printf '%s\\n' "$*" >>{calls}
            ready=0
            if [[ -f {started} ]] && (({ready_after_ms} >= 0)); then
              (( $(date +%s%3N) - $(cat {started}) >= {ready_after_ms} )) && ready=1
            fi
            case " $* " in
            *" show "*)
              echo "target omarchy"
              ((ready)) && {{ echo "target sceny.devices"; echo "  function status(): string"; }}
              exit 0 ;;
            *" call sceny.devices "*)
              ((ready)) && {{ echo '{{}}'; exit 0; }}
              echo "Target not found" >&2; exit 1 ;;
            esac
            exit 1
            """))
        self.tool(bin_dir, "omarchy", textwrap.dedent(f"""\
            #!/bin/bash
            echo '[{{"id": "sceny.devices", "enabled": {"true" if enabled else "false"}}}]'
            """))
        with open(os.path.join(DEV, "rig")) as f:
            text = f.read()
        body = text[text.index("cmd_restart_shell() {"):]
        body = body[:body.index("\n}\n") + 3]
        out = self.bash(self.session() + textwrap.dedent(f"""\
            rig_select() {{ :; }}
            rig_export_env() {{ :; }}
            rig_guard_sandbox() {{ :; }}
            rig_guard_nested_display() {{ :; }}
            rig_guard_nested_shell() {{ :; }}
            rig_kill_tree() {{ :; }}
            rig_wait_gone() {{ :; }}
            rig_state_set() {{ :; }}
            rig_start_shell() {{ date +%s%3N >{started}; }}
            RIG_SHELL_PID=1
            {f'mkdir -p "$RIG_PLUGINS_DIR/$RIG_PLUGIN_ID"' if installed else ':'}
            : >{calls}
            """) + body + textwrap.dedent("""\
            cmd_restart_shell
            rig_ipc status
            """), env=dict({"PATH": bin_dir + ":" + self.env["PATH"]},
                           **({"RIG_PLUGIN_IPC_TIMEOUT": str(timeout)} if timeout else {})))
        with open(calls) as f:
            return out, f.read().splitlines()

    def test_a_plugin_that_loads_slowly_answers_once_the_restart_returns(self):
        out, _ = self.restart(2000)
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertNotIn("Target not found", out.stderr)
        self.assertIn("IPC target sceny.devices is registered", out.stderr)

    def test_a_target_never_registered_fails_loudly_within_the_bound(self):
        out, _ = self.restart(-1, timeout=2)
        self.assertNotEqual(out.returncode, 0)
        self.assertIn("has not registered the IPC target sceny.devices after 2s", out.stderr)

    def test_no_plugin_installed_has_no_target_to_wait_for(self):
        out, calls = self.restart(-1, installed=False, timeout=2)
        self.assertFalse(any("show" in c for c in calls), calls)
        self.assertIn("Target not found", out.stderr)

    def test_a_disabled_plugin_has_no_target_to_wait_for(self):
        out, calls = self.restart(-1, enabled=False, timeout=2)
        self.assertFalse(any("show" in c for c in calls), calls)


class Upgrade(Bash, unittest.TestCase):
    """`dev/rig upgrade`: the checkout is the package repo's next commit, so the installed clone fast-forwards."""

    def git(self, *args, cwd):
        return subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, check=True,
                              env=dict(self.env, GIT_CONFIG_NOSYSTEM="1")).stdout.strip()

    def test_an_installed_clone_fast_forwards_to_the_new_tree(self):
        src = os.path.join(self.tmp, "src")
        os.makedirs(src)
        self.git("init", "-q", "-b", "main", cwd=src)
        for name, text in (("manifest.json", '{"id": "sceny.devices"}\n'), ("old.qml", "old\n"), ("a.qml", "1\n")):
            with open(os.path.join(src, name), "w") as f:
                f.write(text)
        self.git("add", "-A", cwd=src)
        plugins = os.path.join(self.tmp, "plugins")
        build = self.bash(self.session() + f"RIG_PLUGIN_SRC_ABS={src}\nrig_build_package_repo\n"
                          "printf '%s\\n' \"$RIG_PKG_REPO\"\n")
        self.assertEqual(build.returncode, 0, build.stderr)
        repo = build.stdout.strip()
        clone = os.path.join(plugins, "sceny.devices")
        subprocess.run(["git", "clone", "-q", "file://" + repo, clone], check=True, env=self.env)

        os.remove(os.path.join(src, "old.qml"))
        with open(os.path.join(src, "a.qml"), "w") as f:
            f.write("2\n")
        self.git("add", "-A", cwd=src)
        commit = self.bash(textwrap.dedent(f"""\
            rig_define_paths {os.path.dirname(repo)}
            RIG_PLUGIN_SRC_ABS={src}
            rig_package_commit
            """))
        self.assertEqual(commit.returncode, 0, commit.stderr)

        # What `omarchy plugin update` does to the installed clone.
        self.git("fetch", "-q", "origin", "HEAD", cwd=clone)
        self.git("merge", "-q", "--ff-only", "FETCH_HEAD", cwd=clone)
        with open(os.path.join(clone, "a.qml")) as f:
            self.assertEqual(f.read(), "2\n")
        self.assertFalse(os.path.exists(os.path.join(clone, "old.qml")))
        self.assertEqual(self.git("rev-parse", "HEAD", cwd=clone), self.git("rev-parse", "HEAD", cwd=repo))

    def test_upgrade_is_a_verb(self):
        with open(os.path.join(DEV, "rig")) as f:
            text = f.read()
        self.assertIn("upgrade) cmd_upgrade", text)
        self.assertIn("omarchy plugin update \"$RIG_PLUGIN_ID\" --yes", text)


class CheckInstallsTheTree(Bash, unittest.TestCase):
    """`dev/rig check` cold-installs the tree as it is now, not the package the last `sync` built."""

    def test_check_runs_its_steps_through_rig_check_all(self):
        with open(os.path.join(DEV, "rig")) as f:
            text = f.read()
        body = text[text.index("cmd_check() {"):text.index("cmd_ci() {")]
        self.assertIn("rig_check_all", body)
        self.assertNotIn("rig_check_cold_install", body)

    def test_a_file_renamed_after_the_last_build_is_what_the_cold_install_sees(self):
        src = os.path.join(self.tmp, "src")
        os.makedirs(src)
        subprocess.run(["git", "init", "-q", "-b", "main"], cwd=src, check=True, env=self.env)
        for name, text in (("manifest.json", '{"id": "sceny.devices"}\n'), ("Old.qml", "old\n")):
            with open(os.path.join(src, name), "w") as f:
                f.write(text)
        out = self.bash(self.session() + textwrap.dedent(f"""\
            RIG_PLUGIN_SRC_ABS={src}
            rig_build_package_repo >/dev/null 2>&1
            mv {src}/Old.qml {src}/New.qml
            rig_plugin_installed() {{ return 1; }}
            for step in host_untouched lease shell_services_off manifest enable devices screenshot \\
              hidden repeat_install disable remove; do eval "rig_check_$step() {{ :; }}"; done
            rig_check_cold_install() {{ ls "$RIG_PKG_REPO" >"$RIG_SESSION/installed"; }}
            rig_check_all >/dev/null 2>&1
            cat "$RIG_SESSION/installed"
            """))
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(out.stdout.split(), ["New.qml", "manifest.json"])


class EventualChecksKeepTheirEvidence(Bash, unittest.TestCase):
    """A check that waits keeps every answer that changed and, when it fails, the shell's log."""

    def run_check(self, condition, budget):
        # Each pause moves bash's clock on by a second, so the attempts a budget holds do not
        # depend on how fast the machine runs them.
        return self.bash(self.session() + textwrap.dedent(f"""\
            sleep() {{ SECONDS=$((SECONDS + 1)); }}
            mkdir -p "$RIG_EVIDENCE"
            printf 'qml: the shell line\\n' >"$RIG_LOGS/shell.log"
            cond() {{ n=$(( $(cat "$RIG_SESSION/n" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$RIG_SESSION/n"; {condition}; }}
            rig_assert_eventually waits {budget} "it never came" cond >/dev/null 2>&1
            printf 'status=%s\\n' "$?"
            cat "$RIG_EVIDENCE/waits.log"
            """))

    def test_a_failure_keeps_each_new_answer_and_the_shell_log(self):
        out = self.run_check(
            'if ((n < 2)); then echo "Target not found"; else echo \'{"daemon":false}\'; fi; return 1', 10)
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertIn("status=1", out.stdout)
        self.assertEqual(out.stdout.count("Target not found"), 1)
        self.assertIn('{"daemon":false}', out.stdout)
        self.assertIn("still false after 10s", out.stdout)
        self.assertIn("qml: the shell line", out.stdout)

    def test_a_pass_keeps_the_answers_without_the_shell_log(self):
        out = self.run_check('echo "answer $n"; ((n >= 2))', 10)
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertIn("status=0", out.stdout)
        self.assertIn("answer 2", out.stdout)
        self.assertIn("pass after 2 attempt(s)", out.stdout)
        self.assertNotIn("qml: the shell line", out.stdout)


class HostCompareSeesEveryChange(Bash, unittest.TestCase):
    """The desktop guard compares whole snapshots: two windows that swap a value
    hold the same lines and still differ."""

    @staticmethod
    def snapshot(a, b, empty=False):
        clients = [] if empty else [
            {"address": "0xa", "focusHistoryID": a[0], "workspace": a[1]},
            {"address": "0xb", "focusHistoryID": b[0], "workspace": b[1]},
        ]
        return json.dumps({"available": True, "focused_window": "0xa", "clients": clients})

    def compare(self, before, after):
        for name, text in (("before.json", before), ("after.json", after)):
            with open(os.path.join(self.tmp, name), "w") as f:
                f.write(text)
        out = self.bash(f'rig_host_compare {self.tmp}/before.json {self.tmp}/after.json; echo "status=$?"')
        self.assertEqual(out.returncode, 0, out.stderr)
        return out.stdout

    def test_the_same_desktop_is_the_same(self):
        snap = self.snapshot((0, 1), (1, 2))
        out = self.compare(snap, snap)
        self.assertEqual(out.strip(), "status=0")

    def test_two_windows_that_swap_workspace_and_focus_differ(self):
        out = self.compare(self.snapshot((0, 1), (1, 2)), self.snapshot((1, 2), (0, 1)))
        self.assertIn("status=1", out)
        self.assertIn("< clients.0.workspace = 1", out)
        self.assertIn("> clients.0.workspace = 2", out)

    def test_a_list_emptied_differs(self):
        out = self.compare(self.snapshot((0, 1), (1, 2)), self.snapshot((0, 1), (1, 2), empty=True))
        self.assertIn("status=1", out)

    def test_no_desktop_is_nothing_to_compare(self):
        out = self.compare('{"available":false}', self.snapshot((0, 1), (1, 2)))
        self.assertEqual(out.strip(), "status=2")


class ShellOutlivesTheCommandThatStartedIt(Bash, unittest.TestCase):
    """`rig check` starts the shell again; a timeout that ends the check leaves it running."""

    def test_a_timeout_that_kills_the_starting_group_leaves_the_shell(self):
        stubs = os.path.join(self.tmp, "stubs")
        pidfile = os.path.join(self.tmp, "shell.pid")
        self.tool(stubs, "quickshell", f"#!/bin/bash\necho $$ >{pidfile}\nexec sleep 60\n")
        self.tool(stubs, "omarchy-shell", "#!/bin/bash\necho ok\n")
        script = os.path.join(self.tmp, "t.sh")
        with open(script, "w") as f:
            f.write(SOURCE + self.session() + textwrap.dedent("""\
                OMARCHY_PATH=/usr/share/omarchy
                rig_guard_nested_shell() { :; }
                rig_start_shell >/dev/null 2>&1 || exit 3
                echo started
                sleep 30
                """))
        env = dict(self.env, PATH=stubs + os.pathsep + self.env["PATH"])
        # The test kills the group itself: what `timeout` signals differs between coreutils.
        proc = subprocess.Popen(["bash", script], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                text=True, env=env, start_new_session=True)
        self.addCleanup(lambda: proc.poll() is None and os.killpg(proc.pid, signal.SIGKILL))
        self.assertEqual(proc.stdout.readline().strip(), "started", proc.stderr.read() if proc.poll() else "")
        deadline = time.monotonic() + 10
        while not (os.path.exists(pidfile) and os.path.getsize(pidfile)) and time.monotonic() < deadline:
            time.sleep(0.05)
        with open(pidfile) as f:
            pid = int(f.read())
        self.addCleanup(lambda: subprocess.run(["kill", "-KILL", str(pid)], capture_output=True))
        os.killpg(proc.pid, signal.SIGKILL)
        proc.wait(timeout=10)
        self.assertEqual(proc.returncode, -signal.SIGKILL)
        time.sleep(0.5)
        self.assertTrue(alive(pid), f"the shell {pid} ended with the group that started it")



def alive(pid):
    """True while pid runs; a zombie waiting for its reaper counts as ended."""
    try:
        with open(f"/proc/{pid}/stat") as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"
    except FileNotFoundError:
        return False


if __name__ == "__main__":
    unittest.main()
