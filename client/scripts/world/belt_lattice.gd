extends RefCounted
## --belt-draw-lattice: lanes the game has packed are drawn packed (owner's concession). Items on a belt
## sit 0.25 tile apart, so a lane full of one kind drawn as a row of that item every 0.25 tile, at any
## phase, has each of the game's items within 0.125 tile of one drawn: such a lane needs no simulated
## positions or ids, only "full, kind X". (tools: the lattice job's rescore of the every-tick capture at
## -62,-26: 97% of the game's items were on lanes full of one kind, and 96% of what the simulation
## missed was on them; docs/BELT-SIM-PLAN.md.)
##
## Which lanes: those the bridge's last read of the lane (`sl`) found full of one kind, while its drift
## checks (`pc`) after say it is still full (full: as many items as whole gaps fit in its length, every gap
## at most 66). A lane read with gaps or two kinds, or checked short, is drawn from the simulation again.
## Underground lines under the ground, loaders and other lanes keep the simulation's items.
##
## How: canonical simulation and record generation live in C++ (`BeltLatticeNative`). This script keeps
## the shared constants, static CLI switches, and distance-band math read by `belt_items.gd` and tests.

const ItemCards := preload("res://scripts/world/item_cards.gd")
const Switches := preload("res://scripts/switches.gd")

const GAP := 64
const CELLS := 4
const MASK := 2048
const MASK_TILE := 512
const MASK_GRID := 4
const MASK_TILES := 16
static var mask_tiled := true
## (--belt-draw-anti-blink=off): pc miss hysteresis (K=2) and held-mask hysteresis while BeltSim starved
## without a confirming empty pc/sl. Off: old behavior.
static var anti_blink := Switches.on("--belt-draw-anti-blink")
const FULL_MISS_K := 2
const SPLIT_MISS_K := 3
const SPLIT_GAP_SLACK := 10
## A drawn lattice whose phase is this far (1/256) off the simulation's front item, or whose speed
## differs, is made again.
const DRIFT := 24
## Checks in a row a new speed must be seen at before the lattice takes it.
const SPEED_CHECKS := 2
const UNFREEZE_CHECKS := 2
## Records hold this much below their item's lift, as the items' do (belt_items.gd LAYER_STEP).
const LAYER_STEP := 0.006
const LAYERS := 4
## Lanes longer than this (1/256) are never drawn as a lattice (a belt's lanes are at most 2 tiles; a
## message with another length is malformed: its slots and mask cells would run to millions).
const MAX_LENGTH := 1024
## Lanes are drawn when their middle is within the camera's view grown by VIEW_KEEP (tiles); that ground
## is planned again when the view leaves it.
const VIEW_KEEP := 12.0
## A drawn lattice's phase is checked against the simulation's every SLICES updates (a slice of the lanes
## each), and at once when the bridge reads or checks the lane.
const SLICES := 2
## As belt_items.gd's: a stack is at most this many, each copy above turned PILE_TURN more.
const MAX_STACK := 4
const PILE_TURN := 0.45
## Who a lattice's items are, and its runs' seeds, are kept modulo this (a float32 holds them exactly; the
## shader hashes only these bits: ItemCards.lattice_turn).
const IDS := 1 << 20

## --belt-draw-lattice=off: every lane drawn from the simulation (as before).
static var on := true
## On (the default; --belt-draw-lattice=sim: off): a straight lane's (and an underground's visible
## half's) lattice has the map's phase, a function of where its exit is and the tick alone (items at
## tau = v * t mod 64 along its way), so the lanes of a run agree whenever each was written and wherever
## the drawn clock is; curves and splitters keep the simulation's front item's phase.
static var world := true
## --belt-draw-lattice-world=all (the default; straight: as before): with `world`, a moving curve's or
## splitter's lattice takes the map's phase too, not the simulation's front item's.
static var world_all := true
## --belt-draw-lattice-standing=obs (the default; world: as before): a standing lattice (the simulation's
## front on the lane standing, or none there) takes its phase from the bridge's last read or check of the
## lane (its front item's position: `sl`, `pc`), not the map's (straight lanes) nor the simulation's front
## (others).
static var standing_obs := true
## --belt-draw-lattice-pile=off: every slot one item, whatever the lane's stacks (as the first cut: a bus
## of stacks of 4 drawn flat).
static var piles := true
## (unison) On (the default): every drawn lane's speed is checked against the simulation's every job,
## and a new speed is taken at once, so the lanes of a run that starts or stops moving all change in the
## same job the simulation's own records do.
static var unison := true
## (run_unison) On (the default; --belt-draw-lattice-run-unison=off: as before): contiguous same-item,
## same-speed drawn chains start/stop/flow-gate together in unison.
static var run_unison := true
## (stack_sim) On (the default; --belt-draw-lattice-stack=read: as before): a drawn lane's piles are as high as the
## simulation's items on it now (BeltSim.lane_fronts speed_of 4), so they travel with the items as a packed row moves
## on.
static var stack_sim := true
## (run_phase, BeltLatticeNative) On (the default; --belt-draw-lattice-phase=map: as before): a moving full lane fed by
## another moving at its speed takes that lane's phase carried over its length.
static var run_phase := true
## (lone_full, BeltLatticeNative) Off (the default; --belt-draw-lattice-lone=full: on, as before): a lane shorter
## than two gaps (a curve's inner lane, 106) is full only with two items, not one.
static var lone_full := false
## (settle) On (the default; --belt-draw-lattice-settle=off: as before): a standing lattice stays where it
## is while its lane closes a hole.
static var settle := true
## (settle) A standing lane takes a new speed after this many gaps' time of it.
const SETTLE_GAPS := 2
## (settle) A standing lane's hole closes this many ticks after the take when the lane's speed isn't known.
const HOLE_TICKS := 8
## (creep) --belt-draw-lattice-creep=on (off by default: as before; flow, below: by the net flow).
static var creep := false
const FLOW_ONE := 1024
const CREEP_TAU := 120
const CREEP_ON := 256
const CREEP_OFF := 102
const CREEP_RUN_GAPS := 4
## (creep_flow) --belt-draw-lattice-creep=flow (off by default; on: by the share above).
static var creep_flow := true
const FLOW_HIST := 16
const CREEP_FLOW_ON := 300
const CREEP_FLOW_OFF := 100
const NONE_TICKS := 30
const FLOW_GATE := 1000
const FLOW_GATE_TICKS := 120
## (creep_step) --belt-draw-lattice-creep=step (on by default; =off: standing as before).
static var creep_step := true
const STEP_BAL_TICKS := 90
## (--belt-draw-lattice-unfreeze, off by default) Replaces SETTLE_GAPS startup stall with UNFREEZE_CHECKS hysteresis
## and clears FLOW_GATE stall while keeping creep_step and speed-tier checks intact.
static var unfreeze := Switches.on("--belt-draw-lattice-unfreeze", false)
## --belt-draw-lattice-turns=slot: each slot keeps a turn of its own. On (the default): a turn per item.
static var item_turns := true
## (turn_id) --belt-draw-turn-id=old (as before). On (the default): each item turns by its simulation number.
static var turn_id := true
## (edge_shut) --belt-draw-edge-shut=off (as before). On (the default): an exit opens only where its items go on.
static var edge_shut := true
## (turn_id) The run seed every numbered item turns with (texel 2 y), the lattice's and the records' alike.
const TURN_RUN := 40503
## (turn_id) Ticks a lane moves in step before who its items are is checked against the simulation's.
const SEED_AFTER := 120
## (turn_id) How far (1/256) a lane at the map's phase (world) may be off the simulation's items for who they are to
## be told: clear of half a gap, where the nearest slot could be either.
const SEED_WL := 28
## (mask) --belt-draw-lattice-mask=ends (as before). On (the default): a standing lane's entry point a 64th inside.
static var mask_inner := true
## (mask_own) --belt-draw-lattice-mask=entry (as before, with mask_inner).
static var mask_own := true
## (mask_open) --belt-draw-lattice-open=off (as before).
static var mask_open := true
const OPEN_EXIT := 1
const OPEN_ENTRY := 2
## (mask_open) A lattice this far (1/256) or less off the simulation's phase keeps its ends' cells.
const OPEN_TOL := 4
## (handover) --belt-draw-handover=old (as before, with mask_open).
static var handover := true
## (handover) The slot hides this much (1/256) later at an exit, shows this much sooner at an entry.
const HAND_SLACK := 3
## (close) --belt-draw-lattice-close=off (as before).
static var close := true
const CLOSE_MORE := 4
## (sim_full) --belt-draw-lattice-sim-full=off (as before).
static var sim_full := true
const FED_GONE_TICKS := 1800
## (tail) --belt-draw-lattice-tail=off (as before).
static var tail := true
## (tail=stand) --belt-draw-lattice-tail=stand: native lattice only.
static var tail_stand := false
static var tail_log := false
const TAIL_NEED := 2 * GAP
## (start) --belt-draw-lattice-start=off (as before).
static var start := true
## (start) --belt-draw-lattice-start=stops (off by default).
static var start_stops := false
const RELEASE_TICKS := 120
## Intermediate Items-in-3D cap (`500..20000`) draws nearest full-band packed lanes in 3D up to the
## unified budget (--lattice-model-cap=off restores the binary all-3D-or-all-icon check).
static var model_cap_near := true
const BAND_STEP := ItemCards.BAND_STEP
const CAP_SLACK := 1.5
const CAP_EVERY := 30
const CAM_STEP := 2.0
const CAM_TURN := 0.996
const CAM_MARGIN := 3.0
const BAND_HYST := ItemCards.BAND_HYST_DEFAULT


static func _look_key(kk: int) -> int:
	return kk if kk < 0 else (kk % BAND_STEP)


static func _hash_u32(x: int) -> float:
	var h := (x ^ (x >> 16)) & 0xFFFFFFFF
	h = (h * 0x45d9f3b) & 0xFFFFFFFF
	h = (h ^ (h >> 16)) & 0xFFFFFFFF
	return float(h & 0xFFFF) / 65536.0


static func band_for_dist(id: int, d: float, d1: float, d2: float, jit: Vector2, cur_band: int) -> int:
	if d2 <= 0.0:
		return 2
	if not is_finite(d1):
		return 0
	var hyst := ItemCards.band_hyst
	var j := _hash_u32(id) - 0.5
	var t2 := (d2 + j * jit.y) if is_finite(d2) else INF
	if d1 <= 0.0:
		if cur_band < 1:
			return 1 if d < t2 else 2
		if cur_band == 1:
			return 2 if is_finite(t2) and d >= t2 + hyst else 1
		return 1 if is_finite(t2) and d < t2 - hyst else 2
	var t1 := d1 + j * jit.x
	if cur_band < 0:
		return 0 if d < t1 else (1 if d < t2 else 2)
	if cur_band == 0:
		if d < t1 + hyst:
			return 0
		return 1 if d < t2 else 2
	if cur_band == 1:
		if d < t1 - hyst:
			return 0
		if is_finite(t2) and d >= t2 + hyst:
			return 2
		return 1
	if d < t1 - hyst:
		return 0
	if is_finite(t2) and d < t2 - hyst:
		return 1
	return 2
