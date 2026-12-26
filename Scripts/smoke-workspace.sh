#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
application=${1:-"$project_root/.build/ProjectControl.app"}
audit=$(mktemp -d "${TMPDIR:-/tmp}/project-control-workspace.XXXXXX")
service="app.projectcontrol.local.ui-smoke.$(basename "$audit")"
pid=""
cleanup() {
    if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
    security delete-generic-password -s "$service" -a default-encryption-key >/dev/null 2>&1 || true
    rm -rf "$audit"
}
trap cleanup EXIT INT TERM
mkdir -m 700 "$audit/fixtures"
mkdir -m 700 "$audit/fixtures/codex" "$audit/fixtures/claude"
# Both tools are played by stand-ins: one lists sessions and proposes plans, one
# holds live sessions, the Manager's among them, and one plays the clouds of both.
for engine in coding-engine.py live-engine.py cloud-engine.py; do
    cp "$project_root/Tests/RuntimeFixtures/$engine" "$audit/fixtures/$engine"
    chmod 700 "$audit/fixtures/$engine"
done
# Fixture repositories ignore the operator's global and system Git config
# (signing, template hooks, aliases), so the gate behaves the same anywhere.
fixture_git() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"; }
# The sessions work in the first one. A command to all projects covers three of
# them and leaves out the one with a version.
for name in repository atlas harbor lantern; do
    mkdir -m 700 "$audit/fixtures/$name"
    fixture_git -C "$audit/fixtures/$name" init -q -b main
    printf 'Workspace fixture\n' > "$audit/fixtures/$name/README.md"
    fixture_git -C "$audit/fixtures/$name" add README.md
    fixture_git -C "$audit/fixtures/$name" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm 'Fixture'
done
fixture_git -C "$audit/fixtures/lantern" tag v1.0
# A folder plays GitHub for two of them, so that nothing uses the network. Claude
# Code's own list, which says that their owner trusts them, is put in place later:
# with it nobody would be asked at first.
trusted=""
for name in repository atlas; do
    address="https://github.com/example/$name.git"
    fixture_git init -q --bare -b main "$audit/fixtures/github/$name.git"
    fixture_git -C "$audit/fixtures/$name" config "url.$audit/fixtures/github/$name.git.insteadOf" "$address"
    fixture_git -C "$audit/fixtures/$name" remote add origin "$address"
    fixture_git -C "$audit/fixtures/$name" push -q -u origin main
    trusted="$trusted${trusted:+, }\"$audit/fixtures/$name\": {\"hasTrustDialogAccepted\": true}"
done
printf '{"projects": {%s}}\n' "$trusted" > "$audit/fixtures/trusted.json"
# PROJECT_CONTROL_SMOKE_HIDDEN=1 launches the app hidden and in the background,
# so the check does not take over the desktop.
open_flags=-Fn
if [ -n "${PROJECT_CONTROL_SMOKE_HIDDEN:-}" ]; then open_flags=-Fgjn; fi

# Only the app this script starts, never another copy that happens to run.
find_instance() { pgrep -n -f -- "--ui-smoke-output $1" || true; }

receipt="$audit/receipt.txt"
open "$open_flags" "$application" --args --ui-smoke-output "$receipt" --ui-smoke-database "$audit/project-control.sqlite" \
    --ui-smoke-keychain-service "$service" --ui-audit-fixtures-directory "$audit/fixtures" --workspace-flow
# This ends as soon as the app is done. A machine with few cores needs a while.
for attempt in $(seq 1 1500); do
    pid=$(find_instance "$receipt")
    if [ -f "$receipt" ]; then break; fi
    sleep 0.1
done
[ -f "$receipt" ] || { echo "Workspace smoke timed out." >&2; exit 1; }
cat "$receipt"
grep -Fxq workspace-flow-passed "$receipt"
for section in home work manager settings; do grep -Fxq "$section" "$receipt"; done
# A build with the token companion has counted tokens as well, and has a page for them.
if [ -d "$application/Contents/Resources/TokenCompanion" ]; then grep -Fxq usage "$receipt"; fi
# Ordinary relaunch verifies hydration without executing a prompt or collecting tokens.
kill "$pid" 2>/dev/null || true
sleep 1
pid=""
relaunch="$audit/relaunch.txt"
open "$open_flags" "$application" --args --ui-smoke-output "$relaunch" --ui-smoke-database "$audit/project-control.sqlite" --ui-smoke-keychain-service "$service"
for attempt in $(seq 1 600); do
    pid=$(find_instance "$relaunch")
    if [ -f "$relaunch" ]; then break; fi
    sleep 0.1
done
grep -Fxq persistence-ready "$relaunch"
echo 'Packaged workspace flows and encrypted relaunch passed using isolated fixtures.'
