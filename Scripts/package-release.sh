#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
signing_identity=${PROJECT_CONTROL_SIGNING_IDENTITY:-}
notary_profile=${PROJECT_CONTROL_NOTARY_PROFILE:-}
notary_keychain=${PROJECT_CONTROL_NOTARY_KEYCHAIN:-}
release_version=${PROJECT_CONTROL_RELEASE_VERSION:-}
artifact_directory=${PROJECT_CONTROL_ARTIFACT_DIRECTORY:-"$project_root/.build/release-artifacts"}

: "${signing_identity:?Set PROJECT_CONTROL_SIGNING_IDENTITY to an installed Developer ID Application identity.}"
: "${notary_profile:?Set PROJECT_CONTROL_NOTARY_PROFILE to a validated notarytool Keychain profile.}"
: "${release_version:?Set PROJECT_CONTROL_RELEASE_VERSION to the Info.plist release version.}"

if ! printf '%s\n' "${PROJECT_CONTROL_TEAM_ID:-}" | grep -Eq '^[A-Z0-9]{10}$'; then
    echo "Set PROJECT_CONTROL_TEAM_ID to the expected 10-character Developer ID Team ID." >&2
    exit 64
fi
if [ -n "${PROJECT_CONTROL_PYTHON_RUNTIME:-}" ]; then
    echo "Release packaging builds its own pinned Python runtime; unset PROJECT_CONTROL_PYTHON_RUNTIME." >&2
    exit 64
fi

case "$signing_identity" in
    'Developer ID Application:'*) ;;
    *)
        echo "PROJECT_CONTROL_SIGNING_IDENTITY must name a Developer ID Application identity." >&2
        exit 64
        ;;
esac

if ! printf '%s\n' "$release_version" \
    | grep -Eq '^[0-9]+([.][0-9]+){2}$'; then
    echo "PROJECT_CONTROL_RELEASE_VERSION must contain exactly three numeric components." >&2
    exit 64
fi

plist_version=$(/usr/bin/plutil \
    -extract CFBundleShortVersionString raw -o - \
    "$project_root/Resources/ProjectControl-Info.plist")
if [ "$release_version" != "$plist_version" ]; then
    echo "Requested release $release_version does not match Info.plist version $plist_version." >&2
    exit 65
fi
bundle_version=$(/usr/bin/plutil \
    -extract CFBundleVersion raw -o - \
    "$project_root/Resources/ProjectControl-Info.plist")
if ! printf '%s\n' "$bundle_version" \
    | grep -Eq '^[1-9][0-9]*([.][0-9]+){0,2}$'; then
    echo "CFBundleVersion must contain one to three numeric components and begin above zero." >&2
    exit 65
fi

if [ -n "$(git -C "$project_root" status --porcelain --untracked-files=normal)" ]; then
    echo "Release packaging requires a clean source tree." >&2
    exit 65
fi
release_tag=$(git -C "$project_root" describe --tags --exact-match HEAD 2>/dev/null || true)
if [ "$release_tag" != "v$release_version" ]; then
    echo "Release packaging requires HEAD to be tagged exactly v$release_version." >&2
    exit 65
fi

case "$artifact_directory" in
    /)
        echo "PROJECT_CONTROL_ARTIFACT_DIRECTORY cannot be the filesystem root." >&2
        exit 64
        ;;
    /*) ;;
    *)
        echo "PROJECT_CONTROL_ARTIFACT_DIRECTORY must be an absolute path." >&2
        exit 64
        ;;
esac

if [ -L "$artifact_directory" ]; then
    echo "Release artifact directory cannot be a symbolic link." >&2
    exit 65
fi
if [ -e "$artifact_directory" ]; then
    if [ ! -d "$artifact_directory" ]; then
        echo "Release artifact path must be a directory." >&2
        exit 65
    fi
    if find "$artifact_directory" -mindepth 1 -maxdepth 1 -print -quit \
        | grep -q .; then
        echo "Release artifact directory must be new or empty." >&2
        exit 65
    fi
else
    install -d -m 700 "$artifact_directory"
fi
application="$project_root/.build/ProjectControl.app"
submission_archive="$artifact_directory/.ProjectControl-$release_version-notary-submission.zip"
release_archive="$artifact_directory/ProjectControl-$release_version-macOS.zip"
notary_receipt="$artifact_directory/notarization.json"
release_metadata="$artifact_directory/release-metadata.plist"
checksums="$artifact_directory/SHA256SUMS"

PROJECT_CONTROL_BUILD_UNIVERSAL=1 \
PROJECT_CONTROL_FRESH_RUNTIME=1 \
PROJECT_CONTROL_SIGNING_IDENTITY="$signing_identity" \
    "$project_root/Scripts/build-app.sh" release
# The build must not have changed the tree (for example by re-resolving a
# dependency into Package.resolved) after the clean-tree check above.
if [ -n "$(git -C "$project_root" status --porcelain --untracked-files=normal)" ]; then
    echo "The release build changed the source tree; Package.resolved or another tracked file is out of date." >&2
    exit 65
fi
"$project_root/Scripts/verify-app-bundle.sh" "$application"

/usr/bin/ditto -c -k --keepParent "$application" "$submission_archive"

if [ -n "$notary_keychain" ]; then
    xcrun notarytool submit \
        "$submission_archive" \
        --keychain-profile "$notary_profile" \
        --keychain "$notary_keychain" \
        --wait \
        --timeout 30m \
        --output-format json \
        > "$notary_receipt"
else
    xcrun notarytool submit \
        "$submission_archive" \
        --keychain-profile "$notary_profile" \
        --wait \
        --timeout 30m \
        --output-format json \
        > "$notary_receipt"
fi

# notarytool writes JSON, which `plutil -lint` rejects; converting it proves it parses.
/usr/bin/plutil -convert xml1 -o /dev/null "$notary_receipt"
notary_status=$(/usr/bin/plutil -extract status raw -o - "$notary_receipt")
notary_submission_id=$(/usr/bin/plutil -extract id raw -o - "$notary_receipt")
if [ "$notary_status" != "Accepted" ]; then
    echo "Apple notarization did not accept the archive (status: $notary_status, submission: $notary_submission_id)." >&2
    exit 1
fi

xcrun stapler staple "$application"
xcrun stapler validate "$application"
"$project_root/Scripts/verify-release.sh" "$application"

/usr/bin/ditto -c -k --keepParent "$application" "$release_archive"
rm -f "$submission_archive"

archive_sha=$(shasum -a 256 "$release_archive" | awk '{print $1}')
application_executable_sha=$(shasum -a 256 \
    "$application/Contents/MacOS/ProjectControl" | awk '{print $1}')
mcp_executable_sha=$(shasum -a 256 \
    "$application/Contents/Helpers/project-control-mcp" | awk '{print $1}')
source_revision=$(git -C "$project_root" rev-parse HEAD)
built_source_revision=$(/usr/bin/plutil \
    -extract ProjectControlSourceRevision raw -o - \
    "$application/Contents/Info.plist")
if [ "$built_source_revision" != "$source_revision" ]; then
    echo "Signed bundle source revision does not match the release checkout." >&2
    exit 1
fi
built_at=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
built_bundle_version=$(/usr/bin/plutil \
    -extract CFBundleVersion raw -o - \
    "$application/Contents/Info.plist")
if [ "$built_bundle_version" != "$bundle_version" ]; then
    echo "Signed bundle build version does not match the reviewed Info.plist." >&2
    exit 1
fi

/usr/bin/plutil -create xml1 "$release_metadata"
/usr/bin/plutil -insert schemaVersion -string project-control.release.v1 "$release_metadata"
/usr/bin/plutil -insert version -string "$release_version" "$release_metadata"
/usr/bin/plutil -insert bundleVersion -string "$built_bundle_version" "$release_metadata"
/usr/bin/plutil -insert sourceRevision -string "$source_revision" "$release_metadata"
/usr/bin/plutil -insert builtAt -string "$built_at" "$release_metadata"
/usr/bin/plutil -insert archiveSHA256 -string "$archive_sha" "$release_metadata"
/usr/bin/plutil -insert applicationExecutableSHA256 -string \
    "$application_executable_sha" "$release_metadata"
/usr/bin/plutil -insert mcpExecutableSHA256 -string \
    "$mcp_executable_sha" "$release_metadata"
/usr/bin/plutil -insert notarizationStatus -string "$notary_status" "$release_metadata"
/usr/bin/plutil -insert notarizationSubmissionID -string "$notary_submission_id" "$release_metadata"

(
    cd "$artifact_directory"
    shasum -a 256 \
        "$(basename "$release_archive")" \
        "$(basename "$notary_receipt")" \
        "$(basename "$release_metadata")" \
        > "$(basename "$checksums")"
)

echo "$release_archive"
echo "$checksums"
echo "$notary_receipt"
echo "$release_metadata"
