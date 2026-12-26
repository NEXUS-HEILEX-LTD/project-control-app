#!/bin/sh
set -eu

# Verifies a release candidate in two phases. Phase one only reads the
# candidate: architectures, every signature (including each Mach-O of the
# bundled Python), the expected Developer ID publisher, timestamps,
# entitlements, the notarization ticket, and Gatekeeper. No code from the
# candidate runs until all of that has passed. Phase two then runs the
# candidate's own structure, companion, and helper checks.

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
application=${1:-}
expected_team=${PROJECT_CONTROL_TEAM_ID:-}

if [ -z "$application" ]; then
    echo "usage: PROJECT_CONTROL_TEAM_ID=<team ID> $0 /path/to/ProjectControl.app" >&2
    exit 64
fi
if ! printf '%s\n' "$expected_team" | grep -Eq '^[A-Z0-9]{10}$'; then
    echo "Set PROJECT_CONTROL_TEAM_ID to the expected 10-character Developer ID Team ID." >&2
    echo "A release is accepted only from that publisher, not from any Developer ID." >&2
    exit 64
fi

contents="$application/Contents"
executable="$contents/MacOS/ProjectControl"
helper="$contents/Helpers/project-control-mcp"
runtime="$contents/Resources/TokenCompanion/Runtime"
# Apple's Developer ID requirement: an Apple-anchored chain whose intermediate
# is the Developer ID CA and whose leaf is a Developer ID Application
# certificate issued to the expected team.
requirement="anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$expected_team\""

for item in "$executable" "$helper"; do
    if [ ! -f "$item" ] || [ -L "$item" ]; then
        echo "Release candidate is missing $item or it is not a regular file." >&2
        exit 1
    fi
done
# The checkout decides whether the token companion, and Python with it, belongs
# in the app.
if [ -d "$project_root/Resources/TokenCompanion" ]; then
    if [ ! -d "$runtime" ] || [ -L "$runtime" ]; then
        echo "Release candidate is missing its bundled Python runtime." >&2
        exit 1
    fi
elif [ -e "$contents/Resources/TokenCompanion" ] || [ -L "$contents/Resources/TokenCompanion" ]; then
    echo "Release candidate holds a token companion that this checkout does not have." >&2
    exit 1
fi

work_directory=$(mktemp -d "${TMPDIR:-/tmp}/project-control-release-verify.XXXXXX")
cleanup() {
    rm -rf "$work_directory"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM

for item in "$executable" "$helper"; do
    architectures=$(xcrun lipo -archs "$item")
    if ! printf '%s\n' "$architectures" | awk '
      {
        for (i = 1; i <= NF; i += 1) {
          if ($i == "arm64") arm = 1
          if ($i == "x86_64") intel = 1
        }
        if (NF != 2 || !arm || !intel) exit 1
      }
    '; then
        echo "Release executables must be universal x86_64/arm64 binaries: $item" >&2
        exit 1
    fi
done

# The bundle signature, then the helper against the pinned publisher's
# designated requirement.
/usr/bin/codesign --verify --deep --strict --verbose=2 -R="$requirement" "$application"
/usr/bin/codesign --verify --strict -R="$requirement" "$helper"

# Mach-O files under Contents/Resources are sealed only as resource hashes of
# the app, so `--deep` never evaluates their own signatures. Check each one.
binaries="$work_directory/runtime-binaries.txt"
if [ -d "$runtime" ]; then
    /usr/bin/find "$runtime" -type f \( -name '*.so' -o -name '*.dylib' -o -path "$runtime/bin/*" \) \
        -print > "$binaries"
else
    : > "$binaries"
fi
checked_binaries=0
while IFS= read -r binary; do
    case "$(/usr/bin/file -b "$binary")" in
        *Mach-O*) ;;
        *) continue ;;
    esac
    /usr/bin/codesign --verify --strict -R="$requirement" "$binary"
    if ! /usr/bin/codesign --display --verbose=4 "$binary" 2>&1 \
        | grep -Eq '^CodeDirectory .*flags=.*runtime'; then
        echo "Bundled runtime binary is not signed with the hardened runtime: $binary" >&2
        exit 1
    fi
    checked_binaries=$((checked_binaries + 1))
done < "$binaries"
if [ -d "$runtime" ] && [ "$checked_binaries" -eq 0 ]; then
    echo "No bundled runtime binaries were found to verify." >&2
    exit 1
fi

for item in "$application" "$helper"; do
    details=$(/usr/bin/codesign --display --verbose=4 "$item" 2>&1)
    printf '%s\n' "$details" | grep -Fq 'Authority=Developer ID Application:'
    team=$(printf '%s\n' "$details" | awk -F= '$1 == "TeamIdentifier" { print $2 }')
    if [ "$team" != "$expected_team" ]; then
        echo "$item is signed by team '$team', not the expected $expected_team." >&2
        exit 1
    fi
    printf '%s\n' "$details" | grep -Eq '^Timestamp='
    printf '%s\n' "$details" | grep -Eq '^CodeDirectory .*flags=.*runtime'

    entitlements="$work_directory/$(basename "$item").plist"
    if ! /usr/bin/codesign --display --entitlements - --xml "$item" \
        > "$entitlements" 2>/dev/null; then
        echo "Unable to inspect signed entitlements for $item." >&2
        exit 1
    fi
    # An unsigned entitlement set prints nothing; a signed one must be empty.
    if [ -s "$entitlements" ] \
        && [ "$(/usr/bin/plutil -convert json -o - "$entitlements")" != "{}" ]; then
        echo "Signed release executables must carry no entitlements: $item" >&2
        exit 1
    fi
done

# Gatekeeper's verdict proves notarization only when assessments are enabled
# and the source it reports is a notarized Developer ID application.
if ! /usr/sbin/spctl --status 2>&1 | grep -Fq 'assessments enabled'; then
    echo "Gatekeeper assessments are disabled on this host, so its result would not prove notarization." >&2
    exit 1
fi
assessment=$(/usr/sbin/spctl --assess --type execute --verbose=4 "$application" 2>&1)
printf '%s\n' "$assessment"
if ! printf '%s\n' "$assessment" | grep -Fq 'source=Notarized Developer ID'; then
    echo "Gatekeeper did not accept the app as a notarized Developer ID application." >&2
    exit 1
fi
xcrun stapler validate "$application"

echo "Static verification passed: publisher $expected_team, hardened runtime, timestamps, entitlements, notarization ticket, and Gatekeeper."

# Phase two: only now run code from the candidate.
"$project_root/Scripts/verify-app-bundle.sh" "$application"

echo "Developer ID, hardened-runtime, Gatekeeper, notarization-ticket, and bundle verification passed."
