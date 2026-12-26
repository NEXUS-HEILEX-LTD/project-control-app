# Security and design review, 2026-12-14

Scope: every file in `Sources/`, `Resources/`, `Scripts/`, `Tests/`, and
`.github/workflows/`, read against the goals and invariants in `DESIGN.md`, `SECURITY.md`, and
`Docs/THREAT_MODEL.md`. Six subsystem reviews ran in parallel (persistence and
recovery; the token companion; provider ingestion and agent loop receipts;
projection and identity; the SwiftUI app; build, release, and CI), and the Git,
runtime, approval-helper, MCP, token-client, workspace-model, and planning code
was reviewed directly. Findings were checked against the code before fixing,
and most were reproduced. This is not the independent review the release
checklist requires.

Severity follows `Docs/THREAT_MODEL.md` §4. "Fixed" means changed in this
working tree, with a regression test where one is named.

## Fixed

### High

1. **An unsigned provider export could clear a security, external, or release
   no-go**, including one recorded from a signed agent loop receipt. The
   projection keeps one unscoped gate and ordered claims by time, so a later
   provider `go`, `conditional`, or `unknown` replaced the no-go and its P1
   attention item, in the UI and over MCP. *Fix:* only the owner relaxes a gate.
   The export adapter refuses provider gate claims other than `no_go` (warning
   `gate_relaxation_not_applied`), and the projection engine ignores
   non-manual `go` and non-owner `conditional`/`unknown` claims, including
   claims stored before this change. Untrusted sources may still add a no-go or
   open an owner decision; opening one over an existing no-go keeps the no-go.
   (`ProjectionEngine.projectGate`, `ExplicitExportAdapter`; tests
   `untrustedSourcesCannotRelaxGates`, `providerGateRelaxationIsNotApplied`.)

### Medium

2. **Provider exports wrote arbitrary paths into the identity registry.** An
   export could create workspaces anywhere (including `/`), attach them to an
   existing project by its guessable `.git` path, overwrite a workspace's Git
   common directory, and widen the session-import scope; the first path became
   the default coding workspace, which Codex uses as its sandbox's writable
   root. *Fix:* an export only binds to a workspace Local Git discovered, by
   exact path and common directory (`IdentityRegistry.existingAssignment`); it
   never creates or changes an identity. Coding conversations also require a
   real Git checkout (never `/` or the home folder), and session import is
   limited to currently approved folders. (Tests `exportsCannotWriteIdentities`,
   `codingNeedsAGitCheckout`.)
3. **The runtime approval card could hide what was being approved.** Long
   inputs were truncated (the Allow button stayed visible), JSON keys came out in
   random order so `file_path` could fall outside the visible part, bidirectional
   and zero-width characters rendered, and Codex cards showed the model's own
   `reason` instead of the effect. *Fix:* `ApprovalDisplay` builds the card:
   tool, command, file path (flagged when outside the workspace), working
   directory, extra access requested, then the complete request with sorted keys
   in a scroll view; hidden characters appear as `\u{…}` escapes with a warning,
   and the card states the effect (Codex approval usually means running outside
   its sandbox; Claude has no OS sandbox). (`ApprovalPresentationTests`.)
4. **Dirty-tree evidence stayed "current" after further edits.** The dirty
   fingerprint hashed only `git status` paths, so evidence or a signed receipt
   bound to a dirty tree stayed current after any edit to an already-changed or
   untracked file (reproduced). *Fix:* `DirtyStateFingerprint` adds the content
   of every worktree-changed and untracked file (porcelain v2 also binds staged
   blobs), read relative to the repository with no symlink followed in any
   component, regular files only, within byte budgets; clean trees keep their
   old fingerprint. Evidence bound to a dirty tree becomes stale once after
   upgrading. (`dirtyFingerprintCoversContent`, `dirtyFingerprintCoversStagedContent`,
   `dirtyFingerprintReadBoundary`.)
5. **A receipt's signer-controlled `emitted_at` placed its facts in time.** A
   future-dated receipt hid all newer agent loop evidence and planted
   observations that activated later. *Fix:* receipt facts are placed at
   verification time. (`emittedAtIsNotATrustInput`.)
6. **Launch adopted any Keychain item named like a recovery key** and made it
   the primary key, so a same-user process could install its own database and
   key. *Fix:* a pending activation key is a candidate only when the same
   transaction archived exactly the current primary key (a process that cannot
   read that key cannot arrange this); archived keys are never launch
   candidates; with no usable primary key, storage stays locked. The recovery
   scan now reads only recovery items, never with authentication UI, and skips
   unreadable ones. (`recoveryCandidateResolution`, `recoveryCandidateFallback`,
   crash-state matrix.)
7. **A restored backup kept SQLite triggers and views** that silently dropped
   later owner decisions and revocations. *Fix:* the schema must equal what
   Project Control's migrations create (a subset before migration, an exact
   match after), checked before any migration write; every connection sets
   `trusted_schema=OFF` and `cell_size_check=ON`. (`foreignSchemaObjectsAreRefused`.)
8. **A restored backup or kit was acted on as current consent**: it re-enabled
   the AI workspace and ran the engine paths it recorded, restarted token
   monitoring, and re-trusted revoked agent loop keys. *Fix:* restored state
   keeps every current revocation and starts with the AI workspace and
   monitoring off; the dialogs name the artifact and these effects.
   (`restoredStateIsPrepared`.)
9. **Release verification ran archive code before checking its signature, and
   accepted any Developer ID.** *Fix:* `verify-release.sh` checks
   architectures, every signature (each Mach-O of the bundled Python included)
   against the Developer ID requirement for `PROJECT_CONTROL_TEAM_ID`,
   timestamps, empty entitlements, enabled Gatekeeper with a notarized source,
   and the stapled ticket, before it runs anything from the candidate. Pinned
   companion files are hashed by the host's interpreter, not the bundle's.

### Low

- **Agent loop trust:** the key trusted is the one whose fingerprint was shown
  (read once, descriptor-bound, no symlink, FIFO, or oversize); revocation
  covers the public key under every ID, survives restores, and works with a
  clock behind the confirmation time; small-order Ed25519 keys are refused; the
  owner chooses which project a receipt is for, and the receipt must name it.
- **Import robustness:** non-blocking opens (a FIFO cannot hang an import while
  it holds the storage lease); cached date formatters and an evidence cap that
  counts every examined item; a fast path for unescaped strings in the
  duplicate-key validator; provider `git_state` and `release_gate` evidence
  refused, and only Local Git evidence defines the current revision; unreadable
  session folders make an import partial.
- **Projection:** every owner blocker decision outranks later claims (which may
  only raise a protected blocker); corrections need authority over their target;
  sessions from unusable sources project as stale; agent loop ingestion uses the
  alias-combined history; a project whose checkout still exists is never
  declared absent; handoff redaction covers SSH remotes, `$HOME`, and relative
  paths; identity merges must target one of the issue's candidates.
- **Persistence:** backups never write through a dangling link or replace a
  file (exclusive temporary file, exclusive rename), and oversized databases are
  refused instead of producing an unrestorable backup.
- **Token companion:** connection cap, timeouts, and header limits before
  authentication; any `Origin` header is refused; one malformed agent loop
  run no longer stops collection for every project; SQLite temporary files stay
  in the private state directory; a stale runtime file is removed before launch;
  more rows than the app keeps make a partial snapshot instead of a permanently
  failing refresh.
- **App:** fixture-engine smoke hooks are refused in team-signed builds, and a
  smoke receipt is written only beside its validated temporary database; Open in
  Claude Code shows and confirms the command and refuses hidden characters; the
  recovery code stays on this Mac, is marked concealed, clears after a minute,
  and its sheet requires confirming the code was stored; long output is drawn
  with a bounded cost and live command output keeps its last megabyte; untrusted
  labels show hidden characters; engine paths are saved and checked explicitly;
  the menu bar summary reports the weakest source and stale projects; Yellow-zone
  decisions are recorded (Settings → Recent decisions).
- **Planning:** new Manager conversations run in Project Control's own empty
  folder, so a repository's `CLAUDE.md` or `AGENTS.md` never reaches the
  planner; the fixture engine now asserts every planning containment flag.
- **Git:** output draining and the one-time `xcrun` probe have deadlines (the
  probe was a lead for the CI hangs in `TODO.md`).
- **Build and CI:** secrets are removed from the environment and disk once
  imported; `inputs.version` travels through `env:`; the trap exits and
  restores the keychain search list; release builds pin `Package.resolved`,
  strip debug stabs (which embedded the builder's home path), refuse a
  substituted Python runtime, re-download and re-verify runtime archives, record
  provenance for both architectures, and recheck the tree after building; the
  approval helper has an explicit signing identifier; unused `libpython` and
  build-only stdlib are no longer shipped; `verify-static.sh` enforces SHA-pinned
  actions, no expressions in `run:`, permissions and job timeouts, and an empty
  entitlement set; CI samples stuck processes and uploads them; the performance
  harness stops an iteration that never returns; support diagnostics bind a
  candidate only when its signature and notarization check out.

## Not fixed: needs a decision or work outside this repository

- **Checkpoint rollback and row deletion (Medium).** Rows are authenticated one
  by one; nothing binds the set of append-only rows or the checkpoint's
  generation, so a same-user process (or a tampered backup that is then
  restored) can delete facts or put back an older checkpoint. Recommended: a MAC'd
  head record (database ID, generation, row digest) written in each commit, and a
  generation counter kept outside the file (Keychain). This changes the storage
  format; it should be built with a migration and tested against a copy of real
  data, not patched in place.
- **MCP usefulness versus privacy.** The snapshot re-keys IDs per process and
  replaces every label, so an agent cannot tell which project is the repository
  it works in. Loosening this (stable per-install IDs, a workspace-lookup tool, or
  sanitized labels) changes the documented disclosure policy and is the owner's
  call.
- **Clear ID columns are unsalted SHA-256 hashes of absolute paths**, so a copied
  database confirms guessed paths offline. Keyed IDs need an identity migration.
- **Projects with several worktrees** share one repository state, so evidence
  from the other worktree reads as stale and a partial inspection can look
  complete. A per-workspace binding is a projection-model change.
- **Codex project configuration.** Inherited MCP servers are disabled from the
  user-level config only; whether `config/read` without a working directory
  reports a trusted project's `.codex/config.toml` must be checked against a live
  Codex.
- **Approval channel.** Settled since: the approval helper and its files are gone, and
  both tools ask over their own input and output (threat model, update 2026-12-23).
- **Release environment settings** cannot be proven from YAML: a tag-type
  deployment rule, required reviewers without self-review, environment-only
  secrets, and a tag ruleset (see the release checklist). Splitting the unsigned
  build from the signing job, and artifact attestations, are recommended next.
- **The data-protection keychain** (an app access group) would stop other
  processes creating items in the service and make the key truly device-only;
  it needs a signed team identity.

## Verification of this change

`Scripts/test.sh` (core and app suites), `Scripts/verify-static.sh`,
`Scripts/build-app.sh` with `Scripts/verify-app-bundle.sh` (including both helper
smokes), and a 20-repository performance soak pass locally. The GUI gates,
release packaging, notarization, and clean-machine verification were not run:
they need the Mac's desktop or release credentials.
