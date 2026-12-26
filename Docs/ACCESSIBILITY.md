# Accessibility verification

## Automated gate

`Scripts/accessibility-audit.sh` launches an isolated app instance and uses the
macOS Accessibility API to verify:

- the primary window respects the 980×680 minimum;
- every page exposes a stable identifier; Command-1 through Command-9 activate
  matching pages (Command-4 only in a build that counts tokens), and the Go menu
  opens Sources & Privacy and Settings;
- every visible Accessibility `AXButton` has a title or description;
- a real two-workspace Git scan raises a fingerprint-only identity proposal,
  confirmation and revocation dialogs can be cancelled, and explicit decisions
  update the accessible relationship state;
- a valid bounded Codex fixture imports, while malformed Claude and agent loop
  fixtures produce a visible, sanitized error state;
- Agent loop trust remains disabled without a key ID, its confirmation can be
  cancelled, its revocation dialog can be cancelled, and explicit trust and
  revocation update the accessible state;
- backup creation, restore cancellation, confirmed staged restore, recovery-kit
  creation, the one-time code sheet, and its Return-key default action work;
- deleting only the uniquely named audit Keychain items produces the locked
  screen; empty/invalid recovery codes stay disabled, both recovery dialogs can
  be cancelled, a syntactically valid wrong code fails without unlocking,
  portable recovery succeeds, and the recovered key survives a relaunch;
- the audit launch flag fails closed before persistence bootstrap unless its
  database, receipt, fixture directory, and Keychain service satisfy the
  private-temporary-directory contract.

The tests of the app (`NarrowWindowTests`) check the smallest page that such a window can
have: every control stands inside it, and the answers to a question keep their words.

The terminal or CI runner executing this test must have Accessibility
permission. The script exits with status 77 when permission is absent; that is
an unrun gate, not a pass. All app-owned mutations use a freshly created
temporary database, two generated local Git fixtures, repository-owned bounded
artifact fixtures, a temporary agent-snapshot directory, and a unique temporary
Keychain service. The harness never selects a user file, publishes over the
normal MCP snapshot, or uses external credentials. The existing distribution
smoke independently cycles all eleven pages and proves encrypted first launch
and relaunch.
The screen must be unlocked. A locked Mac can run the receipt smoke but cannot
provide real window/keyboard/assistive-technology evidence.

Run:

```sh
./Scripts/build-app.sh release
./Scripts/accessibility-audit.sh .build/ProjectControl.app
```

## Manual assistive-technology audit

The release reviewer must exercise the notarized candidate, not a debug build:

- Navigate every section, list, form, app dialog, system open/save panel,
  recovery action, identity confirmation/revocation action, and backup/restore
  action using only keyboard and VoiceOver. The automated harness intentionally
  routes fixture files directly to app-owned handlers, so it does not claim
  coverage of Apple's system file panels.
- Confirm spoken labels, values, hints, state, focus order, grouping, heading
  structure, and post-action focus are accurate.
- Confirm stale, partial, failed, unknown, no-go, and blocked states are not
  communicated by color alone.
- Check light, dark, increased-contrast, reduced-transparency, and reduced-motion
  settings; 200% display zoom; and the smallest supported 980×680 window.
- Check long project names, large counts, empty states, errors, and confirmation
  dialogs for truncation or inaccessible content.
- Exercise Home with sessions from both tools: the prompt with its project and tool
  choices, the requests that can be answered there, the row menu, the days in the project
  list, and the menu bar count.
- Talk to the Manager with VoiceOver alone. On an empty page the things to begin with are buttons
  that put their words into the line. While it works, its steps are read as what they are, and
  "Writing the plan" while it writes one. The answer is read, and below it each project that it
  names is a button with the project's name. A line of the app's own says what became of a
  project, and its "Show it" can be reached. The words "start it" start a plan that waits, or it
  is read why not. In the sidebar the Manager is read with how it stands: works, has answered,
  needs you. The same on Home, where a card has the steps and "Open the conversation".
- Give a command to all projects and follow it with VoiceOver alone: the line says that it
  speaks to all projects; while the Manager thinks, and when its plan is there, that is
  read; each project of the plan is a check box with its name, and what is sent there can be
  read; the projects left out are read with their reason; Command-Y starts it. In the panel
  the counts are read as words, each tile as its project with what it does, and what a tile's
  menu does can be reached without the pointer. Answer a session that asks, and leave one.
- Choose the cloud in the line with the keyboard, and with `/cloud`: VoiceOver says where the
  next session runs. In the window about what leaves this Mac every paragraph is read before
  the buttons, none of them is chosen in advance, and Escape closes it. In a plan each row says
  where it runs; one that stays on this Mac says why, and its menu can be opened without the
  pointer. A session in the cloud is read as one, with how it stands; on its page the commits,
  the changed files, and the buttons that bring it home can be reached in this order.
- Exercise a session in each tool from the first prompt to its result: the command line
  with the suggestions for `/`, `$`, `@`, and `#`; the choices after a command, where what
  counts now is read as chosen; the list of keys and signs (`?`); earlier prompts with
  Control-R; text that streams in; a folded and an unfolded step; the menus for how freely
  it works and for the model; a prompt that waits, which is read with the words that say
  when the tool reads it, and is taken back with its button and with the up arrow; Escape
  to stop; and the panel with changes, plan, and details.
- Run a command with `!`: VoiceOver says that the line is one for the shell, what the
  command printed, and that it failed. Stop one, and leave one out of the next prompt.
  Send a second one while the first runs: it is read as waiting, with its two buttons. A
  prompt sent then is read with the command it waits for, "Send now", and "Take back".
- Find a word in a conversation (Command-F, Command-G): the number of places is read, and
  the one that is shown can be reached.
- Exercise every kind of request with VoiceOver: trust, a command, a file change, a
  question with choices, a plan, a form, and a page to open. The heading says what is
  asked, warnings are read as warnings, and the complete request can be read before the
  buttons.
- Exercise the window to sign in: Return opens the page, Escape closes the window, the
  field for the code has a name, and VoiceOver says by itself that the owner is signed in,
  or why not, also while the browser is in front.
- Change an earlier prompt and try again without pointing at it: from the ••• menu, from
  the "Session" menu, from the prompt's context menu, and as a VoiceOver action on it.
- Confirm that the tasks under a project in the sidebar, the tabs of a project, the menu of
  a project, and Command-K can be used without the pointer, and that a row of the sidebar is
  read as its project's name with what waits and what works there.
- Confirm that every key works that a menu shows, also one whose item was grey when the
  menu was open the last time.
- Exercise "Put sessions in projects…" with the keyboard: rows are check boxes that
  say whether they are checked, and the first one checks everything shown.
- Confirm that a project's mark is read as words (its name, what waits, what works)
  and that its ring stands still under Reduce Motion.
- Exercise task/milestone editors, board/list filters, the prompt under Plans, proposal
  selections, monitoring controls, and history with VoiceOver.
- Confirm no hidden destructive action can be triggered without its visible
  confirmation and that progress does not trap focus. Task and milestone Delete,
  Settings Remove access and Disconnect, usage Unassign, and Dismiss proposal
  each ask first and name their target. So do full access, and quitting or turning the
  tools off while a session works.

Record app version, archive SHA-256, macOS build, architecture, assistive
technology/settings, reviewer, date, failures, and linked fixes. This manual
review and an independent accessibility assessment remain external release
evidence; the automated script cannot replace them.
