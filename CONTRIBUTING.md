# Contributing

Bug reports, ideas, and pull requests are welcome. For a larger change, open an issue first,
so that we can agree on the way before you write it.

## Keep private things out

Project Control handles your conversations, your projects, and your sign-ins. Before you post
anything, take out session text, names of private projects, paths with your account name,
databases, and keys. For a weakness in security, follow [SECURITY.md](SECURITY.md) and do not
open a public issue.

## Build and test

You need macOS 15 or newer, and Xcode 26 or its Command Line Tools.

```sh
swift build
./Scripts/verify-static.sh
./Scripts/test.sh
PROJECT_CONTROL_SMOKE_HIDDEN=1 ./Scripts/smoke-app.sh
PROJECT_CONTROL_SMOKE_HIDDEN=1 ./Scripts/smoke-workspace.sh
```

The tests use stand-ins for Codex, Claude Code, and GitHub's program `gh`. They need no account,
send no prompt, and use nothing of your plan. A few more tests run the tools you installed. They are off by
default; the [workspace guide](Docs/PERSONAL_WORKSPACE.md#acceptance-evidence) says how to
turn them on, and which of them use your plan.

## What a change has to keep to

- Nothing leaves the Mac that its owner did not send: no telemetry, no server of our own.
  A prompt never goes out twice by itself.
- Text from a tool, a repository, or a file is shown with its hidden characters written out,
  and never becomes a command by itself.
- The app has no entitlements, and no password or token of a tool passes through it.
- Tests and documents use made-up names. `verify-static.sh` refuses lines that name your home
  folder.
- A change comes with a test that fails without it, and with the documents that describe it.

[DESIGN.md](DESIGN.md) explains the structure and the rules behind it, and
[TODO.md](TODO.md) lists what is still open. By contributing you agree that your work is
published under the [MIT License](LICENSE).
