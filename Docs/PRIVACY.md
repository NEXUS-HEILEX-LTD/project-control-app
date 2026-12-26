# Privacy and data handling

## Product boundary

Project Control is local-first. The shipping app has no telemetry, advertising,
analytics, tracking domains, or Project Control account system. Local Git
discovery reads only selected folders. The session list, off by default, reads
which Codex and Claude Code sessions exist on this Mac; see
[Session list](#session-list). Work in those sessions, also off by default, sends
what the owner writes through the installed tools to their providers; see
[Work in sessions](#work-in-sessions). Passive imports remain selected JSON
exports, or session metadata (session ID, working directory, last activity time)
read from a Codex or Claude Code folder the owner selects. That metadata import
exports only sessions inside approved folders and never copies transcript text.
Tokens are counted only in a build with the token companion, and only after the owner
turned it on; see [Token counting](#token-counting). The app's own HTTP client contacts
nothing but that companion, on this Mac; the two tools contact their providers and the
servers their own configuration names. The owner's own Git and GitHub's program `gh` contact
GitHub only for projects with a session in the cloud or a pull request; see
[Sessions in the cloud](#sessions-in-the-cloud) and [Pull requests](#pull-requests).

`Resources/PrivacyInfo.xcprivacy` declares:

- tracking disabled and no tracking domains;
- one collected data type, Other User Content, for app functionality, linked to
  the owner's provider account and never used for tracking. It covers the
  prompts, pictures, and project context the owner chooses to send, and the branches and
  pull requests that they send to GitHub. This happens
  only while work in sessions is on and only through the provider's own
  installed tool, or the owner's Git and `gh`. Project Control has no server and receives
  nothing itself;
- required-reason APIs:
  - file timestamps, under C617.1 and 3B52.1. Reason C617.1 covers the app's
    own data and temporary files. Reason 3B52.1 covers approved folders,
    selected exports, keys, backups, recovery kits, and session folders, plus
    the provider stores the owner turned the session list or monitoring on for.
    The app and its MCP helper use `lstat`/`fstat`/`fstatat` and
    content-modification dates;
  - system boot time, under 35F9.1. The app measures the time between events with
    `systemUptime`, and the Python runtime of a build with the token companion does
    so with `mach_absolute_time`;
  - user defaults, under CA92.1: how the owner likes the pages, such as the order of the
    projects. Only the app reads them.

The manifest is copied into the app bundle and linted in static and bundle
verification. The declaration must be reassessed before adding a network client,
telemetry, a third-party runtime SDK, or a new privacy-sensitive API. The
manifest is not evidence of Apple review; generate the Xcode privacy report for
each release.

To tell whether evidence still matches a dirty working tree, discovery hashes
the content of files that Git reports as changed or untracked inside an approved
repository. Only the hash is kept; files are read without following symbolic
links, only regular files are read, and the work is bounded per repository.

## Session list

The session list is off until the owner turns on "Show my Codex and Claude Code
sessions". It covers every session of the two tools on this Mac, also those that
ran outside the approved folders. While it is on, Project Control:

- runs `claude agents --json --all`, and keeps one copy of Codex's own local
  service running (`codex app-server`), which lists threads from Codex's index.
  Both run under the owner's account. Neither receives a prompt;
- reads the first 64 KiB and the last 256 KiB of Claude Code's transcript files,
  for the title, folder, branch, and last activity of sessions that are no longer
  open: at most 400 files, changed in the last 45 days. Those parts can hold
  conversation text. It passes through memory and is not kept or stored;
- looks whether the folders these sessions ran in lie in a Git repository, to offer
  them as projects. It reads nothing else there before the owner adds them;
- asks Codex how much of the plan is used. Codex gets that number from OpenAI,
  at most every five minutes.

Titles usually come from the first prompt. They stay in memory: they are never
written to the database, the MCP snapshot, a log, or support diagnostics. The
encrypted database keeps only the owner's choices: whether the list is on, the IDs
and folders put in a project, hidden, or pinned, and when a result was last seen. Turning
the list off forgets every listed session and stops the Codex service.

With notifications on, which is a separate choice, macOS receives the project's
name, the session's title, and its ID, and keeps them in Notification Center.

"Open in Codex" hands the thread's ID to the app that handles `codex://` links. "Open in
Terminal" starts Claude Code there with the session's ID, in its folder.

## Work in sessions

Off until the owner presses "Connect" or turns on "Work in them here". From then on
Project Control runs the installed tools for the sessions the owner works in.

- **What is read.** Opening a session reads its conversation: for Claude Code from the
  transcript file, for Codex through its own app-server. The panel beside it reads the
  uncommitted changes with Git, and `@` the names of the project's files. To know which
  folders are trusted, the list of projects in `~/.claude.json` and Codex's configuration
  are read. To give the tools the search path of a terminal, the owner's login shell runs
  once and prints it.
- **What is sent.** Each prompt goes to the provider through its tool, with its pictures.
  Pictures too large for the tools are made smaller first; others are sent as they are,
  with what the file holds, such as where a photo was taken. During its work the tool
  sends what it reads, as in a terminal. "Continue in the other tool" puts the
  conversation's text into a prompt for the other provider, which the owner reads and
  sends. While the owner types, Claude Code may already start for that session; it gets
  nothing before the prompt is sent.
- **What every session of a project is told.** The owner's instructions for the project, what
  its sessions remember, and the paths of further folders that they allowed go to the provider
  with the first prompt of each new session, and with them a few rules: how a session proposes
  something to remember or to do next, and how it asks another project. The Setup page of the
  project shows the whole text.
- **Between projects.** A question that a session asks another project, and the answer, are sent
  to the provider of the session that gets them, and say which project and which session they
  come from. That happens when the owner lets the question through, or without asking where
  they always allow it for these two projects.
- **At set times.** A scheduled prompt goes out like one that the owner sends, while the app is
  open. So does "Go on" to a session that waited until a plan opens again.
- **The Manager.** What the owner writes to it goes to the provider of the tool that it thinks
  with. Along with every message go facts about each project that is not hidden: its name, the
  path of its folder, its branch, up to three version tags, the number of uncommitted files, up
  to four commit subjects, up to 30 names of files at the top of its folder, its goal, stage,
  and open tasks, the titles of up to four of its sessions, and how the last command ended
  there; also what happened since the last message, how many folders without a project lie
  beside them, and in a new conversation up to three earlier questions with their answers.
  "What the Manager was told" shows the whole text. Then the Manager searches and opens files
  in those folders to answer, and what it opens goes to the same provider. It reaches no other
  folder. Files that hold keys as a rule, such as `.env`, `*.pem`, and `id_rsa`, stay closed to
  it, by their names. The Manager of one project reads only in that one, and is told more about
  it, and nothing about the others: up to 20 commit subjects, 100 names of files, 60 tasks, and
  the titles of 40 sessions, with the commits and the pull requests of their branches; also its
  instructions, and what its sessions remember.
- **Commands to all projects.** Each project of the plan gets a prompt with the owner's words,
  what the Manager wrote, and fixed rules, through the tool chosen for it, and further short
  prompts until it is done, for at most the chosen number of rounds. Where plans start without
  being shown, the Manager reads only in folders the owner trusts, and is told commit subjects and
  names of files only from these.
- **Commands of the owner.** What the owner types after `!` runs in their login shell, with
  their start files and environment, as in a new Terminal window. Nothing is sent when it
  runs. What it prints stays in memory; of a very long output the first 16 KiB and the last
  256 KiB. That of a session which is put away stays there as well, for the last 20 of them,
  until Project Control quits. While a command runs, an empty file in the temporary folder
  marks that it has begun.
  With the next prompt of that session the command, its exit code, and up to 30,000
  characters of its output go to the provider. So does anything secret in it. The line shows
  how many commands go along, and the owner can leave any of them out. A prompt that is
  sent while a command runs waits for its end and goes with all that was printed by then,
  also with what the owner has not seen yet. Until then both can be taken back. What a
  command prints that goes on in the background goes twice at most by itself: with the first
  prompt, and with the first one after its end.
- **Signing in.** The tool does it: Project Control starts `claude auth login`, or asks the
  Codex service, and the page of Anthropic or OpenAI opens in the owner's browser. The
  password goes to that page. What comes back goes to the tool, which keeps it in its own
  store; Project Control does not read it. The app knows the page's address while the
  window is open and passes on a code that the owner pastes for Claude Code. It stores
  and logs neither. "Your recent decisions" notes to which tool the owner signed in, and
  when, but not with which account.
- **What is kept.** Conversations stay in the tools' own stores, under their own rules
  for how long. Project Control holds what is open in memory and does not write it down.
  The encrypted database keeps text that was typed and not sent, without its pictures,
  the choices listed below, and for each permission what was allowed or refused, such as
  the command or the file.
- **What is only remembered.** The last 200 prompts, and the last 200 commands the owner ran,
  come back with the up arrow and Control-R. They, and what the commands printed, are never
  written down by Project Control: not in the database, the decisions, a log, or the MCP
  snapshot. They are gone when it quits. A command that was told to a tool is part of that
  tool's own record.
- **What leaves the app by the owner's hand.** `/copy` puts the last answer on the
  clipboard. `/export` writes what is loaded of a conversation into a Markdown file where the
  owner says. `/open` and `/memory` give a folder, or a file with instructions, to another
  app on this Mac.

## Sessions in the cloud

Nothing runs there until the owner has read, for each tool, what leaves this Mac, allowed
it, and chosen "In the cloud" for a prompt or a command. They can take that back at any time,
and restoring a backup does; after that nothing more goes there before they are asked again.
Where it is allowed:

- **The prompt** goes to the maker of the tool, Anthropic or OpenAI, with the name of the
  branch and rules about how the session says how far it is. In a command to all projects
  these are the same words that a session on this Mac would get.
- **The files** come from GitHub: the maker's cloud reads the whole repository there, with
  the access that the owner gave it on GitHub. Nothing that is only on this Mac goes along.
- **Claude Code can send the repository from this Mac** where Anthropic cannot read it on
  GitHub, with all branches, their history, and changes to files that Git knows. The app
  keeps that switched off until the owner allows it.
- **What the session does** stands on a branch on GitHub, for everyone who may read the
  repository: its commits, and in their messages what it says and asks.
- **This Mac asks GitHub** for the branches of such a project, with the owner's own Git and
  sign-in: about once a minute while a session works there, less often after that. GitHub sees
  what it sees of every `git fetch`.
- **While Claude Code begins a session**, the prompt stands in its command line for some
  seconds. Other programs of the same account can read it there. Claude Code offers no
  other way.
- **What is stored** in the encrypted database is listed below. A prompt that perhaps never
  arrived is kept there until the owner sends it again or removes the session. The steps that
  Codex reports, and the texts of the commits, are only in memory.

"Take it off the list" removes a session here. What the maker keeps of it, and the branch on
GitHub, are removed there. [Sessions in the cloud](CLOUD_SESSIONS.md) has the details.

## Pull requests

Nothing gets to GitHub from this Mac before the owner has pressed "Open it" for a pull request.
The window shows what will stand there, and in which repository. From then on:

- **The branch** goes there with the owner's own Git: its commits with the names and addresses
  in them, and all commits below it that GitHub does not have yet. The window says how many of
  those there are. Later commits go when the owner sends them, or by themselves where they told
  the pull request to repair itself.
- **The title and the text** go there as the owner leaves them. The app drafts both from the
  last words of the session.
- **Everyone who may read the repository** can read all of that. In a public repository that is
  everybody.
- **GitHub is asked** how the pull request stands, through `gh` and the owner's sign-in there:
  every 20 seconds while the owner looks at it, once a minute while checks run or where it may
  repair itself, otherwise every five minutes, and not after it is merged or closed. The app
  does not see the sign-in.
- **What comes back** is shown and kept in memory: remarks with the names of their writers, and
  the names of the checks. What a failed check printed is read when a session is to repair it.
  That, and the remarks, then go to the provider of the session.

Whoever a commit is by, its author is what the owner's Git says. Where Git knows no name, the
app asks for one, keeps it in its encrypted database, and leaves Git's settings alone.

## Token counting

Only a build with the token companion can count tokens. The companion is a separate program
that is not part of the open source project, and it runs only after the owner turned
counting on. It reads the counters and other metadata in the local transcripts of both tools.
To attribute usage it also checks the parent folders of each transcript's working directory
for project markers (`.git` and common build files), and reads what an agent loop measured in
those repositories. They can lie outside the folders approved for discovery; macOS may ask
whether Project Control may access such a location (for example Desktop, Documents, or a
removable volume).

Its cache lies under `~/Library/Application Support/ProjectControl/TokenUsage`, in a folder
that only the owner's account can open. The database key does not encrypt it. It holds raw
workspace paths, transcript file paths, native session IDs, provider metadata, and counters,
and no words of a conversation. Samples are kept for up to 30 days, the rest until the owner
deletes it. The companion answers only requests that carry a token the app made for that
launch. Turning counting off stops it and keeps the cache. Quitting stops it as well, and
nothing but the app's own companion.

## Data stored locally

The local SQLite store can contain:

- approved root and workspace paths;
- project labels, repository revisions, dirty fingerprints, source status,
  identity decisions, observations, evidence summaries, and scan receipts;
- bounded provider task/session claims, opaque provider identifiers,
  capabilities, diagnostics, and cursors;
- confirmed agent loop public keys, receipt identities, and structured claims;
- freshness and retention settings;
- choices about the session list, without titles, and folders without Git that the
  owner added as projects;
- for each project what the owner set up: the instructions, what its sessions remember and
  propose, further folders, how sessions start, whether it is paused, and which projects may
  write to it without a question;
- up to 100 scheduled prompts with their times, up to 200 proposals for what to do next, and up
  to 200 questions between projects with their answers;
- up to 1,000 branches that were made for sessions: their folders, the session's title and the
  tool's ID, the commit they began with, and of their pull request the number, title, checks
  that failed, and how it stands; also the name and address for commits, where Git had none;
- the number of tokens that up to 2,000 sessions have used here, with their titles;
- choices about sessions: trusted folders, whether full access is allowed, the last model
  and permission level per tool, the models a tool offers, pinned sessions, which task a
  session was started for, and text typed but not sent (at most 60 of them);
- which projects are pinned or hidden, and the names the owner gave them;
- the last 12 commands to all projects: the owner's words, what the Manager answered, the
  projects with their folders, the prompt that goes out next, the tool's ID of each session,
  and the few words with which it said how far it is; also how such commands are carried out;
- of the last 12 conversations with each Manager, the title, the tool and its ID for it, when it was
  used, how many tokens, the folders it could read in that the owner did not trust, and up to 200
  lines that the app wrote there, such as that a project is done; also the last six questions to
  each Manager with their answers. The conversations themselves lie in the tools' own stores;
- up to 400 sessions in the cloud: the project's folder and its repository on GitHub, the
  title, the branch, the tool's ID, how it stands with its last words, and when; also which
  tools may use their cloud, and whether Claude Code may send a repository there;
- that a session worked on a project, when, and how it ended, under a hashed ID;
- plans, tasks, proposals, the owner's recent decisions, conversations under Plans with their
  native bindings, connection preferences, and cached usage metadata.

The app stores its 32-byte database encryption key separately in macOS Keychain
under service `app.projectcontrol.local.persistence`, primary account
`default-encryption-key`. Portable activation can also create transaction-scoped
accounts beneath `default-encryption-key.recovery.pendingActivation.*` and
`default-encryption-key.recovery.archivedPredecessor.*`. Pending entries bridge
an interrupted database/key promotion and are removed after promotion; an
archived-predecessor entry remains paired with its preserved predecessor
database. Every one of these items is non-synchronizing and marked
this-device-only, but they are legacy (file-based) login-keychain items, for
which macOS does not enforce that class: a Time Machine backup of the login
keychain, together with its password, can carry the key, and Migration
Assistant can move it to another Mac. Protect those backups accordingly. The
database is stored at:

`~/Library/Application Support/ProjectControl/project-control.sqlite`

Sensitive display names, structured payloads, checkpoint state, evidence
content, and warning payloads are sealed with AES-256-GCM and value-specific
authenticated context. This is selective field encryption, not whole-file
SQLite encryption. A reader who obtains the file can still observe its schema
and structural columns such as opaque IDs, timestamps, revisions, dirty
fingerprints, status/trust/kind values, and counts.

Raw transcript content has no passive provider-import representation; those
identifiers remain hashed. The encrypted checkpoint retains the conversations
under Plans with their exact native IDs, and those that an earlier version of
Project Control stored for its own coding runs. Diagnostics can include provider
messages and paths in the private UI and checkpoint. They never enter public MCP
or the support diagnostic allowlist.

## Local exports and intentional disclosure

Project Control creates several materially different local artifacts:

- A SQLite backup contains the local store but not its Keychain key. Protected
  value fields can only be opened with the matching key, while structural
  metadata remains visible. Treat the entire file as sensitive.
- A portable recovery kit (`.pcrk`) contains that SQLite backup plus the
  32-byte application key wrapped under a separately generated 256-bit recovery
  code. Without the code, the kit still exposes the same structural metadata as
  a regular backup. The code is not written into the kit. Possession of both the
  kit and its code is sufficient to recover the protected local state, so store
  them in separate security domains. The code is shown only for its creation
  flow. If it is copied, it goes to this Mac's clipboard only (never
  Universal Clipboard), marked concealed and transient so clipboard managers skip
  it, and is cleared after a minute unless something replaced it. Other local
  applications may still read it while it is there; transfer it promptly to a
  password manager or offline record. Closing the code sheet requires confirming
  the code was stored separately.
- The MCP snapshot is a deliberately redacted JSON view at
  `~/Library/Application Support/Project Control/Agent Access/agent-snapshot.v1.json`.
  It replaces project labels, next actions, attention explanations, evidence
  summaries, and source warnings with closed-vocabulary text; omits workspace
  paths, native provider IDs, transcript text, references, and executable resume
  commands; and uses keyed opaque UUIDs. A local MCP client applies the same
  policy again and receives only this bounded view. Existing version-one files
  keep their JSON contract and are reprojected on load, so older generic text
  and unattested identifiers are not forwarded during an upgrade.

A handoff package is also a redacted preview. Copying or opening it is a user
decision and transfers the visible preview to the chosen destination.

`Scripts/collect-support-diagnostics.sh` can create a separate, redacted support
property list. It contains public build/OS metadata, executable hashes, and
boolean verification results; it intentionally omits logs, private paths,
database contents, Keychain data, project/provider content, and signing
identity. Review the generated file before sharing it.

## Retention and deletion

Retention durations are persisted settings, not a promise of automatic
deletion. Observations, evidence, and source-scan receipts are append-only so a
future policy change cannot silently erase audit history.

To remove Project Control data, first quit the app and preserve any backup the
owner intentionally needs. Then use Finder to move the exact
`~/Library/Application Support/ProjectControl` database directory and the exact
`~/Library/Application Support/Project Control` snapshot directory to Trash.
The database directory also contains the token metadata cache, where tokens are counted,
and, after an
upgrade from checkpoint schema version 1, the automatic pre-upgrade backups in
`Backups/`; the snapshot directory contains the empty portfolio planning
workspace. Quit the app and
its owned monitor before removal. The conversations of your sessions are not in either:
they stay with Codex and Claude Code. The folders of sessions with a branch of their own lie in
`~/.project-control/copies`. They can hold work that is nowhere else, so take it in or throw it
away in the app first; `git worktree list` in a project names those that are left.
Use Keychain Access to delete only generic-password items whose service is
`app.projectcontrol.local.persistence`: the exact primary account
`default-encryption-key` and any accounts beginning with the exact prefix
`default-encryption-key.recovery.`. An archived-predecessor account may be the
only key for its matching archive. Delete database/archive files first unless
the owner intentionally accepts making their protected data unrecoverable.

Provider exports, backups, recovery kits, separately stored recovery codes, and
support-diagnostics directories remain wherever the user placed them; Project
Control does not delete those artifacts. Emptying Trash, clipboard history,
password-manager retention, backup retention, Time Machine, and secure media
disposal are controlled by the user and macOS.

## Privacy review gate

For every release, a reviewer must compare the manifest with actual runtime
dependencies and data flows, inspect the generated Xcode privacy report when
available, verify the recovery-code presentation/clipboard warning, support
diagnostic allowlist, MCP and handoff redaction tests, and record the result in
the release evidence. A checked-in manifest alone is not a completed privacy
review.
