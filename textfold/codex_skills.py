"""Explicit Codex skills for Ask. Discovery and invocation use the same agent and scratch cwd."""
import contextlib
import json
import queue
import subprocess
import threading
import time

from . import agents


@contextlib.contextmanager
def connection(spec, timeout):
    if spec.get("runtime") == "codex":
        path = agents.path_of("codex")
        cmd = agents.argv(path) if path else None
    elif spec.get("runtime") == "custom" and spec.get("protocol") == "codex":
        found = agents.command_of(spec["command"])
        cmd = found[0] if found else None
    else:
        raise ValueError("Select a Codex Ask model to use a skill.")
    if not cmd:
        raise RuntimeError("Codex was not found.")
    with agents.scratch() as cwd:
        proc = subprocess.Popen([*cmd, "app-server"], cwd=cwd, env=agents.child_env(),
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                encoding="utf-8", errors="replace", start_new_session=not agents.WIN)
        lines = queue.Queue()

        def read():
            try:
                for line in proc.stdout:
                    lines.put(line)
            finally:
                lines.put(None)

        reader = threading.Thread(target=read, daemon=True)
        reader.start()
        deadline = time.monotonic() + timeout

        def send(message):
            proc.stdin.write(json.dumps(message) + "\n")
            proc.stdin.flush()

        def receive():
            while time.monotonic() < deadline:
                try:
                    line = lines.get(timeout=min(1, max(.01, deadline - time.monotonic())))
                except queue.Empty:
                    continue
                if line is None:
                    raise RuntimeError("Codex closed the skill connection.")
                message = json.loads(line)
                if "method" in message and "id" in message:
                    send({"id": message["id"], "error": {"code": -32601, "message": "Unsupported by TextFold Ask"}})
                    continue
                return message
            raise RuntimeError("Codex skill request timed out.")

        def request(number, method, params):
            send({"id": number, "method": method, "params": params})
            while True:
                reply = receive()
                if reply.get("id") == number:
                    if "error" in reply:
                        raise RuntimeError(reply["error"]["message"])
                    return reply["result"]

        try:
            request(1, "initialize", {"clientInfo": {"name": "textfold", "version": "1"}})
            send({"method": "initialized"})
            yield cwd, request, receive
        finally:
            proc.stdin.close()
            proc.stdin = None
            try:
                proc.wait(timeout=1)
            except subprocess.TimeoutExpired:
                agents._end_tree(proc)
            reader.join(timeout=1)
            proc.stdout.close()


def catalog(request, cwd):
    data = request(2, "skills/list", {"cwds": [cwd], "forceReload": True})["data"]
    return [{k: skill[k] for k in ("name", "description", "path")}
            for entry in data for skill in entry["skills"] if skill["enabled"]]


def list_enabled(spec):
    with connection(spec, 45) as (cwd, request, _):
        return catalog(request, cwd)


def answer(spec, prompt, schema, system, timeout):
    with connection(spec, timeout) as (cwd, request, receive):
        selected = spec["skill"]
        matches = [s for s in catalog(request, cwd) if s["name"] == selected["name"]
                   and (not selected.get("path") or s["path"] == selected["path"])]
        if len(matches) != 1:
            raise ValueError("Skill is unavailable or ambiguous. Choose it again from the / menu.")
        skill = matches[0]
        thread = request(3, "thread/start", {"cwd": cwd, "model": spec["model"], "ephemeral": True,
                         "approvalPolicy": "never", "sandbox": "read-only", "developerInstructions": system,
                         "config": {"web_search": "live" if spec.get("tools") else "disabled"}})["thread"]["id"]
        params = {"threadId": thread, "outputSchema": agents._strict(schema), "input": [
            {"type": "text", "text": "$" + skill["name"] + "\n" + prompt},
            {"type": "skill", "name": skill["name"], "path": skill["path"]}]}
        if spec.get("effort"):
            params["effort"] = "low" if spec["effort"] == "off" else spec["effort"]
        turn = request(4, "turn/start", params)["turn"]["id"]
        answer_text = ""
        while True:
            event = receive()
            data = event.get("params", {})
            if data.get("threadId") != thread:
                continue
            if event.get("method") == "item/completed" and data.get("turnId") == turn:
                item = data["item"]
                if item["type"] == "agentMessage" and item.get("phase") != "commentary":
                    answer_text = item["text"]
            if event.get("method") == "turn/completed" and data["turn"]["id"] == turn:
                final = data["turn"]
                if final["status"] != "completed":
                    raise RuntimeError((final.get("error") or {}).get("message") or final["status"])
                return agents.parse_json(answer_text, schema)
