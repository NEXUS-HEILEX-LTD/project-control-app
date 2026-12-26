# Open work

What is known to be missing or unfinished. The weaknesses that a security review found are
explained in [its report](Docs/SECURITY_REVIEW_2026-12-14.md).

## Working in both tools
- [ ] **Try a real pull request.** Everything about them was tried with a stand-in for `gh` and folders that play GitHub. It needs a repository made for that: open one, let a check fail and be repaired by itself, answer a review, merge it at once and by GitHub's rules, and with each of the three ways to merge.
- [ ] **Try branches of their own with both real tools.** The Git part was tried with real repositories, the sessions with stand-ins. To see: that Claude Code takes the folder as trusted, and how large projects feel when their files are written out a second time.
- [ ] **A Codex session cannot commit on its own branch without asking.** Its sandbox keeps Git's own folder closed (seen with the sandbox of 0.179.0), so the session leaves its changes in the files, and Project Control commits them. The sandbox can be opened for the files of that one branch: then commits and merges there work, and `main`, hooks, and settings stay closed. But the folder with all objects has to be open as well, and with it the history of the whole project could be deleted. A store of its own for new objects would avoid that.
- [ ] **What a session asks is told in plain lines.** To remember something, to propose work, or to ask another project, it ends its answer with a line such as `NOTE:`. How reliably both models keep to that is not known. A tool of our own (MCP) would be stricter, but both tools would need it in their settings.
- [ ] **Pull requests only on github.com.** GitHub Enterprise, GitLab, and others are not known to the app; their branches can be kept and pushed by hand.
- [ ] **Going back does not bring files back.** Claude Code can restore files it changed, but only within the same session, not in a copy. Not looked into for Codex.
- [ ] **Not there yet:** remarks on single changed lines, and the state of the tools' servers.
- [ ] **Commands after `!` have no terminal.** A program that fills the window, or waits for a key or a password, needs a real one (`/open terminal`). A terminal inside a session would need a terminal emulator.
- [ ] **Try commands after `!` with fish as the login shell.** The script for it (`arguments` in `OwnerShell.swift`) follows fish's documentation and has never run.
- [ ] **Codex's own record does not list the commands its owner ran here.** It knows them, but they are not shown any more once a session is read again after a restart. Check again when Codex offers another way to hand them over.
- [ ] **Screens that the tools draw themselves** (`/config`, plugins) work only in a terminal or in the Codex app.
- [ ] **Claude Code leaves sessions started here out of its `/resume` list.** `claude --resume <ID>` and "Open in Terminal" open them. Check after updates whether that has changed.
- [ ] **See "Show it" work on a real screen.** Not seen yet: that Terminal chooses the tab without a question and closes its helper window, iTerm2 (its script was only compiled against its dictionary), the link into the Claude app, and an editor's folder window. WezTerm (`wezterm cli`) and kitty (remote control, off unless turned on) document ways to choose a window that are not used.
- [ ] **A permission request of a chat in the Codex app shows as "Working".** Codex tells only its own window. A chat that goes on here asks here. Check again when Codex offers a shared local service.
- [ ] **Try sessions in the cloud with real accounts.** `Docs/CLOUD_SESSIONS.md` lists what has to be seen, under "Not proven yet". It needs both sign-ins, GitHub connected to both makers, a small test repository, and some of the plan.
- [ ] **Cloud sessions that were begun elsewhere are not listed,** neither Codex cloud tasks nor Claude Code on the web. Neither tool offers that to another program, and Claude Code no way to stop one. Check again after updates.
- [ ] **A round of a cloud session waits for the app.** Between two rounds of a command to all projects, Project Control has to be open. A session that goes on by itself for several rounds would need words that hold for longer, and a limit that counts there.
- [ ] **Prompts at set times need the open app.** Nothing runs while it is closed or the Mac sleeps; a missed one runs once afterwards. A helper that macOS starts by itself could change the first, and is a decision about what may run unseen.
- [ ] **Watch for changes in the tools.** After each update run the checks under "Acceptance evidence" in `Docs/PERSONAL_WORKSPACE.md`. Claude Code's transcript files have a format that Anthropic calls internal, and some of what Codex is asked here belongs to its experimental interface.

## Planning and usage
- [ ] **See how good the Manager is with real models.** It was tested with both real tools and a made-up model, and a first trial by hand with a real one went well on 2026-12-27. How well it finds what its owner looks for in many projects, how long that takes and what it costs of the plan, how well it chooses the projects of a command, and how well sessions keep to the line that says how far they are, is not known.
- [ ] **The Manager knows files with keys by their names only.** `.env`, `*.pem`, and the like stay closed (`ReadingOnly.swift`). A key in a file with an ordinary name can be read, as by every session. Codex could be told to open only files that Git tracks; Claude Code has no such rule.
- [ ] **See how well work is cut into pieces.** The Manager of one project can give up to twelve pieces to sessions side by side, each on its own branch. Whether real models cut it so that the pieces fit together afterwards is not known. Pieces cannot depend on each other yet.
- [ ] **Nothing weighs which tool suits a task better.** A command to all projects uses the tool each project used last, and the other one when a plan is used up. A task starts in the tool its owner picks.
- [ ] **Use the plans' limits for a decision.** Home shows how much of them is used, as far as the tools tell. Only a limit that was reached counts so far; nothing slows down before it.
- [ ] There is no signer yet that implements `Docs/AGENT_LOOP_KEYS.md`. A small example would test receipts from end to end.
- [ ] Decide whether to keep the session-metadata import in Sources & Privacy. The session list does more without a click; the import still feeds the evidence records.

## Before a signed release
- [ ] Sign in to each tool from the app with a real account, and let the opt-in live tests run (`Docs/PERSONAL_WORKSPACE.md`).
- [ ] Run `accessibility-audit`. It has not been run since the pages were redesigned. It does not know the command line's lists, the tabs, or the shell yet; `Docs/ACCESSIBILITY.md` has them as checks by hand.
- [ ] Set up Developer ID signing, notarization, a protected `release` environment and the `PROJECT_CONTROL_TEAM_ID` variable; then tag, and run the package, verify-release and clean-machine gates.
- [ ] External evidence: a VoiceOver audit, an Instruments profile, an upgrade and rollback run, a recovery-kit restore on a clean account, and independent security, privacy and accessibility reviews.
- [ ] Confirm a judgment call in the privacy manifest: it declares "Other User Content".

## CI on GitHub
- [ ] **Watch that the two macOS jobs stay well within their time limits.** They used to reach them, because the app and the tests waited for Git on the main thread or on the threads that Swift shares, and a small machine has few of those. Now neither does, and the tests do not start all at once any more (`Scripts/test.sh`). To see such a thing on a Mac with many cores, run the tests with `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`, which leaves Swift one shared thread for each priority. CI samples every stuck test, Git, and Python process and uploads the samples when a step fails or times out.
- [ ] Add Dependabot or Renovate for the action pins and GRDB.
- [ ] Test the x86_64 slice; it only gets smoke coverage.

## Security and storage
- [ ] Detect deleted append-only rows and a checkpoint put back from an older copy: a MAC'd head record per commit plus a generation counter outside the file. Storage-format change; build it with a migration.
- [ ] Decide whether MCP should let an agent identify its own project (stable per-install IDs, a workspace lookup, or sanitized labels). Today it cannot, by design.
- [ ] Key the clear project/workspace ID columns (today unsalted SHA-256 of paths) and the handoff's opaque IDs; needs an identity migration.
- [ ] Bind evidence per workspace for projects with several worktrees.
- [ ] Release hosting settings: a tag deployment rule, required reviewers, environment-only secrets, a tag ruleset. Consider splitting the unsigned build from signing and adding artifact attestations.
- [ ] Move to the data-protection keychain with an app access group once a team identity is available.
- [ ] Move the runs and messages under Plans to append-only tables. The whole checkpoint is still re-encrypted, at most once per second.

### Smaller points
App:
- [ ] Show where a "Next action" came from (source and trust class). A provider's free text appears unattributed and becomes the handoff's recommended action.
- [ ] Re-check the handoff preview for staleness at copy or open time.
- [ ] Move persistence work off the main thread: restore staging and validation, backup creation, history loading and planning on every scan, and checkpoint encryption on every save.
- [ ] Give the conversations under Plans a reduced environment instead of the app's whole environment, and the Manager one without the owner's own variables. Sessions get the environment of a terminal on purpose.

Ingestion and projection:
- [ ] Filter evidence by time. One future-dated item, for example from clock skew during a scan, hides newer evidence of the same source and kind until that date passes.
- [ ] Record the signing key ID on facts from receipts, so a compromised key's facts can be found and retracted (`Docs/AGENT_LOOP_KEYS.md` §7.3).
- [ ] Read Git afresh when a receipt is imported. Today the binding trusts a scan up to 24 hours old.
- [ ] Give session-metadata imports their own source ID. They share one with explicit exports, so a metadata-only import can make old export evidence count as current again.
- [ ] One rejected receipt file marks every project with receipts failed until each gets a valid one, and the 1-hour freshness window makes them go stale hourly.
- [ ] Some per-item failures are dropped without a warning (an invalid task or session ID, files past the depth limit), so coverage can still read "complete".
- [ ] ID hygiene: the receipt ledger is keyed by receipt ID alone, ID strings are joined with an unescaped `|`, and session IDs are not namespaced by source.
- [ ] Projection design: a "conflicting claims" attention rule; attention items that cite their observation IDs; one rule set for `project()` and `revalidatedSnapshot()`; release-ready criteria; global source health joined at projection time; one copy of the history-combining code.

Persistence:
- [ ] Check at kit creation that the wrapped key opens the packaged backup; a useless kit is only discovered at restore time.
- [ ] Use `F_FULLFSYNC` for commits and directory syncs, or document the behaviour under power loss.
- [ ] Three full decrypts per launch; validated copies left behind after a failed restore; the activation journal only rolls forward; no key rotation; `validateIntegrity` loads each project's observations at once.
- [ ] Re-confirm approved folders after a restore.

Release and build:
- [ ] Pin the clean-machine verifier to a reviewed ref. It is checked out from the candidate tag it verifies.
- [ ] Check in the release workflow that the tag commit is an ancestor of `main`.
- [ ] Sign by certificate SHA-1, and keep keychain passwords off the command line.
