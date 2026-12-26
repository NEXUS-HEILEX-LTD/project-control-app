# Release checklist

No item passes because a script, workflow, manifest, or document exists. Attach
the exact result for the candidate source revision and archive SHA-256. Any
missing, skipped, timed-out, partial, or stale result is a release blocker.

## Candidate identity

- [ ] Working tree is clean and the checked-out tag is exactly
  `v<CFBundleShortVersionString>`.
- [ ] `CFBundleVersion`, release notes, dependency lock, and support statement
  match the intended candidate.
- [ ] Review records the immutable source revision and designated release
  operator.

## Repo-local gates

- [ ] `Scripts/verify-static.sh` passes shell, Swift parse, package, plist,
  privacy-manifest, entitlement, workflow-YAML, and whitespace checks.
- [ ] `Scripts/full-xcode-gate.sh` passes using a selected full Xcode, including
  all deterministic tests and release builds of the app and MCP helper.
- [ ] `Scripts/smoke-distribution.sh` passes encrypted first launch, every
  page, foreground classification, and relaunch against the built bundle.
- [ ] `Scripts/smoke-workspace.sh` proves, in each tool's protocol, a session on a task
  from the trust question over a permission, a question, a stop, and a crash to the task
  in Review; a hand-over to the other tool; a command to all projects that leaves out the one
  with a version and takes the others through two rounds; the same in the cloud of both tools,
  where nothing begins before the owner allows it and the work comes home as branches; AI
  proposal application; token counts, in a build with the token companion; and encrypted relaunch.
- [ ] `Scripts/verify-app-bundle.sh` verifies notices, the helper's signing identifier,
  and that the bundle holds no other helper. In a build with the token companion it also
  verifies the companion's pinned files (hashed by the host's interpreter, not the bundle's),
  relocatable Python, and runtime provenance for every architecture.
- [ ] On the owner's Mac, `LiveToolTests` pass with the real, signed-in Codex and Claude
  Code of that day, and sessions in both tools complete the end-to-end acceptance in
  [PERSONAL_WORKSPACE.md](PERSONAL_WORKSPACE.md).
- [ ] On the owner's Mac, the session list shows both tools' real sessions, and each
  kind of row opens its conversation here: a Codex chat, an open, a background, and a
  closed Claude Code session. "Move it here", "Continue in a copy", "Change it and try
  again" on an earlier prompt, "Continue in" the other tool, and opening in the tool's
  own app work for each kind that offers them.
- [ ] On the owner's Mac, a session in the cloud of each tool begins, is followed, answered,
  and stopped as far as the tool allows, and comes home as a branch: every point of the list
  under "Not proven yet" in [CLOUD_SESSIONS.md](CLOUD_SESSIONS.md). One command to several
  projects does the same.
- [ ] On the owner's Mac, two sessions work on one project at the same time, each on a branch of
  its own, and their work goes in, once with a conflict that a session solves. In a repository
  made for trying it, a real pull request is opened, a check fails and is repaired by itself, a
  stranger's remark waits for a click, and the pull request is merged. A scheduled prompt runs
  at its time, and a question goes from one project to another and back.
- [ ] `Scripts/smoke-mcp.sh` proves the bundled helper initializes and exposes
  exactly four tools marked read-only and non-destructive.
- [ ] `Scripts/collect-support-diagnostics.sh` produces only the reviewed
  redacted property-list fields and reports `candidateBindingVerified=true`
  against the candidate's matching `release-metadata.plist`.
- [ ] `Scripts/accessibility-audit.sh` passes its isolated keyboard/navigation,
  import/error, identity, agent loop trust, backup/restore, locked-storage, and
  portable-recovery flows with Accessibility permission; the system-panel,
  VoiceOver, display-setting, and independent-review checklist in
  [ACCESSIBILITY.md](ACCESSIBILITY.md) has no blocker.
- [ ] The 500-repository, ten-iteration profile in
  [PERFORMANCE.md](PERFORMANCE.md) passes with retained measurements.
- [ ] Backup, staged restore, migration, upgrade, and rollback tests pass; a
  manual candidate exercise follows [UPGRADE_AND_ROLLBACK.md](UPGRADE_AND_ROLLBACK.md).
- [ ] Portable recovery-kit tests pass for end-to-end store recovery, wrong
  code, tampered metadata/database, truncation, size limits, symbolic links,
  canonical code/manifest parsing, private staging, and no-overwrite behavior.
- [ ] On the candidate app, a recovery kit and separately retained code restore
  storage on a clean user account. Wrong-code, corrupt-kit, Keychain-failure,
  and interrupted-activation exercises leave the predecessor recoverable; the
  generated code is not persisted or co-located with the kit.
- [ ] Provider contract fixtures cover supported schemas, drift, limits,
  duplicates, clock skew, logout/revocation, partial permissions, truncation,
  outage, and transcript exclusion.
- [ ] Agent loop fixtures cover envelope/payload bounds, unknown/revoked keys,
  signature and project binding, stale revision/fingerprint, protected gates,
  duplicate receipts, and handoff redaction/limits.
- [ ] A real signer follows `Docs/AGENT_LOOP_KEYS.md`: its printed
  fingerprint matches the trust dialog, both keys verify during a rotation
  overlap, and the revoked key is rejected afterwards.

## Privacy and security

- [ ] Runtime data flows and dependencies match
  `Resources/PrivacyInfo.xcprivacy`; a generated Xcode privacy report is
  reviewed and retained.
- [ ] MCP snapshot, provider import, handoff preview, support diagnostics, logs,
  errors, regular backups, portable recovery kit/code handling, clipboard
  warning, and deletion behavior match [PRIVACY.md](PRIVACY.md).
- [ ] The threat model and root `SECURITY.md` were reviewed against the exact
  candidate; every material scenario is resolved, accepted by the owner with
  rationale, or blocks release.
- [ ] An independent security reviewer reports no unresolved release blocker.
  Repository authorship or an automated self-review alone does not satisfy this
  gate.
- [ ] Dependency advisories, license obligations, action pinning, release-secret
  access, and environment-approval rules were independently checked.

## Signed and notarized package

- [ ] Release credentials exist only in the operator Keychain or protected CI
  environment. No credential value appears in source, artifacts, or logs.
- [ ] The `release` environment requires the intended reviewer/owner approval,
  with self-review prevented and administrator bypass off.
- [ ] The `release` environment has a deployment rule of type **tag** for `v*`
  (a branch rule would also match a branch named like a tag), signing and
  notary secrets exist only at environment scope (never repository scope), and a
  tag ruleset restricts who can create or move `v*` tags.
- [ ] The repository variable `PROJECT_CONTROL_TEAM_ID` holds the expected
  Developer ID Team ID; `Scripts/verify-release.sh` and
  `Scripts/verify-clean-machine.sh` accept only that publisher.
- [ ] `.github/workflows/release.yml` runs from the exact version tag and
  `Scripts/package-release.sh` returns Apple status `Accepted`.
- [ ] App, MCP helper, and, in a build with the token companion, Python and its native
  extensions are universal `arm64`/`x86_64`, Developer ID
  signed with hardened runtime and timestamp, and contain only the reviewed
  empty entitlement set.
- [ ] `spctl`, `codesign`, and `stapler validate` pass after stapling, on a host
  where `spctl --status` reports assessments enabled and the verdict's source is
  `Notarized Developer ID` (`Scripts/verify-release.sh` checks both, and checks
  every signature before it runs any code from the candidate).
- [ ] `SHA256SUMS`, `notarization.json`, and `release-metadata.plist` are retained
  with the archive.

## Fresh-machine and support readiness

- [ ] The same downloaded archive passes `Scripts/verify-clean-machine.sh` on
  fresh macOS 15 Apple Silicon, macOS 15 Intel, and current macOS Apple Silicon
  hosts that did not build it.
- [ ] Upgrade and rollback are proven on each supported OS/architecture row with
  the matching encrypted backup and Keychain key.
- [ ] Portable kit recovery is proven on at least one clean supported Mac/user
  account with the kit and code transferred through separate reviewed channels.
- [ ] Support has verified the recovery limits, export/MCP path, redaction rules,
  and private vulnerability-reporting route in
  [SUPPORT_RECOVERY_AND_EXPORT.md](SUPPORT_RECOVERY_AND_EXPORT.md).
- [ ] A release owner reviews every attached receipt and records the final
  go/no-go decision. The workflow never publishes or announces a release by
  itself.

## External inputs that cannot be fabricated

Developer Program membership, Developer ID certificate, notary API key, Apple
service availability, protected-environment approval, real provider-issued
fixtures/authentication states, representative owner-approved portfolio data,
full Xcode/Accessibility/Instruments permissions, clean supported machines, and
independent privacy/security/accessibility review must be supplied and actually
exercised. Their absence is an explicit no-go, never an inferred pass.
