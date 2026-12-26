# Project Control 0.3.0

Released on 2026-12-26, build 3. These are the changes since 0.2.0, the last version before
Project Control became open source.

## Install

Download `ProjectControl-0.3.0-macOS.zip` from the release page, unzip it, and move the app
to Applications. It runs on macOS 15 and newer, on Apple Silicon and Intel. Codex, Claude
Code, or both must be installed. A [video](https://nexus-heilex-ltd.github.io/project-control-app/)
shows the first steps in under two minutes.

The app is not signed with an Apple Developer ID and not notarized, so macOS refuses to open
it the first time. Choose **Open Anyway** in System Settings → Privacy & Security.
`SHA256SUMS` holds the checksum of the archive.

After an update the app can say that your records are locked, because macOS does not know the
new version yet. Choose **Let macOS ask…** there, enter the password of your Mac, and click
Always Allow.

Still open from the [release checklist](RELEASE_CHECKLIST.md): signing and notarization, runs
on fresh machines, sessions with real accounts, the accessibility audit, and independent
reviews.

## Highlights

- **One command for all your projects.** Write on Home what you want, such as "Finish all
  projects that have not reached their first release". The Manager goes through everything
  Project Control follows, finds out which projects you mean, and shows you its plan: what
  is done where, and why the others are left out. Command-Y starts it.
  - Each of those projects gets a session of its own. It looks at what is done already,
    works, and goes on by itself, round after round, until it is done or needs you.
  - They all work at the same time, as many as your Mac has room for. Before, each session
    had to be started by hand.
  - One panel shows how far it is, project by project, and what each one is doing right now.
    What needs you stands first and can be answered there. Pause, stop, or go on with one of
    them or with all.
  - It waits by itself for what it needs: free memory, a plan whose limit was reached, a
    sign-in, or another session that works in the same folder.
  - A question, such as "Which projects have changes that are not committed?", gets an answer
    and starts nothing.
  - You choose how freely the sessions work, how many at once, how many rounds, and which
    tool, and whether you want to see the plan first. `/all` gives such a command from every
    page.
- **In the cloud, if you want.** Where the line says "This Mac", you can choose the cloud of
  Claude Code or Codex instead, for one prompt or for a command to all projects. That work goes
  on while your Mac sleeps, and takes no room on it.
  - Such a session stands in its project beside the others. You see its commits, answer what
    it asks, and for Codex watch each step and stop it.
  - Its work comes home as a branch, for one project or for all of a command at once, and never
    over work of yours that is not committed.
  - The plan of a command says for each project where it runs, and why one stays on your Mac.
  - It needs a project on GitHub, and GitHub connected to Anthropic or OpenAI. `/cloud` is the
    same choice from the keys. [How it works](CLOUD_SESSIONS.md).
  - You are asked before anything goes there for the first time. Two switches in Settings take
    that permission back, and from then on nothing goes out any more.
- **Your projects on the left, and what runs in them.** The sidebar lists projects. Below
  each name stands the task that runs there now or waits for you, and for how long. Projects
  that need you come first, then those that work, then the others. A click goes to the task.
  - A project can be pinned, hidden, or given another name here, and the list can be sorted
    by name. Projects where nothing happened for two weeks are one click away.
  - A right click starts a session or a task, edits the goal, or opens the folder in the
    Finder, a terminal, or an editor.
- **A project is one place with tabs:** an overview, its sessions side by side, and its
  evidence. Control-Tab goes from tab to tab, Option-Command-Down to the next project.
- **One command line on every page**, with the keys both tools have in a terminal.
  - `/` opens the tool's commands and those of Project Control, among them `/resume`,
    `/new`, `/model`, `/permissions`, `/plan`, `/diff`, `/rewind`, `/fork`, `/handoff`,
    `/copy`, `/export`, `/open`, and `/memory`. Choices open after the name.
  - `!` runs a command in your own shell, in the folder of the project. What it prints
    stands in the conversation, and the tool hears of it with your next prompt unless you
    leave it out. Commands run one after another, as in a terminal, and a prompt waits for
    those before it, so that the tool hears how they ended. Control-B lets one go on behind.
  - `#` and a project's name send a prompt there while you stay where you are.
  - Control-R finds a prompt you wrote before, Escape twice clears the line or goes back to
    an earlier prompt, and `?` shows every key and sign.
  - The up arrow brings back the prompts that wait, to change them, as in Claude Code.
  - A line is changed as in a terminal: `\` and Return, or Control-J, go on in a new line,
    and Control-W, Control-U, Control-K, and Control-Y delete and bring back.
- **From one task to the next.** `/task` and a few words add one to the project you are in.
  When a session that was begun from a task has worked, a line asks whether it is done, and
  then offers the next one that nothing blocks. `/done` and `/next` do the same.
- **Find and follow.** Command-F searches a conversation, also in what is folded.
  Control-O shows every step.

## Changes

- Project Control is open source, under the [MIT License](../LICENSE). Counting tokens needs the
  token companion, a separate program that is not part of the open source project. A build
  without it has no Tokens page.
- Home begins with what needs you. The place to write is at its foot, as on every page. With
  several projects it speaks to all of them, until you choose one.
- Tasks, Tokens, Manager, the records, and Settings are in one line at the foot of the
  sidebar. Command-1 to Command-9 open the same pages as before.
- The menus have every key. New are "New Task…" (Command-Shift-N), "Find…", "Show Every
  Step", "Show Changes and Details", "Check Now", the sidebar, and the ways from tab to tab
  and from project to project. Command-R works on every page.
- A prompt that waits says when it is read: after this step, or after this turn. "Take
  back" is there only where the tool can still give the prompt back.
- A pinned session stands first in its project.
- The menu of a session saves its conversation as a Markdown file. The menu of a project
  opens its `CLAUDE.md` and `AGENTS.md`.

## Fixes

- "Show it" only brought the other app forward, with whatever was in front there, often another
  project. It goes to the session's own tab or window now, or says why it cannot.
- "Open in Terminal" on a Claude Code session that ran here could do nothing.
- Undo (Command-Z) right after a prompt was sent could end the app.
- A key whose menu item depends on what is open, such as Command-J or Command-Period, could
  meet the menu as it was before and do nothing.
- The end of a longer prompt could be out of sight in its line, which was broken as in a
  narrower window.
- Prompts that came back into the line, for example because their session had ended, were lost
  when a key was pressed at that moment.
- Prompts written one after another while the tool was still starting could stand in the wrong
  order until it had taken them.
- The conversation shows a prompt where the tool read it. One that was sent for after the
  turn, or a command of Claude Code that had to wait, such as `/context`, could stand above
  work that was done before it, or below its own answer.
- New sessions were offered to Codex first, also in a project where all work had been done with
  Claude Code in a terminal, and on a Mac without Codex. Now it is the tool used there last.
- Codex: steps that only looked at files were named by their command. They name the file now,
  as those of Claude Code do, and a click shows the command.
- Codex: prompts could overtake each other, for example one that came just as a turn ended.
  They now go to Codex one after another, in the order they were written.
- Codex: `/compact` and `/review` reached the model as plain words when they were typed
  while it worked. They wait for the end of the turn now.
- Codex: what was written right after Stop came back to the line. It starts the next turn now.
- Codex: Stop, "Take back", and putting a session away returned a prompt only after the
  conversation was open. They do so at once now.
- "Take back", clicked twice, could say that the prompt was already read although it had
  come back.
- A session whose next prompt already waited could be told as ready for a moment, with a
  notification, and its task could go to Review too early. It counts as finished only when
  nothing waits any more.
- A copy of a session ("Continue in a copy") showed a prompt that its tool had not read yet
  as one that waits, for good.
- A prompt that waited was gone for a moment when the tool read it, before it stood in the
  conversation.
- Return counted for the list as it was last drawn. On a busy Mac, a command typed quickly
  could go to the tool as a prompt.
- In a narrow window, above all beside the side column of a session, the answers to a question
  could be cut to "…", so that nobody could tell them apart, and the button that sends could
  stand outside. The buttons go on in the next line now. The Manager, the plan of a command,
  the settings, and the names in the list of projects have their room too.
- With a mouse, macOS shows scroll bars all the time. Pages that were drawn before it said so,
  or before a mouse was connected, left no room for them.
- On a Mac with few cores, reading Git could hold up everything else in the app, such as the
  answers of the tools.
- On a busy Mac, a session could look done for a moment although its prompt was just on its
  way to the tool.
- On a very busy Mac, a tool that was too slow to answer was taken for one that is too old, or
  that nobody is signed in to. Now it says that there was no answer in time, and a command
  that waits for it asks again by itself.
- Right after a question to the Manager was stopped, the tools could not be turned off for a
  moment, because it still counted as working.
- New versions of Codex ask OpenAI's service before they say who is signed in. When that
  failed, the Manager gave up although Codex itself worked.

## Safety and privacy

- A command to all projects shows its plan with every prompt before anything begins, unless
  you switch that off. Its sessions never get full access, are told to push, publish, and
  delete for good only what your command says, and stop after the rounds you chose. After a
  restart they wait for your word.
- Nothing goes to a cloud before you have read what leaves your Mac, once for each tool, and
  chosen it for that prompt or command. The next one runs on your Mac again. Where only the
  words of a command say "in the cloud", you see the plan first. Claude Code may send no
  repository from your Mac unless you allow that by itself.
- Nothing is sent to a cloud twice by itself. What perhaps arrived waits until you have looked.
- You can take the permission for a cloud back at any time. Then nothing more goes there, not
  even the next round of a command, before you are asked again. Restoring a backup does the
  same, and lets a command to all projects show its plan first again.
- The Manager is told the names, branches, version tags, last commits, file names, goals,
  tasks, and session titles of the projects you have not hidden, and no content of a file.
  "What the Manager was told" shows the whole text.
- Only the key `!`, pressed in an empty line, makes a command of what you write. Text that is
  pasted, restored, or suggested never runs.
- Your commands run as in a new Terminal window: with your start files, without a sandbox,
  and without a question. They have no terminal and no input. "Stop" and quitting end what
  they started as well.
- A request from Codex that Project Control does not know is refused. Until now it got an
  empty answer.
- What you ran, what it printed, and the earlier prompts that come back with a key are kept
  in memory only.
- The stored format has not changed. 0.2.0 can open the data again; it ignores pinned,
  hidden, and renamed projects, commands to all projects, and sessions in the cloud.

## Known limitations and open items

- Commands to all projects were tried with stand-ins, with up to 150 projects in one
  command, and the Manager's question also with both real tools, without a network. How well
  it chooses with a real model, and how fast many sessions use up a plan, only real use will
  show.
- No session has run in a real cloud from this app yet. It was tried with stand-ins that
  follow the tools' documentation and source, and with the real tools up to their sign-in. If a
  tool behaves differently, a session says that it perhaps did not begin, or that there is no
  news of it.
- Claude Code lets no other program list, read, or stop its sessions in the cloud. Project
  Control follows them through their commits, about once a minute, and can only tell them to
  stop. Neither tool lists sessions that were begun elsewhere.
- In the cloud a session works to the end of its turn by itself. The next round of a command
  goes out only while Project Control is open.
- Everything that was open in 0.2.0 still is: signing and notarization, sessions with real
  accounts, runs on fresh machines, the accessibility audit, and independent reviews.
- A program that fills a terminal window, or waits for a key or a password, does not work
  after `!`. `/open terminal` opens a real terminal in the folder.
- Codex knows the commands you ran, but its own record does not list them. After a restart
  they are no longer shown in the conversation.
- Commands after `!` were tried with zsh, bash, sh, ksh, and dash. The way they run in fish
  follows its documentation, and nobody has tried it yet.
