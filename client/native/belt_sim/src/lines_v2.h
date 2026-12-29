#pragma once
// The Lines engine ("v2", the belt redesign: PROGRESS.md#belt-v2-core): belt items as the game keeps
// them. A line is a whole run of pieces (belts, curves, undergrounds) moved as one; its items are front first,
// each with the gap to the item in front; neighbouring items that move alike are one block with one place.
// Pure C++ (no Godot types), GPL-3.0 like the rest of Zenith. Beside v1 (belt_sim_native.*): nothing shared.
//
// Units: 1/256 tile. A position is the distance from the line's front end (items leave at 0). GAP = 64.
// Ticks: an event stamped T is part of the game's state at tick T: it is applied after the lines are stepped
// to T and before T+1's step ("before that tick's step" counted from the step that leaves T). Front
// observations (EV_FRONT) are the one kind used inside a step: they say what the game did at a line's end
// during the step to T (a sink taking, an observed port letting an item go).
//
// The step is the measured walk (docs/BELT-DETERMINISM.md section 1, tools/belt_live/model.py step_seg),
// item for item, done on blocks: inside a block every item keeps its offset, so a full line (one block) moving
// or standing changes one number. A block is split only where the walk's remainder changes inside it, and
// neighbours that moved alike are joined again after the step.
//
// M2 (art-src/alt/runs/belt-next/M2-PLAN.md section 2): splitters and side-loads predicted by the measured rules
// (docs/BELT-DETERMINISM.md, docs/belt-v2/G3.md): a splitter side keeps two bits (next output, last input) and its
// settings, a side-load nothing. A crossing or a join is one conserving move of one item (transfer()): the input's
// front block loses its lead, the output's back block grows by one, no other item is written. Corrections from the
// wire are fates ("item X takes output h") and holds ("input h's front may not cross in [from, until]"): plain
// functions of time kept outside the undo log, put in through the rewind window and replayed by the walk. A port
// with no junction record (Engine::set_junctions) stays "observed" as in M1.

#include <mutex>
#include <memory>
#include <atomic>
#include <climits>
#include <cstdint>
#include <functional>
#include <map>
#include <queue>
#include <unordered_map>
#include <utility>
#include <vector>

#include "flat_map64.h"
#include "lines_v2_split_pred.h"

// (M2 integration) the engine carries the junction rules the wire calls (lines_v2_wire_calls.h)
#define LINES_V2_M2_ENGINE 1

namespace lines_v2 {

constexpr int32_t GAP = 64;
constexpr int32_t DRAIN_SEEN = 40; // a draining loader takes the item the tick after it is seen this close to the end

enum EndKind : uint8_t {
	END_DEAD = 0,     // items stop at the end
	END_SINK = 1,     // observed with the front item's place (a loader into a chest, a cut out of what is loaded);
	                  // between observations its front lets items go (Line::sink_free) or holds them
	END_OBSERVED = 2, // observed: items leave only when a front observation says so (M2: splitter input, side-load)
	END_NEXT = 3,     // hands over into the line after it (set by the stitching, not by the caller)
	END_SPLIT = 4,    // the line's front piece is a splitter input (a SplitSide names it; else as END_OBSERVED)
	END_SIDE = 5,     // the line's front side-loads onto another line (a SideJoin names it; else as END_OBSERVED)
};

// A splitter input's line ends this far into its outputs (M2-PLAN 0.1: input pieces 179 long, outputs 128).
constexpr int32_t SPLIT_IN = 51;

// How a junction (a splitter side or a side-load) decides.
enum SideMode : uint8_t {
	MODE_RULE = 0,     // predicted by the measured rule
	MODE_UNSURE = 1,   // predicted by a rule known to miss sometimes (output priority without a filter): a mark only
	MODE_OBSERVED = 2, // never predicted: items cross only by a fate
	MODE_UG_IN = 3,    // (--belt-v2-ug-join) a side join onto an underground entrance's visible half: predicted (join_side)
	MODE_UG_OUT = 4,   // the same onto an exit's
};

// Why an item changed line (the ledgers' columns).
enum Cause : uint8_t {
	CAUSE_HAND = 0,  // line into line (END_NEXT)
	CAUSE_CROSS = 1, // a splitter crossing
	CAUSE_JOIN = 2,  // a side-load
	CAUSE_BACK = 3,  // a send-back the rewind could not do (M2-PLAN 4.5)
};

// A correction at a junction for one item (M2-PLAN 2.4): a function of time, outside the undo log.
struct Fate {
	uint64_t uid = 0;
	int8_t out = -1;        // the output half it takes (0 / 1); -1 any (the rule's); ignored at a side-load
	int64_t not_before = 0; // it may not cross at or before this tick (0 none)
	int64_t at = -1;        // from this tick on it crosses as soon as there is room (an output-priority side's wait
	                        // clauses skipped); -1 none (the rule's own tick)
	int64_t expire = 0;     // forgotten after this tick (0: max(at, not_before) + the window)
};

// The front item of an input (or a side line) may not cross in [from, until]; until = INT64_MAX: open.
struct Hold {
	int64_t from = 0;
	int64_t until = INT64_MAX;
	// (hold_front_only) the front item the game's row named standing (0: any); the hold stands only while the engine's
	// front is that item, so an engine still holding the item the game crossed is not held behind the next row
	uint64_t front = 0;
};

// One junction record as the adapter sends it (BeltLinesNative.set_junctions, M2-PLAN 5.2).
struct Junction {
	uint8_t type = 1; // 1 a splitter side, 2 a side-load
	// type 1
	int64_t unit = 0;
	uint8_t side = 0;
	int64_t in_key[2] = { -1, -1 };  // input piece of half 0 / 1 (lane keys unit * 8 + 1 + side, + 3 + side)
	int64_t out_key[2] = { -1, -1 }; // output piece of half 0 / 1 (unit * 8 + 5 + side, + 7 + side)
	int8_t in_prio = -1, out_prio = -1; // the half (0 left, 1 right), -1 none
	int32_t filter = 0;                 // item id (kind), 0 none
	uint8_t mode = MODE_RULE;
	// type 2
	int64_t side_key = -1; // the side line's front piece
	int64_t main_key = -1; // the piece it joins
	int32_t n = 0;         // N: the place in main_key's piece level with the side lane's end
	int32_t limit = 63;
};

enum Shape : uint8_t {
	SHAPE_STRAIGHT = 0,
	SHAPE_CURVE = 1,
	SHAPE_HIDDEN = 2, // an underground's hidden part
	SHAPE_SPLITTER = 3,
	SHAPE_LOADER = 4,
	SHAPE_OTHER = 5,
};

enum EventKind : uint8_t {
	EV_PUT = 0,       // item appears at (piece, place)
	EV_TAKE = 1,      // item uid leaves (wherever it is)
	EV_TAKE_RULE = 2, // the hindmost item on the piece as it stood the tick before (an inserter's take)
	                  // (--belt-v2-predict-takes) item_kind != 0: only items of that kind; uids: more piece keys tried in
	                  // order when the piece has none; stack: how many items (stacks counted) it takes
	EV_FRONT = 3,     // front observation for the step to T (see FrontMode)
	EV_REBUILD = 4,   // the line holding the piece is made again from a snapshot
	EV_SINK = 5,      // the line holding the piece: its END_SINK front lets items go (mode 1) or holds them (mode 0);
	                  // (edge flow, --belt-v2-edge-flow) mode 2: lets go `amount` of front travel and then holds, the
	                  // line's front piece only (Line::sink_budget; amount 0: held where it stands)
	EV_RENAME = 6,    // uids[0] (a filling loader's put the engine made) is the game's uids[1]: renamed in place
	EV_NAMED = 7,     // uids[0] (a drill's put the engine made) is the game's uids[1] at (piece, pos) on this tick: renamed
	                  // when ours is there, else ours (and a copy of uids[1] elsewhere on the line) taken and uids[1] put
	                  // there (--belt-v2-drill-fix=place)
	EV_SHIFT = 8,     // (M2 P3) the items of the piece's line from line place (piece's off + pos) back move by `amount`
	                  // (> 0 towards the back), whole: one number a block, nothing ahead written
	EV_PIECE_SET = 9, // (M2 P3) the piece's items become `snap` (pos in the piece); no other piece of the line written
	EV_RELABEL = 10,  // (M2 D2) uids[0] takes the id uids[1]; an item already carrying uids[1] (same kind and stack)
	                  // takes uids[0] (a swap). Nothing moves.
	EV_SIDE_BITS = 11, // (M2) splitter side `piece` (side_key = unit * 2 + (side & 1)) gets out_turn = pos,
	                   // last_in = stack, taught = amount != 0 (mode == 1: set taught only without overwriting bits)
	EV_STOP = 12,      // (M5) circuit-off or Aquilo frozen: Piece::stopped = (amount != 0), applied in apply_after
	EV_EXT_CLEAR = 13, // clear Piece::unread_ext when first OBS_READ arrives for an unread sink extension
};

// EV_PUT's mode: PUT_PLAIN inserts at the place as told (a gap under 64 is fine, the walk opens it); PUT_RULE is a
// drill's put by the game's rules (belt_sim.gd pred_put_at): a spot within 64 of the item in front is taken, the item
// goes 64 behind it (and on past any it then reaches); no room left on the piece: the put waits, tried again each
// tick (places[0] the ticks it may still wait); an item already on the line (or the one it runs into) is not put again.
// PUT_ONCE (--belt-v2-hand-puts=once: an inserter's put from `ie`) inserts at the place as told unless the item is on the
// line already (or the one it runs into): a read that came first placed it, so it is not put twice.
enum PutMode : uint8_t {
	PUT_PLAIN = 0,
	PUT_RULE = 1,
	PUT_ONCE = 2,
	PUT_WIRE = 3,   // correction may relocate only the owner observed when it was journaled
	PUT_RETURN = 4, // undo a specific crossing only while the input can still accept it
};
constexpr int32_t PUT_WAIT_MAX = 60;

// A uid the engine made for a filling loader's put (Engine::fill_loaders): the game's own are below this bit. Under
// 2^52 so a double (the drawing's item lists, GDScript floats) holds it exactly.
constexpr uint64_t PROVISIONAL = uint64_t(1) << 51;
// Disjoint provisional sub-ranges under 2^52 (PROVISIONAL bit 51 always set):
//   fill_loaders: bit50=0, bits 24..49 hash, bits 0..23 tick
//   PROV_DRILL:   bit51|bit50, bits 49..46=0, bits 24..45 id, bits 0..23 pt
//   PROV_HSW:     bit51|bit49, bit50=0, low bits counter
//   PROV_ZDROP:   bit51|bit48, bit50=0, bit49=0, bits 0..23 counter
//   PROV_TEMP:    bit51|bit50|bit49, bits 48..24=0, bits 0..23 counter
constexpr uint64_t PROV_TEMP = PROVISIONAL | (uint64_t(1) << 50) | (uint64_t(1) << 49);
inline bool provisional(uint64_t uid) { return (uid & PROVISIONAL) != 0; }
inline bool is_auth_uid(uint64_t uid) { return uid > 0 && !provisional(uid); }

// EV_TAKE's mode: TAKE_GLOBAL removes uid from its hint line or anywhere in the engine (authoritative external take);
// TAKE_LOCAL removes uid ONLY from e.piece's line (reconciliation take, never falling back to global find_uid on replay).
// EV_TAKE_RULE's mode: TAKE_HAND an inserter's pick by the hand (--belt-v2-predict-takes; item_kind, uids, stack used).
constexpr uint8_t TAKE_GLOBAL = 0;
constexpr uint8_t TAKE_HAND = 1;
// A pick known to within more ticks than this is not taken on its tick at all: the lane's next read has it.
constexpr int64_t HAND_WITHIN_MAX = 2;
constexpr uint8_t TAKE_LOCAL = 2;

// SnapItem::flags bits: SNAP_OBSERVED marks an item directly observed on this piece/line (not a carry-over from line_all).
constexpr uint8_t SNAP_OBSERVED = 1;

enum FrontMode : uint8_t {
	FRONT_GONE = 0,    // uids that left the line in the step: removed at the front, then anywhere left
	FRONT_PRESENT = 1, // the game's items on the line after the step (uid, place): a front item not among them
	                   // left, the first that is takes its place (model.py's sink)
};

struct Piece {
	int64_t key = 0;
	int32_t length = 256;
	int32_t speed = 8;
	int64_t next_key = -1; // the piece whose back this piece's front runs into, -1 none
	uint8_t end = END_DEAD; // what this piece's front is when it is a line's front and has no next
	uint8_t shape = SHAPE_STRAIGHT;
	bool stopped = false;   // (M5) circuit-disabled or Aquilo-frozen
	bool unread_ext = false; // new unread front extension barrier behind held sink
	int32_t ext_wall = 0;    // stopping offset (0..GAP-1) behind unread extension piece
	// set by the stitching:
	int32_t line = -1;
	int32_t off = 0; // distance from the line's front end to this piece's front end
	int64_t touched = -1; // tick whose undo record holds this piece's stopped before that tick's EV_STOP
};

// Bridge lane group (`bs.lg`, front first): decoded once per group in C++ for O(1) HRUN verification and V1 skip.
struct GroupDef {
	int64_t gid = 0;
	uint8_t flags = 0;
	int64_t tick = -1;
	std::vector<int64_t> keys; // front first
	bool v2_all = false;
};

struct Item {
	uint64_t uid = 0;
	int32_t kind = 0;
	int32_t stack = 1;
	int32_t gap = 0;       // to the item in front; kept for items inside a block (a block's lead uses its place)
	int32_t observed_gap = 0; // short interval measured within a full straight piece
	int64_t put_tick = -1; // the tick another line handed it over (it has moved that tick)
	int32_t from_line = -1; // (M2) the line that gave it (a send-back's port), -1 none
	int64_t spoil_tick = 0; // (M5) Factorio spoil tick (0: does not spoil; spoils after movement on tick spoil_tick + 1)
};

struct Block {
	int32_t start = 0;  // index into Line::items
	int32_t count = 0;
	int32_t place = 0;  // the lead item's distance from the line's front end: the one number
	int32_t extent = 0; // last item's place - lead's place
	int32_t n_gt = 0;   // inner gaps over GAP
	int32_t n_lt = 0;   // inner gaps under GAP
};

struct Ledger {
	int64_t in_put = 0, in_hand = 0, in_rebuild = 0;
	int64_t out_take = 0, out_hand = 0, out_front = 0, out_rebuild = 0;
	// (M2) splitter crossings, side-loads, send-backs the rewind could not do (M2-PLAN 4.5)
	int64_t in_cross = 0, out_cross = 0, in_join = 0, out_join = 0, in_back = 0, out_back = 0;
	int64_t out_spoil = 0; // (M5) trigger-spoil items vanished on spoil_step
	int64_t expected() const {
		return in_put + in_hand + in_rebuild + in_cross + in_join + in_back - out_take - out_hand - out_front - out_rebuild -
				out_cross - out_join - out_back - out_spoil;
	}
};

struct Line {
	int32_t id = 0;
	int32_t speed = 8;
	int32_t length = 0;
	uint8_t end = END_DEAD;
	int32_t next_line = -1;
	std::vector<int32_t> pieces; // indices into Engine::pieces, front first
	std::vector<Item> items;     // front first from `head`
	int32_t head = 0;
	std::vector<Block> blocks;   // front first
	std::vector<int32_t> feeders; // lines handing over into this one
	Ledger ledger;
	bool awake = true;
	int64_t touched = -1; // the tick whose undo record holds this line's state before that tick's changes
	// END_SINK: with no front observation for a tick, the front item leaves once it reaches the end (true: what the
	// sink takes flows, as a lane leading out into a moving belt) or waits there (false); EV_SINK sets it.
	bool sink_free = true;
	// (edge flow, EV_SINK mode 2) with sink_free: how far the front may still go (1/256 tile, the bridge's `ef` measure:
	// the front item's advance a tick; an item leaving at the end costs its place + 1, the next then the front); -1 none
	// (free as before). In the undo log with sink_free.
	int32_t sink_budget = -1;
	// (M2 bus round, the wire's BUS_SINK_KEEP) held and standing still: while the sink is held, its front item doesn't walk
	// to the end either (a lane at the loaded area's edge stands where the game's next belt holds it); set by
	// Wire::rebuild_keep, never in the undo log (it acts only while sink_free, which is, is false)
	bool stand_still = false;
	// (--belt-v2-sink-wall) held sink stopping place (0..63, 1/256 tile): when > 0, front stops here instead of creeping to 0
	int32_t sink_wall = 0;
	int32_t ord_pos = 0;  // place in Engine::order
	// (Engine::fill_loaders) the line's back piece is a filling loader onto belts of its speed: it puts by the game's
	// measured rule (docs/BELT-DETERMINISM.md section 11) the kind of the line's hindmost item (fill_kind: the last)
	bool fill = false;
	bool sink_loader = false; // (END_SINK) front piece is a SHAPE_LOADER (not a view-boundary bus exit)
	int32_t fill_kind = -1;
	// (M2) END_SPLIT: index into Engine::sides and the input half; END_SIDE: index into Engine::joins. -1 none.
	int32_t jn = -1;
	uint8_t jn_half = 0;
	// (M2 P7) lines woken when this one changes: its feeders, both inputs of every side it is an output of, the other
	// input of its own side, the side lines joining it
	std::vector<int32_t> wakes;
	// (M2) every line joined to this one through a junction, both ways (the drawing's re-lay spreads along these as
	// along next_line / feeders)
	std::vector<int32_t> jlinks;
	int64_t born = -1;         // (M2 P1) made (or made again) on this tick
	int64_t unsure_until = -1; // (M2 2.6) low certainty until this tick (an extra-step case, a contested join, a fate)
	int64_t set_tick = -1;     // (M2 P3) the last tick a rebuild or a piece set wrote this line: a fate never replays past it
	// scratch of the tick being stepped (never saved; Engine::serial_ numbers the steps so a replay is never confused)
	int64_t step_serial = -1;
	int32_t tail_old = INT32_MIN; // the hindmost place before this step (INT32_MIN: none)
	int32_t stopped_count = 0;    // (M5) count of pieces on this line with stopped == true
	int32_t unread_ext_count = 0; // count of pieces on this line with unread_ext == true
	int64_t next_spoil = INT64_MAX; // (M5) earliest spoil_tick + 1 among items on this line (INT64_MAX: none)
	BackpressureState bp;
	mutable bool homog_valid_ = false;
	mutable bool homog_ok_ = false;
	mutable bool homog_has_ = false;
	mutable int32_t homog_kind_ = 0;
	mutable int32_t homog_stack_ = 1;
	int32_t count() const { return int32_t(items.size()) - head; }
};

// A splitter filter with a quality rule (--split-filters, hello `sf`): the junction's `filter` is then the item id (0:
// any item) in the low 20 bits and above them a mask of the qualities it matches, bit i the welcome's `sfq`[i]. A plain
// filter is the item id alone (mask 0), whatever the item's quality, as before.
constexpr int32_t FILTER_ID_MASK = 0xFFFFF;
constexpr int FILTER_QUALITY_SHIFT = 20;

// Items' qualities above normal (`qu`), by id; written as packets are read, read at crossings (the worker's too).
struct QualityBook {
	std::mutex mx;
	std::unordered_map<uint64_t, uint8_t> of;
};

// One lane side of one splitter (M2-PLAN 2.1): halves 0 (lines 1-2 in, 5-6 out) and 1 (3-4 in, 7-8 out).
struct SplitSide {
	int64_t unit = 0;
	uint8_t side = 0;
	int64_t in_key[2] = { -1, -1 }, out_key[2] = { -1, -1 };
	int32_t in_line[2] = { -1, -1 };  // lines whose front piece is input half 0 / 1 (END_SPLIT)
	int32_t out_line[2] = { -1, -1 }; // lines whose back piece is output half 0 / 1
	// settings (lm `extra`; a change never resets the bits)
	int8_t in_prio = -1, out_prio = -1;
	int32_t filter = 0;
	uint8_t mode = MODE_RULE;
	// state, in the undo log (Engine::touch_side)
	int8_t out_turn = 1, last_in = 1; // reset: the next item is meant for the right output, the left input goes first
	bool taught = false;
	int64_t touched = -1;
	uint64_t packed_front[2] = { 0, 0 }; // latest packed front item UID per input half (undone via SideSave)
	uint64_t front_removed[2] = { 0, 0 }; // held front UID physically removed by take/spoil (undone via SideSave)
	// scratch for the tick being stepped (never saved)
	int64_t stepped = -1; // Engine::serial_ of the step that stepped this side's inputs
	int8_t first = 0;     // the input stepped first in it
	bool ps_moved = false; // the priority output's hindmost item moved in it
	// counters (not undone: what the wire and the readout look at)
	int64_t crossings = 0, fates_applied = 0, holds_applied = 0, last_fate_tick = -1;
	// corrections: plain functions of time, not in the undo log, pruned behind the window
	std::vector<Fate> fates;
	std::vector<Hold> holds[2];
	SplitPredState pred;
};

// One side-load (M2-PLAN 2.1): a side line's front joins the main line at N (from the joined piece's front).
struct SideJoin {
	int64_t side_key = -1, main_key = -1;
	int32_t side_line = -1;  // END_SIDE
	int32_t main_line = -1, main_piece = -1; // the piece joined (index into Engine::pieces)
	int32_t n = 0;
	int32_t limit = 63;
	uint8_t mode = MODE_RULE;
	int64_t joins = 0, fates_applied = 0, holds_applied = 0, contested = 0;
	int64_t serial = -1;  // scratch: the step this side line last joined or waited in
	int32_t last_p = 0;   // and where (a join), or INT32_MIN (a wait at its end)
	std::vector<Fate> fates;
	std::vector<Hold> holds;
};

struct SnapItem {
	int64_t piece = 0; // piece key
	int32_t pos = 0;   // in the piece, 0 = its front
	uint64_t uid = 0;
	int32_t kind = 0;
	int32_t stack = 1;
	int64_t spoil_tick = 0;
	int32_t observed_gap = 0;
	int64_t put_tick = -1;
	int32_t from_line = -1;
	uint8_t flags = 0;
};

struct SpoilProto {
	int32_t result = 0;     // resulting item kind id (0 if trigger-vanish or none)
	bool trigger = false;   // true: spoil_to_trigger_result (item vanishes)
	int32_t next_ticks = 0; // spoil lifetime of result item if result also spoils (0 otherwise)
};

enum EventFlags : uint8_t {
	EVF_NONE = 0,
	EVF_WIRE = 1, // emitted by Wire observer/reconciler (pruned when touching patched/stolen/fresh lines)
};

struct Event {
	int64_t tick = 0;
	uint8_t kind = EV_PUT;
	uint8_t mode = FRONT_GONE;
	uint8_t flags = EVF_NONE;
	bool require_space = true; // capture the existing no-stack policy for PUT_RETURN replay
	bool packed_permutation = false; // EV_REBUILD carries a slot permutation over live packed items
	int64_t piece = 0;
	int32_t pos = 0;
	uint64_t uid = 0;
	int32_t item_kind = 0;
	int32_t stack = 1;
	int32_t amount = 0;             // EV_SHIFT / EV_STOP / PUT_RETURN age; TAKE_HAND: it may have been that many ticks earlier
	int64_t spoil_tick = 0;         // EV_PUT / EV_NAMED
	std::vector<uint64_t> uids;     // EV_FRONT gone: uids; present: uid, place in line pairs flattened as uid list
	std::vector<int64_t> snap_pieces; // EV_REBUILD: pre-patch piece-key domain
	std::vector<int32_t> places;    // EV_FRONT present: line places, one per uid
	std::vector<SnapItem> snap;     // EV_REBUILD, EV_PIECE_SET
	// (scoped replay) the lines its last application wrote besides its piece's (-1 none; hit1 -3: more than two)
	mutable int32_t hit0 = -1, hit1 = -1;
	int64_t source_piece = -1; // PUT_WIRE / PUT_RETURN, -1 means no previous owner
};

struct Stats {
	int64_t ticks = 0;
	int64_t lines_stepped = 0;
	int64_t lines_asleep = 0;
	int64_t blocks_visited = 0;
	int64_t splits = 0;
	int64_t joins = 0;
	int64_t handovers = 0;
	int64_t rewinds = 0;
	// (--belt-v2-scoped-replay) late events put in or taken back through a replay of their line's group only; the
	// lines those replays stepped; tries that fell back to the whole engine (an event of the window with no line, an
	// id write in a tick, or a replay that wrote a line outside the group)
	int64_t scoped_replays = 0, scoped_lines = 0, scoped_fallbacks = 0;
	int64_t scoped_fb_ids = 0, scoped_fb_event = 0, scoped_fb_big = 0; // fell back: an id write, an event with no line, a big group
	int64_t rewound_ticks = 0;
	// the lowest tick a rewind went back to since BeltLinesDrawNative's capture last took it (INT64_MAX none): the
	// tick the drawing's tables are right up to (rewound_ticks is a sum over every rewind of an update, far deeper)
	int64_t rewind_low = INT64_MAX;
	int64_t late_refused = 0;
	int64_t hand_takes_unsure = 0; // (--belt-v2-take-side) of those to none: the hand's own lane has the kind just beside the belt
	int64_t hand_takes_part = 0;   // (--belt-v2-take-part) stacks a hand took a part of
	int64_t hand_takes = 0, hand_takes_none = 0; // (--belt-v2-predict-takes) inserters' picks resolved to an item / to none
	int64_t named_same = 0, named_moved = 0; // EV_NAMED: ours where the game's was, moved to its place
	// (M2)
	int64_t crossings = 0, side_joins = 0;
	int64_t fates = 0, holds = 0, holds_ended = 0, fates_refused = 0, holds_refused = 0;
	int64_t trickle_crossed = 0, trickle_refused = 0; // (--belt-v2-hold-trickle)
	int64_t fate_past_hold = 0, fate_past_hint = 0; // (--belt-v2-fate-past-hold) all / a hint's
	int64_t sendbacks = 0, relabels = 0, relabels_refused = 0, shifts = 0, piece_sets = 0;
	int64_t order_cycles = 0, join_contested = 0, extra_step_unsure = 0;
	// (M2 step 6, patch()) lines made again / kept as they were / ids left unused, patches done, whole rebuilds it fell back to,
	// ids taken from untouched lines by fresh reads, fresh pieces set on untouched lines
	int64_t patches = 0, patch_made = 0, patch_kept = 0, patch_freed = 0, patch_fallbacks = 0, patch_steals = 0, patch_sets = 0, step_us = 0, step_ticks = 0;
	int64_t ph_us[12] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}; // patch phases: build, fresh sets, resolve_junctions, make_order, make_wakes, wake/tail
	// (round 14 profile) step_to's time: forward past the highest tick reached, scoped replays, whole-engine replays by
	// the cause of their rewind (Engine::RW_*), and rewind()'s own time; rewinds and rewound ticks by cause
	int64_t fwd_us = 0, scoped_us = 0, rewind_us = 0;
	int64_t ssaves_dropped = 0; // (map-zoom crash) side saves in the rewind window dropped as their side went
	int64_t scoped_relabel_kept = 0;
	int64_t grp_uid_builds = 0, grp_uid_absent = 0, grp_uid_differ = 0; // (group_uids)
	int64_t scans = 0, scans_none = 0, scan_us = 0, uid_unindexed = 0;
	int64_t scan_site[8] = {0}; // (round 14 profile) scans by caller: 0 other, 1 piece_set, 2 take, 3 fate, 4 relabel from, 5 relabel to, 6 patch fresh // (round 14 profile) find_uid's every-line scans, those finding nothing, their time
	int64_t rl_diag[16] = {0}; // (round 14 profile) relabels in scoped replays: +1 la outside, +2 lb outside, +4 hit1 -1, +8 no lb
	int64_t broken_by[16] = {0}; // (round 14 profile) scoped replays broken: [0] no event, [1 + kind] by the event applied, [14] sides
	int64_t broken_rel[4] = {0}; // the outside line: [0] next of a group line, [1] feeder, [2] other
	int64_t rp_us[10] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, rw_n[10] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, rw_ticks[10] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
	int64_t spoils_transformed = 0, spoils_vanished = 0;
	int64_t invariant_checks = 0, invariant_violations = 0;
	int64_t hold_uid_mismatch_held = 0;
	int64_t patch_events_pruned = 0;
};

class Engine {
public:
	// (round 14 profile) why the engine was rewound: set by the caller before rewind(), the replay's step_to counted under it
	enum { RW_OTHER = 0, RW_ADD = 1, RW_REMOVE = 2, RW_BATCH = 3, RW_SCOPE_FB = 4, RW_REPLAY = 5, RW_OBS = 6, RW_EVIDENCE = 7, RW_SINK = 8, RW_SCOPED = 9 };
	int32_t rw_cause = RW_OTHER;
	int32_t rp_cause_ = RW_OTHER;
	int64_t hi_tick_ = 0;
	int64_t step_target_ = INT64_MIN;
	std::vector<Piece> pieces;
	std::vector<Line> lines;
	std::vector<int32_t> order; // lines in stepping order (a line after the lines it hands over into, joins, splits into)
	std::vector<SplitSide> sides; // (M2) splitter sides (set_junctions)
	std::shared_ptr<QualityBook> quality_book = std::make_shared<QualityBook>();
	static uint8_t normal_quality; // index of "normal" in the welcome's `sfq`
	// Whether a splitter side's filter (nonzero) takes this item.
	bool filter_takes(int32_t filter, int32_t kind, uint64_t uid) const {
		const int32_t mask = filter >> FILTER_QUALITY_SHIFT;
		if (mask == 0) {
			return kind == filter;
		}
		const int32_t id = filter & FILTER_ID_MASK;
		if (id != 0 && kind != id) {
			return false;
		}
		uint8_t q = normal_quality;
		{
			std::lock_guard<std::mutex> lk(quality_book->mx);
			const auto it = quality_book->of.find(uid);
			if (it != quality_book->of.end()) {
				q = it->second;
			}
		}
		return q < 32 && ((mask >> q) & 1) != 0;
	}
	std::vector<SideJoin> joins;  // (M2) side-loads (set_junctions)
	std::unordered_map<int32_t, SpoilProto> spoil_protos; // (M5) item kind -> spoil transformation metadata
	Stats stats;
	DetSplitConfig det_cfg;
	uint32_t bp_visit_gen_ = 1;
	int64_t topo_gen_ = 0;
	std::vector<int64_t> bp_verify_asks_;
	int64_t topo_gen() const { return topo_gen_; }
	void set_spoil_protos(const std::unordered_map<int32_t, SpoilProto> &m) { spoil_protos = m; }
	// (--belt-v2-outprio=simple) an output-priority side's second output by G3's two-clause rule instead of the refined
	// one (M2-PLAN 2.2 step 4)
	static bool outprio_simple;
	// (--belt-v2-patch-prune, --belt-v2-hold-mismatch, --belt-v2-return-preflight) Agent B invariants
	static bool patch_prune;
	static bool patch_prune_piece_local;
	static bool hold_mismatch;
	static bool return_preflight;
	bool wire_events = false; // true while Wire::observe is executing so relabels inherit EVF_WIRE

	// Where a line ends between a piece and the next one it runs into. THE one place this is decided: two belt
	// tiers in one run and the loop cut are not measured yet, so by default a tier change cuts (the
	// two lines hand over), and a loop is cut at its lowest-keyed piece (stitch()). Across a cut the front item keeps
	// 64 behind the next line's hindmost item (next_room(); the owner's bus recording, tier changes).
	static bool line_ends_between(const Piece &front_piece, const Piece &next_piece);
	// Whether a ring's cut lets its front run on into its back (true) or holds it as a line end (false).
	static bool ring_runs_on();
	// Where an item crossing a ring's cut lands: the game's seam rule (the leftover step twice, capped 64 behind the
	// item ahead); `walked` the plain walk's place. ring_seam = false: the plain walk (as before; --belt-v2-ring-seam=off).
	static int32_t ring_seam_place(int32_t length, int32_t nw, int32_t hind, int32_t speed, int32_t walked);
	static bool ring_seam;
	// Where an item lands past a join of two speeds (lines_v2.cpp; tier_join = false: the leftover as is, before;
	// --belt-v2-tier-join=off).
	static int32_t tier_join_overflow(int32_t nw, int32_t from_speed, int32_t to_speed);
	static bool tier_join;
	// Filling loaders (a line whose back piece is SHAPE_LOADER, fed by nothing, onto belts of its speed) put an item
	// each time the game's would (docs/BELT-DETERMINISM.md section 11: the newest item on its lane at 56 or less ->
	// one at that + 64, at most 120 of 128), after the lines' step, with a PROVISIONAL uid the reads rename
	// (EV_RENAME). false: items come onto such a line only from reads (before; --belt-v2-fill=off).
	static bool fill_loaders;
	// (round 13, --belt-v2-skip-empty) step_to on an engine with no lines, events or wakes jumps to two rewind windows
	// short of its target instead of stepping every tick (false: every tick, before)
	static bool skip_empty;
	// (round 14, --belt-v2-scoped-relabel) see Engine::apply EV_RELABEL; false: such a replay is broken and the whole
	// engine replayed (before)
	static bool scoped_relabel;
	// (round 14, --belt-v2-scoped-junctions) a fate's or hold's replay is a scoped replay of its junction's group when
	// it can be (Engine::replay_from); false: the whole engine (before)
	static bool scoped_junctions;
	// (round 14, --belt-v2-scoped-events) the drill schedule's batched puts replay per line group (add_events_grouped)
	// and the wire's sink holds go through add_event_in / remove_event_in; false: whole-engine rewinds (before)
	static bool scoped_events;
	// (--belt-v2-sched-order) drill schedule ordering and retry cancellation: batched puts flush before EV_NAMED /
	// EV_RENAME / EV_TAKE, future rename/take queue on their tick, and PUT_RULE retries order before and are cancelled or
	// renamed by them; false: legacy deferred puts and immediate apply_now (before)
	static bool sched_order;
	// (--belt-v2-take-order=old|game, default old) game: a take by the rule (EV_TAKE_RULE: a hand's, take_rule()) picks its
	// item after the tick's belt walk, as the game does (docs/belt-v2/G4.md 3.1, "post-step": an item that rolled onto the
	// belt this tick can be the one taken); old: from the belt as it stood the tick before
	static bool take_after_walk;
	bool take_sure = true; // (--belt-v2-take-side) a hand's take goes to the other lane only when its own surely has none
	bool take_part = true; // (--belt-v2-take-part) a hand with room for a part of a stack leaves the rest on the belt; false: the whole stack goes
	// (round 14, --belt-v2-scoped-order) a scoped replay's ticks walk only its group's lines (in stepping order, and by id
	// for filling loaders) instead of every line checked against the mask; false: every line (before)
	static bool scoped_order;
	// (round 14, --belt-v2-uid-absent=scan|skip|verify) find_uid for an id with no index entry: scan every line (0,
	// before), none (1: a rewind re-adds restored items' entries), or scan and count the ids skip would miss (2)
	static int uid_absent_mode;
	// (--belt-v2-check-invariants=off|count|assert, Diagnostic) runtime invariant checker mode (0 off, 1 count, 2 assert)
	static int check_invariants_mode;
	// (--belt-v2-strict-owner=on|off, Compatibility, default on) strict single-owner index + temp_back fallback
	static bool strict_owner;
	static bool temp_back_off;
	// (v2-worker-cost, --belt-v2-group-uids=off) in_group_uid's "on none of the group's lines" answered from a sorted
	// list of the ids on the group's lines, taken once and kept while nothing can put a new id on a line (uid_add_seq_);
	// an id the list has is looked for line by line as before. false: every miss scans the group's lines (before). 2: both,
	// a different answer counted in stats.grp_uid_differ (tests).
	static int group_uids;
	// A free sink whose front piece is a loader (a loader draining into a chest) takes its front item the tick after it
	// is at DRAIN_SEEN or less from the end (docs/BELT-DETERMINISM.md section 11, draining: blue last seen at 24-40),
	// so the item behind moves on that tick as in the game. false: it leaves only once it would pass the end (before,
	// --belt-v2-drain=end: a packed drained line moved up to a tick behind the game and every read shifted it).
	static bool drain_loaders;
	// (--belt-v2-sink-wall, on) held non-loader END_SINK keeps its front at sink_wall (0..63) instead of creeping to 0
	static bool sink_wall_hold;
	// (--belt-v2-sink-ext-hold, on) newly prepended unread front pieces keep a confirmed held sink from marching before first read
	static bool sink_ext_hold;
	// (--belt-v2-hidden-gap, on) allow explicit observed_gap on over-capacity SHAPE_HIDDEN pieces so resting lines do not step backward
	static std::atomic<bool> hidden_gap_ok;
	// (--belt-v2-drain-tier, on; off = round 5: DRAIN_SEEN on every tier) The take as measured on every tier (last seen
	// at 24-40 blue, 16 red, 8 yellow, 32 turbo: BELT-DETERMINISM.md section 11): an item is taken the tick after it is
	// seen less than two steps from the end (its next place under one step). Blue and turbo as before on their packed
	// places; red took one tick early and yellow up to four.
	static bool drain_tier;
	// (--belt-v2-join-speed) a side item joining a faster main lane lands by the main lane's step (measured, G8)
	static bool join_speed;
	static bool tier_join_free;
	// (--belt-v2-side-back) a read of a side belt that still has an item we let onto the main lane moves it back
	static bool side_back;
	// (--belt-v2-side-step) onto a belt of another speed a side item's leftover step is scaled by the two speeds
	static bool side_step;
	static bool hold_end_all;
	static bool hold_since;
	static bool hold_keep_any; // (--belt-v2-hold-keep-any) whatever the front's id
	static int32_t hold_keep_ticks; // (--belt-v2-hold-keep-ticks) the keep place by time of walk (0: hold_keep_pos)
	static bool must_room; // (--belt-v2-must-room) a due fate's item crosses into the very back of a full output
	static bool fate_past_one; // (--belt-v2-fate-past-hold=one) through a hold into the turn's output only
	static bool fate_past_gone_only; // (--belt-v2-fate-past-hold=gone) only fates naming no output
	static bool fate_past_hold; // (--belt-v2-fate-past-hold) a due fate crosses its item through a hold
	static bool hold_trickle; // (--belt-v2-hold-trickle) a held side crosses into one slot of room on its own
	static bool in_prio_game; // (--belt-v2-in-prio=game) crossings under an input priority leave it to go first after
	static bool inprio_room_guard; // require full GAP room before priority/must_room places an item at D.length - 1
	static bool gone_all; // (--belt-v2-gone-all) a read of an input: every item ahead of its front crossed
	static bool gone_backdate; // (--belt-v2-gone-backdate) a read's crossing dated by the next item's walk
	static int32_t hold_keep_pos; // (--belt-v2-hold-keep-pos) a read's front at or before this place keeps a standing hold // (--belt-v2-hold-since, bus round 7: a row's hold from its `since`, not the row's tick) // (--belt-v2-hold-end=all, bus round 7: an end closes every open hold of the half)
	static bool hold_front_only; // (--belt-v2-hold-front, bus round 6) // (--belt-v2-tier-limit=old: the clamped place converted)
	// (--belt-v2-row-holds=front, bus round 22; per-engine instance so tests never leak across engines)
	bool row_holds_front = false;
	// Whether a free draining loader takes an item seen at `lead` (from the end) the tick before, at `speed` a tick.
	static bool drain_takes(int32_t lead, int32_t speed) {
		return drain_tier ? lead < 2 * speed : lead <= DRAIN_SEEN;
	}

	// Pieces with their `next_key` links and items per piece -> lines. Clears everything else but the junction records
	// (set_junctions), which are resolved again over the new lines; a splitter side whose unit, side and four pieces are
	// the same keeps its bits, fates and holds, a side-load its fates and holds.
	void build(const std::vector<Piece> &in_pieces, const std::vector<SnapItem> &items, int64_t tick);
	// (M2 step 6, M2-PLAN 2.7, --belt-v2-patch) The lane table changed in a few places: `chg` are pieces added or told again (a
	// piece equal to the one held changes no line), `rem` pieces gone, `fresh` items of `fresh_pieces` replacing what those
	// pieces held (an id in `fresh` is taken from wherever else it was), at `tick` (the engine's own: stepped there first).
	// Only the lines holding a changed or removed piece, and the ones whose joins they decide (the lines of the pieces
	// that run into or out of them), are made again, like build() makes every line (ids from the freed ones, then new;
	// `born` = tick, ledger in_rebuild = items); every other line keeps id, items, blocks, ledger and sleep. Junction
	// records are resolved again, the rewind window is emptied (as build()), the drawing's tables are told by
	// mark_dirty. A freed id no new line took stays as a line with no pieces (empty, asleep, never stepped).
	// Returns 0 patched, 1 the whole engine made again (a condition the patch does not take: another tick, no lines
	// yet, an inconsistency; the result is what build() makes of the same table).
	int patch(const std::vector<Piece> &chg, const std::vector<int64_t> &rem, const std::vector<SnapItem> &fresh,
			const std::vector<int64_t> &fresh_pieces, int64_t tick);
	static bool patch_on; // false: patch() always makes the engine again (--belt-v2-patch=off)
	// The state of every line with pieces, by front piece key (line ids and block splits left out): what patch() and
	// build() of the same table must agree on (tests).
	uint64_t canon_hash() const;
	// The drawing's view of piece changes: a number counting changes, and the keys changed since one (false: the log no
	// longer reaches back to it, or the engine was built again: lay every piece's geometry again).
	int64_t piece_seq() const { return piece_base_ + int64_t(piece_log_.size()); }
	int64_t geo_epoch() const { return geo_epoch_; }
	bool pieces_since(int64_t seq, int64_t epoch, std::vector<int64_t> &out) const {
		out.clear();
		if (epoch != geo_epoch_ || seq < piece_base_) {
			return false;
		}
		for (size_t i = size_t(seq - piece_base_); i < piece_log_.size(); ++i) {
			out.push_back(piece_log_[i]);
		}
		return true;
	}
	// (M2) The junction records (replacing the last), resolved over the lines as they are: a splitter side's input lines
	// get END_SPLIT (their front piece must be the input piece and have no next), a side line END_SIDE. A side's state is
	// kept as in build(). Then the stepping order and the wake lists are made again.
	void set_junctions(const std::vector<Junction> &js);
	int32_t side_index(int64_t unit, int side) const;
	int32_t join_index(int64_t side_key) const;
	// (M2 P2) The line holding uid, -1 none (from an index of uid -> line, checked on that line, put right by a scan of
	// every line when it is stale).
	int32_t find_uid(uint64_t uid) const;
	int scan_site_ = 0; // (round 14 profile)
	int32_t find_uid_scoped(uint64_t uid) const;
	void reindex_restored(const Line &L);
	void reindex_head(const Line &L, int32_t head);
	int32_t in_group_uid(uint64_t uid) const;
	// (--belt-v2-new-backdate-only=new) whether the engine has had this uid on any line (the index above; O(1), no scan)
	bool uid_known(uint64_t uid) const {
		return is_auth_uid(uid) ? uid_owner_.count(uid) > 0 : (uid != 0 && prov_owner_.count(uid) > 0);
	}
	// (M2 2.4) Fates and holds: stored, and when their first tick is at or before tick(), the engine goes back to the
	// tick before it and steps forward again (the replay crosses by them). Refused (false, counted) when the window
	// does not hold that tick: nothing stored. A fate replaces an earlier one for the same uid at that junction.
	bool add_fate(int32_t side_or_join, bool is_join, const Fate &f);
	bool add_hold(int32_t side, int half, int64_t from, int64_t until, uint64_t front = 0, bool force_front = false);
	// Closes the open hold on that input at `until` (replays from until + 1 when that is past). False: none open.
	// When `cancel_finite` is true (BUS_ROW_FLOW), also shortens/cancels finite holds with `until > arg`.
	bool end_hold(int32_t side, int half, int64_t until, bool all = false, bool cancel_finite = false);
	bool add_join_hold(int32_t join, int64_t from, int64_t until);
	bool end_join_hold(int32_t join, int64_t until);
	// (bus round 22) Defer add_fate / add_hold / end_hold replays and coalesce once per component at end_junction_batch().
	void begin_junction_batch();
	void end_junction_batch();
	// Settings from lm `extra` (bits kept); the bits themselves (tests, replays that learn them), on the current tick.
	void set_side_config(int32_t side, int in_prio, int out_prio, int32_t filter, int mode);
	void set_side_bits(int32_t side, int out_turn, int last_in, bool taught);
	void note_front_name(uint64_t from, uint64_t to, int32_t li = -1);
	void note_front_read(int32_t side, int half, uint64_t front);
	void note_split_front_removed(const Line &L, uint64_t uid);
	int32_t index_of_fast(const Line &L, uint64_t uid) const;
	// (M2 D2) The engine's item `from` takes the id `to` on the current tick (an event: a replay does it again); an item
	// already carrying `to` of the same kind and stack takes `from` (a swap). False (nothing done): `from` not there, or
	// `to` carried by an item of another kind or stack.
	bool relabel(uint64_t from, uint64_t to);
	void set_window(int32_t w);
	int32_t window() const { return window_; }
	// Lines with nothing to do are skipped (on by default); off steps every line every tick (tests: same items).
	void set_sleep(bool on) { sleep_ = on; }
	int64_t tick() const { return tick_; }
	// Queues an event. One stamped at or before the current tick goes back through the rewind window (refused,
	// false, when it is further back than the window holds).
	bool add_event(const Event &e);
	// Takes back a queued event (kind, piece, mode and tick alike) through the rewind window: back to before its tick,
	// dropped, stepped forward again. False when none such or it is further back than the window holds.
	bool remove_event(const Event &e);
	void takes_read(int64_t key, int64_t r, std::vector<Event> &out) const;
	// (--belt-v2-scoped-replay) add_event / remove_event replaying only the lines joined to line `li` (next lines,
	// feeders, splitter and side-load partners: a group no item leaves), the rest of the engine left as it is; the
	// whole engine when that can't be shown to give the same (see scoped_*). li < 0 or scoped replay off: as plain.
	bool add_event_in(const Event &e, int32_t li);
	int add_events_grouped(const std::vector<Event> &puts); // (round 14) returns how many were too old
	bool remove_event_in(const Event &e, int32_t li);
	void set_scoped_replay(bool on) { scoped_on_ = on; }
	// (--belt-v2-backdate-batch) Several events taken back and several queued through one rewind: back to before the
	// earliest late one, `rem` dropped (matched as remove_event), `add` queued, stepped forward once. ok[i] 0 for an
	// added one further back than the window holds (refused, as add_event); the number taken back. `now` (tick order)
	// are applied as apply_now on their ticks in the same pass: the engine stepped to each one's tick first.
	int replace_events(const std::vector<Event> &rem, const std::vector<Event> &add, std::vector<char> &ok,
			const std::vector<Event> *now = nullptr);
	// Rewinds to `tick` within held(), verifies front/back bounds + O(#blocks) count sum against `g` without writing
	// any item or relabel. Returns false on mismatch (caller queues lossless `gre`).
	bool verify_hrun(const GroupDef &g, int64_t tick, uint8_t state_stack, int32_t kind, int64_t total_n,
			uint64_t front_uid, int32_t front_pos, int32_t back_pos);
	void step_to(int64_t t);
	// Goes back k ticks (k <= what the window holds); the events stay queued, so step_to() replays them.
	bool rewind(int32_t k);
	// Ticks the rewind window holds now (rewind(k) needs k <= held()).
	int32_t held() const { return ring_n_; }
	// Applies an event stamped with the current tick at once, as if it had been queued for it (it is kept with the
	// tick's events, so a rewind past this tick replays it, and logged in the tick's undo record). Not EV_FRONT or
	// EV_TAKE_RULE (those are part of the step). The v1-wire adapter's corrections (lines_v2_wire.h).
	void apply_now(const Event &e);
	bool can_return(const Event &e) const;

	int32_t piece_index(int64_t key) const;
	int32_t line_of_piece(int64_t key) const;
	// The piece of a line holding line place d, -1 none.
	int32_t piece_at(const Line &L, int32_t d) const;
	// Places of a line's items, front first.
	void line_places(const Line &L, std::vector<int32_t> &out) const;
	bool ledger_ok(int32_t *bad_line = nullptr) const;
	uint64_t state_hash() const;
	// Structure check: blocks cover the items in order, inner gaps and counts as stored, places ascending.
	bool check_blocks(int32_t *bad_line = nullptr) const;
	// Piece-geometry-aware invariant counters:
	// [dup_uids, unpermitted_overlaps, order_breaks, out_of_bounds, provisional_uids, zero_uids, uid_index_drift].
	void invariant_counts(int64_t &dup_uids, int64_t &unpermitted_overlaps, int64_t &order_breaks,
			int64_t &out_of_bounds, int64_t &provisional_uids, int64_t &zero_uids, int64_t &uid_index_drift) const;
	void check_invariants_if_enabled();

	// ---- Reads for the drawing (belt_lines_draw_native.*, PROGRESS.md#belt-v2-draw): the undo ring as it
	// stands, never changed by them. A tick u's record holds the lines it changed as they stood before u's
	// changes (the end of u - 1); the ring holds the ticks (tick() - held(), tick()].
	struct LineSave {
		int32_t line;
		int32_t head;
		int32_t size;
		Ledger ledger;
		int32_t b_off, b_len; // into bpool
		bool sink_free;
		int32_t sink_budget;
		bool stand_still;
		bool awake;
		int32_t sink_wall;
		int32_t stopped_count;
		int32_t unread_ext_count;
		int64_t next_spoil;
	};
	struct PieceSave {
		int32_t piece;
		bool stopped;
		bool unread_ext;
		int32_t ext_wall;
	};
	struct ItemsSave {
		int32_t line;
		int32_t head;
		int32_t i_off, i_len; // into ipool (a whole item list)
		int32_t gap_idx = -1;  // >= 0: a gap write on that item, old value in old_gap (no ipool copy)
		int32_t old_gap = 0;
	};
	// (M2) a splitter side's bits before the tick's first change to them
	struct SideSave {
		int32_t side;
		int8_t out_turn, last_in;
		bool taught;
		uint64_t packed_front[2];
		uint64_t front_removed[2];
		uint8_t possible_states;
		uint8_t pred_mode;
		uint8_t confidence;
		uint8_t half_blocked_mask;
		bool visually_equiv;
		int64_t last_crossing_tick;
		int64_t next_crossing_tick;
		int32_t output_space[2];
		int64_t output_free_tick[2];
		int64_t last_verified_tick;
		int64_t next_audit_tick;
		int32_t consec_verified;
		int64_t last_in_crossing_tick[2];
		int64_t topo_gen;
		bool pred_only = false; // true when only S.pred.* changed this tick (rewind skips waking all 4 lines)
	};
	struct TickUndo {
		int64_t tick = -1;
		std::vector<LineSave> saves;
		std::vector<ItemsSave> isaves;
		std::vector<Block> bpool;
		std::vector<Item> ipool;
		std::vector<SideSave> ssaves;
		std::vector<PieceSave> psaves;
		// (M2 D2) relabels done in the tick, (from, to) in order: the drawing swaps its records' ids and moves nothing
		// (the line's item list is also saved whole, as for any id write)
		std::vector<std::pair<uint64_t, uint64_t>> relabels;
		std::vector<std::pair<int32_t, int32_t>> relabel_lines; // (scoped replay) each relabel's two lines (-1 none)
		std::vector<std::pair<uint64_t, int32_t>> idx_writes; // (round 14, --belt-v2-uid-absent) entries set in the tick
		// The most each large list held since give_back() (entries): what its memory is measured against.
		size_t peak_saves = 0, peak_isaves = 0, peak_bpool = 0, peak_ipool = 0, peak_ssaves = 0;
		void note_peaks() {
			peak_saves = std::max(peak_saves, saves.size());
			peak_isaves = std::max(peak_isaves, isaves.size());
			peak_bpool = std::max(peak_bpool, bpool.size());
			peak_ipool = std::max(peak_ipool, ipool.size());
			peak_ssaves = std::max(peak_ssaves, ssaves.size());
		}
		void squeeze_pools(); // (a scoped rewind took records out) the pools without the parts no record names
		void give_back();     // (cleared, its slot goes to a new tick) memory far beyond the last use is freed
		int64_t bytes() const; // held, used or not
		void clear() {
			note_peaks();
			tick = -1;
			saves.clear();
			isaves.clear();
			bpool.clear();
			ipool.clear();
			ssaves.clear();
			psaves.clear();
			relabels.clear();
			relabel_lines.clear();
			idx_writes.clear();
		}
	};
	// (--belt-v2-resync=touched, BeltLinesDrawNative) Lines an event changed in the engine's past (through the rewind
	// window: apply_now, a late add_event or remove_event), as a log of (line, tick) with a running number, so every
	// drawing reads what came since its own last capture (line -1: every line). A rewind and replay with no such event
	// steps every line exactly as before (the engine is deterministic), so a drawing re-lays only these lines and the ones
	// joined to them. marks_since: per line the lowest tick marked since `seq` (INT64_MAX none); false when the log no
	// longer reaches back to `seq` (or it marked every line): lay every line again.
	int64_t mark_seq() const { return mark_base_ + int64_t(mark_log_.size()); }
	bool marks_since(int64_t seq, std::vector<int64_t> &out) const {
		out.assign(lines.size(), INT64_MAX);
		if (seq < mark_base_) {
			return false;
		}
		for (size_t i = size_t(seq - mark_base_); i < mark_log_.size(); ++i) {
			const int32_t li = mark_log_[i].first;
			if (li < 0) {
				return false;
			}
			if (size_t(li) < out.size() && mark_log_[i].second < out[size_t(li)]) {
				out[size_t(li)] = mark_log_[i].second;
			}
		}
		return true;
	}
	int64_t undo_bytes() const; // the memory the rewind window's records hold, used or not
	// Tick t's undo record, null when the ring does not hold t.
	const TickUndo *undo_at(int64_t t) const;
	// Line li as it stood at the end of tick t (tick() - held() <= t <= tick()): its items front first, their places
	// and its blocks (`start` counted from the first item). false when t is not held.
	bool line_at(int32_t li, int64_t t, std::vector<Item> &items, std::vector<int32_t> &places, std::vector<Block> &blocks) const;
	// (v2-worker-cost, --belt-v2-line-at-index) line_at's walk with each line's undo records listed once: built over the
	// whole ring at the engine's tick (build_undo_index), then line_at_ix visits only line li's records, in line_at's
	// order (tick down, items saves backwards, then line saves backwards), so the result is line_at's. Valid while the
	// engine is not stepped, rewound or written (the drawing's capture: the engine idle).
	struct UndoRef {
		int64_t u;
		int32_t idx; // >= 0: isaves[idx]; < 0: saves[-idx - 1]
	};
	struct UndoIndex {
		int64_t top = INT64_MIN; // the engine's tick it was built at
		int64_t low_ok = INT64_MAX; // every tick from it to top has its record
		uint64_t ring_stamp = 0;
		std::vector<std::vector<UndoRef>> per_line;
		std::vector<int32_t> used; // lines with entries (cleared on the next build)
	};
	void build_undo_index(UndoIndex &ix) const;
	bool line_at_ix(const UndoIndex &ix, int32_t li, int64_t t, std::vector<Item> &items, std::vector<int32_t> &places,
			std::vector<Block> &blocks) const;

private:

	int64_t tick_ = 0;
	int32_t window_ = 32;
	bool sleep_ = true;
	std::map<int64_t, std::vector<Event>> events_;
	std::vector<TickUndo> ring_;
	int32_t ring_n_ = 0;     // ticks held
	int64_t log_tick_ = -1;  // tick whose changes are being logged, -1 none
	int64_t mark_tick_ = -1; // (mark_log_) touch() marks the lines it saves with this tick while >= 0
	int64_t mark_ev_tick_ = -1; // (mark_log_) add_event's late event: its tick and index in events_[tick] (step_to marks it)
	size_t mark_ev_idx_ = 0;
	// (scoped replay) the group being replayed: mask_ per line, smask_ per splitter side; masked_ while it runs;
	// broken_ when a replay wrote a line outside it (the whole engine is then replayed again)
	bool scoped_on_ = false;
	bool masked_ = false, broken_ = false;
	std::vector<char> mask_, smask_;
	std::vector<int32_t> comp_;      // group of each line (-1 none yet)
	std::vector<std::vector<int32_t>> comp_lines_, comp_sides_;
	std::vector<std::vector<int32_t>> comp_order_, comp_ids_; // (round 14) each group's lines in stepping order / by id
	bool comps_dirty_ = true;
	int32_t mask_comp_ = -1;
	bool junction_batch_ = false;
	std::vector<std::pair<int32_t, int64_t>> batch_replays_;
	const Event *cur_ev_ = nullptr; // the event being applied (its hit lines recorded by touch)
	struct BrokenLineBackup {
		Line state;
	};
	struct BrokenSideBackup {
		int32_t side = -1;
		int8_t out_turn = 0;
		int8_t last_in = 0;
		bool taught = false;
		int64_t touched = -1;
		uint64_t packed_front[2] = { 0, 0 };
		uint64_t front_removed[2] = { 0, 0 };
		uint8_t possible_states = 0x0F;
		uint8_t pred_mode = PMODE_UNCERTAIN;
		uint8_t confidence = CONF_UNKNOWN;
		uint8_t half_blocked_mask = 0;
		bool visually_equiv = false;
		int64_t last_crossing_tick = -1;
		int64_t next_crossing_tick = -1;
		int32_t output_space[2] = { 0, 0 };
		int64_t output_free_tick[2] = { 0, 0 };
		int64_t last_verified_tick = -1;
		int64_t next_audit_tick = 0;
		int32_t consec_verified = 0;
		int64_t last_in_crossing_tick[2] = { -1, -1 };
		int64_t topo_gen = -1;
	};
	struct BrokenPieceBackup {
		int32_t piece = -1;
		bool stopped = false;
		bool unread_ext = false;
		int32_t ext_wall = 0;
		int64_t touched = -1;
	};
	struct ScopedUndoBackup {
		std::vector<BrokenLineBackup> lines;
		std::vector<uint8_t> has_line;
		std::vector<BrokenSideBackup> sides;
		std::vector<uint8_t> has_side;
		std::vector<BrokenPieceBackup> pieces;
		std::vector<uint8_t> has_piece;
		void clear() {
			lines.clear();
			has_line.clear();
			sides.clear();
			has_side.clear();
			pieces.clear();
			has_piece.clear();
		}
	};
	ScopedUndoBackup scoped_backup_;
	void make_comps();
	bool scope_begin(int32_t li, int64_t from);
	void scope_end(int64_t from, int64_t target);
	int32_t event_line(const Event &e) const; // the line an event writes (-1 none known; -2 a splitter side's)
	int64_t high_tick_ = INT64_MIN; // (mark_log_) the furthest tick stepped: an event queued at or before it, while the
	                                // engine is rewound, changes history a drawing may hold
	std::vector<std::pair<int32_t, int64_t>> mark_log_;
	int64_t mark_base_ = 0;
	void mark_dirty(int32_t li, int64_t t) {
		if (mark_log_.size() >= 65536) {
			mark_log_.erase(mark_log_.begin(), mark_log_.begin() + 32768);
			mark_base_ += 32768;
		}
		mark_log_.push_back({li, t});
	}
	void mark_event_line(const Event &e);
	std::vector<int32_t> scratch_moves_;
	std::vector<int32_t> scratch_places_;
	std::vector<char> scratch_pstop_;
	std::vector<int32_t> scratch_pfront_;
	int64_t min_spoil_due_ = INT64_MAX;
	void touch_piece(int32_t pi);
	void spoil_step(int64_t now);
	void recompute_line_spoil(Line &L);
	void recompute_min_spoil();
	std::vector<uint64_t> take_more_;  // (--belt-v2-predict-takes) a take rule's second and later items, by event
	std::vector<int32_t> take_more_i_; // their events' indices in the tick
	struct TakePart {
		uint64_t uid;
		int32_t event, n;
	};
	std::vector<TakePart> take_part_; // (--belt-v2-take-part) stacks a hand took n items off, by event
	std::vector<const Event *> fronts_; // per line: the front observation for the tick being stepped
	std::unordered_map<int64_t, int32_t> pidx_; // piece key -> index (stitch())
	mutable FlatMap64<uint64_t> uid_owner_; // strict single-owner map for all authoritative UIDs (uid > 0 && !provisional)
	mutable FlatMap64<uint64_t> prov_owner_; // O(1) owner index for provisional UIDs (temp_uid / fill_loaders)
	std::multimap<int64_t, int32_t> wake_at_;        // (M2 P7) a line to wake on a tick (a hold's or a fate's end)
	std::vector<Junction> junc_;                     // (M2) the last junction records
	std::unordered_map<int64_t, std::vector<int64_t>> preds_; // (M2 step 6) piece key -> keys of the pieces whose next_key it is
	std::vector<int64_t> piece_log_;                 // (M2 step 6) keys of pieces changed (geometry), counted by piece_seq()
	int64_t piece_base_ = 0;
	int64_t geo_epoch_ = 0;                          // raised by build(): every piece's geometry is made again
	void log_piece(int64_t key) {
		if (piece_log_.size() >= 262144) {
			piece_base_ += int64_t(piece_log_.size());
			piece_log_.clear();
		}
		piece_log_.push_back(key);
	}
	int patch_full(const std::vector<Piece> &chg, const std::vector<int64_t> &rem, const std::vector<SnapItem> &fresh,
			const std::vector<int64_t> &fresh_pieces, int64_t tick);
	std::unordered_map<int64_t, int32_t> side_idx_;  // unit * 2 + side -> sides
	std::unordered_map<int64_t, int32_t> join_idx_;  // side key -> joins
	int64_t serial_ = 0; // a number per tick stepped (scratch marks; a replay's steps get new ones)
	struct AuditEntry {
		int64_t tick = 0;
		int32_t side = -1;
		bool operator>(const AuditEntry &o) const { return tick > o.tick; }
	};
	std::priority_queue<AuditEntry, std::vector<AuditEntry>, std::greater<AuditEntry>> audit_heap_;
	bool audit_heap_dirty_ = true;
	void push_audit_entry(SplitSide &S);

	void stitch();
	void make_order();
	void make_wakes();
	void resolve_junctions();
	void wake_schedule(int64_t t, int32_t li);
	void schedule_fate(int32_t input, const Fate &f, bool is_join);
	void reset_ring();
	TickUndo *slot(int64_t t);
	bool flag_scope_escape(const Line &L);
	void touch(Line &L);
	void touch_side(SplitSide &S, bool pred_only = false);
	void save_items(Line &L);
	void set_gap(Line &L, int32_t idx, int32_t gap);
	void set_items(Line &L, const std::vector<int32_t> &places, const std::vector<Item> &its);
	void pop_front(Line &L);
	bool hand_over(Line &src, int32_t nw, int64_t now, int32_t nw_free = INT32_MAX);
	// (M2) The one conserving move: src's front item to dst at line place `at` (at dst's back when past its hindmost
	// item, else in its place), ledgers by cause.
	bool transfer(Line &src, Line &dst, int32_t at, int64_t now, uint8_t cause);
	bool put_back(Line &D, const Item &it, int32_t at, const Line &src);
	int32_t next_room(const Line &L) const;
	void wake(Line &L);
	void step_line(Line &L, int64_t now);
	void step_side(SplitSide &S, int64_t now);
	bool held_at_split(const SplitSide &S, int half, const Line &L, int64_t now, uint64_t front_uid,
			bool &mismatch_held) const;
	bool cross(SplitSide &S, int half, Line &L, int32_t nw, int64_t now);
	bool join_side(SideJoin &J, Line &L, int32_t nw, int64_t now);
	void fill_step(int64_t now);
	void fill_line(Line &L, int64_t now);
	void apply_after(const Event &e, int64_t now);
	void cancel_put_retry(uint64_t uid, int64_t now);
	void rename_put_retry(uint64_t from, uint64_t to, int64_t now);
	void resolve_takes(int64_t t, std::vector<uint64_t> &out);
	void take_from_stack(uint64_t uid, int32_t n);
	bool remove_uid(Line &L, uint64_t uid);
	void insert_at(Line &L, int32_t d, const Item &it);
	// (M2 P2) Items [a, b) (absolute indices) replaced by `its` at `places` (ascending, between the neighbours' places);
	// blocks outside the range kept, the ones it cuts split, the new items blocks of their own (joined at 64). One undo
	// record. Ledgers are the caller's.
	void splice(Line &L, int32_t a, int32_t b, const std::vector<int32_t> &places, const std::vector<Item> &its,
			bool merge = true);
	void insert_local(Line &L, int32_t d, const Item &it, bool merge = true);
	bool erase_local(Line &L, uint64_t uid);
	int32_t index_of(const Line &L, uint64_t uid) const; // absolute index, -1 none
	void shift_from(Line &L, int32_t from, int32_t amount);
	// (group_uids) bumped by a rewind (items restored from the ring: the list taken again)
	uint64_t uid_add_seq_ = 1;
	mutable std::vector<uint64_t> grp_uids_;
	mutable std::vector<uint64_t> grp_added_; // ids written onto lines since the list was taken (set_items, splice, a
	// hand-over from a line outside the group, a relabel or rename, a loader's fill), unsorted
	void grp_note(uint64_t uid) {
		if (masked_ && grp_uids_scope_ == grp_scope_n_ && grp_uids_seq_ == uid_add_seq_) {
			grp_added_.push_back(uid);
		}
	}
	mutable uint64_t grp_uids_seq_ = 0;
	mutable int64_t grp_uids_scope_ = -1;
	int64_t grp_scope_n_ = 0; // (group_uids) scope_begin calls
	bool grp_uid_absent(uint64_t uid) const;
	void owner_insert(uint64_t uid, int32_t li) {
		if (uid == 0) {
			return;
		}
		if (is_auth_uid(uid)) {
			uid_owner_[uid] = li;
		} else {
			prov_owner_[uid] = li;
		}
		if (log_tick_ >= 0) {
			slot(log_tick_)->idx_writes.push_back({ uid, li }); // taken out again by a rewind of the tick
		}
	}
	void owner_erase(uint64_t uid, int32_t li) {
		if (uid == 0) {
			return;
		}
		auto &tbl = is_auth_uid(uid) ? uid_owner_ : prov_owner_;
		auto it = tbl.find(uid);
		if (it != tbl.end() && it->second == li) {
			tbl.erase(it);
		}
	}
	void owner_move(uint64_t uid, int32_t from_li, int32_t to_li) {
		if (uid == 0) {
			return;
		}
		auto &tbl = is_auth_uid(uid) ? uid_owner_ : prov_owner_;
		auto it = tbl.find(uid);
		if (it != tbl.end() && it->second == from_li) {
			if (to_li >= 0) {
				it->second = to_li;
				if (log_tick_ >= 0) {
					slot(log_tick_)->idx_writes.push_back({ uid, to_li });
				}
			} else {
				tbl.erase(it);
			}
		} else if (to_li >= 0) {
			owner_insert(uid, to_li);
		}
	}
	void idx_set(uint64_t uid, int32_t li) { owner_insert(uid, li); }
	void idx_drop(uint64_t uid, int32_t li) { owner_erase(uid, li); }
	void index_all();
	void recount(Line &L, Block &B);
	// (M2) a fate's / hold's first tick in the past: back to the tick before it and forward again (false: refused)
	bool replay_from(int64_t first, int32_t li = -1);
	int32_t junction_line(int32_t idx, bool is_join) const;
	void mark_junction(int32_t side_or_join, bool is_join, int64_t t);
	void prune_corrections();
	const Fate *fate_of(const std::vector<Fate> &v, uint64_t uid, int64_t now) const;

public:
	// Deterministic splitter prediction (lines_v2_split_pred.cpp)
	uint32_t next_bp_visit_gen();
	void reset_det_split_state();
	void queue_bp_verify_ask(int64_t piece_key);
	void advance_possible_states(SplitSide &S, int half, int out_h, bool both_in_ready, bool both_out_free, int64_t now);
	bool eliminate_incompatible_states(SplitSide &S, uint64_t obs_uid, int64_t put_tick, int src_half, int dst_out,
			int64_t obs_tick, bool &contradiction);
	void compute_line_backpressure(int32_t li, int64_t now);
	void predict_side_output_space(SplitSide &S, int64_t now);
	void classify_split_mode(SplitSide &S, int64_t now);
	void propagate_upstream_change(int32_t changed_line, int64_t now, uint8_t reason);
	bool check_visual_equivalence(const SplitSide &S) const;
	static int64_t confidence_interval(uint8_t conf, uint8_t mode);
	void schedule_next_audit(SplitSide &S, int64_t now);
	void promote_confidence(SplitSide &S, int64_t now);
	void invalidate_side_confidence(SplitSide &S, int64_t now, uint8_t reason, bool hard);
	bool localized_split_correction(int32_t side_idx, int src_half, int dst_out, uint64_t obs_uid, int64_t obs_tick,
			int64_t hold_until = -1);
	void mark_audit_heap_dirty();
	void collect_due_audits(int64_t now, std::vector<int32_t> &due_sides);
	void build_splitter_diag_snapshot(std::vector<SplitDiagRow> &out) const;
};

} // namespace lines_v2
