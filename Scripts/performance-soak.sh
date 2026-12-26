#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
repository_count=${PROJECT_CONTROL_PERFORMANCE_REPOSITORIES:-250}
iterations=${PROJECT_CONTROL_PERFORMANCE_ITERATIONS:-5}
maximum_milliseconds=${PROJECT_CONTROL_PERFORMANCE_MAXIMUM_MILLISECONDS:-120000}
evidence_directory=${PROJECT_CONTROL_PERFORMANCE_EVIDENCE_DIRECTORY:-}

if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ "$1" != "--disable-sandbox" ]; }; then
    echo "usage: $0 [--disable-sandbox]" >&2
    exit 64
fi
swift_sandbox_option=${1:-}

require_bounded_integer() {
    name=$1
    value=$2
    maximum=$3
    if ! printf '%s\n' "$value" | grep -Eq '^[1-9][0-9]*$'; then
        echo "$name must be a positive integer." >&2
        exit 64
    fi
    if [ "$value" -gt "$maximum" ]; then
        echo "$name exceeds its safety cap of $maximum." >&2
        exit 64
    fi
}

require_bounded_integer PROJECT_CONTROL_PERFORMANCE_REPOSITORIES "$repository_count" 1000
require_bounded_integer PROJECT_CONTROL_PERFORMANCE_ITERATIONS "$iterations" 50
require_bounded_integer PROJECT_CONTROL_PERFORMANCE_MAXIMUM_MILLISECONDS "$maximum_milliseconds" 600000

if [ -n "$evidence_directory" ]; then
    case "$evidence_directory" in
        /*) ;;
        *)
            echo "PROJECT_CONTROL_PERFORMANCE_EVIDENCE_DIRECTORY must be absolute." >&2
            exit 64
            ;;
    esac
    if ! /usr/bin/ruby -e '
      path = ARGV.fetch(0)
      exit(path.each_byte.any? { |byte| byte < 32 || byte == 127 } ? 1 : 0)
    ' "$evidence_directory"; then
        echo "PROJECT_CONTROL_PERFORMANCE_EVIDENCE_DIRECTORY contains control characters." >&2
        exit 64
    fi
    evidence_parent=$(dirname "$evidence_directory")
    if [ ! -d "$evidence_parent" ] || [ -L "$evidence_parent" ]; then
        echo "The performance evidence parent must be an existing, non-symlink directory." >&2
        exit 64
    fi
    if [ -e "$evidence_directory" ] || [ -L "$evidence_directory" ]; then
        echo "The performance evidence directory must not already exist." >&2
        exit 73
    fi
    mkdir -m 700 "$evidence_directory"
fi

work_directory=$(mktemp -d "${TMPDIR:-/tmp}/project-control-performance.XXXXXX")
seed="$work_directory/seed"
portfolio="$work_directory/portfolio"
measurements="$work_directory/measurements.jsonl"
started_at=$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')

cleanup() {
    rm -rf "$work_directory"
}
trap cleanup EXIT INT TERM

# The optional word is validated above and intentionally unquoted so an empty
# value contributes no argument.
swift build \
    --package-path "$project_root" \
    --scratch-path "$project_root/.build" \
    --configuration release \
    $swift_sandbox_option \
    --only-use-versions-from-resolved-file \
    --product ProjectControlPerformanceHarness

harness_directory=$(swift build \
    --package-path "$project_root" \
    --scratch-path "$project_root/.build" \
    --configuration release \
    $swift_sandbox_option \
    --only-use-versions-from-resolved-file \
    --show-bin-path)
harness="$harness_directory/ProjectControlPerformanceHarness"
if [ ! -x "$harness" ]; then
    echo "The release performance harness was not produced." >&2
    exit 66
fi

# Fixture repositories ignore the operator's global and system Git config
# (signing, template hooks, aliases), so the gate behaves the same anywhere.
fixture_git() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"; }
fixture_git init -q "$seed"
fixture_git -C "$seed" config user.name "Project Control Performance Gate"
fixture_git -C "$seed" config user.email "performance-gate@invalid.example"
printf '%s\n' "representative repository fixture" > "$seed/README.md"
fixture_git -C "$seed" add README.md
fixture_git -C "$seed" commit -q -m "fixture"

install -d "$portfolio"
index=1
while [ "$index" -le "$repository_count" ]; do
    name=$(printf 'project-%04d' "$index")
    fixture_git clone -q --no-hardlinks "$seed" "$portfolio/$name"
    index=$((index + 1))
done

set +e
"$harness" \
    "$portfolio" \
    "$iterations" \
    "$repository_count" \
    "$maximum_milliseconds" > "$measurements"
harness_status=$?
set -e

/bin/cat "$measurements"

if [ -n "$evidence_directory" ]; then
    source_revision=$(git -C "$project_root" rev-parse --verify HEAD)
    if [ -z "$(git -C "$project_root" status --porcelain --untracked-files=normal)" ]; then
        source_clean=true
    else
        source_clean=false
    fi
    dependency_sha=$(/usr/bin/shasum -a 256 "$project_root/Package.resolved" | awk '{print $1}')
    host_model=$(/usr/sbin/sysctl -n hw.model 2>/dev/null || printf 'unknown')
    host_memory=$(/usr/sbin/sysctl -n hw.memsize 2>/dev/null || printf 'unknown')
    host_cpus=$(/usr/sbin/sysctl -n hw.logicalcpu 2>/dev/null || printf 'unknown')
    swift_version=$(swift --version)
    finished_at=$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')

    install -m 600 "$measurements" "$evidence_directory/measurements.jsonl"
    install -m 600 "$project_root/Package.resolved" "$evidence_directory/Package.resolved"
    PROJECT_CONTROL_EVIDENCE_STARTED_AT="$started_at" \
    PROJECT_CONTROL_EVIDENCE_FINISHED_AT="$finished_at" \
    PROJECT_CONTROL_EVIDENCE_SOURCE_REVISION="$source_revision" \
    PROJECT_CONTROL_EVIDENCE_SOURCE_CLEAN="$source_clean" \
    PROJECT_CONTROL_EVIDENCE_DEPENDENCY_SHA="$dependency_sha" \
    PROJECT_CONTROL_EVIDENCE_HOST_MODEL="$host_model" \
    PROJECT_CONTROL_EVIDENCE_HOST_MEMORY="$host_memory" \
    PROJECT_CONTROL_EVIDENCE_HOST_CPUS="$host_cpus" \
    PROJECT_CONTROL_EVIDENCE_SWIFT_VERSION="$swift_version" \
    PROJECT_CONTROL_EVIDENCE_REPOSITORIES="$repository_count" \
    PROJECT_CONTROL_EVIDENCE_ITERATIONS="$iterations" \
    PROJECT_CONTROL_EVIDENCE_MAXIMUM_MILLISECONDS="$maximum_milliseconds" \
    PROJECT_CONTROL_EVIDENCE_STATUS="$harness_status" \
    /usr/bin/ruby -rjson -e '
      measurements = File.readlines(ARGV.fetch(0), chomp: true)
        .reject(&:empty?)
        .map { |line| JSON.parse(line) }
      elapsed = measurements.map { |entry| Integer(entry.fetch("elapsedMilliseconds")) }.sort
      median = if elapsed.empty?
        nil
      elsif elapsed.length.odd?
        elapsed[elapsed.length / 2]
      else
        (elapsed[(elapsed.length / 2) - 1] + elapsed[elapsed.length / 2]) / 2.0
      end
      status = Integer(ENV.fetch("PROJECT_CONTROL_EVIDENCE_STATUS"))
      metadata = {
        "schemaVersion" => 1,
        "result" => status.zero? ? "passed" : "failed",
        "exitStatus" => status,
        "startedAt" => ENV.fetch("PROJECT_CONTROL_EVIDENCE_STARTED_AT"),
        "finishedAt" => ENV.fetch("PROJECT_CONTROL_EVIDENCE_FINISHED_AT"),
        "configuration" => {
          "repositories" => Integer(ENV.fetch("PROJECT_CONTROL_EVIDENCE_REPOSITORIES")),
          "iterations" => Integer(ENV.fetch("PROJECT_CONTROL_EVIDENCE_ITERATIONS")),
          "maximumMilliseconds" => Integer(ENV.fetch("PROJECT_CONTROL_EVIDENCE_MAXIMUM_MILLISECONDS")),
          "buildConfiguration" => "release"
        },
        "measurements" => {
          "count" => measurements.length,
          "minimumMilliseconds" => elapsed.min,
          "medianMilliseconds" => median,
          "maximumMilliseconds" => elapsed.max
        },
        "source" => {
          "revision" => ENV.fetch("PROJECT_CONTROL_EVIDENCE_SOURCE_REVISION"),
          "clean" => ENV.fetch("PROJECT_CONTROL_EVIDENCE_SOURCE_CLEAN") == "true"
        },
        "dependencies" => {
          "resolvedFile" => "Package.resolved",
          "resolvedSHA256" => ENV.fetch("PROJECT_CONTROL_EVIDENCE_DEPENDENCY_SHA")
        },
        "host" => {
          "osVersion" => `sw_vers -productVersion`.strip,
          "osBuild" => `sw_vers -buildVersion`.strip,
          "architecture" => `uname -m`.strip,
          "model" => ENV.fetch("PROJECT_CONTROL_EVIDENCE_HOST_MODEL"),
          "memoryBytes" => ENV.fetch("PROJECT_CONTROL_EVIDENCE_HOST_MEMORY"),
          "logicalCPUs" => ENV.fetch("PROJECT_CONTROL_EVIDENCE_HOST_CPUS")
        },
        "toolchain" => {
          "swiftVersion" => ENV.fetch("PROJECT_CONTROL_EVIDENCE_SWIFT_VERSION")
        }
      }
      File.open(ARGV.fetch(1), File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
        file.write(JSON.pretty_generate(metadata))
        file.write("\n")
      end
    ' "$measurements" "$evidence_directory/metadata.json"
fi

if [ "$harness_status" -ne 0 ]; then
    exit "$harness_status"
fi

echo "Performance soak passed for $repository_count repositories across $iterations iterations."
