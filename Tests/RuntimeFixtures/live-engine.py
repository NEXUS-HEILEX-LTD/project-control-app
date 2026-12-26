#!/usr/bin/python3
"""Plays Claude Code's stream channel or Codex's app server for the tests of
live sessions, and lets a test sign in to either. What the prompt says decides
what happens. It never uses the network or a browser, and it writes only where
the test tells it to."""
import datetime, json, os, pathlib, re, select, subprocess, sys, threading, time, uuid

args = sys.argv[1:]
log = os.environ.get("FIXTURE_LOG")
# IDs are never used twice, also not after a restart.
run_id = uuid.uuid4().hex[:8]
speaking = threading.Lock()


def emit(value):
    with speaking:
        print(json.dumps(value), flush=True)


def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat()


def note(kind, value):
    if log:
        with open(log, "a") as out:
            out.write(json.dumps({"kind": kind, "value": value}) + "\n")


note("start", {"args": args, "cwd": os.getcwd(), "stateEvents": os.environ.get("CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS"),
               "nested": "CLAUDECODE" in os.environ})


# --- Who is signed in ---------------------------------------------------------

def account(tool):
    """The account the test left for this tool: "plan", "console" (Claude Code
    billed per use), or "expired", which the tool itself takes for a good one.
    None: nobody is signed in."""
    if "FIXTURE_ACCOUNTS" not in os.environ:
        return "plan"
    file = pathlib.Path(os.environ["FIXTURE_ACCOUNTS"]) / tool
    return file.read_text().strip() if file.exists() else None


def approved(tool):
    """Whether the owner is done on the sign-in page. The tool keeps the account
    they chose there."""
    page = pathlib.Path(os.environ["FIXTURE_ACCOUNTS"]) / (tool + "-page")
    if not page.exists():
        return False
    page.rename(page.with_name(tool))
    return True


def claude_auth():
    if args[1] == "status":
        kind = account("claude")
        emit({"loggedIn": kind is not None, "authMethod": {None: "none", "console": "console"}.get(kind, "claude.ai"), "subscriptionType": "pro" if kind else None})
        sys.exit(0 if kind else 1)
    assert args == ["auth", "login"]
    print("Opening browser to sign in…\nIf the browser didn't open, visit:")
    print(os.environ.get("FIXTURE_ADDRESS", "https://claude.ai/oauth/authorize?code=true&state=fixture"))
    print("Paste code here if prompted > ", end="", flush=True)
    while not approved("claude"):
        if not select.select([sys.stdin], [], [], 0.02)[0]:
            continue
        code = sys.stdin.readline().strip()
        note("in", {"code": code})
        if code != "right#code":
            print("Couldn't log in: That code wasn't accepted. Sign in again to get a new code.", file=sys.stderr)
            sys.exit(1)
        (pathlib.Path(os.environ["FIXTURE_ACCOUNTS"]) / "claude").write_text("plan")
        break
    print("Login successful.")


# --- The Manager --------------------------------------------------------------

READING = "project_control_reading"
AGAIN = "The block at the end of your last answer could not be read"


def planned(text, work, where="any", stop=(), left=()):
    """An answer that ends with a plan."""
    return text + "\n\n```project-control-plan\n" + json.dumps(
        {"instruction": "Finish it.", "work": work, "stop": list(stop), "left": list(left), "where": where}) + "\n```"


def search(facts, topic):
    """Really looks into the folders that it was given: what it did, and the
    projects in which the words stand, each with the file."""
    steps, found = [], []
    for project in facts:
        if "reads" not in project:
            continue
        files = [file for file in sorted(pathlib.Path(project["reads"]).rglob("*.md")) if topic.lower() in file.read_text().lower()]
        steps.append(("search", topic, project["reads"], "\n".join(map(str, files)) or "No files found"))
        for file in files[:1]:
            steps.append(("read", str(file), None, file.read_text()))
            found.append((project["name"], str(file.relative_to(project["reads"]))))
    return steps, found


def manage(told, command, memory, folders, isOver=False):
    """What the Manager does with a message: the steps in which it looks, and its
    answer. None instead of that: it says nothing at all. In a command every
    project without a version is to be finished. The Manager of one project makes
    one piece of each name in it, as in "map: done; guide: ask". `memory` is what
    this conversation knows; with `isOver` it only remembers."""
    if command.startswith(AGAIN):
        command, told = memory["command"], memory["told"]
        memory["tries"] += 1
    else:
        memory.update(command=command, told=told, tries=1)
    facts = json.loads(told.rsplit("\n", 2)[1])
    if not isOver:
        assert all(project["reads"] in folders for project in facts if "reads" in project), "It is told to read where it may not"
        note("asked", {"command": command, "projects": facts, "prompt": told + "\n" + command, "try": memory["tries"]})
    if command == "hang":
        return [], None
    if command.startswith("garbled once: "):
        command = command.split(": ", 1)[1] if memory["tries"] > 1 else "garbage"
    if command == "garbage":
        return [], "I start all of them.\n\n```project-control-plan\n{\"work\": [\n```"
    if command.startswith("How many"):
        return [], "%d projects." % len(facts)
    if command.startswith("Which of them"):
        return [], "The first of them is **%s**." % memory["found"][0][0] if memory.get("found") else "I do not know which ones you mean."
    topic = re.search(r"to do with ([^?.]+)", command)
    if topic:
        steps, memory["found"] = search(facts, topic[1]) if not isOver or facts else ([], [])
        if not memory["found"]:
            return steps, "No project has to do with %s. I searched the files of %d projects." % (topic[1], len(steps))
        return steps, "%d of them:\n\n" % len(memory["found"]) + "\n".join("- **%s**: `%s` is about %s." % (name, file, topic[1]) for name, file in memory["found"])
    where = "cloud" if "in the cloud" in command else "mac" if "on my Mac" in command else "branches" if "on branches" in command else "any"
    if "The project, as JSON" in told:
        first = [session["id"] for session in facts[0].get("sessions", [])][:1] if "that session" in command else []
        names = [piece.split(": ")[0] for piece in command.split("; ") if ": " in piece] or ["work"]
        return [], planned("I start %d sessions." % len(names), where=where,
                           work=[{"project": facts[0]["id"], "title": name, "detail": "Only the " + name + ".", "session": (first or [""])[0] if number == 0 else "", "tool": "any"}
                                 for number, name in enumerate(names)])
    failed, asks = "those that failed" in command, " Shall I take all of them?" if "with a question" in command else ""
    chosen = [project for project in facts if ("failed" in project.get("lastCommand", "") if failed else not project["versions"])]
    sessions = [session for project in facts for session in project.get("sessions", [])]

    def session(project):
        known = [session["id"] for session in project.get("sessions", []) if not failed or "failed" in session.get("work", "")]
        return known[0] if known and (failed or "that session" in command) else ""
    return [], planned("I start %d projects." % len(chosen) + asks, where=where,
                       work=[{"project": project["id"], "title": "Finish " + project["name"], "detail": "", "session": session(project),
                              "tool": "codex" if "with Codex" in command else "any"} for project in chosen],
                       stop=[session["id"] for session in sessions if session["state"] == "works now"] if "stop" in command else [],
                       left=[{"project": project["id"], "reason": "It has " + project["versions"][0].split()[0]} for project in facts if project["versions"]])


def told_and_said(texts):
    """What the app told it with a message, and the owner's own words."""
    told = [text for text in texts if text.startswith("<project-control-facts>")]
    return told[-1] if told else "", "\n\n".join(text for text in texts if not text.startswith("<project-control-facts>"))


REPORTS = {"done": "All of it is there.\n\nSTATUS: DONE - ready", "go on": "A part of it is there.\nSTATUS: GO ON - the rest", "idle": "STATUS: GO ON",
           "ask": "Which licence?\n**STATUS: NEEDS ME** - which licence?", "silent": "Hello from the fixture"}


def spoken(text):
    """What it is to answer, word for word: "say: this". Asked what comes next, it
    has two things."""
    if "propose up to five next steps" in text:
        return "It is an early draft. The tests are missing.\n\nNEXT: Write tests for the map reader.\n2. **NEXT:** Check every link in the guide. This is worth doing every Monday."
    return text[4:].strip() if text.startswith("say:") else None


def leave(folder, name, commits):
    """Real work: a file with this name, and a commit where it is to make one."""
    (pathlib.Path(folder) / (name + ".txt")).write_text("by " + name + "\n")
    for arguments in [["add", "."], ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-q", "-m", "Add " + name]] if commits else []:
        subprocess.run(["/usr/bin/git", *arguments], cwd=folder, check=True, capture_output=True, env={"GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin"})


def next_part(text, memory, folder, isOver=False):
    """What a session of such a command does in this turn. The command itself says
    so, as in "atlas: go on, done; harbor: ask"; otherwise it is done at once.
    "commit" and "write" are done, and leave a file behind. A prompt of the owner
    can say so as well: "commit map". A pull request says it in its title. Where
    a merge was begun, it takes the marks out. None: it has nothing to do with a
    command."""
    if text.startswith("Your pull request #"):
        memory["repairs"] = memory.get("repairs", 0) + 1
        kind = text.split("“", 1)[1].split(" ")[0]
        if kind in ("write", "commit") and not isOver:
            leave(folder, "repair-%d" % memory["repairs"], kind == "commit")
        return None if isOver else "done"
    if text.startswith("The branch `") and "has begun to merge it" in text:
        # As in a sandbox that keeps Git's own folder closed: only files change.
        for line in [] if isOver else text.split("\n"):
            if line.startswith("- ") and line.endswith(": both changes are marked in it"):
                (pathlib.Path(folder) / line[2:].split(": ")[0]).write_text("by both\n")
        return None if isOver else "done"
    words = text.split(" ")
    if words[0] in ("write", "commit") and len(words) == 2:
        return None if isOver else leave(folder, words[1], words[0] == "commit")
    if text == "used up":  # the plan is, in the middle of this turn
        return None if isOver else "limit"
    if "STATUS" not in text:
        return None
    for mark in ("My command to all my projects: “", "My command for this project: “"):
        if mark in text:
            pieces = dict(piece.split(": ", 1) for piece in text.split(mark, 1)[1].split("”", 1)[0].split("; ") if ": " in piece)
            memory["name"] = os.path.basename(folder) if "all" in mark else text.split("\n", 1)[0]
            memory["parts"] = pieces.get(memory["name"], "done").split(", ")
    parts = memory.get("parts", [])
    part = parts.pop(0) if parts else "done"
    if part in ("write", "commit"):
        if not isOver:
            leave(folder, memory["name"], part == "commit")
        return "done"
    return part


# --- Claude Code --------------------------------------------------------------

def claude():
    def option(name):
        return args[args.index(name) + 1] if name in args else None

    manages = "--restricted" in args  # it is the Manager, who only reads
    if manages:
        assert option("--tools") == "Read,Grep,Glob" and option("--permission-prompts") == "none" and "--strict-mcp-config" in args
        rules = json.loads(option("--settings"))
        assert rules["disableAllHooks"] and "Read(//**/.env)" in rules["permissions"]["deny"]
        folders = rules["permissions"]["additionalDirectories"]
    signed = account("claude")
    home = pathlib.Path(os.environ["CLAUDE_CONFIG_DIR"]) / "projects" / "fixture"
    home.mkdir(parents=True, exist_ok=True)
    resumed = option("--resume")
    session = option("--session-id") or resumed
    if resumed and not (home / (resumed + ".jsonl")).exists():
        print("No conversation found with session ID: " + resumed, file=sys.stderr)
        sys.exit(1)
    if not resumed and (home / (session + ".jsonl")).exists():
        print("Error: Session ID " + session + " is already in use.", file=sys.stderr)
        sys.exit(1)
    # A copy takes the rows over, up to and with the message it is to end at.
    earlier = [json.loads(line) for line in open(home / (resumed + ".jsonl"))] if resumed else []
    place = option("--resume-session-at")
    if place:
        found = [index for index, row in enumerate(earlier) if row.get("uuid") == place]
        if not found:
            print("No message found with message.uuid of: " + place, file=sys.stderr)
            sys.exit(1)
        earlier = earlier[:found[0] + 1]
    copied = earlier if "--fork-session" in args else []
    state = {"running": False, "idle": True, "waiting": None, "queued": [], "turn": [], "mode": option("--permission-mode"), "count": 0, "used": 0,
             "last": next((row["uuid"] for row in reversed(earlier) if row.get("uuid")), None)}
    for row in earlier:
        if row["type"] == "user":
            said = row["message"]["content"]  # a string in older rows
            if manages:
                manage(*told_and_said([part["text"] for part in said if part["type"] == "text"]), state, [], isOver=True)
                continue
            next_part(said if isinstance(said, str) else said[-1].get("text", ""), state, os.getcwd(), isOver=True)

    def keep(kind, identity, timestamp, **more):
        """One row of the transcript, below the one before it."""
        rows = [dict(row, sessionId=session) for row in copied]
        copied.clear()
        rows.append(dict({"parentUuid": state["last"], "type": kind, "uuid": identity, "sessionId": session, "timestamp": timestamp, "cwd": os.getcwd()}, **more))
        state["last"] = identity
        with open(home / (session + ".jsonl"), "a") as out:
            out.writelines(json.dumps(row) + "\n" for row in rows)

    def send(value):
        emit(dict(value, uuid=str(uuid.uuid4()), session_id=session))

    def echo(prompt):
        emit(dict(prompt, isReplay=True, session_id=session))

    def begin(prompt):
        state["running"] = True
        state["turn"] = [prompt["uuid"]]
        keep("user", prompt["uuid"], now(), message=prompt["message"])
        if state["idle"]:
            state["idle"] = False
            send({"type": "system", "subtype": "session_state_changed", "state": "running"})
        send({"type": "system", "subtype": "init", "model": option("--model") or "fixture-model", "permissionMode": state["mode"], "cwd": os.getcwd()})

    def say(text, isWhole=True):
        state["count"] += 1
        message = "msg_%s_%d" % (run_id, state["count"])
        stream = lambda event: send({"type": "stream_event", "event": event, "parent_tool_use_id": None})
        stream({"type": "message_start", "message": {"id": message}})
        stream({"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}})
        half = max(1, len(text) // 2)
        for piece in (text[:half], text[half:] if isWhole else ""):
            if piece:
                stream({"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": piece}})
        if not isWhole:
            return
        answer = {"id": message, "role": "assistant", "model": "fixture-model", "content": [{"type": "text", "text": text}],
                  "usage": {"input_tokens": 100, "output_tokens": 20}}
        send({"type": "assistant", "parent_tool_use_id": None, "message": answer})
        # The tokens it took are read from the transcript.
        keep("assistant", str(uuid.uuid4()), now(), message=answer)

    def call(tool, values):
        state["count"] += 1
        identity = "toolu_%s_%d" % (run_id, state["count"])
        send({"type": "assistant", "parent_tool_use_id": None, "message": {"id": "msg_%s_%d" % (run_id, state["count"]), "role": "assistant", "model": "fixture-model",
              "content": [{"type": "tool_use", "id": identity, "name": tool, "input": values}]}})
        return identity

    def result(identity, text, structured=None, error=False):
        send({"type": "user", "parent_tool_use_id": None, "tool_use_result": structured,
              "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": identity, "content": text, "is_error": error}]}})

    def finish(subtype="success", reason="completed"):
        turn = state["turn"]
        state["used"] += 1
        state.update(running=False, waiting=None, turn=[])
        if reason.startswith("aborted"):  # Claude Code notes a stop in the conversation, and then ends the turn.
            state["count"] += 1
            send({"type": "user", "uuid": "stop-%s-%d" % (run_id, state["count"]), "parent_tool_use_id": None,
                  "message": {"role": "user", "content": [{"type": "text", "text": "[Request interrupted by user]"}]}})
        send({"type": "result", "subtype": subtype, "is_error": subtype != "success" or reason == "api_error", "terminal_reason": reason, "duration_ms": 1200, "result": "",
              "user_message_uuids": turn, "queued_turn_count": len(state["queued"]), "usage": {"input_tokens": 100, "output_tokens": 20},
              # Of all turns since it was started, and here not of those before.
              "modelUsage": {"fixture-model": {"contextWindow": 200000, "inputTokens": 300 * state["used"], "cacheReadInputTokens": 700 * state["used"], "outputTokens": 40 * state["used"]}
                             if manages else {"contextWindow": 200000, "inputTokens": 100 * state["used"], "outputTokens": 20 * state["used"]}}})
        if state["queued"]:
            return run(state["queued"].pop(0))
        state["idle"] = True
        send({"type": "system", "subtype": "session_state_changed", "state": "idle"})

    def ask(tool, values, **more):
        identity = call(tool, values)
        request = "ask-%d" % state["count"]
        emit({"type": "control_request", "request_id": request, "request": dict({"subtype": "can_use_tool", "tool_name": tool, "input": values,
              "tool_use_id": identity}, **more)})
        state["waiting"] = (request, identity, tool)

    def direct(prompt):
        """A turn of the Manager. With "slowly: " it never comes to its end."""
        told, command = told_and_said([part["text"] for part in prompt["message"]["content"] if part["type"] == "text"])
        if command == "permission":  # which it has nobody to ask for
            return ask("Bash", {"command": "make release"})
        isSlow = command.startswith("slowly: ")
        steps, answer = manage(told, command.split(": ", 1)[1] if isSlow else command, state, folders)
        for number, (kind, what, place, output) in enumerate(steps):
            identity = call("Grep", {"pattern": what, "path": place}) if kind == "search" else call("Read", {"file_path": what})
            if not isSlow or number < len(steps) - 1:
                result(identity, output)
        if answer is None:
            return
        note("planned", {"model": option("--model")})
        say(answer, isWhole=not isSlow)
        if not isSlow:
            finish()

    def run(prompt):
        begin(prompt)
        text = prompt["message"]["content"][-1].get("text", "").strip()  # commands the owner ran stand before it
        state["busy"] = text == "busy"  # a long step: what comes meanwhile is read after it
        if text == "/context":  # Claude Code echoes a command of its own only after what that says
            say("Half full")
            echo(prompt)
            return finish()
        echo(prompt)
        if signed == "expired" and text not in ("hang", "busy"):
            send({"type": "assistant", "error": "authentication_failed", "parent_tool_use_id": None, "message": {"id": "msg_%s_x" % run_id, "role": "assistant",
                  "model": "<synthetic>", "content": [{"type": "text", "text": "Login expired · Please run /login"}]}})
            return finish(reason="api_error")
        if manages and not text.startswith("/"):
            return direct(prompt)
        part = next_part(text, state, os.getcwd())
        text = part or text
        if text in REPORTS:
            if text in ("done", "go on"):
                result(call("Edit", {"file_path": os.getcwd() + "/a.txt", "old_string": "one", "new_string": "two"}), "done")
            say(REPORTS[text])
            return finish()
        if text == "limit":
            send({"type": "rate_limit_event", "rate_limit_info": {"status": "rejected", "rateLimitType": "five_hour", "resetsAt": time.time() + 3600}})
        if part in ("fail", "limit"):
            return finish("error_during_execution", "api_error")
        if text == "crash":
            print("The fixture was told to crash", file=sys.stderr, flush=True)
            os._exit(3)
        if text in ("hang", "busy"):
            return
        if text == "permission":
            return ask("Bash", {"command": "make release", "description": "Build it"}, permission_suggestions=[
                {"type": "addRules", "behavior": "allow", "destination": "localSettings", "rules": [{"toolName": "Bash", "ruleContent": "make:*"}]}])
        if text == "question":
            return ask("AskUserQuestion", {"questions": [{"question": "Which one?", "header": "Choice", "multiSelect": False,
                                                          "options": [{"label": "First", "description": "The first"}, {"label": "Second"}]}]})
        if text == "plan":
            return ask("ExitPlanMode", {"plan": "1. Do it"})
        if text == "edit":
            identity = call("Edit", {"file_path": os.getcwd() + "/a.txt", "old_string": "one", "new_string": "two"})
            result(identity, "done", {"filePath": os.getcwd() + "/a.txt", "type": "update",
                   "structuredPatch": [{"oldStart": 4, "oldLines": 1, "newStart": 4, "newLines": 1, "lines": ["-one", "+two"]}]})
            say("Changed.")
            return finish()
        say(spoken(text) or "Hello from the fixture")
        finish()

    def answered(message):
        response = message["response"]
        if not state["waiting"] or response["request_id"] != state["waiting"][0]:
            return
        request, identity, tool = state["waiting"]
        state["waiting"] = None
        if response["subtype"] == "error":
            result(identity, response["error"], error=True)
            return say("Then without it."), finish()
        decision = response["response"]
        for update in decision.get("updatedPermissions", []):
            if update["type"] == "setMode":
                state["mode"] = update["mode"]
        if decision["behavior"] == "deny":
            result(identity, decision["message"], "User rejected tool use", error=True)
            return finish("error_during_execution", "aborted_tools") if decision.get("interrupt") else (say("Then differently."), finish())
        if tool == "AskUserQuestion":
            result(identity, "answered", {"answers": decision["updatedInput"]["answers"]})
        elif tool == "ExitPlanMode":
            result(identity, "approved", {"plan": decision["updatedInput"]["plan"]})
        else:
            result(identity, "built", {"stdout": "built\n", "stderr": "", "interrupted": False})
        say("Done.")
        finish()

    def control(message):
        request = message["request"]
        kind, answer = request["subtype"], {}
        if kind == "initialize":
            answer = {"commands": [{"name": "compact", "description": "Make room", "argumentHint": "[instructions]"}, {"name": "hello", "description": "Say hello"}],
                      "models": [{"value": "default", "displayName": "Default", "description": "Recommended"},
                                 {"value": "fixture-model", "displayName": "Fixture", "description": "For tests", "supportedEffortLevels": ["low", "high"]}],
                      "account": {None: {"tokenSource": "none", "apiProvider": "firstParty"}, "console": {"apiKeySource": "/login managed key", "apiProvider": "firstParty"}}.get(
                          signed, json.loads(os.environ.get("FIXTURE_ACCOUNT", '{"apiProvider": "firstParty", "subscriptionType": "pro"}'))),
                      "session_state": "idle", "current_permission_mode": state["mode"]}
        elif kind == "set_permission_mode":
            if request["mode"] == "bypassPermissions" and "--allow-dangerously-skip-permissions" not in args:
                return emit({"type": "control_response", "response": {"subtype": "error", "request_id": message["request_id"], "error": "bypass_not_launched"}})
            state["mode"] = request["mode"]
            answer = {"mode": request["mode"]}
        elif kind == "interrupt":
            cancelled = [prompt["uuid"] for prompt in state["queued"]]
            state["queued"] = []
            answer = {"still_queued": [], "cancelled": cancelled}
            emit({"type": "control_response", "response": {"subtype": "success", "request_id": message["request_id"], "response": answer}})
            if state["running"]:
                if state["waiting"]:
                    emit({"type": "control_cancel_request", "request_id": state["waiting"][0]})
                finish("error_during_execution", "aborted_streaming")
            return
        elif kind == "cancel_async_message":
            before = len(state["queued"])
            state["queued"] = [prompt for prompt in state["queued"] if prompt["uuid"] != request["message_uuid"]]
            answer = {"cancelled": len(state["queued"]) < before}
        emit({"type": "control_response", "response": {"subtype": "success", "request_id": message["request_id"], "response": answer}})

    for line in sys.stdin:
        message = json.loads(line)
        note("to the Manager" if manages else "in", message)
        if message["type"] == "control_request":
            control(message)
        elif message["type"] == "control_response":
            answered(message)
        elif message["type"] == "user":
            if not state["running"]:
                run(message)
            elif message.get("priority") == "next" and not state["waiting"] and not state["busy"]:
                # Read between two steps of the same turn.
                state["turn"].append(message["uuid"])
                echo(message)
                say("Read it on the way.")
                finish()
            else:
                state["queued"].append(message)


# --- Codex --------------------------------------------------------------------

def codex():
    # A service reads the account once, when it starts.
    threads, state = {}, {"count": 0, "account": account("codex"), "login": None, "plans": False}

    def tell(method, values):
        emit({"method": method, "params": values})

    def hold(name):
        """Waits for a file that the test makes, as if something took long, and
        no longer than the test is there."""
        while name in os.environ and not os.path.exists(os.environ[name]) and os.getppid() != 1:
            time.sleep(0.02)

    def old():
        """What a thread that this process did not start holds."""
        return {"items": [{"turnId": "t1", "item": {"type": "userMessage", "id": "a", "clientId": None, "content": [{"type": "text", "text": "Old question"}]}, "completedAtMs": 1766000000000},
                          {"turnId": "t1", "item": {"type": "agentMessage", "id": "b", "text": "Old answer"}, "completedAtMs": 1766000005000}],
                "turns": [{"id": "t1", "status": "completed", "durationMs": 5000, "completedAt": 1766000005, "startedAt": 1766000000}]}

    def item(thread, kind, value, turn):
        if kind == "completed":
            threads[thread]["items"].append({"turnId": turn, "item": value, "completedAtMs": 1766000006000 + state["count"] * 1000})
        tell("item/" + kind, {"threadId": thread, "turnId": turn, "item": value})

    def finish(thread, status="completed", error=None):
        if status == "completed" and state["account"] != "plan":
            status, error = "failed", {"message": "Your access token could not be refreshed. Please sign in again.", "codexErrorInfo": "unauthorized", "additionalDetails": None}
            tell("error", {"threadId": thread, "turnId": threads[thread]["turn"], "error": error, "willRetry": False})
        turn = threads[thread].pop("turn", None)
        threads[thread].pop("ask", None)
        threads[thread]["turns"].append({"id": turn, "status": status, "durationMs": 1500, "completedAt": 1766000006 + state["count"], "startedAt": 1766000005 + state["count"], "error": error})
        tell("turn/completed", {"threadId": thread, "turn": {"id": turn, "status": status, "items": [], "durationMs": 1500, "error": error}})

    def say(thread, text):
        state["count"] += 1
        identity, turn = "item-%s-%d" % (run_id, state["count"]), threads[thread]["turn"]
        half = max(1, len(text) // 2)
        for piece in (text[:half], text[half:]):
            tell("item/agentMessage/delta", {"threadId": thread, "turnId": turn, "itemId": identity, "delta": piece})
        item(thread, "completed", {"type": "agentMessage", "id": identity, "text": text}, turn)
        count_tokens(thread)

    def count_tokens(thread):
        """Codex keeps its counts in a file of its own for each thread."""
        if "CODEX_HOME" not in os.environ:
            return
        folder = pathlib.Path(os.environ["CODEX_HOME"]) / "sessions"
        folder.mkdir(parents=True, exist_ok=True)
        threads[thread]["tokens"] = tokens = threads[thread].get("tokens", 0) + 100
        file = folder / (thread + ".jsonl")
        rows = [] if file.exists() else [{"type": "session_meta", "timestamp": now(), "payload": {"id": thread, "cwd": threads[thread]["cwd"]}}]
        rows.append({"type": "event_msg", "timestamp": now(), "payload": {"type": "token_count", "info": {"total_token_usage": {
            "input_tokens": tokens, "cached_input_tokens": 0, "output_tokens": tokens, "total_tokens": tokens * 2}}}})
        with file.open("a") as out:
            out.writelines(json.dumps(row) + "\n" for row in rows)

    def ask(thread, method, values, value=None):
        state["count"] += 1
        identity = "item-%s-%d" % (run_id, state["count"])
        if value:
            item(thread, "started", dict(value, id=identity), threads[thread]["turn"])
        request = 1000 + state["count"]
        threads[thread]["ask"] = (request, identity, value)
        source = values.pop("fromAgent", thread)
        emit({"id": request, "method": method, "params": dict(values, threadId=source, turnId=threads[thread]["turn"], itemId=identity)})

    def login_ended(identity, error=None):
        state["login"] = None
        tell("account/login/completed", {"loginId": identity, "success": error is None, "error": error})

    def wait_for_page(identity):
        while state["login"] == identity:
            if approved("codex"):
                state["account"] = account("codex")
                login_ended(identity)
                tell("account/updated", {"authMode": "chatgpt", "planType": "plus"})
            time.sleep(0.02)

    def direct(thread, texts):
        """A turn of the Manager. With "slowly: " it never comes to its end."""
        told, command = told_and_said(texts)
        if command == "permission":  # which it has nobody to ask for
            return ask(thread, "item/commandExecution/requestApproval", {"command": "make release", "cwd": threads[thread]["cwd"]})
        isSlow = command.startswith("slowly: ")
        steps, answer = manage(told, command.split(": ", 1)[1] if isSlow else command, threads[thread]["manages"], threads[thread]["roots"])
        for number, (kind, what, place, output) in enumerate(steps):
            state["count"] += 1
            action = {"type": "search", "query": what, "path": place} if kind == "search" else {"type": "read", "name": os.path.basename(what), "path": what}
            value = {"type": "commandExecution", "id": "item-%s-%d" % (run_id, state["count"]), "command": "rg -l '%s' %s" % (what, place) if place else "cat " + what,
                     "cwd": threads[thread]["cwd"], "status": "inProgress", "commandActions": [dict(action, command="")]}
            item(thread, "started", value, threads[thread]["turn"])
            if not isSlow or number < len(steps) - 1:
                item(thread, "completed", dict(value, status="completed", aggregatedOutput=output, exitCode=0), threads[thread]["turn"])
        if answer is None:
            return
        note("planned", {"model": threads[thread]["model"]})
        if isSlow:
            return tell("item/agentMessage/delta", {"threadId": thread, "turnId": threads[thread]["turn"], "itemId": "item-%s-slow" % run_id, "delta": answer[:len(answer) // 2]})
        say(thread, answer)
        said = sum(1 for row in threads[thread]["items"] if row["item"]["type"] == "agentMessage")
        use = lambda times: {"totalTokens": 1040 * times, "cachedInputTokens": 700 * times, "outputTokens": 40 * times}
        tell("thread/tokenUsage/updated", {"threadId": thread, "tokenUsage": {"last": use(1), "total": use(said), "modelContextWindow": 200000}})
        finish(thread)

    def run(thread, text, texts):
        threads[thread]["busy"] = text == "busy"  # a long step: what comes meanwhile is read after it
        if state["account"] != "plan" and text not in ("hang", "busy", "permission"):
            return finish(thread)  # which says that the sign-in is not taken
        if "manages" in threads[thread]:
            return direct(thread, texts)
        text = next_part(text, threads[thread], threads[thread]["cwd"]) or text
        if text in REPORTS:
            if text in ("done", "go on"):
                state["count"] += 1
                item(thread, "completed", {"type": "commandExecution", "id": "item-%s-%d" % (run_id, state["count"]), "command": "make", "cwd": threads[thread]["cwd"], "status": "completed",
                                           "commandActions": [], "aggregatedOutput": "", "exitCode": 0}, threads[thread]["turn"])
            say(thread, REPORTS[text])
            return finish(thread)
        if text == "limit":
            tell("account/rateLimits/updated", {"rateLimits": {"primary": {"usedPercent": 100, "windowDurationMins": 300, "resetsAt": time.time() + 3600}}})
            return finish(thread, "failed", {"message": "The plan's limit is reached"})
        if text == "crash":
            print("The fixture was told to crash", file=sys.stderr, flush=True)
            os._exit(3)
        if text in ("hang", "busy"):
            return
        if text == "permission":
            return ask(thread, "item/commandExecution/requestApproval", {"command": "/bin/zsh -lc 'make release'", "cwd": threads[thread]["cwd"], "reason": "It needs the network",
                       "proposedExecpolicyAmendment": ["make"]},
                       {"type": "commandExecution", "command": "/bin/zsh -lc 'make release'", "cwd": threads[thread]["cwd"], "status": "inProgress", "commandActions": []})
        if text == "agent":
            tell("thread/started", {"thread": {"id": "agent-thread", "parentThreadId": thread, "agentNickname": "Ada", "cwd": threads[thread]["cwd"]}})
            return ask(thread, "item/commandExecution/requestApproval", {"command": "ls", "cwd": threads[thread]["cwd"], "fromAgent": "agent-thread"})
        if text == "stray":  # requests of a thread nobody shows, of none, and one that nobody knows
            emit({"id": "stray-1", "method": "item/commandExecution/requestApproval", "params": {"threadId": "nobody", "itemId": "x", "command": "ls"}})
            emit({"id": "stray-2", "method": "somethingNew", "params": {}})
            emit({"id": "stray-3", "method": "item/somethingNew", "params": {"threadId": thread, "itemId": "x"}})
        if text == "question":
            return ask(thread, "item/tool/requestUserInput", {"isBlocking": True, "questions": [
                {"id": "q1", "header": "Choice", "question": "Which one?", "options": [{"label": "First", "description": "The first"}], "isOther": True}]})
        if text == "plan":
            item(thread, "completed", {"type": "plan", "id": "plan-1", "text": "1. Do it"}, threads[thread]["turn"])
            return finish(thread)
        if text == "fail":
            return finish(thread, "failed", {"message": "The plan's limit is reached"})
        say(thread, spoken(text) or "Hello from the fixture")
        # Codex knows the sum of a thread also after it was started again.
        said = sum(1 for row in threads[thread]["items"] if row["item"]["type"] == "agentMessage")
        tell("thread/tokenUsage/updated", {"threadId": thread, "tokenUsage": {"last": {"totalTokens": 1000}, "total": {"totalTokens": 1000 * said}, "modelContextWindow": 10000}})
        finish(thread)

    def answer(message):
        for thread, values in list(threads.items()):
            if values.get("ask", (None,))[0] != message.get("id"):
                continue
            request, identity, value = values.pop("ask")
            tell("serverRequest/resolved", {"threadId": thread, "requestId": request})
            if "error" in message:
                return say(thread, "Then without it."), finish(thread)
            decision = message["result"].get("decision", "accept")
            if value:
                item(thread, "completed", dict(value, id=identity, status="declined" if decision in ("decline", "cancel") else "completed", aggregatedOutput="built\n", exitCode=0),
                     values["turn"])
            if decision == "cancel":
                return finish(thread, "interrupted")
            if decision == "decline":
                return  # waits for the owner's words
            say(thread, "Done.")
            return finish(thread)

    for line in sys.stdin:
        message = json.loads(line)
        method, values = message.get("method"), message.get("params", {})
        note("to the Manager" if values.get("permissions") == READING or "manages" in threads.get(values.get("threadId"), {}) else "in", message)
        if method is None:
            answer(message)
            continue
        if "id" not in message:
            continue
        thread, result, after = values.get("threadId"), {}, None
        if method == "initialize":
            state["plans"] = values["capabilities"]["experimentalApi"]
        elif method == "account/read":
            result = {"account": state["account"] and {"type": "chatgpt", "planType": "plus"}, "requiresOpenaiAuth": True}
        elif method == "account/login/start":
            assert values == {"type": "chatgpt"}
            if state["login"]:
                login_ended(state["login"], "Login server error: Login cancelled")
            state["login"] = identity = str(uuid.uuid4())
            result = {"type": "chatgpt", "loginId": identity, "authUrl": os.environ.get("FIXTURE_ADDRESS", "https://auth.openai.com/oauth/authorize?state=" + identity)}

            def after(identity=identity):
                threading.Thread(target=wait_for_page, args=(identity,), daemon=True).start()
        elif method == "account/login/cancel":
            isOpen = state["login"] == values["loginId"]
            result = {"status": "canceled" if isOpen else "notFound"}
            if isOpen:
                login_ended(values["loginId"], "Login server error: Login was not completed")
        elif method == "model/list":
            result = {"data": [{"id": "fixture", "model": "fixture-model", "displayName": "Fixture", "isDefault": True, "defaultReasoningEffort": "medium",
                                "supportedReasoningEfforts": [{"reasoningEffort": "low"}, {"reasoningEffort": "medium"}]}, {"id": "old", "model": "old", "hidden": True}]}
        elif method == "thread/list":
            result = {"data": []}
        elif method == "skills/list":
            result = {"data": [{"cwd": values["cwds"][0], "errors": [], "skills": [{"name": "tidy", "description": "Tidies up", "path": "/skills/tidy/SKILL.md", "enabled": True},
                                                                                {"name": "off", "description": "", "path": "/skills/off/SKILL.md", "enabled": False}]}]}
        elif method == "config/read":
            result = {"config": {"mcp_servers": {"files": {"command": "serve-files"}}, "projects": {"/trusted/in/codex": {"trust_level": "trusted"}, "/not/trusted": {"trust_level": "untrusted"}}}}
        elif method in ("thread/start", "thread/resume", "thread/fork"):
            assert state["plans"] or values["config"]["features.shell_tool"] is False, "Plan mode and questions are still marked experimental"
            hold("FIXTURE_HOLD")  # as if its servers took long to start
            identity = thread if method == "thread/resume" else str(uuid.uuid4())
            if thread == "missing":
                emit({"id": message["id"], "error": {"code": -32600, "message": "no rollout found for thread id missing"}})
                continue
            held = {"items": [], "turns": []} if method == "thread/start" else threads.get(thread) or old()
            place = values.get("lastTurnId")
            if place:
                known = [turn["id"] for turn in held["turns"]]
                if place not in known:
                    emit({"id": message["id"], "error": {"code": -32600, "message": "turn not found: " + place}})
                    continue
                known = known[:known.index(place) + 1]
                held = {"items": [row for row in held["items"] if row["turnId"] in known], "turns": [turn for turn in held["turns"] if turn["id"] in known]}
            known = threads.get(identity, {}).get("manages", {})
            threads[identity] = {"cwd": values["cwd"], "items": list(held["items"]), "turns": list(held["turns"]), "model": values.get("model")}
            result = {"thread": {"id": identity, "cwd": values["cwd"], "status": {"type": "idle"}}, "model": values.get("model") or "fixture-model", "reasoningEffort": "medium"}
            if values.get("permissions") == READING:  # it is the Manager, who only reads
                assert values["config"]["permissions"][READING]["network"] == {"enabled": False} and values["approvalPolicy"] == "never" and "sandbox" not in values
                threads[identity]["manages"] = known
                if "FIXTURE_OLD_CODEX" not in os.environ:
                    result.update(activePermissionProfile={"id": READING}, sandbox={"type": "readOnly"})
        elif method == os.environ.get("FIXTURE_REFUSES") and not state.get("refused"):
            state["refused"] = True
            emit({"id": message["id"], "error": {"code": -32600, "message": "not now"}})
            continue
        elif method == "thread/inject_items" and "FIXTURE_OLD_CODEX" in os.environ:
            emit({"id": message["id"], "error": {"code": -32600, "message": "unknown variant `thread/inject_items`"}})
            continue
        elif method == "turn/start":
            state["count"] += 1
            turn = "turn-%s-%d" % (run_id, state["count"])
            threads[thread]["turn"] = turn
            result = {"turn": {"id": turn, "status": "inProgress", "items": []}}
            texts = [part["text"] for part in values["input"] if part["type"] == "text"]
            text = told_and_said(texts)[1] if "manages" in threads[thread] else (texts or [""])[0]
            threads[thread]["roots"] = values.get("runtimeWorkspaceRoots", [])

            def after(thread=thread, turn=turn, text=text, texts=texts):
                hold("FIXTURE_HOLD_TURN")
                tell("turn/started", {"threadId": thread, "turn": {"id": turn, "status": "inProgress", "items": []}})
                item(thread, "completed", {"type": "userMessage", "id": "user-" + turn, "clientId": values.get("clientUserMessageId"), "content": values["input"]}, turn)
                run(thread, text, texts)
            if text == "late":  # it began, and only then the request fails
                after()
                time.sleep(0.1)
                emit({"id": message["id"], "error": {"code": -32603, "message": "it took too long"}})
                continue
        elif method == "turn/steer":
            if threads[thread].get("turn") != values["expectedTurnId"]:
                emit({"id": message["id"], "error": {"code": -32600, "message": "no active turn"}})
                continue
            if threads[thread].get("reviews"):  # a review takes no words
                hold("FIXTURE_HOLD_STEER")
                emit({"id": message["id"], "error": {"code": -32600, "message": "cannot steer a review turn"}})
                continue
            text = values["input"][0].get("text")
            if text == "crash":
                os._exit(3)
            if text == "silence":
                continue  # nobody knows whether it was taken
            if text == "too late":  # the turn ends as this arrives
                finish(thread)
                emit({"id": message["id"], "error": {"code": -32600, "message": "no active turn"}})
                continue
            result = {"turnId": values["expectedTurnId"]}

            def after(thread=thread):
                if threads[thread]["busy"]:
                    return  # Codex takes it, and drops it if the turn is interrupted before it was read.
                item(thread, "completed", {"type": "userMessage", "id": "steer", "clientId": values.get("clientUserMessageId"), "content": values["input"]}, threads[thread]["turn"])
                say(thread, "Read it on the way.")
                finish(thread)
        elif method == "turn/interrupt":
            def after(thread=thread):
                def end():
                    hold("FIXTURE_HOLD_STOP")
                    finish(thread, "interrupted")
                threading.Thread(target=end).start() if "FIXTURE_HOLD_STOP" in os.environ else end()
        elif method in ("thread/compact/start", "review/start"):
            state["count"] += 1
            threads[thread]["turn"] = "turn-%s-%d" % (run_id, state["count"])

            def after(thread=thread, method=method):
                tell("turn/started", {"threadId": thread, "turn": {"id": threads[thread]["turn"], "status": "inProgress", "items": []}})
                if method != "review/start":
                    item(thread, "completed", {"type": "contextCompaction", "id": "compact"}, threads[thread]["turn"])
                    return finish(thread)
                threads[thread]["reviews"] = True

                def end():
                    hold("FIXTURE_HOLD_REVIEW")
                    threads[thread]["reviews"] = False
                    say(thread, "Nothing to add.")
                    finish(thread)
                threading.Thread(target=end).start() if "FIXTURE_HOLD_REVIEW" in os.environ else end()
        elif method == "thread/items/list":
            result = {"data": (threads.get(thread) or old())["items"][::-1], "nextCursor": None}
        elif method == "thread/turns/list":
            result = {"data": (threads.get(thread) or old())["turns"][::-1]}
        emit({"id": message["id"], "result": result})
        if after:
            after()


if "--version" in args:
    print("2.1.285 (Claude Code)" if os.environ.get("FIXTURE_PROVIDER") == "claude" else "codex-cli 0.159.2")
elif args[:1] == ["auth"]:
    claude_auth()
elif args[:1] == ["agents"]:
    emit(json.loads(os.environ.get("FIXTURE_ELSEWHERE", "[]")))  # what is open in a terminal
elif args[:2] == ["app-server", "proxy"]:
    sys.exit(1)  # no service runs for all of the owner's apps
elif args[:1] == ["app-server"]:
    codex()
else:
    claude()
