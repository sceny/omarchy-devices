#!/bin/bash
# The script checks of R3 (docs/internals/releasing.md), run by dev/regression
# inside the sandbox after `dev/rig up`, with the candidate tree as the working
# directory.
#
# Writes $SANDBOX_OUT/features.tsv: feature, rule, how, result, evidence.
# A measured row is pass or fail. A "look" row is judged by a person from the
# screenshot named in its evidence. A "not yet" row is one this script does not
# measure; it is never written as a pass. Exits 1 when a measured row fails.

set -u

OUT_DIR="${SANDBOX_OUT:?SANDBOX_OUT is set by dev/sandbox run}"
mkdir -p "$OUT_DIR"
TSV="$OUT_DIR/features.tsv"
printf 'feature\trule\thow\tresult\tevidence\n' > "$TSV"

# The sandbox brings the rig up with no owner, and a rig with no owner is found
# only by its id.
RIG_SELECT=$(dev/rig ps --json | jq -r '.rigs[0].id') || exit 1
[[ -n $RIG_SELECT && $RIG_SELECT != null ]] || { echo "no rig is up" >&2; exit 1; }
export RIG_SELECT

failed=0

row() {
    printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" >> "$TSV"
}

measured() {
    local feature="$1" rule="$2" how="$3" evidence="$4"
    shift 4
    if "$@" > "$OUT_DIR/$evidence" 2>&1; then
        row "$feature" "$rule" "$how" pass "$evidence"
    else
        row "$feature" "$rule" "$how" fail "$evidence"
        failed=1
    fi
}

look() {
    row "$1" "$2" "$3" look "$4"
}

not_yet() {
    row "$1" "$2" "$3" "not yet" "-"
}

in_rig() {
    dev/rig exec -- "$@"
}

shell_json() {
    local dir
    dir=$(in_rig printenv XDG_CONFIG_HOME) || return 1
    printf '%s/omarchy/shell.json\n' "$dir"
}

loaded_code() {
    in_rig dev/loaded-code .
}

settings_persist() {
    local sj before after toggled again
    sj=$(shell_json) || return 1
    before="$OUT_DIR/shell-before.json"
    in_rig cat "$sj" > "$before" 2>/dev/null || printf '{}' > "$before"

    dev/rig restart-shell || return 1
    after="$OUT_DIR/shell-after-restart.json"
    in_rig cat "$sj" > "$after" 2>/dev/null || printf '{}' > "$after"
    [[ $(sha256sum < "$before") == "$(sha256sum < "$after")" ]] ||
        { echo "shell.json changed across a restart with no change made"; return 1; }

    toggled=$(dev/rig ipc fold notifications) || return 1
    echo "fold notifications -> $toggled"
    sleep 1
    in_rig cat "$sj" > "$OUT_DIR/shell-folded.json" || return 1
    jq -e --argjson v "$(jq -c '.notifications // false' <<<"$toggled")" \
        '[.. | objects | select(has("collapsed")) | .collapsed.notifications // false] | any(. == $v)' \
        "$OUT_DIR/shell-folded.json" >/dev/null ||
        { echo "the fold was not written to shell.json"; return 1; }

    dev/rig restart-shell || return 1
    in_rig cat "$sj" > "$OUT_DIR/shell-after-second-restart.json" || return 1
    jq -e --argjson v "$(jq -c '.notifications // false' <<<"$toggled")" \
        '[.. | objects | select(has("collapsed")) | .collapsed.notifications // false] | any(. == $v)' \
        "$OUT_DIR/shell-after-second-restart.json" >/dev/null ||
        { echo "the fold did not survive the restart"; return 1; }
}

clip_check() {
    local id
    id=$(dev/rig ps --json | jq -r '.rigs[0].id') || return 1
    [[ -n $id && $id != null ]] || { echo "no rig id"; return 1; }
    dev/clip-check --rig "$id"
}

versions_recorded() {
    {
        in_rig quickshell --version || true
        in_rig pacman -Q qt6-base || true
    } > "$OUT_DIR/versions.txt" 2>&1
    grep -Eiq 'quickshell.*[0-9]+\.[0-9]+' "$OUT_DIR/versions.txt" &&
        grep -Eq '^qt6-base [0-9]' "$OUT_DIR/versions.txt"
}

# Whether the candidate's panel declares an IPC function. A candidate from
# main lacks what only develop has; a row reaches its feature another way, or
# says what it did not measure.
candidate_has_ipc() {
    grep -q "function $1(" Panel.qml
}

main_page() {
    local info depth shown tries
    if ! candidate_has_ipc navInfo; then
        # Before the page stack (#148): one level of pages, `page main` leaves it.
        for tries in 1 2 3 4 5 6; do
            dev/rig ipc page main >/dev/null || return 1
            sleep 0.5
            shown=$(dev/rig ipc pageState | jq -r '.shown') || return 1
            [[ $shown == main ]] && return 0
        done
        return 1
    fi
    for tries in 1 2 3 4 5 6; do
        info=$(dev/rig ipc navInfo) || return 1
        depth=$(jq -r '.depth' <<<"$info") || return 1
        shown=$(jq -r '.shown' <<<"$info") || return 1
        if [[ $depth -gt 0 ]]; then
            dev/rig ipc goBack >/dev/null || return 1
        elif [[ $shown != main ]]; then
            dev/rig ipc page main >/dev/null || return 1
        else
            return 0
        fi
    done
    return 1
}

notifications_on_main() {
    local st
    st=$(dev/rig ipc status) || return 1
    jq -e '.notifications > 0 and (.sections | index("notifications") != null)' <<<"$st" >/dev/null
}

fold_notifications() {
    local want="$1" state tries
    for tries in 1 2; do
        state=$(dev/rig ipc fold notifications) || return 1
        [[ $(jq -r '.notifications // false' <<<"$state") == "$want" ]] && return 0
    done
    return 1
}

header_shots() {
    local tries
    dev/rig ipc open >/dev/null || return 1
    main_page || { echo "the panel did not return to its main page"; return 1; }
    dev/rig phone notify "Rig check" "Section header check" || return 1
    for tries in $(seq 1 40); do
        notifications_on_main && break
        sleep 0.5
    done
    notifications_on_main || { echo "Notifications is not on the main page"; return 1; }
    fold_notifications true || { echo "Notifications did not fold"; return 1; }
    sleep 1
    dev/rig screenshot "$OUT_DIR/headers-folded.png" || return 1
    fold_notifications false || { echo "Notifications did not open"; return 1; }
    sleep 1
    dev/rig screenshot "$OUT_DIR/headers-open.png" || return 1
}

# The upgrade a user gets (docs/internals/releasing.md, *Cold install and
# upgrade*): the live tag ($SANDBOX_BASE, from `dev/sandbox run --base`)
# installed over a setting, a setting changed through it, then `omarchy plugin update`
# to the candidate. Its shell.json entry and the firewall rules are read before
# and after; the candidate must answer, run its own files and read the setting.
# The sandbox's image has coreutils and no diffutils: no cmp, no diff.
same_file() { [[ $(sha256sum <"$1") == "$(sha256sum <"$2")" ]]; }

# lines_differ <before> <after>: the lines only before ("< ") and only after ("> ").
lines_differ() {
    local before after
    before=$(sort "$1") after=$(sort "$2")
    comm -23 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | sed '/^$/d; s/^/< /'
    comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | sed '/^$/d; s/^/> /'
}

upgraded=0
upgrade_from_live_tag() {
    local sj toggled kept again installed live=0
    sj=$(shell_json) || return 1
    in_rig sha256sum /etc/ufw/user.rules > "$OUT_DIR/ufw-before.txt" || return 1
    # The user's setting, made before the live tag is installed: a live tag
    # that does not load on this shell (v0.8.5 on Qt 6.12, #365) cannot make
    # one, and its users still have the settings they made before.
    toggled=$(dev/rig ipc fold notifications) || return 1
    echo "before the live tag: fold notifications -> $toggled"
    kept=$(jq -c '.notifications // false' <<<"$toggled") || return 1
    # The installed plugin moves to the live tag the way an update moves it, so
    # its shell.json entry stays (`dev/rig sync` removes and adds, which empties
    # it). It fails only on the restart when the live tag does not load.
    if dev/rig upgrade --tree "$SANDBOX_BASE"; then
        in_rig dev/loaded-code "$SANDBOX_BASE" ||
            { echo "the shell does not run the live tag's files"; return 1; }
        toggled=$(dev/rig ipc fold notifications) || return 1
        echo "live tag: fold notifications -> $toggled"
        kept=$(jq -c '.notifications // false' <<<"$toggled") || return 1
        live=1
    else
        installed=$(in_rig jq -r .version "${sj%/shell.json}/plugins/sceny.devices/manifest.json") || return 1
        [[ $installed == "$(jq -r .version "$SANDBOX_BASE/manifest.json")" ]] ||
            { echo "the live tag was not installed (installed: $installed)"; return 1; }
        echo "the live tag ($installed) does not load on this shell; the upgrade starts from the settings made before it"
        dev/rig logs shell 40
    fi
    sleep 1
    in_rig cat "$sj" > "$OUT_DIR/upgrade-shell-before.json" || return 1
    jq -e '[.. | objects | select(has("collapsed"))] | length > 0' "$OUT_DIR/upgrade-shell-before.json" >/dev/null ||
        { echo "the live tag wrote no settings to shell.json"; return 1; }

    dev/rig upgrade || return 1
    in_rig cat "$sj" > "$OUT_DIR/upgrade-shell-after.json" || return 1
    in_rig sha256sum /etc/ufw/user.rules > "$OUT_DIR/ufw-after.txt" || return 1
    same_file "$OUT_DIR/upgrade-shell-before.json" "$OUT_DIR/upgrade-shell-after.json" ||
        { echo "the upgrade changed shell.json with no change made"; lines_differ "$OUT_DIR/upgrade-shell-before.json" "$OUT_DIR/upgrade-shell-after.json"; return 1; }
    echo "shell.json unchanged by the upgrade"
    dev/rig ipc status >/dev/null || { echo "the panel does not answer after the upgrade"; return 1; }
    loaded_code || { echo "the shell does not run the candidate's files after the upgrade"; return 1; }
    # The candidate read the live tag's fold: folding again turns it the other way.
    again=$(dev/rig ipc fold notifications) || return 1
    echo "candidate: fold notifications -> $again"
    [[ $(jq -c '.notifications // false' <<<"$again") != "$kept" ]] ||
        { echo "the candidate did not read the live tag's fold"; return 1; }
    # The fold goes back to where the run had it.
    if [[ $live == 1 ]]; then
        dev/rig ipc fold notifications >/dev/null || return 1
    fi
    upgraded=1
}

firewall_kept() {
    [[ -s $OUT_DIR/ufw-before.txt && -s $OUT_DIR/ufw-after.txt ]] ||
        { echo "the upgrade did not run to the end"; return 1; }
    cat "$OUT_DIR/ufw-before.txt" "$OUT_DIR/ufw-after.txt"
    same_file "$OUT_DIR/ufw-before.txt" "$OUT_DIR/ufw-after.txt"
}

cold_first_run() {
    dev/rig cold begin || return 1
    dev/rig ipc status || return 1
    loaded_code || return 1
    dev/rig ipc open >/dev/null || return 1
    sleep 1
    dev/rig screenshot "$OUT_DIR/cold-card.png" || return 1
}

measured "Panel answers over IPC" \
    "The panel answers over IPC after the rig comes up" \
    "dev/rig ipc status" "ipc-status.log" \
    dev/rig ipc status

measured "Loaded code" \
    "The running shell runs the plugin's files" \
    "dev/loaded-code" "loaded-code.log" \
    loaded_code

measured "Settings persist across a restart" \
    "What the user arranged is still there after a shell restart, and nothing is written until a change" \
    "shell.json read back before and after a restart; dev/rig ipc fold" "settings-persist.log" \
    settings_persist

measured "Clipboard" \
    "The clipboard leaves on the user's act only" \
    "dev/clip-check --rig ID" "clip-check.log" \
    clip_check
# clip-check points the mouse where clipTargets (#636) says; a running panel
# without it leaves the mouse gestures unmeasured, and clip-check says so. The
# row above then holds the keys and reads only.
grep -q 'mouse gestures not measured' "$OUT_DIR/clip-check.log" &&
    not_yet "Clipboard, mouse gestures" \
        "A drag, a double or triple click and a middle click leave no selection to the shell" \
        "dev/clip-check points the mouse through IPC clipTargets, which the candidate has not"

measured "Versions recorded" \
    "The run records the Quickshell and Qt versions it tested" \
    "quickshell --version, pacman -Q qt6-base" "versions.txt" \
    versions_recorded

if header_shots > "$OUT_DIR/headers.log" 2>&1; then
    look "Section headers" \
        "Every header is one height, folded or open" \
        "dev/rig ipc fold notifications, dev/rig screenshot" "headers-folded.png, headers-open.png"
else
    row "Section headers" "Every header is one height, folded or open" \
        "dev/rig ipc fold notifications, dev/rig screenshot" fail "headers.log"
    failed=1
fi

if [[ -n ${SANDBOX_BASE:-} ]]; then
    measured "Upgrade from the live tag" \
        "Old settings are kept, IPC answers and the code matches after the upgrade" \
        "dev/rig sync --tree \$SANDBOX_BASE, dev/rig ipc fold, dev/rig upgrade, shell.json read back, dev/loaded-code" "upgrade.log" \
        upgrade_from_live_tag
    measured "Firewall rules across the upgrade" \
        "The firewall rules are unchanged by an upgrade" \
        "sha256sum /etc/ufw/user.rules before and after the upgrade" "firewall-upgrade.log" \
        firewall_kept
    # An upgrade that stopped half-way can leave the live tag installed while
    # the running shell still lists the candidate's functions, so loaded-code
    # cannot tell: the candidate is installed again and the shell started on it
    # before the rows after it.
    if [[ $upgraded != 1 ]]; then
        { dev/rig sync && dev/rig restart-shell; } >> "$OUT_DIR/upgrade.log" 2>&1
    fi
else
    not_yet "Upgrade from the live tag" \
        "Old settings are kept, IPC answers and the code matches after the upgrade" \
        "the run had no live tag beside the candidate (dev/sandbox run --base)"
    not_yet "Firewall rules across the upgrade" \
        "The firewall rules are unchanged by an upgrade" \
        "part of the upgrade, which did not run"
fi

measured "Panel answers on a cold computer" \
    "The panel runs with none of the plugin's packages installed" \
    "dev/rig cold begin, dev/rig ipc status, dev/loaded-code" "cold.log" \
    cold_first_run

look "First-run card" \
    "The first-run card installs what is missing in one password, then goes on" \
    "dev/rig cold begin, dev/rig ipc open, dev/rig screenshot" "cold-card.png"

not_yet "Two devices: profiles" \
    "A device's own changes go into its profile" \
    "needs a second device; the emulator is one phone"
not_yet "Media: seek" \
    "Nothing blinks on a seek" \
    "the emulator has no media player to seek"

exit "$failed"
