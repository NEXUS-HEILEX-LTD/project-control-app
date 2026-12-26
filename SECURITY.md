# Security Policy

## System and scope

Project Control is a local-first macOS app, a local read-only MCP helper, and
their build/release tooling. The security boundary covers `Sources/`,
`Resources/`, `Scripts/`, `Tests/`, and the GitHub Actions workflows in this
repository. The app reads folders and explicit exports chosen by the local
user, stores portfolio state in SQLite with authenticated encryption for
sensitive value fields, and publishes a bounded snapshot for the bundled MCP
helper. Ordinary SQLite structural metadata is not whole-file encrypted. The
app adds, each opt-in, a list of the owner's Codex and Claude Code sessions, work in
those sessions through the two installed tools, sessions in the clouds of the two makers,
branches of their own for sessions and pull requests on GitHub, prompts at set times, AI
planning without tools, and, in a build with the token companion, loopback
token monitoring. The tools may change the folder a session works in, and more where the
owner allows it. The app itself does not edit provider stores. In Git it changes the branches
of sessions, and by the owner's click the branch they go into. See the
[workspace guide](Docs/PERSONAL_WORKSPACE.md) and
[Sessions in the cloud](Docs/CLOUD_SESSIONS.md);
the baseline threat model needs release review of these additions.

The repository threat model is in [Docs/THREAT_MODEL.md](Docs/THREAT_MODEL.md).
The [2026-12-14 review](Docs/SECURITY_REVIEW_2026-12-14.md) lists what was fixed
and what remains open.

## Reporting a vulnerability

Do not include secrets, private repository content, provider exports,
transcripts, the Project Control database, encryption keys, signing material,
or notarization credentials in a public issue. Use "Report a vulnerability" on the
Security page of this repository on GitHub. Only the maintainers see such a report. If
that button is missing, open an issue that says no more than that you found a weakness
and would like to report it in private.

Include the affected version or revision, macOS version and architecture, the
security invariant that failed, the minimum reproduction, impact, and whether
the result requires a malicious approved repository, imported file, local
process, MCP client, or release operator. A redacted proof is preferred.

## Threat model and trust boundaries

Treat these inputs as untrusted even when the user selected them:

- repository names, paths, Git metadata, configuration, worktree metadata, and
  command output below an approved root;
- Codex and Claude explicit-export JSON, including identifiers, timestamps,
  claims, cursors, and evidence summaries;
- Agent loop receipt envelopes and claims until a confirmed, non-revoked key
  verifies the exact signed payload;
- MCP newline-delimited JSON-RPC input;
- session lists, titles, folder names, branches, and IDs reported by Codex and
  Claude Code, and the metadata in Claude Code's transcript files;
- everything a session says or asks: answers, commands, changes, permission requests,
  questions, forms, addresses, and AI proposals; and loopback companion responses;
- text on its way into a prompt that the owner did not type: pasted text, file names, a
  planned task, and what one tool hands to the other;
- what a session in the cloud leaves on GitHub, where everyone who may push can write:
  branches, commit messages, and file names; and what a tool prints when it starts one;
- what stands about a pull request on GitHub, where in a public repository everybody can write:
  remarks and reviews; and what failed checks printed;
- what a session says for the app: things to remember, proposals, and questions to another
  project;
- backups, portable recovery kits, support artifacts, and release archives
  before their respective integrity, bounds, and signature validation.

The local user authorizes roots, imports, identity aliases, trust keys,
restores, recovery-code handling, and handoff-copy/open actions. A provider
claim or agent receipt is evidence, not owner, security, external, or release
authority. Release credentials are operator-controlled external secrets and
must never be added to this repository or its artifacts.

## Security invariants

- Filesystem discovery stays within explicit roots, rejects symbolic-link
  roots and traversals, and remains bounded by directory, entry, repository,
  output, timeout, and concurrency limits.
- To read a project's state, Git runs without a shell, with a fixed executable and
  command vocabulary, disabled hooks, prompts, lazy fetches and optional locks, neutralized
  filters, bounded output, a deadline, and a deny-write sandbox.
- Partial, failed, stale, unsupported, or truncated inputs cannot prove
  absence, freshness, successful delivery, or release readiness.
- Provider imports are bounded, versioned, passive, and exclude raw transcript
  content. They cannot mutate provider-owned state.
- Agent loop signatures bind exact payload bytes. Trust-key confirmation is
  explicit and shows the public-key fingerprint, revocation is sticky,
  revision/dirty-fingerprint mismatches remain stale, and protected gates
  require separate authorization. Key issuance and rotation follow
  [Signing keys of an agent loop](Docs/AGENT_LOOP_KEYS.md).
- Observations, evidence, and source-scan receipts are append-only. A projection
  checkpoint and its immutable facts commit atomically.
- Sensitive persisted value fields use authenticated encryption with a 32-byte
  key stored in non-synchronizing Keychain items marked this-device-only. They are legacy
  (file-based) login-keychain items, for which macOS does not enforce that
  class: a Time Machine backup of the login keychain plus its password can
  carry the key, and Migration Assistant can move it. Opening the app never makes
  macOS ask for the key. When macOS keeps it from this copy of the app, only the
  owner's click on "Let macOS ask…" does. Missing, wrong, or corrupt
  primary material fails closed during normal operation. Explicit portable
  recovery may first preserve transaction-scoped pending and predecessor keys,
  then promote the recovered key only after the kit, database, and application
  checkpoint validate. At launch, a pending key is adopted only when its
  transaction archived exactly the current primary key; archived keys are never
  adopted automatically, so a Keychain item another process adds cannot become
  the database key.
- Only the owner relaxes a gate. Provider exports and agent loop receipts can
  record a no-go or open an owner decision, never clear, downgrade, or blank a
  gate; every owner blocker decision outranks later claims.
- A provider export binds only to a workspace Local Git discovered (exact path
  and Git common directory) and never creates or changes an identity. Provider
  `git_state` and `release_gate` evidence is refused, and only Local Git defines
  the revision a receipt or handoff binds to.
- A receipt's facts are placed at verification time; the signer's `emitted_at`
  is never a trust input. A receipt must name the project the owner chose for it.
- Restoring a backup or recovery kit keeps every current agent loop revocation, ends the
  sessions that work here, and starts with the session list, work in sessions, full
  access, and token monitoring off. Nothing goes to a cloud before the owner is asked
  again, and a command to all projects shows its plan first. Only folders trusted at that
  moment stay trusted, and only further folders shared at that moment stay shared. Scheduled
  prompts are off, no pull request repairs itself, and what projects may do without a question
  is asked about again. A
  restored database may hold only the schema objects Project Control's migrations create.
- Dirty-tree evidence binds to file content, not only to the list of changed
  paths; the fingerprint reads changed files inside the repository without
  following symbolic links and never stores or sends their content.
- Backups are read from descriptor-bound regular files into bounded private
  staging, validated before activation, and never overwrite an existing
  destination. A backup is not encryption-key escrow.
- A portable recovery kit never overwrites its destination, accepts only bounded
  regular non-symbolic-link files, and authenticates canonical metadata, the
  wrapped key, and the complete database before staging. Its machine-generated
  256-bit recovery code is not stored in the kit and must be kept separately.
  The kit and a regular backup both expose the SQLite file's unencrypted
  structural columns even without the key/code.
- Database activation durably archives the predecessor before an atomic name
  exchange and journals enough authenticated file identity to resume every
  interruption with the active name containing either the complete old or new
  database. Key candidates bridge the separate Keychain promotion transaction.
- Agent snapshots expose only fixed closed-vocabulary text, categorical state,
  dates/counts, and keyed opaque UUIDs. The writer reprojects every DTO before
  publication; the loader safely reprojects legacy version-one files; and MCP
  applies a separate process-lifetime policy to every loaded or custom provider
  before emitting data. Invalid structure or categorical state fails closed.
  Publication remains atomic, permission-restricted, and size-bounded.
- MCP exposes only its closed read-only tool set, validates lifecycle and
  arguments, caps input and pagination, and emits sanitized errors.
- The session list is opt-in and only lists: it sends no prompt, resumes nothing,
  and changes no session. Titles are drawn as one bounded line with hidden
  characters revealed, and are never stored, logged, or published. A session ID
  enters a path, a link, or a Terminal command only after it matched a strict format, and
  a folder a command only when it exists and has no hidden characters. Transcript reads
  are bounded and never follow symbolic links.
- Work in sessions is opt-in. A prompt goes out only when the owner sends it, once, to the
  session it was written in. Nothing sends it again by itself, also after a failure. One
  that waits because nobody is signed in goes out when the owner has signed in; the
  window and the card say so, and it can be taken back.
- Without a click only this goes to a session, and the owner can switch off each: the next round
  of a command they started, a prompt they scheduled, "Go on" when a plan opens again, what
  failed in a pull request they told to repair itself, and a question between projects they
  always allow, with the answer. Rounds, repairs, and questions have a limit. What goes out is
  written down before, so that a crash sends nothing twice. None of it happens in a project that
  is paused, and none of it gives a session full access.
- What a session writes for the app starts nothing. A thing to remember reaches later sessions,
  and a question another project, only after the owner allowed it, for this one or for all of
  that kind. A proposal begins only by a click. The words are shown as they will be sent, with
  hidden characters written out, and the session that gets them is told that they come from
  another session.
- What somebody wrote about a pull request goes to its session by itself only if GitHub says that
  they work on the repository. The words of all others need the owner's click for each. All of
  it, and what checks printed, stands between marks that its writer cannot have known.
- Signing in is left to the installed tool and to the owner's own browser. No password
  and no token passes through the app. A page opens only after the owner's click. Claude
  Code opens its own; what the app opens is `https` on a fixed list of the two makers'
  hosts, without a user part or another port. The page's address and a pasted code are neither stored nor logged. An
  attempt that ends early leaves the sign-in before it in place. The app cannot sign the
  owner out.
- What a session asks reaches the page of that session. The card shows the complete
  command, change, or address with hidden characters written out, and what is unusual
  about it. The answer goes back over the tool's own input, bound to the tool's request
  ID, and an allowed action keeps the input that was shown. A request the app does not
  understand is never allowed. In Codex, a request of a helper agent is shown with its
  name, in the session it works for.
- The project's own settings, hooks, and servers load only in a folder the owner trusts,
  here or in one of the tools. Trust in the home folder, `/Users`, or the disk does not
  cover the folders in it.
- Full access exists only while the owner allows it in Settings. The app never chooses it,
  neither for a new session nor when a plan is approved.
- A session that is in use somewhere else is not written to. Moving a Claude Code session
  here ends a process only on the owner's click, after the session list, read again, still
  names that process for that session.
- Text that enters a prompt without the owner typing it has its hidden characters written
  out, so the owner reads what the tool reads.
- A session runs in a cloud only after the owner was told what leaves this Mac, once for
  each tool, and then chose it for this prompt or started a plan that names it. The choice is
  not remembered. Words in a command do not replace it: the plan is shown first, also where
  plans start at once. Claude Code may send no repository from this Mac until the owner
  allows that by itself.
- That permission is looked at right before anything goes out: a first prompt, an answer, a
  round of a command, and what is tried again. Once the owner takes it back, or a backup is
  restored, all of that waits until they are asked again. Only the words that tell a session
  to stop still go out.
- Nothing goes to a cloud twice by itself. A start, or a message, that perhaps arrived waits
  for the owner to look. In a command to all projects only one that the tool clearly refused
  goes out again, twice at most.
- An ID of a session in the cloud must have the tool's own form before it becomes an argument
  or part of an address, and what is opened is `https` on the pages of the two makers and on
  GitHub.
- To change something in Git, and for GitHub, the app runs the owner's Git with their settings,
  only in a folder they trust, without hooks and without a question for a password. It commits
  only in the folders that it made for sessions. The branch that is open in the project only
  moves forward, by a click, to a commit that is complete; uncommitted work and a merge in
  progress stop that before anything is changed.
- To GitHub goes only a branch that was made for a session, never one that others work with, never
  with force, and only after the owner opened a pull request for it. Later commits go by a click,
  or by themselves where the owner told that pull request to repair itself. Merging is always a
  click, for the commit that they saw.
- Only a branch that was made for a session is ever deleted, with its folder: by the owner's
  click, after they were asked where work gets lost; or by itself, a week after the last use, when
  nothing in it is missing in the project.
- GitHub's program `gh` runs with the owner's sign-in, which the app neither reads nor stores. The
  address of a pull request is made from its repository and number, not taken from output.
- Planning runs without tools, servers, hooks, or project settings, and every request of
  its conversations is refused. Proposals never start work.
- Token monitoring, where a build has it, is opt-in, loopback-only, content-free, versioned
  and bounded. The app stops only its owned monitor; incomplete scans cannot become complete totals.
- A Claude session never silently bills an API account. API and cloud overrides in the
  environment stop it before the tool starts. What a setting, a helper program, or a
  Console sign-in would change is known from the tool's own account answer, and stops it
  before the first prompt. The window to sign in does not accept a Console account.
- Handoffs are deterministic, bounded previews. They do not perform clipboard,
  filesystem, URL, provider, or dispatch actions by themselves.
- A release archive must be built from a clean tagged tree, contain universal
  app and helper executables, use hardened-runtime Developer ID signatures,
  receive an accepted Apple notarization result and stapled ticket, pass
  Gatekeeper, and pass checksum and fresh-host verification.

## Reportable findings and severity context

A finding is reportable when an actor with a realistic starting capability can
cross one of these boundaries and gain new authority or confidentiality,
integrity, or availability impact. Examples include escaping an approved root;
repository-controlled code execution during a read-only scan; unauthenticated
promotion of an owner/security/release gate; plaintext recovery from the local
store without either the Keychain key or the separately stored recovery code;
raw transcript or path disclosure through MCP; unbounded parser/process
resource consumption; a restore that activates unauthenticated state, loses a
recoverable predecessor, or mismatches the database and Keychain key; or a
release path that can publish an unsigned,
unnotarized, or revision-mismatched artifact as verified.

Critical and High severity require a credible high-impact boundary crossing,
such as release-key compromise, broad arbitrary code execution, or silent
trusted-state forgery. Medium commonly covers bounded local disclosure,
integrity loss, or denial of service across a meaningful trust boundary. Low
commonly covers defense-in-depth weaknesses with narrow prerequisites and no
protected-state compromise. Severity must account for whether the attacker
already has arbitrary code execution as the same macOS user.

## Out of scope and known limitations

- Vulnerabilities in Codex, Claude, an agent loop, Apple services, GitHub-hosted
  infrastructure, or Git itself are outside this repository unless Project
  Control uses those systems unsafely or misrepresents their result.
- Socially persuading the owner to make an accurately presented decision is not
  a product authorization bypass. Spoofed targets, hidden effects, or a missing
  confirmation boundary are in scope.
- Failure of an unavailable network dependency or Apple notarization service is
  not itself a finding. Continuing as if that failed gate passed is in scope.
- The Developer ID distribution is intentionally not App Sandbox-enabled. The
  current app needs user-approved filesystem discovery and a constrained Git
  subprocess; its entitlements grant no additional capabilities. This makes
  containment, parser bounds, and subprocess controls security-critical and is
  not evidence that compromise is contained.
- Retention settings are persisted policy metadata; append-only evidence is not
  silently deleted. Do not assume the displayed retention duration is an
  implemented erasure guarantee.
- A recovery kit deliberately makes the database key portable. Its security
  assumes the generated code remains separate and secret. Copying the code uses
  the macOS clipboard, which is not an application-private channel; clipboard
  managers and other same-user applications are outside Project Control's
  isolation boundary.
- Repository tests and this policy establish intended controls, not an
  independent security-review verdict. Every release still requires the review
  and evidence listed in [Docs/RELEASE_CHECKLIST.md](Docs/RELEASE_CHECKLIST.md).
