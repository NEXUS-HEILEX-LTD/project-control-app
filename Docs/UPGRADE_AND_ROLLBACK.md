# Upgrade and rollback

## Compatibility contract

Project Control declares macOS 15 as its minimum deployment target. Signed
release archives are universal for Apple Silicon and Intel. The release
workflow verifies a notarized archive on fresh `macos-15`, `macos-15-intel`, and
`macos-26` runners, the newest hosted runner image it uses. macOS 27 is the
current macOS. It is not in that hosted matrix, so it is covered by running the
repo-local gates on a macOS 27 Mac. That covers the built bundle, not a notarized download.

Database changes use ordered GRDB migrations. Migrations are forward operations;
an older app is not assumed to understand a database opened by a newer app. The
encrypted application checkpoint also has an explicit schema version and fails
closed when unsupported.

Workspace checkpoint schema version 2 authenticates original version-1 bytes
before adding default plans, runtime state, preferences, and token state. The
next atomic checkpoint persists version 2; there is no destructive SQL migration
for this extension. Older apps need their pre-upgrade backup. Before it writes
the first version-2 checkpoint, the app saves that backup automatically to
`~/Library/Application Support/ProjectControl/Backups/pre-schema-v2-from-v1-<UTC
time>-<id>.sqlite` and reports its path; if the backup fails, storage stays
locked and nothing is upgraded. The backup needs the same Keychain key as the
database, which the upgrade does not change. Interrupted runs become uncertain
on relaunch and are never resent.

0.4.0 adds to the checkpoint what a project is set up with, scheduled prompts, the branches of
sessions with their pull requests, questions between projects, and token counts, without a new
schema version. 0.3.0 opens such a checkpoint, ignores these parts, and leaves them out when it
saves for the first time. The branches and their folders in `~/.project-control/copies` stay in
Git; an older app may list their sessions under "No project yet". Take open work in before going
back.

Owner gate, blocker, and project-relationship decisions are appended as manual
observations. The relationship payload is new in 0.2.0, so an older app cannot
decode an observation that records one; rollback after recording a relationship
also requires the pre-upgrade backup.

## Upgrade procedure

1. Confirm the current app can unlock storage and complete a scan-free relaunch.
2. Create an encrypted backup to a new destination and retain the matching
   Keychain item through the upgrade window.
3. For disaster recovery across machines, optionally create a portable recovery
   kit and store its 256-bit code separately. Do not substitute a kit for the
   ordinary rollback backup/key pair, and do not test recovery against the only
   production copy.
4. Record the current app version, database-backup checksum, optional recovery-
   kit checksum, macOS version, and architecture.
5. Verify the candidate archive checksum, Developer ID signature, notarization
   ticket, and Gatekeeper assessment with `Scripts/verify-clean-machine.sh`.
6. Quit Project Control and replace only the app bundle. Do not replace the
   database or Keychain item during a normal upgrade.
7. Launch the new app, confirm persistence readiness, existing project count,
   source status, identities, and aliases, then create a fresh post-upgrade
   backup.

## Rollback procedure

If the upgraded app has not opened or migrated the database, restore the prior
app bundle and verify its signature before launch.

If the upgraded app opened the database, do not point the older app at that
potentially migrated database. Quit the app, preserve the post-upgrade database
for diagnosis, restore the pre-upgrade encrypted backup with its matching
Keychain key, and then launch the previously verified app bundle. Validate
project count, source health, identity aliases, and a relaunch before declaring
rollback complete.

The in-app restore validates a staged copy and archives the predecessor. Keep
that archived database until the release decision is final. A failed rollback
is a release blocker; do not solve it by deleting the Keychain key or allowing
the app to create replacement state over an unresolved database.

If the matching Keychain item cannot be recovered, use a previously created
portable recovery kit only with its separately stored code and only after
preserving the current database/key pair. A successful kit restore replaces
both active database and Project Control Keychain key and archives the prior
database. Verify launch, relaunch, project/source counts, aliases, and integrity
before deleting any predecessor. A kit without its code, or a code without its
kit, is not a recovery path.

## Release proof

For each supported OS/architecture row, retain the exact archive SHA-256,
source revision, runner or machine identity, OS build, first-launch result,
relaunch result, migration/restore result, and reviewer. A workflow definition
is a runnable gate, not evidence that a particular version passed it.
