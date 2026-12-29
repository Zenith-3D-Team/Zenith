// BeltLinesDrawNative with --belt-v2-playback=<file> (Experimental, group belt-playback): frame()'s buffers filled from
// recorded readings (belt_playback.h) instead of Belt v2's items, on v2's own lane geometry, at the drawn tick v2 asked
// for. Nothing is predicted: an item in both readings goes evenly along its lanes from one place to the other, one only
// in the earlier stays there until the later, one only in the later appears then. Outside the recording v2 draws as
// ever. post_frame_cpu() and truth_points() read the buffers as they do v2's. GPL-3.0 like the rest of Zenith.

#include "belt_lines_draw_native.h"
#include "belt_playback.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>

#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>

using namespace godot;

struct BeltLinesDrawNative::Playback {
	beltplay::Samples samples;
	std::vector<Geo> geo; // by the file's lane: v2's own where it has the lane, else the recorded path
	std::vector<uint8_t> own; // 1: v2 has the lane
	int64_t geo_metas = -1; // metas_gen_ the geometry is made from
	std::unordered_map<int64_t, std::vector<float>> rows; // kind key -> its instances
	int64_t reached = -1; // the newest game tick the client has been given
	int64_t frames = 0, v2_frames = 0, violations = 0, lanes_recorded = 0, items_recorded = 0;
	std::vector<int32_t> frame_us; // each frame's time (stats)
};

namespace {
int64_t playback_now_us() {
	return std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
} // namespace

bool BeltLinesDrawNative::load_playback(const String &path) {
	pb_.reset();
	const PackedByteArray packed = FileAccess::get_file_as_bytes(path);
	const PackedByteArray raw = packed.is_empty() ? packed : packed.decompress_dynamic(-1, FileAccess::COMPRESSION_GZIP);
	if (raw.size() < 4 || raw.size() % 4 != 0) {
		return false;
	}
	std::vector<uint32_t> words(size_t(raw.size() / 4));
	std::memcpy(words.data(), raw.ptr(), size_t(raw.size()));
	auto pb = std::make_shared<Playback>();
	if (!pb->samples.load(std::move(words))) {
		return false;
	}
	pb_ = pb;
	return true;
}

void BeltLinesDrawNative::set_playback_reached(int64_t tick) {
	if (pb_) {
		pb_->reached = tick;
	}
}

bool BeltLinesDrawNative::playback_covers(double drawn) const {
	if (!pb_) {
		return false;
	}
	const bool in = pb_->samples.at_or_before(drawn) >= 0 && pb_->reached >= pb_->samples.tick(0);
	pb_->v2_frames += in ? 0 : 1;
	return in;
}

// Every recorded lane's drawn shape, made again when the drawing is given lanes. Under the tables' lock: the metas are
// the capture's too.
void BeltLinesDrawNative::playback_geo() {
	Playback &pb = *pb_;
	if (pb.geo_metas == metas_gen_.load(std::memory_order_acquire)) {
		return;
	}
	std::lock_guard<std::mutex> lk(tables_mx_);
	pb.geo_metas = metas_gen_.load(std::memory_order_acquire);
	const size_t n = pb.samples.lanes.size();
	pb.geo.assign(n, Geo());
	pb.own.assign(n, 0);
	pb.lanes_recorded = 0;
	for (size_t i = 0; i < n; ++i) {
		const beltplay::Lane &l = pb.samples.lanes[i];
		auto it = metas_.find(l.key);
		if (it != metas_.end()) {
			pb.geo[i] = geo_from_meta(it->second);
			pb.own[i] = 1;
			continue;
		}
		pb.lanes_recorded += l.hidden ? 0 : 1;
	}
}

// Where an item is drawn on the file's lane `p.lane`; false under the ground.
bool BeltLinesDrawNative::playback_point(int32_t lane, double place, float &x, float &z) const {
	const beltplay::Lane &l = pb_->samples.lanes[size_t(lane)];
	const Geo &g = pb_->geo[size_t(lane)];
	const bool own = pb_->own[size_t(lane)] != 0;
	if (own ? g.hidden : l.hidden) {
		return false;
	}
	const int n = own ? g.n : int(l.pts.size() / 2);
	const double f = std::min(std::max(place / double(l.length), 0.0), 1.0) * double(n - 1);
	const int i = std::min(int(f), n - 2);
	const float w = float(f - i);
	if (own) {
		x = g.x[i] + (g.x[i + 1] - g.x[i]) * w;
		z = g.z[i] + (g.z[i + 1] - g.z[i]) * w;
		return true;
	}
	const int32_t *p = l.pts.data() + size_t(i) * 2;
	x = (float(p[0]) + float(p[2] - p[0]) * w) / 256.0f;
	z = (float(p[1]) + float(p[3] - p[1]) * w) / 256.0f;
	return true;
}

void BeltLinesDrawNative::put_item(int64_t uid, int64_t var, int32_t stack, const KindInfo &ki, const Vector3 &pos,
		std::vector<float> &out, int &n, Vector3 &lo, Vector3 &hi) {
	const float jitter = float((beltn::lattice_hash(uid, 17) >> 16) & 65535u) / 32767.5f - 1.0f;
	const double yaw = beltn::item_max_yaw == 0.0 ? 0.0 : beltn::yaw_for(uid);
	const int copies = std::max(1, std::min(stack, MAX_PILE));
	for (int copy = 0; copy < copies; ++copy) {
		const double turn = yaw + PILE_TURN * copy;
		const float cs = float(std::cos(turn)), sn = float(std::sin(turn));
		const float y = pos.y + ki.lift + ki.pile * float(copy);
		const float row[STRIDE] = { cs, 0.0f, sn, pos.x, 0.0f, 1.0f, 0.0f, y, -sn, 0.0f, cs, pos.z,
			float(var) + (copy > 0 ? 128.0f : 0.0f), jitter, 0.0f, SHOW_CLOCK };
		out.insert(out.end(), row, row + STRIDE);
		const Vector3 at(pos.x, y, pos.z);
		lo = n == 0 ? at : Vector3(std::min(lo.x, at.x), std::min(lo.y, at.y), std::min(lo.z, at.z));
		hi = n == 0 ? at : Vector3(std::max(hi.x, at.x), std::max(hi.y, at.y), std::max(hi.z, at.z));
		n++;
	}
}

void BeltLinesDrawNative::playback_put(int64_t uid, int32_t kind, int32_t stack, const KindInfo &ki, const Vector3 &pos) {
	const int64_t var = ki.variants > 1 ? beltn::lattice_variant(uid, 0, ki.variants) : 0;
	const int64_t key = int64_t(kind) + var * VARIANT_STEP;
	KeyBuf &kb = bufs_[key];
	put_item(uid, var, stack, ki, pos, pb_->rows[key], kb.n, kb.lo, kb.hi);
}

// The gathered rows as the buffers frame() leaves, and its list of changed kinds.
Array BeltLinesDrawNative::playback_upload() {
	Array changed;
	for (auto &kv : bufs_) {
		KeyBuf &kb = kv.second;
		if (kb.n == 0 && kb.sent_n == 0) {
			continue;
		}
		const int cap = ((kb.n + 255) / 256) * 256;
		kb.buf.resize(int64_t(cap) * STRIDE);
		if (cap > 0) {
			const std::vector<float> &rows = pb_->rows[kv.first];
			float *w = kb.buf.ptrw();
			std::memcpy(w, rows.data(), sizeof(float) * rows.size());
			std::memset(w + rows.size(), 0, sizeof(float) * (size_t(cap) * STRIDE - rows.size()));
			kb.bounds = AABB(kb.lo, kb.hi - kb.lo).grow(1.0);
		}
		kb.cap = cap;
		kb.hash_ok = false;
		kb.bounds_sent = kb.bounds;
		kb.sent_n = kb.n;
		Array e;
		e.push_back(kv.first);
		e.push_back(kb.n);
		e.push_back(cap);
		e.push_back(1);
		changed.push_back(e);
	}
	return changed;
}

Array BeltLinesDrawNative::frame_playback(const FrameCfg &cfg, double drawn) {
	const int64_t t_start = playback_now_us();
	Playback &pb = *pb_;
	playback_geo();
	int64_t i = pb.samples.at_or_before(drawn);
	double u = 0.0;
	if (drawn > double(pb.samples.tick(size_t(i)))) { // (between two readings: the later one is needed)
		const int64_t t0 = pb.samples.tick(size_t(i)), t1 = pb.samples.tick(size_t(i) + 1);
		u = (drawn - double(t0)) / double(t1 - t0);
	}
	if (pb.samples.tick(size_t(i)) > pb.reached || (u > 0.0 && pb.samples.tick(size_t(i) + 1) > pb.reached)) {
		// a reading the client can't have yet: the newest it can have, standing
		pb.violations++;
		u = 0.0;
		while (i > 0 && pb.samples.tick(size_t(i)) > pb.reached) {
			i--;
		}
	}
	pb.samples.seek(size_t(i));
	for (auto &kv : bufs_) {
		kv.second.n = 0;
	}
	for (auto &kv : pb.rows) {
		kv.second.clear();
	}
	int64_t drawn_n = 0;
	for (const beltplay::Move &m : pb.samples.moves) {
		const beltplay::Place p = pb.samples.place_of(m, u);
		float x = 0.0f, z = 0.0f;
		if (!playback_point(p.lane, p.place, x, z)) {
			continue;
		}
		const beltplay::Item &it = pb.samples.items[size_t(m.item)];
		KindInfo ki;
		if (cfg.kinds) {
			auto kit = cfg.kinds->find(it.kind);
			if (kit != cfg.kinds->end()) {
				ki = kit->second;
			}
		}
		playback_put(it.uid, it.kind, it.stack, ki, Vector3(x, cfg.height, z));
		pb.items_recorded += pb.own[size_t(p.lane)] ? 0 : 1;
		drawn_n++;
	}
	Array changed = playback_upload();
	const int64_t us = playback_now_us() - t_start;
	pb.frames++;
	pb.frame_us.push_back(int32_t(us));
	std::lock_guard<std::mutex> fl(frame_stats_mx_);
	st_drawn_ = drawn_n;
	st_eval_us_ += us;
	st_frames_++;
	st_frame_max_us_ = std::max(st_frame_max_us_, us);
	st_frames_over1_ += us > 1000 ? 1 : 0;
	return changed;
}

Dictionary BeltLinesDrawNative::playback_stats() const {
	Dictionary d;
	if (!pb_) {
		return d;
	}
	std::vector<int32_t> us = pb_->frame_us;
	std::sort(us.begin(), us.end());
	auto pct = [&us](double q) { return us.empty() ? 0 : int64_t(us[size_t(q * double(us.size() - 1))]); };
	d["samples"] = int64_t(pb_->samples.count());
	d["first"] = pb_->samples.tick(0);
	d["last"] = pb_->samples.tick(pb_->samples.count() - 1);
	d["frames"] = pb_->frames;
	d["v2_frames"] = pb_->v2_frames; // outside the recording: v2's own drawing
	d["violations"] = pb_->violations; // frames that would have needed a reading the client had not been given
	d["unjoined"] = pb_->samples.unjoined;
	d["lanes"] = int64_t(pb_->samples.lanes.size());
	d["lanes_recorded"] = pb_->lanes_recorded; // lanes v2 doesn't have, drawn on the recorded path
	d["items_recorded"] = pb_->items_recorded; // item-frames on them
	d["us_median"] = pct(0.5);
	d["us_p99"] = pct(0.99);
	d["us_max"] = pct(1.0);
	return d;
}
