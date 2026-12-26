#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
destination=${1:?Supply the app Resources directory}
python_root=${PROJECT_CONTROL_PYTHON_RUNTIME:?Set PROJECT_CONTROL_PYTHON_RUNTIME to a relocatable standalone Python installation}
python="$python_root/bin/python3"
[ -x "$python" ] || { echo "Standalone Python interpreter missing." >&2; exit 69; }
"$python" -I -S - "$project_root/Resources/TokenCompanion" "$destination/TokenCompanion" "$python_root" <<'PY'
import hashlib,json,pathlib,shutil,sys
source,dest,runtime=map(pathlib.Path,sys.argv[1:])
manifest=json.loads((source/'MANIFEST.json').read_text())
assert manifest['product_version']=='0.3.2' and manifest['api_version']=='1'
for name,digest in manifest['files'].items():
    assert hashlib.sha256((source/name).read_bytes()).hexdigest()==digest, 'Pinned companion checksum mismatch: '+name
if dest.exists(): shutil.rmtree(dest)
shutil.copytree(source,dest,ignore=shutil.ignore_patterns('__pycache__','*.pyc'))
version='python%d.%d'%sys.version_info[:2]
# Codex compresses its sessions; only 3.14 and newer can read them.
assert sys.version_info >= (3,14)
binary=(runtime/'bin/python3').resolve()
assert binary.is_relative_to(runtime.resolve()), 'Interpreter must belong to the supplied standalone runtime'
(dest/'Runtime/bin').mkdir(parents=True)
shutil.copy2(binary,dest/'Runtime/bin/python3')
shutil.copytree(runtime/'lib'/version,dest/'Runtime/lib'/version,
    ignore=shutil.ignore_patterns('site-packages','__pycache__','*.pyc','test','tests','idlelib','ensurepip','tkinter','turtledemo','_tkinter*',
        'lib2to3','venv','pydoc_data','config-*','_crypt*','_dbm*'))
# Optional shared libpython for standalone distributions that dynamically link it.
for library in (runtime/'lib').glob('libpython*.dylib'): shutil.copy2(library,dest/'Runtime/lib'/library.name)
licenses=list((runtime/'share').rglob('LICENSE*')) if (runtime/'share').exists() else []
license_dir=dest/'Runtime/Notices';license_dir.mkdir()
for i,path in enumerate(licenses):
    if path.is_file(): shutil.copy2(path,license_dir/('%03d-%s'%(i,path.name)))
if not licenses:
    license=(runtime/'lib'/version/'LICENSE.txt')
    assert license.exists(), 'Supply Python runtime license notices'
    shutil.copy2(license,license_dir/'LICENSE.txt')
# Provenance of the pinned archives is required, never optional.
assert (runtime/'PROJECT_CONTROL_SOURCE.json').is_file(), 'Runtime provenance (PROJECT_CONTROL_SOURCE.json) is missing'
shutil.copy2(runtime/'PROJECT_CONTROL_SOURCE.json',dest/'Runtime/SOURCE.json')
(dest/'Runtime/MANIFEST.json').write_text(json.dumps({'python_version':sys.version.split()[0],
    'unsigned_interpreter_sha256':hashlib.sha256((dest/'Runtime/bin/python3').read_bytes()).hexdigest(),
    'hash_phase':'before_codesigning',
    'stdlib':version},indent=2)+'\n')
PY
# This verifies relocation and all modules used by the collector without scanning any stores.
"$destination/TokenCompanion/Runtime/bin/python3" -I -B -S -c 'import sys, sqlite3, ssl, http.server, pathlib; from compression import zstd; assert zstd.decompress(zstd.compress(b"check")) == b"check"; assert pathlib.Path(sys.prefix).resolve() == pathlib.Path(sys.executable).resolve().parent.parent'
if [ "${PROJECT_CONTROL_BUILD_UNIVERSAL:-0}" -eq 1 ]; then
    # The input file precedes -verify_arch; check one architecture per call.
    xcrun lipo "$destination/TokenCompanion/Runtime/bin/python3" -verify_arch arm64
    xcrun lipo "$destination/TokenCompanion/Runtime/bin/python3" -verify_arch x86_64
fi
# The interpreter is statically linked; a shared libpython it never loads is
# unused signed code, so it is not shipped.
if ! /usr/bin/otool -L "$destination/TokenCompanion/Runtime/bin/python3" | /usr/bin/grep -q 'libpython'; then
    rm -f "$destination"/TokenCompanion/Runtime/lib/libpython*.dylib
fi
signing_identity=${PROJECT_CONTROL_SIGNING_IDENTITY:--}
# A file list, not a pipeline, so a failing find or codesign stops packaging.
binaries=$(mktemp "${TMPDIR:-/tmp}/project-control-runtime-files.XXXXXX")
trap 'rm -f "$binaries"' EXIT
/usr/bin/find "$destination/TokenCompanion/Runtime" -type f -print > "$binaries"
while IFS= read -r binary
do
    if /usr/bin/file -b "$binary" | /usr/bin/grep -q 'Mach-O'; then
        if [ "$signing_identity" = '-' ]; then
            /usr/bin/codesign --force --options runtime --sign - "$binary"
        else
            /usr/bin/codesign --force --options runtime --timestamp --sign "$signing_identity" "$binary"
        fi
    fi
done < "$binaries"
