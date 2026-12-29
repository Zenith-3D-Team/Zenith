#pragma once
// The bridge's belt playback readings (`pb`, docs/PROTOCOL.md; --belt-playback=live) as they come: which are kept, which
// are late, when everything known is forgotten, and the counts in Bridge.stats (client/scripts/net/belt_playback.gd
// lists them). Main thread only (Bridge._handle), one call a message; what is kept goes to the drawing
// (BeltLinesDrawNative::set_playback_live) through beltlive::Live's inbox. GPL-3.0 like the rest of Zenith.

#include "belt_playback_live.h"

#include <memory>
#include <unordered_map>

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>

namespace godot {

class BeltPlaybackLive : public RefCounted {
	GDCLASS(BeltPlaybackLive, RefCounted)

public:
	void take(const Dictionary &msg, Dictionary stats);
	// The drawing's counts (docs/SWITCHES.md, --belt-playback), as of its last frame.
	Dictionary drawn_stats() const;
	std::shared_ptr<beltlive::Live> live() const { return live_; }

protected:
	static void _bind_methods();

private:
	static constexpr int64_t WINDOW = 30; // how many ticks a message may come out of order
	static constexpr int64_t RESTART = 3600; // a gap or a step back this long is another game loaded
	static constexpr int64_t FORGET_READINGS = 10; // a lane not listed for this many readings has left
	static constexpr int64_t DROP_EVERY = 600; // how often such lanes are dropped, ticks
	static constexpr int64_t STATS_EVERY = 15;

	std::shared_ptr<beltlive::Live> live_ = std::make_shared<beltlive::Live>();
	int64_t next_ = -1; // the tick judged next, -1: not playing
	int64_t newest_ = -1;
	int64_t first_ = -1; // the first tick since the last start
	int64_t stop_ = -1; // the newest tick a stop was told on
	int64_t e_ = 0;
	int64_t dropped_ = 0, told_ = 0;
	std::unordered_map<int64_t, int64_t> left_; // tick -> parts still to come
	std::unordered_map<int64_t, int64_t> lane_k_; // lane -> the tick it was last listed on

	void judge(int64_t last, Dictionary &stats);
	bool note_lanes(const beltlive::Msg &m, Dictionary &stats);
};

} // namespace godot
