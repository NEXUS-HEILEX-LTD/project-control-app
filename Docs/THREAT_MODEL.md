# Project Control threat model

Model date: 2026-11-17. This version adds the personal AI workspace (opt-in coding
and planning engines, the private approval helper, the token
companion, local session-metadata import, and owner decisions) to the Milestones
1–5 baseline. This model is reusable architecture guidance, not a vulnerability
finding or independent audit. Anchors are `file:line` of the cited declaration
at that revision; revalidate them when the files change. A focused sequential
architecture review was performed for this model; an independent review remains
a release gate.

Update 2026-12-14: the [security review](SECURITY_REVIEW_2026-12-14.md) of that
date fixed, among others, provider gate relaxation, identity creation by
imports, the approval card's fidelity, content-blind dirty fingerprints, signer
timestamps as trust inputs, launch-time adoption of planted recovery keys,
foreign schema objects in restores, consent restored from old checkpoints, and
release verification order. Line anchors below predate those changes; the
review lists the residual risks still open.

Update 2026-12-19: the app now opens on one list of the owner's Codex and Claude
Code sessions (opt-in, separate from the AI workspace), keeps itself current,
opens sessions in the tool they belong to, and accepts folders without Git as
projects. The rows marked "session list" below describe it. A runtime that was
closed can no longer start a process.

Update 2026-12-23: the owner now works in the sessions of both tools inside the
app: prompts, permission requests, questions, plans, changes, and earlier
conversations. The app's own coding runs, the approval helper, and the private file
channel to it are gone; permission answers travel over the input of the tool itself.
New in scope are trust per folder, full access as a switched choice, moving a session
here from a terminal, and text and pictures that enter a prompt without being typed.
The rows named "live sessions", "folder trust", and "moving a session" describe them.

Later on the same day, for the version after 0.2.0: one command line on every page also
runs commands in the owner's own shell (`!`), sends a prompt to another project (`#`), and
opens a project's folder and instruction files in other apps. The rows named "own shell"
and "command line" describe them.

Update 2026-12-25: one command can go to all projects. The Manager says which ones it is
meant for, and Project Control starts a session in each and lets it go on in rounds. This is
the first time that prompts go out which the owner did not write or send one by one. The
rows named "commands to all projects" describe it.

On the same day: a session, and every session of such a command, can run in the cloud of its
tool's maker. New in scope are what leaves this Mac for that, what comes back through GitHub,
where others may write too, and the owner's own Git with their settings. The rows named "cloud"
describe them.

## 1. Overview

Project Control is a local macOS truth and continuity layer. A user selects
filesystem roots and provider-export/receipt files. Bounded adapters normalize
those inputs into append-only observations and evidence, a deterministic engine
projects current state, and a SQLite store preserves it with authenticated
encryption on selected sensitive value fields. Structural columns remain clear.
SwiftUI renders state, and an atomic bounded snapshot feeds a bundled read-only
MCP process. A normal backup preserves the database without the Keychain key;
an explicit portable recovery flow instead wraps that key under a separate,
machine-generated 256-bit recovery code.
Release tooling separately builds a universal app/helper pair, signs it with a
Developer ID identity, submits it to Apple, staples the ticket, and verifies the
same archive on fresh hosts.

Work in sessions is opt-in and off by default. Once the owner turns it on, the app
starts the separately installed Codex app-server and Claude Code in the folders the
owner works in, passes on the owner's prompts and permission decisions, and shows what
the tools report. Conversations stay in the tools' own stores. The Manager's planning
conversations, which run without tools, are kept in the encrypted checkpoint. A build with
the token companion, a separate program that is not part of the open source project, can
also read local provider transcript metadata and serve token counters on loopback, once the
owner turns that on.

```mermaid
flowchart LR
    U["Local user"] -->|"approves roots and files"| A["SwiftUI app"]
    R["Untrusted Git repositories"] --> D["Bounded scanner and sandboxed Git"]
    P["Untrusted provider export"] --> E["Bounded versioned export parser"]
    L["Signed agent loop receipt"] --> V["Trust registry and Ed25519 verifier"]
    D --> O["Append-only facts"]
    E --> O
    V --> O
    O --> S["SQLite with encrypted sensitive fields"]
    K["Device-only Keychain key"] --> S
    S --> B["Encrypted backup without key"]
    S --> RKit["Portable recovery kit"]
    K -->|"AES-GCM wrapped key"| RKit
    RC["Separate 256-bit recovery code"] --> RKit
    RKit -->|"authenticated staged restore"| A
    O --> X["Deterministic projection"]
    X --> A
    X --> J["Bounded redacted snapshot"]
    J --> M["Read-only MCP over stdio"]
    C["Protected release operator and CI"] --> Q["Universal build, Developer ID, notarization"]
    U -->|"opts in, prompts, trusts, allows"| W["Live sessions and Manager (off by default)"]
    W -->|"prompts and answers on standard input"| N["Installed Codex / Claude Code"]
    N -->|"text, steps, permission requests"| W
    N -->|"own store"| T
    W -->|"choices, unsent text, decisions, Manager conversations, commands to all projects"| S
    T["Provider transcript stores"] --> Y["Token companion, in builds with it, on loopback, per-launch token"]
    Y --> W
    T -->|"owner-selected folder, metadata only"| E
```

### Components and source evidence

| Component | Security role | Evidence |
|---|---|---|
| Root scanner | Rejects invalid/symlink roots, does not follow child symlinks, caps directories, entries, and repositories | `Sources/ProjectControlCore/Discovery/RepositoryScanner.swift:17` (limits), `:52` (`discover`) |
| Git inspector | Revalidates approved-root containment, neutralizes filters, runs fixed Git through a deny-write sandbox, caps output, and terminates on deadline | `Sources/ProjectControlCore/Discovery/GitClient.swift:37` (`inspect`), `:675` (`runSynchronously`) |
| Provider import | Reads only a selected regular non-symlink file, caps bytes/nesting, uses fixed diagnostics, schema/capability checks, and record/evidence limits | `Sources/ProjectControlCore/Adapters/BoundedExportArtifactReader.swift:48`; `Sources/ProjectControlCore/Adapters/ExplicitExportContract.swift:199` |
| Session-metadata import | From an owner-selected Codex/Claude Code folder, reads only session ID, working directory, and last activity in bounded head/tail windows without following symlinks; exports only sessions inside approved workspaces | `Sources/ProjectControlCore/Adapters/ProviderSessionMetadataExporter.swift:18` |
| Agent loop verifier | Requires a confirmed non-revoked Ed25519 key, verifies domain-separated exact bytes and project/revision binding, and rejects gate relaxation without independent authorization; issuance and rotation follow `Docs/AGENT_LOOP_KEYS.md` | `Sources/ProjectControlCore/AgentLoop/AgentLoopReceiptVerification.swift:66` (registry), `:292` (`verify`) |
| Owner decisions | Gate, blocker, and relationship decisions are validated manual observations that outrank provider and agent claims | `Sources/ProjectControlCore/Domain/OwnerDecisions.swift:28` |
| Local persistence | Rejects database symlinks, creates 0700/0600 storage, atomically commits facts/checkpoint, validates backups before activation, and backs up before a one-way checkpoint upgrade | `Sources/ProjectControlCore/Persistence/ProjectControlStore.swift:64`, `:304` (`commitApplicationState`), `:432` (`backupBeforeCheckpointUpgrade`), `:485` (`restoreBackup`) |
| Key management and encryption | Generates 32 random bytes, stores them device-only/non-synchronizing in Keychain, reads them without allowing authentication UI unless the owner clicks "Let macOS ask…", refuses a missing key for an existing database, exposes replacement only for explicit recovery, and uses AES-256-GCM with authenticated context | `Sources/ProjectControlCore/Persistence/ApplicationEncryptionKey.swift:336`, `:412` (`loadKey`), `:677` (manager); `Sources/ProjectControlCore/Persistence/SensitiveValueCipher.swift:7` |
| Portable recovery | Generates a 256-bit code, wraps the application key with AES-256-GCM over authenticated canonical metadata, verifies the full database digest, bounds/revalidates files, stages privately without overwrite, then validates the store before database/key activation | `Sources/ProjectControlCore/Recovery/RecoveryKit.swift:69`; `Sources/ProjectControlApp/PortfolioModel.swift:628` (`restoreRecoveryKit`), `:1510` (`loadPersistence`) |
| Snapshot and MCP | Replaces every generic text field with a closed-vocabulary value, keys all UUIDs, reprojects writes and legacy v1 files, rejects invalid structure/categories, reapplies the disclosure policy to every loaded/custom provider, omits references, caps snapshot/request/pagination sizes, negotiates the protocol version, validates lifecycle/arguments, and exposes four fixed tools | `Sources/ProjectControlCore/Integration/AgentSnapshotPrivacyPolicy.swift:12`; `Sources/ProjectControlCore/Integration/ReadOnlyMCPServer.swift:173`; `AgentSnapshotBuilder.swift`; `SnapshotStore.swift` |
| Handoff | Requires complete, current revision-bound evidence and produces only a bounded redacted preview. Invisible and direction-changing characters are shown as escapes, in this preview and in the text that hands a conversation to the other tool | `Sources/ProjectControlCore/Continuity/HandoffPackageBuilder.swift:142` |
| Switch for running the tools | Off by default; while off, no tool is looked for, checked, or started; turning it off ends the sessions that work here, after a question when one is busy | `Sources/ProjectControlApp/WorkspaceModel.swift` (`setEngineAccess`); `Sources/ProjectControlApp/SessionCenter.swift` (`connect`, `disconnect`) |
| Session list | Off by default. Runs `claude agents --json --all` and one Codex app-server, sends no prompt, resumes nothing; bounded transcript windows without following symlinks; titles bounded, escaped, and kept in memory only; one tool failing neither hides the other nor leaves a session shown as running | `Sources/ProjectControlCore/Sessions/AgentSessionLister.swift` (`refresh`); `Sources/ProjectControlCore/Sessions/ClaudeSessionListing.swift` (`ClaudeTranscriptIndex`); `Sources/ProjectControlCore/Sessions/CodexSessionListing.swift` |
| Opening a session in its own tool | Only on a click: a `codex://` link from a validated thread ID, or a Terminal command from a UUID or a plain background ID, in an existing folder, each value quoted | `Sources/ProjectControlApp/SessionOpener.swift` (`forSession`); `Sources/ProjectControlApp/WorkspaceModel.swift` (`claudeResumeCommand`, `claudeAttachCommand`) |
| Live sessions: Claude Code | One process per session over streaming JSON; permission questions on standard input and output; a permission mode always named; project settings, hooks, and servers off in a folder nobody vouched for; environment overrides and any other account than the plan stop it before the first prompt; the ID of a session, and of the message a copy ends at, must be a UUID before it becomes an argument; a copy never takes full access over | `Sources/ProjectControlCore/Live/ClaudeSessionConnection.swift` (`arguments`, `environment`, `otherAccount`); `Sources/ProjectControlCore/Live/ClaudeTranscript.swift` (`cut`); `Sources/ProjectControlApp/CommandCenter.swift` (`copied`) |
| Live sessions: Codex | One app-server for all threads; read-only sandbox for "Plan first" and "Ask first", workspace-write without network for "Edit files" and "Auto"; the project's configuration off in a folder nobody vouched for; events reach only the session of their thread, and a helper agent's request the session it works for | `Sources/ProjectControlCore/Live/CodexHub.swift`; `Sources/ProjectControlCore/Live/CodexSessionConnection.swift`; `Sources/ProjectControlCore/Live/PermissionLevel.swift` |
| Requests of live sessions | Built from the complete request; hidden characters written out; paths outside the folder and steps outside the sandbox named; a lasting permission is offered only when it can be put in words; a request that names nothing says so; an unknown one is never allowed | `Sources/ProjectControlCore/Live/ClaudeRequests.swift`; `Sources/ProjectControlCore/Live/CodexRequests.swift`; `Sources/ProjectControlCore/Live/SessionRequest.swift`; `Sources/ProjectControlApp/RequestCards.swift` |
| Folder trust | Asked once per folder before anything starts there; what either tool already recorded counts; the home folder, `/Users`, and the disk do not cover what is in them; kept in the encrypted checkpoint and shown in Settings | `Sources/ProjectControlCore/Live/FolderTrust.swift`; `Sources/ProjectControlApp/CommandCenter.swift` (`trust`, `decideTrust`) |
| Signing in | Done by the installed tool (`claude auth login`; `account/login/start` on the app's own Codex service), which also keeps the result; the page opens in the owner's browser, only after a click, and what the app opens is `https` on a fixed list of the makers' hosts, without a user part or another port; a pasted code must be plain characters of bounded length; nothing of it is stored or logged; a Console account is not accepted | `Sources/ProjectControlCore/Live/ToolSignIn.swift` (`SignInAddress`, `ClaudeSignIn`, `CodexSignIn`); `Sources/ProjectControlApp/SignIn.swift`; `Sources/ProjectControlApp/CommandCenter.swift` (`openSignIn`, `finishSignIn`) |
| Moving a session here | Reads the list again, then ends one process with SIGTERM: the one that list names for this Claude Code session, not a background session, not a child of the app | `Sources/ProjectControlApp/SessionCenter.swift` (`moveHere`) |
| Text on its way into a prompt | Pasted text, file names, commands, planned tasks, and hand-overs have characters that do not show written out; the owner sees the text before it is sent | `Sources/ProjectControlApp/PromptEditor.swift` (`pasted`); `Sources/ProjectControlApp/Composer.swift` (`mention`); `Sources/ProjectControlApp/DisplayExtensions.swift` |
| Own shell | Only the key `!`, pressed by the owner in an empty line, turns what is written into a command; pasted, restored, suggested, and handed-over text never does. The command is an argument of a fixed script in the owner's login shell, without a sandbox, a terminal, or input, in a process group of its own that everything it starts stays in; once begun it never starts a second time, and it never runs in another folder than the one shown; output is bounded and plain; nothing of it is stored | `Sources/ProjectControlCore/Live/OwnerShell.swift` (`ShellCommand`, `ShellOutput`, `ShellCompletion.quoted`); `Sources/ProjectControlApp/LiveSession.swift` (`Draft.beginShell`); `Sources/ProjectControlApp/OwnerShell.swift` |
| Command line | The app's own commands act on this window and on the owner's plan; none runs a program of a project. Projects are named by unique tags and said with their folder before a prompt goes there, never with full access. Instruction files open only in an editor | `Sources/ProjectControlApp/AppCommands.swift` (`InstructionFile.open`); `Sources/ProjectControlApp/ProjectTags.swift`; `Sources/ProjectControlApp/PortfolioModel.swift` (`dispatch`) |
| Commands to all projects | One command of the owner, one question to the Manager, one session for each project it chose. Its answer can point only at names made up for that question; anything else in it is dropped. The plan is shown before anything begins, unless the owner switched that off; then the Manager gets no commit or file name of a folder nobody trusts. Never full access, at most the chosen rounds, two retries after a failure, never two sessions in one folder, nothing by itself after a restart | `Sources/ProjectControlCore/Fleet/FleetBrief.swift`; `Sources/ProjectControlCore/Fleet/FleetPlan.swift` (`init(_:command:brief:)`); `Sources/ProjectControlCore/Fleet/Mission.swift` (`ended`, `returned`, `interrupted`); `Sources/ProjectControlApp/FleetCenter.swift` (`brief`, `step`) |
| Sessions in the cloud | Off until the owner read, for each tool, what leaves this Mac; then chosen for one prompt or one plan, never remembered, and forgotten by a restore. Only the tools' own commands start and answer them, with the prompt as one argument or on standard input, and an ID only in the tool's own form. No repository is sent from this Mac without a permission of its own. A start or a message that perhaps arrived is not repeated. Keys for an API and other clouds in the environment are kept from Claude Code there, so that the owner's plan pays | `Sources/ProjectControlCore/Cloud/ClaudeCloud.swift`; `Sources/ProjectControlCore/Cloud/CodexCloud.swift`; `Sources/ProjectControlCore/Cloud/CloudSession.swift` (`CloudState`); `Sources/ProjectControlApp/CloudCenter.swift` (`start`, `check`, `deliver`); `Sources/ProjectControlApp/FleetCloud.swift` |
| Git for the cloud | The owner's Git with their settings and sign-in, only in a folder they trust, for a repository whose `origin` is on github.com. It fetches named branches, without hooks, without `ext::`, without a question for a password, and with a deadline. A click creates or opens a branch, or moves it forward; uncommitted work, a merge in progress, and the owner's own commits stop that | `Sources/ProjectControlCore/Cloud/CloudGit.swift` (`quiet`, `news`, `bringHome`, `isBranch`); `Sources/ProjectControlCore/Cloud/CloudPlace.swift` |
| Manager runtime | No tools, servers, hooks, or project settings, and a read-only sandbox in Codex; requests of its own thread are refused, those of other threads left to their own app | `Sources/ProjectControlCore/Runtime/ClaudeAgentRuntime.swift` (`claudePlanningArguments`); `Sources/ProjectControlCore/Runtime/CodexAgentRuntime.swift` (`startCodex`, `refuse`) |
| Manager context | Scoped to the conversation's project and shown to the owner before sending; proposals are validated and applied only as selected | `Sources/ProjectControlCore/Planning/ManagerProposalService.swift:88` (`scoped`); `Sources/ProjectControlCore/Planning/ProjectPlanRepository.swift:46` |
| Token companion, in builds with it | App-owned child, private 0700 state directory, loopback only, per-launch 256-bit bearer token passed on stdin, metrics-only endpoints | `Sources/ProjectControlCore/Tokens/TokenCompanionService.swift:49`; `Sources/ProjectControlCore/Tokens/TokenUsageProvider.swift:41` |
| What is stored about sessions | Choices, unsent text, and decisions in the encrypted checkpoint; on a project only that a session worked and how that ended, under a hashed ID. The Manager's conversations are stored, capped and checkpointed at most once per second while streaming | `Sources/ProjectControlCore/Application/CommandState.swift`; `Sources/ProjectControlCore/Runtime/SessionRunObservation.swift`; `Sources/ProjectControlCore/Runtime/RuntimeModels.swift` (`applyHistoryLimits`) |
| Release path | Builds both architectures, bundles/signs the MCP helper before the app, requires a clean/version-matched tree, waits for actual Apple acceptance, staples, verifies, and records hashes/receipt | `Scripts/build-app.sh:192` (verification); `Scripts/package-release.sh`; `Scripts/verify-release.sh` |
| Support diagnostics | Creates a new permission-restricted directory and emits only an allowlisted plist of public host/build fields, executable hashes, and boolean verification results | `Scripts/collect-support-diagnostics.sh` |

### Effective resources and privileged workflows

| Deployment or workflow | Resource or capability | Configuration and precedence | Safe effective value or location | Readers, writers, or recipients | Enforcing control | Evidence or unknowns |
|---|---|---|---|---|---|---|
| Normal app | Approved filesystem roots | User file importer, then encrypted checkpoint | Exact standardized selected paths | App reads; user selects | Scanner and Git boundary checks | Roots persist as paths; Developer ID build is intentionally not App Sandbox-enabled |
| Normal app | SQLite database with clear structural columns and encrypted sensitive fields | Fixed user Application Support path; smoke-only CLI override is constrained to temporary storage | `~/Library/Application Support/ProjectControl/project-control.sqlite` | App reads/writes; filesystem readers can observe schema, IDs, timestamps, revisions/fingerprints, enum states, and counts | 0600 mode, value-specific AES-GCM context, key sentinel, atomic GRDB transactions | `Sources/ProjectControlApp/PortfolioModel.swift:1089-1147`; `Sources/ProjectControlCore/Persistence/ProjectControlStore.swift:64-102`, `:1198-1455` |
| Normal app | Encryption key | Default Keychain service/account; smoke-only service prefix | Device-only, non-synchronizing generic password | App via Security framework | Keychain ACL plus exact 32-byte validation and sentinel | Same-user malware may gain comparable authority; FileVault/host posture is outside app enforcement |
| Agent access | Redacted snapshot | Fixed Application Support subdirectory | `~/Library/Application Support/Project Control/Agent Access/agent-snapshot.v1.json` | App writes; same-user MCP reads | Closed-vocabulary reprojection on write/load (including legacy v1), keyed opaque UUIDs, 0700 directory, 0600 file, and no-symlink/size/schema checks | Snapshot IDs are stable for a publisher/helper lifetime and intentionally change when its private namespace changes; raw labels/actions/messages/summaries/references are never an agent identity surface |
| MCP | Local tool authority | Bundled executable, stdio transport | Four fixed read-only methods | Launching local client | Protocol lifecycle, byte/argument/page limits | No network listener or client authentication; process launch and local file ACL are the boundary |
| Backup/restore | Database copy with protected value fields but clear structural metadata | User-selected new destination, current Keychain key | User-selected regular file and staged restore | User/app; any file reader sees clear SQLite metadata | No overwrite, full integrity validation, predecessor archive | Backup does not escrow key; restore portability depends on authorized Keychain migration |
| Portable recovery | Same database copy plus wrapped application key | User-selected new `.pcrk` destination and separately displayed 43-character code | Kit and code must be stored in separate security domains | User/app; any kit reader sees clear SQLite metadata; clipboard only on explicit code copy | 256-bit generated code, HKDF-SHA256 domain separation, AES-256-GCM key wrap, canonical/bounded input, database digest and staged store validation | Possession of both artifacts recovers protected values; clipboard/co-storage and database/key activation are security-critical operational boundaries |
| Provider import | Explicit export bytes | User-selected file and adapter defaults | Maximum 25 MiB, depth 64, records 10,000 by default | App parser | Regular/no-symlink checks, caps, sanitized warnings | Provider authorship is not cryptographically proven; claims remain non-owner evidence |
| Agent loop import | Receipt trust root | User-confirmed key registry; revocation overrides prior confirmation | 32-byte Ed25519 public key by bounded key ID | App verifier | Exact signature/project/revision binding and protected-gate filtering | Issuance, the fingerprint-confirmation ceremony, overlap rotation, and compromise response are specified in `Docs/AGENT_LOOP_KEYS.md`; the signer implementation and a live rotation run are external |
| Session list | Titles, folders, branches, states, and IDs of every Codex and Claude Code session on this Mac | Separate opt-in, off by default and after a restore | Memory of the app; the owner's choices (IDs, folders, times) in the encrypted checkpoint | App; with notifications on, macOS Notification Center receives project name and title; Codex asks OpenAI for plan use | Owner switch, fixed arguments, bounded reads, no titles in storage, logs, MCP, or diagnostics | Covers sessions outside the approved folders by design; Claude Code's transcript format is internal to Anthropic and may change |
| Live sessions | Codex and Claude Code working in a folder | Off by default; owner switch, then trust per folder, then each prompt. How freely a session works: the owner's choice beside the prompt, else the last one for that tool, never full access | The folder the owner chose; for Claude Code the owner's settings and, where trusted, the project's | The installed tool with the owner's account; its provider; servers its configuration names | Trust question, permission levels of the tools, requests answered in the app, Codex sandbox without network, full access only while allowed in Settings | No OS sandbox for Claude Code; the owner's own allow rules, and a trusted project's, run without a question; `CLAUDE.md`, `AGENTS.md`, and skills always apply (accepted, documented in `Docs/PERSONAL_WORKSPACE.md`); behavior with real accounts is checked by the opt-in `LiveToolTests` |
| Commands to all projects | Sessions in many folders at the same time, and the prompts that let them go on | One command, then the owner's start of the plan, or a switch that lets plans start at once. How freely they work: the owner's choice for such commands, at first Auto | The main folder of each chosen project | As for live sessions, times the number of projects; the question to the Manager tells its provider the names, tags, commits, file names, goals, tasks, and session titles of all projects that are not hidden | Plan with every prompt shown, folders of which nobody said that they trust them named in one question, no full access, rounds, limits of this Mac and of the plans | With Auto a second model decides on risky steps, and nobody watches a hundred sessions (accepted, documented in `Docs/PERSONAL_WORKSPACE.md`). How sessions keep to the rule about pushing and publishing is up to their models |
| Sessions in the cloud | Work on the makers' computers, on the project's repository on GitHub | Permission for each tool after reading what leaves this Mac, then the choice for each prompt or plan. A second permission lets Claude Code send a repository from this Mac | A branch of its own for each session | Anthropic or OpenAI get the prompt and read the repository on GitHub; everyone who may read the repository can read what the session writes; the owner's plan pays | Never the default, never remembered, off after a restore; nothing is merged or run by bringing a branch home; rounds of a command are counted here | What a session may do there without asking follows the rules of that cloud, and nobody here sees each step (accepted). It goes on when it is removed from the list. No real cloud has been tried yet |
| Own shell | A command of the owner, with their start files and environment | The key `!` in an empty line, then Return, for each command; the line is there only while work in sessions is on | The folder of the session or project, or where `cd` led | The owner's account, without a sandbox; the provider gets the command and its output with the next prompt unless it is left out | Typed by the owner only; the line names the folder; stopping and quitting end the whole process group | The same reach as Terminal, by design (accepted). A service that makes itself independent keeps running |
| Moving a session | End a Claude Code process of the owner | A click on "Move it here" | The process the current session list names | One process of the same user | List read again, same process ID, not a background session, not the app's own child; recorded in the decisions | Between the check and the signal the system could in theory reuse the ID; the window is milliseconds |
| Manager | Planning context | Conversation's project, or explicit Portfolio | That project's plan, tasks, milestones, up to 20 evidence summaries, usage totals | Provider service through the installed tool | Scoping and an exact-context preview before sending | Portfolio conversations send every project by design |
| Token monitoring, in builds with the companion | Transcript metadata cache and loopback API | Separate opt-in; app-owned child | `~/Library/Application Support/ProjectControl/TokenUsage` (0700 directory, owner-only files) and `127.0.0.1:<dynamic port>` | App via per-launch bearer token | Token on stdin (never argv/disk), Host/Origin checks, metrics-only endpoints | The cache keeps raw workspace paths and session IDs inside the private directory; hashing them requires a change to the companion's storage |
| Release CI | Signing/notary credentials | Protected `release` environment secrets imported into an ephemeral Keychain | Runner temp directory and temporary Keychain | `security`, `codesign`, `notarytool` only | Environment approval, action SHA pins, cleanup trap, clean tag/version checks | Repository cannot prove environment reviewer policy or secret provenance; verify in hosting configuration |
| Release artifact | Distributed app/helper | Release tag and Info.plist version | Universal notarized zip plus SHA256SUMS and receipts | Users/support | Developer ID, hardened runtime, Apple ticket, Gatekeeper, fresh-runner smoke | Apple availability, credential validity, and actual independent review are external gates |
| Support collection | Redacted diagnostic plist | New absolute 0700 output directory; optional candidate app path | One 0600 `project-control-support.plist` | User reviews and chooses recipient | Fixed allowlist; no logs/database/Keychain/private paths/signing identity | Same-user OS/tool output and the chosen sharing channel remain outside the script's control |

## 2. Threat model, trust boundaries, and assumptions

### Protected assets and objectives

- Confidentiality of approved paths, repository metadata, project labels,
  provider/session identifiers, evidence summaries, backups, recovery kits and
  codes, and local state.
- Confidentiality and controlled portability of the database key, and
  non-exportability of release private credentials.
- Integrity and provenance of append-only observations, evidence, source-scan
  receipts, identity aliases, trust keys, projections, and release receipts.
- Exact repository revision/dirty-fingerprint binding for evidence, agent loop
  receipts, suggestions, and handoffs.
- Authority separation: provider/agent claims cannot clear owner, security,
  external, or release gates; MCP and handoff generation cannot mutate or
  dispatch.
- Availability under malicious but bounded repository, JSON, receipt, MCP, and
  archive inputs.
- Truthful release status: a missing or failed test, signature, Apple response,
  fresh-host run, or independent review remains no-go.

### Actors and realistic capabilities

- A local owner can select roots/files, confirm identity/trust decisions,
  restore backups/recovery kits, handle recovery codes, and copy/open a reviewed
  handoff. Owner authorization is not transferred to an imported claim.
- A malicious repository author controls names, repository contents, Git-local
  configuration, worktree metadata, refs, status output, and paths below an
  approved root, but not arbitrary paths outside the root or the owner account.
- A malicious export/receipt/recovery-artifact author controls structured bytes,
  timestamps, identifiers, claims, and volume within the selected file. A
  recovery artifact still lacks the separate code; a receipt lacks a confirmed
  signing key and protected-gate authority unless separately granted.
- An MCP client controls bounded stdin requests and receives the redacted
  snapshot, but has no database key or write method from this interface.
- A local same-user process may read files permitted to that user and attempt to
  invoke the helper, replace paths, or consume resources. Project Control does
  not claim isolation from arbitrary same-user code execution.
- A release attacker may influence a dependency, action, branch/tag, artifact,
  or unprotected workflow input, but is assumed not to possess protected
  Developer ID/notary secrets or environment approval initially.
- A filesystem thief without the logged-in Keychain session may copy the
  database, backup, or recovery kit. A copied kit deliberately carries a wrapped
  key, so its confidentiality depends on the separately stored 256-bit code.
  Host compromise, clipboard history, unlocked Keychain access, physical
  capture, and FileVault posture affect those assumptions.

### Assumptions and open questions

- Runtime is a supported macOS host with `/usr/bin/sandbox-exec`, Xcode-selected
  Git, Keychain, and normal per-user filesystem protections.
- The owner understands the exact path/identity/key being confirmed. Production
  UX and audit evidence must show that ceremony unambiguously.
- Recovery-kit creation always uses the secure random generator and the owner
  stores the emitted code separately from the kit. Manual clean-account review
  must cover clipboard handling, wrong/corrupt input, Keychain failure, crash or
  power loss around activation, and preservation of the predecessor.
- Real Codex/Claude exports must be validated against provider-issued fixtures;
  the repository contract alone does not establish native compatibility or
  source authenticity.
- Issuance and rotation of production signing keys, compromise response, and public
  key delivery follow [Signing keys of an agent loop](AGENT_LOOP_KEYS.md): one
  Keychain-held, device-only key per install; explicit owner trust after a
  fingerprint comparison; rotation with an overlap period; and immediate, sticky
  revocation on compromise. Project Control's verifier side is implemented and
  tested; the signer and a live rotation run remain external.
- The empty entitlement file deliberately grants no extra capability, but the
  app is not sandboxed. Independent review must assess whether the Git sandbox
  and input controls sufficiently constrain realistic malicious-root attacks.
- GitHub `release` environment protection, secret scope, certificate provenance,
  and action availability must be inspected in the repository host. YAML cannot
  prove those controls are enabled.
- Privacy manifest accuracy and accessibility/security conclusions require
  independent human review against the final binary and privacy report.
- The installed Codex and Claude Code, their provider services, and the owner's
  own provider configuration are trusted to honor the documented flags, permission
  modes, and per-thread settings. The repository verifies what it sends and how it
  reads the answers against a stand-in; two opt-in tests check a permission given, one
  refused, a stop, and trust with the real tools. Their live behavior is an owner
  acceptance gate.
- A repository the owner works on is untrusted content, also when its folder is trusted:
  its instructions (`AGENTS.md`, `CLAUDE.md`, skills), its files, and the pages a session
  reads can attempt prompt injection. Every action the tool does not already allow reaches
  the owner as a request; the owner's answer is the control, and in Codex the sandbox.
- Trusting a folder means what it means in the tools: its settings, hooks, and servers may
  run programs, now and after the next pull.

## 3. Attack surface, mitigations, and attacker stories

These are review hypotheses, not validated vulnerabilities.

| Priority | Scenario and capability gain | Prerequisites | Impact | Existing controls | Mitigation or verification | Evidence |
|---|---|---|---|---|---|---|
| P1 | Malicious Git filter, hook, helper, prompt, lazy fetch, or configuration include causes code execution/network/write during a read-only scan | User approves attacker repository | Same-user code execution, data access, repository mutation | Fixed executable/argv, no shell, filters cleared, hooks/global/system config/prompts/lazy fetch/locks disabled, deny-write sandbox, include/path validation, timeout/output caps | Maintain adversarial integration tests for every Git configuration/worktree path; independently review sandbox profile on each supported OS | `Sources/ProjectControlCore/Discovery/GitClient.swift:620-655`, `:675-779` |
| P1 | `.git` indirection, symlink, common-dir, worktree, or include escapes the approved root | Crafted repository layout under approved root | Read metadata or files outside consent boundary | Root/child symlink rejection, canonical containment, Git-directory/common-directory/worktree validation, config limits | Retain path-race and linked-worktree fixtures on case-sensitive and case-insensitive filesystems | `Sources/ProjectControlCore/Discovery/RepositoryScanner.swift:75-92`, `:144-190`; `Sources/ProjectControlCore/Discovery/GitClient.swift:37-60`, `:78-114` |
| P1 | Forged/replayed/stale agent loop receipt promotes trusted state or clears a protected gate | Attacker supplies receipt; trust or replay control fails | Portfolio integrity and unsafe release/owner decision | Confirmed non-revoked Ed25519 key, exact signed bytes/project/revision/fingerprint, sticky ledger, protected gate rejection, release-ready downgrade | Follow `Docs/AGENT_LOOP_KEYS.md`; rotation overlap, sticky revocation, and fingerprint format are unit-tested; evidence a live signer rotation; retain duplicate/revocation fixtures | `Sources/ProjectControlCore/AgentLoop/AgentLoopReceiptVerification.swift:273-338`, `:340-424`; `Sources/ProjectControlCore/Application/AgentLoopIngestionPlanner.swift:137-169` |
| P1 | Compromised release workflow signs/notarizes a different revision or leaks credentials | Tag/workflow/action/runner/environment control is weakened | Supply-chain compromise under trusted identity | Clean-tree/version/tag checks, SHA-pinned actions, ephemeral Keychain, Developer ID and Apple verification, artifact hashes, separate fresh-runner jobs | Enforce protected tags/environment reviewers, least-privilege secrets, certificate rotation, provenance review, and independent archive comparison | `.github/workflows/release.yml:19-106`; `Scripts/package-release.sh:11-40`, `:65-126` |
| P1 | Forged, malformed, or partially activated recovery kit installs attacker-chosen state/key, strands the valid predecessor, or leaves the active database and Keychain key mismatched | Owner selects attacker artifact and supplies a code; authentication, store validation, activation, or rollback control fails | Trusted-state forgery, confidentiality loss, or permanent local data loss | 256-bit code, authenticated canonical metadata/key wrap, full digest, strict byte/file bounds, private no-overwrite staging, SQLite/application-state validation, predecessor archive, explicit Keychain replacement | Independently review the format and activation state machine; retain wrong-code/tamper/symlink/limit tests and add candidate-binary fault-injection for every move, reopen, Keychain, crash, and rollback point | `Sources/ProjectControlCore/Recovery/RecoveryKit.swift:204-449`, `:814-986`; `Sources/ProjectControlApp/PortfolioModel.swift:288-404` |
| P2 | Crafted JSON causes memory/CPU exhaustion, collision confusion, transcript retention, or false fresh/complete coverage | User selects malicious export | Local denial of service, privacy leak, corrupted truth | Regular-file/no-symlink check, pre/post byte cap, nesting and record/evidence/string/warning limits, digest/dedup, fixed warnings, transcript exclusion, failure/partial states | Fuzz exact DTO schemas and retain peak-memory/time receipts at every supported maximum | `Sources/ProjectControlCore/Adapters/BoundedExportArtifactReader.swift:34-139`; `Sources/ProjectControlCore/Adapters/ExplicitExportContract.swift:94-123`, `:198-229` |
| P2 | Ciphertext/metadata row swapping, wrong key, or partial restore is accepted | Attacker can modify/copy local files but lacks current key | Silent portfolio forgery or destructive restore | AES-GCM authenticated contexts, key sentinel, append-only integrity traversal, SQLite integrity/foreign-key checks, staged restore, predecessor archive | Per-row authentication does not detect deleting whole append-only rows or putting back an older checkpoint encrypted under the same key (2026-12-14 review, open); a MAC'd head record per commit plus a generation counter outside the file is the recommended fix. Schema objects other than those the migrations create are refused before migration. Continue tamper matrices across every table/migration; test power-loss points and sidecars | `Sources/ProjectControlCore/Persistence/SensitiveValueCipher.swift:25-70`; `Sources/ProjectControlCore/Persistence/ProjectControlStore.swift:400-487` |
| P2 | MCP discloses paths/native IDs/transcripts or accepts a write/oversized request | Local client can launch helper/read stdout | Confidentiality loss, unintended authority, denial of service | Shared allowlist policy at publication and MCP use, fixed project/action/attention/evidence/source text, process-keyed opaque IDs, fail-closed categorical validation, nil native reference, fixed four tools, 1 MiB input and bounded pages, no network listener | Treat any new snapshot field/tool as security-sensitive; test builder inputs, crafted on-disk snapshots, custom providers, every MCP tool, unknown categorical values, later pages, and tied timestamps | `Sources/ProjectControlCore/Integration/AgentSnapshotPrivacyPolicy.swift`; `Tests/ProjectControlCoreTests/AgentSnapshotBuilderTests.swift`; `Tests/ProjectControlCoreTests/SnapshotStoreTests.swift`; `Tests/ProjectControlCoreTests/ReadOnlyMCPServerTests.swift` |
| P2 | Identity collision or path move silently merges two projects | Attacker or normal rename creates matching weak fingerprint | Facts/evidence attributed to wrong project | Strong match ordering, fingerprint proposals only, explicit reversible confirmation, conflict visibility | Test ambiguous common-dir/fingerprint/path normalization and preserve append-only confirmation/revocation audit | `Sources/ProjectControlCore/Discovery/IdentityRegistry.swift:300-415` |
| P2 | A handoff embeds stale/path/native reference content or triggers an external action without informed consent | Malicious source text enters current projection | Privacy loss or unsafe continuation | Requires current complete exact evidence, redacts text and opaque IDs, excludes references, byte/item caps, builder performs no action | Verify UI confirmation binds exact target/payload and copy/open readback; independently review provider launch behavior | `Sources/ProjectControlCore/Continuity/HandoffPackageBuilder.swift:140-170`, `:173-235`, `:299-329` |
| P2 | Recovery code is copied from the clipboard or stored beside its kit | Same-user clipboard observer, synchronized clipboard/history, or storage compromise sees both artifacts | Recovery of the database key and protected portfolio state | Code is generated at 256 bits, omitted from the kit/database, shown only for the creation flow, and accompanied by separation/clipboard warnings | Clean-machine privacy review must inspect presentation/dismissal and clipboard behavior; operators must use separate reviewed storage channels and clear clipboard/history | `Sources/ProjectControlApp/SourcesView.swift` (`RecoveryCodeSheet`); `Docs/SUPPORT_RECOVERY_AND_EXPORT.md` |
| P3 | Backup copied to an unintended destination or key is lost | Owner selects unsafe destination or deletes Keychain item | Ciphertext exposure or permanent data loss | Encrypted backup, no overwrite, 0600 store, restore authentication, fail-closed missing key; optional recovery kit only if created in advance | Make key dependency and recovery-kit distinction prominent, test recovery UX, document secure destination/Keychain migration; do not call a regular backup key escrow | `Sources/ProjectControlCore/Persistence/ApplicationEncryptionKey.swift:221-265`; `Sources/ProjectControlCore/Persistence/ProjectControlStore.swift:400-487` |
| P3 | Support collection leaks private portfolio or signing material, or a boolean check is presented as release proof | Operator runs or shares diagnostics without reviewing schema/recipient | Bounded privacy disclosure or false confidence | Fixed plist allowlist, new 0700 directory, 0600 file, hashes/public versions/booleans only, and docs prohibit sensitive attachments | Regression-test exact keys and values; review the file and sharing channel; never treat diagnostics as notarization/signature evidence | `Scripts/collect-support-diagnostics.sh:8-85`; `Docs/SUPPORT_RECOVERY_AND_EXPORT.md` |
| P1 | A repository's instructions, files, settings, or hooks make a session execute or send something without the owner's informed consent (live sessions) | Owner works in an attacker-controlled folder | Same-user code execution, data loss, or disclosure | Opt-in switch; trust question before anything of the project can run, with project settings, hooks, and servers off until then; a request for every action the tool does not already allow; Codex sandbox without network | Accepted residual risk: no OS sandbox for Claude Code, the owner's own allow rules and a trusted project's apply, instructions always load, and "Auto" leaves decisions to a second model. `LiveToolTests` check with the real tools that an untrusted project's allow rules and hook do not count | `Sources/ProjectControlCore/Live/ClaudeSessionConnection.swift` (`arguments`); `Sources/ProjectControlCore/Live/CodexSessionConnection.swift`; `Tests/ProjectControlCoreTests/LiveToolTests.swift`; `Docs/PERSONAL_WORKSPACE.md` |
| P1 | A request looks harmless and does something else: hidden or reversing characters, a long command cut short, a path outside the folder, a misleading description (live sessions) | Prompt injection, or a hostile server | An action the owner never meant to allow | Complete command, change, and request available; hidden characters written out, with a notice; warnings for paths outside the folder and steps outside the sandbox; the tool's own description marked as its words; Command-Y off where care is needed; an allowed action keeps the input that was shown | Keep `LiveSessionReaderTests` and `ApprovalDisplayTests`; review every new kind of request before it gets a card | `Sources/ProjectControlCore/Live/SessionRequest.swift`; `Tests/ProjectControlCoreTests/LiveSessionReaderTests.swift`; `Tests/ProjectControlCoreTests/ApprovalDisplayTests.swift` |
| P2 | An answer reaches the wrong request or session, or a request is allowed by nobody (live sessions) | Several sessions and helper agents ask at once; a tool withdraws a request | Unapproved action under the owner's account | Answers bound to the tool's request ID over its own input; Codex events routed by thread; a withdrawn request leaves the page; unknown requests refused | Keep the tests with two sessions on one Codex service and with a helper agent's request | `Sources/ProjectControlCore/Live/CodexHub.swift`; `Tests/ProjectControlCoreTests/LiveSessionConnectionTests.swift` |
| P2 | Text the owner did not type carries instructions they cannot see into a prompt (live sessions) | A copied web page, a repository's file names, an answer handed to the other tool, a task the Manager wrote | The tool follows instructions the owner never saw | Characters that do not show are written out before the text stands in the field; tasks and hand-overs are typed in and wait for the owner to send them | What is visible can still persuade; keep the tests for pasted text, file names, and hand-overs | `Sources/ProjectControlApp/PromptEditor.swift` (`pasted`); `Tests/ProjectControlAppTests/ComposerTests.swift`; `Tests/ProjectControlAppTests/CommandCenterTests.swift` |
| P2 | A session works more freely than the owner meant (live sessions) | A remembered choice, an approved plan, a restored backup | Changes or commands without a question | Full access only while allowed in Settings, never remembered for a new session, never offered with a plan, and withdrawn from running sessions when switched off; the chosen level stands beside every prompt; a lasting permission says what it covers | Keep `fullAccess` and `restoredStateIsPrepared`. A lasting permission is stored by the tool and removed there | `Sources/ProjectControlCore/Application/CommandState.swift` (`startSettings`); `Tests/ProjectControlAppTests/CommandCenterTests.swift` |
| P2 | Words in one project steer what happens in the others (commands to all projects) | A commit subject, tag, file name, or session title that reads as an instruction to the Manager | Sessions start in projects the owner did not mean, or are told something else | The Manager has no tools and is told that facts are data; its answer names only what it was told about; the owner sees each project and each prompt before the start; where plans start at once, commits and file names of folders nobody trusts are left out; what it writes stands below the owner's own words, with hidden characters written out | A tag, a branch, or a session title still goes along from such a folder. Keep the tests for a wrong answer and for what is left out | `Sources/ProjectControlCore/Fleet/FleetPlan.swift`; `Tests/ProjectControlCoreTests/FleetPlanTests.swift`; `Tests/ProjectControlAppTests/FleetTests.swift` (`atOnce`) |
| P2 | Many sessions go on without end, and use up the plan or the Mac (commands to all projects) | A session that always says "go on", a failing tool, a hundred projects at once | Unexpected use of the plan, a Mac that cannot be used | Rounds are counted; two idle turns or two failures end it; a plan's limit makes all wait; nothing begins while memory, processors, or heat say no; pause and stop for all; nothing goes on after a restart by itself; only the owner's plan is billed, never an API account | How much one round uses is up to the model. The rules are tested as values, and with stand-ins that hang, fail, and reach a limit | `Sources/ProjectControlCore/Fleet/Mission.swift`; `Sources/ProjectControlCore/Fleet/MacRoom.swift`; `Tests/ProjectControlCoreTests/FleetPlanTests.swift` |
| P2 | "Move it here" ends a program that is not the session (moving a session) | The process ended and its ID was given to another program | Loss of unsaved work in that program | List read again right before; same process ID required; background sessions and the app's own children refused; SIGTERM, never SIGKILL | Keep the test that moves a session and refuses the others | `Sources/ProjectControlApp/SessionCenter.swift` (`moveHere`); `Tests/ProjectControlAppTests/CommandCenterTests.swift` |
| P1 | Code or a prompt goes to a cloud where the owner did not want it (cloud) | A choice that stayed from last time, a restored backup, a command to many projects that says "in the cloud", an update of a tool that sends more | Disclosure of a repository or a prompt to a maker | A window that says what leaves this Mac before the first session of each tool; the choice falls back to this Mac after each prompt; the plan names where each project runs, and is shown first when only the command's words ask for the cloud; sending a repository from this Mac is off, with Claude Code's own switch for it; the permission is looked at right before each prompt, answer, round and repetition, so that taking it back holds at once; a restore forgets all of it | Whether Claude Code keeps to that switch in the real cloud is not proven yet. Check it after updates; `CloudToolOfflineTests` see only the way to the sign-in | `Sources/ProjectControlApp/CloudDesk.swift`; `Sources/ProjectControlCore/Persistence/DurableApplicationState.swift` (`preparedForRestore`); `Sources/ProjectControlApp/CloudCenter.swift` (`refusal`); `Tests/ProjectControlAppTests/CloudCenterTests.swift` (`withdrawn`); `Tests/ProjectControlAppTests/FleetCloudTests.swift` (`consent`, `withdrawn`) |
| P2 | Somebody else who may push speaks for a session (cloud) | A commit on the session's branch with a crafted message, or a branch with its ID in the name | The owner takes it for the session's words: a wrong "done", a question that asks for a secret, one more round | Only the session's own branch counts; its words are shown as text with hidden characters written out, and of links only those to web pages work, on a click; they can lead to "Go on" at most, for the chosen rounds; nothing is merged, and a page that opens has a fixed address | Whoever may push to the repository can change its code anyway (accepted). The owner reads a branch before merging it | `Sources/ProjectControlCore/Cloud/CloudGit.swift` (`branch`, `commits`); `Tests/ProjectControlCoreTests/CloudGitTests.swift` |
| P2 | Bringing a branch home loses the owner's work, or runs something (cloud) | Uncommitted changes, commits of their own on a branch of the same name, a merge in progress, a hook or a filter in the repository | Lost work, same-user code execution | Uncommitted work and own commits stop it, and only the branch is made; a branch moves only forward; hooks are off, and Git runs only in folders the owner trusts | The project's own filters run when its files are opened, as they do for the owner's Git (accepted, for trusted folders only) | `Sources/ProjectControlCore/Cloud/CloudGit.swift` (`bringHome`, `hindrance`); `Tests/ProjectControlCoreTests/CloudGitTests.swift` |
| P2 | Sessions go on unseen and use up the plan (cloud) | The app is closed, a session is removed from the list, a stop does not arrive | Unexpected use of the plan | No new round without the app and without the owner after a restart; rounds are counted; "Stop all" ends Codex and tells Claude Code to stop; the page says where a session can be stopped, and that removing it from the list ends nothing | Claude Code offers no way to stop one from another program (accepted, and said in the app) | `Sources/ProjectControlApp/FleetCloud.swift` (`end`, `catchUp`); `Sources/ProjectControlApp/CloudCenter.swift` (`stop`) |
| P3 | Another program of the same account reads a prompt (cloud) | The prompt stands in the arguments of `claude --cloud` for some seconds | Disclosure of the prompt on this Mac | None for the first prompt of a session of Claude Code, which takes it in no other way. Later messages to it, and everything for Codex, go over standard input | Accepted, and said in `Docs/CLOUD_SESSIONS.md` | `Sources/ProjectControlCore/Cloud/ClaudeCloud.swift` |
| P1 | Something other than the owner runs a command (own shell) | A copied text begins with `!`, a restored draft, an earlier prompt, a suggestion, a file with a crafted name | Same-user code execution | Only the pressed key in an empty line makes a command; every text put there by anything else is one for the tool; a command being written is not kept over a restart; it is passed as an argument, never as part of the script; completed names are quoted, with hidden characters written out | A harmful command that the owner pastes after the key runs, as in a terminal (accepted). Keep the test "Only the owner's key makes a command of what is written" | `Sources/ProjectControlApp/LiveSession.swift` (`Draft`); `Sources/ProjectControlApp/PromptEditor.swift` (`keyDown`); `Tests/ProjectControlAppTests/ShellTests.swift`; `Tests/ProjectControlCoreTests/OwnerShellTests.swift` |
| P2 | What a command printed is taken for something else (own shell) | A printed file or program output holds terminal sequences, the marks the tools use, or instructions | The tool takes it for words of the owner; the page shows something that is not there | Terminal sequences are taken out; the marks are escaped, so output stays output in both tools' own forms; characters that do not show are written out on the page; the owner's words and the output are separate parts of the prompt | Instructions in an output can still persuade a tool, as in its own window (accepted). Keep the test of both forms | `Sources/ProjectControlCore/Live/OwnerShell.swift` (`claudeText`, `codexText`); `Tests/ProjectControlCoreTests/OwnerShellTests.swift` |
| P2 | A secret that a command printed goes to a provider (own shell) | The environment, a configuration file, a log on the screen | Disclosure to the provider | Nothing goes before the owner's next prompt; the line says how many commands go along, lists them, and leaves out what is unchecked; a prompt that waits for a command names it and can be taken back; neither a command nor its output is stored or logged | The owner has to leave it out, and a prompt sent early takes along what is printed after it; there is no search for secrets (accepted) | `Sources/ProjectControlApp/OwnerShell.swift` (`share`); `Sources/ProjectControlApp/ShellViews.swift` (`RunsChip`) |
| P3 | A command never ends, prints without end, or stays behind (own shell) | A server in the foreground, a loop, start files that wait for a key | Load on this Mac, a page that cannot be used | Bounded output; "Stop", closing the session, and quitting end the process group, first asked, then forced; the shells' job control is off, so that none of them gives a program a group of its own; one that is stopped or taken back before it began never runs; start files get ten seconds | A service that makes itself independent goes on, as from a terminal (accepted) | `Sources/ProjectControlCore/Live/OwnerShell.swift` (`stop`, `settle`, `launch`) |
| P3 | A command runs twice, or somewhere else than meant (own shell) | Start files that end early or send the output elsewhere; a folder that was deleted; several commands sent at once | Changes made twice, or in another folder | The command leaves a trace before it begins, and is tried again only without one; a folder that is gone is refused, and never replaced by another; commands of one folder run one after another, and a running one keeps its folder | A command that reads its folder from elsewhere is the owner's (accepted). Keep `once`, `stoppedEarly`, `inOrder`, and `sameFolder` | `Sources/ProjectControlCore/Live/OwnerShell.swift` (`hasBegun`, `finish`); `Sources/ProjectControlApp/OwnerShell.swift` (`goOn`, `begin`); `Tests/ProjectControlCoreTests/OwnerShellTests.swift`; `Tests/ProjectControlAppTests/ShellTests.swift` |
| P3 | A prompt reaches the wrong project (command line) | Two projects of one name; a word that only looks like a name | Text or changes in a project the owner did not mean | One tag for each project; only whole names at the start count; the line says project and folder before it is sent; full access is not handed on | Keep `tags` and `dispatch` | `Sources/ProjectControlApp/ProjectTags.swift`; `Tests/ProjectControlAppTests/AppCommandTests.swift` |
| P3 | A session is written to from two places, or two sessions change the same files (live sessions) | The same session open in a terminal or the Codex app; both tools started in one folder | A mixed-up conversation or lost edits | A session in use elsewhere is shown and not written to; the choice of both tools suggests "Plan first" | Two sessions in one folder remain possible, as in two terminals (accepted) | `Sources/ProjectControlApp/CommandCenter.swift` (`isElsewhere`) |
| P3 | A Claude session bills an API account instead of the owner's plan (live sessions) | An environment variable, a project's or the owner's settings, a Console sign-in | Unexpected cost | Environment overrides refused before the start; the tool's own account answer checked before the first prompt; the window to sign in does not accept a Console account | Keep the billing tests; check again when Claude Code reports new sources | `Sources/ProjectControlCore/Live/ClaudeSessionConnection.swift` (`otherAccount`, `needsSignIn`); `Tests/ProjectControlCoreTests/LiveSessionConnectionTests.swift`; `Tests/ProjectControlCoreTests/ToolSignInTests.swift` |
| P2 | The window to sign in leads the owner to a page that only looks like the maker's, or hands a code to the wrong program (signing in) | Another program stands where the tool should be, or a tool names an unexpected address | The owner's account in other hands | The executable is the one named in Settings; only `https` pages on a fixed list of hosts are opened, and an unknown one is refused; the app has no field for a password and says that the password stays on the page; the code goes only to the input of the process that asked for it | A replaced executable runs with the owner's rights and could ask by itself (accepted, as in a terminal); review the list of hosts when a maker moves its page | `Sources/ProjectControlCore/Live/ToolSignIn.swift` (`SignInAddress`); `Tests/ProjectControlCoreTests/ToolSignInTests.swift` |
| P2 | A hostile session title, folder name, or ID (session list) runs a command, opens a chosen link, or misleads the owner about what a button does | Attacker influences a first prompt, a repository name, or a transcript file | Same-user code execution or a wrong owner decision | IDs must be a UUID, a plain alphanumeric ID, or Codex's ID characters; folders must exist and have no hidden characters; every value in a command is quoted; titles are one escaped line and never part of a command or link | Keep `SessionActionsTests` and `AgentSessionListingTests`; review any new value that enters a command or link | `Tests/ProjectControlAppTests/SessionActionsTests.swift`; `Tests/ProjectControlCoreTests/AgentSessionListingTests.swift` |
| P3 | Session titles, which repeat prompts, reach a place the owner did not expect (session list) | Owner turns the list or notifications on | Disclosure of prompt text on this Mac | Titles in memory only; a test encodes the stored state and looks for a title; notifications are a separate choice that says what macOS keeps | Treat any new use of a title as a disclosure review item | `Tests/ProjectControlAppTests/PortfolioModelTests.swift` |
| P2 | Another local account reads token metadata (paths, session IDs) from the loopback companion, in a build that has it | Local account on the same Mac | Disclosure of workspace paths and provider identifiers | Per-launch 256-bit bearer token on stdin, constant-time comparison, Host/Origin checks, metrics-only endpoints | Keep the token off argv and disk; retain the companion's own test that expects 401 without the token | `Sources/ProjectControlCore/Tokens/TokenCompanionService.swift`; `Tests/ProjectControlCoreTests/TokenUsageTests.swift` |
| P2 | The Manager sends more portfolio context to a provider than the owner intended | Owner asks a project-scoped planning question | Disclosure of other projects' plans and evidence to the provider | Project scoping; exact-context preview before sending; Portfolio is an explicit choice | Keep scoping tests; treat any new context field as a disclosure review item | `Sources/ProjectControlCore/Planning/ManagerProposalService.swift:88`; `Tests/ProjectControlCoreTests/WorkspaceSafetyTests.swift` |
| P2 | A restored backup or kit re-enables the session list or work in sessions, runs recorded executable paths, allows full access, trusts folders, or re-trusts revoked keys | Owner restores an older or attacker-supplied artifact | Consent and revocation silently rolled back | Running sessions end first; restored state keeps current revocations, trusts only folders trusted at that moment, and starts with the session list, work in sessions, full access, and monitoring off; restore dialogs name the artifact and effects | Keep `restoredStateIsPrepared`; consider re-confirming approved folders after a restore | `Sources/ProjectControlCore/Persistence/DurableApplicationState.swift` (`preparedForRestore`) |
| P3 | Local session import or the token cache exposes transcript content | Owner selects a provider folder or enables monitoring | Disclosure of prompts or responses | Metadata-only bounded reads, approved-workspace filter, no transcript fields in exports; companion excludes transcript endpoints; private 0700 cache directory | Hash cache identifiers in the companion's storage; retain exporter secrecy tests | `Sources/ProjectControlCore/Adapters/ProviderSessionMetadataExporter.swift:18`; `Tests/ProjectControlCoreTests/ProviderSessionMetadataExporterTests.swift` |
| P3 | Large portfolios cause excessive scan time/disk growth despite individual limits | Many valid repositories and append-only scans | Local availability/resource exhaustion | Repository/entry/output/deadline/concurrency limits and bounded performance harness | Retain 500×10 soak, database-growth and UI/Instruments evidence; design explicit compaction only with audited semantics | `Sources/ProjectControlCore/Discovery/RepositoryScanner.swift:18-20`; `Sources/ProjectControlCore/Discovery/RepositoryInspectionCoordinator.swift:36-98`; `Scripts/performance-soak.sh:1-73` |

## 4. Severity calibration

### Critical

A credible path to compromise the Developer ID/notary credentials and ship a
malicious artifact under the trusted identity, or a remotely reachable path to
broad arbitrary code execution without prior local access. No remote service is
currently present, so a remote story needs evidence of an actual exposure.

### High

Repository-controlled arbitrary code execution during a user-approved read-only
scan; escape from an approved root that exposes highly sensitive unrelated
files; unauthenticated forgery of release/owner/security gate state that can
drive a consequential decision; recovery of protected database plaintext from
copied files without either the Keychain key or the separately stored 256-bit
recovery code; or an authenticated recovery flow that silently installs an
attacker-chosen database/key pair. Required user selection can lower likelihood
but does not erase a violated read-only/consent boundary.

### Medium

Bounded but meaningful disclosure of workspace/provider information through
MCP or handoff; persistent cross-project identity corruption requiring user
repair; parser/resource exhaustion that reliably makes the app unusable; code
or sensitive state exposed through clipboard/co-located recovery artifacts; or
a restore/migration flaw that loses current local state while a validated
backup or predecessor exists. Same-user access and the exact data exposed
materially affect severity.

### Low

Defense-in-depth gaps with narrow local prerequisites, sanitized diagnostic
leaks without private values, or a release check that fails closed but gives an
unclear operator error. Cosmetic accuracy issues without a security decision or
privacy impact are ordinarily product defects, not security findings.

An actor that already has arbitrary code execution as the logged-in macOS user
may already access the same files/processes, so a story must identify meaningful
new capability. Conversely, user selection of a repository or file does not
grant it code-execution, out-of-root read, gate-clearing, or unbounded-resource
authority. Missing evidence lowers confidence; it does not lower the potential
impact or turn an external gate into a pass.
