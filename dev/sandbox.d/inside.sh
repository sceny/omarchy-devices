#!/bin/bash
# The inside of one sandbox container: unpack the commit, run ONE unit, leave
# its logs and evidence in /out, and exit with the unit's own status. `dev/
# sandbox` starts a fresh container per unit, so nothing a unit's code changes
# (its tree, develop's dev/, /out) reaches the next unit, and the host takes
# the verdict from the container's exit code, never from a file written here.
# Runs as the unprivileged `sandbox` user with no network and every writable
# path a size-limited tmpfs. It is Sceny's own code (the image holds develop's
# copy); the commit under test never replaces it.
#
# Inputs (read-only): /in/src.tar = `git archive` of the exact commit;
#                     /in/script.sh = an optional QA script (--script);
#                     /in/base.tar = `git archive` of an optional second commit
#                     (--base), which the script unit unpacks as a git tree in
#                     /work/base and names to the script in SANDBOX_BASE.
# Environment: SANDBOX_UNIT (unit-model, unit-bridge, pc-tests, pc-selftest,
#              gha-tests, qml-parse, manifest, rig-ci, script), SANDBOX_REPO (the
#              repository's owner/name), SANDBOX_HARNESS (develop | pr),
#              SANDBOX_SHA, SANDBOX_BASE_SHA (empty without --base).
#
# shellcheck shell=bash

set -uo pipefail

OUT=/out
SRC=/work/src
BASE=/work/base
UNIT=${SANDBOX_UNIT:-}
HARNESS=${SANDBOX_HARNESS:-develop}
REPO=${SANDBOX_REPO:-sceny/omarchy-devices}

# The plugin id the repository's manifest.json must carry, and the dev/ of the
# repository's own develop that the image holds. GHA Runners has no dev/ of its
# own: its image holds Devices' rig with that plugin's rig.conf (OWN_DEV=0).
OWN_DEV=1
case $REPO in
sceny/omarchy-devices)
  PLUGIN_ID=sceny.devices
  HARNESS_DEV=/opt/harness/dev
  ;;
sceny/omarchy-paperclipai)
  PLUGIN_ID=sceny.paperclipai
  HARNESS_DEV=/opt/harness/paperclipai/dev
  ;;
sceny/omarchy-gha-runners)
  PLUGIN_ID=jca.gha-runners
  HARNESS_DEV=/opt/harness/dev
  OWN_DEV=0
  ;;
*)
  printf '[sandbox] unknown repository %s\n' "$REPO" >&2
  exit 70
  ;;
esac

# Exit codes of the harness itself, apart from the unit's.
E_PREPARE=70
E_UNIT=71

mkdir -p "$OUT/logs" "$OUT/screenshots" "$SRC"

log() { printf '[sandbox %s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }

# unit <name> <command...>: run it in the tree, keep its output, return its status.
unit() {
  local name=$1 status
  shift
  log "unit $name: $*"
  (cd "$SRC" && "$@") >"$OUT/logs/$name.log" 2>&1
  status=$?
  log "unit $name: exit $status"
  return "$status"
}

# ----------------------------------------------------------------- prepare ----

if ! tar -x --no-same-owner --no-same-permissions -f /in/src.tar -C "$SRC" 2>"$OUT/logs/$UNIT.unpack.log"; then
  log "the archive did not unpack"
  exit "$E_PREPARE"
fi

# The checks come from Sceny's develop (the repository's own), so a commit
# cannot loosen the checks it is judged by. `--harness pr` keeps the commit's
# own dev/ (for a change to dev/ itself).
if [[ $HARNESS == develop && $OWN_DEV == 1 ]]; then
  rm -rf "$SRC/dev"
  cp -a "$HARNESS_DEV" "$SRC/dev"
fi

# The tests of that dev/ go with it (dev/sandbox.d/harness-tests): the commit's
# own copies test the dev/ they were written with, which is not this one.
# One the commit does not carry is a check it never had: it still tests dev/,
# and its reads of the commit's own files (workflows, standing texts) are left
# to the commit's own CI (SANDBOX_HARNESS_ADDED, each test's OWN_FILES).
harness_tests() {
  [[ $HARNESS == develop && $REPO == sceny/omarchy-devices && -d /opt/harness/tests ]] || return 0
  local path added=()
  while IFS= read -r path; do
    [[ -z $path || $path == \#* ]] && continue
    [[ -f $SRC/$path ]] || added+=("$path")
    rm -f "$SRC/$path"
    [[ -f /opt/harness/$path ]] && cp "/opt/harness/$path" "$SRC/$path"
  done <"$HARNESS_DEV/sandbox.d/harness-tests"
  export SANDBOX_HARNESS_ADDED="${added[*]}"
  log "the harness's tests are develop's (dev/sandbox.d/harness-tests)"
  ((${#added[@]} == 0)) || log "not on the commit, so its own files are not read by: ${added[*]}"
}

# dev/rig packages the tracked tree of a git checkout, so the rig units make
# one (the archive is files only), as does pc-tests; -f because the commit's own .gitignore would
# otherwise drop files the commit tracks.
git_tree() { # [dir] [sha]
  local dir=${1:-$SRC} sha=${2:-${SANDBOX_SHA:-unknown}}
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  export GIT_AUTHOR_NAME=sandbox GIT_AUTHOR_EMAIL=sandbox@invalid GIT_COMMITTER_NAME=sandbox GIT_COMMITTER_EMAIL=sandbox@invalid
  (
    cd "$dir" || exit 1
    git init -q -b sandbox . &&
      git add -f -A . &&
      git commit -q -m "sandbox: $sha"
  ) >>"$OUT/logs/$UNIT.git.log" 2>&1
}

# A repository without a dev/ of its own gets the image's rig after its git
# tree is made: untracked and excluded, so the rig's package (the tracked and
# not-ignored files) stays the plugin's own files.
add_rig() {
  ((OWN_DEV == 0)) || return 0
  rm -rf "$SRC/dev" && cp -a "$HARNESS_DEV" "$SRC/dev" && mkdir -p "$SRC/.git/info" &&
    printf '/dev/\n' >>"$SRC/.git/info/exclude"
}

# The base (--base) is only files the script installs and upgrades from; its
# dev/ is never run, so the checks stay develop's.
unpack_base() {
  [[ -r /in/base.tar ]] || return 0
  mkdir -p "$BASE" &&
    tar -x --no-same-owner --no-same-permissions -f /in/base.tar -C "$BASE" 2>"$OUT/logs/$UNIT.base-unpack.log" &&
    git_tree "$BASE" "${SANDBOX_BASE_SHA:-unknown}" &&
    export SANDBOX_BASE=$BASE
}

# The rig's phone cache holds the pinned KDE Connect APK; the run has no
# network to fetch it.
seed_rig() {
  [[ -d /opt/sandbox/cache ]] || return 0 # only Devices' image has a phone
  local cache=/tmp/omarchy-plugin-rig-$(id -u)/cache
  mkdir -p "$cache" && cp /opt/sandbox/cache/* "$cache"/
}

collect_rig() {
  [[ -d $OUT/rig ]] || return 0
  find "$OUT/rig" -type f -name '*.png' -exec cp -n {} "$OUT/screenshots/" \; 2>/dev/null
  return 0
}

# ------------------------------------------------------------------- units ----

status=0
case $UNIT in
unit-model) unit unit-model bash -c 'node --test tests/*.test.js' || status=$? ;;
unit-bridge)
  harness_tests || exit "$E_PREPARE"
  unit unit-bridge python3 -m unittest discover -s tests -v || status=$?
  ;;
gha-tests) unit gha-tests node --test test/ || status=$? ;;
qml-parse)
  unit qml-parse bash -c 'fmt=/usr/lib/qt6/bin/qmlformat; for f in *.qml; do "$fmt" "$f" >/dev/null || { echo "$f does not parse"; exit 1; }; done' || status=$?
  ;;
pc-tests)
  # its security rules read the tracked files (`git ls-files`)
  git_tree || exit "$E_PREPARE"
  unit pc-tests bash test/run_all.sh || status=$?
  ;;
pc-selftest) unit pc-selftest dev/rig selftest || status=$? ;;
manifest) unit manifest jq -e --arg id "$PLUGIN_ID" '.id == $id and .schemaVersion == 1' manifest.json || status=$? ;;
rig-ci | script)
  # These two units keep podman's default seccomp profile, which allows a new
  # user namespace: the rig's phone side runs in one (`unshare -Urn`,
  # dev/rig.d/phone.sh:94) and glycin's loaders start bwrap in one. A filter that
  # refuses it cannot tell those from hostile code, so the tests units get
  # the stricter profile (dev/sandbox.d/seccomp.py) and these do not. What
  # holds instead: no capability, no network, no host path, limits.
  ;;&
rig-ci)
  git_tree || exit "$E_PREPARE"
  add_rig || exit "$E_PREPARE"
  seed_rig
  # the rig's compositor start-up race is lost more often in a container
  RIG_COMPOSITOR_OUTSIDE_NS=1 RIG_COMPOSITOR_ATTEMPTS=60 unit rig-ci env dev/rig ci --evidence "$OUT/rig" || status=$?
  # A bring-up that failed keeps its logs only in this container: out with them.
  ((status)) && cp -r "/tmp/omarchy-plugin-rig-$(id -u)/last-failed-up" "$OUT/rig-up-failed" 2>/dev/null
  collect_rig
  ;;
script)
  # Exits 0 only when the rig came up and the QA script exited 0.
  [[ -r /in/script.sh ]] || {
    echo "no /in/script.sh: the host mounted no script" >"$OUT/logs/$UNIT.prepare.log"
    exit "$E_PREPARE"
  }
  git_tree || exit "$E_PREPARE"
  add_rig || exit "$E_PREPARE"
  unpack_base || exit "$E_PREPARE"
  seed_rig
  if RIG_COMPOSITOR_OUTSIDE_NS=1 RIG_COMPOSITOR_ATTEMPTS=60 unit script-up env dev/rig up --owner none --ttl 3000; then
    unit script env SANDBOX_OUT="$OUT" bash /in/script.sh || status=$?
  else
    status=$E_UNIT
    cp -r "/tmp/omarchy-plugin-rig-$(id -u)/last-failed-up" "$OUT/rig-up-failed" 2>/dev/null
  fi
  unit script-down dev/rig down || true
  collect_rig
  ;;
*)
  log "unknown unit '$UNIT'"
  exit "$E_UNIT"
  ;;
esac

log "done"
exit "$status"
