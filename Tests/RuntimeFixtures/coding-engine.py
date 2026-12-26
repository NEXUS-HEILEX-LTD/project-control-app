#!/usr/bin/python3
"""Plays both tools for what Project Control does besides live sessions: says
whether it is signed in, lists sessions, and answers the Manager.
FIXTURE_PROVIDER says which tool it is. It never uses the network and writes
nothing."""
import json, os, pathlib, sys, uuid

args = sys.argv[1:]
provider = os.environ.get("FIXTURE_PROVIDER", "codex")
workspace = os.environ.get("FIXTURE_WORKSPACE", os.getcwd())


def emit(value):
    print(json.dumps(value), flush=True)


def account():
    """Who is signed in, as live-engine.py has it."""
    if "FIXTURE_ACCOUNTS" not in os.environ:
        return "plan"
    file = pathlib.Path(os.environ["FIXTURE_ACCOUNTS"]) / provider
    return file.read_text().strip() if file.exists() else None


def asked(prompt):
    """What the owner wrote: the Manager wraps it in the context it sends."""
    return json.loads(prompt.rsplit("Context:\n", 1)[1])["userQuestion"] if "Context:\n" in prompt else prompt


def answer(prompt):
    """The Manager gets a proposal; anything else gets a greeting."""
    if "Context:\n" not in prompt:
        return "Hello"
    context = json.loads(prompt.rsplit("Context:\n", 1)[1])
    changes = [{"id": "manager-change", "kind": "upsertTask", "rationale": "Suggested next action", "referenceIDs": [],
                "task": {"id": "manager-task", "projectID": project, "title": "Review proposed priorities"}} for project in context["projectIDs"][:1]]
    return json.dumps({"schemaVersion": 1, "id": str(uuid.uuid4()), "baseRevision": context["baseRevision"],
                       "summary": "A proposed next step for review", "referenceIDs": [], "changes": changes})


# --- Claude Code --------------------------------------------------------------

def claude():
    def option(name):
        return args[args.index(name) + 1]

    if args[:2] == ["auth", "status"]:
        emit({"loggedIn": account() is not None, "authMethod": {None: "none", "console": "console"}.get(account(), "claude.ai"), "subscriptionType": "pro" if account() else None})
        sys.exit(0 if account() else 1)
    if args[:1] == ["agents"]:
        # Every live session, whatever its folder.
        return emit([{"sessionId": "0a000000-0000-4000-8000-00000000000a", "cwd": workspace, "kind": os.environ.get("FIXTURE_CLAUDE_KIND", "interactive"), "name": "Fixture session",
                      "startedAt": 1000, "pid": int(os.environ.get("FIXTURE_PID", 2147483647)), "status": os.environ.get("FIXTURE_CLAUDE_STATUS", "busy")}])
    # The Manager has no tools, no servers, no hooks or slash commands, nobody
    # to answer a permission, and ignores every settings file, so a
    # repository's .claude/settings.json cannot add anything.
    assert "--restricted" in args and "--disable-slash-commands" in args and "--strict-mcp-config" in args
    assert option("--permission-mode") == "plan" and option("--permission-prompts") == "none"
    assert option("--tools") == "" and option("--disallowedTools") == "mcp__*"
    assert json.loads(option("--mcp-config")) == {"mcpServers": {}}
    assert json.loads(option("--settings")) == {"disableAllHooks": True}
    for line in sys.stdin:
        message = json.loads(line)
        session, prompt = message["session_id"], message["message"]["content"][0]["text"]
        if asked(prompt) == "hang":
            continue
        if account() == "expired":
            emit({"type": "assistant", "session_id": session, "error": "authentication_failed", "message": {"content": [{"type": "text", "text": "Login expired · Please run /login"}]}})
            emit({"type": "result", "session_id": session, "subtype": "success", "is_error": True, "result": "Login expired · Please run /login"})
            continue
        text = answer(prompt)
        emit({"type": "stream_event", "session_id": session, "event": {"delta": {"type": "text_delta", "text": text}}})
        emit({"type": "result", "session_id": session, "subtype": "success", "is_error": False, "result": text,
              "usage": {"input_tokens": 10, "cache_read_input_tokens": 5, "cache_creation_input_tokens": 0, "output_tokens": 2}})


# --- Codex --------------------------------------------------------------------

def codex():
    # Codex creates paginated threads by default; older ones are legacy.
    history = os.environ.get("FIXTURE_HISTORY_MODE", "legacy")
    native, turn = str(uuid.uuid4()), "turn"
    if args[:2] == ["app-server", "proxy"] and os.environ.get("FIXTURE_PROXY_UNAVAILABLE"):
        sys.exit(1)

    def tell(method, values):
        emit({"method": method, "params": dict(values, threadId=native)})

    def finish(status="completed", error=None):
        tell("turn/completed", {"turn": {"id": turn, "status": status, "error": error}})

    for line in sys.stdin:
        message = json.loads(line)
        method, values = message.get("method"), message.get("params", {})
        if method is None:
            # The reply to a permission asked for below.
            is_right = message["id"] == 900 and message.get("result", {}).get("decision") == "decline"
            finish("completed" if is_right else "failed")
            continue
        if "id" not in message:
            continue
        result = {}
        if method == os.environ.get("FIXTURE_REFUSES"):
            emit({"id": message["id"], "error": {"code": -32603, "message": "The service did not answer"}})
            continue
        if method == "account/read":
            result = {"account": account() and {"type": "chatgpt"}, "requiresOpenaiAuth": True}
        elif method == "model/list":
            result = {"data": [{"id": "fixture", "model": "fixture", "displayName": "Fixture"}]}
        elif method == "config/read":
            result = {"config": {"mcp_servers": {"external": {"enabled": True}}}}
        elif method == "thread/list":
            result = {"data": [{"id": "external", "cwd": values.get("cwd", workspace), "name": "Previous work", "status": {"type": "idle"}, "historyMode": history}]}
        elif method == "thread/read":
            result = {"thread": {"id": values["threadId"], "cwd": workspace, "status": {"type": os.environ.get("FIXTURE_STATUS", "idle")}, "historyMode": history}}
        elif method in ("thread/start", "thread/resume"):
            # The Manager can neither write nor ask, and no server the owner
            # added is there for it.
            assert values["sandbox"] == "read-only" and values["approvalPolicy"] == "never"
            assert values["config"] == {"mcp_servers.external.enabled": False, "features.shell_tool": False}
            # Full history in a resume answer is deprecated for paginated threads.
            assert (method == "thread/resume" and history == "paginated") == (values.get("excludeTurns") is True)
            native = values.get("threadId", native)
            result = {"thread": {"id": native}}
        elif method == "turn/start":
            assert values["approvalPolicy"] == "never" and values["sandboxPolicy"] == {"type": "readOnly"}
            result = {"turn": {"id": turn, "status": "inProgress"}}
        emit({"id": message["id"], "result": result})
        if method == "turn/interrupt":
            finish("interrupted")
        if method != "turn/start":
            continue
        prompt = values["input"][0]["text"]
        if asked(prompt) == "crash":
            print("The fixture was told to crash", file=sys.stderr, flush=True)
            os._exit(17)
        if asked(prompt) == "hang":
            continue
        if asked(prompt) == "permission":
            # The first is for a thread of another app on the same connection.
            emit({"id": 899, "method": "item/commandExecution/requestApproval", "params": {"threadId": "somebody-elses", "command": "theirs"}})
            emit({"id": 900, "method": "item/commandExecution/requestApproval", "params": {"threadId": native, "command": "ours"}})
            continue
        if account() == "expired":
            finish("failed", {"message": "Your access token could not be refreshed. Please sign in again.", "codexErrorInfo": "unauthorized"})
            continue
        tell("item/agentMessage/delta", {"delta": answer(prompt)})
        tell("thread/tokenUsage/updated", {"tokenUsage": {"total": {"inputTokens": 10, "outputTokens": 5, "totalTokens": 15}}})
        finish()


if "--version" in args:
    print("2.1.285 (Claude Code)" if provider == "claude" else "codex-cli 0.159.2")
elif provider == "claude":
    claude()
else:
    codex()
