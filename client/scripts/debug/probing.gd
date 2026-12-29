extends RefCounted
## True while --stutter-probe reads the client's own timings and counts: world.gd's prof (with
## anim.gd's and far_chunks.gd's shares of it), chunk_view.gd's counters and bridge.gd's slow
## messages are kept only then, so a normal game doesn't time each animated group every frame.
static var on := false

## True while --stutter-probe collects per-frame diagnostic stamps (--probe-stamps=off disables them
## so paired runs can compare probe stamp overhead on vs off). Always false outside probes.
static var stamps_on := false

## Main-thread times (µs) of the scripts' once-a-join work, by key, kept only while `on` (the probe
## shows a frame's share of each as w_<key>, and join_hitches.py names them): movers' (mv_*),
## decoratives' (dc_*), ground items' (gi_*), terrain textures' (tt_*).
static var prof := {}


## Adds the time since `t0` (Time.get_ticks_usec()) to `key`.
static func add(key: String, t0: int) -> void:
	if on:
		prof[key] = int(prof.get(key, 0)) + Time.get_ticks_usec() - t0


## Adds the time since `t0` (µs) to `key` while per-frame probe stamps are enabled.
static func stamp_add(key: String, t0: int) -> void:
	if on and stamps_on:
		prof[key] = int(prof.get(key, 0)) + Time.get_ticks_usec() - t0


## Adds `usec` directly to `prof[key]` while per-frame probe stamps are enabled.
static func stamp_add_usec(key: String, usec: int) -> void:
	if on and stamps_on and usec > 0:
		prof[key] = int(prof.get(key, 0)) + usec


## Counts of the client's rarer events while `on` (the spike log, debug_overlay.gd, names a slow frame's
## share of each): `dh_palette` Distant Horizon's colour table rebuilt, `item_models` an item model read,
## `hydrated` a chunk filled from the disk cache, `late_chunk_build` a chunk revealed first within NEAR_RING while walking.
static var counts := {}


static func count(key: String, n := 1) -> void:
	if on:
		counts[key] = int(counts.get(key, 0)) + n


## Increments `counts[key]` while per-frame probe stamps are enabled.
static func stamp_count(key: String, n := 1) -> void:
	if on and stamps_on and n != 0:
		counts[key] = int(counts.get(key, 0)) + n


## The slowest message bridge.gd handled since the spike log last looked (once a frame), while `on`:
## [type, µs].
static var slowest_message: Array = ["", 0]


static func note_message(t: String, usec: int) -> void:
	if on and usec > int(slowest_message[1]):
		slowest_message = [t, usec]
	if on and per_message:
		prof["msg_" + t] = int(prof.get("msg_" + t, 0)) + usec


## (--spike-log-all) Each message type's handling time summed into `prof` as msg_<type> too.
static var per_message := false


## The calling thread's CPU time in µs (user + kernel; JobPoolNative.thread_cpu_usec), or -1 without the native
## library (cam-spike F0: the stutter probe's and the spike log's `cpu`; Windows counts it in ~15.6 ms ticks).
static func thread_cpu_usec() -> int:
	if ClassDB.class_has_method(&"JobPoolNative", &"thread_cpu_usec"):
		return int(ClassDB.class_call_static(&"JobPoolNative", &"thread_cpu_usec"))
	return -1
