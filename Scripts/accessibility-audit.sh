#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
application=${1:-"$project_root/.build/ProjectControl.app"}
executable="$application/Contents/MacOS/ProjectControl"

accessibility_enabled=""
if ! accessibility_enabled=$(
    /usr/bin/osascript \
        -e 'tell application "System Events" to get UI elements enabled' \
        2>/dev/null
) || [ "$accessibility_enabled" != "true" ]; then
    echo "Accessibility automation is not authorized for this terminal or CI host." >&2
    echo "Grant Accessibility access in System Settings, then rerun this gate." >&2
    exit 77
fi

if [ ! -x "$executable" ]; then
    "$project_root/Scripts/build-app.sh"
fi

if pgrep -f "$executable" >/dev/null 2>&1; then
    echo "Close existing Project Control instances before running the isolated Accessibility gate." >&2
    exit 75
fi

audit_directory=$(mktemp -d "${TMPDIR:-/tmp}/project-control-accessibility.XXXXXX")
fixtures_directory="$audit_directory/fixtures"
repository_directory="$fixtures_directory/repository"
database="$audit_directory/project-control.sqlite"
snapshot="$audit_directory/Agent Access/agent-snapshot.v1.json"
keychain_service="app.projectcontrol.local.ui-smoke.$(basename "$audit_directory")"
application_pid=""

delete_audit_keychain_items() {
    while security delete-generic-password \
        -s "$keychain_service" \
        >/dev/null 2>&1
    do
        :
    done
}

stop_application() {
    if [ -n "$application_pid" ] && kill -0 "$application_pid" 2>/dev/null; then
        kill "$application_pid" 2>/dev/null || true
        attempt=0
        while kill -0 "$application_pid" 2>/dev/null && [ "$attempt" -lt 100 ]; do
            attempt=$((attempt + 1))
            sleep 0.1
        done
    fi
    application_pid=""
}

find_audit_process() {
    expected_argument=$1
    matched_pid=""
    for candidate_pid in $(pgrep -f "$executable" || true); do
        candidate_command=$(ps -p "$candidate_pid" -o command= 2>/dev/null || true)
        if printf '%s\n' "$candidate_command" \
            | grep -Fq -- "$expected_argument"; then
            matched_pid=$candidate_pid
        fi
    done
    printf '%s\n' "$matched_pid"
}

run_audit_script() {
    audit_output=$(mktemp "$audit_directory/osascript-output.XXXXXX")
    /usr/bin/osascript \
        "$project_root/Scripts/accessibility-audit.applescript" "$@" \
        >"$audit_output" &
    audit_pid=$!
    audit_ticks=0
    while kill -0 "$audit_pid" 2>/dev/null; do
        if [ "$audit_ticks" -ge 3000 ]; then
            kill "$audit_pid" 2>/dev/null || true
            wait "$audit_pid" 2>/dev/null || true
            echo "Accessibility audit exceeded 300 seconds." >&2
            rm -f "$audit_output"
            return 124
        fi
        audit_ticks=$((audit_ticks + 1))
        sleep 0.1
    done
    set +e
    wait "$audit_pid"
    audit_status=$?
    set -e
    /bin/cat "$audit_output"
    rm -f "$audit_output"
    return "$audit_status"
}

cleanup() {
    stop_application
    delete_audit_keychain_items
    rm -rf "$audit_directory"
}
trap cleanup EXIT INT TERM

install -d -m 700 "$fixtures_directory" "$repository_directory"
for fixture in \
    codex-valid.json \
    claude-invalid.json \
    agent-loop-public-key.txt \
    agent-loop-invalid-receipt.json
do
    install -m 600 \
        "$project_root/Scripts/UIAuditFixtures/$fixture" \
        "$fixtures_directory/$fixture"
done

origin="$fixtures_directory/origin.git"
first_repository="$repository_directory/first"
second_repository="$repository_directory/second"
# Fixture repositories ignore the operator's global and system Git config
# (signing, template hooks, aliases), so the gate behaves the same anywhere.
fixture_git() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"; }
fixture_git init --bare --quiet "$origin"
fixture_git init --quiet "$first_repository"
printf '%s\n' '# Project Control accessibility fixture' \
    >"$first_repository/README.md"
fixture_git -C "$first_repository" add README.md
fixture_git -C "$first_repository" \
    -c user.name='Project Control UI Audit' \
    -c user.email='ui-audit@projectcontrol.invalid' \
    commit --quiet -m 'Create deterministic UI audit fixture'
fixture_git -C "$first_repository" remote add origin "$origin"
fixture_git -C "$first_repository" push --quiet -u origin HEAD
fixture_git clone --quiet "$origin" "$second_repository"

launch_audit_app() {
    receipt=$1
    open -Fn "$application" --args \
        --ui-smoke-output "$receipt" \
        --ui-smoke-database "$database" \
        --ui-smoke-keychain-service "$keychain_service" \
        --ui-audit-fixtures-directory "$fixtures_directory"

    application_pid=""
    attempt=0
    while [ "$attempt" -lt 200 ]; do
        application_pid=$(find_audit_process "--ui-smoke-output $receipt")
        if [ -n "$application_pid" ] \
            && kill -0 "$application_pid" 2>/dev/null \
            && [ -f "$receipt" ]; then
            # A menu-bar app can restore with no main window after a prior
            # close. Send the standard reopen event to the sole audited
            # instance so this gate verifies the real reopen lifecycle too.
            open "$application"
            return
        fi
        attempt=$((attempt + 1))
        sleep 0.1
    done
    echo "Project Control did not reach the requested UI-audit launch state." >&2
    exit 1
}

first_receipt="$audit_directory/first-launch.txt"
launch_audit_app "$first_receipt"
if ! grep -Fxq persistence-ready "$first_receipt"; then
    echo "The isolated critical-flow launch did not unlock persistence." >&2
    exit 1
fi
if [ ! -s "$snapshot" ]; then
    echo "The Accessibility launch did not isolate its agent snapshot." >&2
    exit 1
fi

critical_output=$(
    run_audit_script \
        critical \
        "$application_pid" \
        "$fixtures_directory"
)
recovery_code=$(
    printf '%s\n' "$critical_output" \
        | sed -n 's/^RECOVERY_CODE=//p' \
        | tr -d '\r'
)
printf '%s\n' "$critical_output" | sed '/^RECOVERY_CODE=/d'
if [ "${#recovery_code}" -ne 43 ]; then
    echo "The critical-flow audit did not return its temporary recovery code." >&2
    exit 1
fi
for artifact in project-control-backup.sqlite project-control-recovery.pcrk; do
    if [ ! -s "$fixtures_directory/$artifact" ]; then
        echo "The critical-flow audit did not create $artifact." >&2
        exit 1
    fi
done

stop_application
delete_audit_keychain_items

locked_receipt="$audit_directory/locked-launch.txt"
launch_audit_app "$locked_receipt"
if ! grep -Fxq persistence-locked "$locked_receipt"; then
    echo "Deleting the isolated Keychain item did not produce locked storage." >&2
    exit 1
fi
run_audit_script \
    locked \
    "$application_pid" \
    "$recovery_code"

stop_application

recovered_receipt="$audit_directory/recovered-relaunch.txt"
launch_audit_app "$recovered_receipt"
if ! grep -Fxq persistence-ready "$recovered_receipt"; then
    echo "Portable recovery did not survive an isolated app relaunch." >&2
    exit 1
fi
run_audit_script \
    navigation \
    "$application_pid"

stop_application

open -Fn "$application" --args \
    --ui-audit-fixtures-directory "$fixtures_directory"
attempt=0
while [ "$attempt" -lt 150 ]; do
    application_pid=$(
        find_audit_process \
            "--ui-audit-fixtures-directory $fixtures_directory"
    )
    if [ -n "$application_pid" ] && kill -0 "$application_pid" 2>/dev/null; then
        break
    fi
    attempt=$((attempt + 1))
    sleep 0.1
done
if [ -z "$application_pid" ]; then
    echo "Project Control did not launch for the fail-closed audit-mode check." >&2
    exit 1
fi
run_audit_script \
    invalid \
    "$application_pid"

echo "Automated Accessibility critical-flow gate passed in isolated storage."
echo "Complete the documented VoiceOver and system-panel review before release."
