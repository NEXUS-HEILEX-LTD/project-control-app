#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
output_directory=${1:-}
application=${2:-/Applications/ProjectControl.app}
release_metadata=${3:-}

if [ -z "$output_directory" ]; then
    echo "usage: $0 /new/output/directory [/path/to/ProjectControl.app [release-metadata.plist]]" >&2
    exit 64
fi
case "$output_directory" in
    /*) ;;
    *)
        echo "The diagnostics output directory must be an absolute path." >&2
        exit 64
        ;;
esac
if [ -e "$output_directory" ]; then
    echo "The diagnostics output directory already exists; choose a new path." >&2
    exit 65
fi

install -d -m 700 "$output_directory"
summary="$output_directory/project-control-support.plist"
/usr/bin/plutil -create xml1 "$summary"
/usr/bin/plutil -insert schemaVersion -string project-control.support.v1 "$summary"
/usr/bin/plutil -insert generatedAt -string "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$summary"
/usr/bin/plutil -insert macOSVersion -string "$(sw_vers -productVersion)" "$summary"
/usr/bin/plutil -insert macOSBuild -string "$(sw_vers -buildVersion)" "$summary"
/usr/bin/plutil -insert architecture -string "$(uname -m)" "$summary"
/usr/bin/plutil -insert diagnosticsScriptSourceRevision -string \
    "$(git -C "$project_root" rev-parse --verify HEAD 2>/dev/null || echo unknown)" \
    "$summary"

if [ -d "$application" ] \
    && [ -x "$application/Contents/MacOS/ProjectControl" ] \
    && [ -x "$application/Contents/Helpers/project-control-mcp" ]; then
    info="$application/Contents/Info.plist"
    privacy="$application/Contents/Resources/PrivacyInfo.xcprivacy"
    /usr/bin/plutil -insert applicationPresent -bool true "$summary"
    /usr/bin/plutil -insert applicationVersion -string \
        "$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$info")" \
        "$summary"
    /usr/bin/plutil -insert applicationBuild -string \
        "$(/usr/bin/plutil -extract CFBundleVersion raw -o - "$info")" \
        "$summary"
    /usr/bin/plutil -insert minimumSystemVersion -string \
        "$(/usr/bin/plutil -extract LSMinimumSystemVersion raw -o - "$info")" \
        "$summary"
    application_version=$(/usr/bin/plutil \
        -extract CFBundleShortVersionString raw -o - "$info")
    application_build=$(/usr/bin/plutil \
        -extract CFBundleVersion raw -o - "$info")
    application_source_revision=$(/usr/bin/plutil \
        -extract ProjectControlSourceRevision raw -o - "$info" 2>/dev/null \
        || true)
    if printf '%s\n' "$application_source_revision" \
        | grep -Eq '^[0-9a-f]{40,64}$'; then
        /usr/bin/plutil -insert applicationSourceRevision -string \
            "$application_source_revision" "$summary"
    fi
    application_executable_sha=$(shasum -a 256 \
        "$application/Contents/MacOS/ProjectControl" | awk '{print $1}')
    mcp_executable_sha=$(shasum -a 256 \
        "$application/Contents/Helpers/project-control-mcp" | awk '{print $1}')
    /usr/bin/plutil -insert applicationExecutableSHA256 -string \
        "$application_executable_sha" "$summary"
    /usr/bin/plutil -insert mcpExecutableSHA256 -string \
        "$mcp_executable_sha" "$summary"

    signature_valid=false
    if /usr/bin/codesign --verify --deep --strict "$application" >/dev/null 2>&1; then
        signature_valid=true
    fi
    /usr/bin/plutil -insert codeSignatureValid -bool "$signature_valid" "$summary"
    # Gatekeeper's own verdict needs no developer tools; only its source line
    # proves notarization. Nothing from the assessment output is recorded.
    gatekeeper_notarized=false
    if assessment=$(/usr/sbin/spctl --assess --type execute -vv "$application" 2>&1); then
        /usr/bin/plutil -insert gatekeeperAccepted -bool true "$summary"
        case "$assessment" in
            *"source=Notarized Developer ID"*) gatekeeper_notarized=true ;;
        esac
    else
        /usr/bin/plutil -insert gatekeeperAccepted -bool false "$summary"
    fi
    /usr/bin/plutil -insert gatekeeperNotarizedSource -bool "$gatekeeper_notarized" "$summary"
    # The stapled-ticket check needs developer tools; without them xcrun would
    # prompt to install them, so record that it was not checked instead.
    if /usr/bin/xcode-select -p >/dev/null 2>&1; then
        /usr/bin/plutil -insert notarizationTicketChecked -bool true "$summary"
        if xcrun stapler validate "$application" >/dev/null 2>&1; then
            /usr/bin/plutil -insert notarizationTicketValid -bool true "$summary"
        else
            /usr/bin/plutil -insert notarizationTicketValid -bool false "$summary"
        fi
    else
        /usr/bin/plutil -insert notarizationTicketChecked -bool false "$summary"
    fi

    if [ -f "$privacy" ]; then
        /usr/bin/plutil -insert privacyManifestPresent -bool true "$summary"
        /usr/bin/plutil -insert privacyTracking -bool \
            "$(/usr/bin/plutil -extract NSPrivacyTracking raw -o - "$privacy")" \
            "$summary"
    else
        /usr/bin/plutil -insert privacyManifestPresent -bool false "$summary"
    fi

    if [ -n "$release_metadata" ]; then
        if [ ! -f "$release_metadata" ] || [ -L "$release_metadata" ]; then
            echo "Release metadata must be a regular, non-symbolic-link file." >&2
            exit 66
        fi
        metadata_size=$(stat -f %z "$release_metadata")
        if [ "$metadata_size" -gt 65536 ]; then
            echo "Release metadata exceeds the 65536-byte support limit." >&2
            exit 66
        fi
        /usr/bin/plutil -lint "$release_metadata" >/dev/null
        metadata_schema=$(/usr/bin/plutil \
            -extract schemaVersion raw -o - "$release_metadata")
        metadata_version=$(/usr/bin/plutil \
            -extract version raw -o - "$release_metadata")
        metadata_build=$(/usr/bin/plutil \
            -extract bundleVersion raw -o - "$release_metadata")
        metadata_application_sha=$(/usr/bin/plutil \
            -extract applicationExecutableSHA256 raw -o - "$release_metadata")
        metadata_mcp_sha=$(/usr/bin/plutil \
            -extract mcpExecutableSHA256 raw -o - "$release_metadata")
        metadata_source_revision=$(/usr/bin/plutil \
            -extract sourceRevision raw -o - "$release_metadata")
        metadata_archive_sha=$(/usr/bin/plutil \
            -extract archiveSHA256 raw -o - "$release_metadata")
        metadata_notary_status=$(/usr/bin/plutil \
            -extract notarizationStatus raw -o - "$release_metadata")
        if [ "$metadata_schema" != "project-control.release.v1" ] \
            || [ "$metadata_notary_status" != "Accepted" ] \
            || ! printf '%s\n' "$metadata_source_revision" \
                | grep -Eq '^[0-9a-f]{40,64}$'; then
            echo "Release metadata has an unsupported schema, revision, or notarization status." >&2
            exit 65
        fi
        for metadata_sha in \
            "$metadata_archive_sha" \
            "$metadata_application_sha" \
            "$metadata_mcp_sha"
        do
            if ! printf '%s\n' "$metadata_sha" | grep -Eq '^[0-9a-f]{64}$'; then
                echo "Release metadata contains a malformed SHA-256 value." >&2
                exit 65
            fi
        done
        if [ "$metadata_version" != "$application_version" ] \
            || [ "$metadata_build" != "$application_build" ] \
            || [ "$metadata_source_revision" != "$application_source_revision" ] \
            || [ "$metadata_application_sha" != "$application_executable_sha" ] \
            || [ "$metadata_mcp_sha" != "$mcp_executable_sha" ]; then
            echo "Release metadata does not match the inspected application bundle." >&2
            exit 65
        fi
        # Matching metadata alone proves only self-consistency: anyone can
        # write matching metadata. The binding counts only for a bundle whose
        # signature verifies and that Gatekeeper accepts as notarized.
        /usr/bin/plutil -insert candidateMetadataMatches -bool true "$summary"
        if [ "$signature_valid" = true ] && [ "$gatekeeper_notarized" = true ]; then
            /usr/bin/plutil -insert candidateBindingVerified -bool true "$summary"
        else
            /usr/bin/plutil -insert candidateBindingVerified -bool false "$summary"
        fi
        /usr/bin/plutil -insert candidateSourceRevision -string \
            "$metadata_source_revision" "$summary"
        /usr/bin/plutil -insert candidateArchiveSHA256 -string \
            "$metadata_archive_sha" "$summary"
        /usr/bin/plutil -insert releaseMetadataSHA256 -string \
            "$(shasum -a 256 "$release_metadata" | awk '{print $1}')" \
            "$summary"
    else
        /usr/bin/plutil -insert candidateBindingVerified -bool false "$summary"
    fi
else
    if [ -n "$release_metadata" ]; then
        echo "Release metadata cannot be bound because the application bundle is unavailable." >&2
        exit 66
    fi
    /usr/bin/plutil -insert applicationPresent -bool false "$summary"
    /usr/bin/plutil -insert candidateBindingVerified -bool false "$summary"
fi

/usr/bin/plutil -lint "$summary"
chmod 600 "$summary"
echo "$summary"
