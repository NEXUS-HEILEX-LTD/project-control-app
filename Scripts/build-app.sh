#!/bin/sh
set -eu

# The real path, as the compiler sees it.
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
configuration=debug
configuration_was_set=0
swift_sandbox_option=""
universal_build=${PROJECT_CONTROL_BUILD_UNIVERSAL:-0}

for argument in "$@"; do
    case "$argument" in
        debug|release)
            if [ "$configuration_was_set" -eq 1 ]; then
                echo "Build configuration may be supplied only once." >&2
                exit 64
            fi
            configuration=$argument
            configuration_was_set=1
            ;;
        --disable-sandbox)
            if [ -n "$swift_sandbox_option" ]; then
                echo "--disable-sandbox may be supplied only once." >&2
                exit 64
            fi
            swift_sandbox_option=--disable-sandbox
            ;;
        *)
            echo "usage: $0 [debug|release] [--disable-sandbox]" >&2
            exit 64
            ;;
    esac
done

case "$universal_build" in
    0|1) ;;
    *)
        echo "PROJECT_CONTROL_BUILD_UNIVERSAL must be 0 or 1." >&2
        exit 64
        ;;
esac

# A release goes to other people, so nothing in it may name the account or the
# folder it was built in: no debug stabs, and source paths without the folder.
set --
if [ "$configuration" = release ]; then
    set -- -Xlinker -S -Xswiftc -file-prefix-map -Xswiftc "$project_root=."
fi

# Copies a built program without the library search paths that SwiftPM adds: the
# build folder and the toolchain. The app loads only what macOS has.
install_program() {
    install -m 755 "$1" "$2"
    xcrun otool -l "$2" | sed -n 's/^ *path \(.*\) (offset [0-9]*)$/\1/p' | while IFS= read -r library_path
    do
        case "$library_path" in
            /usr/lib/swift|@*) ;;
            *) xcrun install_name_tool -delete_rpath "$library_path" "$2" 2>/dev/null ;;
        esac
    done
}

if [ "$universal_build" -eq 1 ]; then
    # Releases resolve dependencies only from Package.resolved.
    release_build_options="--only-use-versions-from-resolved-file"
    arm_scratch="$project_root/.build/universal-arm64"
    intel_scratch="$project_root/.build/universal-x86_64"
    arm_triple="arm64-apple-macosx15.0"
    intel_triple="x86_64-apple-macosx15.0"

    for product in ProjectControl project-control-mcp
    do
        # This optional word is validated above and intentionally unquoted so
        # an empty value contributes no SwiftPM argument.
        swift build \
            --package-path "$project_root" \
            --scratch-path "$arm_scratch" \
            --triple "$arm_triple" \
            --configuration "$configuration" \
            $swift_sandbox_option \
            $release_build_options "$@" \
            --product "$product"
        swift build \
            --package-path "$project_root" \
            --scratch-path "$intel_scratch" \
            --triple "$intel_triple" \
            --configuration "$configuration" \
            $swift_sandbox_option \
            $release_build_options "$@" \
            --product "$product"
    done

    arm_binary_directory=$(swift build \
        --package-path "$project_root" \
        --scratch-path "$arm_scratch" \
        --triple "$arm_triple" \
        --configuration "$configuration" \
        $swift_sandbox_option \
        $release_build_options "$@" \
        --show-bin-path)
    intel_binary_directory=$(swift build \
        --package-path "$project_root" \
        --scratch-path "$intel_scratch" \
        --triple "$intel_triple" \
        --configuration "$configuration" \
        $swift_sandbox_option \
        $release_build_options "$@" \
        --show-bin-path)
else
    # This optional word is validated above and intentionally unquoted so an
    # empty value contributes no SwiftPM argument.
    swift build \
        --package-path "$project_root" \
        --configuration "$configuration" \
        $swift_sandbox_option "$@" \
        --product ProjectControl
    swift build \
        --package-path "$project_root" \
        --configuration "$configuration" \
        $swift_sandbox_option "$@" \
        --product project-control-mcp

    binary_directory=$(swift build \
        --package-path "$project_root" \
        --configuration "$configuration" \
        $swift_sandbox_option "$@" \
        --show-bin-path)
fi
application="$project_root/.build/ProjectControl.app"
contents="$application/Contents"
signing_identity=${PROJECT_CONTROL_SIGNING_IDENTITY:--}
entitlements="$project_root/Resources/ProjectControl.entitlements"

rm -rf "$application"
install -d "$contents/MacOS" "$contents/Helpers" "$contents/Resources"
if [ "$universal_build" -eq 1 ]; then
    for program in MacOS/ProjectControl Helpers/project-control-mcp
    do
        name=${program##*/}
        install_program "$arm_binary_directory/$name" "$contents/$program.arm64"
        install_program "$intel_binary_directory/$name" "$contents/$program.x86_64"
        xcrun lipo -create "$contents/$program.arm64" "$contents/$program.x86_64" \
            -output "$contents/$program"
        rm "$contents/$program.arm64" "$contents/$program.x86_64"
        chmod 755 "$contents/$program"
    done
else
    install_program "$binary_directory/ProjectControl" "$contents/MacOS/ProjectControl"
    install_program "$binary_directory/project-control-mcp" "$contents/Helpers/project-control-mcp"
fi
# The token companion is an extra, and only it needs Python. Without it the app
# has no Tokens page.
if [ -d "$project_root/Resources/TokenCompanion" ]; then
    if [ -z "${PROJECT_CONTROL_PYTHON_RUNTIME:-}" ]; then
        PROJECT_CONTROL_PYTHON_RUNTIME=$("$project_root/Scripts/prepare-python-runtime.sh")
        export PROJECT_CONTROL_PYTHON_RUNTIME
    fi
    "$project_root/Scripts/package-token-companion.sh" "$contents/Resources"
fi
install -m 644 \
    "$project_root/Resources/ProjectControl-Info.plist" \
    "$contents/Info.plist"
install -m 644 \
    "$project_root/Resources/AppIcon.icns" \
    "$contents/Resources/AppIcon.icns"
install -m 644 \
    "$project_root/Resources/PrivacyInfo.xcprivacy" \
    "$contents/Resources/PrivacyInfo.xcprivacy"
install -m 644 \
    "$project_root/THIRD_PARTY_NOTICES.md" \
    "$contents/Resources/THIRD_PARTY_NOTICES.md"
# An archive of the source has no history.
source_revision=$(git -C "$project_root" rev-parse --verify HEAD 2>/dev/null) \
    || source_revision=unknown
/usr/bin/plutil -insert ProjectControlSourceRevision -string \
    "$source_revision" "$contents/Info.plist"

/usr/bin/plutil -lint "$contents/Info.plist"
/usr/bin/plutil -lint "$contents/Resources/PrivacyInfo.xcprivacy"
/usr/bin/plutil -lint "$entitlements"

if [ "$signing_identity" = "-" ]; then
    /usr/bin/codesign \
        --force \
        --options runtime \
        --identifier app.projectcontrol.local.mcp \
        --sign - \
        "$contents/Helpers/project-control-mcp"
    /usr/bin/codesign \
        --force \
        --options runtime \
        --entitlements "$entitlements" \
        --sign - \
        "$application"
else
    /usr/bin/codesign \
        --force \
        --options runtime \
        --timestamp \
        --identifier app.projectcontrol.local.mcp \
        --sign "$signing_identity" \
        "$contents/Helpers/project-control-mcp"
    /usr/bin/codesign \
        --force \
        --options runtime \
        --timestamp \
        --entitlements "$entitlements" \
        --sign "$signing_identity" \
        "$application"
fi

/usr/bin/codesign --verify --deep --strict --verbose=2 "$application"
if [ "$universal_build" -eq 1 ]; then
    set -- "$contents/MacOS/ProjectControl" "$contents/Helpers/project-control-mcp"
    if [ -d "$contents/Resources/TokenCompanion" ]; then
        set -- "$@" "$contents/Resources/TokenCompanion/Runtime/bin/python3"
    fi
    for executable in "$@"
    do
        # Capture first so a lipo failure stops the build instead of feeding
        # awk empty input. `index` is a built-in awk function and cannot be a
        # variable name.
        architectures=$(xcrun lipo -archs "$executable")
        if ! printf '%s\n' "$architectures" | awk '
          {
            for (i = 1; i <= NF; i += 1) {
              if ($i == "arm64") arm = 1
              if ($i == "x86_64") intel = 1
            }
            if (NF != 2 || !arm || !intel) exit 1
          }
        '; then
            echo "Universal build check failed: $executable is not x86_64/arm64." >&2
            exit 1
        fi
    done
    find "$contents/Resources" -type f -print | while IFS= read -r binary
    do
        if /usr/bin/file -b "$binary" | /usr/bin/grep -q 'Mach-O'; then
            # The input file precedes -verify_arch; check one architecture per call.
            xcrun lipo "$binary" -verify_arch arm64
            xcrun lipo "$binary" -verify_arch x86_64
        fi
    done
fi
if [ "$configuration" = release ] && LC_ALL=C grep -rlF -e "$project_root" -e "$HOME/" "$contents"; then
    echo "These files name the folder this app was built in." >&2
    exit 1
fi
echo "$application"
