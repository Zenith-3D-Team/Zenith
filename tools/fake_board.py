"""A small fake Agent Board on a spare port, for test_test_telemetry.py and test_run_tests_skill.py. Not a
test itself. It is here, and not in the latter, because that one is left out of the public tree."""
from __future__ import annotations

import hashlib
import http.server
import json
from urllib.parse import parse_qsl, urlsplit

HEAD = "a" * 40


def shown(by: dict) -> dict:
    """A requester as the board's answers have it: never the key."""
    return {"id": hashlib.sha256(by["key"].encode()).hexdigest()[:16], "label": by["label"]}


class FakeBoard(http.server.ThreadingHTTPServer):
    """Two PCs, three tests. `states` is what a job's next reads say; the last one stays."""

    def __init__(self) -> None:
        super().__init__(("127.0.0.1", 0), Handler)
        self.seen: list[tuple[str, dict, dict, dict]] = []  # path, query, body, headers
        self.states = ["passed"]
        self.exit_code: int | None = None
        self.start_status = 202
        self.drop = 0  # job reads to leave without an answer (a restart)
        self.jobs: dict[str, dict] = {}
        self.command: dict = {}  # the start sent to the other PC, as the board tells it
        self.command_steps: list[dict] = [{"state": "waiting"}, {"state": "taken"}, {"state": "done", "job_id": "j1"}]
        self.auto: str | None = "d1"  # the PC "auto" picks; None: a board too old to pick
        self.turn_answers: list[tuple[int, dict]] = []  # what the next asks for a turn get, before a job
        self.turns: list[dict] = []  # turns given back
        self.waiting: list[str] = []  # why a queued job waits, one a read
        self.refusal = "no PC auto"  # an older board's answer to "auto", with refusal_status
        self.refusal_status = 400
        self.hops: dict[tuple[str, str], dict] = {}  # (pc, id) -> the start as that PC's command, once passed on to it
        self.log_waits = 0  # asks for a log that answer "not here yet"
        self.pcs = [
            {"pc": "d1", "name": "Desktop", "local": True, "tests": [], "jobs": [], "lock": None, "control": {"can": True}},
            {"pc": "s2", "name": "Second PC", "local": False, "tests": [{}], "jobs": [], "lock": None,
             "control": {"can": False, "why": "turned off there"}},
        ]

    def new_job(self, pc: str, body: dict) -> dict:
        job = {"id": f"j{len(self.jobs) + 1}", "item": body["item"], "label": body["item"], "state": "queued", "branch": "main",
               "head": HEAD, "requested_by": shown(body["by"]), "exit_code": None, "reason": None}
        self.jobs[job["id"]] = job
        next(p for p in self.pcs if p["pc"] == pc)["jobs"].append(job)
        return job


class Handler(http.server.BaseHTTPRequestHandler):
    server: FakeBoard

    def log_message(self, *_args) -> None:
        pass

    def answer(self, status: int, data: dict) -> None:
        raw = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def handle_any(self) -> None:
        b, url = self.server, urlsplit(self.path)
        q = dict(parse_qsl(url.query))
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or "{}")
        b.seen.append((url.path, q, body, dict(self.headers)))
        if url.path == "/api/tests":
            return self.answer(200, {"pcs": b.pcs})
        if url.path == "/api/tests/catalog":
            return self.answer(200, {"copies": [{"path": "X:/main", "branch": "main"}, {"path": "X:/wt", "branch": "feat/x"}], "items": [
                {"id": "check:test_bridge", "label": "test_bridge", "flags": ["slow"], "typical_s": 61.4, "last": {"ok": True}},
                {"id": "check:belt_one", "label": "belt_one"}, {"id": "check:belt_two", "label": "belt_two"}]})
        if url.path == "/api/tests/start":
            if b.start_status != 202:
                return self.answer(b.start_status, {"error": "tests are locked on Desktop"})
            picked = {}
            if body["pc"] == "auto":
                if b.auto is None:
                    return self.answer(b.refusal_status, {"error": b.refusal})
                body = dict(body, pc=b.auto)
                picked = {"pc": b.auto, "skipped": [] if b.auto == "s2" else [{"pc": "s2", "name": "Second PC", "why": "Second PC is offline."}]}
            if body["pc"] == "d1":
                return self.answer(202, {"job": b.new_job("d1", body), **picked})
            b.command = {"id": "c1", "state": "waiting", "item": body["item"], "requested_by": shown(body["by"]), "reason": None, "code": None,
                         "job_id": None}
            b.start_body = body
            return self.answer(202, {"command": b.command, **picked})
        if url.path == "/api/tests/job" and (q.get("pc"), q.get("id")) in b.hops:
            c = b.hops[q["pc"], q["id"]]
            return self.answer(200, dict(c, command=c, job=None, log=[], log_pending=False))
        if url.path == "/api/tests/job" and q.get("id") == "c1" and b.command and not b.command["job_id"]:
            b.command.update(b.command_steps.pop(0) if len(b.command_steps) > 1 else b.command_steps[0])
            if b.command["job_id"]:
                b.new_job("s2", b.start_body)
            return self.answer(200, dict(b.command, command=b.command, job=None, log=[], log_pending=False))
        if url.path == "/api/tests/job" and q.get("id") in ("c1", *b.jobs):
            if b.drop:
                b.drop -= 1
                self.close_connection = True
                return None
            job = b.jobs[b.command["job_id"] if q["id"] == "c1" else q["id"]]
            job["state"] = b.states.pop(0) if len(b.states) > 1 else b.states[0]
            job["exit_code"] = b.exit_code
            if b.waiting and job["state"] == "queued":
                job["waiting"] = {"kind": "busy", "text": b.waiting.pop(0) if len(b.waiting) > 1 else b.waiting[0]}
            pending = b.log_waits > 0
            b.log_waits -= pending
            log = None if pending else ["line one", "the last line"]
            return self.answer(200, {"command": None, "job": dict(job, log=log), "log_pending": pending})
        if url.path == "/api/tests/turn":
            if body.get("done"):
                b.turns.append(body)
                return self.answer(200, {"ok": True})
            if b.turn_answers:
                return self.answer(*b.turn_answers.pop(0))
            return self.answer(202, {"job": b.new_job("d1", {"item": None, "by": body["by"]})})
        if url.path == "/api/tests/stop":
            return self.answer(200, {"ok": True, "killed": 1})
        return self.answer(404, {"error": "no such job"})

    do_GET = do_POST = handle_any
