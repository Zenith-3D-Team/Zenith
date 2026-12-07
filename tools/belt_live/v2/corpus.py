"""Loader and validator for the belt-v2 per-tick truth recording corpus.

Format: ``belt-v2-corpus/1`` (JSON Lines, backwards-compatible with ``tools/belt_live/det.py``):

- Line 1 (``{"kind": "meta", ...}``):
    - ``format``: ``"belt-v2-corpus/1"``
    - ``scene``: canonical scene identifier
    - ``category``: scene category (``straight_packed``, ``stop_go``, ``curves``, ...)
    - ``tier``: ``"yellow" | "fast" | "express" | "turbo"``
    - ``description``: human-readable scene summary
    - ``tick``: starting game tick ``t0`` (matches the first tick row)
    - ``factorio_version``: engine version string (e.g. ``"2.1.25"``)
    - ``mods``: active Factorio mods map
    - ``entities``: list of entity dicts in the scene layout (positions, directions,
      tiers, speeds, shapes, splitter priorities/filters, underground/linked neighbours,
      inserter pickup/drop positions and stack size)
    - ``lanes``: 1-based lane table compatible with ``det.py`` / ``topo.py``, where each
      entry is ``[unit_number, name, type, shape, direction, line_index, length_256,
      pt0, ptmid, ptlen, speed_256, 0, split]``
    - ``starting_items``: items on every lane at ``tick = t0`` as
      ``[[lane_idx, unique_id, pos_256, count, item_name], ...]``
- Lines 2..N+1 (JSON arrays, one per tick ``t0 .. t0 + ticks - 1``):
    - ``[tick, lane_idx, unique_id, pos_256, count, name_id, ...]``
    - ``pos_256`` is distance to the lane's front end in 1/256 tile (``0 .. length_256 - 1``).
    - ``unique_id`` comes directly from Factorio 2.1 ``LuaTransportLine.get_detailed_contents()``.
- Final line (``{"kind": "end", ...}``):
    - ``names``: 1-based item prototype name list indexed by ``name_id``
    - ``rows``: number of tick rows
    - ``marks``: list of ``[tick, text]`` scheduled action annotations
    - ``events``: list of structured events (e.g. ``script_insert_at``, chest toggles, inserter changes)
    - ``tick``: final recorded tick
"""
from __future__ import annotations

import hashlib
import json
import os
import pathlib
import subprocess
from dataclasses import dataclass, field
from typing import Any

FORMAT = "belt-v2-corpus/1"
HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[2]
INDEX_PATH = HERE / "corpus_index.json"


def main_checkout() -> pathlib.Path:
    """Return the main git checkout root, resolving worktrees cleanly."""
    try:
        out = subprocess.run(
            ["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
            cwd=REPO,
            capture_output=True,
            text=True,
            encoding="utf-8",
            check=True,
        ).stdout.strip()
        return pathlib.Path(out).parent
    except (OSError, subprocess.CalledProcessError):
        return REPO


def default_corpus_dir() -> pathlib.Path:
    """Resolve the corpus directory (env override, local art-src, or main checkout art-src)."""
    env = os.environ.get("BELT_V2_CORPUS_DIR")
    if env:
        return pathlib.Path(env)
    local = REPO / "art-src" / "belt-v2" / "G2" / "corpus"
    if local.is_dir():
        return local
    return main_checkout() / "art-src" / "belt-v2" / "G2" / "corpus"


def resolve_scene_path(entry: dict[str, Any], corpus_dir: pathlib.Path | None = None) -> pathlib.Path:
    """Resolve a corpus index entry's path relative to repo or corpus_dir."""
    rel = pathlib.Path(entry["file"])
    if rel.is_absolute():
        return rel
    for base in (REPO, main_checkout()):
        cand = base / rel
        if cand.is_file():
            return cand
    cdir = corpus_dir or default_corpus_dir()
    return cdir / rel.name


class DetRecView:
    """Minimal det.Rec-compatible view of a CorpusScene for topo.py / model.py."""

    def __init__(self, scene: CorpusScene) -> None:
        self.lanes = scene.lanes
        self.t0 = scene.t0
        self.ticks = scene.ticks
        self.rows = scene.rows
        self.names = scene.names
        self.marks = scene.marks
        self.lane_of = {(m[0], m[5]): j + 1 for j, m in enumerate(self.lanes)}


@dataclass
class CorpusScene:
    path: pathlib.Path
    format_version: str
    scene: str
    category: str
    tier: str
    description: str
    t0: int
    factorio_version: str
    mods: dict[str, str]
    entities: list[dict[str, Any]]
    lanes: list[list[Any]]
    starting_items: list[list[Any]]
    ticks: list[int]
    rows: list[dict[int, list[tuple[int, int, int, int]]]]
    names: list[str]
    marks: list[list[Any]] = field(default_factory=list)
    events: list[dict[str, Any]] = field(default_factory=list)

    def to_det_rec(self) -> DetRecView:
        """Return a det.Rec-compatible object for tools/belt_live/topo.py and model.py."""
        return DetRecView(self)

    def item_ticks(self) -> int:
        """Total item-tick entries across all recorded ticks."""
        return sum(len(its) for row in self.rows for its in row.values())

    def unique_item_ids(self) -> set[int]:
        """Set of all distinct item unique_ids seen in the recording."""
        return {it[0] for row in self.rows for its in row.values() for it in its}


def load_index(index_path: pathlib.Path | None = None) -> dict[str, Any]:
    """Load the committed corpus_index.json manifest."""
    p = pathlib.Path(index_path) if index_path else INDEX_PATH
    return json.loads(p.read_text(encoding="utf-8"))


def load(path: str | os.PathLike[str]) -> CorpusScene:
    """Load a belt-v2-corpus/1 JSONL file into a CorpusScene."""
    p = pathlib.Path(path)
    meta: dict[str, Any] | None = None
    end: dict[str, Any] | None = None
    ticks: list[int] = []
    rows: list[dict[int, list[tuple[int, int, int, int]]]] = []

    with p.open("r", encoding="utf-8") as f:
        for line_no, raw in enumerate(f, 1):
            line = raw.strip()
            if not line:
                continue
            if line[0] == "{":
                obj = json.loads(line)
                kind = obj.get("kind")
                if kind == "meta":
                    if meta is not None:
                        raise ValueError(f"{p}:{line_no}: duplicate meta line")
                    meta = obj
                elif kind == "end":
                    end = obj
                else:
                    raise ValueError(f"{p}:{line_no}: unknown object kind {kind!r}")
                continue
            arr = json.loads(line)
            if not isinstance(arr, list) or (len(arr) - 1) % 5 != 0:
                raise ValueError(f"{p}:{line_no}: malformed tick row length {len(arr)}")
            row: dict[int, list[tuple[int, int, int, int]]] = {}
            for i in range(1, len(arr), 5):
                row.setdefault(int(arr[i]), []).append(
                    (int(arr[i + 1]), int(arr[i + 2]), int(arr[i + 3]), int(arr[i + 4]))
                )
            for items in row.values():
                items.sort(key=lambda it: (it[1], it[0]))
            ticks.append(int(arr[0]))
            rows.append(row)

    if meta is None:
        raise ValueError(f"{p}: missing meta header")
    if end is None:
        raise ValueError(f"{p}: missing end footer")

    marks = end.get("marks") or []
    if isinstance(marks, dict):
        marks = []
    events = end.get("events") or []
    if isinstance(events, dict):
        events = []

    return CorpusScene(
        path=p,
        format_version=str(meta.get("format", "")),
        scene=str(meta.get("scene", p.stem)),
        category=str(meta.get("category", "")),
        tier=str(meta.get("tier", "")),
        description=str(meta.get("description", "")),
        t0=int(meta["tick"]),
        factorio_version=str(meta.get("factorio_version", "")),
        mods=dict(meta.get("mods") or {}),
        entities=list(meta.get("entities") or []),
        lanes=list(meta["lanes"]),
        starting_items=list(meta.get("starting_items") or []),
        ticks=ticks,
        rows=rows,
        names=list(end.get("names") or []),
        marks=list(marks),
        events=list(events),
    )


def validate_scene(sc: CorpusScene) -> list[str]:
    """Validate structural and invariant integrity of a CorpusScene; return list of errors."""
    errs: list[str] = []
    if sc.format_version != FORMAT:
        errs.append(f"bad format {sc.format_version!r} != {FORMAT!r}")
    if not sc.scene:
        errs.append("missing scene name")
    if not sc.lanes:
        errs.append("empty lanes table")
    if not sc.entities:
        errs.append("empty entities table")
    if not sc.ticks:
        errs.append("no tick rows")
        return errs

    if sc.ticks[0] != sc.t0:
        errs.append(f"first tick {sc.ticks[0]} != meta.tick {sc.t0}")
    for i in range(1, len(sc.ticks)):
        if sc.ticks[i] != sc.ticks[i - 1] + 1:
            errs.append(f"non-contiguous ticks at index {i}: {sc.ticks[i - 1]} -> {sc.ticks[i]}")
            break

    n_lanes = len(sc.lanes)
    n_names = len(sc.names)
    lane_lens = [int(m[6]) for m in sc.lanes]

    # Check starting_items matches tick 0 snapshot
    row0_flat: list[list[Any]] = []
    for lane_idx in sorted(sc.rows[0]):
        for uid, pos, cnt, nid in sc.rows[0][lane_idx]:
            nm = sc.names[nid - 1] if 1 <= nid <= n_names else ""
            row0_flat.append([lane_idx, uid, pos, cnt, nm])
    start_sorted = sorted(sc.starting_items, key=lambda x: (x[0], x[2], x[1]))
    row0_sorted = sorted(row0_flat, key=lambda x: (x[0], x[2], x[1]))
    if start_sorted != row0_sorted:
        errs.append(f"starting_items ({len(start_sorted)}) differs from rows[0] ({len(row0_sorted)})")

    for t_idx, (t, row) in enumerate(zip(sc.ticks, sc.rows)):
        seen_uids: set[int] = set()
        for lane_idx, items in row.items():
            if not (1 <= lane_idx <= n_lanes):
                errs.append(f"tick {t}: invalid lane_idx {lane_idx} (max {n_lanes})")
                break
            max_len = lane_lens[lane_idx - 1]
            for uid, pos, cnt, nid in items:
                if uid <= 0:
                    errs.append(f"tick {t} lane {lane_idx}: invalid unique_id {uid}")
                elif uid in seen_uids:
                    errs.append(f"tick {t}: duplicate unique_id {uid}")
                seen_uids.add(uid)
                if not (0 <= pos < max_len):
                    errs.append(f"tick {t} lane {lane_idx}: pos {pos} out of [0, {max_len})")
                if cnt <= 0:
                    errs.append(f"tick {t} lane {lane_idx}: count {cnt} <= 0")
                if not (1 <= nid <= n_names):
                    errs.append(f"tick {t} lane {lane_idx}: name_id {nid} out of [1, {n_names}]")
        if len(errs) > 20:
            break

    return errs


def sha256_file(path: pathlib.Path) -> str:
    """Return hex SHA-256 digest of a file."""
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()
