# Project Control Product and System Design

Status: a command center for both tools, 2026-12-23, that also takes commands to all
projects at once, and lets sessions run in the cloud of either tool, since 2026-12-25. Since
2026-12-26 any number of sessions can work on one project, each on a branch of its own that
comes home with a click or as a pull request, and prompts can run at set times. The
evidence foundation of the first milestones
remains; [PERSONAL_WORKSPACE.md](Docs/PERSONAL_WORKSPACE.md)
defines the session, planning, token, and delivery contracts.

## 1. Product decision

Project Control is one private, local macOS app that brings Codex and Claude Code
together: the place where its owner commands, follows, and manages every project they
work on with the two tools. The owner writes prompts here, for any project and to either
tool, as they would in Codex or in Claude Code, and sees in one place what neither tool
shows of the other. Above all projects stands the Manager, a conversation that knows how each
of them stands, looks into their folders, answers, and hands out the work. So one sentence can
go to all projects: the Manager finds out which ones it is meant for, and each of those gets a
session that works until it is done or needs the owner. The app answers:

1. What is running, what waits for the owner, and what changed, in both tools?
2. What should happen next, and in which projects and tool? The owner says so, in a prompt
   to one project or in a command to all of them.
3. Which projects exist across the folders the owner approved, and which session
   belongs to each?
4. What is each project's latest evidence-backed state?
5. What needs the owner's attention, and why?
6. Which next action is safe to take without overstating readiness?

The tools do the work. Project Control runs the ones the owner installed, through the
interfaces their makers document, with the owner's own sign-in and settings; the sessions
stay in the tools' own stores. A session runs on this Mac, or, where the owner chooses that,
in the cloud of its tool. Around them stand personal planning, a truth and continuity
layer that aggregates facts and explains uncertainty, and a small read-only public
interface. Work starts when the owner sends something, or when a prompt that they scheduled
is due, and what a command to all projects starts goes on in rounds that the owner can count
and end. Permissions remain the owner's decisions. Planning proposals require reviewed
application.

Two switches, both off by default, decide whether Project Control starts either tool.
While both are off it does not look for, check, or start them. "Connect" on Home turns on
both.

- The **session list** asks the two tools which sessions exist and what they are
  doing. It only lists: no prompt, no resume, no change to a session.
- **Working in sessions** runs the tools for what the owner sends or scheduled, and for the
  Manager. Turning it off stops the sessions that work here, after asking.

### Success criteria

- The owner can do a day's work without opening Codex or Claude Code: start in any
  project with either tool, watch, answer, correct, stop, look at the changes, and go on
  with any earlier session.
- Opening the app shows, without a click and for both tools, what is running,
  what waits for the owner, and what changed since they last looked. Neither tool
  shows the other's sessions, so this is what "more efficient than the defaults"
  is measured by.
- A prompt goes out from the page the app opens on, with one Return. A request is
  answered where it is seen.
- "Finish all projects that have not reached their first release" is one command. The
  owner sees which projects it covers and why the others are left out, starts it with one
  key, and then sees on one page how far each of them is.
- As many sessions work at the same time as the Mac has room for, a hundred if need be, and
  the app stays as quick as with one. No number is built in.
- Several of them can work on the same project without getting in each other's way: each on a
  branch and in a folder of its own. The owner takes the work in with one click, or sends it
  to GitHub as a pull request and follows it from here until it is merged.
- What every session of a project should keep to and know is said once. What the sessions
  find out, propose, and ask each other comes to the owner, who decides with one click.
- Where the owner wants it, the work needs neither this Mac nor the app: it runs in the
  cloud of either tool, is followed here, and comes home as a branch.
- A session is never lost to Project Control: it stays in its tool, and opens there too.
  A session whose folder does not name its project is put in one once, by hand, and stays
  there.
- The app keeps itself current. It never asks the owner to act on the age of its
  own data.
- A state that nothing on this Mac reports is left out of the everyday pages
  instead of being shown as "unknown".
- A user can review every discovered project from one native portfolio.
- Every displayed state is traceable to a source, observation time, and
  evidence/freshness status.
- A failed or partial refresh never turns retained data into a fresh claim and
  never proves absence.
- Working-MVP status remains separate from release readiness.
- Codex and Claude can read the same bounded, redacted snapshot without gaining
  write access.
- Provider integration failure degrades to visible unknown/stale state rather
  than data loss or invented certainty.

### Non-goals

- Replacing GitHub, Linear, or Jira.
- Being a coding agent of its own. The tools decide how they work; Project Control adds
  no model and no billing. The prompts of its own are few: those of a command, what the
  checks and reviewers of a pull request found, a conflict to solve, the question of another
  project, and the question what comes next. The owner asked for each of them or allowed it,
  and each stands in its session word for word.
- Editing provider-owned databases, transcripts, or task metadata behind the tools' backs.
- Work that no prompt, command, or schedule of the owner asked for, team
  collaboration, cloud sync, external task tracking, and the screens the tools draw for
  themselves, such as their settings.
- A cloud of its own, or a private way into a maker's. Only what the installed tools offer
  for it is used, and what they do not offer is said.
- An app for the phone, and work while this Mac sleeps other than in the tools' clouds.
- Silently accepting approvals, or starting work because a planning proposal was applied.
- Calculating a fictional completion percentage from chat activity.
- Declaring a project safe, complete, or release-ready without current evidence.

## 2. Operating zones

### Green: automatic and read-only

- Scan only folders explicitly selected by the user.
- Read bounded Git metadata through a fixed command vocabulary: every five
  minutes, and when the owner comes back to the app.
- List the sessions of both tools once the owner turned the session list on:
  every 10 seconds in front, every 30 seconds behind.
- Import supported provider events or user-selected exports without modifying
  their source.
- Append observations and evidence; deterministically rebuild projections.
- Mark stale, partial, failed, conflicting, and unsupported states.
- Read a conversation, the changed files, and the file names of a project when the owner
  opens them.
- Generate explainable attention items.
- Publish a redacted, size-bounded snapshot through read-only MCP tools.

### Yellow: requires an explicit user decision

- Merge two workspace identities or confirm a moved repository.
- Connect or disconnect a Codex, Claude, or agent loop source.
- Send a prompt, answer a request, or stop a turn. A task's text and what one tool hands
  to the other are typed in; the owner reads them and sends them.
- Ask the Manager something. It then reads in the folders of the projects, and what it reads
  goes to the provider of its tool. It changes nothing.
- Give a command to all projects, and start what the Manager made of it: which projects,
  with which words and tool, how freely, how many at once, and for how many rounds. Let
  such plans start without being shown first.
- Let sessions run in the cloud of a tool, after reading what leaves this Mac, and then
  choose it for a prompt or a command. Let Claude Code send a repository there from this Mac.
- Bring the branch of such a session home, and open it.
- Let a session work on a branch of its own, for one prompt or as a rule of its project. Take
  its work into the project's branch, keep only the branch, or throw all of it away.
- Send such a branch to GitHub as a pull request, send later commits there, and merge it, at
  once or as soon as GitHub's rules allow it. Tell a pull request to repair itself: then its
  session gets what failed and what people who work on the repository wrote, and its new
  commits go to GitHub, up to five times in a row.
- Give a session the words of somebody who does not work on the repository, one by one.
- Schedule a prompt for a project or for all of them, change it, and end it.
- Say what a project's sessions are told and start with, and which further folders they may
  use. Keep what a session wants later ones to know, or let that be kept without asking.
- Let a session ask another project something, once or from now on.
- Start what a session proposes to do next.
- Pause a project, so that nothing begins or goes on there by itself, and resume it.
- Trust a folder, so that the project's own settings, hooks, and servers may run.
- Sign in to a tool, or change its account.
- Allow an action once, or from now on in a way the tool offers. Allow full access at all,
  and then in one session.
- End a session in the terminal it is open in, to go on with it here.
- Copy a handoff prompt, or start an external workflow.
- Change retention, redaction, encryption-key recovery, or export settings.
- Record a manual gate decision or override a proposed project relationship.
- Turn the session list, or working in sessions, on or off. Both are off by default.
- Put a session in a project, or add a folder without Git as a project.
- Apply selected AI plan changes.
- Enable local token monitoring, in a build with the token companion, and assign ambiguous
  workspace usage.

Yellow actions must show the exact target and effect, preserve an audit
observation, and remain reversible where the external system permits it.

### Red: never autonomous

- Accept OS, provider, security-scan, release, payment, or deployment approval.
- Modify provider internals, bypass provider controls, or scrape secrets.
- Start work without a prompt, a command, or a schedule of the owner, or write into a
  session that is in use somewhere else.
- Give a session full access by itself, carry it over to another session, or give it to
  the sessions of a command to all projects.
- Apply planning proposals without review.
- Send a prompt of the owner a second time. In a command to all projects, one that its tool
  gave back unread goes out again, and a turn that failed is followed by "Go on where you
  stopped": twice each, a little later, and then it is the owner's.
- Go on with a command to all projects after a restart, or beyond its rounds, until the
  owner says so. After a restart only two things go on without a click, and the owner can
  switch off each: scheduled prompts, and sessions that wait for a plan to open again.
- Let projects write to each other without end. Also where the owner always allows it, only
  five questions an hour go from one project to another without a click.
- Choose the cloud. It is never the default and never remembered, and where only the words of
  a command ask for it, the plan is shown first.
- Commit, push, merge two lines of work, or delete anything in Git without the owner's
  click. Two things follow from an earlier one: a pull request that they told to repair
  itself sends its commits to its own branch, and a branch that was made for a session goes,
  with its folder, when it has nothing that the project does not have and nobody has used it
  for a week. No other branch is ever deleted, nothing is pushed with force, and changes in
  the project's folder that are not committed are never touched.
- Give a session what strangers wrote on GitHub.
- Write on GitHub in the owner's name, beyond the title and the text of a pull request that
  they saw first, send other messages, or publish artifacts.
- Convert missing, failed, or partial source data into a success or absence
  claim.

## 3. System shape

```mermaid
flowchart LR
    W["Owner's prompts and answers"] <--> G["Live sessions"]
    G <--> T["Installed Codex and Claude Code"]
    T -->|"only where the owner chose it"| Y["The tools' clouds"]
    Y -->|"a branch with commits"| H["GitHub"]
    H --> G
    G -->|"a branch and a folder of its own"| R["The project's repository"]
    R -->|"a pull request, when the owner says so"| H
    T --> U
    G --> O
    A["User-approved folders"] --> D["Bounded discovery adapters"]
    B["Codex supported feed/export"] --> D
    C["Claude supported feed/export"] --> D
    L["Agent loop receipts"] --> D
    D --> O["Append-only observations and evidence"]
    O --> P["Deterministic projection engine"]
    P --> U["Native SwiftUI portfolio"]
    P --> S["Redacted snapshot"]
    S --> M["Bounded read-only MCP"]
    K["Keychain-managed device-only key"] --> E["Encrypted local store"]
    O --> E
    E --> P
```

The source adapters are untrusted observers. The projection engine, rather than
an adapter or model, owns state reconciliation. The UI and MCP server consume
the same projected truth. Live sessions are a path of their own: what a tool says reaches
the page as it is, marked as the tool's words, and only that a session worked and how it
ended becomes an observation.

### Runtime components

| Component | Responsibility | Current milestone |
|---|---|---|
| Repository scanner | Discover Git roots below approved folders without following symlinks | Implemented |
| Git client | Read bounded metadata without invoking repository-defined filters or hooks | Implemented |
| Provider adapters | Normalize supported Codex, Claude, and agent loop events | Bounded Codex/Claude explicit-export adapters, a metadata-only exporter for owner-selected local Codex/Claude Code session folders, in-app conversation session observations, and signed agent loop receipts implemented; provider-issued native fixtures remain an owner gate |
| Identity resolver | Prefer confirmed/path/common-dir evidence; expose uncertain matches as candidates | Durable registry, scan reconciliation, confirmation, and reversible aliases implemented |
| Observation store | Preserve immutable facts, retractions, evidence, source scans, and the durable app checkpoint | Encrypted append-only facts and atomic checkpoint/cursor/scan commits, Keychain lifecycle, backup/restore, and portable recovery kits implemented |
| Projection engine | Reconcile state, freshness, gates, sessions, relationships, and attention | Implemented; owner (manual) gate, blocker, and relationship decisions outrank provider and agent claims |
| Session list | List the sessions of both tools, find each one's project, and tell what waits for the owner | Opt-in (off by default); `claude agents --json` and Codex's app-server for the lists, bounded transcript metadata for closed Claude sessions; titles in memory only |
| Live sessions (`SessionConnection`) | Carry prompts, answers, and settings to a tool, and what it does back, in one form for both | Opt-in (off by default); one Claude Code process per session over streaming JSON, one Codex app-server for all threads; the tools' own permission levels under common names; live-account acceptance by two opt-in tests |
| Command center | Hold the open sessions, the prompt on Home, folder trust, and the owner's choices, and feed the lists first-hand | Conversations in memory only; choices and unsent text in the encrypted checkpoint |
| Sessions in the cloud (`Cloud`) | Let a tool start a session in its maker's cloud, send it more, follow its branch on GitHub, and bring that home | Only after the owner read what leaves this Mac, once for each tool; the tools' own documented commands and the owner's own Git; tested with stand-ins and up to the sign-in of the real tools, not yet in a real cloud ([details](Docs/CLOUD_SESSIONS.md)) |
| Own branches (`Copies`) | Make a branch and a folder for one session, read what is done there, and take it into the project's branch | The owner's own Git, in folders they trust and without hooks. The project's folder only ever moves forward to a commit that is complete, so Git never stands in the middle of a merge there; tested against real repositories |
| Pull requests (`PullRequest`, `GitHubTool`) | Send a branch to GitHub, open a pull request, follow its checks and reviews, give its session what is to be repaired, and merge exactly what the owner saw | GitHub's own program `gh` with the owner's sign-in, which the app never sees; without it, GitHub's page in the browser. Tested with a stand-in, not yet with a real pull request |
| What a project's sessions are told and say (`Context`) | Instructions, what they remember, further folders, scheduled prompts, sessions that wait for a plan, questions between projects, proposals, and tokens by session | In the encrypted checkpoint. Told beside the prompts through the tools' own ways for it; what sessions say comes as lines of their answers, and nothing of it acts without the owner unless they said so |
| The Manager (`ManagerBrief`, `ManagerConversation`, `ReadingOnly`) | One conversation about all projects, or about one: a session that is kept to reading, is told with every message how things stand, and ends its answer with a plan where something is to be done | Opt-in with the sessions (off by default). Each tool keeps it to reading by its own means, and that was tried with both real tools and a made-up model. The texts lie in the tool's store; the encrypted checkpoint has where they are and what the app itself said there |
| Commands to all projects (`Fleet`) | Take the Manager's plan, start a session in each project of it, let it go on in rounds until it is done or needs the owner, and say how far all of it is. The same for one project, cut into pieces that each get a branch of their own | The rules (`Mission`, `FleetPlan`, `MacRoom`) are values without a clock or a tool of their own and are tested as such; how it stands is in the encrypted checkpoint, and nothing goes on by itself after a restart |
| SwiftUI app | Home, sessions, projects, tasks, tokens, manager, attention, evidence, relationships, reports, sources | Detailed truth/evidence/session views, identity actions, owner gate/blocker/relationship decisions recorded as manual observations, bounded imports, continuity previews, source diagnostics, backup, and recovery implemented |
| Snapshot writer | Redact and cap the agent-readable representation | Implemented |
| MCP server | Serve four paginated read-only tools | Implemented |
| AgentRuntime | Readiness of both tools and the conversations under Plans | Opt-in (off by default); planning only: no tools, servers, or hooks, and every request refused |
| TokenUsageProvider | Coherent metrics, reconciliation, attribution | An extra: only a build with the token companion, a separate program that is not part of the open source project, has the Tokens page. Opt-in, loopback, partial/stale coverage |
| ProjectPlanRepository | Atomic goals, tasks, milestones and dependencies | Encrypted additive checkpoint, graph validation, audit history |
| ManagerProposalService | Grounded proposals and selected application | Read-only context scoped to the conversation's project and shown before sending, schema/reference validation, stale-review checks |

## 4. Truth model

Project Control does not use one overloaded “status.” A project projection has
independent dimensions:

- `activity`: dormant, active, waiting, blocked, paused, or finished;
- `deliveryStage`: discovery through release-ready or retired;
- `gateStatus`: go, conditional, no-go, or unknown;
- `blocker`: owner, technical, external, security, release, none, or unknown;
- `sessionLifecycle`: queued, running, needs-input, succeeded, failed,
  cancelled, stale, or unknown;
- `coverage`: complete, partial, failed, unsupported, or not-scanned;
- evidence freshness bound to source revision and dirty-worktree fingerprint,
  which covers the content of changed and untracked files, not only their paths.

An observation is immutable. A correction appends a new observation that
supersedes or retracts an older one. Evidence is also append-only.

### Reconciliation invariants

1. Owner-controlled gates cannot be promoted by an agent claim.
2. Release-ready requires current evidence; a reported stage may be retained
   separately from the effective stage.
3. Evidence for a different revision or dirty fingerprint is stale.
4. A failed source marks its evidence unavailable and live sessions stale.
5. A partial or failed scan revokes absence confirmation.
6. A project is absent only after complete current coverage supports absence.
7. Conflicts remain visible; precedence must be deterministic and testable.
8. Attention items identify the rule and source/evidence IDs that caused them.

### Adapter contract

Each adapter returns a scan envelope:

- stable source ID and adapter schema version;
- scan ID, start/end time, health, and coverage;
- normalized immutable observations;
- evidence references and their binding revision/fingerprint;
- continuation cursor where the provider supports incremental reads;
- warnings for skipped, truncated, inaccessible, or unsupported material.

Adapters must cap items, bytes, duration, and concurrency. They may not emit
`complete` coverage after truncation or an unhandled per-item failure.

## 5. Identity and relationships

Display names and folder names are labels, not identity.

Match priority:

1. user-confirmed mapping;
2. exact normalized workspace path;
3. exact Git common directory;
4. prior path-plus-fingerprint alias;
5. repository fingerprint as a proposed candidate only.

Ambiguous matches are conflicts, not automatic merges. Moving an origin-less
repository therefore requires confirmation unless a stronger stored alias
survives the move.

The relationship graph is deliberately typed:

- project contains workspace;
- workspace contains repository or worktree;
- provider task/session belongs to a workspace or project;
- evidence supports a projection or gate;
- project depends on, supersedes, or is related to another project.

Automatic relationships need direct structural evidence. Semantic similarity
may produce a suggestion but never an automatic merge.

A listed session finds its project in this order:

1. the owner's choice for that session;
2. the owner's choice for its folder;
3. the project whose folder contains the session's folder, innermost first;
4. the only project with the same Git remote;
5. the only project inside the session's folder, because Codex gives a new chat a
   folder of its own and clones into it. This never applies to a folder that
   holds the projects, or to one above it.

If none applies, or two fit equally well, the session is listed as "not in a
project yet". A project named in its title is offered, never assigned.

## 6. Privacy and security

- Default storage is local.
- The user selects every discovery root; symbolic-link roots and traversals are
  rejected.
- Discovery has explicit directory, entry, repository, Git-output, timeout, and
  concurrent-inspection limits.
- Git runs without a shell, with a fixed executable and command set, disabled
  hooks/helpers/lazy fetches, neutralized repository filters, and a deny-write
  sandbox.
- For branches of their own, sessions in the cloud, and pull requests, Git needs the owner's
  files and their own way to GitHub, so it runs with their settings: only in folders they
  trust, without hooks, and for nothing but the branches of those sessions and the one they
  go into.
- What others wrote on GitHub is no order. It is shown as plain text, goes to a session only
  between two marks that its writer cannot have known, and by itself only where its writer
  works on the repository.
- What a session says for this app is untrusted too. Before a note reaches later sessions, a
  question another project, or a proposal a new session, the owner reads it, unless they have
  said for that project that they need not.
- Sensitive database fields use authenticated encryption bound to their table,
  column, row identity, and every plaintext field that changes the encrypted
  value's project, source, revision, trust, timing, or correction semantics.
- The production encryption key must be generated and retained by Keychain. It
  must never be stored beside the database or exported by MCP.
- Only the owner relaxes a gate: provider and agent claims may add a no-go or
  open an owner decision, never clear or downgrade one. Provider imports bind
  only to workspaces Local Git discovered and never create or change identities.
- Snapshots omit local paths and raw transcript text, use opaque UUIDs, and have
  atomic file publication plus an explicit maximum size.
- MCP accepts newline-delimited JSON-RPC only, rejects oversized input, and
  exposes a closed set of read-only, paginated tools.
- Logs and errors must not include prompts, secrets, raw provider records, or
  filesystem paths.

## 7. Primary experience

### Visual language

- white panels on a soft grey canvas; in dark mode, panels a step lighter than it. Every
  page starts under its title at the same margin and stops growing where lines
  would get too long to read;
- a colour means one thing everywhere: amber needs the owner, blue is running,
  green finished, red failed. It never stands alone; a sign or words say the same.
  Counts and "Clean" are no state, so they stay in the text colours;
- every project has a mark, the same in the sidebar, in lists, and on its page: its
  initials on its own tint, a turning ring while a session works there, and a badge
  when one needs the owner. The ring stands still under Reduce Motion;
- Codex and Claude Code have one colour each in charts, checked for colour-blind
  readers on both backgrounds. How busy a day was is shown in four steps of one hue;
- a button says what happens next. Codes and identifiers stay in tooltips and under
  Details;
- in a narrow window nothing that the owner decides with is cut. The buttons of a question
  go on in the next line, the choices of the command line keep their sign and lose their
  words, and a list shows fewer days before it shortens a name. The smallest page is 560
  points wide, and a session beside its side column 332;
- projects that share a name are shown with the folder around each. A tool still
  receives the plain name;
- text from outside, such as names, titles, and branches, is shown with its
  invisible characters made visible. So is everything that can enter a prompt without the
  owner typing it: pasted text, file names, a task, and what one tool hands to the other.

### Home

- the first page, and it says how things stand: the requests that wait, ready to be
  answered there, sessions that work, projects by last activity, next tasks, plan use, and
  sessions without a project;
- what sessions want to ask other projects stands there as well, to be allowed or not, and
  a scheduled prompt that could not run says why;
- at its foot is the command line: all projects or chosen ones, tool, prompt, Return;
- what the owner asks the Manager here has its place until it is put away: its steps while it
  looks, its answer or its plan, and then how far the command is. A click opens the
  conversation;
- a session "needs you" when its tool reports a question or permission request, or
  when its last turn ended and the owner has not seen the result yet;
- every row opens its session here;
- a tool that cannot be read is named with the reason, and its last list never
  claims that something still runs;
- so is a folder that cannot be found or opened. The other folders are still read,
  and its projects show what was last known. Such a scan is partial: it proves no
  project absent.

### The command line

- the same line at the foot of Home, of every project, of every session, and of the Manager, so
  that it never moves. In a conversation it goes on there. Anywhere else it starts one, and says
  in which project and with which tool;
- a prompt needs nothing more than its words. A sign at the start makes something else of
  the line: `/` a command, `!` a command for the owner's own shell, `#` another project.
  `@` names a file, and `$` a skill of Codex. A question mark in the empty line shows the
  signs and the keys;
- the keys are the ones both tools have in a terminal, so that nobody learns them twice.
  Nothing can be reached only by typing: every sign is in the menu of the line, and what a
  command does has a button or a menu item too;
- the app brings the commands that a tool offers only in its own window, and those for
  projects and tasks. They act at once; only those that take a prompt, and `/init`, send
  one. Where the tool knows a command of the same name that does the same, the tool's
  counts;
- a command that needs a choice shows the choices, with what counts now marked. Return never
  runs what only happened to stand first in a list;
- a word about what was done, or why nothing was, stands in the line itself. What was
  typed stays when nothing came of it;
- a command for the shell runs only when the owner presses Return on it, as it would in a
  new Terminal window. It stands with what it printed in the conversation, and it can be
  stopped. The tool hears of it with the next prompt; a chip in the line says so, and a
  click leaves it out;
- in one folder commands run one after another, as in one terminal. One that waits says so
  and can be taken back, and one key lets the one in front go on behind. No command runs
  twice by itself, or in another folder than the one it was meant for;
- a prompt waits for the commands written before it, names the one it waits for, and can go
  at once. So the tool hears how a command ended, and of one that goes on behind it hears
  that later;
- a prompt can go to another project, or to several, while the owner stays where they are.
  The line says where it will go before it goes.

### The Manager

- it stands right below Home, because everything can be run from there: one conversation about
  all projects, with the transcript and the line that every session has. What it looks up is
  shown step by step, and the answer as it is written. Each project has the same on a tab of its
  own;
- nothing is silent. Every message gets an answer, or a line that says why there is none, with
  the one button that helps. Home shows the same on a card for what was asked there;
- it is told with every message how things stand, and it looks into the folders for the rest. It
  only reads. What it wants to have done it hands to the app as a plan, and the owner starts that:
  with the button, with a key, or with the words "start it". Those count for the plan that was
  said last, and not while the Manager still writes. Where the button would ask something first,
  words do not start it, and the plan says why;
- an empty page has a few things to begin with. A click puts the words into the line, and the
  owner sends them;
- the projects that an answer names stand below it, one click away;
- what becomes of a command is said there by the app itself, from the reports of the sessions:
  done, needs you, failed, each with a way to it. These lines have signs of their own, so that
  nobody takes them for the Manager's words;
- the owner's words stay their own. What the app tells the Manager along with them is not shown
  as theirs, and the menu of the page shows all of it;
- planning goals and tasks has a page of its own behind this one, Plans. There the Manager reads
  the plan and nothing else.

### Commands to all projects

- with several projects, Home's line speaks to all of them until the owner chooses some,
  and what they chose stays. `/all` does the same from every page;
- the Manager answers with a plan before anything begins: what it understood, the projects it
  chose, what each is told, and the ones it left out with the reason. Every project it was
  told about stands in one of the two lists. The owner can take projects in and out, change
  the words and the tool, and read exactly what is sent, to the Manager as well. A question
  gets an answer and starts nothing;
- a session finds out by itself what is left to do in its project. It says at the end of
  every turn whether it is done, goes on, or needs the owner, and only that decides what
  comes next. One that twice does nothing, or does not say how far it is, is the owner's;
- the settings are few and stay for the next command: how freely the sessions work, how many
  at once, how many rounds, which tool, and whether a plan is shown first. The default is as
  many at once as fit;
- how many fit is measured, not counted: memory, how busy the processors are, and heat. A
  session that starts makes room for the next one as soon as it works. What waits says for
  what: a place, a sign-in, a plan's limit, another session in the same folder. A tool that
  was too slow to answer has said nothing: it does not count as signed out or too old, and
  is asked again as long as something waits for it;
- where a plan's limit is reached, the work waits until it opens again. What has not begun
  goes to the other tool, unless the owner named one or it runs in the cloud;
- all of it can run in the cloud instead, as far as each project can. The plan says for each
  one where it runs, and why one stays on this Mac. There no limit of this Mac counts, only
  a number that the owner chose. What the sessions did comes home for all projects with one
  click;
- one panel shows the whole command: a bar and a count for each state, then a tile for each
  project with what it does right now. Those that need the owner come first. Its sessions
  are no news of their own, so a hundred of them do not fill the list of what waits;
- what a session cannot decide it asks in a few words, and the owner answers on Home, lets
  it go on without an answer, or leaves it;
- it can be paused, stopped, and gone on with, as a whole and for each project. After a
  restart it waits for the owner's word;
- the Manager of one project can cut a command into pieces that do not need each
  other, and each piece gets a session, on a branch of its own where that can be. The plan is
  shown first, and what the sessions did goes into the project's branch with one click.

### Branches of their own

- beside the tool stands where the next session runs: in the project's folder, on a branch
  of its own, or in the cloud. Where another session works in the folder right now, the line
  offers a branch;
- such a session has a second checkout of the repository in a folder outside of the project,
  so what it does changes nothing there. It begins with the last commit of the open branch,
  and the line says what it does not have: files that are changed and not committed. Files
  that Git ignores come along where the project's `.worktreeinclude` names them;
- above its command line stands what it has done, in commits, files, and lines, and beside
  the conversation every change since the branch began. Then there is one button that says
  what happens: take the work into the branch that is open in the project;
- a window says first what goes in and how, with its own commits or as one. Where both sides
  changed the same places nothing is changed at all, and its session can solve it on its own
  branch. The project's folder never stands in the middle of a merge;
- throwing work away asks first and says what is lost. Before the folder of a branch goes,
  the conversation is safe: it stays in the list, and gets its folder again when the owner
  goes on with it.

### Pull requests

- the same work can go to GitHub instead. A window shows the title and the text, drafted from
  what the session said, the branch it goes into, and who can read it. It also says when
  commits of the project go along that GitHub does not have yet;
- its row stands with the session: the number, the title, and in one line how it stands, from
  "its checks run" to what somebody has to do. The lists show the same as a small sign;
- its session can repair what failed and answer what reviewers want, with one click or by
  itself where the owner said so. After five times in a row it waits for the owner;
- merging shows how, and up to which commit. GitHub refuses it when somebody added something
  since. Where checks still run, GitHub can merge it as soon as its own rules allow;
- without GitHub's program the owner finishes the pull request on GitHub's page, and the app
  says what that program would add.

### What sessions are told, and what they say

- each project has a page, Setup: the owner's instructions for every new session, what the
  sessions remember, the tool, model, and place they start with, further folders they may
  use, scheduled prompts, what goes on by itself, and what each session has used. At its foot
  stands word for word what a new session is told;
- a session that learns something lasting proposes one sentence. It stands on Setup until the
  owner keeps it or not, or is kept at once where they said so;
- what a session proposes to do next stands on the project's page, with the session's own
  words. One click starts it, all of them can start together, each on a branch of its own,
  and one can become a task or a scheduled prompt instead. The owner can also ask for such
  proposals: then a session looks at the project and changes nothing;
- a session can ask another project a question. A card shows the words, who asks, and whom:
  don't allow, always allow, or allow once. The answer goes back to the session that asked;
- these lines are written by the sessions at the end of their answers. The app shows them as
  what they are, and never acts on one that stands in code or in a quotation.

### Prompts at set times

- a prompt can run once at a time, every so many hours, every day, from Monday to Friday, or
  every week, for one project or for all of them through the Manager;
- it runs while the app is open and the Mac is awake, and the app says so where it is
  written. One that was missed runs once when the app is back, or not at all if the owner
  wants that. One whose last run still works is left out, and says so;
- a session that stopped because the plan was used up goes on when it opens again. The page
  says when, and has a button to go on now and one to leave it;
- pausing a project stops what works there, and nothing begins there by itself until the
  owner resumes it. What they write themselves still goes out.

### Sessions in the cloud

- beside the tool stands where the next session runs. It says "This Mac" until the owner
  changes it, and says so again after each prompt;
- before the first session of each tool a window says what leaves this Mac, to whom, and that
  the owner's plan pays. No button there is chosen in advance;
- the permission can be taken back in Settings. From then on nothing goes out there, also not
  what would go on by itself: it waits, says so, and the window can be opened again from there;
- what the cloud will not have, because it is only on this Mac, stands above the line before
  the prompt goes out: commits that are not pushed, and changed files;
- such a session stands beside the others in its project and in every list, with a small
  cloud. Its page shows what it was told, the commits it made with what they say, the changed
  files, and, for Codex, its steps;
- the page never claims to know more than it does. A session without news for hours is no
  longer shown as working, a start that nobody can confirm says so, and nothing is sent
  twice to find out;
- what a tool offers only in its own window has a button that opens it there;
- its work comes home as a branch, and is opened only where nothing of the owner's could get
  lost. The page says what was done, or why the files stayed as they are.

### Sessions

- one page for both tools, and for a new, a running, and an old session alike: the
  conversation above, the command line below. What waits for an answer stands right
  above it;
- a prompt leaves the field and stands in the conversation at once, with its state: sent,
  waiting, or not delivered. One that did not reach the tool comes back to the owner;
- as long as a prompt waits, the session is not at rest: it is not told as finished, and
  its task does not go to Review;
- a prompt stands where the tool read it: behind all that was said and done by then, and
  ahead of what came of it. Until then it stands at the end and says when it is read. It
  can be taken back as long as the tool can give it back, and only then is that offered;
- steps are folded into a line that names what was done, and unfold to the command with
  its output or the file with its change. The answer is what stands out. One key shows
  every step, for an owner who wants to watch;
- a search looks in everything that was said and done, also in what is folded, and opens
  what it finds. It says when an older part of the conversation is not loaded yet;
- a session that was begun from a task asks above the line, once it has worked: is it
  done? Then it offers the next one. No other session has that line;
- the choices that matter for the next prompt stand under it: how freely the session
  works, the model, and how long it thinks. The same five words mean the same in both
  tools, and the menu says what the tool makes of them;
- a request shows exactly what would happen before the buttons that decide it. Allowing
  once is the main button; anything that lasts names what it covers. A request that needs
  care has no key that allows it;
- a session that is in use elsewhere can be read but not written to. The page says where
  it runs, and offers to show it, to copy it, or, where that is safe, to move it here;
- a missing sign-in is settled where it shows. A window comes up over the page, as in the
  tools' own consoles, but the browser opens only with a click. A prompt that waits for it
  goes out afterwards. One that the tool turned down is back in the field, because nothing
  is sent twice by itself. The window comes up by itself only after something the owner
  has just done, or over the session they are looking at; otherwise a card on the session
  and a line on Home ask. A cloud can turn down a sign-in that is good on this Mac: then only
  what goes there waits;
- an earlier prompt can be changed and tried again. That opens a copy which ends right
  before it and says that files stay as they are. The session itself is never cut, and
  where the tool has no such place the page says so instead of choosing another one.

### Sidebar and keys

- the sidebar is the list of projects. Below a project's name stands the task that runs in
  it or waits for the owner, in the words of its session's title, and beside it for how
  long. With several tasks there is a line for each, up to three. Where nothing goes on
  there is only the name: no counts, no branch, no tool;
- every project stands there once: first those that need the owner, then those where
  something works, then the others, the one worked on last at the top, or by name. One
  where nothing happened for two weeks waits behind "All projects", unless it is pinned,
  open, or has open tasks;
- a click goes to what the row says: to the task, or where nothing goes on to where the
  owner left the project;
- sessions that work outside every project stand there too, by their folder;
- the pages that are no project stand in one line at the foot;
- everything the owner does often has a key, and Command-K finds every session, project,
  and page by a few letters. The keys of the window are all in the menu bar.

### Evidence

- source health and coverage banner;
- project counts by activity, gate, and delivery stage;
- P1/P2 attention queue with rule explanations;
- stale/partial/failed coverage always visible above positive summaries.

### Projects

- searchable list, most recently active first, with branch, how busy each of the
  last 14 days was (30 where there is room, 7 where there is little, so that names stay
  whole), uncommitted files, and last activity;
- a project is one place with a line of tabs: Overview, the sessions at hand there, Setup,
  and Evidence. The line stands above each of them, so going from one to the next moves
  nothing. A tab keeps its place whatever happens in it, and a new one comes last;
- Overview shows its goal, what its sessions ask and propose, branch and distance from the
  remote, sessions from both tools, new commits, and tasks, with the command line at the
  foot. Source timeline, evidence, delivery stage, gate, blocker, and identity confidence
  are on Evidence;
- its sessions stand in groups, by what comes next: ready for review, waiting for the owner,
  working, on its way in on GitHub, idle, and resolved. A session moves by itself: into
  review when its branch has work that the project does not have, and to resolved when that
  went in, or after a week in which nobody needed it. The owner can say so sooner, and open
  it again;
- what can be done with a project is in one menu, the same wherever it is listed: a new
  session or task, its goal, its name here, pinned or hidden, and its folder in the Finder,
  a terminal, or an editor;
- no completion percentage unless a source provides a defined denominator.

### Attention

- grouped by owner decision, release no-go, source unavailable, and stale
  evidence; items about the age of Project Control's own data are kept apart and
  never counted as waiting for the owner;
- every item links back to its rule and evidence;
- resolving an item records a manual observation rather than deleting history.

### Relationships

- project/workspace/session graph;
- uncertain links shown as proposals;
- merge confirmation shows both identities and the reversible alias result.

### Sources and reports

- per-source connection, last success, current coverage, cursor, warnings, and
  retention scope;
- reports distinguish observed facts, provider claims, manual assertions, and
  unknowns.

## 8. Delivery plan and acceptance gates

### Milestone 1 — local evidence foundation

Scope:

- bounded approved-root/Git discovery;
- observation, evidence, projection, and attention domain;
- encrypted append-only store primitives;
- native portfolio shell;
- redacted snapshot and read-only MCP.

Acceptance:

- all deterministic unit/integration tests pass;
- malicious Git filters cannot execute;
- partial/full scan failures preserve facts but invalidate freshness/absence;
- ciphertext swaps and tampering fail authentication;
- scanner, snapshot, pagination, and stdin limits are proven by boundary tests;
- Git-output, Git-timeout, and app concurrent-inspection limits are enforced in
  code and proven by dedicated integration tests.

### Milestone 2 — durable local application

Scope:

- Keychain key creation/retrieval and explicit recovery behavior;
- database migration, startup hydration, and atomic projection refresh;
- persisted identity registry, aliases, approved roots, source cursors, and
  retention settings;
- complete native views and accessibility identifiers.

Acceptance:

- relaunch preserves state without leaking plaintext;
- missing/corrupt keys fail closed with an actionable recovery screen;
- moved/linked repositories follow the identity policy;
- migration, crash recovery, backup, and restore tests pass.

### Milestone 3 — Codex and Claude passive adapters

Scope:

- supported authenticated API, connector, or explicit export ingestion;
- capability discovery and versioned parsers;
- task/session mapping, cursoring, bounded backfill, and source diagnostics;
- no provider-store mutation.

Acceptance:

- contract fixtures cover schema drift, truncation, duplicate events, clock
  skew, revocation, logout, partial permissions, and provider outage;
- a failed adapter cannot erase or freshen prior state;
- raw transcript content is excluded unless the user explicitly opts in.

### Milestone 4 — Agent loop receipts and continuity

Scope:

- signed/structured receipt ingestion;
- context-complete task selection suggestions;
- handoff package preview and copy/open actions behind confirmation;
- cross-provider session continuity view.

Acceptance:

- receipts bind to exact project/revision evidence;
- suggestions are explainable and never auto-dispatched;
- owner, security, external, and release gates remain closed without explicit
  evidence and authorization.

### Milestone 5 — release hardening

Scope:

- full UI automation and accessibility audit;
- performance/soak testing on a representative large portfolio;
- signed/notarized packaging, privacy review, support/export tooling.

Acceptance:

- full Xcode build/test, signing, notarization, and clean-machine smoke pass;
- supported macOS versions and upgrade/rollback behavior are proven;
- threat model and independent security review have no unresolved release
  blockers.

## 9. Current readiness

The repository now contains the repo-local implementation for Milestones 1–4
and the executable/documented release-hardening gates for Milestone 5. The live
app commits immutable observations, evidence, and source-scan audits together
with its checkpoint and cursors; reconciles durable workspace identities;
revalidates saved freshness at launch; and keeps absent or unreadable projects
visible without inventing state. Missing or invalid device-only Keychain
material fails closed. A separately stored 256-bit recovery code and portable
recovery kit can authenticate, stage, fully validate, and recover both the
encrypted database and application key without overwriting an unvalidated
store.

Codex and Claude integration is deliberately an explicit, bounded, versioned
Project Control export contract. Receipts of an agent loop are accepted only as bounded
Ed25519-signed receipts from explicitly confirmed keys, bound to current Git
evidence. Provider claims cannot clear owner/security/external/release gates;
continuity suggestions and redacted handoffs are preview/copy/open flows and
never dispatch work automatically. The deterministic suite covers schema
drift, authorization states, replay/collisions, clock skew, partial failure,
identity movement, store migration/tampering, portable recovery, and bounded
source behavior.

Production signing keys follow the owner's chosen model, specified in
[Signing keys of an agent loop](Docs/AGENT_LOOP_KEYS.md): one Keychain-held signing
key per install, explicit owner trust after a fingerprint comparison, and
scheduled rotation with an overlap period followed by sticky revocation.

This implementation status is not a release receipt. Provider-issued native
fixtures and authentication evidence, a signer that implements
that key protocol and a live rotation run, representative owner-approved
portfolio data, full-Xcode UI and
accessibility evidence, supported clean-machine testing, independent review,
Developer ID credentials, and an accepted notarization response are external
Milestone 3–5 acceptance gates. The release workflow must attach those actual
artifacts to an exact revision; it must not infer them from local unit tests or
ad-hoc packaging.
