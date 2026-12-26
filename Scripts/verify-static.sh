#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ "$1" != "--disable-sandbox" ]; }; then
    echo "usage: $0 [--disable-sandbox]" >&2
    exit 64
fi

# `-exec ... \;` ignores the command's status; with `+` find fails when any
# batch fails, and `sh -n` checks only its first operand, so loop per script.
find "$project_root/Scripts" -type f -name '*.sh' -exec /bin/sh -c '
    status=0
    for script do /bin/sh -n "$script" || status=1; done
    exit "$status"
' sh {} +

for property_list in \
    "$project_root/Resources/ProjectControl-Info.plist" \
    "$project_root/Resources/PrivacyInfo.xcprivacy" \
    "$project_root/Resources/ProjectControl.entitlements"
do
    /usr/bin/plutil -lint "$property_list"
done

if [ "$(/usr/bin/plutil -extract NSPrivacyTracking raw -o - "$project_root/Resources/PrivacyInfo.xcprivacy")" != "false" ]; then
    echo "Privacy manifest must keep tracking disabled." >&2
    exit 1
fi

/usr/bin/ruby -rjson -e '
  resolved = JSON.parse(File.read(ARGV.fetch(0)))
  pins = resolved.fetch("pins")
  identities = pins.map { |pin| pin.fetch("identity") }.sort
  abort "Review notices for every resolved dependency" unless identities == ["grdb.swift"]
  version = pins.fetch(0).fetch("state").fetch("version")
  notices = File.read(ARGV.fetch(1))
  abort "GRDB notice does not match the resolved version" unless notices.include?("## GRDB.swift #{version}\n")
  required = [
    "Copyright (C) 2015-2025 Gwendal Roué",
    "The above copyright notice and this permission notice shall be included",
    "THE SOFTWARE IS PROVIDED \"AS IS\""
  ]
  abort "GRDB MIT notice is incomplete" unless required.all? { |text| notices.include?(text) }
' "$project_root/Package.resolved" "$project_root/THIRD_PARTY_NOTICES.md"

# A checkout without the token companion has nothing to compare.
if [ -d "$project_root/Resources/TokenCompanion" ]; then
    /usr/bin/ruby -rjson -rdigest -e '
  root = ARGV.fetch(0)
  manifest = JSON.parse(File.read(File.join(root, "MANIFEST.json")))
  abort "Review companion version/API" unless manifest.fetch("product_version") == "0.3.2" && manifest.fetch("api_version") == "1"
  manifest.fetch("files").each do |name, expected|
    path = File.expand_path(name, root)
    abort "Invalid pinned resource" unless path.start_with?(File.expand_path(root) + "/") && File.file?(path) && !File.symlink?(path)
    abort "Pinned resource checksum changed: #{name}" unless Digest::SHA256.file(path).hexdigest == expected
  end
  # The app refuses a companion whose version differs from its own constants,
  # and the adapter refuses to start on any other pinned version.
  swift_pin = File.read(ARGV.fetch(1))
  abort "Swift companion pin differs from MANIFEST.json" unless
    swift_pin.include?(%(static let productVersion = "#{manifest.fetch("product_version")}")) &&
    swift_pin.include?(%(static let apiVersion = "#{manifest.fetch("api_version")}"))
  adapter = File.read(File.join(root, "project_control_metrics.py"))
  abort "Metrics adapter pin differs from MANIFEST.json" unless
    adapter.include?(%(__version__ != "#{manifest.fetch("product_version")}")) &&
    adapter.include?(%(API_VERSION = "#{manifest.fetch("api_version")}"))
' "$project_root/Resources/TokenCompanion" \
  "$project_root/Sources/ProjectControlCore/Tokens/TokenUsageProvider.swift"
fi

if [ "$#" -eq 1 ]; then
    swift package --disable-sandbox --package-path "$project_root" \
        dump-package >/dev/null
else
    swift package --package-path "$project_root" dump-package >/dev/null
fi

find "$project_root/Sources" "$project_root/Tests" \
    -type f -name '*.swift' -exec /bin/sh -c '
    # Parse each file on its own (top-level code is valid only in a lone
    # main.swift) and fail if any file fails; `-exec ... \;` ignores status.
    status=0
    for source do xcrun swiftc -frontend -parse "$source" || status=1; done
    exit "$status"
' sh {} +

applescript_build_directory=$(mktemp -d "${TMPDIR:-/tmp}/project-control-applescript.XXXXXX")
cleanup() {
    rm -rf "$applescript_build_directory"
}
trap cleanup EXIT INT TERM
/usr/bin/osacompile \
    -o "$applescript_build_directory/accessibility-audit.scpt" \
    "$project_root/Scripts/accessibility-audit.applescript"

if [ -d "$project_root/.github/workflows" ]; then
    ruby -e '
      require "yaml"
      ARGV.each { |path| YAML.parse_file(path) }
    ' "$project_root"/.github/workflows/*.yml
    # Workflow hygiene that review depends on: least-privilege token scope,
    # actions pinned to immutable commits, and no expression spliced into a
    # shell script (values travel through env: instead).
    /usr/bin/ruby -ryaml -e '
      ARGV.each do |path|
        workflow = YAML.load_file(path)
        abort "#{path}: a top-level permissions block is required" unless workflow.is_a?(Hash) && workflow.key?("permissions")
        (workflow["jobs"] || {}).each do |name, job|
          abort "#{path}: job #{name} needs timeout-minutes" unless job.key?("timeout-minutes")
          (job["steps"] || []).each do |step|
            uses = step["uses"]
            if uses && !uses.start_with?("./")
              abort "#{path}: #{name} must pin #{uses} to a full commit SHA" unless uses.match?(/@[0-9a-f]{40}\z/)
            end
            script = step["run"]
            abort "#{path}: #{name} interpolates an expression inside run:; pass it through env:" if script&.include?("${{")
          end
        end
      end
    ' "$project_root"/.github/workflows/*.yml
fi

# The app and helpers are signed with exactly this entitlement set: none.
if [ "$(/usr/bin/plutil -convert json -o - "$project_root/Resources/ProjectControl.entitlements")" != "{}" ]; then
    echo "The entitlements file must stay an empty dictionary." >&2
    exit 1
fi

# Against the empty tree, so a clean CI checkout is checked like local changes.
git -C "$project_root" diff --check \
    "$(git -C "$project_root" hash-object -t tree /dev/null)" -- .
# The folder of whoever works on this names an account; it belongs in no file.
if git -C "$project_root" grep --untracked -nIF -e "$HOME/" -- .; then
    echo "These lines name your home folder. Write ~ or a made-up path instead." >&2
    exit 1
fi
echo "Static repository checks passed."
