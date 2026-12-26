#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
developer_directory=$(xcode-select -p)

case "$developer_directory" in
    /Applications/Xcode*.app/Contents/Developer) ;;
    *)
        echo "A full Xcode installation must be selected; current developer directory is: $developer_directory" >&2
        exit 69
        ;;
esac

xcodebuild -version
xcrun swift --version

"$project_root/Scripts/verify-static.sh"
"$project_root/Scripts/test.sh" --parallel
# Builds the app and the MCP helper, both as they are released.
"$project_root/Scripts/build-app.sh" release
"$project_root/Scripts/verify-app-bundle.sh"

echo "Full-Xcode SwiftPM build and test gate passed."
