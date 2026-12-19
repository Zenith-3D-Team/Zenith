// BeltDrawNative: belt_items.gd's Job in C++, from the simulation's changes to the GPU records: the
// items' motions (_apply_changes, _plan, _plan_path, _renew), their slots in each kind's MultiMesh, the
// paths' texture and the records' pages (belt_records.gd). belt_items.gd uses it (--belt-draw-native,
// on by default) when this extension is loaded and the simulation is BeltSimNative: it gives the job's
// messages' lanes (set_lane, drop_lane), then run_job() with the changes, and uploads what comes back.
// Every computation follows belt_items.gd, down to where it rounds to float32 (Vector3, Vector4 and
// the records are float32, the rest double), so that both paths write the same records
// (tools/belt_draw_diff.py: 0 differences on a capture). Read belt_items.gd for the why.
#pragma once

#include "belt_curve_map.h"
#include "belt_native_common.h"

#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/plane.hpp>
#include <godot_cpp/variant/rect2.hpp>
#include <godot_cpp/variant/vector2i.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <godot_cpp/variant/vector3i.hpp>
#include <godot_cpp/variant/vector4.hpp>

#include <climits>
#include <cmath>
#include <cstdint>
#include <map>
#include <unordered_map>
#include <unordered_set>
#include <map>
#include <vector>

namespace godot {

class BeltSimNative;

class BeltDrawNative : public RefCounted {
	GDCLASS(BeltDrawNative, RefCounted)

public:
	typedef int64_t i64;

	// belt_items.gd
	static constexpr double LAYER_STEP = 0.006;
	static constexpr int LAYERS = 4;
	static constexpr int PATH_WIDTH = 1024;
	static constexpr int MAX_ROWS = 256;
	static constexpr double SPACING = 0.15;
	static constexpr int MAX_POINTS = 64;
	// (--belt-curve-speed) An eased curve's path sampled this often (tiles): its speed changes along it, and the GPU
	// draws each piece at one speed, so SPACING's ~3 pieces on an inner curve stepped by ~15%.
	static constexpr double CURVE_SPACING = 0.04;
	static constexpr int KEEP_UPDATES = 40;
	static constexpr i64 KEEP_HOLD_MSEC = 60000;  // (far_hold) belt_items.gd KEEP_HOLD_MSEC
	static constexpr int CAP_EVERY = 30;
	static constexpr int MAX_STACK = 4;
	static constexpr i64 TURN_RUN = 40503;  // (turn_id) belt_lattice.gd TURN_RUN
	static constexpr i64 VARIANT_STEP = 1 << 20;  // item_cards.gd VARIANT_STEP
	static constexpr double PILE_TURN = 0.45;  // item_cards.gd PILE_TURN (turn_for)
	static constexpr double CAP_SLACK = 1.5;
	// belt_items.gd VIEW_STEP, VIEW_TURN; view_priority.gd MARGIN
	static constexpr double CAM_STEP = 2.0;
	static constexpr double CAM_TURN = 0.996;
	static constexpr double CAM_MARGIN = 3.0;
	static constexpr i64 ASK_AGAIN_MSEC = 3000;
	// (--belt-sim-split-balance) A starving splitter output's read asked at most this often (it skips the back-off).
	static constexpr i64 ASK_STARVE_MSEC = 250;
	// (--belt-sim-ask=view) A lattice lane whose count is wrong, at most this often; one out of the
	// planned view this often at first, doubling to the most while it keeps failing.
	static constexpr i64 ASK_LATTICE_MSEC = 30000;
	static constexpr i64 ASK_OUT_MSEC = 12000;
	static constexpr i64 ASK_OUT_MAX_MSEC = 60000;
	// (--belt-fullsim, W5b) A lane outside the simulation's draw window (BeltSimNative.set_draw_window, with its
	// margin) whose check failed: asked at most this often (nearest first, after the window's own); one asked so that
	// comes into the window is asked at once.
	static constexpr i64 ASK_FAR_MSEC = 60000;
	// (park_lat) How far lattice lanes go on past a ring of them (no end ahead).
	static constexpr i64 LAT_FAR = (i64)1 << 40;
	// The counters that walk every slot (slots, slots_hidden, parked by why) are taken every this many jobs.
	static constexpr int GAUGE_EVERY = 16;
	static constexpr double VIEW_MARGIN = 4.0;
	static constexpr double VIEW_KEEP = 10.0;
	static constexpr double MAX_YAW = 0.35;  // item_cards.gd
	// belt_records.gd (a page's size: records.per_page)
	static constexpr int TEXELS = 4;
	static constexpr int ROW = 1024;
	static constexpr int FLOATS = TEXELS * 4;
	static constexpr int MIN_RUN = 64;
	static constexpr float HIDDEN = -1.0f;
	// belt_sim.gd's lane kinds
	enum Kinds { STRAIGHT = 1, CURVE = 2, UG_VISIBLE = 3, UG_HIDDEN = 4, SPLIT_IN = 5, SPLIT_OUT = 6, LOADER = 7, OTHER = 8 };

private:
	struct Item;

	// A slot of a kind: an item (k 0) or the k'th copy of its pile (belt_items.gd Layer).
	struct SlotRef {
		Item *it = nullptr;
		int k = 0;
	};

	struct Item {
		i64 uid = 0;
		i64 item_id = 0;
		i64 key = 0;
		double c = 1.0, s = 0.0;
		i64 num = -1;  // (turn_id) the number its turn is from (-1: its uid's)
		Vector3 from, step;
		double t_from = 0.0, t_to = 0.0;
		std::vector<float> path;
		bool hidden = false;
		int slot = -1;
		int count = 1;
		std::vector<int> layers;  // its pile's copies' slots: k = index + 1
		std::vector<int> layer_stamp;
		double code = 0.0;
		int code_at = -1;
		int path_at = -1;
		int path_cap = 0;
		bool dirty = false;
		int stamp = 0;
		i64 lane = 0, pos = 0, t0 = 0, v = 0, reach = 0, run = 0;
		double renew = -1.0;
		double glide_end = -1.0;  // (side_glide) the drawn tick its side-load glide ends
		int kept = 0;
		i64 kept_at = 0;  // (far_hold) now_msec when it was kept
		bool parked = false;
		bool lat = false;  // (park_lat) parked because its motion lies on lanes the lattice draws
		bool waits = false;  // (later_tick) changes of it wait in `waiting`
		i64 ver = 0;  // (later_tick) changed whenever anything _apply_early reads of it may have
		double hide_at = -1.0;  // (--inserter-handoff) the tick a hand took it: texel 3 w (belt_items.gd Item.hide_at)
		double show_at = -1.0;  // the tick a hand put it on its belt: texel 3 w, negative (Item.show_at)
		double ease_end = -1.0;  // (--belt-verify-ease) the drawn tick its eased record has caught up with its motion
		bool vkeep = false;  // (--belt-verify-keep) gone unconfirmed: drawn on till hide_at unless it comes back
	};

	struct Kind {
		std::vector<SlotRef> slots;
		std::vector<int> free;
		std::vector<SlotRef> fresh;
		std::vector<int> emptied;
		int base = -1;
		int cap = 0;
		Vector3i told = Vector3i(-1, -1, -1);
		Vector3 lift;
		double pile = 0.07;
		bool known = false;
	};

	struct Meta {
		int32_t m[9];
	};
	struct Arc {
		bool ok = false;
		double a[5] = { 0, 0, 0, 0, 0 };
		beltcurve::Profile prof;  // (--belt-curve-speed) belt_curve_map.h
	};
	struct Look {
		Vector3 lift;
		bool turns = false;
		double pile = 0.07;
		i64 variants = 0;  // how many variants its model has (belt_items.gd _look's 4th)
	};
	// What happened after the drawn tick, for the next job (belt_items.gd State.later).
	struct Later {
		int what;  // 0 a change, 1 gone
		i64 uid, tick, item, stack, key, pos, speed, reach, run;
	};
	// (later_tick) One item's waiting changes in order (from `head`), and when the first was last tried
	// early: an item's held changes are taken in its own order, as the list does.
	struct Waiting {
		std::vector<Later> q;
		size_t head = 0;
		i64 tried = -2;  // the item's ver at the first's last failed try (-1: no item then; -2: not tried)
		i64 retry_at = INT64_MAX;  // (a start waiting for the item's t0) tried again once the drawn tick is there
		i64 filed = INT64_MIN;  // the tick it was last filed under in `due`
	};

	// belt_native_common.h: the records' pages and a map in GDScript's insertion order.
	template <class K, class V>
	using Ordered = beltn::Ordered<K, V>;
	typedef beltn::Records Records;

	// --- the simulation (BeltSimNative: next_of, run_of)
	Ref<RefCounted> sim_ref;
	BeltSimNative *sim = nullptr;

	// --- State (belt_items.gd State)
	Ordered<i64, Item *> items;
	Ordered<i64, Kind *> kinds;
	double height = 0.16;
	Vector3 square = Vector3(0.0f, 0.0f, -1.0f);
	std::unordered_map<i64, Meta> lanes;
	std::unordered_map<i64, Arc> arcs;
	Records records;
	double base = -1.0;
	std::vector<Item *> dirty;
	std::unordered_set<Item *> pathed;
	std::vector<float> path_tex;
	int path_top = 0;
	std::unordered_map<int, std::vector<int>> path_free;
	bool path_dirty = false;
	Ordered<Item *, bool> renewing;
	std::vector<Later> later;
	// (later_tick, --belt-draw-later-tick) `later` kept by item and by tick instead: a job takes only the
	// items whose first waiting change is due, whose item changed since its last early try, or (the lanes'
	// links moved) all of them, where the list walked every waiting change every job.
	std::unordered_map<i64, Waiting> waiting;
	std::map<i64, std::vector<i64>> due;  // tick -> uids whose first change takes effect (or is tried again) then
	std::vector<i64> retry;  // uids whose item changed while changes of it wait
	i64 ver_seq = 0;
	i64 later_n = 0;  // changes waiting (either way)
	bool lanes_moved = true;  // set_lane changed a lane, or drop_lane, since the last job
	i64 links_seen = -1;
	bool graph_now = true;  // this job: the lanes' links may have moved since the last

	std::unordered_map<i64, i64> last_i;  // (coalesce) kept between jobs for its buckets
	std::unordered_map<i64, i64> puts;  // (--inserter-handoff) belt_items.gd Job._puts
	std::unordered_map<i64, i64> put_show;  // (--belt-drop-glide) uid -> show_at tick (handoff for Z-drop, put for inserter)
	std::unordered_map<i64, i64> drop_handoffs;  // (--belt-drop-glide) uid -> handoff tick (put + ceili(lag))
	std::map<std::pair<i64, i64>, std::vector<i64>> peeks;  // (inserter, tick) -> uids: belt_items.gd State.peeks
	Ordered<Item *, Vector2i> kept;
	std::unordered_set<i64> held_chunks;  // packed chunk coordinates
	std::unordered_set<i64> kept_chunks;  // (far_hold) chunks with kept items, returned for the next job's far_tiles
	std::unordered_map<i64, i64> asked;
	Vector3 capped_square = Vector3(0.0f, 0.0f, -2.0f);
	int cap_jobs = 0;
	int capped_at = -2;
	bool capped_cam = false;  // and whether the camera led it, from where, facing which way
	Vector3 capped_cam_pos = Vector3(INFINITY, INFINITY, INFINITY);
	Vector3 capped_cam_dir;
	bool capped_lod_split = false;
	double capped_d1 = INFINITY;
	double capped_d2 = INFINITY;
	Vector3 capped_lod_anchor = Vector3(INFINITY, INFINITY, INFINITY);
	int capped_sim_cap = -2;
	bool sim_d2_dirty = false;
	std::vector<float> sim_cap_d2;
	Rect2 planned_view;
	bool planned_any = false;
	int writes = 0;
	// The lanes the lattice draws (its update's lanes added and removed, given each job), and for each how
	// far lattice lanes go on past its exit (1/256): an item whose motion ends within that is hidden by the
	// lattice's mask all along (park_lat parks it; the counters count it).
	std::unordered_set<i64> lat;
	std::unordered_map<i64, i64> lat_ahead;
	bool lat_ahead_dirty = false;
	// (park_lat) Items parked for the lattice, in GDScript's order (the order they are planned again in hands
	// out slots: both twins alike, so a kind is compacted in the same job in each).
	Ordered<Item *, bool> lat_items;
	// Lanes dropped in this job's messages, as they were (an item parked on one stands where it is for the
	// far icons' hand-over).
	std::unordered_map<i64, Meta> dropped_meta;
	std::unordered_map<i64, Arc> dropped_arcs;
	// (ask view) Lattice lanes whose checks failed in places or ids alone since last asked (asked the moment
	// they leave the lattice), and out-of-view lanes' intervals now (ms).
	std::unordered_set<i64> lat_pend;
	std::unordered_map<i64, i64> out_every;
	int jobs_n = 0;
	i64 g_slots = 0, g_hidden = 0, g_parked_view = 0, g_parked_lat = 0;  // the counters last taken

	// --- the job (belt_items.gd Job)
	double fold_tick = 0.0;
	double lead = 2.0;
	i64 now_msec = 0;
	bool full = false;
	std::unordered_set<i64> relook;  // (--belt-draw-relook) look keys whose look changed: those kinds written again
	std::unordered_map<i64, Look> known;
	int model_cap = -1;
	int sim_cap = -1;
	bool lat_cap_near = false;
	double lat_limit_d2 = INFINITY;
	bool lod_split = false;
	Vector3 lod_anchor;
	double lod_d1 = INFINITY;
	double lod_d2 = INFINITY;
	Vector2 lod_jit;
	i64 sim_3d = 0;
	i64 sim_eligible = 0;
	bool known_given = false;  // this job's params gave the looks (they changed)
	// The camera drawing, when it leads Items in 3D's cap (belt_items.gd Job.cam_led, view_priority.gd).
	bool cam_led = false;
	Vector3 cam_pos;
	Vector3 cam_dir = Vector3(0.0f, 0.0f, -1.0f);
	std::vector<Plane> cam_planes;
	bool far_given = false;
	std::unordered_set<i64> far_built;
	// (--far-handover=hold, belt_items.gd Job.far_hold) a kept item waits for a far icon on its belt's tile:
	// far_tiles the kept chunks' tiles with icons (packed as _chunk_key), far_tiles_known which chunks those are.
	bool far_hold = true;
	// (--belt-band-sweep, belt_items.gd Job.band_sweep) moving items' distance bands picked again where they are
	// drawn now, a slice a job (_sweep_bands); band_list the unique ids being swept, band_i how far.
	bool band_sweep = true;
	std::vector<i64> band_list;
	size_t band_i = 0;
	static constexpr size_t BAND_SWEEP_JOBS = 12;  // belt_items.gd BAND_SWEEP_JOBS
	static constexpr size_t BAND_SWEEP_MIN = 256;  // belt_items.gd BAND_SWEEP_MIN
	std::unordered_set<i64> far_tiles;
	std::unordered_set<i64> far_tiles_known;
	Rect2 view;
	bool view_all = true;
	bool coalesce = true;
	bool early = true;  // --belt-draw-early: changes after the drawn tick taken now when nothing shows early
	bool drop_square = true;  // --belt-sim-drop-square: an item on a lane dropped inside the square goes (no far icon covers it)
	bool hide_clear = true;  // --belt-sim-hide-clear: a change placing an item after its hide tick shows it again
	bool early_stop = true;  // --belt-draw-early-stop: a record cut to end at a stop waiting that it runs into
	bool view_cull = true;
	bool tight_cull = true;
	bool lead_on = true;
	// belt_lane_inset.gd curve_blend (--belt-curve-speed / --belt-curve-blend): curves eased to their real length,
	// 0 = plain arcs as before (belt_curve_map.h).
	double curve_blend = 0.0;
	bool split_glide = true;  // belt_items.gd Job.split_glide (--belt-draw-split-glide)
	bool gone_order = true;
	bool pile_one = true;  // --belt-draw-pile: a copy's record points at its item's (else its own, as before)
	bool dump_parks = true;  // --belt-draw-dump-parks: a park dumped as the record's going (belt_items.gd)
	bool later_tick = true;  // --belt-draw-later-tick
	bool park_lat = false;  // --belt-draw-park-lattice
	bool turn_id = false;  // (turn_id) belt_lattice.gd turn_id (with item_turns): an item turned by its number
	std::unordered_map<i64, i64> nums_of;  // (turn_id) uid -> the simulation's number for it (belt_items.gd nums)
	int ask_mode = 0;  // --belt-sim-ask: 0 all (every failing lane every 3 s, as before), 1 view
	bool ask_near = true;  // --belt-sim-ask-near: a job's asks nearest the view first
	bool lat_no_bre = true;  // --belt-sim-lattice-no-bre
	bool anti_blink = true;  // --belt-draw-anti-blink
	bool ask_starving_splitters = false;  // wired to split_balance
	bool sim_no_bre = false;  // --belt-draw-sim-no-bre
	bool cap_fast = false;  // --belt-draw-cap-fast
	std::unordered_set<i64> sim_packed_param;
	bool cut_guard = false;  // --belt-draw-cut-guard
	std::unordered_map<i64, i64> _cut_resume_tick;
	bool dumping = false;
	bool removed_now = true;
	bool walk_handover = false;  // (--belt-walk-handover)
	std::unordered_set<i64> fresh_lanes;  // newly-loaded lanes whose initial items spawn at now
	std::unordered_set<i64> snapped_lanes;  // lanes whose snapshot has been applied
	std::unordered_set<i64> ch_applied_lanes;  // scratch: lanes with items applied during _apply_changes
	bool drop_glide = true;
	// (--belt-side-glide, belt-tjunction) An item the simulation puts through a side-load glides from where it is
	// drawn onto its new lane's motion over the ticks it takes to cross at its belt's speed (off: it jumps there).
	bool side_glide = true;
	i64 side_glides = 0;
	// (side-slide2) The smooth hand-over (default): one eased slide that starts with the item's drawn motion on the side
	// belt, curves into its lane and ends on its simulated motion, at about belt speed, side_glide_len times the ticks
	// the crossing takes (--belt-side-glide-len); side_glide_quick: the first glide (--belt-side-glide=quick).
	bool side_glide_quick = false;
	double side_glide_len = 3.0;
	void _side_glide(Item *it, const Vector3 &was, double ticks);
	// (--belt-verify-ease, belt-predict P9) A correction of a drawn item (a late read, an adopted prediction, a group
	// replaced) eases from where it is drawn onto its new motion instead of jumping: belt_items.gd Job._ease.
	bool ease_on = false;
	double ease_rate = 2.0;  // --belt-verify-ease-rate: belt steps a tick at most on top of its own motion
	double ease_max = 384.0;  // --belt-verify-ease-max (1/256 tile): a larger correction snaps
	// (--belt-verify-keep) An item gone from the simulation unconfirmed by the game (gone_why 0) while drawn is drawn on
	// with its lane for keep_ticks unless it comes back (then eased from there); a confirmed one goes at once.
	bool keep_on = false;
	int keep_ticks = 12;
	Ordered<Item *, bool> vkept;
	i64 eases = 0, ease_snaps = 0, ease_holds = 0, keeps = 0, keeps_back = 0, keeps_expired = 0;
	static constexpr double EASE_MIN = 4.0;  // belt_items.gd EASE_MIN: smaller corrections are taken as they are
	static constexpr double EASE_CAP = 17.92;  // belt_items.gd EASE_CAP: 0.07 tile a tick at most (0.14 a 30 fps frame)
	static constexpr double EASE_HOLD_BACK = 64.0;  // belt_items.gd EASE_HOLD_BACK: a backwards one past this holds still
	bool _ease(Item *it, const Vector3 &was);
	void _vkeep_sweep();
	void _side_slide(Item *it, const Vector3 &was, const Vector3 &vel0, double ticks);
	Vector3 _motion_at(const Item *it, double t);
	std::unordered_set<i64> dropped;  // lanes dropped in this job's messages
	std::unordered_set<i64> rm_set;  // (removed_now) lanes removed by brm in this job
	std::unordered_set<i64> brm_gone;  // (removed_now) uids dropped by brm in this job
	int plan_depth = 0;
	// Results
	Array written;
	Array unknown;
	i64 records_written = 0, changes = 0, coalesced = 0, early_n = 0, early_stop_n = 0, renewed = 0, gone_n = 0, parked = 0, unparked = 0;
	i64 early_tries = 0, ask_view = 0, ask_lat = 0, ask_out = 0, ask_held = 0, lat_parks = 0, lat_unparks = 0, drained = 0;
	i64 ask_far = 0, ask_far_held = 0;  // (W5b) far asks made and held (in ask_held too)
	std::unordered_set<i64> far_asked;  // (W5b) lanes last asked as far ones
	std::vector<i64> resend;
	Ref<Image> paths;
	std::vector<i64> dump_ids;
	std::vector<float> dump_recs;
	std::vector<i64> dump_gone;

	static i64 _chunk_key(int cx, int cz) { return (i64)(((uint64_t)(uint32_t)cx << 32) ^ (uint64_t)(uint32_t)cz); }
	static double _yaw_for(i64 seed);

public:
	// (--belt-item-yaw) the library-wide beltn::item_max_yaw: 0 every item faces one way, 0.35 = old.
	void set_item_max_yaw(double y) { beltn::item_max_yaw = y; }
	// (--item-lod-band-hyst) the library-wide beltn::band_hyst: 4.0 default, 1.5 = old.
	void set_band_hyst(double h) { beltn::band_hyst = h < 0.0 ? 0.0 : h; }
	double get_band_hyst() const { return beltn::band_hyst; }

private:
	static Arc _arc(const int32_t *m);
	Vector4 _point(i64 key, double pos) const;
	i64 _split_glide(const Item *it, i64 d) const;
	static Vector4 _point_m(const int32_t *m, const Arc *arc, double pos, double height);
	Vector2i _advance(i64 key, i64 pos, i64 d);
	bool _straight_kind(i64 key) const;
	Vector2 _dir(i64 key) const;
	Vector3 _at(const Item *it, double t) const;
	bool _set_view();
	bool _in_view(i64 key, i64 pos, i64 reach) const;
	bool _on_lat(i64 key, i64 pos, i64 reach) const;
	int _hide_why(i64 key, i64 pos, i64 reach, i64 v) const;
	void _set_lat(Item *it, bool on);
	void _park(Item *it);
	void _unpark(Item *it);
	void _replan_parked();
	void _relattice(const PackedInt64Array &add, const PackedInt64Array &del, bool graph);
	void _lat_ahead();
	bool _stand_dropped(Item *it, i64 now);
	void _touch(Item *it);
	void _apply_changes(const Dictionary &ch);
	bool _held(i64 uid, const std::unordered_set<i64> &held) const;
	void _hold(const Later &e, std::unordered_set<i64> &held, bool tried, i64 retry_at);
	void _file(i64 uid, Waiting &w);
	void _drain_due(i64 now);
	void _drain(i64 uid, i64 now, bool all);
	void _ask_mismatches(const Dictionary &ch);
	void _gauges();
	void _purge_waiting(i64 uid, std::unordered_set<i64> *held = nullptr);
	void _brm_cleanup();
	void _go_or_hold(i64 uid, i64 t, i64 now, std::unordered_set<i64> &held, int why = 0);
	void _go(i64 uid, int why = 0);
	void _apply_one(i64 uid, i64 item, i64 stack, i64 key, i64 pos, i64 t0, i64 v, i64 reach, i64 run);
	void _cut_at_stop(Item *it, i64 key, i64 pos, i64 t0, i64 now);
	bool _apply_early(i64 uid, i64 item, i64 stack, i64 key, i64 pos, i64 t0, i64 v, i64 reach, i64 run, i64 now,
			i64 *retry_at = nullptr);
	void _plan(Item *it);
	void _plan_path(Item *it, i64 dist);
	void _renew();
	void _keep_or_drop();
	void _remove(i64 uid);
	void _free_path(Item *it);
	void _mark(Item *it);
	void _set_count(Item *it, i64 n);
	void _place(Item *it);
	void _cap_models();
	bool _cam_moved() const;
	void _rekey(Item *it, i64 key);
	i64 _model_key(const Item *it) const;
	i64 _desired_3d_key(const Item *it, const Vector3 &pos, int cur_band) const;
	void _sweep_bands();
	void _set_unpark_key(Item *it, const Vector3 &pos);
	int _put(Kind *kind, SlotRef e);
	void _unplace(Item *it);
	void _write();
	void _records(const std::vector<SlotRef> &batch, int writing);
	void _compact(Kind *kind);
	Kind *_kind_of(i64 key);

protected:
	static void _bind_methods();

public:
	void set_sim(Object *p_sim);
	void set_small_pages(bool on) { records.set_small(on); }
	void set_curve_blend(double v);
	double get_curve_blend() const { return curve_blend; }
	void set_ask_starving_splitters(bool v) { ask_starving_splitters = v; }
	bool get_ask_starving_splitters() const { return ask_starving_splitters; }
	void set_sim_no_bre(bool v) { sim_no_bre = v; }
	bool get_sim_no_bre() const { return sim_no_bre; }
	void set_cap_fast(bool v) { cap_fast = v; }
	bool get_cap_fast() const { return cap_fast; }
	void set_cut_guard(bool v) { cut_guard = v; }
	bool get_cut_guard() const { return cut_guard; }
	// (--belt-walk-handover) Off: nothing kept for it. Turned on live: the lanes already drawn count as loaded.
	void set_walk_handover(bool v) {
		if (v == walk_handover) {
			return;
		}
		walk_handover = v;
		fresh_lanes.clear();
		snapped_lanes.clear();
		ch_applied_lanes.clear();
		if (v) {
			for (const auto &kv : lanes) {
				snapped_lanes.insert(kv.first);
			}
		}
	}
	bool get_walk_handover() const { return walk_handover; }
	Vector4 lane_point(i64 key, double pos) const { return _point(key, pos); }  // (tests) Job._point
	void set_lane(i64 key, const PackedInt32Array &meta);
	void drop_lane(i64 key);
	Dictionary run_job(const Dictionary &changes, const Dictionary &params);
	Array drawn(i64 key, double t);
	bool has_item(i64 uid) const { return items.has(uid); }
	// (--belt-draw-relook) This build reads the job's "relook" keys; belt_items.gd asks (has_method) and
	// falls back to a full job with a library built before it.
	bool has_relook() const { return true; }
	// (tests) The kind item `uid` is drawn as (belt_items.gd Item.key), 0 for none.
	i64 key_of(i64 uid) {
		Item **p = items.get(uid);
		return p == nullptr ? 0 : (*p)->key;
	}
	// An item's hide_at (the tick its record hides from on the drawn clock), -1 none or no such item (tests).
	double hide_of(i64 uid) {
		Item **it = items.get(uid);
		return it == nullptr ? -1.0 : (*it)->hide_at;
	}
	// An item's show_at (the tick its record shows from on the drawn clock), -1 none or no such item (tests).
	double show_of(i64 uid) {
		Item **it = items.get(uid);
		return it == nullptr ? -1.0 : (*it)->show_at;
	}
	Dictionary stats() const;

	BeltDrawNative();
	~BeltDrawNative();
};

} // namespace godot
