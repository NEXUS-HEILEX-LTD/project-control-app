#!/usr/bin/python3
"""Plays Claude Code's stream channel or Codex's app server for the tests of
live sessions, and lets a test sign in to either. What the prompt says decides
what happens. It never uses the network or a browser, and it writes only where
the test tells it to."""
import datetime, json, os, pathlib, select, sys, threading, time, uuid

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


# --- A command to all projects ------------------------------------------------

def manage(prompt):
    """The Manager's answer: every project without a version is to be finished.
    None: it says nothing at all."""
    command = prompt.split("<command>\n", 1)[1].split("\n</command>", 1)[0]
    facts = json.loads(prompt.rsplit("\n", 1)[1])
    note("asked", {"command": command, "projects": facts, "prompt": prompt})
    if command == "hang":
        return None
    if command == "garbage":
        return "I would rather talk."
    if command.startswith("How many"):
        return json.dumps({"answer": "%d projects." % len(facts), "instruction": "", "work": [], "stop": [], "left": []})
    chosen = [project for project in facts if not project["versions"]]
    sessions = [session for project in facts for session in project.get("sessions", [])]
    return json.dumps({
        "answer": "I start %d projects." % len(chosen), "instruction": "Finish it.",
        "work": [{"project": project["id"], "title": "Finish " + project["name"], "detail": "",
                  "session": project["sessions"][0]["id"] if "that session" in command and project.get("sessions") else "",
                  "tool": "codex" if "with Codex" in command else "any"} for project in chosen],
        "stop": [session["id"] for session in sessions if session["state"] == "works now"] if "stop" in command else [],
        "left": [{"project": project["id"], "reason": "It has " + project["versions"][0].split()[0]} for project in facts if project["versions"]],
        "where": "cloud" if "in the cloud" in command else "mac" if "on my Mac" in command else "any"})


REPORTS = {"done": "All of it is there.\n\nSTATUS: DONE - ready", "go on": "A part of it is there.\nSTATUS: GO ON - the rest", "idle": "STATUS: GO ON",
           "ask": "Which licence?\n**STATUS: NEEDS ME** - which licence?", "silent": "Hello from the fixture"}


def next_part(text, memory, folder):
    """What a session of such a command does in this turn. The command itself says
    so, as in "atlas: go on, done; harbor: ask"; otherwise it is done at once.
    None: the prompt has nothing to do with one."""
    if "STATUS" not in text:
        return None
    if "My command to all my projects: “" in text:
        command = text.split("projects: “", 1)[1].split("”", 1)[0]
        memory["parts"] = dict(piece.split(": ", 1) for piece in command.split("; ") if ": " in piece).get(os.path.basename(folder), "done").split(", ")
    parts = memory.get("parts", [])
    return parts.pop(0) if parts else "done"


# --- Claude Code --------------------------------------------------------------

def claude_manager():
    """It has no tools and answers in the form it was given."""
    assert json.loads(args[args.index("--json-schema") + 1])["required"] == ["answer", "instruction", "work", "stop", "left", "where"]
    for line in sys.stdin:
        message = json.loads(line)
        if account("claude") == "expired":
            emit({"type": "assistant", "session_id": message["session_id"], "error": "authentication_failed", "message": {"content": [{"type": "text", "text": "Login expired · Please run /login"}]}})
            emit({"type": "result", "session_id": message["session_id"], "subtype": "success", "is_error": True, "result": "Login expired · Please run /login"})
            continue
        answer = manage(message["message"]["content"][0]["text"])
        if answer is not None:
            emit({"type": "result", "session_id": message["session_id"], "subtype": "success", "is_error": False, "result": answer})


def claude():
    def option(name):
        return args[args.index(name) + 1] if name in args else None

    if "--restricted" in args:
        return claude_manager()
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
    state = {"running": False, "idle": True, "waiting": None, "queued": [], "turn": [], "mode": option("--permission-mode"), "count": 0,
             "last": next((row["uuid"] for row in reversed(earlier) if row.get("uuid")), None)}
    for row in earlier:
        if row["type"] == "user":
            said = row["message"]["content"]  # a string in older rows
            next_part(said if isinstance(said, str) else said[-1].get("text", ""), state, os.getcwd())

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

    def say(text):
        state["count"] += 1
        message = "msg_%s_%d" % (run_id, state["count"])
        stream = lambda event: send({"type": "stream_event", "event": event, "parent_tool_use_id": None})
        stream({"type": "message_start", "message": {"id": message}})
        stream({"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}})
        half = max(1, len(text) // 2)
        for piece in (text[:half], text[half:]):
            if piece:
                stream({"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": piece}})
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
        state.update(running=False, waiting=None, turn=[])
        if reason.startswith("aborted"):  # Claude Code notes a stop in the conversation, and then ends the turn.
            state["count"] += 1
            send({"type": "user", "uuid": "stop-%s-%d" % (run_id, state["count"]), "parent_tool_use_id": None,
                  "message": {"role": "user", "content": [{"type": "text", "text": "[Request interrupted by user]"}]}})
        send({"type": "result", "subtype": subtype, "is_error": subtype != "success" or reason == "api_error", "terminal_reason": reason, "duration_ms": 1200, "result": "",
              "user_message_uuids": turn, "queued_turn_count": len(state["queued"]), "modelUsage": {"fixture-model": {"contextWindow": 200000, "outputTokens": 20}}})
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
        say("Hello from the fixture")
        finish()

    def answered(message):
        response = message["response"]
        if not state["waiting"] or response["request_id"] != state["waiting"][0]:
            return
        request, identity, tool = state["waiting"]
        state["waiting"] = None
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
        note("in", message)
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

    def run(thread, text):
        threads[thread]["busy"] = text == "busy"  # a long step: what comes meanwhile is read after it
        if state["account"] != "plan" and text not in ("hang", "busy", "permission"):
            return finish(thread)  # which says that the sign-in is not taken
        if text.startswith("You are the Manager"):  # its question, and no command that the owner ran
            answer = manage(text)
            return None if answer is None else (say(thread, answer), finish(thread))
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
        say(thread, "Hello from the fixture")
        tell("thread/tokenUsage/updated", {"threadId": thread, "tokenUsage": {"last": {"totalTokens": 1000}, "total": {"totalTokens": 5000}, "modelContextWindow": 10000}})
        finish(thread)

    def answer(message):
        for thread, values in list(threads.items()):
            if values.get("ask", (None,))[0] != message.get("id"):
                continue
            request, identity, value = values.pop("ask")
            tell("serverRequest/resolved", {"threadId": thread, "requestId": request})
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
        note("in", message)
        method, values = message.get("method"), message.get("params", {})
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
            result = {"config": {"projects": {"/trusted/in/codex": {"trust_level": "trusted"}, "/not/trusted": {"trust_level": "untrusted"}}}}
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
            threads[identity] = {"cwd": values["cwd"], "items": list(held["items"]), "turns": list(held["turns"])}
            result = {"thread": {"id": identity, "cwd": values["cwd"], "status": {"type": "idle"}}, "model": values.get("model") or "fixture-model", "reasoningEffort": "medium"}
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
            text = next((part["text"] for part in values["input"] if part["type"] == "text"), "")

            def after(thread=thread, turn=turn, text=text):
                hold("FIXTURE_HOLD_TURN")
                tell("turn/started", {"threadId": thread, "turn": {"id": turn, "status": "inProgress", "items": []}})
                item(thread, "completed", {"type": "userMessage", "id": "user-" + turn, "clientId": values.get("clientUserMessageId"), "content": values["input"]}, turn)
                run(thread, text)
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
