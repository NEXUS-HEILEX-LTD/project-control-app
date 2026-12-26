# Project Control

Project Control is a macOS app to work with Codex and Claude Code in one place. You
write your prompts there, for any project and to either tool, watch the work, answer
its questions, and go on with any earlier session. One sentence can also go to all your
projects at once, and any number of sessions can work on one project, each on a branch of its
own. It runs the tools you installed, with your own sign-in and your own settings, and keeps
your projects and tasks beside them.

Project Control is open source under the [MIT License](LICENSE). It is an independent project,
neither made nor endorsed by OpenAI or Anthropic. Codex, Claude, and Claude Code are names of
their products.

## See how it works

[![The video: one app for all your Claude Code and Codex projects](Docs/Images/how-to-video.jpg)](https://nexus-heilex-ltd.github.io/project-control-app/)

The [video](https://nexus-heilex-ltd.github.io/project-control-app/) shows in under two
minutes how to use it, and the page has the same steps to read. It was made with 0.3.0; what
came after that is in the [release notes](Docs/RELEASE_NOTES_v0.4.0.md).

## What you see

- **A Manager for all projects.** Write to it as you would to a session: "Which of my projects
  have to do with maps?", "What needs me today?" It looks into the folders of your projects. You
  see what it opens, and its answer as it is written. It only reads, and changes nothing.
- **One command for all projects.** Tell the Manager what you want to have done, such as "Finish
  all projects that have not reached their first release". It shows you which projects it means,
  and why it leaves the others out. You start that with one key, and each of those projects gets
  a session that works until it is done or needs you: as many at the same time as your Mac has
  room for. One panel shows how far each of them is.
- **Several sessions on one project.** Give each a branch and a folder of its own, and none gets
  in the way of another. You see what it did, and take that into your project with one click, or
  send it to GitHub as a pull request. The app follows that until it is merged: it shows checks
  and reviews, and the session can repair what fails, also by itself.
- **A project is set up once.** Write down what every session there should keep to, and what it
  should know. Sessions propose what is worth remembering and what could be done next, and ask
  another project of yours when they need something from it. You decide with one click.
- **At set times, if you want.** A prompt can run every morning, every Monday, or once tonight,
  while the app is open and your Mac is awake. A session that stops because your plan is used
  up goes on by itself when it opens again.
- **In the cloud, if you want.** Where the line says "This Mac" you can choose the cloud of
  Claude Code or Codex instead, for one prompt or for a command to all projects. That work
  goes on while your Mac sleeps, and as much of it at the same time as your plan allows. You
  follow and answer it here, and it comes home as a branch with one click. It needs projects
  on GitHub. Before the first time the app says what leaves your Mac.
- The **sidebar** lists your projects, and below each name the task that runs there now or
  waits for you. A click goes to it. Projects that need you stand first.
- **One command line** stands at the foot of Home, of every project, and of every session.
  Write what should be done, and Codex or Claude Code does it. `/` opens the commands, `!`
  runs one in your own shell, `#` sends the prompt to another project, `/all` to every
  project, `@` names a file, and `?` shows all of that. The keys are the ones you know from
  the tools in a terminal.
- **Home** shows how things stand: the questions that wait for you, ready to be answered,
  the sessions that are working, and your projects, most recently active first, with
  branch, uncommitted files, and how busy each of the last days was.
- **A session** shows the whole conversation: answers as they are written, each
  command and file change, the plan, and the changed files. You choose the model, how
  long it thinks, and how freely it works, send pictures and files along, add something
  while it works, stop it, search what was said and done, change an earlier prompt and try
  again in a copy, and continue in the other tool with what was said so far.
- **Any earlier session** of either tool opens the same way, also those you began in
  a terminal or in the Codex app.
- **A project** is one place with tabs: its sessions side by side, sorted by what comes next,
  from "Ready for review" to "Resolved"; its Git state; its open tasks; and its setup. A task
  starts in either tool with one click or with `/next`, and its session asks whether it is done.
- Command-K finds any project, session, or page. The **menu bar** shows how many sessions
  wait for you and opens them.

Open the app and press **Connect**. If you are not signed in to a tool yet, a window
comes up to do that in your browser. Then add the folders your projects live in: the
app offers the ones your sessions ran in.
The [workspace guide](Docs/PERSONAL_WORKSPACE.md) explains the rest.

## What it contains

- live sessions with both tools through their documented interfaces: Claude Code's
  streaming JSON and Codex's app-server;
- a Manager for all projects and one for each: a conversation that looks into their folders,
  answers, and hands out the work, to one session or in pieces to several;
- commands to all projects: a plan you can read and change first, then a session in each
  project it covers, which goes on in rounds that you can count, pause, and end;
- branches and folders of their own for sessions, made with your own Git, and pull requests
  through GitHub's program `gh`, where you have it;
- instructions, a memory, further folders, and scheduled prompts for each project, questions
  between projects, and the tokens that each session used here;
- sessions in the clouds of both tools, through the tools' own commands, followed and
  brought home through GitHub;
- one list of all Codex and Claude Code sessions, matched to projects by folder, Git
  remote, or your own one-time choice;
- evidence-backed project state instead of invented completion percentages;
- read-only repository discovery and source health;
- append-only observations with deterministic projections;
- strict separation between activity, delivery stage, gates, and session state;
- a native SwiftUI portfolio shell;
- persisted identity proposals and reversible confirmations;
- owner gate, blocker, and project-to-project relationship decisions, each
  recorded as an immutable manual observation that provider and agent claims
  cannot override;
- bounded Codex and Claude explicit-export ingestion;
- verification of signed receipts from an agent loop (a tool that runs coding agents
  in rounds), and continuity/handoff previews;
- a bounded, read-only MCP surface for agent access;
- goals, priorities, milestones, tasks, subtasks, dependencies, due dates,
  estimates, and acceptance criteria in list and board views;
- read-only AI planning with reviewed, revision-checked proposal application.

One page is an extra. Tokens, with what your sessions used per project and day, needs the token
companion: a separate program with a license of its own, which is not part of the open source
project. A build without it leaves the page out, and everything else is the same.

Two switches in Settings decide whether Project Control starts Codex or Claude
Code. Both are off by default, and "Connect" on Home turns on both:

- **Show my Codex and Claude Code sessions** asks the installed tools for their
  session lists. It sends no prompt and starts no work.
- **Work in them here** runs the two tools when you send or have scheduled something, and the
  Manager when you ask it or give it a command.

While both are off, Project Control does not look for, check, or start either tool.

The decision-complete product boundary, truth model, operating zones, security
invariants, and staged acceptance gates are in [DESIGN.md](DESIGN.md).

Read the [personal workspace guide](Docs/PERSONAL_WORKSPACE.md) for onboarding,
engine requirements, session limits, monitoring behavior, and acceptance checks.
Work begins with a prompt or a command of yours, at once or at the time you set, and never
because a planning proposal was applied. A session started for a task moves it to Review when its turn is finished; you
decide when it is Done. Public MCP remains read-only.

## Install

You need macOS 15 or newer, and Codex, Claude Code, or both.

**Download it:** take the `.zip` file from the [latest release](../../releases/latest), unzip
it, and move the app to Applications. It is not signed with an Apple Developer ID, so macOS
refuses to open it the first time: choose **Open Anyway** in System Settings → Privacy &
Security.

**Or build it yourself,** with Xcode 26 or its Command Line Tools, in a copy of this repository:

```sh
./Scripts/build-app.sh release
open .build/ProjectControl.app
```

To keep it, move `.build/ProjectControl.app` to Applications. An app you built yourself opens
at once. The [release notes](Docs/RELEASE_NOTES_v0.4.0.md) say what is new and what is still
open.

## Local development

[CONTRIBUTING.md](CONTRIBUTING.md) says what a change has to keep to.

```sh
swift build
./Scripts/verify-static.sh
./Scripts/test.sh
./Scripts/build-app.sh
./Scripts/smoke-app.sh
./Scripts/verify-app-bundle.sh
./Scripts/smoke-workspace.sh
open .build/ProjectControl.app
```

The smoke scripts bring the app to the front. Set `PROJECT_CONTROL_SMOKE_HIDDEN=1`
to run them hidden in the background instead.

`Scripts/test.sh` supplies the Swift Testing search paths needed by Apple's
standalone Command Line Tools and otherwise delegates directly to `swift test`.
In an already-sandboxed build environment that rejects SwiftPM's nested
sandbox, pass `--disable-sandbox` to both `Scripts/test.sh` and
`Scripts/verify-static.sh`, and to `Scripts/build-app.sh` when building a local
bundle; the default local and CI behavior remains sandboxed.

`Scripts/build-app.sh` packages the app and the public MCP helper, with the privacy
manifest and the hardened runtime. It uses an ad-hoc signature by default; setting a
real identity is reserved for the credentialed release workflow. Where
`Resources/TokenCompanion` holds a token companion, it packages that too, with a pinned
standalone Python runtime: the first build downloads checksum-pinned archives from
official `astral-sh/python-build-standalone` releases, and later builds reuse `.build`
caches. Set `PROJECT_CONTROL_PYTHON_RUNTIME` to a reviewed relocatable installation to
use an existing runtime. To give the app to someone else, build it with
`./Scripts/build-app.sh release`: a debug build contains the path of your folder,
and with it the name of your account. Binary distributions include the reviewed
[third-party notices](THIRD_PARTY_NOTICES.md), and the static gate fails if the
resolved dependency set or GRDB version no longer matches that notice.

## Release and operations

- [Sessions in the cloud](Docs/CLOUD_SESSIONS.md): how they work, what leaves your Mac, and
  what the tools do not offer
- [Release checklist](Docs/RELEASE_CHECKLIST.md)
- [Privacy and data handling](Docs/PRIVACY.md)
- [Security policy](SECURITY.md) and [threat model](Docs/THREAT_MODEL.md)
- [Support, recovery, and export](Docs/SUPPORT_RECOVERY_AND_EXPORT.md)
- [Upgrade and rollback](Docs/UPGRADE_AND_ROLLBACK.md)
- [Accessibility verification](Docs/ACCESSIBILITY.md)
- [Performance and soak verification](Docs/PERFORMANCE.md)

The release workflow produces a universal Developer ID-signed, notarized,
stapled archive and actual Apple/checksum metadata only when protected external
credentials are supplied and every verification succeeds. It never invents a
notarization result or publishes a release.

## Current readiness boundary

The repository contains the repo-local implementation scope for the evidence,
durability, passive-provider, agent loop, continuity, and release-hardening
milestones. That does not by itself make a release-ready product. Acceptance is
bound to the exact revision and requires the deterministic suite, full-Xcode
build, packaged UI/MCP smoke, representative soak, migration/recovery proof,
privacy/accessibility/security review, signing, notarization, and fresh-machine
matrix in the release checklist.

The SwiftUI scan path now commits approved roots, project projections, source
state, cursors, retention settings, and identity-registry data to an encrypted
SQLite checkpoint before publishing refreshed UI state. The database key is a
non-synchronizing login-keychain item; a missing or corrupt key locks the
app instead of replacing the key or database. Every section has a
stable accessibility identifier, and the bundled-app smoke uses an isolated
temporary database and Keychain item to require persistence-ready first-launch
and relaunch checkpoints. The Accessibility gate additionally exercises
keyboard section commands, identity decisions, bounded imports and errors,
agent loop trust, backup/restore, locked storage, portable recovery, and a
post-recovery relaunch using only generated temporary state. UI-smoke launches
also redirect agent-snapshot publication beside the temporary database, so they
cannot replace the user's normal MCP snapshot. The packaged workspace smoke
uses stand-ins for both tools and synthetic transcripts to exercise live sessions,
permission requests, stopping, tasks that reach Review, a command to all projects on this Mac
and in the cloud, manager proposals, token counts where the build has the companion, and
encrypted relaunch. It does not
submit real provider prompts, reach a real cloud, or scan personal provider history.

Real signed-in sessions with both tools and going on with earlier ones on the owner's Mac
remain required for the acceptance gate; two opt-in
tests do the first two (see the workspace guide). Sessions in the real clouds and real pull
requests have not been tried yet; [the list](Docs/CLOUD_SESSIONS.md#not-proven-yet) says what a
check of the clouds has to show. Both tools must be installed. You
sign in to them from the app or with their own commands, always through the tool
itself and in your browser; the app does not silently substitute API billing.

Local code and tests cannot substitute for provider-issued Codex/Claude fixtures
and authentication states, an agent loop signer that implements the
[key issuance and rotation spec](Docs/AGENT_LOOP_KEYS.md),
Developer Program credentials, an accepted Apple notarization response,
supported clean machines, representative owner-approved data, or independent
privacy/security/accessibility review. Those stay explicit no-go gates until
their actual receipts are attached. Developer bundles are ad-hoc signed, so a
rebuild changes the code identity the Keychain item trusts. Opening the app asks
macOS for no authentication UI (a non-interactive `LAContext` plus Keychain's skip
option); where macOS honors that for the login-keychain item, a rebuilt app says that
the records are locked instead of prompting. Choose **Let macOS ask…** there, enter
the password macOS asks for, and click Always Allow.
