#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
release_archive=${1:-}
checksums=${2:-}

if [ -z "$release_archive" ] || [ -z "$checksums" ]; then
    echo "usage: $0 /path/to/ProjectControl-version-macOS.zip /path/to/SHA256SUMS" >&2
    exit 64
fi
if [ ! -f "$release_archive" ] || [ ! -f "$checksums" ]; then
    echo "Release archive or checksum manifest is missing." >&2
    exit 66
fi

archive_size=$(stat -f '%z' "$release_archive")
if [ "$archive_size" -gt 1073741824 ]; then
    echo "Release archive exceeds the one-gigabyte clean-machine limit." >&2
    exit 65
fi

archive_name=$(basename "$release_archive")
case "$archive_name" in
    *'
'*)
        echo "Release archive file name contains a newline." >&2
        exit 65
        ;;
esac

expected_hash=$(
    awk -v archive_name="$archive_name" '
        length($0) >= 66 && substr($0, 65, 2) == "  " {
            hash = substr($0, 1, 64)
            name = substr($0, 67)
            if (length(hash) == 64 && hash ~ /^[[:xdigit:]]+$/ \
                    && name == archive_name) {
                matches += 1
                expected = tolower(hash)
            }
        }
        END {
            if (matches != 1) {
                exit 1
            }
            print expected
        }
    ' "$checksums"
) || {
    echo "Checksum manifest must contain exactly one canonical entry for $archive_name." >&2
    exit 65
}
actual_hash=$(shasum -a 256 "$release_archive" | awk '{ print tolower($1) }')
if [ "$actual_hash" != "$expected_hash" ]; then
    echo "Release archive SHA-256 does not match the supplied manifest." >&2
    exit 65
fi

work_directory=$(mktemp -d "${TMPDIR:-/tmp}/project-control-clean-machine.XXXXXX")
cleanup() {
    rm -rf "$work_directory"
}
trap cleanup EXIT INT TERM

entry_names="$work_directory/archive-entry-names.txt"
if ! /usr/bin/zipinfo -1 "$release_archive" | awk '
    NR > 10000 { exit 1 }
    /^$/ || /^\// || /\\/ || /[[:cntrl:]]/ || /\/\// \
        || /(^|\/)\.($|\/)/ || /(^|\/)\.\.($|\/)/ {
        exit 1
    }
    $0 != "ProjectControl.app" && index($0, "ProjectControl.app/") != 1 {
        exit 1
    }
    { print }
    END { if (NR == 0) exit 1 }
' > "$entry_names"; then
    echo "Release archive paths or entry count violate the clean-machine policy." >&2
    exit 65
fi

if LC_ALL=C sort "$entry_names" | uniq -d | grep -q .; then
    echo "Release archive contains duplicate entry names." >&2
    exit 65
fi

if ! /usr/bin/ruby -e '
  seen = {}
  ARGF.each_line(chomp: true) do |name|
    key = name.unicode_normalize(:nfd).downcase
    abort if seen.key?(key)
    seen[key] = true
  end
' "$entry_names"; then
    echo "Release archive contains case- or Unicode-normalized path collisions." >&2
    exit 65
fi

entry_count=$(wc -l < "$entry_names" | tr -d ' ')
listing_statistics=$(/usr/bin/zipinfo -l "$release_archive" | awk '
    $1 ~ /^[-dl]/ && $4 ~ /^[0-9]+$/ {
        entries += 1
        total += $4
        type = substr($1, 1, 1)
        encrypted = substr($5, 1, 1)
        if (type != "-" && type != "d") unsafe = 1
        if (encrypted == "T" || encrypted == "B") unsafe = 1
        if (total > 2147483648) unsafe = 1
    }
    END {
        if (unsafe || entries == 0) exit 1
        print entries, total
    }
') || {
    echo "Release archive contains links, special/encrypted entries, or exceeds two GiB uncompressed." >&2
    exit 65
}
listed_entry_count=$(printf '%s\n' "$listing_statistics" | awk '{ print $1 }')
if [ "$listed_entry_count" -ne "$entry_count" ]; then
    echo "Release archive entry metadata is incomplete or unsupported." >&2
    exit 65
fi

for required_entry in \
    ProjectControl.app/Contents/Info.plist \
    ProjectControl.app/Contents/MacOS/ProjectControl \
    ProjectControl.app/Contents/Helpers/project-control-mcp
do
    if ! grep -Fxq "$required_entry" "$entry_names"; then
        echo "Release archive is missing $required_entry." >&2
        exit 65
    fi
done

extraction_directory="$work_directory/extracted"
install -d -m 700 "$extraction_directory"
/usr/bin/ditto -x -k "$release_archive" "$extraction_directory"
application_count=$(find "$extraction_directory" -maxdepth 2 -type d -name 'ProjectControl.app' | wc -l | tr -d ' ')
if [ "$application_count" -ne 1 ]; then
    echo "Release archive must contain exactly one ProjectControl.app." >&2
    exit 1
fi
application=$(find "$extraction_directory" -maxdepth 2 -type d -name 'ProjectControl.app' -print)

"$project_root/Scripts/verify-release.sh" "$application"
"$project_root/Scripts/smoke-distribution.sh" "$application"
"$project_root/Scripts/smoke-mcp.sh" \
    "$application/Contents/Helpers/project-control-mcp"

echo "Fresh-host archive, Gatekeeper, notarization, UI relaunch, and MCP verification passed on $(sw_vers -productVersion)."
