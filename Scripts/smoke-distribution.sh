#!/bin/sh
set -eu

application=${1:-}
if [ -z "$application" ]; then
    echo "usage: $0 /path/to/ProjectControl.app" >&2
    exit 64
fi

executable="$application/Contents/MacOS/ProjectControl"
if [ ! -x "$executable" ]; then
    echo "Packaged Project Control executable is missing." >&2
    exit 66
fi

smoke_directory=$(mktemp -d "${TMPDIR:-/tmp}/project-control-distribution-smoke.XXXXXX")
database="$smoke_directory/project-control.sqlite"
keychain_service="app.projectcontrol.local.ui-smoke.$(basename "$smoke_directory")"
application_pid=""

cleanup() {
    if [ -n "$application_pid" ] && kill -0 "$application_pid" 2>/dev/null; then
        kill "$application_pid" 2>/dev/null || true
    fi
    security delete-generic-password \
        -s "$keychain_service" \
        -a default-encryption-key \
        >/dev/null 2>&1 || true
    rm -rf "$smoke_directory"
}
trap cleanup EXIT INT TERM

# PROJECT_CONTROL_SMOKE_HIDDEN=1 launches the app hidden and in the background,
# so the check does not take over the desktop.
open_flags=-Fn
if [ -n "${PROJECT_CONTROL_SMOKE_HIDDEN:-}" ]; then open_flags=-Fgjn; fi

launch_and_verify() {
    receipt=$1
    application_pid=""
    open "$open_flags" "$application" --args \
        --ui-smoke-output "$receipt" \
        --ui-smoke-database "$database" \
        --ui-smoke-keychain-service "$keychain_service"

    # This ends as soon as the app is there. A machine with few cores needs a while.
    attempt=0
    while [ "$attempt" -lt 600 ]; do
        # Only the app this script starts, never another copy that happens to run.
        application_pid=$(pgrep -n -f -- "--ui-smoke-output $receipt" || true)
        if [ -n "$application_pid" ] && [ -f "$receipt" ]; then
            break
        fi
        attempt=$((attempt + 1))
        sleep 0.1
    done

    if [ -z "$application_pid" ] || ! kill -0 "$application_pid" 2>/dev/null; then
        echo "Packaged Project Control did not remain running." >&2
        exit 1
    fi
    if [ ! -f "$receipt" ]; then
        echo "Packaged Project Control did not produce a smoke receipt." >&2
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
            echo "Distribution smoke receipt is missing: $expected" >&2
            exit 1
        fi
    done

    application_command=$(ps -p "$application_pid" -o command=)
    if ! printf '%s\n' "$application_command" \
        | grep -Fq -- "--ui-smoke-output $receipt"; then
        echo "Smoke receipt was not produced by the packaged process under test." >&2
        exit 1
    fi

    application_info=$(lsappinfo info "$(lsappinfo find pid="$application_pid")")
    if ! printf '%s\n' "$application_info" | grep -Fq 'type="Foreground"'; then
        echo "Launch Services did not classify the packaged app as foreground." >&2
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

if [ ! -s "$database" ]; then
    echo "Packaged app did not preserve its local database across relaunch." >&2
    exit 1
fi

echo "Packaged application first-launch and relaunch smoke passed."
