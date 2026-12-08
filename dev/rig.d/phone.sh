#!/bin/bash
# The rig's phone: a network namespace, a private session bus, a private
# kdeconnectd and a headless Android emulator paired to it. Sourced by dev/rig,
# never run directly.
#
# Isolation, in one paragraph. Everything that talks to a phone runs in a user
# and network namespace of its own ("the holder"): the session bus, the daemon,
# adb, the emulator, scrcpy, the nested compositor and the shell. The namespace
# has one interface (dummy0, 10.255.0.2) and no route to anything real, so the
# owner's kdeconnectd, adb server and phone cannot hear it and it cannot hear
# them. Unix sockets cross namespaces, which is what lets the host side
# (`dev/rig exec`, hyprctl, grim) reach the rig. The PID namespace is NOT
# separate: never kill by name. Kill by recorded pid, by the OPR_RIG_ID tag, or
# by comparing /proc/<pid>/ns/net with the holder's.
#
# shellcheck shell=bash

RIG_NS_ADDR=10.255.0.2
RIG_NS_GATEWAY=10.255.0.1
RIG_NS_FORWARDS="1739 1764"
RIG_ADB_PORT=5037
RIG_EMU_PORT=5554
RIG_AVD_NAME=rig
RIG_PHONE_BOOT_TIMEOUT=240
# The emulator's mobile data link (eth0): the UDP redirect lands on this address.
RIG_EMU_DATA_ADDR=10.0.2.15
RIG_PHONE_DATA_TIMEOUT=240

RIG_IN_NS=()
RIG_NETNS_PID=""
RIG_BUS_PID=""
RIG_ADB_PID=""
RIG_EMU_PID=""
RIG_KDCD_PID=""

# ---------------------------------------------------------------- location ----

rig_ns_define() {
  # RIG_IN_NS is the prefix that puts a command into the rig's namespaces as
  # the same uid (nsexec.py keeps CAP_SYS_ADMIN, which sshfs needs to mount the
  # phone's storage). Empty while there is no holder (or with --no-phone): then
  # commands simply run on the host, with the rig's sandbox environment.
  RIG_IN_NS=()
  [[ -n ${RIG_NETNS_PID:-} ]] && kill -0 "$RIG_NETNS_PID" 2>/dev/null || return 0
  RIG_IN_NS=(python3 "$RIG_DIR/rig.d/nsexec.py" "$RIG_NETNS_PID" --)
}

rig_android_sdk() {
  # The SDK that has both the emulator and platform-tools; printed, or failure.
  local home candidate
  home=$(getent passwd "$(id -u)" | cut -d: -f6)
  for candidate in "${RIG_ANDROID_SDK:-}" "${ANDROID_SDK_ROOT:-}" "${ANDROID_HOME:-}" \
    "$RIG_HOST_HOME/Android/Sdk" "$home/Android/Sdk" /opt/android-sdk; do
    [[ -n $candidate && -x $candidate/emulator/emulator && -x $candidate/platform-tools/adb ]] || continue
    printf '%s\n' "$candidate"
    return 0
  done
  return 1
}

rig_phone_export_env() {
  # The rig's session bus once it exists, and the Android tools' homes inside
  # the sandbox (the adb key, the AVD, the emulator's console token), never the
  # owner's ~/.android.
  if [[ -n ${RIG_RUNTIME_DIR:-} && -S $RIG_RUNTIME_DIR/bus ]]; then
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$RIG_RUNTIME_DIR/bus"
  fi
  local sdk
  sdk=$(rig_android_sdk) || return 0
  RIG_ANDROID_SDK=$sdk
  export ANDROID_SDK_ROOT="$sdk" ANDROID_HOME="$sdk"
  export ANDROID_USER_HOME="$HOME/.android"
  export ANDROID_AVD_HOME="$HOME/.android/avd"
  export ANDROID_EMULATOR_HOME="$HOME/.android"
  case ":$PATH:" in
  *":$sdk/platform-tools:"*) ;;
  *) export PATH="$sdk/platform-tools:$sdk/emulator:$PATH" ;;
  esac
}

# ------------------------------------------------------------- prerequisites ----

rig_phone_require() {
  local missing=() tool sdk
  for tool in ip unshare socat dbus-daemon kdeconnectd kdeconnect-cli busctl \
    python3 sha256sum curl getent; do
    command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
  done
  ((${#missing[@]} == 0)) || rig_die "the phone side needs: ${missing[*]}"

  sdk=$(rig_android_sdk) ||
    rig_die "no Android SDK with emulator and platform-tools (set ANDROID_SDK_ROOT, or run with --no-phone)"
  [[ -r /dev/kvm && -w /dev/kvm ]] ||
    rig_die "the emulator needs /dev/kvm. Owner, once: sudo usermod -aG kvm $USER  (then log in again), or run with --no-phone"
  [[ -d $sdk/${RIG_ANDROID_IMAGE//;/\/} ]] ||
    rig_die "system image missing. Owner, once: $sdk/cmdline-tools/latest/bin/sdkmanager '$RIG_ANDROID_IMAGE'"
  unshare -Urn true 2>/dev/null ||
    rig_die "unprivileged user+network namespaces are off (kernel.unprivileged_userns_clone); the phone side needs them"
}

# ------------------------------------------------------------------- holder ----

rig_netns_start() {
  # A user, network and mount namespace (the mount one keeps the phone's
  # storage mount out of the owner's mount table). Its own loopback and one dummy interface. The
  # emulator needs a non-loopback address and a default route to resolve its
  # host-side names; nothing in here has a path out.
  local pidfile="$RIG_SESSION/netns.pid" i
  rm -f "$pidfile"
  setsid unshare -U "--map-user=$(id -u)" "--map-group=$(id -g)" --keep-caps -nm bash -c "
    ip link set lo up &&
    ip link add dummy0 type dummy &&
    ip addr add $RIG_NS_ADDR/24 dev dummy0 &&
    ip link set dummy0 multicast on up &&
    ip route add default via $RIG_NS_GATEWAY dev dummy0 &&
    echo \$\$ >'$pidfile' &&
    exec sleep infinity" >>"$RIG_LOGS/netns.log" 2>&1 </dev/null &
  for i in $(seq 1 50); do
    [[ -s $pidfile ]] && break
    sleep 0.1
  done
  [[ -s $pidfile ]] || rig_die "the network namespace did not come up (see $RIG_LOGS/netns.log)"
  RIG_NETNS_PID=$(<"$pidfile")
  [[ $(readlink "/proc/$RIG_NETNS_PID/ns/net") != "$(readlink /proc/$$/ns/net)" ]] ||
    rig_die "guard: the holder shares the owner's network namespace"
  rig_state_set netns_pid "$RIG_NETNS_PID"
  rig_ns_define
  rig_ok "network namespace (holder pid $RIG_NETNS_PID, $RIG_NS_ADDR, no route out)"
}

# ---------------------------------------------------------------------- bus ----

rig_bus_start() {
  # A session bus with no activation and no policy: nothing is started on
  # demand (no keyring, no portals), only what the rig starts by hand.
  local conf="$RIG_SESSION/bus.conf" i
  cat >"$conf" <<CONF
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <keep_umask/>
  <listen>unix:path=$RIG_RUNTIME_DIR/bus</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
CONF
  "${RIG_IN_NS[@]}" dbus-daemon --config-file="$conf" --nofork >>"$RIG_LOGS/bus.log" 2>&1 &
  RIG_BUS_PID=$!
  for i in $(seq 1 50); do
    [[ -S $RIG_RUNTIME_DIR/bus ]] && break
    sleep 0.1
  done
  [[ -S $RIG_RUNTIME_DIR/bus ]] || rig_die "the rig session bus did not start (see $RIG_LOGS/bus.log)"
  rig_state_set bus_pid "$RIG_BUS_PID"
  rig_phone_export_env
  rig_guard_bus
  rig_ok "session bus $DBUS_SESSION_BUS_ADDRESS (pid $RIG_BUS_PID)"
}

rig_guard_bus() {
  # Prove the bus in DBUS_SESSION_BUS_ADDRESS is the rig's, and that the owner's
  # kdeconnectd is not on it.
  [[ ${DBUS_SESSION_BUS_ADDRESS:-} == "unix:path=$RIG_RUNTIME_DIR/bus" ]] ||
    rig_die "guard: session bus is ${DBUS_SESSION_BUS_ADDRESS:-unset}, not the rig's"
  if busctl --user list --no-pager 2>/dev/null | grep -q 'org.kde.kdeconnect'; then
    [[ -n ${RIG_KDCD_PID:-} ]] || rig_die "guard: a KDE Connect daemon is on the rig bus before the rig started one"
  fi
}

# ----------------------------------------------------------------------- adb ----

rig_adb() { "${RIG_IN_NS[@]}" adb "$@"; }

rig_adb_listens_wide() {
  # A TCP listener on the port in the namespace on every address, as `adb -a`
  # opens its own and its forwards: not loopback only.
  "${RIG_IN_NS[@]}" ss -Hltn "sport = :$1" 2>/dev/null |
    awk '{ print $4 }' | grep -Eq '^(\*|0\.0\.0\.0|\[::\]):'
}

rig_adb_start() {
  # `-a` so the server listens on the namespace's address too: the phone's
  # payload connections to the daemon (ports 1739-1764) land on that address
  # and are carried to the phone by `adb forward`.
  "${RIG_IN_NS[@]}" adb -a -P "$RIG_ADB_PORT" nodaemon server >>"$RIG_LOGS/adb.log" 2>&1 &
  RIG_ADB_PID=$!
  rig_state_set adb_pid "$RIG_ADB_PID"
  # No adb client runs until this server listens: a client that finds no
  # server starts adb's own on loopback, this one then cannot bind its port,
  # and nothing answers at the namespace's address.
  local i
  for i in $(seq 1 50); do
    rig_adb_listens_wide "$RIG_ADB_PORT" && break
    kill -0 "$RIG_ADB_PID" 2>/dev/null || break
    sleep 0.2
  done
  rig_adb_listens_wide "$RIG_ADB_PORT" && kill -0 "$RIG_ADB_PID" 2>/dev/null ||
    rig_die "adb server is not listening on every address of the namespace (see $RIG_LOGS/adb.log)"
  rig_adb devices >/dev/null 2>&1 || rig_die "adb server did not start (see $RIG_LOGS/adb.log)"
  rig_ok "adb server (pid $RIG_ADB_PID, in the namespace)"
}

rig_adb_shell() { rig_adb -s "emulator-$RIG_EMU_PORT" shell "$@"; }

# ------------------------------------------------------------------ emulator ----

rig_avd_create() {
  # The AVD is written by hand: avdmanager needs Java and a lot of ceremony
  # for a file this small.
  local avd="$ANDROID_AVD_HOME/$RIG_AVD_NAME.avd" image=${RIG_ANDROID_IMAGE//;/\/}
  mkdir -p "$avd" "$ANDROID_AVD_HOME"
  cat >"$ANDROID_AVD_HOME/$RIG_AVD_NAME.ini" <<INI
avd.ini.encoding=UTF-8
path=$avd
path.rel=avd/$RIG_AVD_NAME.avd
target=android-$RIG_ANDROID_API
INI
  cat >"$avd/config.ini" <<INI
AvdId = $RIG_AVD_NAME
avd.ini.displayname = $RIG_AVD_NAME
PlayStore.enabled = no
abi.type = x86_64
disk.dataPartition.size = ${RIG_EMU_DATA_GB}G
hw.arc = false
hw.battery = yes
hw.cpu.arch = x86_64
hw.cpu.ncore = $RIG_EMU_CORES
hw.device.manufacturer = Google
hw.device.name = pixel_6
hw.gps = no
hw.gpu.enabled = yes
hw.gpu.mode = swiftshader_indirect
hw.gsmModem = yes
hw.initialOrientation = portrait
hw.lcd.density = $RIG_EMU_DENSITY
hw.lcd.height = $RIG_EMU_HEIGHT
hw.lcd.width = $RIG_EMU_WIDTH
hw.keyboard = yes
hw.mainKeys = no
hw.ramSize = $RIG_EMU_RAM_MB
hw.sdCard = no
hw.camera.back = none
hw.camera.front = none
hw.audioInput = no
hw.audioOutput = no
image.sysdir.1 = $image/
tag.display = Google APIs
tag.id = google_apis
target = android-$RIG_ANDROID_API
INI
}

rig_emulator_start() {
  rig_avd_create
  # The emulator keeps its crash dumps and temp files in $TMPDIR, so it gets
  # the rig's own and nothing lands in /tmp/android-<user>.
  TMPDIR="$RIG_TMPDIR" "${RIG_IN_NS[@]}" "$RIG_ANDROID_SDK/emulator/emulator" -avd "$RIG_AVD_NAME" \
    -no-window -no-audio -no-snapshot -no-boot-anim -no-metrics \
    -gpu swiftshader_indirect -port "$RIG_EMU_PORT" -no-passive-gps -wipe-data \
    >>"$RIG_LOGS/emulator.log" 2>&1 &
  RIG_EMU_PID=$!
  rig_state_set emulator_pid "$RIG_EMU_PID"
  rig_step "emulator starting (pid $RIG_EMU_PID, ${RIG_EMU_RAM_MB} MB, ${RIG_EMU_WIDTH}x${RIG_EMU_HEIGHT})"
}

rig_emulator_wait_boot() {
  local deadline=$((SECONDS + RIG_PHONE_BOOT_TIMEOUT)) booted=""
  while ((SECONDS < deadline)); do
    kill -0 "$RIG_EMU_PID" 2>/dev/null || rig_die "the emulator died while booting (see $RIG_LOGS/emulator.log)"
    booted=$(rig_adb_shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
    [[ $booted == 1 ]] && break
    sleep 2
  done
  [[ $booted == 1 ]] || rig_die "the emulator did not finish booting in ${RIG_PHONE_BOOT_TIMEOUT}s"
  rig_adb_shell settings put global stay_on_while_plugged_in 7 >/dev/null 2>&1
  rig_adb_shell settings put system screen_off_timeout 2147483647 >/dev/null 2>&1
  rig_adb_shell wm dismiss-keyguard >/dev/null 2>&1
  rig_ok "emulator booted ($(rig_adb_shell getprop ro.product.model | tr -d '\r'), Android $(rig_adb_shell getprop ro.build.version.release | tr -d '\r'))"
}

rig_emulator_wait_data() {
  # The UDP redirect into the phone delivers to eth0, the emulated mobile data
  # link. eth0 has no address until Android sets up its data call, which comes
  # well after boot_completed and later still on a loaded host; until then every
  # identity the daemon sends is dropped and the phone never answers.
  local deadline=$((SECONDS + RIG_PHONE_DATA_TIMEOUT))
  while ((SECONDS < deadline)); do
    if rig_adb_shell ip -4 addr show dev eth0 2>/dev/null | grep -q "inet $RIG_EMU_DATA_ADDR/"; then
      rig_ok "emulator's mobile data up ($RIG_EMU_DATA_ADDR on eth0)"
      return 0
    fi
    sleep 2
  done
  rig_phone_logcat
  rig_die "the emulator's mobile data did not come up in ${RIG_PHONE_DATA_TIMEOUT}s, so nothing reaches its KDE Connect (see $RIG_LOGS/phone-logcat.log)"
}

rig_emulator_routes_ns() {
  # True when the phone's default network has a route to the rig's address.
  rig_adb_shell ip route get "$RIG_NS_ADDR" 2>&1 | grep -q " via "
}

rig_emulator_wait_route() {
  # The daemon's identity reaches the phone from the rig's address, and the
  # app connects back to it through the phone's default network (Wi-Fi). When
  # the emulator sets wlan0's address again while Android installs Wi-Fi's
  # routes, the default route fails ("Network is unreachable") and Android does
  # not try again: every connect back fails, and the phone never shows up.
  # Turning Wi-Fi off and on makes Android install the routes again.
  local try wait=20 deadline note=""
  for try in 1 2 3 4; do
    deadline=$((SECONDS + wait))
    ((try > 1)) && note=", after $((try - 1)) Wi-Fi restart(s)"
    while ((SECONDS < deadline)); do
      if rig_emulator_routes_ns; then
        rig_ok "the emulator routes to the rig ($RIG_NS_ADDR)$note"
        return 0
      fi
      sleep 2
    done
    ((try == 4)) && break
    rig_warn "the emulator has no route to the rig ($RIG_NS_ADDR) after ${wait}s; turning its Wi-Fi off and on (try $try of 3)"
    rig_adb_shell cmd wifi set-wifi-enabled disabled >/dev/null 2>&1
    sleep 2
    rig_adb_shell cmd wifi set-wifi-enabled enabled >/dev/null 2>&1
    wait=40
  done
  rig_phone_logcat
  rig_die "the emulator has no route to the rig ($RIG_NS_ADDR) after 3 Wi-Fi restarts, so its KDE Connect cannot connect back (see $RIG_LOGS/phone-net.log)"
}

rig_phone_logcat() {
  # The phone's side of a failed step, kept with the rig's logs.
  rig_adb -s "emulator-$RIG_EMU_PORT" logcat -d -b all -v time >"$RIG_LOGS/phone-logcat.log" 2>&1
  # Where its packets can go: the KDE Connect app connects back to whatever
  # address an identity came from.
  {
    rig_adb_shell ip addr
    rig_adb_shell ip rule
    rig_adb_shell ip route show table all
    rig_adb_shell dumpsys connectivity
  } >"$RIG_LOGS/phone-net.log" 2>&1
}

# ------------------------------------------------------------ KDE Connect app ----

rig_kdc_apk() {
  # The pinned APK, fetched once, checked every time. Printed path, or failure.
  # A sandbox has no network: its image carries the APK in a read-only cache,
  # taken before any download and checked like a downloaded one.
  local dir="$RIG_TMP_ROOT/cache" apk got signer
  local seed="${RIG_KDC_APK_SEED_DIR:-/opt/sandbox/cache}/$RIG_KDC_APK_NAME"
  apk="$dir/$RIG_KDC_APK_NAME"
  mkdir -p "$dir"
  if [[ ! -s $apk && -s $seed ]]; then
    rig_step "taking $RIG_KDC_APK_NAME from $seed"
    cp "$seed" "$apk.part" && mv "$apk.part" "$apk" || {
      rm -f "$apk.part"
      return 1
    }
  fi
  if [[ ! -s $apk ]]; then
    rig_step "downloading $RIG_KDC_APK_NAME (once)"
    curl -fsSL --max-time 300 -o "$apk.part" "$RIG_KDC_APK_URL" || {
      rm -f "$apk.part"
      return 1
    }
    mv "$apk.part" "$apk"
  fi
  got=$(sha256sum "$apk" | cut -d' ' -f1)
  [[ $got == "$RIG_KDC_APK_SHA256" ]] || {
    rig_fail "KDE Connect APK hash $got is not the pinned $RIG_KDC_APK_SHA256"
    rm -f "$apk"
    return 1
  }
  local apksigner out
  apksigner=$(ls "$RIG_ANDROID_SDK"/build-tools/*/apksigner 2>/dev/null | tail -n1)
  if [[ -z $apksigner ]]; then
    rig_warn "no apksigner in the SDK build-tools; the APK is checked by hash only"
  elif ! rig_has_jdk; then
    # apksigner is a Java program; without a JDK it prints no signer at all.
    rig_warn "no JDK (no java on PATH or in JAVA_HOME), so apksigner cannot run; the APK is checked by hash only"
  else
    out=$("$apksigner" verify --print-certs "$apk" 2>&1)
    signer=$(sed -n 's/^Signer #1 certificate SHA-256 digest: //p' <<<"$out")
    [[ -n $signer ]] || {
      rig_fail "apksigner read no signer from the KDE Connect APK: $(head -n1 <<<"$out")"
      return 1
    }
    [[ $signer == "$RIG_KDC_APK_SIGNER_SHA256" ]] || {
      rig_fail "KDE Connect APK signer $signer is not the pinned one"
      return 1
    }
  fi
  printf '%s\n' "$apk"
}

rig_has_jdk() {
  [[ -n ${JAVA_HOME:-} && -x $JAVA_HOME/bin/java ]] || command -v java >/dev/null 2>&1
}

rig_kdc_app_ready() {
  # Android asks on the app's first launch whether it may post notifications,
  # and that dialog covers the pairing prompt. A cleared app (`dev/rig cold
  # begin`) asks again. This is the answer a person taps; the grants the plugin
  # makes itself (notification access, SMS, contacts, files) stay its own.
  local pkg=org.kde.kdeconnect_tp
  rig_adb_shell pm grant "$pkg" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1
  # A cleared app is stopped and listens for no daemon until it is opened.
  rig_adb_shell am start -n "$pkg/org.kde.kdeconnect.ui.MainActivity" >/dev/null 2>&1
}

rig_kdc_app_setup() {
  local apk pkg=org.kde.kdeconnect_tp perm
  apk=$(rig_kdc_apk) || rig_die "could not get the pinned KDE Connect APK"
  rig_adb -s "emulator-$RIG_EMU_PORT" install -g "$apk" >>"$RIG_LOGS/adb.log" 2>&1 ||
    rig_die "installing KDE Connect on the emulator failed (see $RIG_LOGS/adb.log)"
  for perm in READ_SMS SEND_SMS RECEIVE_SMS RECEIVE_MMS READ_CONTACTS READ_PHONE_STATE \
    READ_CALL_LOG POST_NOTIFICATIONS; do
    rig_adb_shell pm grant "$pkg" "android.permission.$perm" >/dev/null 2>&1
  done
  # A busy host makes the emulator's system UI miss its deadline; its "isn't
  # responding" dialog would cover the pairing prompt.
  rig_adb_shell settings put global hide_error_dialogs 1 >/dev/null 2>&1
  rig_adb_shell appops set "$pkg" MANAGE_EXTERNAL_STORAGE allow >/dev/null 2>&1
  rig_adb_shell appops set "$pkg" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
  # Notification access has to be granted before the app first links, or the
  # notifications plugin stays at "No permission" for that link.
  rig_adb_shell cmd notification allow_listener \
    "$pkg/org.kde.kdeconnect.plugins.notifications.NotificationReceiver" >/dev/null 2>&1
  # `cmd notification post` runs as the shell uid and needs to be allowed to post.
  rig_adb_shell pm grant com.android.shell android.permission.POST_NOTIFICATIONS >/dev/null 2>&1
  rig_adb_shell am start -n "$pkg/org.kde.kdeconnect.ui.MainActivity" >/dev/null 2>&1
  rig_ok "KDE Connect for Android $RIG_KDC_APK_NAME installed and permitted"
}

# ------------------------------------------------------------------- daemon ----

rig_kdcd_config() {
  local dir="$XDG_CONFIG_HOME/kdeconnect"
  mkdir -p "$dir"
  # The daemon drops identity packets that come from a local address, and the
  # emulator's host loopback looks local. So discovery runs the other way: the
  # daemon sends its identity to 127.0.0.1:1716, which the emulator redirects
  # into the phone (its mobile data link, once that is up: rig_emulator_wait_data),
  # and the phone connects back to its host (10.0.2.2:1716).
  cat >"$dir/config" <<CONF
[General]
customDevices=127.0.0.1
keyAlgorithm=EC
name=$RIG_KDC_NAME
CONF
}

rig_kdcd_start() {
  local forward i
  rig_adb -s "emulator-$RIG_EMU_PORT" emu redir add udp:1716:1716 >/dev/null 2>&1 ||
    rig_die "could not redirect UDP 1716 into the emulator"
  # The payload ports must reach the phone before the daemon links, or the
  # first notification icon download hangs for good and every later
  # notification with that icon is silently lost.
  for i in $(seq "${RIG_NS_FORWARDS% *}" "${RIG_NS_FORWARDS#* }"); do
    rig_adb -s "emulator-$RIG_EMU_PORT" forward "tcp:$i" "tcp:$i" >/dev/null 2>&1 ||
      rig_die "adb forward tcp:$i failed"
  done
  rig_kdcd_config
  # A Wayland client of the rig's compositor, as the plugin starts it: its
  # clipboard plugin reads the rig's clipboard through the compositor, so
  # what a copy here does (sent, or kept here) is what a person's daemon does.
  TMPDIR="$RIG_TMPDIR" QT_QPA_PLATFORM=wayland QT_FORCE_STDERR_LOGGING=1 \
    QT_LOGGING_RULES="kdeconnect*=true" \
    "${RIG_IN_NS[@]}" kdeconnectd >>"$RIG_LOGS/kdeconnectd.log" 2>&1 &
  RIG_KDCD_PID=$!
  rig_state_set kdeconnectd_pid "$RIG_KDCD_PID"
  for i in $(seq 1 100); do
    rig_kdcd_up && break
    kill -0 "$RIG_KDCD_PID" 2>/dev/null || rig_die "kdeconnectd died (see $RIG_LOGS/kdeconnectd.log)"
    sleep 0.2
  done
  rig_ok "kdeconnectd on the rig bus (pid $RIG_KDCD_PID), announcing as \"$RIG_KDC_NAME\""
}

rig_kdcd_up() { busctl --user list --no-pager 2>/dev/null | grep 'org.kde.kdeconnect ' >/dev/null; }

rig_kdc_devices() {
  # rig_kdc_devices <flag> — device ids from kdeconnect-cli (-a reachable,
  # --list-devices all known), one per line.
  kdeconnect-cli "$1" --id-only 2>/dev/null
}

# A tap target on the phone's current screen: the centre of the first node whose
# text is one of the given words. Reads uiautomator's XML on stdin.
RIG_UI_FIND='
import re, sys, xml.etree.ElementTree as ET
raw = sys.stdin.read()
end = raw.find("</hierarchy>")
if end < 0:
    sys.exit(1)
root = ET.fromstring(raw[raw.find("<?xml"):end + len("</hierarchy>")])
for want in sys.argv[1:]:
    for node in root.iter("node"):
        if node.get("text", "").strip().lower() == want.lower():
            m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds", ""))
            if m:
                x1, y1, x2, y2 = map(int, m.groups())
                print((x1 + x2) // 2, (y1 + y2) // 2)
                sys.exit(0)
sys.exit(1)
'

rig_phone_tap_text() {
  # rig_phone_tap_text <text>... — tap the first of these words on screen.
  local xy
  xy=$(rig_adb -s "emulator-$RIG_EMU_PORT" exec-out uiautomator dump /dev/tty 2>/dev/null |
    python3 -c "$RIG_UI_FIND" "$@") || return 1
  # shellcheck disable=SC2086 # "x y"
  rig_adb_shell input tap $xy >/dev/null 2>&1
}

rig_kdc_pair() {
  # Pair the rig's daemon with the emulator's app and accept on the phone. The
  # phone side is driven through its own screen, as a person would.
  local id="" deadline
  rig_emulator_wait_data
  rig_emulator_wait_route
  deadline=$((SECONDS + 90))
  while ((SECONDS < deadline)); do
    id=$(rig_kdc_devices --list-devices | head -n1)
    [[ -n $id ]] && break
    # The app may not listen yet when the daemon first sends its identity.
    kdeconnect-cli --refresh >/dev/null 2>&1
    sleep 3
  done
  if [[ -z $id ]]; then
    rig_phone_logcat
    rig_die "the emulator's KDE Connect never showed up (see $RIG_LOGS/kdeconnectd.log and $RIG_LOGS/phone-logcat.log)"
  fi
  rig_state_set phone_device_id "$id"
  if kdeconnect-cli --list-devices 2>/dev/null | grep -q "$id.*paired and reachable"; then
    rig_ok "already paired with the emulator ($id)"
    return 0
  fi
  # A pairing request lapses after 30 s on either side, so it is asked again.
  local asked=-100
  deadline=$((SECONDS + 120))
  while ((SECONDS < deadline)); do
    if ((SECONDS - asked >= 20)); then
      kdeconnect-cli -d "$id" --pair >>"$RIG_LOGS/kdeconnect-cli.log" 2>&1
      asked=$SECONDS
    fi
    if kdeconnect-cli --list-devices 2>/dev/null | grep -q "$id.*paired and reachable"; then
      rig_ok "paired with the emulator ($id)"
      return 0
    fi
    rig_adb_shell am start -n org.kde.kdeconnect_tp/org.kde.kdeconnect.ui.MainActivity >/dev/null 2>&1
    sleep 1
    rig_phone_tap_text "Wait" "Accept" "$RIG_KDC_NAME"
    sleep 2
  done
  rig_adb -s "emulator-$RIG_EMU_PORT" exec-out screencap -p >"$RIG_LOGS/pairing-failed.png" 2>/dev/null
  rig_die "pairing with the emulator did not complete (the phone's screen: $RIG_LOGS/pairing-failed.png)"
}

# -------------------------------------------------------------------- up/down ----

rig_phone_start() {
  # Before the display: the compositor and the shell run inside the namespace.
  # The emulator is not started here: its boot takes the CPU, and a compositor
  # that starts meanwhile loses its start-up race (rig_emulator_start, after it).
  rig_netns_start
  rig_bus_start
  rig_adb_start
}

rig_adb_wifi_start() {
  # The panel's screen link finds a phone by KDE Connect's address for it, as
  # adb over Wi-Fi. The emulator's adb port listens on loopback only, so a relay
  # on the namespace's address stands in for the phone's Wi-Fi adb.
  local port=$((RIG_EMU_PORT + 1)) i
  "${RIG_IN_NS[@]}" socat "TCP-LISTEN:$port,bind=$RIG_NS_ADDR,fork,reuseaddr" "TCP:127.0.0.1:$port" \
    >>"$RIG_LOGS/adb-wifi.log" 2>&1 </dev/null &
  rig_state_set adbwifi_pid "$!"
  # The plugin's own adb server (a socket in the runtime folder, not the rig's
  # port) finds the phone only through its own connection.
  install -d -m 700 "$RIG_RUNTIME_DIR/sceny.devices"
  for i in $(seq 1 30); do
    rig_adb connect "$RIG_NS_ADDR:$port" 2>/dev/null | grep -q "connected to" &&
      "${RIG_IN_NS[@]}" env "ADB_SERVER_SOCKET=localfilesystem:$RIG_RUNTIME_DIR/sceny.devices/adb.sock" \
        adb connect "$RIG_NS_ADDR:$port" 2>/dev/null | grep -q "connected to" && return 0
    sleep 0.3
  done
  rig_warn "adb over Wi-Fi to the emulator did not connect (the screen link will not find it)"
}

rig_phone_finish() {
  # After the display: boot is the slow part, and the display starts while it runs.
  rig_emulator_wait_boot
  rig_kdc_app_setup
  rig_kdcd_start
  rig_kdc_pair
  rig_adb_wifi_start
  rig_phone_host_snapshot "$RIG_EVIDENCE/host-phone-after-up.txt"
}

rig_stop_pid() {
  # rig_stop_pid <what> <pid> [seconds] — TERM then KILL, by pid only.
  local what=$1 pid=${2:-} wait=${3:-10}
  [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null || return 0
  rig_step "stopping $what (pid $pid)"
  rig_kill_tree "$pid" TERM
  rig_wait_gone "$pid" "$wait" || rig_kill_tree "$pid" KILL
  rig_wait_gone "$pid" 5 || rig_warn "$what (pid $pid) will not die"
}

rig_stop_phone() {
  RIG_KDCD_PID=$(rig_state_get kdeconnectd_pid 2>/dev/null || echo "")
  RIG_ADB_PID=$(rig_state_get adb_pid 2>/dev/null || echo "")
  RIG_EMU_PID=${RIG_EMU_PID:-$(rig_state_get emulator_pid 2>/dev/null || echo "")}
  RIG_BUS_PID=${RIG_BUS_PID:-$(rig_state_get bus_pid 2>/dev/null || echo "")}
  rig_stop_pid "kdeconnectd" "$RIG_KDCD_PID" 10
  rig_stop_pid "the adb Wi-Fi relay" "$(rig_state_get adbwifi_pid 2>/dev/null || echo "")" 5
  if [[ -n ${RIG_EMU_PID:-} ]] && kill -0 "$RIG_EMU_PID" 2>/dev/null; then
    # A clean power-off first: the emulator then removes its own lock files.
    rig_adb -s "emulator-$RIG_EMU_PORT" emu kill >/dev/null 2>&1
    rig_wait_gone "$RIG_EMU_PID" 20 || true
  fi
  rig_stop_pid "the emulator" "$RIG_EMU_PID" 10
  rig_stop_pid "adb" "$RIG_ADB_PID" 5
  rig_stop_pid "the session bus" "$RIG_BUS_PID" 5
}

rig_stop_netns_holder() {
  rig_stop_pid "the network namespace holder" "${RIG_NETNS_PID:-}" 5
}

# ------------------------------------------------------- the owner's own phone ----
#
# What the rig must not disturb: the owner's kdeconnectd, adb server and any
# emulator. Taken from /proc, read-only, and told apart from the rig's by
# network namespace, never by name alone.

rig_host_phone_pids() {
  local pid comm host_ns
  host_ns=$(readlink /proc/$$/ns/net)
  for pid in $(pgrep -x -u "$(id -u)" 'kdeconnectd|adb|qemu-system-x86|emulator' 2>/dev/null); do
    [[ $(readlink "/proc/$pid/ns/net" 2>/dev/null) == "$host_ns" ]] || continue
    comm=$(<"/proc/$pid/comm")
    # Only the adb server counts: the owner's own panel runs short-lived adb clients.
    if [[ $comm == adb ]]; then
      tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -q ' server' || continue
    fi
    printf '%s %s\n' "$pid" "$comm"
  done | sort -n
}

rig_phone_host_snapshot() {
  rig_host_phone_pids >"$1"
}

rig_phone_host_unchanged() {
  # rig_phone_host_unchanged <before-file> — failure and a diff when the owner's
  # kdeconnectd/adb/emulator set differs from before the rig. A process the
  # owner started meanwhile shows up as an addition; the report says so.
  local before=$1 now diff_out
  [[ -f $before ]] || return 2
  now=$(rig_host_phone_pids)
  diff_out=$(diff <(cat "$before") <(printf '%s\n' "$now") | grep '^[<>]' || true)
  [[ -z $diff_out ]] && return 0
  printf '%s\n' "$diff_out"
  return 1
}

# ------------------------------------------------------- what the checks ask ----

rig_ipc() { timeout 8 qs -p "$RIG_OMARCHY_PATH/shell" ipc call "$RIG_PLUGIN_ID" "$@"; }

rig_bridge_snapshot() { timeout 20 "$RIG_PLUGIN_SRC_ABS/bin/kdeconnect-bridge" snapshot; }

rig_phone_is_paired() {
  rig_bridge_snapshot | jq -e '[.devices[] | select(.paired and .reachable)] | length == 1' >/dev/null
}

rig_bridge_sees_battery() {
  rig_bridge_snapshot | jq -e '.devices[0].battery.charge >= 0' >/dev/null
}

rig_bridge_battery_is() {
  rig_bridge_snapshot | jq -e --argjson n "$1" '.devices[0].battery.charge == $n' >/dev/null
}

rig_bridge_has_notification() {
  rig_bridge_snapshot | jq -e --arg t "$1" '[.devices[0].notifications[] | tostring | contains($t)] | any' >/dev/null
}

rig_ipc_status_ok() {
  # Prints the panel's answer as it came, for the check's evidence.
  local out
  out=$(rig_ipc status 2>&1)
  printf '%s\n' "$out"
  jq -e '.daemon == true and .reachable == true' <<<"$out" >/dev/null 2>&1
}

# The demo conversation (thread 9001) has a picture message whose preview is
# absent in a fresh rig, which is what once made its bubble loop on itself.
rig_demo_conversation_opens() {
  rig_ipc demo "" >/dev/null || return 1
  rig_ipc openThread 9001 >/dev/null || return 1
  local deadline=$((SECONDS + 15))
  while ((SECONDS < deadline)); do
    rig_ipc smsStatus | jq -e '.open == 9001 and .loaded > 0' >/dev/null && { sleep 1; return 0; }
    sleep 0.5
  done
  return 1
}

# Whether a log on stdin has a binding loop the plugin can cause: at a file of
# the installed plugin, at no file, or at Omarchy's shared components (Ui/,
# Commons/), which the panel builds on. Qt names only the item that loops, not
# the binding that drove it, so a loop inside one of those components counts
# whoever caused it. A loop at another QML file of the shell (Omarchy's
# notifications, showing the emulator's notice) is the shell's own, unless
# the binding's place, the line Qt writes under it, is the plugin's.
rig_log_has_plugin_binding_loop() {
  awk -v dir="$RIG_PLUGINS_DIR/$RIG_PLUGIN_ID/" -v shell="$RIG_OMARCHY_PATH/shell/" '
    function shared(s) {
      return s ~ /(@|qs:@\/qs\/)(Ui|Commons)\// || index(s, shell "Ui/") || index(s, shell "Commons/")
    }
    loop && /\.qml:[0-9]+:[0-9]+$/ && index($0, dir) { found = 1 }
    { loop = 0 }
    /Binding loop detected/ {
      if (index($0, dir) || !/\.qml\[[0-9]/ || shared($0)) found = 1
      else loop = 1
    }
    END { exit !found }'
}

rig_shell_log_has_no_binding_loop_since() {
  ! tail -n +"$(($1 + 1))" "$RIG_LOGS/shell.log" | rig_log_has_plugin_binding_loop
}

# From the shell's latest start: a panel is made on its first opening, and a
# binding loop in it is logged once, then.
rig_shell_log_has_no_binding_loop_since_start() {
  ! awk '/^--- shell start/ { buf = "" } { buf = buf "\n" $0 } END { print buf }' "$RIG_LOGS/shell.log" | rig_log_has_plugin_binding_loop
}

# A shell started again, its panel opened while the first data is still
# arriving (where a handler that writes what a binding reads is caught).
rig_panel_opens_after_a_restart() {
  (cmd_restart_shell) >/dev/null 2>&1 || return 1
  local deadline=$((SECONDS + 60))
  until rig_ipc status >/dev/null 2>&1; do
    ((SECONDS < deadline)) || return 1
    sleep 1
  done
  sleep 8
  rig_ipc open >/dev/null || return 1
  sleep 4
  rig_ipc close >/dev/null
}

rig_bridge_ns() { timeout 90 "${RIG_IN_NS[@]}" "$RIG_PLUGIN_SRC_ABS/bin/kdeconnect-bridge" "$@"; }

rig_phone_id() { rig_bridge_snapshot | jq -r '.devices[0].id'; }

rig_phone_call_start() { rig_adb -s "emulator-$RIG_EMU_PORT" emu gsm call "$1" >/dev/null; }

rig_phone_call_end() { rig_adb -s "emulator-$RIG_EMU_PORT" emu gsm cancel "$1" >/dev/null; }

rig_ipc_call_is() { rig_ipc status | jq -e --arg s "$1" '(.call.state // "") == $s' >/dev/null; }

rig_ipc_call_is_not() { ! rig_ipc_call_is "$1"; }

rig_screen_ready() { rig_bridge_ns screen "$(rig_phone_id)" | jq -e '.state == "ready"' >/dev/null; }

rig_screen_open() { rig_bridge_ns screen-open "$(rig_phone_id)" --tiled --sound phone >/dev/null; }

rig_screen_window_open() { hyprctl clients -j | jq -e '[.[] | select(.class == "scrcpy")] | length >= 1' >/dev/null; }

rig_screen_window_gone() { ! rig_screen_window_open; }

# ------------------------------------------------------- adb's QR pairing ----
#
# The panel's QR pairing (`kdeconnect-bridge screen-pair`) against the
# emulator, end to end, with the code reaching `adb pair` on stdin (#284). Two
# things a phone does are played here. The scan: the payload the bridge encodes
# is read where it goes into qrencode, and handed to Android's own
# IAdbManager.enablePairingByQrCode, which Settings calls once its camera has
# read the code. The announcement: the emulator's mDNS stays inside its NAT, so
# an avahi-browse stand-in names the service at the namespace's address, where
# `adb forward` carries it into the phone. The rest is real: the bridge, its
# adb server, adbd's pairing server and the TLS connect after it.

RIG_ADB_SVC_QR_PAIR=9 # IAdbManager.enablePairingByQrCode(name, password)
RIG_ADB_SVC_PORT=10   # IAdbManager.getAdbWirelessPort()
RIG_ADB_SVC_STOP=11   # IAdbManager.disablePairing()

rig_phone_wireless_debugging_on() {
  # As a person turns it on: the setting, then Android's "Allow wireless
  # debugging on this network?" answered Allow, until the phone announces its
  # connect port. The setting can read 1 before Android has asked about the
  # network and put it back to 0, and adbd's TLS server comes up after it:
  # until then the port reads -1 (4294967295 in the parcel).
  local deadline=$((SECONDS + 60))
  while ((SECONDS < deadline)); do
    [[ $(rig_adb_shell settings get global adb_wifi_enabled 2>/dev/null | tr -d '\r') == 1 ]] ||
      rig_adb_shell settings put global adb_wifi_enabled 1 >/dev/null 2>&1
    rig_phone_connect_port >/dev/null && return 0
    rig_phone_tap_text "Allow" >/dev/null 2>&1
    sleep 1
  done
  return 1
}

rig_phone_connect_port() {
  # The port the phone's adbd takes TLS connections on (IAdbManager.
  # getAdbWirelessPort), printed; 1 while it announces none (-1 or 0).
  local word
  word=$(rig_adb_shell service call adb "$RIG_ADB_SVC_PORT" 2>/dev/null |
    sed -n 's/.*Parcel([[:space:]]*[0-9a-f]\{8\} \([0-9a-f]\{8\}\).*/\1/p')
  [[ -n $word ]] || return 1
  word=$((16#$word))
  ((word >= 1 && word <= 65535)) || return 1
  echo "$word"
}

rig_phone_wireless_debugging_state() {
  # What the phone says of Wireless debugging, for a run where it did not come up.
  echo "adb_wifi_enabled=$(rig_adb_shell settings get global adb_wifi_enabled 2>/dev/null | tr -d '\r')"
  echo "getAdbWirelessPort: $(rig_adb_shell service call adb "$RIG_ADB_SVC_PORT" 2>/dev/null | tr -d '\r' | tr -s ' \n' ' ')"
  rig_adb_shell logcat -d -s AdbDebuggingManager:V adbd:V 2>/dev/null | tr -d '\r' | tail -n 20
}

rig_phone_listening_ports() {
  # The phone's listening TCP ports, decimal, one per line.
  local hex
  rig_adb_shell "cat /proc/net/tcp /proc/net/tcp6" 2>/dev/null | tr -d '\r' |
    awk '$4 == "0A" { sub(/.*:/, "", $2); print $2 }' | sort -u |
    while read -r hex; do printf '%d\n' "$((16#$hex))"; done | sort -n
}

rig_ns_tcp_open() {
  # rig_ns_tcp_open ADDR PORT — 0 when a TCP connect to it from the namespace
  # succeeds; the connection closes at once, before a byte is sent.
  "${RIG_IN_NS[@]}" timeout 3 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2" 2>/dev/null
}

rig_plugin_adb() {
  # adb against the adb server the plugin under test uses: its own (a socket in
  # the runtime folder, #320), or, for a bridge from before it (a candidate
  # based on main), adb's default server, which in the namespace is the rig's.
  if grep -q 'ADB_SERVER_SOCKET' "$RIG_PLUGIN_SRC_ABS/bin/kdeconnect-bridge" 2>/dev/null; then
    "${RIG_IN_NS[@]}" env "ADB_SERVER_SOCKET=localfilesystem:$RIG_RUNTIME_DIR/sceny.devices/adb.sock" adb "$@"
  else
    rig_adb "$@"
  fi
}

rig_adb_qr_pair() {
  # rig_adb_qr_pair [scanned password] — runs the panel's QR pairing once and
  # prints what happened. 0 when the bridge paired, connected, and its adb
  # server holds the phone at the address it connected to. A password given is
  # what the phone takes instead of the QR's own: the pairing must then fail.
  local dir="$RIG_SESSION/adb-qr-pair" given=${1:-} id pid payload name password
  local before pair_port connect_port status=0 i wifi="$RIG_NS_ADDR:$((RIG_EMU_PORT + 1))"
  id=$(rig_phone_id) || { echo "no phone device id"; return 1; }
  rm -rf "$dir"
  mkdir -p "$dir/bin"
  cat >"$dir/bin/qrencode" <<EOF
#!/bin/bash
# What the phone's camera reads: the payload, kept, then the real qrencode.
cat >'$dir/payload'
exec '$(command -v qrencode)' "\$@" <'$dir/payload'
EOF
  cat >"$dir/bin/avahi-browse" <<EOF
#!/bin/bash
# What the phone announces over mDNS: the last argument is the service type.
for type; do :; done
cat "$dir/mdns\$type" 2>/dev/null || true
EOF
  chmod +x "$dir/bin/qrencode" "$dir/bin/avahi-browse"

  # As a person meets it: the plugin's adb server does not hold the phone yet.
  # It holds it at the rig's Wi-Fi adb relay (rig_adb_wifi_start), and adb lists
  # one transport per device, so the TLS connect after pairing would not show.
  rig_plugin_adb disconnect "$wifi" >/dev/null 2>&1
  rig_phone_wireless_debugging_on || {
    echo "Wireless debugging did not turn on on the phone: no connect port announced in 60 s"
    rig_phone_wireless_debugging_state
    rig_adb_shell settings put global adb_wifi_enabled 0 >/dev/null 2>&1
    rig_plugin_adb connect "$wifi" >/dev/null 2>&1
    return 1
  }
  before=$(rig_phone_listening_ports)
  "${RIG_IN_NS[@]}" env "PATH=$dir/bin:$PATH" "$RIG_PLUGIN_SRC_ABS/bin/kdeconnect-bridge" \
    screen-pair "$id" >"$dir/events" 2>"$dir/stderr" &
  pid=$!

  for i in $(seq 1 100); do
    [[ -s $dir/payload ]] && grep -q '"ev": "qr"' "$dir/events" 2>/dev/null && break
    sleep 0.2
  done
  payload=$(cat "$dir/payload" 2>/dev/null)
  name=$(sed -n 's/^WIFI:T:ADB;S:\([^;]*\);P:[^;]*;;$/\1/p' <<<"$payload")
  password=$(sed -n 's/^WIFI:T:ADB;S:[^;]*;P:\([^;]*\);;$/\1/p' <<<"$payload")
  if [[ -z $name || -z $password ]]; then
    echo "the bridge showed no QR code with a name and a password"
    status=1
  elif [[ $(jq -r 'select(.ev == "qr") | .ascii' "$dir/events") != "$(printf '%s' "$payload" | qrencode -t ASCII -m 0)" ]]; then
    echo "the QR code shown is not the payload the bridge encoded"
    status=1
  else
    echo "QR code shown for service $name"
    rig_adb_shell service call adb "$RIG_ADB_SVC_QR_PAIR" s16 "$name" s16 "${given:-$password}" >/dev/null
    for i in $(seq 1 50); do
      pair_port=$(comm -13 <(printf '%s\n' "$before") <(rig_phone_listening_ports) | head -n1)
      [[ -n $pair_port ]] && break
      sleep 0.2
    done
    connect_port=$(rig_phone_connect_port) || connect_port=0
    if [[ -z $pair_port ]] || ((connect_port == 0)); then
      echo "the phone opened no pairing port or announces no connect port (pairing ${pair_port:-none}, connect ${connect_port/#0/none})"
      rig_phone_wireless_debugging_state
      status=1
    else
      echo "phone pairing port $pair_port, connect port $connect_port"
      rig_adb -s "emulator-$RIG_EMU_PORT" forward "tcp:$pair_port" "tcp:$pair_port" >/dev/null
      rig_adb -s "emulator-$RIG_EMU_PORT" forward "tcp:$connect_port" "tcp:$connect_port" >/dev/null
    fi
    # Both ports answer at the address announced, so a refusal below is the
    # phone's answer to the code and not a route that leads nowhere.
    if ((!status)) && ! rig_ns_tcp_open "$RIG_NS_ADDR" "$pair_port"; then
      echo "nothing answers at $RIG_NS_ADDR:$pair_port, the pairing port announced"
      status=1
    elif ((!status)) && ! rig_ns_tcp_open "$RIG_NS_ADDR" "$connect_port"; then
      echo "nothing answers at $RIG_NS_ADDR:$connect_port, the connect port announced"
      status=1
    elif ((!status)); then
      printf '=;dummy0;IPv4;%s;_adb-tls-pairing._tcp;local;rig-phone.local;%s;%s;\n' \
        "$name" "$RIG_NS_ADDR" "$pair_port" >"$dir/mdns_adb-tls-pairing._tcp"
      printf '=;dummy0;IPv4;adb-rig;_adb-tls-connect._tcp;local;rig-phone.local;%s;%s;\n' \
        "$RIG_NS_ADDR" "$connect_port" >"$dir/mdns_adb-tls-connect._tcp"
    fi
  fi

  for i in $(seq 1 300); do
    kill -0 "$pid" 2>/dev/null || break
    ((status)) && break
    sleep 0.2
  done
  kill "$pid" 2>/dev/null
  local bridge_status=0
  wait "$pid" || bridge_status=$?
  echo "bridge exit $bridge_status, events:"
  jq -c 'del(.ascii)' "$dir/events"
  sed 's/^/stderr: /' "$dir/stderr"

  if ((!status)); then
    if [[ -n $given ]]; then
      # Refused by adb pair: the bridge found the phone, then the pairing failed.
      jq -e 'select(.ev == "paired")' "$dir/events" >/dev/null && status=1
      jq -sre '[.[].ev] | index("found") as $f | $f != null and (.[$f + 1:] == ["error"])' \
        "$dir/events" >/dev/null || {
        echo "the bridge did not find the phone and then fail to pair"
        status=1
      }
      ((bridge_status == 2)) || status=1
    else
      ((bridge_status)) && status=1
      jq -e 'select(.ev == "paired")' "$dir/events" >/dev/null || status=1
      jq -e 'select(.ev == "connected")' "$dir/events" >/dev/null || status=1
      local held
      held=$(rig_plugin_adb devices)
      printf '%s\n' "$held"
      grep -q "^$RIG_NS_ADDR:$connect_port[[:space:]]device" <<<"$held" || {
        echo "the plugin's adb server does not hold the phone at $RIG_NS_ADDR:$connect_port"
        status=1
      }
    fi
  fi

  # The phone and the plugin's adb server as they were.
  rig_adb_shell service call adb "$RIG_ADB_SVC_STOP" >/dev/null 2>&1
  if [[ -n ${pair_port:-} ]]; then
    rig_adb -s "emulator-$RIG_EMU_PORT" forward --remove "tcp:$pair_port" >/dev/null 2>&1
  fi
  if ((${connect_port:-0})); then
    rig_plugin_adb disconnect "$RIG_NS_ADDR:$connect_port" >/dev/null 2>&1
    rig_adb -s "emulator-$RIG_EMU_PORT" forward --remove "tcp:$connect_port" >/dev/null 2>&1
  fi
  rig_adb_shell settings put global adb_wifi_enabled 0 >/dev/null 2>&1
  rig_plugin_adb connect "$wifi" >/dev/null 2>&1
  rm -rf "$dir"
  return "$status"
}

rig_phone_battery_set() { rig_adb_shell dumpsys battery set level "$1" >/dev/null; }

rig_phone_notify() { rig_adb_shell "cmd notification post -t '$1' rig-$RANDOM '$2'" >/dev/null; }

# The phone's clipboard, read by dev/fixtures/rigclip: a dex run as the shell
# uid with app_process, which Android lets read the clipboard from the
# background. Built once per rig and pushed; nothing is installed on the phone.
RIG_CLIP_JAR=/data/local/tmp/rigclip.jar

rig_phone_clip_reader() {
  rig_adb_shell test -s "$RIG_CLIP_JAR" 2>/dev/null && return 0
  local jar
  jar=$("$RIG_DIR/fixtures/rigclip/build" "$RIG_SESSION/rigclip" 2>>"$RIG_LOGS/rigclip.log" | tail -n1)
  [[ -s $jar ]] || {
    rig_fail "the phone's clipboard reader did not build (see $RIG_LOGS/rigclip.log)"
    return 1
  }
  rig_adb -s "emulator-$RIG_EMU_PORT" push "$jar" "$RIG_CLIP_JAR" >>"$RIG_LOGS/rigclip.log" 2>&1
}

rig_phone_clipboard() {
  # The text of the phone's primary clip, empty when it has none; failure when
  # it could not be read.
  rig_phone_clip_reader || return 1
  rig_adb_shell "CLASSPATH=$RIG_CLIP_JAR app_process / rig.clip.Main"
}

rig_phone_clipboard_is() {
  local got
  got=$(rig_phone_clipboard) || return 1
  [[ $got == "$1" ]]
}

rig_phone_clipboard_is_not() {
  # Read, and something else: a failed read is never taken for "not there".
  local got
  got=$(rig_phone_clipboard) || return 1
  [[ $got != "$1" ]]
}

rig_copy_here() { printf '%s' "$1" | wl-copy >/dev/null 2>&1; }

rig_phone_clipboard_config() {
  # The clipboard plugin's own config file for the phone, beside the device's
  # plugin list.
  local plugins
  plugins=$(busctl --user call org.kde.kdeconnect "/modules/kdeconnect/devices/$(rig_phone_id)" \
    org.kde.kdeconnect.device pluginsConfigFile 2>/dev/null) || return 1
  plugins=${plugins#s \"}
  plugins=${plugins%\"}
  printf '%s\n' "${plugins%/*}/kdeconnect_clipboard/config"
}

rig_phone_auto_share_off() {
  # The clipboard plugin's own setting, in its file. Not isAutoShareDisabled:
  # KDE Connect reports it true while sendPassword is off, with autoShare on
  # and every other copy leaving.
  local config
  config=$(rig_phone_clipboard_config) || return 1
  grep -qx 'autoShare=false' "$config"
}

rig_phone_clipboard_reload() {
  # The plugin reads its file only as it loads: turned off and on, as the
  # bridge's start_clipboard_again does, the live plugin runs what the file
  # says. Done when its object is back on the bus.
  local dev
  dev=/modules/kdeconnect/devices/$(rig_phone_id)
  busctl --user call org.kde.kdeconnect "$dev" org.kde.kdeconnect.device \
    setPluginEnabled sb kdeconnect_clipboard false || return 1
  sleep 0.5
  busctl --user call org.kde.kdeconnect "$dev" org.kde.kdeconnect.device \
    setPluginEnabled sb kdeconnect_clipboard true || return 1
  local tries=40
  while ((tries--)); do
    busctl --user introspect org.kde.kdeconnect "$dev/clipboard" >/dev/null 2>&1 && return 0
    sleep 0.25
  done
  echo "the clipboard plugin's object did not come back on $dev/clipboard"
  return 1
}

rig_phone_auto_share_on() {
  # The user's own choice, as a user makes it: autoShare=true in the file,
  # read by the live plugin. The file as it was is kept for
  # rig_phone_auto_share_restore.
  local config
  config=$(rig_phone_clipboard_config) || return 1
  cp -p "$config" "$RIG_SESSION/clipboard-config.saved" || return 1
  sed -i '/^autoShare=/d' "$config"
  if grep -qx '\[General\]' "$config"; then
    sed -i '0,/^\[General\]$/s//[General]\nautoShare=true/' "$config"
  else
    sed -i '1i [General]\nautoShare=true' "$config"
  fi
  grep -qx 'autoShare=true' "$config" || {
    echo "autoShare=true did not go into $config"
    return 1
  }
  cat "$config"
  rig_phone_clipboard_reload
}

rig_phone_auto_share_restore() {
  # The file as rig_phone_auto_share_on found it, read by the live plugin.
  local config
  config=$(rig_phone_clipboard_config) || return 1
  [[ -f $RIG_SESSION/clipboard-config.saved ]] || return 1
  mv "$RIG_SESSION/clipboard-config.saved" "$config" || return 1
  cat "$config"
  rig_phone_clipboard_reload
}

rig_phone_clipboard_send() { rig_bridge_ns clipboard "$(rig_phone_id)"; }

# ----------------------------------------------------------------- operations ----

rig_phone_id() { rig_state_get phone_device_id; }

cmd_phone() {
  rig_select || rig_die "no rig for this owner; run 'dev/rig up' first"
  rig_export_env
  rig_guard_sandbox
  [[ -n ${RIG_NETNS_PID:-} ]] || rig_die "this rig has no phone (it was started with --no-phone)"
  local sub=${1:-status}
  shift || true
  case $sub in
  status)
    local id level
    id=$(rig_phone_id || true)
    level=$(rig_adb_shell dumpsys battery 2>/dev/null | sed -n 's/^ *level: //p' | tr -d '\r')
    printf '  emulator    pid %s, battery %s%%\n' "${RIG_EMU_PID:-?}" "${level:-?}"
    printf '  daemon      pid %s on %s\n' "$(rig_state_get kdeconnectd_pid || echo '?')" "$DBUS_SESSION_BUS_ADDRESS"
    printf '  device      %s\n' "${id:-?}"
    kdeconnect-cli --list-devices 2>&1 | sed 's/^/  /'
    ;;
  battery)
    case ${1:-} in
    unplug) rig_adb_shell dumpsys battery unplug >/dev/null ;;
    reset) rig_adb_shell dumpsys battery reset >/dev/null ;;
    '' | *[!0-9]*) rig_die "phone battery <0-100|unplug|reset>" ;;
    *) rig_adb_shell dumpsys battery set level "$1" >/dev/null ;;
    esac
    ;;
  notify)
    # A notification from the phone's own shell uid: title, then one text.
    local title=${1:?phone notify <title> <text>} text=${2:?phone notify <title> <text>}
    rig_adb_shell "cmd notification post -t '$title' rig-$RANDOM '$text'" >/dev/null
    ;;
  sms)
    # An incoming text, delivered by the emulator's modem. Never a send.
    local from=${1:?phone sms <555 number> <text>} text=${2:?phone sms <555 number> <text>}
    [[ $from == 555* || $from == +1555* ]] || rig_die "phone sms: use a 555 number"
    rig_adb -s "emulator-$RIG_EMU_PORT" emu sms send "$from" "$text"
    ;;
  clip)
    # What the phone's clipboard holds now, as its text.
    rig_phone_clipboard || rig_die "phone clip: the phone's clipboard could not be read (see $RIG_LOGS/rigclip.log)"
    printf '\n'
    ;;
  call)
    # An incoming call from a 555 number; `phone hangup <number>` ends it.
    local from=${1:?phone call <555 number>}
    [[ $from == 555* ]] || rig_die "phone call: use a 555 number"
    rig_phone_call_start "$from"
    ;;
  hangup) rig_phone_call_end "${1:?phone hangup <number>}" ;;
  shot)
    local out=${1:-$RIG_EVIDENCE/phone.png}
    rig_adb -s "emulator-$RIG_EMU_PORT" exec-out screencap -p >"$out"
    [[ -s $out ]] || rig_die "screencap wrote nothing"
    rig_ok "wrote $out"
    ;;
  pair)
    RIG_EMU_PID=$(rig_state_get emulator_pid || echo "")
    # The rig bus starts nothing on demand: with no daemon, kdeconnect-cli finds no phone.
    rig_kdcd_up || rig_die "pair: no kdeconnectd on the rig bus. On a cold rig the plugin's first run starts it; 'dev/rig cold daemon' starts the rig's for a step the plugin cannot take"
    rig_kdc_app_ready
    rig_kdc_pair
    ;;
  accept)
    # What a person does on the phone: open the app and accept the pairing.
    rig_adb_shell am start -n org.kde.kdeconnect_tp/org.kde.kdeconnect.ui.MainActivity >/dev/null 2>&1
    sleep 2
    # A fresh install first asks for permission to show notifications.
    rig_phone_tap_text "Allow" >/dev/null 2>&1 && sleep 1
    rig_phone_tap_text "Accept" "Wait" "$RIG_KDC_NAME" || rig_die "phone accept: nothing to accept on the phone's screen"
    ;;
  refresh)
    kdeconnect-cli --refresh
    ;;
  adb-pair)
    # The panel's adb QR pairing, once, against the emulator (#284).
    rig_adb_qr_pair "$@"
    ;;
  *) rig_die "phone: unknown subcommand $sub (status, battery, notify, sms, clip, call, hangup, shot, pair, accept, refresh, adb-pair)" ;;
  esac
}
