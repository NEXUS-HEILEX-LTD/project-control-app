#!/bin/sh
set -eu

# Most tests start programs of their own and wait for them. All at once they only
# hold each other up, and on a Mac with few cores some run out of time.
: "${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:=$(($(sysctl -n hw.activecpu) * 3))}"
export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH

testing_framework_dir="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
testing_interop_dir="/Library/Developer/CommandLineTools/Library/Developer/usr/lib"

if [ -d "${testing_framework_dir}/Testing.framework" ] \
    && [ -f "${testing_interop_dir}/lib_TestingInterop.dylib" ]; then
    exec swift test \
        -Xswiftc -F \
        -Xswiftc "${testing_framework_dir}" \
        -Xlinker -F \
        -Xlinker "${testing_framework_dir}" \
        -Xlinker -rpath \
        -Xlinker "${testing_framework_dir}" \
        -Xlinker -rpath \
        -Xlinker "${testing_interop_dir}" \
        "$@"
fi

exec swift test "$@"
