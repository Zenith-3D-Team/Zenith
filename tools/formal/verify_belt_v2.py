"""Priority 1 formal & stateful verifier for Belt v2 reconciliation and identity invariants."""

from __future__ import annotations

import argparse
from dataclasses import dataclass, replace
import json
import os
import pathlib
import re
import subprocess
import sys
import time
from typing import Iterable

from tools.formal import REPO_ROOT
from tools.formal.engine import (
    Invariant,
    MutantSpec,
    MutationResult,
    VerifyResult,
    explore_bfs,
    explore_stateful,
    format_counterexample,
    format_verify_result,
    run_mutations,
)

PROVISIONAL_TAG = 1 << 49
SLOT_STEP = 32
PIECE_LEN = 64
MAX_UID_POOL = 10


@dataclass(frozen=True)
class PieceSpec:
    pid: str
    lo: int
    hi: int
    kind: str  # "regular" | "underground_hidden" | "splitter_handoff"


@dataclass(frozen=True)
class FaultConfig:
    """Toggleable model faults for historical bug repros and mutation testing."""

    drop_unread_on_whole: bool = False
    end_sink_blocks_preserve: bool = False
    sparse_r_ge_2_guard: bool = False
    leak_temp_uid: bool = False
    non_idempotent_reconcile: bool = False
    overwrite_cross_piece_uid: bool = False
    skip_rollback_restore: bool = False
    wipe_underground_span: bool = False
    skip_patch_prune: bool = False
    allow_duplicate_uid_owner: bool = False
    allow_overcapacity_carry: bool = False
    bypass_end_sink_interior_cap: bool = False


DEFAULT_PIECES: tuple[PieceSpec, ...] = (
    PieceSpec("p0", 0, 64, "regular"),
    PieceSpec("p1", 64, 128, "underground_hidden"),
    PieceSpec("p2", 128, 192, "splitter_handoff"),
)

EXTENDED_PIECES: tuple[PieceSpec, ...] = (
    PieceSpec("p0", 0, 64, "regular"),
    PieceSpec("p1", 64, 128, "underground_hidden"),
    PieceSpec("p2", 128, 192, "splitter_handoff"),
    PieceSpec("p3", 192, 256, "regular"),
)


@dataclass(frozen=True)
class BeltLineState:
    end_mode: str  # "END_OPEN" | "END_SINK"
    pieces: tuple[PieceSpec, ...]
    items: tuple[tuple[int, int], ...]  # ((uid, pos), ...) sorted by pos
    other_items: tuple[tuple[int, int], ...]  # ((uid, slot), ...) on adjacent piece
    last_read: tuple[str, tuple[tuple[int, int], ...]] | None = None
    rollback_pre: tuple[tuple[int, int], ...] | None = None
    rollback_post: tuple[tuple[int, int], ...] | None = None
    step_note: str = ""
    leaked_wire_events: tuple[str, ...] = ()
    kept_external_events: tuple[str, ...] = ()
    active_side_keys: tuple[int, ...] = (2, 4)
    sink_interior_wiped: tuple[str, ...] = ()

    def line_length(self) -> int:
        return self.pieces[-1].hi

    def piece_for_pos(self, pos: int) -> PieceSpec | None:
        for p in self.pieces:
            if p.lo <= pos < p.hi:
                return p
        return None

    def piece_by_id(self, pid: str) -> PieceSpec | None:
        for p in self.pieces:
            if p.pid == pid:
                return p
        return None

    def key(self) -> tuple:
        return (
            self.end_mode,
            tuple((p.pid, p.lo, p.hi, p.kind) for p in self.pieces),
            self.items,
            self.other_items,
            self.last_read,
            self.leaked_wire_events,
            self.kept_external_events,
            self.active_side_keys,
            self.sink_interior_wiped,
        )


def _alloc_uid(items: tuple[tuple[int, int], ...], other: tuple[tuple[int, int], ...]) -> int | None:
    used = {uid for uid, _ in items} | {uid for uid, _ in other}
    for candidate in range(1, MAX_UID_POOL + 1):
        if candidate not in used:
            return candidate
    return None


def _readable_pieces(state: BeltLineState) -> list[PieceSpec]:
    return [p for p in state.pieces if p.kind != "underground_hidden"]


def _items_in_piece(items: tuple[tuple[int, int], ...], piece: PieceSpec) -> tuple[tuple[int, int], ...]:
    return tuple((uid, pos) for uid, pos in items if piece.lo <= pos < piece.hi)


def _is_provisional(uid: int) -> bool:
    return (uid & PROVISIONAL_TAG) != 0


def _apply_advance_tick(state: BeltLineState) -> BeltLineState:
    occupied: set[int] = set()
    moved: list[tuple[int, int]] = []
    # Process downstream-first so packed items halt cleanly at END_SINK front (pos == 0).
    for uid, pos in sorted(state.items, key=lambda kv: kv[1]):
        nxt = pos - SLOT_STEP
        if nxt < 0:
            if state.end_mode == "END_OPEN":
                continue  # exits open line
            nxt = pos  # END_SINK holds front
        if nxt in occupied:
            nxt = pos
        occupied.add(nxt)
        moved.append((uid, nxt))
    moved.sort(key=lambda kv: kv[1])
    return replace(state, items=tuple(moved), last_read=None, rollback_pre=None, rollback_post=None)


def _apply_inserter_drop(state: BeltLineState, target_pos: int) -> BeltLineState | None:
    p = state.piece_for_pos(target_pos)
    if p is None or p.kind == "underground_hidden":
        return None
    if any(pos == target_pos for _, pos in state.items):
        return None
    uid = _alloc_uid(state.items, state.other_items)
    if uid is None:
        return None
    nxt_items = tuple(sorted((*state.items, (uid, target_pos)), key=lambda kv: kv[1]))
    return replace(state, items=nxt_items, last_read=None, rollback_pre=None, rollback_post=None)


def _apply_inserter_take(state: BeltLineState, target_pos: int) -> BeltLineState | None:
    p = state.piece_for_pos(target_pos)
    if p is None or p.kind == "underground_hidden":
        return None
    kept = tuple((uid, pos) for uid, pos in state.items if pos != target_pos)
    if len(kept) == len(state.items):
        return None
    return replace(state, items=kept, last_read=None, rollback_pre=None, rollback_post=None)


def _apply_reconcile_read(
    state: BeltLineState,
    piece: PieceSpec,
    read_items: tuple[tuple[int, int], ...],
    faults: FaultConfig,
    *,
    is_sparse: bool = False,
    is_duplicate: bool = False,
) -> BeltLineState:
    # Keep items outside [piece.lo, piece.hi) unless a fault violates conservation.
    preserved: list[tuple[int, int]] = []
    drop_unread = False
    if not is_sparse and faults.drop_unread_on_whole:
        drop_unread = True
    if not is_sparse and faults.end_sink_blocks_preserve and state.end_mode == "END_SINK":
        drop_unread = True
    if is_sparse and len(read_items) < 2 and faults.sparse_r_ge_2_guard:
        drop_unread = True

    for uid, pos in state.items:
        in_read_span = piece.lo <= pos < piece.hi
        if in_read_span:
            continue
        p = state.piece_for_pos(pos)
        is_ug = p is not None and p.kind == "underground_hidden"
        if is_ug and faults.wipe_underground_span:
            continue
        if drop_unread and not is_ug:
            continue
        preserved.append((uid, pos))

    # Avoid UID collision with preserved items when read_items match piece.
    preserved_uids = {uid for uid, _ in preserved}
    other_uids = {uid for uid, _ in state.other_items}
    out_items = list(preserved)
    for uid, pos in read_items:
        if uid in preserved_uids or uid in other_uids:
            continue
        out_items.append((uid, pos))

    if is_duplicate and faults.non_idempotent_reconcile and out_items:
        u0, p0 = out_items[0]
        new_pos = p0 + SLOT_STEP if p0 + SLOT_STEP < state.line_length() else max(0, p0 - SLOT_STEP)
        if not any(pos == new_pos for _, pos in out_items):
            out_items[0] = (u0, new_pos)

    out_items.sort(key=lambda kv: kv[1])
    return replace(
        state,
        items=tuple(out_items),
        last_read=(piece.pid, read_items),
        rollback_pre=None,
        rollback_post=None,
    )


def _apply_relabel_piece(
    state: BeltLineState,
    piece: PieceSpec,
    target_uids: tuple[int, ...],
    faults: FaultConfig,
) -> BeltLineState | None:
    on_piece = _items_in_piece(state.items, piece)
    if len(on_piece) != len(target_uids) or not on_piece:
        return None

    items_list = list(state.items)
    other_list = list(state.other_items)

    if faults.leak_temp_uid:
        # Simulate failing to unwind provisional temp_uid().
        idx = items_list.index(on_piece[0])
        items_list[idx] = (PROVISIONAL_TAG | (on_piece[0][0] & 0xFFFFFF), on_piece[0][1])
        return replace(state, items=tuple(items_list), last_read=None, rollback_pre=None, rollback_post=None)

    if faults.overwrite_cross_piece_uid:
        # Overwrite UID directly even if target_uid already lives on another piece.
        for q, (old_uid, pos) in enumerate(on_piece):
            idx = items_list.index((old_uid, pos))
            items_list[idx] = (target_uids[q], pos)
        return replace(state, items=tuple(items_list), last_read=None, rollback_pre=None, rollback_post=None)

    # Canonical swap-safe relabel (bijection-preserving across all pieces & other_items).
    for q in range(len(on_piece)):
        # Re-read current uid at pos
        pos_q = on_piece[q][1]
        cur_idx = next(i for i, (_, p) in enumerate(items_list) if p == pos_q)
        cur_uid = items_list[cur_idx][0]
        tgt_uid = target_uids[q]
        if cur_uid == tgt_uid:
            continue
        # Step 1: move cur_uid to provisional temp_uid
        temp = PROVISIONAL_TAG | 1
        items_list[cur_idx] = (temp, pos_q)
        # Step 2: if tgt_uid exists anywhere (same piece, other piece on line, or other_items), swap cur_uid into its slot
        displaced = False
        for i, (u, p) in enumerate(items_list):
            if u == tgt_uid:
                items_list[i] = (cur_uid, p)
                displaced = True
                break
        if not displaced:
            for i, (u, s) in enumerate(other_list):
                if u == tgt_uid:
                    other_list[i] = (cur_uid, s)
                    break
        # Step 3: resolve temp -> tgt_uid
        items_list[cur_idx] = (tgt_uid, pos_q)

    items_list.sort(key=lambda kv: kv[1])
    return replace(
        state,
        items=tuple(items_list),
        other_items=tuple(other_list),
        last_read=None,
        rollback_pre=None,
        rollback_post=None,
    )


def _apply_relabel_rollback(
    state: BeltLineState,
    piece: PieceSpec,
    faults: FaultConfig,
) -> BeltLineState | None:
    on_piece = _items_in_piece(state.items, piece)
    if not on_piece:
        return None
    pre_map = state.items
    if len(on_piece) >= 2:
        target = tuple(reversed([u for u, _ in on_piece]))
    else:
        ext_uid = state.other_items[0][0] if state.other_items else on_piece[0][0]
        if ext_uid == on_piece[0][0]:
            return None
        target = (ext_uid,)

    mid = _apply_relabel_piece(state, piece, target, FaultConfig())
    if mid is None:
        return None
    if faults.skip_rollback_restore:
        return replace(
            mid,
            last_read=None,
            rollback_pre=pre_map,
            rollback_post=mid.items,
        )
    # Undo journal suffix: restore exact pre-relabel UID map.
    return replace(
        state,
        items=pre_map,
        other_items=state.other_items,
        last_read=None,
        rollback_pre=pre_map,
        rollback_post=pre_map,
    )


def _apply_topology_split_merge(state: BeltLineState, faults: FaultConfig) -> BeltLineState:
    if len(state.pieces) == len(DEFAULT_PIECES):
        nxt_pieces = EXTENDED_PIECES
        nxt_items = state.items
    else:
        nxt_pieces = DEFAULT_PIECES
        # Collapse p3 items onto p2 tail if free, else trim items past shrunk end.
        max_hi = nxt_pieces[-1].hi
        kept = [(u, p) for u, p in state.items if p < max_hi]
        nxt_items = tuple(kept)

    if faults.wipe_underground_span:
        ug_spans = [(p.lo, p.hi) for p in nxt_pieces if p.kind == "underground_hidden"]
        nxt_items = tuple(
            (u, pos)
            for u, pos in nxt_items
            if not any(lo <= pos < hi for lo, hi in ug_spans)
        )

    return replace(
        state,
        pieces=nxt_pieces,
        items=nxt_items,
        last_read=None,
        rollback_pre=None,
        rollback_post=None,
    )


def _actions_for_state(state: BeltLineState, faults: FaultConfig) -> Iterable[tuple[str, BeltLineState, str]]:
    yield ("advance_tick", _apply_advance_tick(state), f"end={state.end_mode}")

    # Drop / take on first free / occupied readable slot to keep branching bounded.
    for p in _readable_pieces(state):
        for slot in (p.lo, p.lo + SLOT_STEP):
            dropped = _apply_inserter_drop(state, slot)
            if dropped is not None:
                yield (f"inserter_drop:{p.pid}@{slot}", dropped, f"slot={slot}")
                break
        on_p = _items_in_piece(state.items, p)
        if on_p:
            taken = _apply_inserter_take(state, on_p[0][1])
            if taken is not None:
                yield (f"inserter_take:{p.pid}@{on_p[0][1]}", taken, f"uid={on_p[0][0]}")

    # Partial read OUT_WHOLE on readable pieces.
    for p in _readable_pieces(state):
        on_p = _items_in_piece(state.items, p)
        nxt = _apply_reconcile_read(state, p, on_p, faults, is_sparse=False)
        yield (f"partial_read_out_whole:{p.pid}:[{p.lo},{p.hi})", nxt, f"n={len(on_p)} end={state.end_mode}")

    # Sparse read (|R| == 1) when piece has at least 1 item (or predicted slot).
    for p in _readable_pieces(state):
        on_p = _items_in_piece(state.items, p)
        if on_p:
            r_sparse = (on_p[0],)
            nxt = _apply_reconcile_read(state, p, r_sparse, faults, is_sparse=True)
            yield (f"sparse_read:{p.pid}:[{p.lo},{p.hi}):n=1", nxt, f"uid={on_p[0][0]} end={state.end_mode}")

    # Relabel piece (cycle/swap and cross-piece conflict).
    for p in _readable_pieces(state):
        on_p = _items_in_piece(state.items, p)
        if len(on_p) >= 2:
            tgt = tuple(reversed([u for u, _ in on_p]))
            rel = _apply_relabel_piece(state, p, tgt, faults)
            if rel is not None:
                yield (f"relabel_piece:swap:{p.pid}", rel, f"uids={tgt}")
        elif len(on_p) == 1 and state.other_items:
            tgt = (state.other_items[0][0],)
            rel = _apply_relabel_piece(state, p, tgt, faults)
            if rel is not None:
                yield (f"relabel_piece:cross_piece:{p.pid}", rel, f"swap_with={tgt[0]}")

    # Relabel rollback.
    for p in _readable_pieces(state):
        rb = _apply_relabel_rollback(state, p, faults)
        if rb is not None:
            yield (f"relabel_rollback:{p.pid}", rb, "suffix_undo")

    # Topology split/merge across Chain 46 / END_SINK.
    topo = _apply_topology_split_merge(state, faults)
    yield ("topology_split_merge", topo, f"pieces={len(topo.pieces)}")

    # Engine::patch() event-domain sanitizer & stable side_key preservation.
    if state.pieces:
        p_target = state.pieces[-1]
        leaked = (f"EVF_WIRE:EV_SINK:{p_target.pid}",) if faults.skip_patch_prune else ()
        kept_ext = ("EV_PUT_RULE:kept",)
        reordered_keys = (4,) if 4 in state.active_side_keys else state.active_side_keys
        patched = replace(
            state,
            end_mode="END_OPEN" if state.end_mode == "END_SINK" else state.end_mode,
            leaked_wire_events=leaked,
            kept_external_events=kept_ext,
            active_side_keys=reordered_keys,
            step_note="patch_prune",
        )
        yield (f"patch_prune_reorder:{p_target.pid}", patched, f"pruned={not faults.skip_patch_prune}")

    # Single-owner cross-line UID transfer (only from readable non-underground pieces).
    readable_moves = [
        (i, item)
        for i, item in enumerate(state.items)
        if (pc := state.piece_for_pos(item[1])) is not None and pc.kind != "underground_hidden"
    ]
    if readable_moves and len(state.other_items) < 2:
        move_idx, (uid_move, _pos_move) = readable_moves[0]
        next_slot = (max((s for _, s in state.other_items), default=-SLOT_STEP) + SLOT_STEP)
        if next_slot < PIECE_LEN:
            nxt_src = (
                state.items
                if faults.allow_duplicate_uid_owner
                else state.items[:move_idx] + state.items[move_idx + 1 :]
            )
            nxt_dst = tuple(sorted(state.other_items + ((uid_move, next_slot),), key=lambda x: x[1]))
            transferred = replace(
                state,
                items=nxt_src,
                other_items=nxt_dst,
                last_read=None,
                rollback_pre=None,
                rollback_post=None,
                step_note="single_owner_transfer",
            )
            yield (f"single_owner_transfer:{uid_move}", transferred, f"uid={uid_move}")

    # Duplicate read (idempotence check).
    if state.last_read is not None:
        pid, prev_r = state.last_read
        p = state.piece_by_id(pid)
        if p is not None:
            dup = _apply_reconcile_read(state, p, prev_r, faults, is_sparse=(len(prev_r) == 1), is_duplicate=True)
            yield (f"duplicate_read:{pid}:[{p.lo},{p.hi})", dup, f"n={len(prev_r)}")

    # Whole-line carry collision check (Fix A: [0, L.length) + >= SLOT_STEP // 2 guard).
    readable = _readable_pieces(state)
    if len(readable) >= 2 and state.items:
        p_src = readable[0]
        on_src = _items_in_piece(state.items, p_src)
        if on_src:
            uid_c, pos_c = on_src[0]
            # Propose carrying uid_c into a colliding neighbor slot (+12 < SLOT_STEP // 2 = 16) when possible.
            collide_np = None
            for u_other, pos_other in state.items:
                if u_other != uid_c and not (p_src.lo <= pos_other < p_src.hi):
                    cand = pos_other - (SLOT_STEP // 4)
                    if 0 <= cand < state.line_length() and not (p_src.lo <= cand < p_src.hi):
                        collide_np = cand
                        break
            if collide_np is not None:
                if faults.allow_overcapacity_carry:
                    nxt_c = tuple(sorted([(u, collide_np if u == uid_c else pos) for u, pos in state.items], key=lambda kv: kv[1]))
                else:
                    nxt_c = tuple((u, pos) for u, pos in state.items if u != uid_c)
                yield (
                    f"whole_carry_check:{p_src.pid}",
                    replace(state, items=nxt_c, last_read=None, rollback_pre=None, rollback_post=None, step_note="whole_carry"),
                    f"uid={uid_c} np={collide_np}",
                )

    # Interior END_SINK packed shift cap (Fix B: large interior shift must not wipe upstream pieces).
    if state.end_mode == "END_SINK" and len(state.items) >= 3:
        wiped = ("upstream_wiped",) if faults.bypass_end_sink_interior_cap else ()
        yield (
            "end_sink_interior_shift",
            replace(state, last_read=None, rollback_pre=None, rollback_post=None, sink_interior_wiped=wiped, step_note="sink_cap"),
            f"wiped={bool(wiped)}",
        )


def _parse_span(action: str) -> tuple[int, int] | None:
    m = re.search(r"\[(\d+),(\d+)\)", action)
    if not m:
        return None
    return int(m.group(1)), int(m.group(2))


def build_belt_invariants() -> list[Invariant]:
    def inv_reconciliation_idempotence(prev: BeltLineState | None, action: str, nxt: BeltLineState) -> bool | str:
        if prev is None or not action.startswith("duplicate_read:"):
            return True
        if prev.items != nxt.items or prev.other_items != nxt.other_items:
            return f"Duplicate read altered line state: before={prev.items}, after={nxt.items}"
        return True

    def inv_sparse_read_non_wipe(prev: BeltLineState | None, action: str, nxt: BeltLineState) -> bool | str:
        if prev is None or not action.startswith("sparse_read:"):
            return True
        span = _parse_span(action)
        if span is None:
            return True
        lo, hi = span
        prev_unread = {(u, pos) for u, pos in prev.items if not (lo <= pos < hi)}
        nxt_unread = {(u, pos) for u, pos in nxt.items if not (lo <= pos < hi)}
        if not prev_unread.issubset(nxt_unread):
            missing = sorted(prev_unread - nxt_unread)
            return f"Sparse read |R|==1 bypassed preservation and wiped unread items {missing}."
        return True

    def inv_underground_span(prev: BeltLineState | None, action: str, nxt: BeltLineState) -> bool | str:
        if prev is None or action == "advance_tick":
            return True
        ug_prev = {
            (u, pos)
            for u, pos in prev.items
            if (p := prev.piece_for_pos(pos)) is not None and p.kind == "underground_hidden"
        }
        ug_nxt = {
            (u, pos)
            for u, pos in nxt.items
            if (p := nxt.piece_for_pos(pos)) is not None and p.kind == "underground_hidden"
        }
        if not ug_prev.issubset(ug_nxt):
            lost = sorted(ug_prev - ug_nxt)
            return f"Items inside underground hidden span were lost on '{action}': {lost}"
        return True

    def inv_unread_piece_occupancy(prev: BeltLineState | None, action: str, nxt: BeltLineState) -> bool | str:
        if prev is None or not action.startswith("partial_read_out_whole:"):
            return True
        span = _parse_span(action)
        if span is None:
            return True
        lo, hi = span
        prev_unread = {
            (u, pos)
            for u, pos in prev.items
            if not (lo <= pos < hi)
            and ((p := prev.piece_for_pos(pos)) is None or p.kind != "underground_hidden")
        }
        nxt_unread = {
            (u, pos)
            for u, pos in nxt.items
            if not (lo <= pos < hi)
            and ((p := nxt.piece_for_pos(pos)) is None or p.kind != "underground_hidden")
        }
        if not prev_unread.issubset(nxt_unread):
            missing = sorted(prev_unread - nxt_unread)
            return (
                f"Read over [{lo},{hi}) wiped unread downstream/upstream occupancy {missing} "
                f"on {nxt.end_mode} line."
            )
        return True

    def inv_cross_piece_identity(prev: BeltLineState | None, action: str, nxt: BeltLineState) -> bool | str:
        if prev is None or not action.startswith("relabel_piece:"):
            return True
        prev_set = {u for u, _ in prev.items} | {u for u, _ in prev.other_items}
        nxt_set = {u for u, _ in nxt.items} | {u for u, _ in nxt.other_items}
        if prev_set != nxt_set:
            return f"Relabel broke cross-piece UID bijection: before={sorted(prev_set)}, after={sorted(nxt_set)}"
        return True

    def inv_relabel_rollback(_prev: BeltLineState | None, action: str, nxt: BeltLineState) -> bool | str:
        if not action.startswith("relabel_rollback:"):
            return True
        if nxt.rollback_pre != nxt.rollback_post or nxt.items != nxt.rollback_pre:
            return f"Relabel rollback failed to restore exact UID map: pre={nxt.rollback_pre}, post={nxt.items}"
        return True

    def inv_uid_uniqueness_and_ownership(_prev: BeltLineState | None, _action: str, nxt: BeltLineState) -> bool | str:
        all_uids = [u for u, _ in nxt.items] + [u for u, _ in nxt.other_items]
        for u in all_uids:
            if _is_provisional(u):
                return f"Provisional temp_uid ({hex(u)}) leaked onto live item after step."
        if len(all_uids) != len(set(all_uids)):
            return f"Duplicate item UID detected across pieces: {all_uids}"
        return True

    def inv_patch_event_domain_safety(prev: BeltLineState | None, action: str, nxt: BeltLineState) -> bool | str:
        if prev is None or not action.startswith("patch_prune_reorder:"):
            return True
        if nxt.leaked_wire_events:
            return f"Post-patch stale EVF_WIRE events survived sanitizer: {nxt.leaked_wire_events}"
        if "EV_PUT_RULE:kept" not in nxt.kept_external_events:
            return f"Post-patch sanitizer dropped valid external event: {nxt.kept_external_events}"
        if 4 in prev.active_side_keys and 4 not in nxt.active_side_keys:
            return f"Post-patch splitter reorder dropped stable side_key 4: {nxt.active_side_keys}"
        return True

    def inv_no_overcapacity_carry(_prev: BeltLineState | None, _action: str, nxt: BeltLineState) -> bool | str:
        ll = nxt.line_length()
        for uid, pos in nxt.items:
            if pos < 0 or pos >= ll:
                return f"Item {uid} carried out of bounds: pos={pos}, len={ll}"
        sorted_pos = sorted(pos for _, pos in nxt.items)
        for i in range(len(sorted_pos) - 1):
            if sorted_pos[i + 1] - sorted_pos[i] < SLOT_STEP // 2:
                return f"Overcapacity carry collision: pos={sorted_pos[i]} and {sorted_pos[i + 1]} (< {SLOT_STEP // 2})"
        for p in nxt.pieces:
            cap = (p.hi - p.lo) // SLOT_STEP + 1
            cnt = sum(1 for _, pos in nxt.items if p.lo <= pos < p.hi)
            if cnt > cap:
                return f"Piece {p.pid} exceeded capacity {cap}: count={cnt}"
        return True

    def inv_end_sink_interior_shift_cap(_prev: BeltLineState | None, action: str, nxt: BeltLineState) -> bool | str:
        if action != "end_sink_interior_shift":
            return True
        if nxt.sink_interior_wiped:
            return f"Interior END_SINK packed shift bypassed cap and wiped upstream: {nxt.sink_interior_wiped}"
        return True

    return [
        Invariant(
            "reconciliation_idempotence",
            inv_reconciliation_idempotence,
            "Applying an identical observation twice must yield an identical state.",
        ),
        Invariant(
            "sparse_read_non_wipe",
            inv_sparse_read_non_wipe,
            "Sparse reads (|R| == 1) must not bypass unread preservation.",
        ),
        Invariant(
            "underground_span_conservation",
            inv_underground_span,
            "Underground hidden-span items must remain conserved across reads and topology updates.",
        ),
        Invariant(
            "unread_piece_occupancy_conservation",
            inv_unread_piece_occupancy,
            "Partial piece reconciliation must conserve items on unread pieces.",
        ),
        Invariant(
            "cross_piece_identity_safety",
            inv_cross_piece_identity,
            "Cross-piece relabels must preserve global UID bijection via swap.",
        ),
        Invariant(
            "relabel_rollback_consistency",
            inv_relabel_rollback,
            "Suffix undo of a partial relabel must restore exact pre-relabel UIDs.",
        ),
        Invariant(
            "uid_uniqueness_and_ownership",
            inv_uid_uniqueness_and_ownership,
            "All live UIDs must be unique with zero leaked provisional temp_uid placeholders.",
        ),
        Invariant(
            "patch_event_domain_safety",
            inv_patch_event_domain_safety,
            "Engine::patch() must prune stale EVF_WIRE events while keeping external events and stable side_keys.",
        ),
        Invariant(
            "no_overcapacity_carry",
            inv_no_overcapacity_carry,
            "OUT_WHOLE carries must stay in [0, L.length), >= SLOT_STEP/2 apart, and within per-piece capacity.",
        ),
        Invariant(
            "end_sink_interior_shift_cap",
            inv_end_sink_interior_shift_cap,
            "Interior END_SINK packed shifts must cap shift instead of wiping upstream pieces.",
        ),
    ]


def _initial_states() -> list[BeltLineState]:
    return [
        BeltLineState(
            end_mode="END_OPEN",
            pieces=DEFAULT_PIECES,
            items=((1, 0), (2, 64), (3, 128)),
            other_items=((9, 0),),
        ),
        BeltLineState(
            end_mode="END_SINK",
            pieces=DEFAULT_PIECES,
            items=((4, 0), (5, 96), (6, 160)),
            other_items=((8, 0),),
        ),
    ]


def verify_abstract_bfs(
    faults: FaultConfig | None = None,
    *,
    max_states: int = 1200,
    max_depth: int = 6,
    name: str = "belt_v2_bfs",
) -> VerifyResult:
    cfg = faults or FaultConfig()
    invariants = build_belt_invariants()
    return explore_bfs(
        _initial_states,
        lambda s: _actions_for_state(s, cfg),
        invariants,
        max_states=max_states,
        max_depth=max_depth,
        name=name,
        layer="ABSTRACT_MODEL",
        key_fn=lambda s: s.key(),
    )


def verify_abstract_stateful(
    faults: FaultConfig | None = None,
    *,
    seed: int = 42,
    episodes: int = 30,
    steps: int = 25,
    name: str = "belt_v2_stateful",
) -> VerifyResult:
    cfg = faults or FaultConfig()
    invariants = build_belt_invariants()
    seeds = _initial_states()

    def init_fn(rng) -> BeltLineState:
        return seeds[rng.randrange(len(seeds))]

    def action_gen(state: BeltLineState, rng):
        candidates = list(_actions_for_state(state, cfg))
        if not candidates:
            return None
        return candidates[rng.randrange(len(candidates))]

    def step_fn(state: BeltLineState, label: str):
        for act_label, nxt, detail in _actions_for_state(state, cfg):
            if act_label == label:
                return nxt, detail
        return None

    return explore_stateful(
        init_fn,
        action_gen,
        invariants,
        seed=seed,
        episodes=episodes,
        steps=steps,
        name=name,
        layer="ABSTRACT_MODEL",
        key_fn=lambda s: s.key(),
        step_fn=step_fn,
    )


def reproduce_historical_bugs() -> list[VerifyResult]:
    """Deterministically reproduce exact historical Belt v2 failures from FAILED-APPROACHES.md."""
    invariants = build_belt_invariants()
    cases = [
        (
            "hist_end_sink_whole_wipe",
            lambda: [
                BeltLineState(
                    end_mode="END_SINK",
                    pieces=DEFAULT_PIECES,
                    items=((4, 0), (5, 32), (6, 128)),
                    other_items=((8, 0),),
                )
            ],
            FaultConfig(end_sink_blocks_preserve=True),
            "Historical Chain 46 / END_SINK OUT_WHOLE wipe (L.end != END_SINK excluded sink preservation).",
        ),
        (
            "hist_line_1452_sparse_bypass",
            lambda: [
                BeltLineState(
                    end_mode="END_SINK",
                    pieces=DEFAULT_PIECES,
                    items=((1, 32), (2, 128), (3, 160)),
                    other_items=((9, 0),),
                )
            ],
            FaultConfig(sparse_r_ge_2_guard=True),
            "Historical line 1452 tick 23035856 sparse read |R|==1 bypassing R.size() >= 2 guard.",
        ),
        (
            "hist_temp_uid_leak_or_collision",
            lambda: [
                BeltLineState(
                    end_mode="END_OPEN",
                    pieces=DEFAULT_PIECES,
                    items=((1, 0), (2, 128)),
                    other_items=((9, 0),),
                )
            ],
            FaultConfig(leak_temp_uid=True),
            "Historical relabel temp_uid() leak / cross-piece UID collision without BUS_TEMP_BACK unwind.",
        ),
    ]
    out: list[VerifyResult] = []
    for name, init_fn, fcfg, note in cases:
        res = explore_bfs(
            init_fn,
            lambda s, _c=fcfg: _actions_for_state(s, _c),
            invariants,
            max_states=200,
            max_depth=4,
            name=name,
            layer="ABSTRACT_MODEL",
            key_fn=lambda s: s.key(),
        )
        res.notes.append(note)
        out.append(res)
    return out


def temp_uid_sites(text: str) -> tuple[list[int], list[int], list[int]]:
    """Line numbers of the mentions of temp_uid() in C++ text: (sites, relabels, declarations).

    The cap guards new items made under a provisional id, so two kinds are counted apart: a pure declaration, and a
    call that is the last argument of JunctionCalls::relabel(...), which names an item that already exists. Everything
    else (the definition and mentions in comments too) is a site.
    """
    skip: dict[int, str] = {}
    for m in re.finditer(r"\buint64_t\s+(temp_uid)\s*\(\s*(?:void\s*)?\)\s*;", text):
        skip[m.start(1)] = "declaration"
    for m in re.finditer(r"\bJunctionCalls::relabel\s*\(", text):
        depth, i, last = 1, m.end(), m.end()
        while i < len(text) and depth:
            c = text[i]
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
            elif c == "," and depth == 1:
                last = i + 1
            i += 1
        arg = re.fullmatch(r"\s*(temp_uid)\s*\(\s*\)\s*", text[last:i - 1])
        if depth == 0 and arg:
            skip[last + arg.start(1)] = "relabel"
    out: dict[str, list[int]] = {"site": [], "relabel": [], "declaration": []}
    for m in re.finditer(r"\btemp_uid\s*\(", text):
        out[skip.get(m.start(), "site")].append(text.count("\n", 0, m.start()) + 1)
    return out["site"], out["relabel"], out["declaration"]


TEMP_UID_CAP = 8  # the definition and 7 places that make an item under a provisional id


def probe_production_code() -> VerifyResult:
    """Read-only structural source inspection of lines_v2_wire.cpp and lines_v2.cpp.

    Searches for expected C++ anchors only; does NOT execute C++ code or establish
    behavioral equivalence with the abstract model.
    """
    wire_path = REPO_ROOT / "client" / "native" / "belt_sim" / "src" / "lines_v2_wire.cpp"
    eng_path = REPO_ROOT / "client" / "native" / "belt_sim" / "src" / "lines_v2.cpp"
    if not wire_path.exists() or not eng_path.exists():
        return VerifyResult(
            name="belt_v2_lines_v2_wire_structural",
            layer="STRUCTURAL_SOURCE_CHECK",
            status="FAIL",
            explored_states=0,
            explored_edges=0,
            depth_reached=0,
            notes=[f"Missing file: {wire_path if not wire_path.exists() else eng_path}"],
            check_kind="structural_source_inspection",
            proves_behavioral_equivalence=False,
            source_lines_scanned=0,
        )

    wire_text = wire_path.read_text(encoding="utf-8", errors="replace")
    wire_lines = wire_text.splitlines()
    eng_lines = eng_path.read_text(encoding="utf-8", errors="replace").splitlines()
    wire_patterns = {
        "temp_uid_def": re.compile(r"\buint64_t\s+temp_uid\s*\("),
        "temp_uid_call": re.compile(r"\btemp_uid\s*\("),
        "relabel_piece": re.compile(r"\bint\s+relabel_piece\s*\("),
        "bus_relabel_swap": re.compile(r"BUS_RELABEL_SWAP"),
        "bus_temp_back": re.compile(r"BUS_TEMP_BACK"),
        "end_sink_whole_guard": re.compile(r"whole_preserve.*END_SINK|END_SINK.*whole_preserve"),
        "end_sink_packed_guard": re.compile(r"sink_shift_cap|sink_interior_overflow|L\.end\s*!=\s*END_SINK"),
        "whole_carry_guard": re.compile(r"\bwhole_carry_guard\b"),
        "sink_shift_cap": re.compile(r"\bsink_shift_cap\b"),
        "sink_mid_free": re.compile(r"\bsink_mid_free\b"),
        "row_flow_bp": re.compile(r"\brow_flow_bp\b"),
        "cross_piece_ask": re.compile(r"\bcross_piece_ask\b"),
        "rw_coalesce": re.compile(r"\brw_coalesce\b"),
        "pc_escalate": re.compile(r"\bpc_escalate\b"),
        "packed_pairs_3": re.compile(r"packed_pairs\s*>=\s*3"),
        "size_ge_2_guard": re.compile(r"E\.size\(\)\s*<\s*2|R\.size\(\)\s*>=\s*2|nb\s*>=\s*2"),
        "obs_check_ex": re.compile(r"\bOBS_CHECK_EX\b"),
        "pf_check_matches": re.compile(r"\bpf_check_matches\s*\("),
        "can_return": re.compile(r"\bcan_return\s*\("),
        "side_output_backed": re.compile(r"\bside_output_backed\s*\("),
    }
    eng_patterns = {
        "evf_wire": re.compile(r"\bEVF_WIRE\b"),
        "patch_prune": re.compile(r"\bpatch_prune\b"),
        "side_idx_key": re.compile(r"\bside_idx_\b"),
        "snap_pieces": re.compile(r"\bsnap_pieces\b"),
        "hold_mismatch": re.compile(r"\bheld_at_split\b|\bhold_mismatch\b"),
        "packed_front": re.compile(r"\bpacked_front\b"),
        "strict_owner": re.compile(r"\bstrict_owner\b"),
    }
    hits: dict[str, list[str]] = {k: [] for k in (*wire_patterns, *eng_patterns)}
    for idx, text in enumerate(wire_lines, start=1):
        for key, pat in wire_patterns.items():
            if pat.search(text):
                hits[key].append(f"lines_v2_wire.cpp:{idx}: {text.strip()}")
    for idx, text in enumerate(eng_lines, start=1):
        for key, pat in eng_patterns.items():
            if pat.search(text):
                hits[key].append(f"lines_v2.cpp:{idx}: {text.strip()}")

    notes: list[str] = []
    for key in (
        "temp_uid_def", "relabel_piece", "bus_relabel_swap", "bus_temp_back",
        "obs_check_ex", "pf_check_matches", "can_return", "side_output_backed",
        "evf_wire", "patch_prune", "side_idx_key", "hold_mismatch", "packed_front", "strict_owner",
    ):
        if hits[key]:
            notes.append(f"[{key}] {hits[key][0]} (+{len(hits[key]) - 1} more)" if len(hits[key]) > 1 else f"[{key}] {hits[key][0]}")
    sites, relabels, declarations = temp_uid_sites(wire_text)
    notes.append(f"[temp_uid_calls] sites={len(sites)} (cap {TEMP_UID_CAP}); apart: "
                 f"{len(relabels)} relabels of items that exist, {len(declarations)} declarations")
    notes.append(f"[end_sink_exclusion_guards] total={len(hits['end_sink_packed_guard'])} sites (interior-only END_SINK cap with sink_interior_overflow guard)")
    notes.append(f"[multi_item_thresholds] total={len(hits['size_ge_2_guard'])} sites")

    required = (
        "temp_uid_def", "relabel_piece", "bus_relabel_swap", "bus_temp_back",
        "whole_carry_guard", "sink_shift_cap", "sink_mid_free", "row_flow_bp", "cross_piece_ask", "pc_escalate",
        "obs_check_ex", "pf_check_matches", "can_return", "evf_wire", "patch_prune", "side_idx_key", "strict_owner",
    )
    missing = [r for r in required if not hits[r]]
    temp_uid_ok = len(sites) <= TEMP_UID_CAP
    status = "FAIL" if (missing or not temp_uid_ok) else "PASS"
    if missing:
        notes.append(f"Missing expected C++ anchors: {missing}")
    if not temp_uid_ok:
        notes.append(f"temp_uid() site count grew above cap: {len(sites)} > {TEMP_UID_CAP} (lines {sites})")

    notes.append("Structural source anchor check only; executable verification runs in PRODUCTION_DIFFERENTIAL.")
    return VerifyResult(
        name="belt_v2_lines_v2_wire_structural",
        layer="STRUCTURAL_SOURCE_CHECK",
        status=status,
        explored_states=0,
        explored_edges=sum(len(v) for v in hits.values()),
        depth_reached=0,
        notes=notes,
        check_kind="structural_source_inspection",
        proves_behavioral_equivalence=False,
        source_lines_scanned=len(wire_lines) + len(eng_lines),
    )


def _main_checkout_root() -> pathlib.Path:
    try:
        common = subprocess.check_output(
            ["git", "rev-parse", "--git-common-dir"],
            cwd=str(REPO_ROOT),
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        if common:
            p = pathlib.Path(common)
            if not p.is_absolute():
                p = (REPO_ROOT / p).resolve()
            if p.name == ".git":
                return p.parent
    except (OSError, subprocess.SubprocessError):
        pass
    return REPO_ROOT


def _find_godot_bin() -> str | None:
    """Godot 4.8 as tools/check.py finds it ($GODOT, else our 4.8 build, else a 4.8 elsewhere)."""
    tools_dir = str(REPO_ROOT / "tools")
    if tools_dir not in sys.path:
        sys.path.insert(0, tools_dir)
    import check  # noqa: E402
    return check.godot_path()


def _run_cpp_diff_probe(godot_bin: str, tag: str, extra_args: list[str]) -> tuple[dict | None, str]:
    log_dir = (_main_checkout_root() / "art-src" / "check-logs" / "formal").resolve()
    log_dir.mkdir(parents=True, exist_ok=True)
    log_file = log_dir / f"{tag}.godot.log"
    cmd = [
        godot_bin,
        "--headless",
        "--audio-driver",
        "Dummy",
        "--log-file",
        str(log_file),
        "--path",
        str(REPO_ROOT / "client"),
        "--script",
        "res://tests/belt_lines_patch_test.gd",
        "--",
        "--diff-probe",
        *extra_args,
    ]
    proc = subprocess.run(cmd, cwd=str(REPO_ROOT), capture_output=True, text=True, timeout=60)
    combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
    for line in combined.splitlines():
        if line.startswith("DIFF_PROBE_JSON:"):
            return json.loads(line[len("DIFF_PROBE_JSON:"):]), combined
    return None, combined


def _eval_cpp_diff_against_oracle(payload: dict) -> list[str]:
    errs: list[str] = []
    pd = payload.get("patch_domain", {})
    if int(pd.get("rc", -1)) != 0:
        errs.append(f"patch rc={pd.get('rc')} != 0")
    if int(pd.get("events_pruned", 0)) <= 0:
        errs.append(f"patch events_pruned={pd.get('events_pruned')} <= 0 (stale EVF_WIRE survived)")
    if pd.get("has_51002", True):
        errs.append("stale wire UID 51002 appeared after patch")
    if not pd.get("has_55001", False):
        errs.append("fresh patched UID 55001 lost after post-patch replay")
    if not pd.get("has_77001", False):
        errs.append("external EV_PUT 77001 dropped by patch")
    if int(pd.get("pos_77002", -1)) != 80:
        errs.append(f"external EV_STOP moved 77002 to {pd.get('pos_77002')} != 80")
    if not pd.get("ledger_ok", False) or not pd.get("blocks_ok", False) or int(pd.get("dup_invariants", -1)) != 0:
        errs.append(f"patch domain integrity failed: {pd}")

    sr = payload.get("side_reorder", {})
    if int(sr.get("si20_before", -1)) != 1 or int(sr.get("si20_after", -1)) != 0 or not sr.get("side_bits_ok", False):
        errs.append(f"side_reorder failed EV_SIDE_BITS stable side_key check: {sr}")
    if not sr.get("ledger_ok", False) or not sr.get("blocks_ok", False):
        errs.append(f"side_reorder integrity failed: {sr}")

    so = payload.get("single_owner", {})
    if int(so.get("copies_before", -1)) != 1 or int(so.get("copies_after", -1)) != 1:
        errs.append(f"single_owner duplicate live copies detected: {so}")
    if int(so.get("line_after", -2)) != int(so.get("line20", -1)) or int(so.get("dup_invariants", -1)) != 0:
        errs.append(f"single_owner transfer mismatch: {so}")
    if not so.get("ledger_ok", False) or not so.get("blocks_ok", False):
        errs.append(f"single_owner integrity failed: {so}")
    return errs


def verify_production_differential(include_mutations: bool = False) -> tuple[VerifyResult, list[MutationResult]]:
    """Execute compiled C++ BeltLinesNative differential probe against Python reference oracle."""
    t0 = time.monotonic()
    godot_bin = _find_godot_bin()
    if not godot_bin:
        return (
            VerifyResult(
                name="belt_v2_production_differential",
                layer="PRODUCTION_DIFFERENTIAL",
                status="BLOCKED",
                explored_states=0,
                explored_edges=0,
                depth_reached=0,
                notes=["Godot 4.8 not found ($GODOT, or our build in art-src/godot-build/out/4.8-clang/)."],
                check_kind="executable_differential_test",
                proves_behavioral_equivalence=False,
                source_lines_scanned=0,
            ),
            [],
        )

    payload, raw_out = _run_cpp_diff_probe(godot_bin, "belt_v2_diff_probe", [])
    if payload is None:
        return (
            VerifyResult(
                name="belt_v2_production_differential",
                layer="PRODUCTION_DIFFERENTIAL",
                status="FAIL",
                explored_states=0,
                explored_edges=0,
                depth_reached=0,
                elapsed_s=round(time.monotonic() - t0, 4),
                notes=[f"C++ differential probe produced no DIFF_PROBE_JSON: {raw_out[:300]}"],
                check_kind="executable_differential_test",
                proves_behavioral_equivalence=False,
                source_lines_scanned=0,
            ),
            [],
        )

    errs = _eval_cpp_diff_against_oracle(payload)
    notes = [
        f"patch_domain={payload.get('patch_domain')}",
        f"side_reorder={payload.get('side_reorder')}",
        f"single_owner={payload.get('single_owner')}",
    ]
    if errs:
        notes.extend(errs)
    res = VerifyResult(
        name="belt_v2_production_differential",
        layer="PRODUCTION_DIFFERENTIAL",
        status="FAIL" if errs else "PASS",
        explored_states=3,
        explored_edges=3,
        depth_reached=1,
        elapsed_s=round(time.monotonic() - t0, 4),
        notes=notes,
        check_kind="executable_differential_test",
        proves_behavioral_equivalence=not bool(errs),
        source_lines_scanned=0,
    )

    mut_results: list[MutationResult] = []
    if include_mutations:
        m_payload, _ = _run_cpp_diff_probe(godot_bin, "belt_v2_diff_probe_mut", ["--mutate-no-patch-prune"])
        if m_payload is None:
            mut_results.append(
                MutationResult(
                    "belt_v2",
                    "mut_cpp_patch_prune_disabled",
                    "patch_event_domain_safety",
                    "MUTATION_ESCAPED",
                    None,
                    "C++ mutant probe failed to emit JSON",
                )
            )
        else:
            m_errs = _eval_cpp_diff_against_oracle(m_payload)
            if m_errs:
                mut_results.append(
                    MutationResult(
                        "belt_v2",
                        "mut_cpp_patch_prune_disabled",
                        "patch_event_domain_safety",
                        "MUTATION_CAUGHT",
                        "patch_event_domain_safety",
                        "; ".join(m_errs),
                    )
                )
            else:
                mut_results.append(
                    MutationResult(
                        "belt_v2",
                        "mut_cpp_patch_prune_disabled",
                        "patch_event_domain_safety",
                        "MUTATION_ESCAPED",
                        None,
                        "Disabling patch_prune did not diverge from Python oracle",
                    )
                )
    return res, mut_results


def production_differential_status() -> VerifyResult:
    """Report availability of executable C++ differential testing in pure-Python formal runs."""
    return VerifyResult(
        name="belt_v2_production_differential",
        layer="PRODUCTION_DIFFERENTIAL",
        status="NOT RUN",
        explored_states=0,
        explored_edges=0,
        depth_reached=0,
        notes=[
            "Executable C++ differential test is skipped when run_differential=False (e.g. registry --mode quick); "
            "run python tools/formal/verify_belt_v2.py --mutate for live BeltLinesNative differential checks."
        ],
        check_kind="executable_differential_test",
        proves_behavioral_equivalence=False,
        source_lines_scanned=0,
    )


def run_belt_mutations(mode: str = "quick") -> tuple[bool, list[MutationResult]]:
    max_states = 400 if mode == "quick" else 1200
    max_depth = 5 if mode == "quick" else 7

    def base_runner() -> VerifyResult:
        return verify_abstract_bfs(FaultConfig(), max_states=max_states, max_depth=max_depth, name="belt_v2_base")

    mutants = [
        MutantSpec(
            "mut_drop_unread_guard",
            "unread_piece_occupancy_conservation",
            "Wipe unread pieces outside [lo, hi) during OUT_WHOLE.",
            lambda: verify_abstract_bfs(FaultConfig(drop_unread_on_whole=True), max_states=max_states, max_depth=max_depth, name="mut_drop_unread"),
        ),
        MutantSpec(
            "mut_leak_temp_uid",
            "uid_uniqueness_and_ownership",
            "Leave provisional temp_uid() on piece after relabel.",
            lambda: verify_abstract_bfs(FaultConfig(leak_temp_uid=True), max_states=max_states, max_depth=max_depth, name="mut_leak_temp"),
        ),
        MutantSpec(
            "mut_non_idempotent_reconcile",
            "reconciliation_idempotence",
            "Mutate item position when applying identical duplicate_read.",
            lambda: verify_abstract_bfs(FaultConfig(non_idempotent_reconcile=True), max_states=max_states, max_depth=max_depth, name="mut_non_idemp"),
        ),
        MutantSpec(
            "mut_sparse_read_r_ge_2_bypass",
            "sparse_read_non_wipe",
            "Apply R.size() >= 2 guard so |R| == 1 drops unread items.",
            lambda: verify_abstract_bfs(FaultConfig(sparse_r_ge_2_guard=True), max_states=max_states, max_depth=max_depth, name="mut_sparse_bypass"),
        ),
        MutantSpec(
            "mut_overwrite_cross_piece_uid",
            "cross_piece_identity_safety",
            "Overwrite cross-piece UID without swapping.",
            lambda: verify_abstract_bfs(FaultConfig(overwrite_cross_piece_uid=True), max_states=max_states, max_depth=max_depth, name="mut_cross_overwrite"),
        ),
        MutantSpec(
            "mut_skip_rollback_restore",
            "relabel_rollback_consistency",
            "Skip suffix undo restoration in relabel_rollback.",
            lambda: verify_abstract_bfs(FaultConfig(skip_rollback_restore=True), max_states=max_states, max_depth=max_depth, name="mut_skip_rollback"),
        ),
        MutantSpec(
            "mut_wipe_underground_span",
            "underground_span_conservation",
            "Drop items inside underground hidden span on read/topology change.",
            lambda: verify_abstract_bfs(FaultConfig(wipe_underground_span=True), max_states=max_states, max_depth=max_depth, name="mut_wipe_ug"),
        ),
        MutantSpec(
            "mut_skip_patch_prune",
            "patch_event_domain_safety",
            "Leave stale pre-patch EVF_WIRE EV_SINK event active after Engine::patch().",
            lambda: verify_abstract_bfs(FaultConfig(skip_patch_prune=True), max_states=max_states, max_depth=max_depth, name="mut_skip_patch_prune"),
        ),
        MutantSpec(
            "mut_allow_duplicate_uid_owner",
            "uid_uniqueness_and_ownership",
            "Insert UID onto target line without erasing previous live owner.",
            lambda: verify_abstract_bfs(FaultConfig(allow_duplicate_uid_owner=True), max_states=max_states, max_depth=max_depth, name="mut_dup_owner"),
        ),
        MutantSpec(
            "mut_allow_overcapacity_carry",
            "no_overcapacity_carry",
            "Bypass keep_move collision guard on OUT_WHOLE off-piece carry.",
            lambda: verify_abstract_bfs(FaultConfig(allow_overcapacity_carry=True), max_states=max_states, max_depth=max_depth, name="mut_overcap_carry"),
        ),
        MutantSpec(
            "mut_bypass_end_sink_interior_cap",
            "end_sink_interior_shift_cap",
            "Bypass interior END_SINK shift cap and wipe upstream pieces.",
            lambda: verify_abstract_bfs(FaultConfig(bypass_end_sink_interior_cap=True), max_states=max_states, max_depth=max_depth, name="mut_sink_int_cap"),
        ),
    ]
    return run_mutations("belt_v2", base_runner, mutants)


def run_all(
    mode: str = "quick",
    include_mutations: bool = False,
    bounds: dict | None = None,
    run_differential: bool = False,
) -> dict:
    b = bounds or {}
    max_states = int(b.get("max_states", 1200 if mode == "quick" else 6000))
    max_depth = int(b.get("max_depth", 6 if mode == "quick" else 10))
    episodes = int(b.get("episodes", 25 if mode == "quick" else 60))
    steps = int(b.get("steps", 20 if mode == "quick" else 40))

    bfs_res = verify_abstract_bfs(max_states=max_states, max_depth=max_depth)
    stateful_res = verify_abstract_stateful(episodes=episodes, steps=steps)
    hist_res = reproduce_historical_bugs()
    probe_res = probe_production_code()
    diff_muts: list[MutationResult] = []
    if run_differential:
        diff_res, diff_muts = verify_production_differential(include_mutations=include_mutations)
    else:
        diff_res = production_differential_status()

    mut_ok = True
    mut_results: list[MutationResult] = []
    if include_mutations:
        mut_ok, mut_results = run_belt_mutations(mode=mode)
        mut_results.extend(diff_muts)
        if any(m.status != "MUTATION_CAUGHT" for m in diff_muts):
            mut_ok = False

    all_hist_reproduced = all(r.status == "FAIL" and len(r.violations) > 0 for r in hist_res)
    diff_ok = (diff_res.status == "PASS") if run_differential else True
    overall_ok = (
        bfs_res.status == "PASS"
        and stateful_res.status == "PASS"
        and probe_res.status == "PASS"
        and diff_ok
        and all_hist_reproduced
        and mut_ok
    )
    return {
        "name": "verify_belt_v2",
        "ok": overall_ok,
        "abstract_results": [bfs_res, stateful_res],
        "structural_checks": [probe_res],
        "production_differential": [diff_res],
        "production_probes": [probe_res, diff_res],
        "historical_reproductions": hist_res,
        "mutations": mut_results,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Verify Belt v2 reconciliation, patch domain, and UID invariants.")
    parser.add_argument("--mode", choices=("quick", "full"), default="quick")
    parser.add_argument("--mutate", action="store_true", help="Run abstract and C++ differential mutations.")
    parser.add_argument("--no-differential", action="store_true", help="Skip executable C++ differential run.")
    args, _unknown = parser.parse_known_args()
    run_muts = True if args.mutate or len(sys.argv) == 1 else False
    report = run_all(mode=args.mode, include_mutations=run_muts, run_differential=not args.no_differential)
    for r in report["abstract_results"]:
        print(format_verify_result(r))
    for r in report["production_probes"]:
        print(format_verify_result(r))
    for r in report["historical_reproductions"]:
        print(f"VERIFICATION_LAYER: {r.layer} [HISTORICAL_REPRO] {r.name}: {r.status}")
        for v in r.violations:
            print(format_counterexample(v))
    for m in report["mutations"]:
        print(f"[{m.status}] {m.mutant_name} -> {m.target_invariant}: {m.detail}")
    raise SystemExit(0 if report["ok"] else 1)
