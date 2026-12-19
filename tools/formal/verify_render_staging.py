"""Priority 3 formal & stateful verifier for multi-threaded render staging and RenderingServer safety."""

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


@dataclass(frozen=True)
class RenderFaultConfig:
    mutate_staged_image: bool = False
    unguarded_main_rs_readback: bool = False
    free_rid_off_render_thread: bool = False
    invert_lock_order: bool = False


@dataclass(frozen=True)
class RenderStagingState:
    worker_phase: str  # "IDLE" | "TABLES_LOCKED" | "GPU_FRAME_LOCKED"
    main_phase: str  # "IDLE" | "GPU_FRAME_LOCKED"
    worker_locks: tuple[str, ...]
    main_locks: tuple[str, ...]
    staged_gen: int  # 0 = empty, >0 = generation staged
    staged_version_at_publish: int
    staged_version_current: int
    gpu_uploaded_gen: int
    render_drawn_gen: int
    live_rids: tuple[int, ...]
    pending_free_rids: tuple[int, ...]
    rid_free_actors: tuple[tuple[int, str], ...]
    last_rs_readback_actor: str | None
    next_rid: int

    def key(self) -> tuple:
        return (
            self.worker_phase,
            self.main_phase,
            self.worker_locks,
            self.main_locks,
            self.staged_gen,
            self.staged_version_at_publish,
            self.staged_version_current,
            self.gpu_uploaded_gen,
            self.render_drawn_gen,
            self.live_rids,
            self.pending_free_rids,
            self.rid_free_actors,
            self.last_rs_readback_actor,
        )


def _render_actions(state: RenderStagingState, faults: RenderFaultConfig) -> Iterable[tuple[str, RenderStagingState, str]]:
    # --- Actor 1: WorkerThread ---
    if state.worker_phase == "IDLE":
        yield (
            "WorkerThread:acquire_tables_mx",
            replace(state, worker_phase="TABLES_LOCKED", worker_locks=("tables_mx_",)),
            "lock(tables_mx_)",
        )
        if faults.invert_lock_order:
            yield (
                "WorkerThread:acquire_gpu_frame_mx_first",
                replace(state, worker_phase="GPU_FRAME_LOCKED", worker_locks=("gpu_frame_mx_", "tables_mx_")),
                "acquired gpu_frame_mx_ before tables_mx_",
            )
        if faults.mutate_staged_image and state.staged_gen > 0:
            yield (
                "WorkerThread:mutate_published_staged_image",
                replace(state, staged_version_current=state.staged_version_current + 1),
                f"mutated gen={state.staged_gen} version {state.staged_version_current}->{state.staged_version_current + 1} in-place",
            )

    elif state.worker_phase == "TABLES_LOCKED":
        yield (
            "WorkerThread:acquire_gpu_frame_mx",
            replace(state, worker_phase="GPU_FRAME_LOCKED", worker_locks=("tables_mx_", "gpu_frame_mx_")),
            "tables_mx_ -> gpu_frame_mx_",
        )

    elif state.worker_phase == "GPU_FRAME_LOCKED":
        nxt_gen = min(state.gpu_uploaded_gen + 1, 3)
        if nxt_gen == state.staged_gen and nxt_gen < 3:
            nxt_gen += 1
        yield (
            "WorkerThread:stage_immutable_image",
            replace(
                state,
                worker_phase="IDLE",
                worker_locks=(),
                staged_gen=nxt_gen,
                staged_version_at_publish=1,
                staged_version_current=1,
            ),
            f"gpu_staged_mx_ publish gen={nxt_gen}",
        )

    # --- Actor 2: MainThread ---
    if state.main_phase == "IDLE":
        if state.staged_gen > 0:
            yield (
                "MainThread:gpu_apply_staged",
                replace(
                    state,
                    staged_gen=0,
                    gpu_uploaded_gen=state.staged_gen,
                ),
                f"popped gpu_staged_ gen={state.staged_gen} without tables_mx_",
            )
        if len(state.live_rids) < 2 and state.next_rid <= 4:
            rid = state.next_rid
            yield (
                "MainThread:alloc_rid",
                replace(
                    state,
                    live_rids=state.live_rids + (rid,),
                    next_rid=rid + 1,
                ),
                f"rid={rid}",
            )
        if state.live_rids:
            rid = state.live_rids[0]
            rest = state.live_rids[1:]
            if faults.free_rid_off_render_thread:
                yield (
                    "MainThread:free_rid_directly",
                    replace(
                        state,
                        live_rids=rest,
                        rid_free_actors=state.rid_free_actors + ((rid, "MainThread"),),
                    ),
                    f"free_rid({rid}) on MainThread",
                )
            elif rid not in state.pending_free_rids:
                yield (
                    "MainThread:queue_rid_free",
                    replace(
                        state,
                        live_rids=rest,
                        pending_free_rids=state.pending_free_rids + (rid,),
                    ),
                    f"deferred free_rid({rid}) to RenderThread",
                )

        if faults.unguarded_main_rs_readback:
            yield (
                "MainThread:rs_readback",
                replace(state, last_rs_readback_actor="MainThread"),
                "RenderingServer readback on separate render thread",
            )
        else:
            yield (
                "MainThread:guarded_cpu_cache_read",
                state,
                "uses CPU shadow / RenderReads.old guard",
            )

    # --- Actor 3: RenderThread ---
    if state.render_drawn_gen < state.gpu_uploaded_gen:
        yield (
            "RenderThread:draw_uploaded_textures",
            replace(state, render_drawn_gen=state.gpu_uploaded_gen),
            f"render gen={state.gpu_uploaded_gen}",
        )
    if state.pending_free_rids:
        rid = state.pending_free_rids[0]
        yield (
            "RenderThread:free_rid_on_render_thread",
            replace(
                state,
                pending_free_rids=state.pending_free_rids[1:],
                rid_free_actors=state.rid_free_actors + ((rid, "RenderThread"),),
            ),
            f"safe free_rid({rid}) on RenderThread",
        )


def build_render_invariants() -> list[Invariant]:
    def inv_staged_image_immutable(_prev: RenderStagingState | None, _action: str, nxt: RenderStagingState) -> bool | str:
        if nxt.staged_gen > 0 and nxt.staged_version_current != nxt.staged_version_at_publish:
            return (
                f"Staged Image gen={nxt.staged_gen} mutated after publication "
                f"(v{nxt.staged_version_at_publish} -> v{nxt.staged_version_current})."
            )
        return True

    def inv_no_main_rs_readback(_prev: RenderStagingState | None, _action: str, nxt: RenderStagingState) -> bool | str:
        if nxt.last_rs_readback_actor == "MainThread":
            return "MainThread issued unguarded RenderingServer readback while render thread is separate."
        return True

    def inv_rid_render_thread_only(_prev: RenderStagingState | None, _action: str, nxt: RenderStagingState) -> bool | str:
        bad = [(rid, actor) for rid, actor in nxt.rid_free_actors if actor != "RenderThread"]
        if bad:
            return f"RID freed off RenderThread: {bad}"
        if set(nxt.live_rids) & set(nxt.pending_free_rids):
            return f"RID simultaneously live and queued for free: {nxt.live_rids} & {nxt.pending_free_rids}"
        return True

    def inv_lock_hierarchy_acyclic(_prev: RenderStagingState | None, _action: str, nxt: RenderStagingState) -> bool | str:
        order = {"tables_mx_": 1, "gpu_frame_mx_": 2}
        for label, locks in (("WorkerThread", nxt.worker_locks), ("MainThread", nxt.main_locks)):
            ranks = [order[lk] for lk in locks if lk in order]
            if ranks != sorted(ranks):
                return f"Lock hierarchy inversion in {label}: acquired {locks} (expected tables_mx_ -> gpu_frame_mx_)."
        return True

    return [
        Invariant(
            "staged_image_immutable_after_publish",
            inv_staged_image_immutable,
            "Staged Image resources must remain immutable once moved into gpu_staged_.",
        ),
        Invariant(
            "no_main_thread_rs_readback",
            inv_no_main_rs_readback,
            "MainThread must not perform unguarded synchronous RenderingServer readbacks.",
        ),
        Invariant(
            "rid_freed_only_on_render_thread_and_valid",
            inv_rid_render_thread_only,
            "RIDs must be freed exclusively on RenderThread with no live/free overlap.",
        ),
        Invariant(
            "lock_hierarchy_acyclic",
            inv_lock_hierarchy_acyclic,
            "Worker/Main locks must obey tables_mx_ -> gpu_frame_mx_ -> leaf mutexes.",
        ),
    ]


def _initial_render_states() -> list[RenderStagingState]:
    return [
        RenderStagingState(
            worker_phase="IDLE",
            main_phase="IDLE",
            worker_locks=(),
            main_locks=(),
            staged_gen=0,
            staged_version_at_publish=0,
            staged_version_current=0,
            gpu_uploaded_gen=0,
            render_drawn_gen=0,
            live_rids=(),
            pending_free_rids=(),
            rid_free_actors=(),
            last_rs_readback_actor=None,
            next_rid=1,
        )
    ]


def verify_abstract_bfs(
    faults: RenderFaultConfig | None = None,
    *,
    max_states: int = 1200,
    max_depth: int = 10,
    name: str = "render_staging_bfs",
) -> VerifyResult:
    cfg = faults or RenderFaultConfig()
    return explore_bfs(
        _initial_render_states,
        lambda s: _render_actions(s, cfg),
        build_render_invariants(),
        max_states=max_states,
        max_depth=max_depth,
        name=name,
        layer="ABSTRACT_MODEL",
        key_fn=lambda s: s.key(),
    )


def _find_lines(lines: list[str], pat: re.Pattern[str]) -> list[tuple[int, str]]:
    return [(i, ln.strip()) for i, ln in enumerate(lines, start=1) if pat.search(ln)]


def probe_production_code() -> VerifyResult:
    """Read-only probe invoking render_sync_check.static_scan and inspecting C++ staging/locks."""
    notes: list[str] = []
    problems: list[str] = []

    tools_dir = str(REPO_ROOT / "tools")
    added = False
    if tools_dir not in sys.path:
        sys.path.insert(0, tools_dir)
        added = True
    try:
        import render_sync_check as rsc  # type: ignore

        unguarded_reads = rsc.static_scan()
        mat_dups = rsc.material_duplicates()
        notes.append(f"[render_sync_check.static_scan] unguarded_reads={len(unguarded_reads)}")
        notes.append(f"[render_sync_check.material_duplicates] unguarded_shader_dups={len(mat_dups)}")
        if unguarded_reads:
            problems.extend(unguarded_reads)
    finally:
        if added and tools_dir in sys.path:
            sys.path.remove(tools_dir)

    gpu_cpp = REPO_ROOT / "client" / "native" / "belt_sim" / "src" / "belt_lines_draw_gpu.cpp"
    nat_cpp = REPO_ROOT / "client" / "native" / "belt_sim" / "src" / "belt_lines_draw_native.cpp"
    nat_h = REPO_ROOT / "client" / "native" / "belt_sim" / "src" / "belt_lines_draw_native.h"

    for p in (gpu_cpp, nat_cpp, nat_h):
        if not p.exists():
            problems.append(f"Missing C++ file: {p}")

    total_lines = 0
    if not problems:
        gpu_lines = gpu_cpp.read_text(encoding="utf-8", errors="replace").splitlines()
        nat_lines = nat_cpp.read_text(encoding="utf-8", errors="replace").splitlines()
        h_lines = nat_h.read_text(encoding="utf-8", errors="replace").splitlines()
        total_lines = len(gpu_lines) + len(nat_lines) + len(h_lines)

        apply_staged = _find_lines(gpu_lines, re.compile(r"BeltLinesDrawNative::gpu_apply_staged\("))
        stage_frame = _find_lines(gpu_lines, re.compile(r"BeltLinesDrawNative::gpu_stage_frame\("))
        staged_mx_gpu = _find_lines(gpu_lines, re.compile(r"gpu_staged_mx_"))
        tables_mx_gpu = _find_lines(gpu_lines, re.compile(r"tables_mx_"))
        lock_order_h = _find_lines(h_lines, re.compile(r"Lock order:\s*tables_mx_"))
        tables_mx_nat = _find_lines(nat_lines, re.compile(r"tables_mx_"))

        if apply_staged:
            ln, txt = apply_staged[0]
            # Check that gpu_apply_staged pops gpu_staged_ under gpu_staged_mx_ and does NOT lock tables_mx_.
            raw_body = "\n".join(gpu_lines[ln - 1 : min(len(gpu_lines), ln + 35)])
            body_no_comments = re.sub(r"//[^\n]*|/\*.*?\*/", "", raw_body, flags=re.S)
            uses_staged_mx = "gpu_staged_mx_" in body_no_comments
            locks_tables_mx = "tables_mx_" in body_no_comments
            notes.append(
                f"[gpu_apply_staged] belt_lines_draw_gpu.cpp:{ln}: {txt} "
                f"(uses_gpu_staged_mx={uses_staged_mx}, locks_tables_mx={locks_tables_mx})"
            )
            if not uses_staged_mx or locks_tables_mx:
                problems.append("gpu_apply_staged must use gpu_staged_mx_ without locking tables_mx_")
        else:
            problems.append("gpu_apply_staged not found in belt_lines_draw_gpu.cpp")

        if stage_frame:
            notes.append(f"[gpu_stage_frame] belt_lines_draw_gpu.cpp:{stage_frame[0][0]}: {stage_frame[0][1]}")
        if lock_order_h:
            notes.append(f"[lock_order_doc] belt_lines_draw_native.h:{lock_order_h[0][0]}: {lock_order_h[0][1]}")
        notes.append(
            f"[mutex_sites] gpu_cpp:tables_mx_={len(tables_mx_gpu)}, gpu_staged_mx_={len(staged_mx_gpu)}; "
            f"native_cpp:tables_mx_={len(tables_mx_nat)}"
        )

    if problems:
        notes.extend(f"[ERROR] {p}" for p in problems)

    notes.append("Structural source/static scan only; does NOT execute Godot render-thread staging.")
    return VerifyResult(
        name="render_staging_structural",
        layer="STRUCTURAL_SOURCE_CHECK",
        status="FAIL" if problems else "PASS",
        explored_states=0,
        explored_edges=len(notes),
        depth_reached=0,
        notes=notes,
        check_kind="structural_source_inspection",
        proves_behavioral_equivalence=False,
        source_lines_scanned=total_lines,
    )


def production_differential_status() -> VerifyResult:
    return VerifyResult(
        name="render_staging_production_differential",
        layer="PRODUCTION_DIFFERENTIAL",
        status="NOT RUN",
        explored_states=0,
        explored_edges=0,
        depth_reached=0,
        notes=[
            "Executable Godot render-thread test not executed by pure-Python formal runner; "
            "run render_sync_check --run for runtime verification."
        ],
        check_kind="executable_differential_test",
        proves_behavioral_equivalence=False,
        source_lines_scanned=0,
    )


def run_render_mutations(mode: str = "quick") -> tuple[bool, list[MutationResult]]:
    max_states = 600 if mode == "quick" else 1500
    max_depth = 8 if mode == "quick" else 10

    def base_runner() -> VerifyResult:
        return verify_abstract_bfs(RenderFaultConfig(), max_states=max_states, max_depth=max_depth, name="render_base")

    mutants = [
        MutantSpec(
            "mut_mutate_staged_image",
            "staged_image_immutable_after_publish",
            "Mutate published Image buffer in-place after moving to gpu_staged_.",
            lambda: verify_abstract_bfs(RenderFaultConfig(mutate_staged_image=True), max_states=max_states, max_depth=max_depth, name="mut_staged_mut"),
        ),
        MutantSpec(
            "mut_unguarded_main_rs_readback",
            "no_main_thread_rs_readback",
            "Perform synchronous RenderingServer readback on MainThread while render thread is separate.",
            lambda: verify_abstract_bfs(RenderFaultConfig(unguarded_main_rs_readback=True), max_states=max_states, max_depth=max_depth, name="mut_rs_read"),
        ),
        MutantSpec(
            "mut_free_rid_off_render_thread",
            "rid_freed_only_on_render_thread_and_valid",
            "Free RID directly on MainThread instead of deferring to RenderThread.",
            lambda: verify_abstract_bfs(RenderFaultConfig(free_rid_off_render_thread=True), max_states=max_states, max_depth=max_depth, name="mut_rid_free"),
        ),
        MutantSpec(
            "mut_invert_lock_order",
            "lock_hierarchy_acyclic",
            "Acquire gpu_frame_mx_ before tables_mx_, inverting lock order.",
            lambda: verify_abstract_bfs(RenderFaultConfig(invert_lock_order=True), max_states=max_states, max_depth=max_depth, name="mut_lock_inv"),
        ),
    ]
    return run_mutations("render_staging", base_runner, mutants)


def run_all(mode: str = "quick", include_mutations: bool = False, bounds: dict | None = None) -> dict:
    b = bounds or {}
    max_states = int(b.get("max_states", 800 if mode == "quick" else 2500))
    max_depth = int(b.get("max_depth", 8 if mode == "quick" else 12))
    bfs_res = verify_abstract_bfs(max_states=max_states, max_depth=max_depth)
    probe_res = probe_production_code()
    diff_res = production_differential_status()

    mut_ok = True
    mut_results: list[MutationResult] = []
    if include_mutations:
        mut_ok, mut_results = run_render_mutations(mode=mode)

    return {
        "name": "verify_render_staging",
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
