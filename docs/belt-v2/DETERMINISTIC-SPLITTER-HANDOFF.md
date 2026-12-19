# Deterministic Splitter Simulation & Full-Read Elimination — ChatGPT Review Handoff

> **Verification status: `NOT RUN` (all builds, unit/headless tests, fixtures, benchmarks, live Factorio/Godot sessions, and formal/rule-enforcer runs were NOT executed per project instructions; implementation and static inspection only).**
> **Native binaries (`client/native/bin/*`) have NOT been rebuilt on this branch.** Rebuild with `client\native\belt_sim\build.bat` (and `python client/native/belt_sim/build_cross.py`) before any playtesting.

## 1. Branch, Worktree, Base & Commits

- **Branch:** `feat/deterministic-splitter-sim`
- **Worktree (repo-relative):** `art-src/worktrees/feat-deterministic-splitter-sim`
- **Base commit:** `8f1edd3e8f5559e75025ad7990284b7fbc1bf3f5` (`int/bridge-predictive`, preserving `52a01c4107abd568ef1e81866c457507763c7ed9` inserter/belt-start item registration fixes)
- **Commits on branch (oldest to newest):**
  1. `324ef47efe826167596466a22ace4ec9dda30c6c` (`324ef47ef`) — `baseline: import Belt V2 logic viewer and btrace hooks onto int/bridge-predictive`
  2. `29892dd130a6a6880a3a72e6b26054e3fd5e4a48` (`29892dd13`) — `feat(belt-v2): add deterministic splitter & full-read options, graduated verifier, switches, and additive protocol schema`
  3. `f410adb60c3b5573cfa8ffa7e880fae5716e5996` (`f410adb60`) — `feat(belt-v2): implement C++ deterministic splitter state, backpressure, inserter guards, and localized correction`
  4. `efc98a913b83eb3dbe0c54e5fe67ef58ce6e274c` (`efc98a913`) — `feat(belt-v2): implement Bridge Lua attribution, graduated full-read elimination, and consolidated splitter verification`
  5. `5f00b42762aa19aac51a62a8a1e27b5ab8626986` (`5f00b4276`) — `feat(belt-v2): wire adapter, bounded bre retries, attribution telemetry, and Phase 8/9/10.5 debug viewer`
  6. Handoff commit — `docs(belt-v2): add consolidated ChatGPT review handoff for deterministic splitter sim`

## 2. Changed & Added Files (39 code/doc files + this handoff)

### C++ Native (`client/native/belt_sim/src/`)
- **Added:** `lines_v2_split_pred.h`, `lines_v2_split_pred.cpp`
- **Modified:** `lines_v2.h`, `lines_v2.cpp`, `lines_v2_wire.h`, `lines_v2_wire.cpp`, `belt_lines_native.h`, `belt_lines_native.cpp`

### Client GDScript (`client/scripts/`)
- **Added:** `debug/belt_logic_trace.gd`, `debug/belt_logic_viewer.gd`
- **Modified:** `switches.gd`, `net/bridge.gd`, `ui/factorio/debug_menu.gd`, `world/belt_items.gd`, `world/belt_lanes.gd`, `world/belt_v2_adapter.gd`

### Bridge Mod Lua (`mod/factorio-3d-bridge/scripts/`)
- **Added:** `belt_sim_graduated.lua`, `belt_sim_viewer.lua`
- **Modified:** `belt_items.lua`, `belt_sim.lua`, `belt_sim_anchor.lua`, `belt_sim_cert.lua`, `belt_sim_edge.lua`, `belt_sim_group_read.lua`, `belt_sim_group_sum.lua`, `belt_sim_hand.lua`, `belt_sim_options.lua`, `belt_sim_pflow.lua`, `belt_sim_putlog.lua`, `belt_sim_read.lua`, `belt_sim_sched.lua`, `belt_sim_splitq.lua`, `belt_sim_watch.lua`, `console.lua`

### Protocol, Tools & Docs
- **Modified:** `docs/PROTOCOL.md`, `docs/RUNNING.md`, `docs/SWITCHES.md`, `tools/protocol.py`, `tools/mock_server.py`
- **Added:** `docs/belt-v2/DETERMINISTIC-SPLITTER-HANDOFF.md`

---

## 3. Switches, Taxonomy & Defaults (Opt-In Master + Master Fallback)

All new behaviour is **opt-in (`det_split = false`)** on both client and bridge. Disabling the master switch clears stale predictive state and restores exact legacy baseline behaviour.

### Client CLI / Live Switches (`client/scripts/switches.gd`, `belt_v2_adapter.gd`, `docs/SWITCHES.md`)
| Switch | Class | Default | Owner | Milestone | Purpose |
|---|---|---|---|---|---|
| `--belt-v2-det-split` (`det_split`) | Experimental | `off` (`false`) | `belts` | `0.3.4` | **Master toggle / fallback.** `off` wipes `SplitPredState`, `BackpressureState`, `bp_verify_asks_`, `asks_leveled`, `split_diag_snap_`, and `_inflight_asks` |
| `--belt-v2-split-state-recon` | Experimental | `on` (`true`, gated by master) | `belts` | `0.3.4` | Phase 2 4-bit routing state bitmask reconstruction |
| `--belt-v2-split-backpressure` | Experimental | `on` (`true`, gated by master) | `belts` | `0.3.4` | Phase 4 bounded upstream backpressure prediction & recovery asks |
| `--belt-v2-split-equiv` | Experimental | `on` (`true`, gated by master) | `belts` | `0.3.4` | Phase 5 homogeneous packed visual-equivalence handling |
| `--belt-v2-split-adaptive-verify` | Experimental | `on` (`true`, gated by master) | `belts` | `0.3.4` | Phase 6 confidence-based adaptive verification schedules |
| `--belt-v2-split-local-correct` | Experimental | `on` (`true`, gated by master) | `belts` | `0.3.4` | Phase 7 scoped localized splitter correction instead of anonymous 12t holds |
| `--belt-v2-split-diag` | Diagnostic | `off` (`false`) | `belts` | `0.3.4` | Phase 8 splitter diagnostic snapshot capture & viewer mode |
| `--belt-v2-fullread-ask-suppress` | Experimental | `on` (`true`, gated by master) | `belts` | `0.3.4` | Phase 10 `bre.lv` graduated asks, in-flight suppression, and `OBS_CHECK` tolerance alignment |

### Bridge `/f3d-bs` Switches (`mod/factorio-3d-bridge/scripts/belt_sim_options.lua`, `docs/SWITCHES.md`)
| Option | Class | Default | Purpose |
|---|---|---|---|
| `/f3d-bs det_split` | Experimental | `off` (`false`) | **Master bridge fallback.** `off` cleans `b.pflow` `ST_PARTIAL`/adaptive fields, `b.bre_lv`, `lr._topo`, and `b.det_*` |
| `/f3d-bs det_adaptive_verify` | Experimental | `on` (`true`) | Staggered confidence verification intervals (`2 -> 6 -> 30 -> 120 -> 300/600`) |
| `/f3d-bs det_backpressure` | Experimental | `on` (`true`) | Bounded upstream BFS wake propagation (`H.wake_upstream`) |
| `/f3d-bs det_equiv_flow` | Experimental | `on` (`true`) | Per-half `ST_PARTIAL` flow, whole-gap UID checks, stacked `one_kind` (`1..4`) |
| `/f3d-bs det_fullread_opt` | Experimental | `on` (`true`) | Master Phase 10 full-read elimination gate |
| `/f3d-bs det_graduated_verify` | Experimental | `on` (`true`) | Level 0–5 graduated probes (`belt_sim_graduated.lua`) |
| `/f3d-bs det_dedup_reads` | Experimental | `on` (`true`) | Same-tick `get_dc`/`read_lane` dedup, `p.sent_sl` vs `ew` separation, `n==1` `get_contents()` skip |
| `/f3d-bs det_watched_opt` | Experimental | `on` (`true`) | `watched`, `edge`, and `settled` packed-prediction suppression (uniform non-spoiling + `topo_gen` + interior `one_kind`) |
| `/f3d-bs det_tail_opt` | Experimental | `on` (`true`) | `tail`, `run`, `settle`, and `group_read` boundary convergence stops & single-side propagation |
| `/f3d-bs det_ins_opt` | Experimental | `on` (`true`) | `ins` incremental safeguards, `asked` leveled `bre.lv`, `cert` scoped invalidation, `reload` reuse |
| `/f3d-bs det_audit_cap` | Experimental | `16` | Max staggered splitter safety audits per tick (excess defers to `now + 1`) |

---

## 4. Phase 1–10 Coverage Table & Redirect Integration Status

| Phase | Scope | Status | Key Implementation Symbols |
|---|---|---|---|
| **1** | Existing sync & full-read audit | **Implemented** | Static audit mapped all 7 red-circuit false-motion paths, `rate*dt % 64` whole-gap blind spots, `OBS_CHECK` vs `packed_quiet` 60-tick `bre` loop, `read_cause` nil-global `"edge"` bug, and 10 duplicate `get_detailed_contents()` call sites. |
| **2** | Internal state reconstruction (`possible_states` 4-bit mask, `out_turn`, `last_in`, timing, confidence, `last_verified_tick`) | **Implemented** | `lines_v2_split_pred.h` (`SplitPredState`), `lines_v2_split_pred.cpp` (`Engine::advance_possible_states`, `Engine::eliminate_incompatible_states`), `lines_v2.cpp` (`SideSave`, `BrokenSideBackup`, `cross`), `lines_v2_wire.cpp` (`evidence`). |
| **3** | Predictive operating modes (8 independent per-side modes) + Red-circuit neighbour protection | **Implemented** | `lines_v2_split_pred.cpp` (`Engine::classify_split_mode`), `lines_v2.cpp` (`held_at_split`, `cross` `oth_push` + `fate_past_one` guards), `lines_v2_wire.cpp` (per-half `RowFlow`, `OBS_READ` stationary hold keep), `belt_sim_pflow.lua` (`ST_PARTIAL` + `release_hold_for_half`), `belt_sim_watch.lua` (`sxp_side` + `sxp_leave` + `split_pack_flow`). |
| **4** | Downstream backpressure (bounded, cycle-safe, upstream wake, uncertainty boundary verification) | **Implemented** | `lines_v2_split_pred.cpp` (`Engine::compute_line_backpressure`, `predict_side_output_space`, `propagate_upstream_change`, `queue_bp_verify_ask`), `lines_v2.cpp` (`EV_SINK`/`EV_STOP`/`EV_TAKE` hooks), `belt_sim_read.lua` (`H.wake_upstream`), `belt_sim_pflow.lua` (`M.wake_side`). |
| **5** | Visually equivalent routing (packed homogeneous, ambiguity preserved, no item fabrication/discard) | **Implemented** | `lines_v2_split_pred.cpp` (`Engine::check_visual_equivalence`), `belt_sim_pflow.lua` (`ST_FLOW`/`ST_PARTIAL` + whole-gap front UID + `one_kind` for stacks `1..4`). |
| **6** | Confidence-based verification (`2 / 6 / 30 / 120 / 300-600 / 600` + invalidations + staggered cap) | **Implemented** | `lines_v2_split_pred.cpp` (`confidence_interval`, `schedule_next_audit`, `promote_confidence`, `invalidate_side_confidence`), `lines_v2.cpp` (`set_side_config`, `patch`, `set_junctions`), `belt_sim_pflow.lua` & `belt_sim_splitq.lua` (`det_audit_cap`, deterministic stagger, `pf_fail_regime` vs `pf_fail_error`). |
| **7** | Localized correction (earliest bad crossing, scoped component rewind, gradual confidence rebuild) | **Implemented** | `lines_v2_split_pred.cpp` (`Engine::localized_split_correction` using `scope_begin`/`scope_end`, front-UID holds, minimal `Fate`), `lines_v2_wire.cpp` (`OBS_HINT`/`OBS_READ` contradiction + scoped double-sendback asks). |
| **8** | Debug viewer splitter diagnostic mode (8 colours, 9-field inspector, 1/60x & clip replay) | **Implemented** | `belt_lines_native.cpp` (`splitter_diag_all`, `splitter_diag_unit`, `split_diag_snap_`), `belt_logic_trace.gd` (`SPLIT_GROUPS`, `SPLIT_COLORS`, `frame.splitters`), `belt_logic_viewer.gd` (`_diag_mode`, `_describe_splitter_unit`). |
| **9** | Independent controls & master fallback in Belt V2 debug menu | **Implemented** | `belt_logic_viewer.gd` (Master Fallback + Phase 9/10 toggle panels), `belt_v2_adapter.gd` (`set_live`), `belt_sim_options.lua`. |
| **10** | Full-read attribution, graduated L0–L5 verification, dedup, anti-cascade, `bre.lv` suppression, expandable Full Read legend & causality chains | **Implemented** (cross-file Lua calls outside `belt_sim*.lua` deferred — see below) | `belt_sim_graduated.lua`, `belt_sim_read.lua` (`get_dc`, `p.sent_sl`, `catch_up_fn`, `load_belt`, `event_lane`), `belt_sim_watch.lua`, `belt_sim.lua` (`M.resend`/`step_asked`), `belt_sim_sched.lua`, `belt_sim_hand.lua`, `belt_sim_anchor.lua`, `belt_sim_cert.lua`, `belt_sim_group_read.lua`, `belt_sim_group_sum.lua`, `belt_sim_putlog.lua`, `belt_sim_viewer.lua`, `belt_v2_adapter.gd` (`_inflight_asks`, `take_bre_packets`), `belt_items.gd`, `bridge.gd`, `belt_logic_viewer.gd` (`_fr_panel`). |
| **Deferred / Partial** | Direct `get_detailed_contents()` calls in non-`belt_sim` files (`movers.lua`, `inserters.lua`, `puppet.lua`), cross-platform binary rebuilds (`build.bat` / `build_cross.py`), and formal manifest sync | **Deferred** | Left untouched outside `belt_sim*.lua` to keep blast radius bounded and `52a01c410` `inserters.lua` intact; `tools/formal/manifest.json` must be synced only after formal checks run post-review. |

---

## 5. Decision Ownership, Reused/Retired Paths & How Lua Skips Safely

1. **Routing & Backpressure Decision Ownership (C++ Canonical):**
   - `lines_v2::Engine` (`SplitSide::pred` + `Line::bp`) owns the **single** per-side routing state (`possible_states` 4-bit bitmask, `out_turn`, `last_in`), mode classification, bounded downstream backpressure prediction, visual-equivalence checks, and scoped localized correction.
   - Reused existing C++ primitives: `SplitSide::cross()`, `held_at_split()`, `SideSave` / `BrokenSideBackup`, `scope_begin()` / `scope_end()`, `WireStats::RowFlow`, and `WireStats::asks` (`asks_leveled` layered alongside).
2. **Observation & Verification Schedule Ownership (Bridge Consolidated):**
   - Bridge Lua does **not** run a second belt simulation or a third independent splitter predictor. It consolidates observation scheduling onto `belt_sim_pflow.lua` (extended with `ST_PARTIAL`, whole-gap UID check, stacked `one_kind`, regime-vs-error failure classification, adaptive intervals, and `det_audit_cap` staggering) and `belt_sim_splitq.lua` (bounded `1200`-tick `ST_BLOCKED` cap, `rec[11]` actor guard, per-half hold safety).
   - **Retired / Fixed Legacy Flaws (when `det_split` is on):**
     - Retired `emit_jam_side` forging `st[3..4] = now` and synthetic `pc`/`sh` without reading Factorio.
     - Retired full-side `sxp_leave` releasing stationary siblings when one half flows.
     - Retired shared-`since` `RowFlow` coupling and `fpos <= 2` stationary hold breakage in `lines_v2_wire.cpp`.
     - Fixed unconditional nil-global `read_cause == "edge"` bug in `belt_sim_watch.lua` (`edge_pass` now drives `"edge"` properly).
     - Fixed `set_absent_by_place` being nested inside `if hold_max != 1800:` in `belt_v2_adapter.gd`.
3. **How Lua Learns Enough to Skip Work Safely (Including Stale/Missing Client Info):**
   - Lua **never** suppresses a full read from `(n, p1, pn, total)` alone unless ALL of the following hold:
     1. Same `(lane, tick, topo_gen)` (`lr._topo == b.topo_gen` and `lane_topo_sig` unchanged; any build/mine/next/config/circuit change increments `b.topo_gen`).
     2. Proven uniform non-spoiling single-kind (`type(lr[17]) == "number" and lr[17] > 0` and `type(lr[18]) == "number" and lr[18] > 0` and `total == n * lr[18]`).
     3. Graduated verification certifies BOTH ends (`L3 probe_l3_ends`) AND interior uniformity (`L4/get_contents()` via `verify_uniform_kind` when `n > 2`).
     4. Not whole-gap ambiguous (`(speed * dt) % 64 ~= 0`, OR front/back UIDs were explicitly verified this tick via `front_moved`).
   - Mixed, spoiling, empty-to-1, actor-touched, or topology-dirty lanes **skip graduated suppression and go straight to authoritative `read_lane`**. If the client lacks state or diverges, `bre` (with optional `lv`, escalating to `lv = 5` on retry) forces authoritative verification.

---

## 6. Five Mandatory Static Code Walkthroughs

### Walkthrough 1 — Blocked Inserter Landing
1. **Bridge (`belt_sim_hand.lua`, `belt_sim_anchor.lua`):** `52a01c410` swing/anchor detection checks `wait_dest` and `drop_clear_tick`. When `event_belt` (`belt_sim_read.lua:event_lane`) sees an actor trigger on a lane whose `#line` did not advance as an established uniform transfer (e.g. destination lane full/stopped, `n` unchanged, or `br[19]`/`b.oset`), `event_lane` **refuses to suppress** and escalates directly to `read_lane(..., "ins")`, waking `b.wake[unit]` and `H.anchor.wake_belt`.
2. **Client (`belt_lines_native.cpp:hsw_batch` + `lines_v2.cpp:apply_after`):** In synchronous `hsw_batch`, if `drop_key` is stopped or `kind == 3` (`blocked`), landing puts are skipped and `eng.queue_bp_verify_ask(drop_key)` queues a Level-2 targeted boundary ask (`asks_leveled` -> `bre.lv`). In `apply_after` (`EV_PUT`, `PUT_ONCE`/`PUT_RULE`), when `det_cfg.on()` sees a stopped piece or occupied (`< GAP`) destination slot, the provisional put is refused without fabricating a landed item and `queue_bp_verify_ask(e.piece)` schedules prompt boundary verification. If an authoritative `sl` already delivered the same `uid` (`existing >= 0` in `EV_PUT`), `save_items(E)` + `touch(E)` + `mark_dirty` updates `stack` if `e.stack > existing.stack` without duplication; if `E.id != L.id` (destination changed), `queue_bp_verify_ask(e.piece)` verifies the discrepancy.

### Walkthrough 2 — Expected Transfer
1. **Bridge (`belt_sim_watch.lua:watch_lane` / `belt_sim_read.lua:catch_up_fn`):** Observed `(n, p1, pn, total)` on a uniform non-spoiling lane with matching `topo_gen` (`lr._topo == b.topo_gen` and `lane_topo_sig`) is tested by `grad.predict_packed_match`. When `(speed * dt) % 64 ~= 0` (or `front_moved` verified UIDs this tick) and `l3_uniform_ok` + `verify_uniform_kind` confirm ends and interior kind match `rec[17]`, `watch_lane` updates `rec[1..4, 6]`, emits lightweight `ew` or `pc` (if due), increments `det_reads_avoided`, marks `H.viewer_avoid`, and returns without calling `read_lane`.
2. **Client (`lines_v2_wire.cpp:OBS_CHECK` / `pf_check_matches`):** Lightweight `pc`/`pf` matches the client's `Engine` position/count/total/hash (with `wall_quiet`/`packed_quiet` alignment and provisional-UID tolerance when `count, front, back, total, mid_pos` match), returning `OUT_SAME` with **zero** `bre` requests and **zero** rewinds.

### Walkthrough 3 — One Flowing and One Blocked Red-Circuit Lane
1. **Bridge (`belt_sim_pflow.lua` + `belt_sim_watch.lua`):** Input 0 / Output 0 flow while Input 1 / Output 1 stand stationary. `learn_step` sees `any_stand_in or any_stand_out == true`, so it enters **`ST_PARTIAL = 3`** (never `ST_FLOW`). `release_hold_for_half` clears `li_flow[14] = nil` and emits `sxp` with `f_flow = 0` while preserving `f_stand = st[stand_half]`! Similarly, under `sx_units` exhaustion in `sxp_side`, `f[stand]` retains `st[7 + stand]` instead of zeroing, and `sxp_leave` refuses to drop stationary sibling holds unless `force_all` is passed.
2. **Client (`lines_v2_wire.cpp` + `lines_v2.cpp`):**
   - `WireStats::RowFlow` tracks `last_seen_tick`, `last_change_tick`, `last_fpos`, and `consec` **independently per half**, so flowing half 0 never rewrites stationary half 1's `since` or cancels its hold.
   - Input `OBS_READ` retains stationary holds up to `fpos <= L.speed` when `fuid == oh.front && fpos == rf.last_fpos` (fixing the `fpos <= 2` drop).
   - In `SplitSide::cross()`, `half_blocked_mask` and `held_at_split(1 - half)` block `oth_push` on `out_prio >= 0`, `held_at_split` protects 1-item stationary fronts (`place <= L.speed`) behind blocked outputs, and `GONE_IN` `fate_past_one` only truncates `nt = 1` when `output_space[tries[0]] > 0`. Result: flowing lane advances smoothly while stationary neighbour remains 100% still.

### Walkthrough 4 — Mixed Splitter Traffic
1. **Bridge (`belt_sim_pflow.lua` + `belt_sim_graduated.lua`):** Mixed/spoiling lanes fail `type(rec[17]) == "number" and rec[17] > 0` (`predict_packed_match` returns `false, "mixed_or_spoiling"`). Both `pflow` (`inspect_side` + `one_kind` on stacks `1..4`) and `watch_lane`/`catch_up_fn` bypass L2/L3 suppression and use authoritative `read_lane` / `emit_hints`.
2. **Client (`lines_v2_split_pred.cpp` + `lines_v2.cpp`):** `check_visual_equivalence()` returns `false` whenever `S.filter ~= 0`, any gap `~= GAP`, or items differ in `kind`/`stack` or have `spoil_tick ~= 0`. `classify_split_mode()` assigns `PMODE_MIXED`, capping adaptive verification intervals at `30` ticks (`UNKNOWN 2 -> LEARNING 6 -> STABLE 30`). `eliminate_incompatible_states()` narrows the 4-bit `possible_states` mask ONLY on unambiguous `(both_in_ready / both_out_free)` evidence, preserving ambiguity until resolved and triggering `localized_split_correction()` via `scope_begin`/`scope_end` on contradiction.

### Walkthrough 5 — Lost Response (`bre` Packet Dropped)
1. **Client (`belt_v2_adapter.gd:_collect_asks` + `_clear_inflight_from_parts`):** When `_v2_asks()` sends `bre` for `key` at level `2`, `_inflight_asks[key]` records `{ sent = now, attempts = 1, level = 2, topo = _ask_topo }`. Subsequent ticks suppress duplicate requests while `now - sent < recovery_ticks` (`30` ticks on attempt 1).
2. **Recovery:** If the UDP packet or response is lost and no `sl`/`gr`/`pc`/`pu`/`dl` arrives within `30` ticks, `_collect_asks()` re-emits `key` with `attempts = 2`, escalating `level` to `5` (`attempts >= 2` forces Level 5 full read, `recovery_ticks` backs off `30 -> 60 -> 120` up to `MAX_ASK_RECOVERY_ATTEMPTS = 4`). As soon as any authoritative response (or topology rebuild) arrives, `_clear_inflight_from_parts()` erases `key` from `_inflight_asks`.

---

## 7. Added CPU, Allocation, Bandwidth & Latency Risks / Unresolved Assumptions

1. **Added CPU & Allocations (when `det_split` is ON):**
   - C++: `compute_line_backpressure` + `classify_split_mode` run on active splitters (bounded `MAX_BP_DEPTH = 8`, `MAX_BP_NODES = 32`); `build_splitter_diag_snapshot` allocates a `SplitDiagRow` vector per job only when `det_split || split_diag` is active.
   - Lua: `belt_sim_graduated.lua` `verify_uniform_kind` calls `line.get_contents()` when `n > 2` during `watch_lane`/`catch_up_fn` suppression checks (cheaper than `get_detailed_contents()`, but still crosses the Lua-Factorio boundary if `rec[17]` was already cached; `one_kind` allocates a small table in Factorio).
   - Viewer (`btrace` when subscribed): `fr_meta` and `sp_bridge` add JSON fields on `part == 1` only while dev viewer is toggled on (`sessions[c]`).
2. **Bandwidth & Latency Risks:**
   - `bre.lv` adds one parallel integer array only when `det_split and fullread_ask_suppress`.
   - Lost-packet recovery adds up to `30` ticks latency before retry 1 (escalating to `lv = 5` on attempt 2 at `30 + 60` ticks).
   - If `det_audit_cap` (`16`) is low on a megabase with hundreds of splitters waking simultaneously, deferred audits add `1+` tick delay per excess splitter.
3. **Unresolved Assumptions & Open Review Points:**
   - **Async `hsw_batch` (`async_on == true`):** `BeltLinesNative::hsw_batch()` cannot safely read `eng.pieces` on the main thread while `worker_` is running without stalling on `sync()`, so blocked-drop rejection when `async_on == true` relies on `schedule_now`/`apply_after` on the worker rather than pre-filtering in `hsw_batch()`.
   - **Stale `det_split` toggle mid-session:** `set_det_split(false)` clears C++ state and `_inflight_asks`, and bridge `/f3d-bs det_split off` clears `b.pflow`/`b.bre_lv`/`lr._topo`, but both sides should be toggled together (the Debug Menu Master Fallback button sends both).
   - **Formal manifest (`tools/formal/manifest.json`):** `lines_v2_wire.cpp` is a formal-verified covered file; after ChatGPT review and testing, `tools/formal/registry.py --run-all --check-drift` will need a `sync_commit` update.

---

## 8. Expected Impact (Aspirational Engineering Targets — NOT Measured)

All figures below are design targets / expected reductions in **avoided logical work** for subsequent testing — **no runtime CPU, FPS, UPS, or accuracy measurements have been run on this branch**:
- **Avoided logical work targets:** `-90%` steady packed splitter checks, `-70%` overall splitter bridge checks, `-80%` steady-state full reads, `-90%` cascading tail/run reads, near-zero duplicate same-tick `get_detailed_contents()` calls inside `belt_sim*.lua`.
- **Correctness targets:** `0` duplicated/deleted/substituted items, `0` false motion on stationary red-circuit neighbours, `>= 99.9%` routing accuracy, `60` UPS walking at `320` tiles.

---

## 9. Rollback Procedure

1. **Runtime Master Fallback (zero code change):** Set `--belt-v2-det-split=off` on client (or click **Deterministic Splitters: OFF (Legacy fallback)** in the Belt V2 debug menu) and run `/f3d-bs det_split off` on the bridge. Both wipe predictive state immediately.
2. **Per-subsystem isolation:** Disable individual switches (e.g., `/f3d-bs det_fullread_opt off` or `--belt-v2-split-local-correct=off`) while keeping other phases active.
3. **Git rollback:** Branch `feat/deterministic-splitter-sim` is isolated in `art-src/worktrees/feat-deterministic-splitter-sim` off `8f1edd3e8` (`int/bridge-predictive`); delete the worktree/branch or `git revert` individual commits (`5f00b4276`, `efc98a913`, `f410adb60`, `29892dd13`).

---

## 10. Verification Status (`NOT RUN`)

| Check / Tool | Status | Notes |
|---|---|---|
| C++ build (`client\native\belt_sim\build.bat`, `build_cross.py`) | **NOT RUN** | Native DLLs in `client/native/bin/` NOT rebuilt on this branch |
| Bridge Python suite (`tools/mod_tests/test_bridge.py`, `--binary`, `test_fuzz`) | **NOT RUN** | Static inspection only |
| Mock server & protocol checks (`test_mock_server.py`, `protocol.py`) | **NOT RUN** | Static inspection only |
| Godot headless unit & belt tests (`check.py`, `belt_v2_*_test.gd`) | **NOT RUN** | Static inspection only |
| Live Factorio & windowed checks (`live_check.py`, `belt_truth.py`, `walk_bench.py`) | **NOT RUN** | For owner playtesting after ChatGPT review |
| Formal & static enforcers (`tools/formal/registry.py`, `code_health.py`, `rule_enforcer.py --compare-rev`) | **NOT RUN** (except `W3-Adapter` ran `gd_variant_walrus,gd_class_name` on its 2 files prior to `belt_items.gd` edit -> `0 failing`) | Static Python regex checks run on changed `.gd`/`.lua`/`.cpp`/`.h`/docs: `0` leading spaces in `.gd`, `0` `class_name`, `0` `global.`, `0` `godot_cpp` in `lines_v2*`, `0` PII/calendar dates, `100%` switch & `SideSave` parity |

---

## 11. Post-Review Corrective Pass (ChatGPT Findings)

All six findings from ChatGPT's independent review were fixed statically in the follow-up commit on `feat/deterministic-splitter-sim`:

1. **Critical — Verified localized replay confirmation (`client/native/belt_sim/src/lines_v2_split_pred.cpp`, `client/native/belt_sim/src/lines_v2_wire.cpp`):**
   - `Engine::localized_split_correction()` now tracks pre-replay `fates_before`, aligns `hold_until` on absent-from-output sendbacks with `HOLD_BACK_TICKS`, removes artificial `obs_tick - 16` clamping when an out-of-window `put_tick` requires failing over to standard handling, and verifies after `step_to(target)` that `obs_uid` actually landed on `S2.out_line[dst_out]` (or remained held on `S2.in_line[src_half]` / past `eff_hold_until`). If unconfirmed, the injected temporary `Fate`/`Hold` is cleaned up and `false` is returned so callers fall back to `Dec`.
2. **Critical — Explicit full recovery read preservation (`mod/factorio-3d-bridge/scripts/belt_sim.lua`):**
   - In `step_asked`, removed the `lr[5] >= now - 2 and l2_match` shortcut that could suppress `lv == nil` or `lv == 5` full recovery reads. Only exact same-tick `sl` deduplication (`p.sent_sl[key] == now`) short-circuits all levels; graduated light verification (`pc`+`pf`) now runs strictly when `lv ~= nil and lv <= 3`.
3. **High — Historical crossing state reconstruction (`client/native/belt_sim/src/lines_v2_split_pred.h`, `client/native/belt_sim/src/lines_v2.cpp`, `client/native/belt_sim/src/lines_v2_split_pred.cpp`, `client/native/belt_sim/src/lines_v2_wire.cpp`):**
   - `Engine::cross()` now captures exact pre-crossing input/output availability and `pre_mask` into a bounded per-side ring (`SplitPredState::cross_hist`, capacity 16, pruned on rewind). `eliminate_incompatible_states()` looks up the historical record by `(obs_uid, put_tick)`, evaluates compatibility using historical availability, replays subsequent recorded crossings forward when still contiguous, and skips state mutation if an older crossing falls outside retained history instead of using current live availability.
4. **High — Priority ask escalation over weaker in-flight asks (`client/scripts/world/belt_v2_adapter.gd`):**
   - `_collect_asks()` now transmits immediately whenever `req_lvl > int(entry["level"])`, updating `_inflight_asks[key]` instead of suppressing a stronger recovery ask behind a weaker in-flight probe. `_clear_inflight_from_parts()` no longer lets `pc`/`pu` responses clear an outstanding level >= 4 full-read ask.
5. **High — Active `visually_equiv` integration (`client/native/belt_sim/src/lines_v2_split_pred.cpp`, `client/native/belt_sim/src/lines_v2_wire.cpp`):**
   - `classify_split_mode()` refreshes `S.pred.visually_equiv`; `schedule_next_audit()` extends audit intervals for verified visually-equivalent packed flowing sides; scheduled audits skip pushing `bre` asks and increment `checks_avoided` when live `check_visual_equivalence(S)` holds; and `OBS_CHECK` / `OBS_CHECK_EX` consults live `check_visual_equivalence(S)` when count, endpoints, and pack totals/mid-pos match.
6. **Medium — O(1) idle adaptive audit dispatch (`client/native/belt_sim/src/lines_v2.h`, `client/native/belt_sim/src/lines_v2_split_pred.cpp`, `client/native/belt_sim/src/lines_v2_wire.cpp`):**
   - Added `Engine::audit_heap_` min-heap + lazy invalidation (`mark_audit_heap_dirty()`, `collect_due_audits()`) so `observe()` skips audit work in O(1) when `top().tick > eng.tick()` instead of scanning all `eng.sides` on every update.
