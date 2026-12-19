#!/usr/bin/env python3
"""Live test telemetry sidecar emitter for Zenith test runners.

Writes active test state atomically to `<main_checkout>/art-src/check-logs/active-tests/<pid>.json`
and appends one JSON line to `<main_checkout>/art-src/check-logs/test-history.jsonl` on completion.
Zero external dependencies; all I/O is non-fatal so telemetry never breaks a test run.
"""

from __future__ import annotations

import atexit
import ctypes
from datetime import datetime, timezone
import json
import math
import os
import pathlib
import re
import subprocess
import threading
import time

REPO = pathlib.Path(__file__).resolve().parents[1]
_APPEND_LOCK = threading.Lock()
_PRIV_PATH_RE = re.compile(r"(?:[A-Za-z]:[/\\]|/)?(?:Users|home)[/\\][^/\\,\s'\"]+", re.IGNORECASE)
VALID_STATUSES = frozenset({"PASS", "FAIL", "INVALID", "BLOCKED"})


def _utc_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _sanitize_text(value: str, limit: int = 200) -> str:
    cleaned = _PRIV_PATH_RE.sub("<user-home>", str(value))
    return cleaned[:limit]


def _sanitize_env_dict(env: dict | None) -> dict | None:
    if not isinstance(env, dict) or not env:
        return None
    out: dict = {}
    for k, v in env.items():
        ks = str(k).strip()
        if not ks or v is None:
            continue
        if isinstance(v, (bool, int)):
            out[ks] = v
        elif isinstance(v, float):
            if math.isfinite(v):
                out[ks] = v
        else:
            out[ks] = _sanitize_text(str(v), limit=120)
    return out or None


def main_checkout(repo: pathlib.Path | None = None) -> pathlib.Path:
    root = pathlib.Path(repo) if repo is not None else REPO
    try:
        out = subprocess.run(
            ["git", "-C", str(root), "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True, text=True, timeout=5,
        )
        if out.returncode == 0 and out.stdout.strip():
            return pathlib.Path(out.stdout.strip()).parent
    except Exception:
        pass
    return root


def _resolve_repo_path(repo: pathlib.Path | None = None, cwd: str | pathlib.Path | None = None) -> pathlib.Path:
    if repo is not None:
        return pathlib.Path(repo)
    if cwd is not None and str(cwd).strip():
        p = pathlib.Path(str(cwd))
        if p.exists():
            return p
    return pathlib.Path.cwd() if pathlib.Path.cwd().exists() else REPO


def current_branch(repo: pathlib.Path | None = None) -> str:
    root = pathlib.Path(repo) if repo is not None else REPO
    try:
        out = subprocess.run(
            ["git", "-C", str(root), "rev-parse", "--abbrev-ref", "HEAD"],
            capture_output=True, text=True, timeout=5,
        )
        if out.returncode == 0:
            return out.stdout.strip()
    except Exception:
        pass
    return ""


def git_provenance(repo: pathlib.Path | None = None) -> dict:
    """Capture commit, dirty state, and branch from the actual checkout/worktree under test."""
    root = pathlib.Path(repo) if repo is not None else REPO
    info: dict[str, object] = {"commit": "", "dirty": None, "branch": ""}
    try:
        top = subprocess.run(
            ["git", "-C", str(root), "rev-parse", "--show-toplevel"],
            capture_output=True, text=True, timeout=5,
        )
        if top.returncode != 0 or not top.stdout.strip():
            return info
        wt_root = top.stdout.strip()
        head = subprocess.run(
            ["git", "-C", wt_root, "rev-parse", "--short=9", "HEAD"],
            capture_output=True, text=True, timeout=5,
        )
        if head.returncode == 0:
            info["commit"] = head.stdout.strip()
        br = subprocess.run(
            ["git", "-C", wt_root, "rev-parse", "--abbrev-ref", "HEAD"],
            capture_output=True, text=True, timeout=5,
        )
        if br.returncode == 0:
            info["branch"] = br.stdout.strip()
        st = subprocess.run(
            ["git", "-C", wt_root, "status", "--porcelain"],
            capture_output=True, text=True, timeout=5,
        )
        if st.returncode == 0:
            info["dirty"] = bool(st.stdout.strip())
    except Exception:
        pass
    return info


def _pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    if os.name == "nt":
        try:
            PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
            STILL_ACTIVE = 259
            handle = ctypes.windll.kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, int(pid))
            if not handle:
                return False
            try:
                code = ctypes.c_ulong()
                if ctypes.windll.kernel32.GetExitCodeProcess(handle, ctypes.byref(code)):
                    return code.value == STILL_ACTIVE
                return True
            finally:
                ctypes.windll.kernel32.CloseHandle(handle)
        except Exception:
            return True
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except Exception:
        return True


def prune_stale_active(base_dir: pathlib.Path | None = None, *, pid_check=_pid_alive) -> int:
    """Best-effort cleanup of active-tests/*.json whose PID is no longer alive. Never raises."""
    try:
        base = _resolve_base_dir(base_dir)
        if base is None:
            return 0
        active_dir = base / "active-tests"
        if not active_dir.is_dir():
            return 0
        removed = 0
        for p in active_dir.glob("*.json"):
            try:
                data = json.loads(p.read_text(encoding="utf-8", errors="replace"))
                pid = int(data.get("pid")) if isinstance(data, dict) and data.get("pid") is not None else int(p.stem)
            except Exception:
                continue
            if not pid_check(pid):
                try:
                    p.unlink(missing_ok=True)
                    removed += 1
                except OSError:
                    pass
        return removed
    except Exception:
        return 0


def _atomic_append_lines(path: pathlib.Path, lines: list[str]) -> None:
    if not lines:
        return
    payload = ("\n".join(lines) + "\n").encode("utf-8")
    path.parent.mkdir(parents=True, exist_ok=True)
    with _APPEND_LOCK:
        fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o666)
        try:
            os.write(fd, payload)
        finally:
            os.close(fd)


METRIC_UNITS = {"_pct": "%", "ups_avg": "UPS", "ups_min": "UPS", "fps_avg": "fps", "fps_low1": "fps", "_ms": "ms"}


def record_metrics(
    prefix: str,
    values: dict,
    *,
    valid: bool = True,
    how: str = "",
    at: str | None = None,
    base_dir: pathlib.Path | None = None,
    env: dict | None = None,
    qualifies_production: bool | None = None,
    status: str | None = None,
    commit: str | None = None,
    dirty: bool | None = None,
    branch: str | None = None,
    dedupe_id: str | None = None,
) -> int:
    """Append measured numbers to <base_dir>/metrics.jsonl, one JSON line each:
    {"key": "<prefix>.<name>", "value", "unit", "valid", "how", "at", ...}.
    Respects ZENITH_TEST_TELEMETRY_DIR when base_dir is None. Invalid or non-finite values are
    rejected, and status in ('INVALID', 'FAIL', 'BLOCKED') forces valid=False. Never raises."""
    try:
        base = _resolve_base_dir(base_dir)
        if base is None:
            return 0
        stamp = at or _utc_now()
        norm_status = str(status).upper() if status else None
        effective_valid = bool(valid)
        if norm_status in ("INVALID", "FAIL", "BLOCKED"):
            effective_valid = False
        clean_env = _sanitize_env_dict(env)
        clean_how = _sanitize_text(how, limit=200)
        lines = []
        for name, v in (values or {}).items():
            if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(float(v)):
                continue
            unit = next((u for suf, u in METRIC_UNITS.items() if str(name).endswith(suf)), "")
            rec: dict[str, object] = {
                "key": f"{prefix}.{name}",
                "value": v,
                "unit": unit,
                "valid": effective_valid,
                "how": clean_how,
                "at": stamp,
            }
            if norm_status:
                rec["status"] = norm_status
            if qualifies_production is not None:
                rec["qualifies_production"] = bool(qualifies_production) and effective_valid
            if commit:
                rec["commit"] = str(commit)
            if dirty is not None:
                rec["dirty"] = bool(dirty)
            if branch:
                rec["branch"] = str(branch)
            if clean_env is not None:
                rec["env"] = clean_env
            if dedupe_id:
                rec["dedupe_id"] = str(dedupe_id)[:120]
            lines.append(json.dumps(rec, ensure_ascii=False))
        if not lines:
            return 0
        _atomic_append_lines(base / "metrics.jsonl", lines)
        return len(lines)
    except Exception:
        return 0


def _atomic_write_json(path: pathlib.Path, payload: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    data = json.dumps(payload, ensure_ascii=False, indent=2) + "\n"
    tmp = path.parent / f".{path.name}.{os.getpid()}.{threading.get_ident()}.tmp"
    try:
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            f.write(data)
            f.flush()
        for attempt in range(4):
            try:
                os.replace(tmp, path)
                return
            except PermissionError:
                if attempt == 3:
                    raise
                time.sleep(0.015 * (attempt + 1))
    except Exception:
        try:
            tmp.unlink(missing_ok=True)
        except Exception:
            pass
        raise


def _resolve_base_dir(base_dir: pathlib.Path | None) -> pathlib.Path | None:
    if base_dir is not None:
        return pathlib.Path(base_dir)
    env = os.environ.get("ZENITH_TEST_TELEMETRY_DIR", "").strip()
    if env.lower() in ("off", "0", "none", "false"):
        return None
    if env:
        return pathlib.Path(env)
    return main_checkout() / "art-src" / "check-logs"


class TestTelemetry:
    """Thread-safe, non-fatal live test telemetry sidecar."""

    def __init__(
        self,
        suite: str,
        suite_key: str,
        *,
        checks: list[str] | None = None,
        total: int | None = None,
        base_dir: pathlib.Path | None = None,
        cwd: str | None = None,
        branch: str | None = None,
        commit: str | None = None,
        dirty: bool | None = None,
        profile: str | None = None,
        execution: str | None = None,
        repo: pathlib.Path | None = None,
        session_id: str | None = None,
        pid: int | None = None,
    ) -> None:
        self._lock = threading.Lock()
        self._closed = False
        self._started = False
        self._base_dir = _resolve_base_dir(base_dir)
        self.pid = os.getpid() if pid is None else int(pid)
        self.suite = str(suite)
        self.suite_key = str(suite_key)
        self._remaining: list[str] = list(checks) if checks else []
        self._in_flight: list[str] = []
        self.total = int(total) if total is not None else len(self._remaining)
        self.done = 0
        self.current = self._remaining[0] if self._remaining else ""
        self.cwd = cwd if cwd is not None else os.getcwd()
        self._repo_path = _resolve_repo_path(repo=repo, cwd=self.cwd)
        prov = git_provenance(self._repo_path) if (branch is None or commit is None or dirty is None) else {}
        self.branch = branch if branch is not None else str(prov.get("branch") or "")
        self.commit = commit if commit is not None else str(prov.get("commit") or "")
        self.dirty = dirty if dirty is not None else prov.get("dirty")
        self.profile = str(profile) if profile else ""
        self.execution = str(execution) if execution else ""
        self.session_id = (
            session_id if session_id is not None
            else (os.environ.get("ZENITH_SESSION_ID") or os.environ.get("CLAUDE_SESSION_ID") or "")
        )
        self.started_at = _utc_now()
        self._started_mono = time.monotonic()

    @property
    def active_path(self) -> pathlib.Path | None:
        if self._base_dir is None:
            return None
        return self._base_dir / "active-tests" / f"{self.pid}.json"

    @property
    def history_path(self) -> pathlib.Path | None:
        if self._base_dir is None:
            return None
        return self._base_dir / "test-history.jsonl"

    def _snapshot(self) -> dict:
        snap = {
            "pid": self.pid,
            "suite": self.suite,
            "suite_key": self.suite_key,
            "current": self.current,
            "done": self.done,
            "total": self.total,
            "remaining_checks": list(self._remaining),
            "started_at": self.started_at,
            "updated_at": _utc_now(),
            "cwd": self.cwd,
            "branch": self.branch,
            "session_id": self.session_id,
        }
        if self.commit:
            snap["commit"] = self.commit
        if self.dirty is not None:
            snap["dirty"] = bool(self.dirty)
        if self.profile:
            snap["profile"] = self.profile
        if self.execution:
            snap["execution"] = self.execution
        return snap

    def _write_locked(self) -> None:
        path = self.active_path
        if path is None or self._closed:
            return
        try:
            _atomic_write_json(path, self._snapshot())
        except Exception:
            pass

    def start(self) -> TestTelemetry:
        with self._lock:
            if not self._started and not self._closed:
                self._started = True
                self.started_at = _utc_now()
                self._started_mono = time.monotonic()
                atexit.register(self._atexit_cleanup)
                self._write_locked()
        return self

    def set_current(self, name: str, *, remaining: list[str] | None = None) -> None:
        with self._lock:
            if self._closed:
                return
            if remaining is not None:
                self._remaining = list(remaining)
            self.current = str(name)
            if name and name not in self._in_flight:
                self._in_flight.append(name)
            self._write_locked()

    def mark_done(self, name: str | None = None, *, count: int | None = None, current: str | None = None) -> None:
        with self._lock:
            if self._closed:
                return
            if name:
                if name in self._remaining:
                    self._remaining.remove(name)
                if name in self._in_flight:
                    self._in_flight.remove(name)
            self.done = int(count) if count is not None else self.done + 1
            if self.total < self.done:
                self.total = self.done
            if current is not None:
                self.current = str(current)
            elif name and self.current == name:
                self.current = self._in_flight[0] if self._in_flight else (self._remaining[0] if self._remaining else "")
            self._write_locked()

    def update(
        self,
        *,
        current: str | None = None,
        done: int | None = None,
        total: int | None = None,
        remaining_checks: list[str] | None = None,
    ) -> None:
        with self._lock:
            if self._closed:
                return
            if current is not None:
                self.current = str(current)
            if done is not None:
                self.done = int(done)
            if total is not None:
                self.total = int(total)
            if remaining_checks is not None:
                self._remaining = list(remaining_checks)
            self._write_locked()

    def finish(
        self,
        ok: bool = True,
        *,
        status: str | None = None,
        passed: int | None = None,
        failed: int | None = None,
        skipped: int | None = None,
        profile: str | None = None,
        execution: str | None = None,
    ) -> None:
        with self._lock:
            if self._closed:
                return
            self._closed = True
            active = self.active_path
            hist = self.history_path
            seconds = round(max(0.0, time.monotonic() - self._started_mono), 1)
            norm_status = str(status).upper() if status else ("PASS" if ok else "FAIL")
            if norm_status not in VALID_STATUSES:
                norm_status = "FAIL" if not ok else "PASS"
            effective_ok = bool(ok) and norm_status == "PASS"
            if failed is not None and int(failed) > 0:
                effective_ok = False
                if norm_status == "PASS":
                    norm_status = "FAIL"

            entry: dict[str, object] = {
                "at": _utc_now(),
                "suite_key": self.suite_key,
                "suite": self.suite,
                "seconds": seconds,
                "ok": effective_ok,
                "status": norm_status,
                "done": self.done,
                "total": self.total,
                "branch": self.branch,
                "commit": self.commit,
                "dirty": self.dirty,
            }
            prof = profile or self.profile
            exe = execution or self.execution
            if prof:
                entry["profile"] = str(prof)
            if exe:
                entry["execution"] = str(exe)
            if passed is not None:
                entry["passed"] = int(passed)
            if failed is not None:
                entry["failed"] = int(failed)
            if skipped is not None:
                entry["skipped"] = int(skipped)
            if self.commit:
                end_prov = git_provenance(self._repo_path)
                end_commit = str(end_prov.get("commit") or "")
                if end_commit and end_commit != self.commit:
                    entry["revision_changed"] = True
                    entry["commit_end"] = end_commit
                else:
                    entry["revision_changed"] = False

        try:
            if active is not None:
                active.unlink(missing_ok=True)
        except Exception:
            pass
        try:
            if hist is not None:
                _atomic_append_lines(hist, [json.dumps(entry, ensure_ascii=False)])
        except Exception:
            pass

    def _atexit_cleanup(self) -> None:
        with self._lock:
            if self._closed:
                return
            self._closed = True
            active = self.active_path
        try:
            if active is not None:
                active.unlink(missing_ok=True)
        except Exception:
            pass

    def __enter__(self) -> TestTelemetry:
        return self.start()

    def __exit__(self, exc_type, _exc, _tb) -> None:
        if exc_type is None:
            self.finish(ok=True)
        else:
            self.finish(ok=False, status="FAIL")


def start_telemetry(suite: str, suite_key: str, **kwargs) -> TestTelemetry | None:
    """Convenience non-fatal constructor + start()."""
    try:
        return TestTelemetry(suite, suite_key, **kwargs).start()
    except Exception:
        return None
