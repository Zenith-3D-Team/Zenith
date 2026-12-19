"""Priority 2 formal & stateful verifier for Zenith 5-place protocol sync and session state machine."""

from __future__ import annotations

from dataclasses import dataclass, replace
import re
import sys
from typing import Iterable

from tools.formal import REPO_ROOT
from tools.formal.engine import (
    Invariant,
    MutantSpec,
    MutationResult,
    VerifyResult,
    explore_bfs,
    format_verify_result,
    run_mutations,
)

EXPECTED_PROTOCOL = 1


@dataclass(frozen=True)
class ProtocolFaultConfig:
    accept_bad_protocol: bool = False
    serve_leaks_context: bool = False
    resync_drops_keep_view: bool = False
    duplicate_hello_restarts: bool = False
    barrier_tick_regresses: bool = False
    timeout_keeps_stale_view: bool = False


@dataclass(frozen=True)
class ProtocolState:
    conn: str  # "DISCONNECTED" | "HANDSHAKING" | "READY" | "RESYNCING" | "SURFACE_CHANGE" | "TIMED_OUT"
    proto_ver: int
    active_ctx: int  # 0 = primary storage.f3d, 1 = extra client
    serve_depth: int
    remote_view_si: int  # 0 = character surface, 2 = remote surface
    keep_view: bool
    barrier_tick: int
    welcome_seq: int
    surface_id: int

    def key(self) -> tuple:
        return (
            self.conn,
            self.proto_ver,
            self.active_ctx,
            self.serve_depth,
            self.remote_view_si,
            self.keep_view,
            self.barrier_tick,
            self.welcome_seq,
            self.surface_id,
        )


def _protocol_actions(state: ProtocolState, faults: ProtocolFaultConfig) -> Iterable[tuple[str, ProtocolState, str]]:
    # 1. Valid hello (initial connect or duplicate keepalive hello).
    if state.conn in ("DISCONNECTED", "TIMED_OUT"):
        yield (
            "send_hello_v1",
            replace(
                state,
                conn="HANDSHAKING",
                proto_ver=EXPECTED_PROTOCOL,
                active_ctx=0,
                serve_depth=0,
                keep_view=False,
                remote_view_si=0,
                barrier_tick=state.barrier_tick + 1,
                welcome_seq=state.welcome_seq + 1,
            ),
            "fresh_handshake",
        )
        # Mismatched protocol hello.
        if faults.accept_bad_protocol:
            yield (
                "send_hello_mismatch_v99",
                replace(state, conn="READY", proto_ver=99, welcome_seq=state.welcome_seq + 1),
                "bad_protocol_accepted",
            )
        else:
            yield (
                "send_hello_mismatch_v99",
                replace(state, conn="DISCONNECTED", proto_ver=99),
                "bad_protocol_rejected",
            )

    # 2. Duplicate hello while HANDSHAKING or READY (keepalive w=1).
    if state.conn == "READY":
        if faults.duplicate_hello_restarts:
            yield (
                "duplicate_hello_keepalive",
                replace(
                    state,
                    conn="HANDSHAKING",
                    welcome_seq=state.welcome_seq + 1,
                ),
                "erroneous_restart_on_duplicate_hello",
            )
        else:
            yield (
                "duplicate_hello_keepalive",
                state,
                "idempotent_keepalive",
            )

    # 3. Handshake progression -> READY.
    if state.conn == "HANDSHAKING":
        yield (
            "complete_handshake",
            replace(
                state,
                conn="READY",
                barrier_tick=state.barrier_tick + 1,
            ),
            f"keep_view={state.keep_view}",
        )

    # 4. Remote view toggle, full resync (H25 keep_view), surface change, serve() multi-client switch, barrier step.
    if state.conn == "READY":
        if state.remote_view_si == 0:
            yield (
                "enter_remote_view",
                replace(state, remote_view_si=2),
                "view_si=2",
            )

        # Resync full=1 -> RESYNCING -> HANDSHAKING with keep_view=True.
        yield (
            "request_resync_full",
            replace(
                state,
                conn="RESYNCING",
                keep_view=True,
                barrier_tick=state.barrier_tick + 1,
            ),
            "resync_full=1",
        )

        # Surface change (lightweight, keeps prototypes & connection).
        nxt_surface = 2 if state.surface_id == 1 else 1
        yield (
            "begin_surface_change",
            replace(
                state,
                conn="SURFACE_CHANGE",
                surface_id=nxt_surface,
                barrier_tick=state.barrier_tick + 1,
            ),
            f"si={nxt_surface}",
        )

        # Multi-client serve() context switch (even if inner fn raises, pcall restores primary!).
        if faults.serve_leaks_context:
            yield (
                "serve_extra_client",
                replace(state, active_ctx=1, serve_depth=1),
                "leaked_extra_ctx",
            )
        else:
            yield (
                "serve_extra_client",
                replace(state, active_ctx=0, serve_depth=0),
                "restored_primary_ctx",
            )

        # Barrier tick progression (monotonic).
        if state.barrier_tick < 6:
            nxt_tick = max(0, state.barrier_tick - 1) if faults.barrier_tick_regresses else state.barrier_tick + 1
            yield (
                "barrier_step",
                replace(state, barrier_tick=nxt_tick),
                f"tick={nxt_tick}",
            )

        # Timeout drop.
        yield (
            "timeout_drop",
            replace(
                state,
                conn="TIMED_OUT",
                remote_view_si=state.remote_view_si if faults.timeout_keeps_stale_view else 0,
                keep_view=False,
            ),
            "silent_over_TIMEOUT",
        )

    if state.conn == "RESYNCING":
        nxt_view = 0 if faults.resync_drops_keep_view else state.remote_view_si
        yield (
            "resync_restart_handshake",
            replace(
                state,
                conn="HANDSHAKING",
                remote_view_si=nxt_view,
                welcome_seq=state.welcome_seq + 1,
                barrier_tick=state.barrier_tick + 1,
            ),
            f"keep_view={state.keep_view} view_si={nxt_view}",
        )

    if state.conn == "SURFACE_CHANGE":
        yield (
            "finish_surface_change",
            replace(
                state,
                conn="READY",
                barrier_tick=state.barrier_tick + 1,
            ),
            f"si={state.surface_id}",
        )

    if state.conn == "TIMED_OUT":
        yield (
            "cleanup_timeout",
            replace(
                state,
                conn="DISCONNECTED",
                active_ctx=0,
                serve_depth=0,
                keep_view=False,
                remote_view_si=0,
            ),
            "dropped_to_disconnected",
        )


def build_protocol_invariants() -> list[Invariant]:
    def inv_mismatch_never_ready(_prev: ProtocolState | None, _action: str, nxt: ProtocolState) -> bool | str:
        if nxt.conn == "READY" and nxt.proto_ver != EXPECTED_PROTOCOL:
            return f"Session reached READY with mismatched protocol v={nxt.proto_ver} (expected {EXPECTED_PROTOCOL})."
        return True

    def inv_serve_restores_primary(_prev: ProtocolState | None, _action: str, nxt: ProtocolState) -> bool | str:
        if nxt.active_ctx != 0 or nxt.serve_depth != 0:
            return f"M.serve leaked non-primary storage.f3d context (active_ctx={nxt.active_ctx}, depth={nxt.serve_depth})."
        return True

    def inv_resync_keep_view_h25(prev: ProtocolState | None, action: str, nxt: ProtocolState) -> bool | str:
        if prev is None or action != "resync_restart_handshake":
            return True
        if prev.keep_view and prev.remote_view_si != 0 and nxt.remote_view_si != prev.remote_view_si:
            return (
                f"Full resync cleared remote_view_si ({prev.remote_view_si} -> {nxt.remote_view_si}) "
                "despite H25 keep_view=True."
            )
        return True

    def inv_duplicate_hello_idempotent(prev: ProtocolState | None, action: str, nxt: ProtocolState) -> bool | str:
        if prev is None or action != "duplicate_hello_keepalive":
            return True
        if prev.conn == "READY" and (nxt.conn != "READY" or nxt.welcome_seq != prev.welcome_seq):
            return (
                f"Duplicate hello while READY restarted handshake "
                f"(conn={nxt.conn}, welcome_seq {prev.welcome_seq}->{nxt.welcome_seq})."
            )
        return True

    def inv_barrier_tick_monotonic(prev: ProtocolState | None, _action: str, nxt: ProtocolState) -> bool | str:
        if prev is None:
            return True
        if prev.conn not in ("DISCONNECTED", "TIMED_OUT") and nxt.conn not in ("DISCONNECTED", "TIMED_OUT"):
            if nxt.barrier_tick < prev.barrier_tick:
                return f"Barrier tick regressed mid-session ({prev.barrier_tick} -> {nxt.barrier_tick})."
        return True

    def inv_timeout_clears_session(_prev: ProtocolState | None, _action: str, nxt: ProtocolState) -> bool | str:
        if nxt.conn in ("DISCONNECTED", "TIMED_OUT") and (nxt.remote_view_si != 0 or nxt.keep_view):
            return f"Timeout/disconnect retained stale remote view (view_si={nxt.remote_view_si}, keep_view={nxt.keep_view})."
        return True

    return [
        Invariant(
            "protocol_mismatch_never_ready",
            inv_mismatch_never_ready,
            "Incompatible protocol version must never transition session to READY.",
        ),
        Invariant(
            "serve_restores_primary_context",
            inv_serve_restores_primary,
            "Multi-client M.serve must always restore primary storage.f3d.",
        ),
        Invariant(
            "resync_preserves_keep_view_h25",
            inv_resync_keep_view_h25,
            "Full resync must preserve remote surface view (H25 keep_view).",
        ),
        Invariant(
            "duplicate_hello_idempotent",
            inv_duplicate_hello_idempotent,
            "Duplicate keepalive hello while READY must be idempotent.",
        ),
        Invariant(
            "barrier_tick_monotonic",
            inv_barrier_tick_monotonic,
            "Barrier tick must remain monotonically non-decreasing within an active session.",
        ),
        Invariant(
            "timeout_clears_session",
            inv_timeout_clears_session,
            "Timeout and disconnect must clear stale remote view and session state.",
        ),
    ]


def _initial_protocol_states() -> list[ProtocolState]:
    return [
        ProtocolState(
            conn="DISCONNECTED",
            proto_ver=EXPECTED_PROTOCOL,
            active_ctx=0,
            serve_depth=0,
            remote_view_si=0,
            keep_view=False,
            barrier_tick=0,
            welcome_seq=0,
            surface_id=1,
        )
    ]


def verify_abstract_bfs(
    faults: ProtocolFaultConfig | None = None,
    *,
    max_states: int = 1500,
    max_depth: int = 10,
    name: str = "protocol_sync_bfs",
) -> VerifyResult:
    cfg = faults or ProtocolFaultConfig()
    return explore_bfs(
        _initial_protocol_states,
        lambda s: _protocol_actions(s, cfg),
        build_protocol_invariants(),
        max_states=max_states,
        max_depth=max_depth,
        name=name,
        layer="ABSTRACT_MODEL",
        key_fn=lambda s: s.key(),
    )


def _find_line(lines: list[str], pat: re.Pattern[str]) -> tuple[int, str] | None:
    for idx, text in enumerate(lines, start=1):
        if pat.search(text):
            return idx, text.strip()
    return None


def probe_production_code() -> VerifyResult:
    """Read-only structural check across the 5 protocol lockstep files."""
    files = {
        "session_lua": REPO_ROOT / "mod" / "factorio-3d-bridge" / "scripts" / "session.lua",
        "bridge_gd": REPO_ROOT / "client" / "scripts" / "net" / "bridge.gd",
        "protocol_py": REPO_ROOT / "tools" / "protocol.py",
        "mock_server_py": REPO_ROOT / "tools" / "mock_server.py",
        "protocol_md": REPO_ROOT / "docs" / "PROTOCOL.md",
    }
    missing_files = [k for k, p in files.items() if not p.exists()]
    if missing_files:
        return VerifyResult(
            name="protocol_5place_structural",
            layer="STRUCTURAL_SOURCE_CHECK",
            status="FAIL",
            explored_states=0,
            explored_edges=0,
            depth_reached=0,
            notes=[f"Missing 5-place protocol files: {missing_files}"],
            check_kind="structural_source_inspection",
            proves_behavioral_equivalence=False,
            source_lines_scanned=0,
        )

    texts = {k: p.read_text(encoding="utf-8", errors="replace") for k, p in files.items()}
    lines_map = {k: t.splitlines() for k, t in texts.items()}
    notes: list[str] = []
    problems: list[str] = []

    # 1. Check PROTOCOL version across session.lua, bridge.gd, mock_server.py, docs/PROTOCOL.md.
    m_lua = re.search(r"M\.PROTOCOL\s*=\s*(\d+)", texts["session_lua"])
    m_gd = re.search(r"const\s+PROTOCOL\s*:=\s*(\d+)", texts["bridge_gd"])
    m_mock = re.search(r"^PROTOCOL\s*=\s*(\d+)", texts["mock_server_py"], re.M)
    m_doc = re.search(r"#\s*Bridge protocol \(v(\d+)\)", texts["protocol_md"])

    vers = {
        "session.lua": int(m_lua.group(1)) if m_lua else None,
        "bridge.gd": int(m_gd.group(1)) if m_gd else None,
        "mock_server.py": int(m_mock.group(1)) if m_mock else None,
        "PROTOCOL.md": int(m_doc.group(1)) if m_doc else None,
    }
    notes.append(f"[protocol_versions] {vers}")
    if len(set(vers.values())) != 1 or None in vers.values():
        problems.append(f"Protocol version mismatch across 5-place files: {vers}")

    # 2. session.lua anchors: pcall packet guarding, serve() restoration, keep_view on resync.
    lua_checks = {
        "session_pcall_decode": re.compile(r"pcall\(helpers\.json_to_table"),
        "session_pcall_dispatch": re.compile(r"pcall\(handler,\s*msg,\s*port\)"),
        "session_serve_restore": re.compile(r"storage\.f3d\s*=\s*primary"),
        "session_keep_view_resync": re.compile(r"M\.handshake\(true\)"),
    }
    for label, pat in lua_checks.items():
        hit = _find_line(lines_map["session_lua"], pat)
        if hit:
            notes.append(f"[{label}] session.lua:{hit[0]}: {hit[1]}")
        else:
            problems.append(f"Missing expected session.lua anchor: {label}")

    # 3. bridge.gd anchors: mismatch check, WireDecode bad_json/bad_frames, resync_guard.
    gd_checks = {
        "bridge_proto_check": re.compile(r'_int_or\(msg\.get\("v"\),\s*0\)\s*!=\s*PROTOCOL'),
        "bridge_bad_json": re.compile(r'stats\["bad_json"\]'),
        "bridge_bad_frames": re.compile(r'stats\["bad_frames"\]'),
        "bridge_resync_guard": re.compile(r"func full_resync_cooldown"),
    }
    for label, pat in gd_checks.items():
        hit = _find_line(lines_map["bridge_gd"], pat)
        if hit:
            notes.append(f"[{label}] bridge.gd:{hit[0]}: {hit[1]}")
        else:
            problems.append(f"Missing expected bridge.gd anchor: {label}")

    # Honest observation on mismatch behavior in bridge.gd (warns via push_warning rather than hard-disconnecting).
    warn_hit = _find_line(lines_map["bridge_gd"], re.compile(r"push_warning\(\"Bridge mod"))
    if warn_hit:
        notes.append(
            f"[bridge_mismatch_policy] bridge.gd:{warn_hit[0]}: warns on protocol mismatch without disconnecting"
        )

    # 4. tools/protocol.py <-> docs/PROTOCOL.md table sync check.
    tools_dir = str(REPO_ROOT / "tools")
    added = False
    if tools_dir not in sys.path:
        sys.path.insert(0, tools_dir)
        added = True
    try:
        import protocol as proto_mod  # type: ignore

        doc_errs = proto_mod.doc_problems(files["protocol_md"])
        notes.append(
            f"[protocol_py_wire_version] protocol.py:WIRE_VERSION={proto_mod.WIRE_VERSION}, "
            f"reliable={len(proto_mod.RELIABLE)}, immediate={len(proto_mod.IMMEDIATE)}"
        )
        if doc_errs:
            problems.extend(doc_errs)
        else:
            notes.append("[protocol_md_table_sync] docs/PROTOCOL.md matches protocol.py RELIABLE/IMMEDIATE 100%")
    finally:
        if added and tools_dir in sys.path:
            sys.path.remove(tools_dir)

    if problems:
        notes.extend(f"[ERROR] {p}" for p in problems)

    notes.append("Structural source/lockstep check only; does NOT execute live Factorio/Godot handshake.")
    return VerifyResult(
        name="protocol_5place_structural",
        layer="STRUCTURAL_SOURCE_CHECK",
        status="FAIL" if problems else "PASS",
        explored_states=0,
        explored_edges=len(notes),
        depth_reached=0,
        notes=notes,
        check_kind="structural_source_inspection",
        proves_behavioral_equivalence=False,
        source_lines_scanned=sum(len(v) for v in lines_map.values()),
    )


def production_differential_status() -> VerifyResult:
    return VerifyResult(
        name="protocol_live_differential",
        layer="PRODUCTION_DIFFERENTIAL",
        status="NOT RUN",
        explored_states=0,
        explored_edges=0,
        depth_reached=0,
        notes=[
            "Live Factorio/Godot protocol differential test not executed by pure-Python formal runner; "
            "run test_protocol_sync + live_check.py --binary for executable wire verification."
        ],
        check_kind="executable_differential_test",
        proves_behavioral_equivalence=False,
        source_lines_scanned=0,
    )


def run_protocol_mutations(mode: str = "quick") -> tuple[bool, list[MutationResult]]:
    max_states = 600 if mode == "quick" else 1500
    max_depth = 8 if mode == "quick" else 10

    def base_runner() -> VerifyResult:
        return verify_abstract_bfs(ProtocolFaultConfig(), max_states=max_states, max_depth=max_depth, name="proto_base")

    mutants = [
        MutantSpec(
            "mut_accept_bad_protocol",
            "protocol_mismatch_never_ready",
            "Accept mismatched protocol v99 into READY state.",
            lambda: verify_abstract_bfs(ProtocolFaultConfig(accept_bad_protocol=True), max_states=max_states, max_depth=max_depth, name="mut_bad_proto"),
        ),
        MutantSpec(
            "mut_serve_leaks_context",
            "serve_restores_primary_context",
            "Fail to restore storage.f3d after M.serve(extra).",
            lambda: verify_abstract_bfs(ProtocolFaultConfig(serve_leaks_context=True), max_states=max_states, max_depth=max_depth, name="mut_serve_leak"),
        ),
        MutantSpec(
            "mut_resync_drops_keep_view",
            "resync_preserves_keep_view_h25",
            "Clear remote_view_si during full resync despite keep_view.",
            lambda: verify_abstract_bfs(ProtocolFaultConfig(resync_drops_keep_view=True), max_states=max_states, max_depth=max_depth, name="mut_drop_view"),
        ),
        MutantSpec(
            "mut_duplicate_hello_restarts",
            "duplicate_hello_idempotent",
            "Restart handshake on duplicate keepalive hello while READY.",
            lambda: verify_abstract_bfs(ProtocolFaultConfig(duplicate_hello_restarts=True), max_states=max_states, max_depth=max_depth, name="mut_dup_hello"),
        ),
        MutantSpec(
            "mut_barrier_tick_regresses",
            "barrier_tick_monotonic",
            "Allow barrier_tick to decrease mid-session.",
            lambda: verify_abstract_bfs(ProtocolFaultConfig(barrier_tick_regresses=True), max_states=max_states, max_depth=max_depth, name="mut_barrier_reg"),
        ),
    ]
    return run_mutations("protocol_sync", base_runner, mutants)


def run_all(mode: str = "quick", include_mutations: bool = False, bounds: dict | None = None) -> dict:
    b = bounds or {}
    max_states = int(b.get("max_states", 800 if mode == "quick" else 2000))
    max_depth = int(b.get("max_depth", 8 if mode == "quick" else 12))
    bfs_res = verify_abstract_bfs(max_states=max_states, max_depth=max_depth)
    probe_res = probe_production_code()
    diff_res = production_differential_status()

    mut_ok = True
    mut_results: list[MutationResult] = []
    if include_mutations:
        mut_ok, mut_results = run_protocol_mutations(mode=mode)

    return {
        "name": "verify_protocol_sync",
        "ok": bfs_res.status == "PASS" and probe_res.status == "PASS" and mut_ok,
        "abstract_results": [bfs_res],
        "structural_checks": [probe_res],
        "production_differential": [diff_res],
        "production_probes": [probe_res, diff_res],
        "mutations": mut_results,
    }


if __name__ == "__main__":
    report = run_all(mode="quick", include_mutations=True)
    for r in report["abstract_results"] + report["production_probes"]:
        print(format_verify_result(r))
    for m in report["mutations"]:
        print(f"[{m.status}] {m.mutant_name} -> {m.target_invariant}: {m.detail}")
    raise SystemExit(0 if report["ok"] else 1)
