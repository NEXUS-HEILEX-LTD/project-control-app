# Workspace guide

A [video](https://nexus-heilex-ltd.github.io/project-control-app/) shows the first steps in under
two minutes. This guide has all of it.

## Set up

1. Open the app. The [README](../README.md#install) says how to get it. It opens on Home.
2. Press **Connect**. Beside it stands which program it will run for each tool. From
   then on you can write on Home, and the sessions of the Codex and Claude Code you
   installed are listed. Where nobody is signed in to one of them, a window comes up to do
   that (see "Sign in"). In Settings the two halves are separate switches: "Show my
   Codex and Claude Code sessions" and "Work in them here".
3. Add your projects. Home offers the folders your sessions ran in: check the right ones,
   or choose others. Every Git repository inside becomes a project. You can add more
   later, with the + button on Home and Projects or in Settings, also a folder without
   Git. Without this step a prompt still goes to any folder you pick.

Nothing starts by itself. A session works when you send it something, or when you start a
command to all projects.

### Sign in

Project Control works with your own accounts: your Claude plan and your ChatGPT account.
When a tool needs one, a window comes up over the page you are on. **Sign in** opens the
page of Anthropic or OpenAI in your browser, the same one the tool opens from a terminal.
Sign in or approve there; the window waits, and closes by itself when it is done. If
Claude's page shows a code instead, paste it into the window. "Cancel" ends the attempt,
and an earlier sign-in stays as it was.

- A prompt you had sent waits in the conversation meanwhile and goes out when you are
  signed in. "Take it back" returns it to the field.
- A sign-in can also expire. The tool notices that only when it is used: it stops and
  says so. If it had done nothing for your prompt yet, the text is back in the field.
  Nothing is sent twice by itself.
- To change the account, type `/login`, or choose "Sign in again…" in Settings.
- The tool keeps the sign-in, so it counts in your terminal too, and one made there
  counts here. Project Control sees no password and stores none.

## Work with both tools

### Start

The same command line stands at the foot of Home, of every project, and of every session.

- **On Home** the line speaks to all your projects at once; see "To all projects". To start
  one session, choose a project and the tool, write what should be done, and press Return.
  Check several projects, or choose both tools, and a session starts in each. What you chose
  last stays.
- **On a project's page** the line starts a session there.
- **In a session** it goes on with that session.

"New session" at the top of the sidebar (Command-N) starts one beside the session or in the
project you are looking at. A play button starts a task with its text typed in, for you to
change and send.

The first time a session starts in a folder, Project Control asks whether you trust it.
A project can bring its own settings, hooks, and servers, and those run programs as soon
as a session starts. If you say no, the session works without them. Folders you already
trusted in Claude Code or Codex are not asked about again.

### Write

| Key | What it does |
|---|---|
| Return | Sends. While the session works, it reads this after its current step |
| Option-Return | Sends it for after the turn |
| Shift-Return, Control-J, or a backslash and then Return | A new line |
| Escape | Stops the turn. What waits comes back into the line, and Return sends it at once |
| Escape twice, while nothing runs | Clears the line. In an empty line it lists your prompts, to go back to one of them |
| Control-C | Stops what runs, a command of yours first. Otherwise it clears the line |
| Control-B | Lets a command of yours go on behind, so that the next one can begin |
| Shift-Tab | Changes how freely the session works |
| Tab | Completes the name of a command, a file, or a choice |
| Up arrow or Control-P | Brings back all prompts that wait, to change them. When none waits and the line is empty: earlier prompts |
| Control-R | Finds a prompt you wrote before, in any session. Again: the one before it |
| Control-W, Control-U, Control-K | Deletes back to the blank before a word, to the start of the line, or to its end. Control-Y brings it back |
| Control-A, Control-E | Goes to the start or the end of the line |

| Sign | What it does |
|---|---|
| `/` at the start | Commands: those of the tool, also your own, and those of Project Control |
| `!` in an empty line | Runs a command in your own shell |
| `#` at the start | Sends the prompt to another project |
| `@` | Files of the project |
| `$` | Codex skills |
| `?` in an empty line | Shows these keys and signs |

The + button offers the same. Pictures can be pasted, dropped, or chosen with it. Other
files you add are named in the prompt, and the tool reads them. What you typed and did not
send is still there after a restart.

**While the session works**, a prompt waits at the end of the conversation and says when it
is read: after this step, or after this turn. Commands of the tool, such as `/compact`,
wait for the end of the turn. "Take back" returns a prompt to the line, and the up arrow
returns all of them. What Codex has already taken for its next step has no "Take back"; it
comes back when you stop the turn. In the conversation a prompt then stands where the tool
read it, so what came of it is always below.

Beside the field you choose the model, how long it thinks, and how freely it works:

| Choice | Claude Code | Codex |
|---|---|---|
| **Ask first** | Asks before it changes a file or runs a command | Reads freely in a read-only sandbox. Asks before it changes a file or uses the network |
| **Edit files** | Changes files in the folder by itself. Asks before it runs commands | Changes files and runs commands in the folder by itself, in a sandbox. Asks to reach further |
| **Auto** | Works by itself. A second model checks each action and stops risky ones | As Edit files. A second model decides when it wants to reach further |
| **Plan first** | Looks around and writes a plan. Changes nothing until you approve it | The same |
| **Full access** | Does everything without asking, anywhere on this Mac | The same, without a sandbox |

New sessions start with Ask first, later with your last choice for that tool. Full access
appears only after you allow it in Settings, and a new session never starts with it.

### Commands

A list opens as soon as you type `/`. It has the commands of the tool, and these, which
Project Control carries out itself. Where there is something to choose, such as a model or
an earlier session, the choices open after the name, and a few letters find one.

| Command | What it does |
|---|---|
| `/permissions`, `/model`, `/effort` | How freely it works, which model it uses, how long it thinks |
| `/plan [prompt]` | Plans first, and changes nothing yet |
| `/all [what to do]` | Says it to all projects |
| `/resume`, `/project` | Goes to an earlier session, or to another project |
| `/new [prompt]`, `/clear` | Another session beside this one, or a new start with an empty memory |
| `/rewind`, `/fork`, `/handoff` | Goes on from before an earlier prompt, in a copy, or in the other tool |
| `/task <what to do>` | Adds a task to the project |
| `/tasks`, `/next`, `/done` | Begins a task of the project, begins the next one, or marks the one of this session as done |
| `/diff`, `/copy`, `/export` | Shows the changed files, copies the last answer, or saves the conversation as a Markdown file |
| `/rename`, `/stop`, `/close` | Gives the session another name, stops what runs, or puts it away here |
| `/open`, `/memory` | Opens the folder in the Finder, a terminal, or an editor, or the instructions (`CLAUDE.md`, `AGENTS.md`) in an editor |
| `/tool` | On Home and on a project's page: Claude Code, Codex, or both |
| `/usage`, `/login`, `/help` | What was used, the window to sign in, these keys and signs |

Codex itself has `/compact` and `/review` here, and Project Control adds `/init`, which asks
it to write an `AGENTS.md`. Claude Code brings its own `/init`, `/clear`, and `/usage`.

### Your own shell

Type `!` in an empty line, then a command, and press Return. It runs on this Mac as it
would in a new Terminal window: in your shell, with your start files, in the folder of the
session, and with everything your account may do. Nobody asks first, because it is you who
runs it.

- What it prints stands in the conversation while it runs. "Stop" ends it, and what it
  started. `cd` counts for the commands after it, and `clear` puts away what is over.
- **One after the other.** In one folder a command begins when the one before it is done.
  Until then it waits below, with "Run now" and "Don't run". "Run now" and Control-B let
  the one in front, such as a server, go on behind. Control-C ends the one in front, and
  those that wait do not run.
- **A prompt waits for the commands you wrote before it**, as in both tools: "fix what
  fails" goes out when the tests are done, with what they printed. "Send now" does not
  wait. A command that goes on behind keeps no prompt waiting either; Control-C brings a
  prompt that waits back to the line.
- "Run Again" runs a command where it ran before. If that folder is gone, nothing runs.
- Tab completes names, the up arrow and Control-R bring back earlier commands, and Escape
  in the empty line goes back to writing a prompt.
- **The tool hears of it with your next prompt**, not before: the command, and what it
  printed, or the beginning and the end of that where it is long. A chip in the line says
  how many commands go along. Click it to leave some out. `/compact`, and in Codex
  `/review`, take none along: they go with the prompt after it.
- Of a command that still runs, the tool hears what it has printed so far, and with your
  first prompt after its end how it ended. A right click on it takes it along once more in
  between, for example to show what a server says now.
- A copy of a session has the commands that stand in it. A session that you put away and
  open again still has its own.
- There is no terminal behind it. A program that fills the window, such as an editor, or
  that waits for a key or a password, does not work there. `/open terminal` opens a real
  one in the same folder.

On Home a command runs once in each project you checked.

### To all projects

Say on Home what you want, in your own words: "Finish all projects that have not reached
their first release", "Bring the dependencies of all Swift projects up to date", "Which
projects have changes that are not committed?" `/all` and the words do the same from every
page, and so does "Command all projects" in Command-K and on the Manager's page.

**1. The Manager finds out which projects you mean.** It gets your words and what Project
Control knows about every project: its name, branch, version tags, last commits, the names
of the files at the top of its folder, its goal and open tasks, its last sessions, and how
far it came with your last command. It reads no files and has no tools. "What the Manager
was told" shows all of it. A question gets an answer, and nothing starts.

**2. You see the plan, and start it with Command-Y.** It names every project it chose, and
under "left out" every other one with the reason. Before you start it you can

- take projects in or out, and choose the tool for each;
- open a project to read exactly what is sent there, and change what all of them are told;
- say whether you trust the folders you have not worked in yet. Without that the sessions
  work there too, but the projects' own settings, hooks, and servers stay off;
- choose how it is carried out. The choice stays for the next command:

| Choice | At first | What it means |
|---|---|---|
| How freely | Auto | The same words as beside every prompt, without full access. With "Plan first" each project's plan waits for you |
| How many at once | As many as fit | As many as your Mac has room for, or never more than the number you choose |
| Rounds | Up to 10 | How often a session may go on by itself before it waits for you |
| Tool | Each project's own | The one used there last, or Claude Code or Codex for all of them |
| Where | On this Mac | Or in the cloud of the tool. This one is not kept for the next command; see below |
| Next time start at once | Off | The plan is carried out without showing it to you first. The Manager then learns nothing that others wrote in projects you have not said you trust |

**3. All of them work at the same time.** Every project gets a session of its own, an
ordinary one that you can open, watch, and write in. It is told your words, what the Manager
made of them, and to look first at what is done already. It works only in its folder, and it
does not push, publish, or delete for good unless your command says so. At the end of each
turn it says whether it is done, goes on, or needs you, and goes on by itself until one of
the other two is true.

**4. One panel on Home shows how far it is:** a bar with the counts, and a tile for each
project with what it does right now. A click opens its session. Projects that need you come
first and stand under "Needs you" with their question. Answer there, let it go on without an
answer, or leave it. "Pause" lets the running turns end and begins nothing new, "Stop all"
ends them, and "Go on with the others" starts again what is not done. After a restart nothing
goes on until you say so.

What makes a project wait, and its tile says which one it is:

- **Your Mac.** One session needs little by itself, but what it runs, such as a compiler,
  needs the rest. Project Control reckons with 400 MB for each, and begins nothing new while
  macOS is short of memory, too busy, or too hot. You can set a number yourself; then only
  a shortage of memory still counts.
- **Your plan.** Many sessions use it up faster. Where a limit is reached, the work waits
  until it opens again and goes on by itself. What has not begun goes to the other tool,
  unless you named one.
- **Another session in the same folder.** Two would change the same files, so the second one
  waits.
- **A sign-in** that is missing. It is asked for once, for all of them. Where only the cloud
  of a tool turns your sign-in down, what runs on this Mac goes on.
- **A tool that does not answer.** On a very busy Mac one can be too slow to say how it
  stands. It is asked again every 30 seconds, and the work goes on by itself.

A turn that fails is followed by another one after 20 seconds, and by a last one two minutes
after that.

**All of it in the cloud.** Choose "In the cloud" in the line or in the plan, or say it in the
command. Each project that can runs in the cloud of its tool, on a branch of its own; the plan
says why another one stays on this Mac. There no room on this Mac is needed, so a hundred can
work at once, and they go on while it sleeps. A number of sessions that you chose still
counts. A turn there ends by itself, but the next round goes out only while Project Control is
open; after a restart, "Go on" lets all of them go on. When projects are done, "Open them here"
brings the branches home, for all of them at once.

### In the cloud

Beside the tool the line says **This Mac**. Choose **In the cloud** there, and the next session
runs on the computers of Anthropic (Claude Code) or OpenAI (Codex). It goes on when you close
the lid. It stands in its project like any other session, with a small cloud; you answer it
here, and bring its branch home with one click.

This needs a project with an `origin` on GitHub, and GitHub connected to the maker of the tool.
Before the first session of each tool a window says what leaves your Mac, and that your plan
pays. The choice is for one prompt: after it the line says "This Mac" again. `/cloud` does the
same from the keys.

[Sessions in the cloud](CLOUD_SESSIONS.md) has all of it: what leaves your Mac, how far each
tool lets you go from here, and what to do when something goes wrong.

### To another project

Begin a prompt with `#` and the name of a project, and a session starts there while you
stay where you are: `#harbor Fix the broken links`. With several names one starts in each.
The line says where it will go before you send it, and has a button to open it afterwards.
A name alone goes to the project. The session gets the tool and the choices of the place
you write in, but never full access. On Home, naming a project is the same as choosing it.

### Answer

When a session asks something, it moves to the top of the sidebar and of Home, the menu
bar counts it, and Command-J goes there. Up to three requests can be answered on Home
itself.

- **Permission.** The card shows the exact command, the file with its change, or the
  address, then what is unusual about it, such as a path outside the folder or a command
  that runs outside Codex's sandbox. "Show the full request" shows all of it. Allow it
  once (Command-Y), allow it from now on in one of the ways the tool offers, refuse it, or
  say what to do instead. Command-Y is off where the request needs a careful look.
- **Questions** show their choices, and a field for words of your own.
- **A plan** can be started in one of the everyday ways, or sent back with a remark.
- **A server** can ask you to open a page or to fill in a form. The address is shown
  before anything opens.

### Read

A session's page shows the conversation as it happens. Steps are folded into one line
that names what was done; unfold it for each command with its output and each file with
its change, or press Control-O to see every step. After a turn the changed files are listed.
Command-F finds words in everything that was said and done, also in what is folded;
Command-G goes to the place before it, and "Look further back" reads older parts. The panel
on the right (Option-Command-I) has:

- **Changes:** everything that is not committed, file by file, with "Ask it to commit…";
- **Plan:** the session's own list of steps, and what runs in the background;
- **Details:** model, how much of its memory is used, its task, folder, whether the
  project's own settings load, and the ID.

### Go on with any session

Every session of both tools opens here with its conversation: from Home, from its project's
page, with `/resume`, or with Command-K. Write to go on where it stopped. A right click on
its row pins it to the top of its project, hides it, or puts it in another project; the •••
menu on its page renames it, or saves it as a Markdown file.

A session that is open in a terminal right now is shown as it goes on, and says so:

- **Move it here** ends Claude Code in that terminal and goes on in this window. Claude
  Code saves everything before it ends.
- **Continue in a copy** leaves the one there as it is.
- **Show it** goes to that very session, and brings nothing else forward in its place:
  - In Terminal and iTerm2 it brings up the session's tab. For that, the terminal opens a
    window of its own for a moment: the few lines that choose the tab run there, and the
    window closes again. Terminal needs no new permission for this, because an app may
    script itself.
  - A session of the Claude app opens there by the link that `/desktop` uses.
  - In VS Code, Cursor, and other editors built from it, the window of the session's folder
    comes forward. The terminal or panel inside it is for you to pick.
  - Anywhere else, and inside tmux, screen, or SSH, it says that it cannot choose, and names
    the folder and the terminal, such as `ttys004`. Where an app can be brought forward,
    a button does that.

A chat that is working in the Codex app can be read here, copied, or shown there. Once its
turn is over, you can write to it from here.

**Continue in Codex** or **Continue in Claude Code** starts a session in the other tool
with what was asked, what was answered, the plan, and the changed files as its first
prompt. You read it, and change it if you like, before you send it.

### Change a prompt and try again

Point at one of your prompts and press the arrow beside it, or choose "Change the last
prompt…" in the ••• menu. A copy of the session opens. It ends right before that prompt,
which stands in the field for you to change. Nothing is sent until you press Return, and
the session you came from stays whole.

Your files stay as they are now: going back does not undo what was changed. Pictures must
be added again. In Codex this works for the prompt that began a turn, not for one it read
while it was working.

### What stays different from the two tools' own windows

- A Claude Code session started here is an ordinary session in Claude Code's own store,
  but Claude Code leaves it out of its `/resume` list and of `claude --continue`.
  `claude --resume <ID>` opens it, and so does "Open in Terminal" in the ••• menu.
- Sessions that work here stop when Project Control quits. It asks first, and keeps the
  prompts they had not read yet.
- Claude Code's own rewind, in a terminal, can also bring files back to an earlier state.
  Project Control goes back only in the conversation.
- Commands that open a screen of their own in a terminal work only there. The list that
  opens with `/` has all that work here.
- In a Codex session, the commands you ran with `!` are known to Codex, but its own record
  does not list them. They are no longer shown once the session is read again after a
  restart.
- Project Control makes no commits and pushes nothing. Commits are made by the session you
  ask. All it does in Git is to fetch the branch of a session in the cloud, and to open it when
  you say so.

## See everything in one place

Home shows, for both tools:

- **Needs you:** sessions that ask for permission or ask a question, and sessions whose
  last turn ended and whose result you have not seen. Opening one, or "Mark results as
  seen", clears it. The first list counts only the last day as new.
- **Working now:** sessions with a running turn, and what they are doing.
- **Projects:** most recently active first, with branch, uncommitted files, and one
  square per day for the last 14 days, 30 in a wide window, or 7 in a narrow one. The stronger its colour,
  the more happened that day; point at one to read what. A click opens the project's
  page.
- **Next tasks** from your plans, and how much of your plans with Codex and Claude is
  used, as far as the tools tell.
- **No project yet:** sessions whose folder does not say which project they belong to,
  for example those started in your home folder. "Put sessions in projects…" lists
  them. Check as many as you like (a click anywhere on a row checks it, Shift-click
  checks everything from the row before), choose the project, and Project Control
  remembers it. A folder without Git, or a repository outside your chosen folders,
  can be made a project there.

Colours mean the same on every page: amber needs you, blue is running, green
finished, red failed. Each project has a mark with its initials. A ring turns around
it while a session works there, and a badge appears when one needs you.

**The sidebar** lists your projects. Below a project's name stands the task that runs there
now, or that waits for you, in the words of its session's title, and beside it for how long.
The projects that need you come first, then those that work, then the others, the one you
worked on last at the top.

- A click goes to that task, or to where you last were in the project. The + that appears
  on a row starts a session there.
- A right click starts a session or a task in it, edits its goal, pins it, gives it another
  name here, hides it, and opens its folder in the Finder, a terminal, or an editor.
- Projects where nothing happened for two weeks are behind "All projects", unless they are
  pinned or have open tasks. The ••• beside "Projects" lists them too, sorts by name, and
  brings back the ones you hid.
- At the foot are Tasks, Tokens (in a build that counts them), and Manager, the records (Attention, Evidence,
  Relationships, Reports, and Sources & Privacy), and Settings. The Go menu has every page.

**A project** has a line of tabs. Overview shows its goal, what its sessions ask, how its
branch compares with the remote, its sessions, the commits made since you last marked
results as seen, its open tasks, and, where they are counted, its tokens. Then come the sessions at hand: those that
work or need you, and those you opened. The cross on a tab puts a quiet one away here, and +
starts another. Evidence holds the records for releases and your decisions about them.

Sessions are listed again every 10 seconds while the app is in front and every 30
seconds behind. Repositories are read every five minutes and when you come back to
the app. The menu bar shows how many sessions wait and opens them. Settings can
also send a notification when a session starts waiting while the app is in the
background; a click on it opens that session.

If a folder is missing, for example because its disk is not connected, Home names
it and its projects keep what was last known. The other folders are read as usual.

What the list cannot show:

- A chat that runs in the Codex app is seen from outside, through Codex's own
  index. It shows as working or finished. A permission request inside it shows as
  working, because Codex tells only its own window about it.
- Sessions in the cloud are listed when they were begun here. Neither tool tells another
  program about those begun on the web, on a phone, or in a terminal.
- Closed Claude sessions are listed for 45 days, up to 400 of them. Claude Code has
  no command for them, so their title, folder, branch, and time come from its
  transcript files, whose format Anthropic may change. The conversation shown when you
  open one comes from there as well.

| Keys | Where they go |
|---|---|
| Command-K | Any session, project, page, or a new session |
| Command-J | The next session that needs you |
| Command-N | A new session where you are |
| Command-Shift-N | A new task |
| Option-Command-Down, Option-Command-Up | The next project of the sidebar, and the one before |
| Control-Tab, Control-Shift-Tab | The next tab of the project, and the one before |
| Command-1 to Command-9 | Home, Projects, Tasks, Tokens (in a build that counts them), Manager, Attention, Evidence, Relationships, Reports |
| Command-[ | From a session back to the page behind it |
| Command-F | Finds words in the conversation, or in the list of Projects and Tasks |
| Command-G, Command-Shift-G | The place before, and the one after it |
| Control-O | Every step of the conversation, or only what counts |
| Option-Command-I | Changes, plan, and details beside the conversation |
| Control-Command-S | The sidebar |
| Command-. | Stops the session on the page |
| Command-Shift-W | Closes the session here. It stays in its tool |
| Command-R | Checks both tools and every repository now |
| Command-comma | Settings |

They all stand in the menus as well.

## Plan

1. In Tasks, create a project goal and tasks. Set priorities, deadlines, milestones,
   acceptance criteria, and dependencies. While you work, `/task` and what to do adds one.
2. Start a task in either tool, with its play button, or with `/tasks` or `/next` in the
   command line. Its first prompt holds the task, its goal, its acceptance criteria, and
   what blocks it. The task is In progress once you send it and in Review when the turn is
   finished. After your own checks, "Mark as done" above the line of its session, or
   `/done`, finishes it, and the next one that nothing blocks is offered there.
3. To have the work done in many projects, give a command to all of them; see "To all
   projects". "Do it in my projects" on the Manager's page makes one of what you wrote there.
4. In Manager, choose a project or Portfolio and ask for priorities or a breakdown.
   Manager conversations run in Project Control's own empty folder, with no tools, so no
   repository files or instructions (`CLAUDE.md`, `AGENTS.md`) are read; the context
   below is all they receive.
   A project conversation sends only that project's plan, tasks, milestones, up to
   20 evidence summaries, and its recorded token totals; only Portfolio sends every
   project. Before you send, the Manager shows a summary and the exact context
   document. Each proposal appears in the conversation that produced it, with
   nothing selected. Each change names the task, milestone, or plan it touches and
   lists the fields it adds or changes (old value → new value); deletions name the
   item. Select the changes you want and apply them, or dismiss the proposal. Stale
   proposals require a refreshed response; invalid dependency graphs fail
   atomically. This does not start any work.
5. In a build with the token companion, turn on counting in Tokens. See totals per project, tool, and day, single
   sessions, cache counters, and folders that belong to no project. Review ambiguous
   usage instead of inferring ownership from folder names: under "Not in a project",
   assign a folder to a project, or unassign it again (after a confirmation).

Turning a switch on or off, trusting a folder, allowing or refusing a request, moving a
session here, assigning usage, and similar decisions are recorded in Settings under "Your
recent decisions". Restoring a backup or recovery kit always turns the session list, the
work in sessions, full access, and token counting off, and keeps only those folders
trusted that are trusted now.

## How the tools are run

Project Control runs the unmodified tools you installed, through the interfaces their
makers document for this, with your own sign-in and in the folder you chose. It holds no
credentials. The tools get the search path of your login shell, so that a session finds
the same programs as one in your terminal.

**Claude Code** runs once per session, as
`claude -p --input-format stream-json --output-format stream-json`, with
`--permission-prompt-tool stdio` for its questions and the chosen `--permission-mode`.
Your own settings, hooks, servers, and skills apply as in a terminal. In a folder you do
not trust, `--setting-sources user` keeps the project's settings, hooks, and `.mcp.json`
servers out. After ten quiet minutes the process ends and starts again with your next
prompt, under the same session ID. A session needs your `claude.ai` plan: environment
variables that would bill an API account or a cloud provider instead stop it before
anything starts. A sign-in with a Claude Console account, which is billed per use, counts
as none.

**Codex** runs once for all sessions, as `codex app-server`. Your own Codex configuration
applies, with its servers. The sandbox and approval policy follow the choice in the table
above; the network stays off inside the sandbox. In a folder you do not trust, Codex is
told not to load the project's configuration.

**Your own commands**, those after `!`, pass through neither tool. Each runs in your login
shell (zsh, bash, sh, ksh, dash, or fish; in place of another one, zsh), which reads
your start files first, and in no sandbox. It has no terminal and no input. If the start
files do not come to an end within ten seconds, or end before the command begins, it is
tried with only those of a login, and at last with none. A command that has begun never
runs a second time. A session gets the command and its output with your next prompt, in the
form in which each tool notes the commands of its own user, so that it is not taken for
your words. A prompt sent after a command goes when that is done, unless it goes on
behind. Up to 100 commands wait for a prompt; an older one only you see.

**The Manager** runs apart from both, with everything off: no tools, no servers, no hooks,
no project settings, and in Codex a read-only sandbox. Whatever its conversation asks to
be allowed is refused. A command to all projects is one question to it, in a conversation of
its own; what it answers can name only projects and sessions that it was told about.

**Signing in** is done by the tools as well: by `claude auth login`, and by the Codex
service with `account/login/start`. Claude Code opens its page itself; the page Codex
names is opened by Project Control, and only when it is one of OpenAI's sign-in pages. The
page reports back to the tool on this Mac. A Codex service reads the sign-in only when it
starts, so Project Control starts its own again after one was made elsewhere, but never
while a session works in it.

**In the cloud** the tools start the sessions themselves, with `claude --cloud` and
`codex exec --cloud`, and what comes back is read with your own Git. Claude Code starts one
only in a terminal, so Project Control gives it one that nobody sees.
[Sessions in the cloud](CLOUD_SESSIONS.md) names every command.

References: [Codex app-server](https://learn.chatgpt.com/docs/app-server),
[Claude Code CLI](https://code.claude.com/docs/en/cli-reference),
[authentication](https://code.claude.com/docs/en/authentication),
[legal and compliance](https://code.claude.com/docs/en/legal-and-compliance).

A prompt of yours is sent once. If a tool ends before it read one, the prompt is marked and
comes back to you; it is never sent again by itself. If a tool ends in the middle of a turn,
the session says so, and your next prompt starts it again. Only in a command to all projects
does Project Control go on by itself, at most for the rounds you chose; there it also sends
again what a tool gave back unread, twice at most.

A session can run in one place at a time. Project Control knows when a Claude Code session
is open in a terminal, and when a Codex thread has a running turn, and does not write to it
then. Two sessions in one folder can change the same files, as in two terminals.

### Accepted risks

Where the tools offer no further containment, these risks are accepted and documented
rather than hidden:

- Claude Code has no operating-system sandbox from Project Control. A command you allow
  runs with your user account's privileges.
- What your own settings already allow runs without a question, in both tools. So do the
  allow rules of a project you trust.
- In a folder you trust, the project's hooks and servers run programs as soon as a session
  starts. Trust also covers what is added to that folder later.
- A repository's `CLAUDE.md`, `AGENTS.md`, skills, and every other file a session reads can
  try to steer it. Treat them like any other content of the repository you chose.
- Auto leaves decisions to a second model. Full access leaves nothing to decide.
- A session in the cloud asks nobody here before it acts. What it may do follows the rules of
  that cloud, and its result is a branch that you read before you merge it. Whoever may push to
  the repository can also write on that branch.
- A command to all projects lets many sessions work without you beside them, at first with
  Auto. Choose "Ask first" or "Plan first" where that is too much. What a project's files
  tell its session stays in that project's session; what the Manager reads of a project,
  such as a commit or a file name, could at worst make it choose or word something wrongly,
  and you see that in the plan. Where plans start at once, it reads such words only from
  folders you trust.
- Codex keeps the rest of your `~/.codex/config.toml`, such as a `notify` program or a
  model provider. In the Manager only its servers are off.

## Recorded usage

Counting tokens is an extra. It needs the token companion, a separate program that is not
part of the open source project. A build without it has no Tokens page, and everything else
in this guide is the same.

The companion answers on `127.0.0.1` with
a dynamic port. Loopback is reachable by every local account, so each request must
carry a 256-bit token generated for that launch; the app hands it to the companion
on standard input, never on the command line or disk. Monitoring is disabled by default. Enabling it starts an app-owned
process; disabling it or quitting stops that process. It reads local transcript
metadata without modifying transcripts. Its metadata cache has private permissions.

Refresh runs every five minutes and every 30 seconds while Tokens is open. Workspace identity
maps worktrees to their parent project; ambiguous matches stay unassigned. Native
session IDs deduplicate records and reconcile runtime counters with the companion.
Planning usage appears under Portfolio overhead. An agent loop, a tool that runs coding
agents in rounds, can leave its own measurements in a project. They stay separate because
they can overlap provider sessions.
Workspace history includes all sessions collected there, including planning;
current project totals separate Portfolio overhead. The Manager's own counters
remain visible as provisional data even while transcript monitoring is disabled.

Unknown counters remain unknown. Input/cache/output categories follow each provider's
definitions; cached input is not added twice to totals. Coverage, scan identity,
stale service state, partial history, and provisional counters stay visible. History
is locally observed data, not reconstructed account history. The companion retains
up to 30 days of samples. Encrypted checkpoints and backups retain their last
observations until replaced or removed by the owner. These values are not account
billing or quota.

## Durability and privacy

The conversations of your sessions stay in the tools' own stores. Project Control reads
them when you open a session and keeps them in memory. Its encrypted checkpoint holds your
choices (trusted folders, pins, models, how freely sessions work, which task a session was
started for), which projects are pinned or hidden and the names you gave them, text you
typed and did not send, how your sessions in the cloud stand, plans, tasks, Manager
conversations, and usage snapshots. Of your
last 12 commands to all projects it keeps the words, what each project was told, and how far
it came. On a
session's project it records only that a session worked and how that ended, without a
prompt, an answer, or the tool's ID.

What you run with `!`, and what it prints, is kept in memory only, also for the last 20
sessions you put away, and so are the last 200 prompts and commands that the up arrow and
Control-R bring back. They are gone when Project Control quits. `/export` writes a file only
where you say.

Checkpoint schema version 2 adds plans, tasks, proposals, conversations, runs,
native bindings, connection settings, and usage snapshots. Version-1 checkpoints are
authenticated in their original representation before additive defaults are applied;
the next atomic checkpoint writes version 2. Because older apps cannot read version 2,
Project Control first saves an encrypted backup of the database to
`~/Library/Application Support/ProjectControl/Backups/` (named
`pre-schema-v2-from-v1-<UTC time>-<id>.sqlite`) and tells you where it is. If that
backup cannot be written, storage stays locked and nothing is upgraded. The backup
opens only with this Mac's Project Control Keychain key.

Every checkpoint re-encrypts the whole application state, so the Manager's streamed text
and usage updates change memory immediately but share one checkpoint at most once per
second. Your own actions save at once. Retained Manager history is capped: finished
messages keep 256 KiB, results 32 KiB (each with a marker saying how much was dropped),
and the oldest finished messages are dropped beyond 400 per conversation or 4,000 in
total. Existing AES-GCM, Keychain, backup, recovery, and interrupted activation controls
apply to all of it.

Sending a prompt transfers it, and what the session reads for it, to the provider through
its own tool. Public MCP does not expose prompts, conversations, workspace paths, native
IDs, or requests. See [privacy details](PRIVACY.md).

## Acceptance evidence

`Scripts/test.sh` verifies planning validation, atomic selected application, stale
revisions, cycles, checkpoint upgrades, encrypted recovery, freshness/gate protection,
both tools' protocols, token reconciliation, and coherent API scans. The
`ProjectControlAppTests` target drives the app's own models against stand-ins for both
tools: starting, signing in, the trust question, permission requests, questions and plans,
prompts that wait and come back, stopping, a tool that ends in the middle of a turn, going on with
earlier sessions, copies and hand-overs, moving a session here, full access, a restore, and
commands to all projects: the plan, many sessions at once, rounds, limits, lost sign-ins,
questions, and a restart. Sessions in the cloud, one by one and in such commands, run against a
stand-in for both clouds and a folder that plays GitHub.
`Scripts/smoke-workspace.sh` does the same once in the packaged app, with a command to three
projects, first on this Mac and then in the cloud, a Manager proposal, token counts from
synthetic transcripts in a build with the companion, and an encrypted relaunch.
`Scripts/accessibility-audit.sh` exercises navigation and recovery with isolated state.

`LiveToolTests` are opt-in tests against the tools you installed and signed in to. In a
throwaway repository each lets one file change through, refuses one, stops a turn, and
goes on with the same session over a new connection; it also checks that the repository's
own allow rules and hook do not count while the folder is not trusted. Each sends four
short prompts on your plan, and the tool keeps its usual record of the session. They are
skipped unless `PROJECT_CONTROL_LIVE_CLAUDE=1` or `PROJECT_CONTROL_LIVE_CODEX=1`, and give
the tool only the environment an app started from the Finder has:

```sh
env -i HOME="$HOME" USER="$USER" LOGNAME="$LOGNAME" SHELL="$SHELL" TMPDIR="$TMPDIR" \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    PROJECT_CONTROL_LIVE_CLAUDE=1 PROJECT_CONTROL_LIVE_CODEX=1 \
    swift test --filter LiveToolTests
```

With `PROJECT_CONTROL_LIVE_START=1` in their place, both tools only start, say which models
and commands they offer, and change how freely they work. That sends no prompt and stores
nothing.

`LiveToolOfflineTests` go through a session with the same installed tools, but without your
account: each tool gets an empty home, a made-up sign-in, and a stand-in for the model that
answers on your Mac. No prompt leaves it, and nothing counts on your plan. They cover a
change allowed and one refused, prompts sent on the way, stopping, questions, pictures,
copies, commands you ran yourself, and a sign-in that is not taken any more.
`CloudToolOfflineTests` ask the same tools for a session in the cloud, as far as they come
without a sign-in. Run both after every update of a tool, with
`PROJECT_CONTROL_LIVE_OFFLINE=1` and `--filter "LiveToolOfflineTests|CloudToolOfflineTests"` in
the command above.

Before declaring the version complete on an owner's Mac, record a sign-in to each tool
from the app, real signed-in sessions with both tools, a permission given and one refused, validation output and project
changes, going on with an earlier session, stopping and restarting, local usage per project
where it is counted, and a reviewed planning proposal. Also record VoiceOver, keyboard navigation, error
states, full Xcode, migration/recovery, universal architectures, and release gates.
Success with the stand-ins is not evidence that a particular subscription or distribution
passed.
