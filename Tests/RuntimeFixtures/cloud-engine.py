#!/usr/bin/python3
"""Plays the clouds of both tools for the tests: `claude --cloud "task"`,
`claude -p --cloud <ID>`, and `codex exec --cloud`. Its cloud is a folder of the
test, and GitHub is a bare repository there. It never uses the network, and
hands everything else to live-engine.py.

What a test wants stands in the environment:
FIXTURE_GITHUB       the folder with the bare repositories; without it, the
                     folder "github" beside this file
FIXTURE_CLOUD_START  how a start goes: prints, stays, asks, signed-out, refused,
                     busy (only the first time in each project), breaks, silent,
                     beside
FIXTURE_CLOUD_SEND   how a message goes: ok, archived, signed-out, breaks, slow
FIXTURE_CLOUD_WORK   what comes of it: done, needs, goon, steps, none, own-name
FIXTURE_CODEX_CLOUD  how a turn of Codex goes: ok, hangs, waits, refused, lost

A command to all projects says itself what comes of it in each of them, one turn
after the other, as in "atlas: go on, done; harbor: ask; quarry: hang".
"""
import json, os, pathlib, re, signal, subprocess, sys, tempfile, time, uuid

args = sys.argv[1:]
log = os.environ.get("FIXTURE_LOG")
github = pathlib.Path(os.environ.get("FIXTURE_GITHUB") or pathlib.Path(__file__).with_name("github"))


def wish(name, usual):
    return os.environ.get("FIXTURE_" + name, usual)


def note(kind, value):
    if log:
        with open(log, "a") as out:
            out.write(json.dumps({"kind": kind, "value": value}) + "\n")


def say(text):
    sys.stdout.write(text)
    sys.stdout.flush()


def fail(text, code=1):
    sys.stderr.write("Error: " + text + "\n")
    sys.exit(code)


# --- The cloud ----------------------------------------------------------------

def git(folder, *arguments):
    environment = {"PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"}
    command = ["/usr/bin/git", "-c", "user.name=Cloud", "-c", "user.email=cloud@example.invalid"] + list(arguments)
    return subprocess.run(command, cwd=folder, env=environment, capture_output=True, text=True, check=True).stdout.strip()


def repository():
    """The bare repository that the folder's "origin" stands for."""
    return github / pathlib.PurePath(git(os.getcwd(), "config", "--get", "remote.origin.url")).name


def remember(session, branch):
    (github / (session + ".json")).write_text(json.dumps({"branch": branch, "repository": str(repository()), "name": os.path.basename(os.getcwd())}))


def next_turn(session, message):
    """What the session does with this message."""
    file = github / (session + ".json")
    known = json.loads(file.read_text())
    if message.startswith("Stop now."):
        return "goon"
    if "My command to all my projects: “" in message:
        command = message.split("projects: “", 1)[1].split("”", 1)[0]
        known["turns"] = dict(piece.split(": ", 1) for piece in command.split("; ") if ": " in piece).get(known["name"], "done").split(", ")
    turns = known.get("turns", [])
    kind = turns.pop(0) if turns else wish("CLOUD_WORK", "done")
    file.write_text(json.dumps(known))
    return {"go on": "goon", "ask": "needs", "hang": "none"}.get(kind, kind)


def work(session, message):
    """Clones, commits, and pushes, as a session in the cloud does."""
    kind = next_turn(session, message)
    known = json.loads((github / (session + ".json")).read_text())
    if kind == "none":
        return kind
    with tempfile.TemporaryDirectory() as folder:
        git(folder, "clone", "-q", known["repository"], "copy")
        copy = pathlib.Path(folder) / "copy"
        branch = known["branch"]
        if git(copy, "ls-remote", "--heads", "origin", branch):
            git(copy, "switch", "-q", branch)
        else:
            git(copy, "switch", "-q", "-c", branch)
        for step in ["Read the code", "Change it"] if kind == "steps" else ["Do what was asked"]:
            with open(copy / "work.txt", "a") as out:
                out.write(step + ": " + message.splitlines()[0] + "\n")
            git(copy, "add", ".")
            last = {"needs": "Which of the two names is right?\n\nSTATUS: NEEDS ME - tell me the name", "goon": "Half of it is there.\n\nSTATUS: GO ON - the tests are left",
                    "steps": "", "silent": ""}.get(kind, "It works, and the tests pass.\n\nSTATUS: DONE - all of it is there")
            page = "https://claude.ai/code/" + session if session.startswith("session_") else ""
            git(copy, "commit", "-q", "-m", step, "-m", last + "\n\nCo-Authored-By: Cloud <cloud@example.invalid>\n" + page)
        git(copy, "push", "-q", "origin", branch)
    return kind


def work_elsewhere(session, message):
    """The cloud goes on, whatever becomes of the program that asked it."""
    if os.fork():
        return
    os.setsid()
    nothing = os.open(os.devnull, os.O_RDWR)
    for number in range(3):
        os.dup2(nothing, number)
    try:
        work(session, message)
    finally:
        os._exit(0)


def wanted_branch(prompt, session):
    if wish("CLOUD_WORK", "done") == "own-name":
        return "claude/something-else-" + session.split("_")[-1]
    return re.search(r"on the branch `([^`]+)`", prompt).group(1)


# --- Claude Code --------------------------------------------------------------

def claude_start(prompt):
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        fail("--cloud requires an interactive terminal. Non-interactive runs run locally and would silently ignore --cloud.")
    kind = wish("CLOUD_START", "prints")
    say("[Screen Reader Mode: on via env]\r\n")
    if kind == "signed-out":
        fail("Cloud sessions need a claude.ai sign-in. Run `claude auth login` (or /login in a local session), then try again.")
    if kind == "refused":
        fail("Cloud sessions are disabled by your organization's policy. Contact your organization admin to enable them.")
    if kind == "busy" and not (github / ("tried-" + os.path.basename(os.getcwd()))).exists():
        (github / ("tried-" + os.path.basename(os.getcwd()))).touch()
        fail("Too many requests. Try again later.")
    if kind == "breaks":
        fail("fetch failed")
    if kind == "silent":
        sys.exit(0)
    if kind == "asks":
        say("\x1b7\x1b[2JPermission Required: Trust this folder?\r\ny. Yes, I trust this folder\r\nEnter y/n:")
        time.sleep(60)
        sys.exit(1)
    session = "session_" + uuid.uuid4().hex[:24]
    remember(session, wanted_branch(prompt, session))
    say("\x1b[2mCloning the repository\x1b[0m\r")
    if kind == "beside":
        say("Branch feature is not on GitHub. The session starts from main instead.\r\n")
    title = prompt.splitlines()[0]
    if kind == "stays":
        # Drawn in pieces, and it stays open until somebody closes the window.
        say("\x1b[1mCreated\x1b[0m\x1b[1Ccloud session: " + title + "\x1b[2E\x1b[36mhttps://claude.ai/code/" + session[:14])
        time.sleep(0.2)
        say(session[14:] + "\x1b[0m\x1b[1Ewaiting for the first words")
        work_elsewhere(session, prompt)
        for number in range(600):
            say("\rworking %d" % number)
            time.sleep(0.1)
        sys.exit(1)
    say("Created cloud session: " + title + "\r\nView: https://claude.ai/code/" + session + "?from=cli&m=0\r\nResume with: claude --teleport " + session + "\r\n")
    work_elsewhere(session, prompt)


def claude_send(session):
    message = sys.stdin.read()
    note("cloud", {"to": session, "text": message})
    kind = wish("CLOUD_SEND", "ok")
    reasons = {"archived": "cloud session " + session + " is archived and cannot accept new messages", "breaks": "fetch failed",
               "signed-out": "Cloud sessions need a claude.ai sign-in. Run `claude auth login` (or /login in a local session), then try again."}
    if kind == "slow":
        time.sleep(60)
    if kind in reasons:
        print(json.dumps({"ok": False, "session_id": session, "error": reasons[kind]}))
        fail("failed to send message to cloud session " + session + ": " + reasons[kind])
    if (github / (session + ".json")).exists():
        work(session, message)
    print(json.dumps({"ok": True, "session_id": session, "url": "https://claude.ai/code/" + session + "?from=cli&m=0"}))


# --- Codex --------------------------------------------------------------------

def codex_turn(thread):
    prompt = sys.stdin.read()
    note("cloud", {"to": thread, "text": prompt})
    kind = wish("CODEX_CLOUD", "ok")

    def tell(value):
        say(json.dumps(value) + "\n")

    def message(text):
        tell({"type": "item.completed", "item": {"id": "item_" + uuid.uuid4().hex[:6], "type": "agent_message", "text": text}})

    if kind == "signed-out":
        fail("Sign in with ChatGPT and reopen Codex to use Cloud.")
    if kind == "refused":
        fail("remote thread already has an active turn")
    if thread is None:
        thread = str(uuid.uuid4())
    if "on the branch `" in prompt:
        remember(thread, wanted_branch(prompt, thread))
    tell({"type": "thread.started", "thread_id": thread})
    if kind == "lost":
        fail("Check Cloud thread " + thread + " (message 1) before retrying submission")
    tell({"type": "turn.started"})
    tell({"type": "item.started", "item": {"id": "item_1", "type": "command_execution", "command": "ls", "aggregated_output": "", "status": "in_progress"}})
    tell({"type": "item.completed", "item": {"id": "item_1", "type": "command_execution", "command": "ls", "aggregated_output": "README.md", "exit_code": 0, "status": "completed"}})
    if kind == "waits":
        fail("Cloud thread " + thread + " is waiting for approval or user input. Open it in an interactive client to continue.")
    if kind == "hangs":
        def stop(number, frame):
            note("cloud", {"signal": signal.Signals(number).name})
            # The turn ends there, and Codex says no word about it.
            os._exit(1)
        signal.signal(signal.SIGINT, stop)
        signal.signal(signal.SIGTERM, lambda number, frame: (note("cloud", {"signal": "SIGTERM"}), os._exit(143)))
        message("I am reading the code")
        time.sleep(60)
    done = work(thread, prompt)
    if done == "none":
        time.sleep(60)
    tell({"type": "item.completed", "item": {"id": "item_2", "type": "file_change", "changes": [{"path": "work.txt", "kind": "add"}], "status": "completed"}})
    message("It works.\n\n" + {"needs": "STATUS: NEEDS ME - which name?", "goon": "STATUS: GO ON - the tests are left", "silent": ""}.get(done, "STATUS: DONE - all of it is there"))
    tell({"type": "turn.completed", "usage": {"input_tokens": 1, "output_tokens": 1}})


if args[:1] == ["--cloud"]:
    # Without these Claude Code sends no repository from this Mac.
    note("start", {"args": args, "cwd": os.getcwd(), "maySend": "CLAUDE_CODE_DISABLE_FEATURE_FLAGS" not in os.environ})
    claude_start(args[1])
elif args[:2] == ["-p", "--cloud"]:
    note("start", {"args": args, "cwd": os.getcwd()})
    assert args[3:] == ["--output-format", "json"], args
    claude_send(args[2])
elif args[:3] == ["exec", "--cloud", "--json"]:
    note("start", {"args": args, "cwd": os.getcwd()})
    assert args[3] == "-C" and os.path.samefile(args[4], os.getcwd()) and args[5:] == ["-"], args
    codex_turn(None)
elif args[:4] == ["exec", "resume", "--cloud", "--json"]:
    note("start", {"args": args, "cwd": os.getcwd()})
    assert args[5:] == ["-"], args
    codex_turn(args[4])
else:
    engine = pathlib.Path(__file__).with_name("live-engine.py")
    os.execv(sys.executable, [sys.executable, str(engine)] + args)
