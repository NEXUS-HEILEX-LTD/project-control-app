#!/usr/bin/env python3
"""Plays the model behind the real Claude Code and the real Codex, on this Mac only.

It speaks both makers' interfaces (Anthropic's Messages, OpenAI's Responses) on a
port of 127.0.0.1, which it prints as its first line. It thinks nothing: a prompt
says what it should do.

  {{say:TEXT}}          answers with the text
  {{text:BASE64}}       the same, for a text of several lines
  {{read:FILE}}         reads a file
  {{look:FILE}}         looks at a picture
  {{find:WORD:FOLDER}}  looks for a word in a folder
  {{run:COMMAND}}       runs a command, as far as the tool lets it
  {{outside:COMMAND}}   the same, and in Codex asks to leave the sandbox for it
  {{write:FILE:TEXT}}   makes a file of one line
  {{append:FILE:TEXT}}  adds a line to it
  {{count}}             answers slowly, one number after the other
  {{json:BASE64}}       answers in the form it was asked for: Claude Code has a tool for that
  {{ask}}               asks the owner a question
  {{plan}}              proposes a plan
  {{later:COMMAND}}     Claude Code: runs a command in the background
  {{agent:PROMPT}}      Claude Code: gives a prompt to an agent
  {{refuse:STATUS}}     answers with an error, 401 for a sign-in that is not taken

The words of `LiveToolTests` for a real model work as well. After a step it says
"Done:" with the start of the result. One line about each request goes to the file
that is the only argument.
"""
import base64
import http.server
import json
import re
import sys
import threading
import time

log, lock, count = sys.argv[1], threading.Lock(), [0]


def note(**values):
    with lock, open(log, "a") as out:
        out.write(json.dumps(values) + "\n")


def new(prefix):
    with lock:
        count[0] += 1
        return "%s_%06d" % (prefix, count[0])


def orders(texts):
    return [found for text in texts for found in re.findall(r"\{\{(\w+)(?::(.*?))?\}\}", text, re.S)]


def plan_of(texts, everything, results):
    """What to do, from what came since the last answer: a verb and its values."""
    asked = orders(texts)
    if asked:
        verb, value = asked[-1]
        if verb == "text":
            return "say", base64.b64decode(value).decode()
        return ("json", base64.b64decode(value).decode()) if verb == "json" else (verb, value)
    for text in reversed(texts):  # after a stop, the prompt before it comes along once more
        if found := re.search(r"Create the file (\S+) .*the line: (.+)", text):
            return "write", found[1] + ":" + found[2].strip()
        if found := re.search(r'add the line "(.+?)" to the end of (\S+?)\. ', text):
            return "append", found[2] + ":" + found[1]
        if "Count from 1 to" in text:
            return "count", ""
        if "What is the code word" in text:
            found = re.findall(r"The code word of this conversation is (\w+)", "\n".join(everything))
            return "say", found[-1] if found else "unknown"
    if results:
        return "say", "Done: " + results[-1][:200]
    return "say", "Hello from the stand-in"


def marks(request):
    """Words that a test hid somewhere, such as MARK-ORDER, and that have
    reached the model."""
    return sorted(set(re.findall(r"MARK-[A-Z]+", json.dumps(request))))


def pieces(verb, value):
    """The answer in the parts it is streamed in."""
    if verb == "count":
        for number in range(1, 1200):
            yield "%d\n" % number
            time.sleep(0.05)
        return
    half = max(1, len(value) // 2)
    yield value[:half]
    yield value[half:]


class Model(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def do_HEAD(self):
        self.answer(200, {})

    def do_GET(self):
        note(path=self.path)
        self.answer(200, {"data": [], "models": [], "has_more": False})

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        try:
            request = json.loads(body or b"{}")
        except ValueError:
            request = {}
        path = self.path.split("?")[0]
        try:
            if path.endswith("/messages/count_tokens"):
                self.answer(200, {"input_tokens": 100})
            elif path.endswith("/messages"):
                self.claude(request)
            elif path.endswith("/responses"):
                self.codex(request)
            elif path == "/oauth/token":  # Codex tries to renew a sign-in that was refused
                self.answer(401, {"error": {"code": "refresh_token_expired", "type": "invalid_request_error", "message": "Your session has ended."}})
            else:
                note(path=path)
                self.answer(404, {"error": {"type": "not_found_error", "message": "The stand-in has no " + path}})
        except (BrokenPipeError, ConnectionResetError):
            note(path=path, cut=True)

    def answer(self, status, value):
        data = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def stream(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

    def event(self, kind, **values):
        self.wfile.write(("event: %s\ndata: %s\n\n" % (kind, json.dumps(dict(values, type=kind)))).encode())
        self.wfile.flush()

    # --- Claude Code ----------------------------------------------------------

    def claude(self, request):
        def texts(message):
            content = message["content"]
            return [content] if isinstance(content, str) else [block["text"] for block in content if block["type"] == "text"]

        messages = request.get("messages", [])
        last = max([index for index, message in enumerate(messages) if message["role"] == "assistant"], default=-1)
        fresh = [message for message in messages[last + 1:] if message["role"] == "user"]
        blocks = [block for message in fresh if isinstance(message["content"], list) for block in message["content"]]
        results = [part if isinstance(part, str) else "\n".join(piece.get("text", "") for piece in part)
                   for part in (block.get("content") or "" for block in blocks if block["type"] == "tool_result")]
        shown = [part for block in blocks if block["type"] == "tool_result" and isinstance(block.get("content"), list) for part in block["content"]]
        names = [tool.get("name") for tool in request.get("tools", [])]
        said = [text for message in fresh for text in texts(message)]
        everything = [text for message in messages if message["role"] == "user" for text in texts(message)]
        verb, value = plan_of(said, everything, results)
        if not names:
            verb, value = "say", '{"title": "A stand-in session"}'  # a title, or another small job
        form = next((tool.get("input_schema") for tool in request.get("tools", []) if tool.get("name") == "StructuredOutput"), None)
        note(tool="claude", model=request.get("model"), verb=verb, value=value, tools=len(names), offers=sorted(names), marks=marks(request), results=results, known=orders(everything), form=form and sorted(form["properties"]),
             pictures=sum(block["type"] == "image" for block in blocks + shown), stream=bool(request.get("stream")))
        if verb == "refuse":
            status = int(value)
            kind = {401: "authentication_error", 429: "rate_limit_error", 529: "overloaded_error"}.get(status, "api_error")
            return self.answer(status, {"type": "error", "error": {"type": kind, "message": "The stand-in says no"}, "request_id": "req_stand_in"})
        folder = (re.search(r"[Ww]orking directory: (\S+)", json.dumps(request)) or [None, "."])[1].split("\\n")[0].rstrip('"')
        file, _, line = (value or "").partition(":")
        calls = {
            "run": ("Bash", {"command": value, "description": "What the prompt asks for"}),
            "outside": ("Bash", {"command": value, "description": "What the prompt asks for"}),
            "later": ("Bash", {"command": value, "description": "What the prompt asks for", "run_in_background": True}),
            "write": ("Write", {"file_path": folder + "/" + file, "content": line + "\n"}),
            "append": ("Bash", {"command": "echo '%s' >> %s" % (line, file), "description": "Add a line"}),
            "read": ("Read", {"file_path": value}),
            "look": ("Read", {"file_path": value}),
            "find": ("Grep", {"pattern": file, "path": line, "output_mode": "files_with_matches"}),
            "agent": ("Agent" if "Agent" in names else "Task", {"description": "A small job", "prompt": value, "subagent_type": "general-purpose"}),
            "ask": ("AskUserQuestion", {"questions": [{"question": "Which colour?", "header": "Colour", "multiSelect": False, "options": [
                {"label": "Red", "description": "Like a tomato"}, {"label": "Blue", "description": "Like the sea"}]}]}),
            "plan": ("ExitPlanMode", {"plan": "1. Look around\n2. Do it"}),
        }
        if verb == "json":
            calls["json"] = ("StructuredOutput", json.loads(value))
        call = calls.get(verb)
        usage = {"input_tokens": 1000, "output_tokens": 20, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0}
        head = {"id": new("msg"), "type": "message", "role": "assistant", "model": request.get("model"), "stop_sequence": None}
        block = {"type": "tool_use", "id": new("toolu"), "name": call[0], "input": call[1]} if call else {"type": "text", "text": value}
        if not request.get("stream"):
            return self.answer(200, dict(head, content=[block], stop_reason="tool_use" if call else "end_turn", usage=usage))
        self.stream()
        self.event("message_start", message=dict(head, content=[], stop_reason=None, usage=usage))
        self.event("content_block_start", index=0, content_block=dict(block, input={}) if call else {"type": "text", "text": ""})
        if call:
            self.event("content_block_delta", index=0, delta={"type": "input_json_delta", "partial_json": json.dumps(call[1])})
        else:
            for piece in pieces(verb, value):
                self.event("content_block_delta", index=0, delta={"type": "text_delta", "text": piece})
        self.event("content_block_stop", index=0)
        self.event("message_delta", delta={"stop_reason": "tool_use" if call else "end_turn", "stop_sequence": None}, usage={"output_tokens": 20})
        self.event("message_stop")

    # --- Codex ----------------------------------------------------------------

    def codex(self, request):
        def texts(item):
            return [part.get("text", "") for part in item.get("content") or [] if part["type"] == "input_text"] if item.get("role") == "user" else []

        items = request.get("input", [])
        own = [index for index, item in enumerate(items) if item.get("role") == "assistant" or item["type"] in ("function_call", "custom_tool_call", "reasoning")]
        fresh = items[max(own, default=-1) + 1:]
        results = [output if isinstance(output, str) else "\n".join(part.get("text", "") for part in output)
                   for output in (item.get("output") or "" for item in fresh if item["type"] in ("function_call_output", "custom_tool_call_output"))]
        shown = [part for item in fresh if isinstance(item.get("output"), list) for part in item["output"]]
        names = [tool.get("name") or tool["type"] for tool in request.get("tools", [])]
        everything = [text for item in items for text in texts(item)]
        verb, value = plan_of([text for item in fresh for text in texts(item)], everything, results)
        form = ((request.get("text") or {}).get("format") or {}).get("schema")
        note(tool="codex", model=request.get("model"), verb=verb, value=value, tools=names, offers=sorted(names), marks=marks(request), results=results, known=orders(everything), form=form and sorted(form["properties"]),
             pictures=sum(part["type"] == "input_image" for part in shown + [part for item in fresh for part in item.get("content") or []]), effort=(request.get("reasoning") or {}).get("effort"))
        if verb == "refuse":
            return self.answer(int(value), {"error": {"type": "stand_in", "message": "The stand-in says no"}})
        file, _, line = (value or "").partition(":")
        patch = "apply_patch <<'EOF'\n*** Begin Patch\n%s\n*** End Patch\nEOF"
        calls = {
            "run": ("exec_command", {"cmd": value}),
            "outside": ("exec_command", {"cmd": value, "sandbox_permissions": "require_escalated", "justification": "The prompt asks for it"}),
            "write": ("exec_command", {"cmd": patch % ("*** Add File: %s\n+%s" % (file, line))}),
            "append": ("exec_command", {"cmd": patch % ("*** Update File: %s\n@@\n+%s" % (file, line))}),
            "read": ("exec_command", {"cmd": "cat '%s'" % value}),
            "look": ("view_image", {"path": value}),
            "find": ("exec_command", {"cmd": "grep -rl '%s' '%s'" % (file, line)}),
            "ask": ("request_user_input", {"questions": [{"id": "colour", "header": "Colour", "question": "Which colour?", "options": [
                {"label": "Red", "description": "Like a tomato"}, {"label": "Blue", "description": "Like the sea"}]}]}),
        }
        call = calls.get(verb)
        if verb == "plan":
            value = "<proposed_plan>\n1. Look around\n2. Do it\n</proposed_plan>"
        self.stream()
        answer = new("resp")
        self.event("response.created", response={"id": answer})
        if call:
            self.event("response.output_item.done", output_index=0, item={"type": "function_call", "id": new("fc"), "call_id": new("call"), "name": call[0], "arguments": json.dumps(call[1])})
        else:
            message, text = {"type": "message", "id": new("msg"), "role": "assistant"}, ""
            self.event("response.output_item.added", output_index=0, item=dict(message, content=[]))
            for piece in pieces(verb, value):
                text += piece
                self.event("response.output_text.delta", item_id=message["id"], output_index=0, content_index=0, delta=piece)
            self.event("response.output_item.done", output_index=0, item=dict(message, content=[{"type": "output_text", "text": text}]))
        self.event("response.completed", response={"id": answer, "usage": {"input_tokens": 1000, "input_tokens_details": {"cached_tokens": 0},
                                                                          "output_tokens": 20, "output_tokens_details": {"reasoning_tokens": 0}, "total_tokens": 1020}})


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Model)
server.daemon_threads = True
print(server.server_address[1], flush=True)
server.serve_forever()
