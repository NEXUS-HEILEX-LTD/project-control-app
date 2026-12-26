# Project Control 0.4.0

Released on 2026-12-27, build 4. These are the changes since 0.3.0.

## Install

Download `ProjectControl-0.4.0-macOS.zip` from the release page, unzip it, and move the app
to Applications, in place of the one before it. It runs on macOS 15 and newer, on Apple Silicon
and Intel. Codex, Claude Code, or both must be installed. A
[video](https://nexus-heilex-ltd.github.io/project-control-app/) shows the first steps in under
two minutes, as they were in 0.3.0.

The app is not signed with an Apple Developer ID and not notarized, so macOS refuses to open
it the first time. Choose **Open Anyway** in System Settings → Privacy & Security.
`SHA256SUMS` holds the checksum of the archive.

After an update macOS may ask whether the app may use its own key, because it does not know the
new version yet. Enter the password of your Mac and click **Always Allow**. If the app says that
your records are locked, choose **Let macOS ask…** there first.

Still open from the [release checklist](RELEASE_CHECKLIST.md): signing and notarization, runs
on fresh machines, the accessibility audit, and independent reviews.

## Highlights

- **A Manager you can talk to.** It stands below Home and is one conversation about all of your
  projects. Before, a question to it went out unseen, and it knew no file of a project. Now you
  see what it searches and opens, and its answer as it is written.
  - "Which of my projects have to do with maps?" It looks into the folders and names each project
    with the file where that stands. One click opens the project.
  - "Finish all projects that have not reached a first release." It says what it understood and
    puts its plan below the conversation. Start it with its button, with Command-Y, or with the
    words "start it". From then on a line says when a project is done, needs you, or failed.
  - Where it cannot answer it says why, with the button that helps.
  - Conversations stay, also after a restart, and you can begin new ones. What you write on Home
    goes to the same conversation, and a card there shows its steps and its answer.
  - It only reads. Files with keys, such as `.env`, stay closed to it.
- **Any number of sessions on one project.** Where the line says "This Mac", choose **Own
  branch**, or type `/worktree`. The session gets a branch and a folder of its own, so several
  can work on the same project and never change each other's files.
  - Above its command line stands what it did, in commits, files, and lines. "Changes" shows
    everything since the branch began.
  - "Take into main…" puts the work into your project with one click, with its own commits or as
    one. Where both sides changed the same places, nothing is changed; the session can solve that
    on its own branch. Work of yours that is not committed is never touched.
  - You can also keep only the branch, or throw the work away. Folders that nobody needs any
    more go by themselves after a week.
  - Commands to all projects can do the same, and "Take all in…" brings home what all of their
    sessions did.
- **Pull requests, from the first line to the merge.** "Pull request…" sends such a branch to
  GitHub, with a title and a text drafted from what the session said. From then on you see here
  whether its checks pass, what reviewers want, and whether it can be merged.
  - The session repairs what failed with one click. Or you tell the pull request to repair
    itself; then it does so as often as five times in a row while the app is open.
  - Merge it here, at once or when nothing stands in the way any more: the rules of the
    repository, or checks that still run. Then bring your own branch up to date.
  - It works for sessions in the cloud too. It uses GitHub's program `gh` with your sign-in.
    Without it you finish the pull request on GitHub's page.
- **A Manager for each project.** It has a tab on the project's page. It answers questions about
  the project from its files, passes your words to a session that is at it, or cuts the work into
  pieces that several sessions do at the same time. You see its plan first.
- **A project is set up once.** The new page **Setup** holds your instructions for every session
  there, in both tools; what the sessions remember; further folders that they may use; and the
  tool, model, and place they start with. It shows word for word what a new session is told.
- **Sessions think along.** One that learns something lasting proposes to remember it. One that
  comes across more work proposes that, and "Start" begins it. `/suggest` has a session look at
  the project and say what could come next. One that needs something from another project of
  yours can ask it: you allow it once, always, or not, and the answer comes back by itself.
- **At set times.** A prompt can run once, every few hours, every day, from Monday to Friday, or
  every week, for one project or for all. `/later` writes one down. It runs while Project Control
  is open and your Mac is awake; one that was missed runs once afterwards, if you want.
- **Your plan is used up?** A session that stops because of it goes on by itself when it opens
  again.
- **The overview of a project** sorts its sessions by what comes next: ready for review, waiting
  on you, working, landing, idle, and resolved.

## Changes

- New commands: `/worktree`, `/later` (also `/every` and `/schedule`), `/setup`, `/remember`,
  `/suggest`, and `/pause`.
- Planning goals and tasks with the Manager is now the page Plans. A button at the top of the
  Manager's page opens it.
- A project can be paused. What works there stops, and nothing begins by itself until you resume
  it.
- For each project you choose whether macOS tells you everything, only what needs you, or
  nothing.
- Setup lists how many tokens each session of the project has used here, also in a build without
  the token companion. The ring beside the command line says it for the open session.
- In Settings you choose which tool and which model the Manager thinks with, and whether your Mac
  stays awake while a session works.
- Where a session works in the folder of a project, a second one is offered a branch of its own.
- For a session that is open in another app, the line names that app.
- Restoring a backup turns scheduled prompts off as well, stops pull requests from repairing
  themselves, and asks again about everything that you had allowed once and for all.

## Safety and privacy

- The Manager reads in the folders of all projects that you have not hidden, and what it reads goes
  to the maker of the tool it thinks with, as with every session. The tools themselves keep it to
  reading in these folders. It loads no instructions, hooks, skills, or servers of a project.
- If you let plans start at once, the Manager reads only in folders that you trust.
- Nothing in Git changes without your click, except what follows from an earlier one: a pull
  request that you told to repair itself gets its session's commits, one that you told to merge
  when it is ready is merged then, and the branch of a session goes when the project has all of its
  work and nobody has used it for a week. Nothing is pushed with force, no tags go along, and no
  branch is deleted that was not made for a session.
- Merging is always a click. Only the commit that you saw is merged. Where a rule of the
  repository holds it back, GitHub does it later with what is added until then, and the window says
  so.
- Before the first push a window says who can read it, and how many commits of your own go along
  that GitHub does not have yet.
- Anybody can write about a pull request in a public repository. Words of people who do not work
  on it go to no session unless you give them to it, one by one.
- What a session wants to remember, proposes, or asks another project waits for you, and you read
  all of it first. You can allow it once and for all for a project. Questions between two projects
  then stop at five an hour.
- Scheduled prompts never run with full access, and not in a project that is paused.
- Project Control does not see your sign-in to GitHub.
- 0.3.0 can open the data again. It ignores what is new and leaves it out when it saves; see
  [Upgrade and rollback](UPGRADE_AND_ROLLBACK.md).

## Known limitations and open items

- Pull requests were tried with a stand-in for `gh` and folders that play GitHub, not yet with a
  real one. Branches of their own were tried with real Git repositories.
- How well the Manager finds what you look for, how it cuts work into pieces, and how well sessions
  repair a check or choose what to remember depends on their models. The tests use stand-ins for the
  models. With many projects a search takes the Manager a while, and it counts on your plan.
- Schedules, repairs, and questions need the app to be open and the Mac to be awake. Only sessions
  in the cloud go on without them.
- A session on a branch of its own does not have what Git ignores, such as installed packages.
  Files that it needs can be named in `.worktreeinclude`. What Git ignores in its folder goes when
  the folder does.
- Token counts by session begin with this version, and leave out what a session used in a
  terminal.
- Everything that was open in 0.3.0 still is: signing and notarization, sessions with real
  accounts and in the real clouds, runs on fresh machines, the accessibility audit, and
  independent reviews.
