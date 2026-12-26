#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
application=${1:-"$project_root/.build/ProjectControl.app"}
contents="$application/Contents"
helper="$contents/Helpers/project-control-mcp"
companion="$contents/Resources/TokenCompanion"
privacy_manifest="$contents/Resources/PrivacyInfo.xcprivacy"
third_party_notices="$contents/Resources/THIRD_PARTY_NOTICES.md"

if [ ! -d "$application" ]; then
    echo "Application bundle does not exist: $application" >&2
    exit 66
fi
if [ ! -x "$contents/MacOS/ProjectControl" ]; then
    echo "Application executable is missing." >&2
    exit 1
fi
if [ ! -x "$helper" ]; then
    echo "Bundled MCP helper is missing." >&2
    exit 1
fi
# Nothing else may ride along as a program of its own.
if [ "$(ls "$contents/Helpers")" != "project-control-mcp" ]; then
    echo "Contents/Helpers holds something other than the MCP helper." >&2
    exit 1
fi

check_companion() {
    if [ ! -x "$companion/Runtime/bin/python3" ]; then
        echo "The standalone token runtime is missing." >&2
        exit 1
    fi
    cmp "$project_root/Resources/TokenCompanion/MANIFEST.json" "$companion/MANIFEST.json"
    cmp "$project_root/Resources/TokenCompanion/project_control_metrics.py" "$companion/project_control_metrics.py"
    # The pinned files are hashed by the host's interpreter against the checkout's
    # manifest: the candidate never verifies itself.
    runtime_architectures=$(xcrun lipo -archs "$companion/Runtime/bin/python3")
    /usr/bin/python3 -I -B -S - "$companion" "$project_root/Resources/TokenCompanion/MANIFEST.json" "$runtime_architectures" <<'PY'
import hashlib,json,pathlib,sys
root=pathlib.Path(sys.argv[1]); manifest=json.loads(pathlib.Path(sys.argv[2]).read_text())
assert manifest['product_version']=='0.3.2' and manifest['api_version']=='1'
for name,digest in manifest['files'].items():
    path=root/name
    assert path.is_file() and not path.is_symlink(), name
    assert hashlib.sha256(path.read_bytes()).hexdigest()==digest, name
assert (root/'Runtime/Notices/LICENSE.txt').is_file()
# Every architecture in the interpreter must trace to a pinned archive.
source=json.loads((root/'Runtime/SOURCE.json').read_text())
records=source.get('archives') or [{'arch':None,'archive_sha256':source['archive_sha256']}]
assert records and all(len(r['archive_sha256'])==64 and int(r['archive_sha256'],16)>=0 for r in records)
arches=set(sys.argv[3].split())
if len(arches)>1: assert arches<={r['arch'] for r in records}, 'Runtime provenance lacks an architecture'
PY
    # Then the bundled interpreter must run from its own prefix with no
    # site-packages; this executes candidate code, so it comes after the
    # signature checks when called from verify-release.sh.
    "$companion/Runtime/bin/python3" -I -B -S - "$companion" <<'PY'
import pathlib,sys,sqlite3,ssl,http.server
from compression import zstd
root=pathlib.Path(sys.argv[1])
assert zstd.decompress(zstd.compress(b'check'))==b'check', 'Codex sessions are compressed; the runtime must read them'
assert pathlib.Path(sys.prefix).resolve()==(root/'Runtime').resolve()
assert not (root/'Runtime/lib'/('python%d.%d'%sys.version_info[:2])/'site-packages').exists()
PY
}
# Whether the app has the token companion is decided by the checkout.
if [ -d "$project_root/Resources/TokenCompanion" ]; then
    check_companion
elif [ -e "$companion" ]; then
    echo "The app holds a token companion that this checkout does not have." >&2
    exit 1
fi

/usr/bin/plutil -lint "$contents/Info.plist"
/usr/bin/plutil -lint "$privacy_manifest"
cmp "$project_root/Resources/PrivacyInfo.xcprivacy" "$privacy_manifest"
cmp "$project_root/THIRD_PARTY_NOTICES.md" "$third_party_notices"
/usr/bin/plutil -extract ProjectControlSourceRevision raw -o - \
    "$contents/Info.plist" \
    | grep -Eq '^([0-9a-f]{40,64}|unknown)$'

if [ "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$contents/Info.plist")" != "app.projectcontrol.local" ]; then
    echo "Unexpected application bundle identifier." >&2
    exit 1
fi
if [ "$(/usr/bin/plutil -extract CFBundlePackageType raw -o - "$contents/Info.plist")" != "APPL" ]; then
    echo "Application bundle is not an APPL bundle." >&2
    exit 1
fi

/usr/bin/codesign --verify --deep --strict --verbose=2 "$application"
signature_details=$(/usr/bin/codesign --display --verbose=4 "$application" 2>&1)
helper_signature_details=$(/usr/bin/codesign --display --verbose=4 "$helper" 2>&1)

printf '%s\n' "$signature_details" \
    | grep -Eq '^CodeDirectory .*flags=.*runtime'
printf '%s\n' "$helper_signature_details" \
    | grep -Eq '^CodeDirectory .*flags=.*runtime'
printf '%s\n' "$helper_signature_details" \
    | grep -Fq 'Identifier=app.projectcontrol.local.mcp'

"$project_root/Scripts/smoke-mcp.sh" "$helper"
echo "Application structure, signatures, the MCP helper, and the token companion where there is one passed."
