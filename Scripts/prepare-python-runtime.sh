#!/bin/sh
# Pinned build input; installs only into ignored .build, never into the user's system.
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
release=20261003
version=3.14.8
# One folder per version, so a cached runtime is never taken for another.
base="$project_root/.build/python-runtime/$release-$version"
fetch_arch() {
    arch=$1
    case "$arch" in
        arm64) triplet=aarch64; checksum=d15291f940cfecd2e54010d5e37d2e03aa192f076a65d26ab741372fff2dabfe ;;
        x86_64) triplet=x86_64; checksum=4b25eec9616cf363ad7181b2e8098f76fc453705fce22322da2502c9e16f44a9 ;;
        *) echo "Unsupported Python runtime architecture." >&2; exit 64 ;;
    esac
    target="$base/$arch"
    # A release (PROJECT_CONTROL_FRESH_RUNTIME=1) never trusts an extracted
    # cache, which no longer carries a checksum: it downloads and verifies the
    # pinned archive again.
    if [ "${PROJECT_CONTROL_FRESH_RUNTIME:-0}" = 1 ]; then
        rm -rf "$target" "$base/universal"
    fi
    if [ ! -x "$target/python/bin/python3" ]; then
        mkdir -p "$base"
        staging=$(mktemp -d "$base/fetch.XXXXXX")
        url="https://github.com/astral-sh/python-build-standalone/releases/download/$release/cpython-$version%2B$release-$triplet-apple-darwin-install_only.tar.gz"
        /usr/bin/curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
            --connect-timeout 30 --max-time 600 --retry 2 "$url" -o "$staging/runtime.tar.gz"
        actual=$(/usr/bin/shasum -a 256 "$staging/runtime.tar.gz" | /usr/bin/awk '{print $1}')
        if [ "$actual" != "$checksum" ]; then rm -rf "$staging"; echo "Python runtime checksum failed." >&2; exit 65; fi
        /usr/bin/tar -xzf "$staging/runtime.tar.gz" -C "$staging"
        rm "$staging/runtime.tar.gz"
        printf '{"release":"%s","version":"%s","archives":[{"arch":"%s","archive_sha256":"%s","url":"%s"}]}\n' "$release" "$version" "$arch" "$checksum" "$url" > "$staging/python/PROJECT_CONTROL_SOURCE.json"
        mv "$staging" "$target"
    fi
}
if [ "${PROJECT_CONTROL_BUILD_UNIVERSAL:-0}" = 1 ]; then
    fetch_arch arm64
    fetch_arch x86_64
    universal="$base/universal/python"
    if [ ! -x "$universal/bin/python3" ]; then
        # Merge in a private staging tree and publish it only once complete;
        # bin/python3 is the completion sentinel, so a failed or interrupted
        # merge must never be left at the published path.
        merge_staging=$(mktemp -d "$base/universal-merge.XXXXXX")
        trap 'rm -rf "$merge_staging"' EXIT
        trap 'exit 130' INT TERM
        /usr/bin/ditto "$base/arm64/python" "$merge_staging/python"
        # A file list, not a pipeline, so a failing find or lipo stops the build.
        /usr/bin/find "$merge_staging/python" -type f -print > "$merge_staging/files.txt"
        while IFS= read -r binary
        do
            if /usr/bin/file -b "$binary" | /usr/bin/grep -q 'Mach-O'; then
                relative=${binary#"$merge_staging/python/"}
                if [ ! -f "$base/x86_64/python/$relative" ]; then
                    echo "Python runtime is missing the x86_64 counterpart of $relative." >&2
                    exit 65
                fi
                xcrun lipo -create "$base/arm64/python/$relative" "$base/x86_64/python/$relative" -output "$binary.universal"
                mv "$binary.universal" "$binary"
            fi
        done < "$merge_staging/files.txt"
        # Record both pinned archives: the universal runtime is built from each.
        /usr/bin/python3 -I -S - "$base/arm64/python/PROJECT_CONTROL_SOURCE.json" \
            "$base/x86_64/python/PROJECT_CONTROL_SOURCE.json" "$merge_staging/python/PROJECT_CONTROL_SOURCE.json" <<'PY'
import json,sys
def archives(source,arch):
    # Caches extracted before archives were listed per architecture.
    return source.get('archives') or [{'arch':arch,'archive_sha256':source['archive_sha256'],'url':source['url']}]
arm,intel=(json.load(open(path)) for path in sys.argv[1:3])
assert arm['release']==intel['release'] and arm['version']==intel['version']
merged={'release':arm['release'],'version':arm['version'],'archives':archives(arm,'arm64')+archives(intel,'x86_64')}
with open(sys.argv[3],'w') as out: json.dump(merged,out,sort_keys=True); out.write('\n')
PY
        rm -rf "$base/universal"
        mkdir -p "$base/universal"
        mv "$merge_staging/python" "$universal"
        rm -rf "$merge_staging"
        trap - EXIT INT TERM
    fi
    printf '%s\n' "$universal"
else
    arch=$(/usr/bin/uname -m)
    fetch_arch "$arch"
    printf '%s\n' "$base/$arch/python"
fi
