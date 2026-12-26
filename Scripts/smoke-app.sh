#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
application="$project_root/.build/ProjectControl.app"
executable="$application/Contents/MacOS/ProjectControl"
smoke_directory=$(mktemp -d "${TMPDIR:-/tmp}/project-control-ui-smoke.XXXXXX")
database="$smoke_directory/project-control.sqlite"
snapshot="$smoke_directory/Agent Access/agent-snapshot.v1.json"
keychain_service="app.projectcontrol.local.ui-smoke.$(basename "$smoke_directory")"
application_pid=""

find_smoke_process() {
    expected_argument=$1
    for candidate_pid in $(pgrep -f "$executable" || true); do
        candidate_command=$(ps -p "$candidate_pid" -o command= 2>/dev/null || true)
        if printf '%s\n' "$candidate_command" | grep -Fq -- "$expected_argument"; then
            printf '%s\n' "$candidate_pid"
            return
        fi
    done
}

cleanup() {
    if [ -n "$application_pid" ] && kill -0 "$application_pid" 2>/dev/null; then
        kill "$application_pid"
    fi
    security delete-generic-password \
        -s "$keychain_service" \
        -a default-encryption-key \
        >/dev/null 2>&1 || true
    rm -rf "$smoke_directory"
}
trap cleanup EXIT INT TERM

"$project_root/Scripts/build-app.sh"

# PROJECT_CONTROL_SMOKE_HIDDEN=1 launches the app hidden and in the background,
# so the check does not take over the desktop.
open_flags=-Fn
if [ -n "${PROJECT_CONTROL_SMOKE_HIDDEN:-}" ]; then open_flags=-Fgjn; fi

launch_and_verify() {
    receipt="$1"
    application_pid=""
    open "$open_flags" "$application" --args \
        --ui-smoke-output "$receipt" \
        --ui-smoke-database "$database" \
        --ui-smoke-keychain-service "$keychain_service"

    attempt=0
    while [ "$attempt" -lt 100 ]; do
        application_pid=$(find_smoke_process "--ui-smoke-output $receipt")
        if [ -n "$application_pid" ] \
            && grep -Fxq sources "$receipt" 2>/dev/null; then
            break
        fi
        attempt=$((attempt + 1))
        sleep 0.1
    done

    if [ -z "$application_pid" ] || ! kill -0 "$application_pid" 2>/dev/null; then
        echo "Project Control did not remain running during the UI smoke test." >&2
        exit 1
    fi

    if [ ! -f "$receipt" ]; then
        echo "Project Control did not produce its UI smoke receipt." >&2
        exit 1
    fi

    for expected in \
        project-control-ui-smoke-v1 \
        persistence-ready \
        home \
        projects \
        work \
        usage \
        manager \
        attention \
        overview \
        relationships \
        reports \
        sources \
        settings
    do
        # Only a build with the token companion has a page for tokens.
        if [ "$expected" = usage ] && [ ! -d "$application/Contents/Resources/TokenCompanion" ]; then
            continue
        fi
        if ! grep -Fxq "$expected" "$receipt"; then
            echo "UI smoke receipt is missing: $expected" >&2
            exit 1
        fi
    done

    application_command=$(ps -p "$application_pid" -o command=)
    if ! printf '%s\n' "$application_command" | grep -Fq -- "--ui-smoke-output $receipt"; then
        echo "UI smoke receipt was not produced by the process under test." >&2
        exit 1
    fi

    application_info=$(lsappinfo info "$(lsappinfo find pid="$application_pid")")
    if ! printf '%s\n' "$application_info" | grep -Fq 'type="Foreground"'; then
        echo "Launch Services did not classify the smoke instance as a foreground app." >&2
        exit 1
    fi

    kill "$application_pid"
    attempt=0
    while kill -0 "$application_pid" 2>/dev/null && [ "$attempt" -lt 50 ]; do
        attempt=$((attempt + 1))
        sleep 0.1
    done
    application_pid=""
}

launch_and_verify "$smoke_directory/first-launch.txt"
launch_and_verify "$smoke_directory/relaunch.txt"

if [ ! -s "$snapshot" ]; then
    echo "Project Control did not publish its agent snapshot inside the isolated smoke directory." >&2
    exit 1
fi

echo "Project Control UI smoke passed for encrypted first launch, relaunch hydration, and every navigation section."
