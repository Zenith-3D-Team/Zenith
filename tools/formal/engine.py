"""Reusable pure-Python bounded BFS, stateful property, and mutation verification engine."""

from __future__ import annotations

from collections import deque
from dataclasses import asdict, dataclass, field
import random
import time
from typing import Any, Callable, Iterable, Sequence


@dataclass(frozen=True)
class Transition:
    """Single step in a counterexample or exploration trace."""

    step: int
    action: str
    prev_key: Any
    next_key: Any
    detail: str = ""


@dataclass
class Invariant:
    """Named safety or relational invariant evaluated on states and transitions."""

    name: str
    check: Callable[[Any, str, Any], bool | str | None]
    harm: str = ""


@dataclass
class Violation:
    """Minimal or first observed counterexample for an invariant failure."""

    invariant: str
    step: int
    summary: str
    trace: list[Transition] = field(default_factory=list)
    state_repr: str = ""


@dataclass
class VerifyResult:
    """Structured result emitted by BFS, stateful, structural, or differential verification."""

    name: str
    layer: str
    status: str  # "PASS" | "FAIL" | "NOT RUN" | "BLOCKED"
    explored_states: int
    explored_edges: int
    depth_reached: int
    violations: list[Violation] = field(default_factory=list)
    elapsed_s: float = 0.0
    notes: list[str] = field(default_factory=list)
    check_kind: str = "state_exploration"
    proves_behavioral_equivalence: bool | None = None
    source_lines_scanned: int = 0

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass
class MutantSpec:
    """Intentional mutant specification targeting one formal invariant."""

    name: str
    target_invariant: str
    description: str
    runner: Callable[[], VerifyResult]


@dataclass
class MutationResult:
    """Result of running a single mutant against its specification."""

    spec_name: str
    mutant_name: str
    target_invariant: str
    status: str  # "MUTATION_CAUGHT" | "MUTATION_ESCAPED"
    caught_by: str | None
    detail: str

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


def _canonical_key(state: Any, key_fn: Callable[[Any], Any] | None) -> Any:
    if key_fn is not None:
        return key_fn(state)
    if hasattr(state, "key") and callable(state.key):
        return state.key()
    return state


def _unpack_transition(item: tuple[Any, ...]) -> tuple[str, Any, str]:
    if len(item) == 2:
        action, next_state = item
        return str(action), next_state, ""
    if len(item) == 3:
        action, next_state, detail = item
        return str(action), next_state, str(detail)
    raise ValueError(f"Action generator must yield 2- or 3-tuples, got {len(item)}")


def _evaluate_invariants(
    invariants: Sequence[Invariant],
    prev_state: Any,
    action: str,
    next_state: Any,
) -> list[tuple[Invariant, str]]:
    failures: list[tuple[Invariant, str]] = []
    for inv in invariants:
        res = inv.check(prev_state, action, next_state)
        if res is True or res is None or res == "":
            continue
        reason = inv.harm if res is False else str(res)
        failures.append((inv, reason))
    return failures


def format_counterexample(violation: Violation) -> str:
    """Format a Violation as numbered steps, violated invariant, and plain-English harm."""
    lines = [f"Violated invariant: {violation.invariant} (at step {violation.step})"]
    if violation.trace:
        lines.append("Steps:")
        for tr in violation.trace:
            suffix = f" -- {tr.detail}" if tr.detail else ""
            lines.append(f"  {tr.step}. {tr.action}{suffix}")
    else:
        lines.append("Steps: (violated on initial state)")
    lines.append(f"Harm: {violation.summary}")
    if violation.state_repr:
        lines.append(f"State: {violation.state_repr}")
    return "\n".join(lines)


def format_verify_result(res: VerifyResult) -> str:
    """Render a VerifyResult with explicit VERIFICATION_LAYER banner."""
    extra = f", kind={res.check_kind}" if res.check_kind else ""
    if res.proves_behavioral_equivalence is not None:
        extra += f", proves_behavioral_equivalence={res.proves_behavioral_equivalence}"
    if res.source_lines_scanned:
        extra += f", source_lines={res.source_lines_scanned}"
    lines = [
        f"VERIFICATION_LAYER: {res.layer}",
        f"[{res.status}] {res.name}: states={res.explored_states}, edges={res.explored_edges}, "
        f"depth={res.depth_reached}{extra}, elapsed={res.elapsed_s:.3f}s",
    ]
    for note in res.notes:
        lines.append(f"  note: {note}")
    for v in res.violations:
        for line in format_counterexample(v).splitlines():
            lines.append("  " + line)
    return "\n".join(lines)


def explore_bfs(
    init_states: Iterable[Any] | Callable[[], Iterable[Any]],
    actions: Callable[[Any], Iterable[tuple[Any, ...]]],
    invariants: Sequence[Invariant],
    max_states: int = 5000,
    max_depth: int = 12,
    *,
    name: str = "bfs",
    layer: str = "ABSTRACT_MODEL",
    key_fn: Callable[[Any], Any] | None = None,
    stop_on_first: bool = True,
) -> VerifyResult:
    """Deterministic bounded exhaustive BFS over canonical hashable state keys."""
    t0 = time.perf_counter()
    seeds = list(init_states() if callable(init_states) else init_states)
    visited: set[Any] = set()
    queue: deque[tuple[Any, int, list[Transition]]] = deque()
    violations: list[Violation] = []
    explored_edges = 0
    depth_reached = 0

    for st in seeds:
        k = _canonical_key(st, key_fn)
        if k in visited:
            continue
        if len(visited) >= max_states:
            break
        visited.add(k)
        fails = _evaluate_invariants(invariants, None, "INIT", st)
        if fails:
            for inv, reason in fails:
                violations.append(
                    Violation(
                        invariant=inv.name,
                        step=0,
                        summary=reason or inv.harm,
                        trace=[],
                        state_repr=repr(st),
                    )
                )
            if stop_on_first:
                return VerifyResult(
                    name=name,
                    layer=layer,
                    status="FAIL",
                    explored_states=len(visited),
                    explored_edges=explored_edges,
                    depth_reached=depth_reached,
                    violations=violations,
                    elapsed_s=time.perf_counter() - t0,
                )
        queue.append((st, 0, []))

    while queue:
        cur, depth, trace = queue.popleft()
        if depth > depth_reached:
            depth_reached = depth
        if depth >= max_depth:
            continue
        cur_key = _canonical_key(cur, key_fn)
        for item in actions(cur):
            action_label, nxt, detail = _unpack_transition(item)
            nxt_key = _canonical_key(nxt, key_fn)
            explored_edges += 1
            step_num = depth + 1
            nxt_trace = trace + [
                Transition(
                    step=step_num,
                    action=action_label,
                    prev_key=cur_key,
                    next_key=nxt_key,
                    detail=detail,
                )
            ]
            fails = _evaluate_invariants(invariants, cur, action_label, nxt)
            if fails:
                for inv, reason in fails:
                    violations.append(
                        Violation(
                            invariant=inv.name,
                            step=step_num,
                            summary=reason or inv.harm,
                            trace=nxt_trace,
                            state_repr=repr(nxt),
                        )
                    )
                if stop_on_first:
                    return VerifyResult(
                        name=name,
                        layer=layer,
                        status="FAIL",
                        explored_states=len(visited),
                        explored_edges=explored_edges,
                        depth_reached=max(depth_reached, step_num),
                        violations=violations,
                        elapsed_s=time.perf_counter() - t0,
                    )
            if nxt_key not in visited and len(visited) < max_states:
                visited.add(nxt_key)
                queue.append((nxt, step_num, nxt_trace))

    status = "FAIL" if violations else "PASS"
    return VerifyResult(
        name=name,
        layer=layer,
        status=status,
        explored_states=len(visited),
        explored_edges=explored_edges,
        depth_reached=depth_reached,
        violations=violations,
        elapsed_s=time.perf_counter() - t0,
    )


def _replay_trace(
    init_state: Any,
    step_fn: Callable[[Any, str], tuple[Any, str] | Any | None],
    actions_seq: Sequence[str],
    invariants: Sequence[Invariant],
    key_fn: Callable[[Any], Any] | None = None,
    target_invariant: str | None = None,
) -> tuple[bool, Violation | None]:
    """Replay action labels from init_state; return (violated, Violation|None)."""
    cur = init_state
    fails0 = _evaluate_invariants(invariants, None, "INIT", cur)
    for inv, reason in fails0:
        if target_invariant is None or inv.name == target_invariant:
            return True, Violation(inv.name, 0, reason or inv.harm, [], repr(cur))

    trace: list[Transition] = []
    for idx, action in enumerate(actions_seq, start=1):
        out = step_fn(cur, action)
        if out is None:
            return False, None
        if isinstance(out, tuple) and len(out) == 2 and isinstance(out[1], str):
            nxt, detail = out
        else:
            nxt, detail = out, ""
        tr = Transition(
            step=idx,
            action=action,
            prev_key=_canonical_key(cur, key_fn),
            next_key=_canonical_key(nxt, key_fn),
            detail=detail,
        )
        trace.append(tr)
        fails = _evaluate_invariants(invariants, cur, action, nxt)
        for inv, reason in fails:
            if target_invariant is None or inv.name == target_invariant:
                return True, Violation(inv.name, idx, reason or inv.harm, trace, repr(nxt))
        cur = nxt
    return False, None


def shrink_trace(
    init_state: Any,
    step_fn: Callable[[Any, str], tuple[Any, str] | Any | None],
    trace: Sequence[Transition],
    invariants: Sequence[Invariant],
    *,
    key_fn: Callable[[Any], Any] | None = None,
    target_invariant: str | None = None,
) -> Violation | None:
    """Greedy 1-minimal trace shrinker using delta chunks then single-step removal."""
    seq = [tr.action for tr in trace]
    ok, best_v = _replay_trace(init_state, step_fn, seq, invariants, key_fn, target_invariant)
    if not ok or best_v is None:
        return None
    # Trim any suffix after the first failing step.
    seq = [tr.action for tr in best_v.trace]

    # Phase 1: binary-sized chunk deletions for long traces.
    chunk = max(1, len(seq) // 2)
    while chunk >= 1 and len(seq) > 1:
        improved = False
        i = 0
        while i < len(seq):
            cand = seq[:i] + seq[i + chunk :]
            if not cand:
                i += chunk
                continue
            hit, v = _replay_trace(init_state, step_fn, cand, invariants, key_fn, target_invariant)
            if hit and v is not None and len(v.trace) < len(seq):
                seq = [tr.action for tr in v.trace]
                best_v = v
                improved = True
                break
            i += chunk
        if not improved:
            if chunk == 1:
                break
            chunk = max(1, chunk // 2)

    return best_v


def explore_stateful(
    init_fn: Callable[[random.Random], Any],
    action_gen: Callable[[Any, random.Random], tuple[Any, ...] | None],
    invariants: Sequence[Invariant],
    seed: int = 42,
    episodes: int = 50,
    steps: int = 40,
    *,
    name: str = "stateful",
    layer: str = "ABSTRACT_MODEL",
    key_fn: Callable[[Any], Any] | None = None,
    step_fn: Callable[[Any, str], tuple[Any, str] | Any | None] | None = None,
) -> VerifyResult:
    """Deterministic seeded stateful explorer with greedy counterexample shrinking."""
    t0 = time.perf_counter()
    rng = random.Random(seed)
    seen_keys: set[Any] = set()
    edges = 0
    max_depth = 0
    violations: list[Violation] = []

    for _ep in range(episodes):
        init_state = init_fn(rng)
        cur = init_state
        seen_keys.add(_canonical_key(cur, key_fn))
        fails0 = _evaluate_invariants(invariants, None, "INIT", cur)
        if fails0:
            for inv, reason in fails0:
                violations.append(Violation(inv.name, 0, reason or inv.harm, [], repr(cur)))
            break

        trace: list[Transition] = []
        for step in range(1, steps + 1):
            item = action_gen(cur, rng)
            if item is None:
                break
            action_label, nxt, detail = _unpack_transition(item)
            edges += 1
            if step > max_depth:
                max_depth = step
            cur_k = _canonical_key(cur, key_fn)
            nxt_k = _canonical_key(nxt, key_fn)
            seen_keys.add(nxt_k)
            trace.append(Transition(step, action_label, cur_k, nxt_k, detail))
            fails = _evaluate_invariants(invariants, cur, action_label, nxt)
            if fails:
                for inv, reason in fails:
                    v = Violation(inv.name, step, reason or inv.harm, trace, repr(nxt))
                    if step_fn is not None:
                        shrunk = shrink_trace(
                            init_state,
                            step_fn,
                            trace,
                            invariants,
                            key_fn=key_fn,
                            target_invariant=inv.name,
                        )
                        if shrunk is not None:
                            v = shrunk
                    violations.append(v)
                return VerifyResult(
                    name=name,
                    layer=layer,
                    status="FAIL",
                    explored_states=len(seen_keys),
                    explored_edges=edges,
                    depth_reached=max_depth,
                    violations=violations,
                    elapsed_s=time.perf_counter() - t0,
                )
            cur = nxt

    return VerifyResult(
        name=name,
        layer=layer,
        status="FAIL" if violations else "PASS",
        explored_states=len(seen_keys),
        explored_edges=edges,
        depth_reached=max_depth,
        violations=violations,
        elapsed_s=time.perf_counter() - t0,
    )


def run_mutations(
    spec_name: str,
    base_runner: Callable[[], VerifyResult],
    mutants: Sequence[MutantSpec],
) -> tuple[bool, list[MutationResult]]:
    """Verify base spec passes and every intentional mutant fails on its targeted invariant."""
    base_res = base_runner()
    if base_res.status != "PASS":
        results = [
            MutationResult(
                spec_name=spec_name,
                mutant_name=m.name,
                target_invariant=m.target_invariant,
                status="MUTATION_ESCAPED",
                caught_by=None,
                detail=f"Base specification '{base_res.name}' failed before mutation testing: "
                f"{[v.invariant for v in base_res.violations]}",
            )
            for m in mutants
        ]
        return False, results

    results: list[MutationResult] = []
    all_caught = True
    for mutant in mutants:
        m_res = mutant.runner()
        violated = [v.invariant for v in m_res.violations]
        if m_res.status == "FAIL" and mutant.target_invariant in violated:
            first_v = next(v for v in m_res.violations if v.invariant == mutant.target_invariant)
            results.append(
                MutationResult(
                    spec_name=spec_name,
                    mutant_name=mutant.name,
                    target_invariant=mutant.target_invariant,
                    status="MUTATION_CAUGHT",
                    caught_by=mutant.target_invariant,
                    detail=f"Caught at step {first_v.step}: {first_v.summary}",
                )
            )
        else:
            all_caught = False
            results.append(
                MutationResult(
                    spec_name=spec_name,
                    mutant_name=mutant.name,
                    target_invariant=mutant.target_invariant,
                    status="MUTATION_ESCAPED",
                    caught_by=violated[0] if violated else None,
                    detail=f"Expected failure on '{mutant.target_invariant}', got status={m_res.status}, "
                    f"violations={violated}",
                )
            )
    return all_caught, results
