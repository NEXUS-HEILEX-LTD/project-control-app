# Sessions in the cloud

A session usually runs on this Mac: it works with the files as they are here, and stops
when Project Control quits. It can also run **in the cloud**, on the computers of
Anthropic (Claude Code) or OpenAI (Codex). Then it goes on while this Mac sleeps or is
off, and no limit of this Mac counts for it.

This Mac stays the default. You choose the cloud yourself, each time: for one prompt, for one
command, or for a prompt that you schedule.

## Before the first one

1. Allow Project Control to work in sessions ("Connect"), and sign in to the tool.
2. The project needs a Git repository whose `origin` is on github.com. The cloud takes the
   files from there, and brings its work back there.
3. Connect GitHub to the maker of the tool, once:
   [Anthropic](https://claude.ai/connect-github) or
   [OpenAI](https://chatgpt.com/codex/settings/environments).
4. Trust the project's folder. Claude Code keeps a list of its own and asks only in a
   terminal; Project Control says so and opens it there.

The command line says what is missing, with a button that helps.

## Start one

In the command line of Home or of a project, choose **In the cloud** where it says
**This Mac**. A new, empty session has the same choice. Above the line stands what the
cloud will not have, because it is only on this Mac: commits that are not pushed, and
changed files. Write what should be done, and press Return.

One prompt can go to several projects and to both tools. Pictures cannot go there from
here. After the prompt has gone out, the choice is what it was before: "This Mac" or "Own
branch". `/cloud` does the same from the keys.

A prompt that you [schedule](PERSONAL_WORKSPACE.md#at-set-times) can run in the cloud as well.
It goes out while Project Control is open and your Mac is awake, and then it needs neither.

## A command to all projects

A command to all projects can run in the cloud as well. Choose **In the cloud** in the line on
Home or in the plan, or say it in the command: "Finish all projects that have not reached
their first release, in the cloud". When only the words of the command say so, you see the plan
first, also where plans start at once.

- **Where each project runs** stands in its row of the plan. One that cannot run there stays on
  this Mac, and its row says why, with a button that helps. A row also says when the cloud
  would work without your last changes, because they are only here. You can choose for each.
- **As many as you like.** No limit of this Mac counts, because it only starts them: up to 16
  at the same time, and the next ones when those have begun. A number of sessions that you
  chose counts for both places together. How many your plan allows, its maker decides.
- **They go on in rounds** as on this Mac, up to the number you chose: when a session says
  `STATUS: GO ON`, Project Control answers "Go on". That needs the app. While it is closed, or
  this Mac sleeps, every session works to the end of its turn and then waits. After a restart
  nothing goes out until you press "Go on".
- **What needs you** comes to Home, with a field for the answer. What you say on the page of
  the tool counts as well.
- **Stop all** ends sessions of Codex. Claude Code lets nobody stop one from here, so its
  sessions are told to stop, and do so when they read that.
- **Open them here** brings the branches of all projects home at once. Where you have work that
  is not committed, the files stay as they are and the branch is made beside them.

## What leaves this Mac

Before the first session of each tool the app shows this, and asks. You can read it again,
and take the permission back, in Settings, or under "What leaves this Mac…" in the same menu.
Then what runs there goes on to the end of its turn, and nothing more goes there: no prompt,
no answer, and no round of a command, before you are asked again. You can still stop what runs. Restoring a
backup takes the permission back as well.

- **Your prompt** goes to the maker of the tool, with a few lines from Project Control:
  which branch the session uses, and how it says how far it is. Where you have written
  instructions for the project, or its sessions remember something, that goes along.
- **The project's files** come from GitHub: the whole repository, not only what a session
  reads. What is only on this Mac stays here.
- **Claude Code can also send the repository from this Mac** where Anthropic cannot read it
  on GitHub. That is off until you allow it. Then every branch goes along with its history,
  and changes to files that Git knows, also those that are not committed. On a Mac, such
  changes stay here in files that are named like keys or passwords; their last committed
  version goes along.
- **Your plan pays.** A session in the cloud uses the limits of your plan, and several at
  once use them up faster. In Codex, such work may use more of them than work on this Mac.
- **Everyone who can read the repository** can read the branch, its commits, and what the
  session writes in them.

While Claude Code begins a session, your prompt stands in its command line for some
seconds, where other programs of your account could read it. Its own way to start one asks
for that.

Project Control keeps on this Mac, in its encrypted checkpoint: the name of the project's
repository, the branch, the title, the state, the last words of the session, its ID, and how its
pull request stands.
A prompt that did not go out is kept there until it does. The conversation itself is only in
memory, and gone when the app quits.

## Follow it

A session in the cloud stands in its project beside the others, with a small cloud, and
counts in Home, in the sidebar, and in the menu bar.

No tool lets another program read such a session. So Project Control asks it to push its
branch after every step that is worth seeing, and looks there with your own Git: about once
a minute while it works, every ten minutes while it waits for you, in the hour after it
finished, or after hours without news, and when you come back to the app. The last commit
message says how far it is:

| The commit says | The app shows |
| --- | --- |
| `STATUS: DONE` | Finished |
| `STATUS: GO ON` | It can go on. One click says so |
| `STATUS: NEEDS ME` | It needs you, and what it says |
| nothing of that | It works |

Codex also tells what it does, step by step, as long as Project Control is open. For that it
keeps one small program running on this Mac for each session that works; Claude Code needs none
once a session has begun. After you closed the app, or when that line breaks, Project Control
goes by the commits for Codex too, beginning with the last one.

After three hours without a sign, the session no longer counts as working and comes up once
under "Needs you". Whether it still runs stands on its page.

| | Claude Code | Codex |
| --- | --- | --- |
| Answer it | Yes, also while it works | Yes, when a turn is over |
| Stop it | On its page. From here you can only tell it to stop | Yes, as long as Project Control has been open since the turn began. Otherwise in Terminal |
| Open it | Its own page in the browser | Codex on the web, or the session itself in Terminal |

"Mark as over" and "Take it off the list" change only this list. The session goes on, and
still uses your plan.

## Bring it home

- **Open it here** fetches the branch and opens it in the project. If you have work that is
  not committed, if another session works in the project, or if Git is in the middle of
  something, your files stay as they are and only the branch is made.
- **Only fetch the branch** makes the branch and changes nothing else.
- **Pull request…** opens one for its branch, and shows from then on how it stands. Its session
  can repair what fails, with a click or by itself. In the cloud a session pushes its own
  commits. It works as for a session on this Mac; the
  [workspace guide](PERSONAL_WORKSPACE.md#pull-requests) has all of it. Without GitHub's program
  `gh` you finish the pull request on GitHub's page.
- **Bring the conversation to Terminal** (Claude Code) runs `claude --teleport` there. It
  needs a project without uncommitted changes.
- **Continue on this Mac…** opens a new session here with a first prompt about the branch.
  You read it and send it.

For a session in the cloud Project Control commits nothing, pushes nothing, and deletes
nothing. It opens and merges a pull request only by your click. It moves a branch of yours only
forward, and only one that has no commits of its own.

## If something goes wrong

- **It did not begin.** The tool's own words stand on the page, and your prompt is kept. Send
  it again, or run it on this Mac instead.
- **The cloud wants a sign-in.** It can ask for a new one although the tool works on this Mac.
  A window offers it, and what waits for it goes out afterwards. Until then, what runs on
  this Mac goes on.
- **Perhaps it did not begin.** The connection broke, or the app was closed at that moment.
  Project Control never sends a prompt twice by itself. Look whether the session is there.
  If it is, paste the address of its page; if not, send it again.
- **GitHub could not be read.** Git's own words say why. Nothing asks for a password: your
  Git has to reach the repository by itself, as it does in a terminal.

## What the tools do not offer

Checked with Claude Code 2.1.358 and Codex 0.179.0. Where a page only leaves a way out, the
table says "not described".

| Not possible | Source |
| --- | --- |
| Start a Claude session in the cloud without a terminal. Project Control gives Claude Code a terminal that nobody sees | [Headless mode](https://code.claude.com/docs/en/headless), and the installed tool |
| List, read, or stop Claude's cloud sessions from another program: not described. `claude agents --json` lists only those of this Mac | [Agent view](https://code.claude.com/docs/en/agent-view#list-sessions-as-json), [Claude Code on the web](https://code.claude.com/docs/en/claude-code-on-the-web) |
| Move a session of the command line from this Mac to the cloud | [Claude Code on the web](https://code.claude.com/docs/en/claude-code-on-the-web) |
| Reach Claude's Projects, with their coordinator and threads, from another program: not described. They live on claude.ai/code and in Claude's own apps | [Projects](https://code.claude.com/docs/en/claude-projects) |
| Read a cloud session of Codex without sending it something, or open one by its address | [Source of Codex 0.179.0](https://github.com/openai/codex/tree/rust-v0.179.0/codex-rs/exec/src) |
| Get work back from GitLab or Bitbucket with Claude Code | [Claude Code on the web](https://code.claude.com/docs/en/claude-code-on-the-web) |

What Project Control uses instead, all of it official:

| Way | Source |
| --- | --- |
| `claude --cloud "task"` | [Claude Code on the web](https://code.claude.com/docs/en/claude-code-on-the-web) |
| `claude -p --cloud <ID> --output-format json` | [Headless mode](https://code.claude.com/docs/en/headless) |
| `claude --teleport <ID>` | [Claude Code on the web](https://code.claude.com/docs/en/claude-code-on-the-web) |
| `CLAUDE_CODE_DISABLE_FEATURE_FLAGS=1`, so that no repository is sent from this Mac | [Environment variables](https://code.claude.com/docs/en/env-vars#features-that-need-feature-flag-fetching) |
| `codex exec --cloud --json`, `codex exec resume --cloud --json <ID>`, `codex resume --cloud <ID>` | `codex --help` and `codex exec --help`; [source](https://github.com/openai/codex/tree/rust-v0.179.0/codex-rs/exec/src). OpenAI's pages about [Codex Cloud](https://learn.chatgpt.com/docs/cloud) do not describe these options |
| `git ls-remote`, `git fetch`, `git branch`, `git switch`, `git merge --ff-only` | Git |
| `gh pr create`, `gh pr view`, `gh pr merge`, and the like, for pull requests | [GitHub's program](https://cli.github.com/manual/) |

The app uses no other interface of the makers, reads no sign-in of the tools, and scrapes no
page.

## How it is built

- `Sources/ProjectControlCore/Cloud/`: what a project has for a cloud (`CloudPlace`), what
  is stored (`CloudSession`, `CloudState`), what a session is told (`CloudBrief`), the ways
  into both clouds (`ClaudeCloud`, `CodexCloud`, `TerminalRun`), and Git (`CloudGit`).
- `Sources/ProjectControlApp/`: `CloudCenter` starts, follows, answers, stops, and brings
  home. `CloudDesk` is the choice in the command line and the window about what leaves this
  Mac, `CloudPage` the page, `CloudMarks` the signs and menus. `FleetCloud` lets the sessions
  of a command to all projects run there. `PullCenter` follows their pull requests, with those of
  sessions on this Mac.
- Git for the cloud runs only in folders you trust, because it uses the project's own Git
  settings. No hook runs, and the `ext::` transport is off.

`Tests/RuntimeFixtures/cloud-engine.py` plays both clouds, and a folder of the test plays
GitHub. No test uses the network, a sign-in, or a browser. With
`PROJECT_CONTROL_LIVE_OFFLINE=1`, `CloudToolOfflineTests` runs the installed tools without a
network, a Keychain, and settings, up to the point where they ask for a sign-in.

## Not proven yet

No session has begun in a real cloud from this app. The stand-in follows the documentation
and the source; what the tools print there is partly a guess. If a guess is wrong, a session
stands as "Perhaps it did not begin" or "No news for hours", with the tool's own words, and
nothing is sent twice.

A check with real accounts needs both sign-ins, GitHub connected to both makers, a small
test repository, and some of the plan. It has to show:

1. `claude --cloud` prints the address or the ID of the session, and the session goes on
   after Project Control closes the terminal.
2. It also begins with `CLAUDE_CODE_DISABLE_FEATURE_FLAGS=1`, and says something plain where
   Anthropic cannot read the repository.
3. Both clouds may push the branch, use its name, and write the STATUS line.
4. A message to a Claude session arrives, and it is read while the session works.
5. `claude --teleport` with the ID opens the conversation in the project.
6. `codex exec --cloud --json` prints the events that the source names, the session goes on
   after Project Control quits, and "Stop" ends its turn.
7. Codex begins with the branch that was open here, although its cloud checks out the main
   branch.
