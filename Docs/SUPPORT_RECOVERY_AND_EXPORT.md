# Support, recovery, backup, and export

## Supported runtime

The declared minimum is macOS 15. A release archive must contain both `arm64`
and `x86_64` slices for the app and bundled MCP helper. Local developer bundles
contain the host architecture unless `PROJECT_CONTROL_BUILD_UNIVERSAL=1` is
explicitly requested.

## Backup and restore

Create a backup from **Sources & Privacy → Create backup…**. Choose a new file;
Project Control will not overwrite an existing destination. The resulting file
is a transactionally consistent SQLite backup. Sensitive value fields remain
authenticated-encrypted, but schema, IDs, timestamps, revisions, fingerprints,
statuses, and counts are not hidden by whole-file encryption.

Restore from **Sources & Privacy → Restore backup…**, or from the locked-storage
screen. The app copies the selected backup to a staging database, authenticates
the full store with the current Keychain key, and only then swaps it into place.
The prior database is archived beside the active database with a
`project-control-pre-recovery-<UUID>.sqlite` name. Sessions that work in Project
Control stop first; they stay in Codex and Claude Code. The restored state keeps
every agent loop key you revoked since, trusts only folders you trust at that moment,
and starts with the session list, work in sessions, full access, and token monitoring
off until you turn them on again. Before anything goes to a cloud you are asked again, and a
command to all projects shows its plan first. Every scheduled prompt is off, no pull request
repairs itself, and what you had allowed between projects once and for all is asked about again.
A project that you have paused stays paused.

Important recovery limits:

- A database backup does not contain or export the Keychain encryption key.
- A restore requires the exact key that encrypted that backup. A backup cannot
  recover a lost key by itself.
- The key uses `AfterFirstUnlockThisDeviceOnly`; macOS excludes it from backups
  and migration to another device. A regular database backup is therefore not a
  cross-machine recovery mechanism. Create a portable recovery kit in advance
  for an authorized restore on another Mac or clean user account.
- Never delete or replace the active database/key pair until a restore has been
  validated and the archived predecessor is preserved.
- If the key is missing, first recover that exact Keychain item. If no key copy
  exists and no previously created portable recovery kit and separate code are
  available, the protected value fields are intentionally unrecoverable. The
  file's structural metadata remains readable; archive the complete file before
  creating new local state.

## Portable recovery kit

Create a recovery kit from **Sources & Privacy → Create recovery kit…** while
encrypted storage is unlocked and no scan/import/recovery operation is active.
Project Control first creates a transactionally consistent database backup,
then writes a new `.pcrk` file without overwriting an existing path. The kit
contains the SQLite backup bytes and the application key wrapped with
AES-256-GCM under a machine-generated 256-bit recovery code. The kit exposes
the backup's unencrypted structural metadata even without the code.
HKDF-SHA256 uses a random salt and a fixed format-specific domain; it is not a
password-hardening scheme. Creation does not accept a password or user-supplied
code; restore requires the exact canonical 256-bit code emitted during
creation.

The 43-character URL-safe code is shown for that creation flow and is not stored
in the kit or database. Save it separately from the `.pcrk` file. Copying it
uses the system clipboard; clear the clipboard after placing the code in a
password manager or offline record. Losing either artifact prevents portable
recovery. Anyone who obtains both should be treated as able to recover the
portfolio.

Restore a kit from the locked-storage screen. Before changing active storage,
Project Control rejects symbolic links, non-regular files, malformed or
non-canonical metadata, unsupported format/algorithm values, truncation,
trailing bytes, and inputs above the 512 MiB database plus 16 KiB manifest
limits. It authenticates the wrapped key and metadata, verifies the complete
database digest, stages the database in a new mode-0600 file, opens it with the
recovered key, and validates the SQLite store and application checkpoint.

Only after validation does the app preserve non-synchronizing pending and predecessor
keys under transaction-scoped Keychain accounts, durably hard-link the current
database as `project-control-pre-recovery-<UUID>.sqlite`, and atomically exchange
the active and staged names. A private journal lets the next launch finish an
interrupted exchange or cleanup while the active name always contains either
the complete predecessor or complete replacement. After the replacement opens
and authenticates, the recovered key becomes the primary Keychain item and the
pending entry is removed; the predecessor key remains available for its archive.
Keep that archive and recovery-key account until a launch, relaunch, and
portfolio comparison succeed. Recovery changes the active database/key pair;
use it as a deliberate disaster-recovery operation, not as routine import.

## Provider import

Project Control accepts only the versioned explicit-export contract documented
in `Contracts/explicit-provider-export-v1.md`. Imports are regular,
non-symbolic-link JSON files selected by the user and are limited by bytes,
nesting, identifiers, records, warnings, evidence items, and timestamps.
Unsupported schema, logout, revocation, partial permission, truncation, and
malformed records degrade source coverage; they do not erase or freshen prior
truth.

Do not send provider exports to support. Reproduce with a minimal synthetic file
that contains no private paths, prompts, responses, account identifiers, or
secrets.

## Read-only MCP export

Release bundles include the MCP executable at:

`ProjectControl.app/Contents/Helpers/project-control-mcp`

After installing in `/Applications`, a local MCP client can launch:

`/Applications/ProjectControl.app/Contents/Helpers/project-control-mcp`

The helper speaks newline-delimited MCP JSON-RPC over standard input/output and
exposes exactly four read-only tools. It reads the redacted snapshot described
in [PRIVACY.md](PRIVACY.md); it does not open the SQLite database and has no
write or resume tool. Run `Scripts/smoke-mcp.sh` against the installed helper to
verify initialization and tool annotations.

## Support evidence

`Scripts/collect-support-diagnostics.sh` creates a new 0700 directory containing
one 0600 property list with OS/build/architecture, the diagnostics-script
revision, public app versions, binary hashes, and boolean
signature/Gatekeeper/notarization/privacy checks. It intentionally collects no
logs, paths, database state, Keychain material, project/provider content, or
signing identity.

For a release candidate, pass the matching `release-metadata.plist`. The script
then requires the metadata version, build, application hash, MCP hash, and
source revision to match the inspected bundle. The source revision is embedded
in `Info.plist` before the bundle is signed. Only after those checks does the
script record the candidate source revision and declared release-archive hash
with `candidateMetadataMatches=true`. Matching metadata alone proves only that
the files agree with each other (anyone can write matching metadata), so
`candidateBindingVerified=true` additionally requires a valid signature and a
Gatekeeper verdict of a notarized Developer ID application. Without metadata the
result is explicitly unbound and cannot establish which source produced the app. Run it with a new
absolute output directory:

```sh
./Scripts/collect-support-diagnostics.sh /absolute/new/output-directory \
  /Applications/ProjectControl.app \
  /path/to/release-metadata.plist
```

Before requesting support, collect only:

- Project Control version and source revision from the release metadata;
- macOS version, hardware architecture, and whether the bundle came from the
  notarized release archive or a local ad-hoc build;
- the exact gate command and its sanitized error;
- source coverage/health codes and accessibility identifiers involved;
- whether the issue reproduces with an empty temporary portfolio.

Do not attach the database, backup, recovery kit, recovery code, Keychain item,
approved paths, Git configuration, provider export, MCP snapshot, handoff,
receipt payload, signing certificate, notary key, or full system log without an
explicitly agreed secure transfer and redaction plan.
