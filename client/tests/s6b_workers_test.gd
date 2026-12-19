extends SceneTree
## p99-spike fixes S6b (perf/s6b), headless and muted:
##   1. --item-lod-worker: an item model's LOD1 search on a job thread gives the same mesh (triangle count, surfaces)
##      as the main-thread one, lod_mesh() waits for a search still running, poll_lods() applies a finished one; the
##      main-thread part is a fraction of the whole (printed). `=off`: lod_ahead() does nothing.
##      --item-lod-redress: a landed burst bumps lod_generation, not generation; ItemCards keeps its kinds (epoch).
##   2. --sound-parse-worker: SoundBank.working_sound_async() answers null and "pending" first, then the same loop
##      as working_sound() (needs the player's Factorio install: skipped without); `=off`: answered at once.
##   3. --sfx-loop-stagger: an Ogg loop starts at 0.0, a WAV at a random offset; off: Ogg random too.
##   godot --headless --audio-driver Dummy --path client -s res://tests/s6b_workers_test.gd
## Prints "S6B FAILS: n"; quits with 1 when any fail.

const ItemModels := preload("res://scripts/world/item_models.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const SoundFixtures := preload("res://tests/sound_fixtures.gd")

const LIMIT_MSEC := 60000

var _fails := 0
var _phase := 0
var _until := 0
var _mesh_c: ArrayMesh = null
var _loop_async: SoundBank.Loop = null


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


## The generation a burst of landed LOD1s bumps: lod_generation with --item-lod-redress (the default), else generation.
func _lgen() -> int:
	return ItemModels.lod_generation if ItemModels.lod_redress else ItemModels.generation


## --item-lod-redress: a landed burst leaves `generation` (packs) alone, so ItemCards keeps its kinds and buffers (no
## epoch change: the belt job doesn't write every item again); lod_landed_after() names the landed meshes. Off: the
## burst bumps `generation` and begin() makes every kind again (epoch bumped), as before.
func _redress_checks() -> void:
	_check(ItemModels.lod_redress, "--item-lod-redress is on by default")
	var cards = load("res://scripts/world/item_cards.gd").new()
	root.add_child(cards)
	cards.begin()
	var epoch0: int = cards.epoch
	var gen0 := ItemModels.generation
	var lgen0 := ItemModels.lod_generation
	var h := _dense_mesh()
	ItemModels.lod_mesh_soon(h)
	_land_all()
	_check(ItemModels.generation == gen0 and ItemModels.lod_generation == lgen0 + 1,
		"redress on: the landing bumps lod_generation (%d -> %d), not generation (%d -> %d)" % [lgen0, ItemModels.lod_generation, gen0, ItemModels.generation])
	_check(ItemModels.lod_landed_after(lgen0).has(h.get_instance_id()), "lod_landed_after names the landed mesh")
	_check(not ItemModels.lod_landed_after(ItemModels.lod_generation).has(h.get_instance_id()), "and not after its generation")
	cards.begin()
	_check(cards.epoch == epoch0, "redress on: begin() after the landing keeps the kinds (epoch %d -> %d)" % [epoch0, cards.epoch])
	_check(cards._lod_gen_seen == ItemModels.lod_generation, "begin() looked at the landing")
	ItemModels.lod_redress = false
	var k := _dense_mesh()
	ItemModels.lod_mesh_soon(k)
	_land_all()
	cards.begin()
	_check(ItemModels.generation == gen0 + 1 and cards.epoch == epoch0 + 1,
		"redress off: the landing bumps generation and begin() makes every kind again (epoch %d -> %d)" % [epoch0, cards.epoch])
	ItemModels.lod_redress = true
	cards.queue_free()


func _land_all() -> void:
	var polls := 0
	while (not ItemModels._lod_queue.is_empty() or not ItemModels._lod_jobs.is_empty()) and polls < 2000:
		ItemModels._lod_queue_frame = -1
		ItemModels.poll_lods()
		polls += 1
		OS.delay_msec(1)
	ItemModels._lod_queue_frame = -1
	ItemModels.poll_lods()


## A dense own-colour mesh (a UV sphere), made the way item_models.gd makes its meshes (arrays kept with it).
func _dense_mesh() -> ArrayMesh:
	var sphere := SphereMesh.new()
	sphere.radial_segments = 96
	sphere.rings = 48
	var arrays := sphere.get_mesh_arrays()
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var cols := PackedColorArray()
	cols.resize(verts.size())
	for i in verts.size():
		cols[i] = Color(0.5 + verts[i].x, 0.5, 0.5 + verts[i].y, 1.0)
	arrays[Mesh.ARRAY_COLOR] = cols
	var out := ArrayMesh.new()
	ItemModels._add(out, arrays)
	return out


func _initialize() -> void:
	_until = Time.get_ticks_msec() + LIMIT_MSEC
	# --- 1. item LOD1 on a worker ----------------------------------------------------------------------------
	_check(ItemModels.item_geom_lod, "item geometric LOD is on by default")
	_check(ItemModels.lod_worker, "--item-lod-worker is on by default")
	JobPool.native()  # the pool's first start is not what is measured
	var a := _dense_mesh()
	var t0 := Time.get_ticks_usec()
	var lod_a := ItemModels.lod_mesh(a)
	var whole_ms := (Time.get_ticks_usec() - t0) / 1000.0
	_check(lod_a != null and lod_a != a and ItemModels._mesh_tri_count(lod_a) < ItemModels._mesh_tri_count(a),
		"the main-thread LOD1 simplifies the mesh")
	var b := _dense_mesh()
	ItemModels.lod_ahead(b)
	_check(not b.has_meta(ItemModels.LOD1_META), "lod_ahead only queues: nothing on the mesh yet")
	t0 = Time.get_ticks_usec()
	ItemModels.poll_lods()  # starts the queued search (the main thread's part)
	var main_ms := (Time.get_ticks_usec() - t0) / 1000.0
	_check(ItemModels._lod_jobs.has(b.get_instance_id()), "the search runs as a job")
	var lod_b := ItemModels.lod_mesh(b)  # waits for it
	_check(lod_b != null and lod_b == b.get_meta(ItemModels.LOD1_META), "lod_mesh() waited for the job and kept its mesh")
	_check(ItemModels.lods_later >= 1, "one search finished on a worker (%d)" % ItemModels.lods_later)
	_check(ItemModels._mesh_tri_count(lod_b) == ItemModels._mesh_tri_count(lod_a)
		and lod_b.get_surface_count() == lod_a.get_surface_count(),
		"worker LOD1 == main-thread LOD1: %d vs %d triangles" % [ItemModels._mesh_tri_count(lod_b), ItemModels._mesh_tri_count(lod_a)])
	# Main-thread cost over 6 more meshes, each way (the second way's start is the queue's one a frame).
	var sync_total := 0.0
	var start_total := 0.0
	var apply_total := 0.0
	for i in 6:
		var m1 := _dense_mesh()
		t0 = Time.get_ticks_usec()
		ItemModels.lod_mesh(m1)
		sync_total += (Time.get_ticks_usec() - t0) / 1000.0
		var m2 := _dense_mesh()
		t0 = Time.get_ticks_usec()
		ItemModels._lod_start(m2)
		start_total += (Time.get_ticks_usec() - t0) / 1000.0
		var id := m2.get_instance_id()
		while not JobPool.task_done(int((ItemModels._lod_jobs[id] as Array)[0]), "lods"):
			OS.delay_msec(1)
		t0 = Time.get_ticks_usec()
		ItemModels._lod_done(id)
		apply_total += (Time.get_ticks_usec() - t0) / 1000.0
	print("item LOD1 (headless, per mesh, ~%d tris): all on the main thread %.2f ms; with the worker the main thread %.2f ms (start %.2f + apply %.2f); first mesh %.2f ms vs %.2f ms"
		% [ItemModels._mesh_tri_count(a), sync_total / 6.0, (start_total + apply_total) / 6.0, start_total / 6.0, apply_total / 6.0, whole_ms, main_ms])
	# lod_mesh_soon(): the model itself while the search is queued/running, the LOD1 once it landed (the LOD generation bumped: --item-lod-redress's lod_generation, else generation).
	var e := _dense_mesh()
	var gen0 := _lgen()
	_check(ItemModels.lod_mesh_soon(e) == e and ItemModels.lod_pending(e), "lod_mesh_soon: the whole model while the LOD1 is queued")
	_check(ItemModels.lod_material_for(e) == ItemModels.material_for(e) and not e.has_meta(ItemModels.LOD1_MAT_META),
		"lod_material_for while pending: the plain material, not kept")
	ItemModels._lod_queue_frame = -1
	ItemModels.poll_lods()
	var id_e := e.get_instance_id()
	while ItemModels._lod_jobs.has(id_e) and not JobPool.task_done(int((ItemModels._lod_jobs[id_e] as Array)[0]), "lods"):
		OS.delay_msec(1)
	ItemModels._lod_queue_frame = -1
	ItemModels.poll_lods()
	_check(e.has_meta(ItemModels.LOD1_META) and ItemModels.lod_mesh_soon(e) == e.get_meta(ItemModels.LOD1_META), "lod_mesh_soon: the LOD1 once it landed")
	_check(_lgen() == gen0 + 1, "generation bumped once for the landed LOD1")
	# A burst: N queued LODs landing over several polls bump generation exactly once, when the last has landed.
	var burst: Array[ArrayMesh] = []
	for i in 4:
		var bm := _dense_mesh()
		ItemModels.lod_mesh_soon(bm)
		burst.append(bm)
	var gen1 := _lgen()
	var polls := 0
	var bumps_early := 0
	while (not ItemModels._lod_queue.is_empty() or not ItemModels._lod_jobs.is_empty()) and polls < 2000:
		ItemModels._lod_queue_frame = -1
		ItemModels.poll_lods()
		polls += 1
		if _lgen() != gen1 and (not ItemModels._lod_queue.is_empty() or not ItemModels._lod_jobs.is_empty()):
			bumps_early += 1
		OS.delay_msec(1)
	ItemModels._lod_queue_frame = -1
	ItemModels.poll_lods()
	_check(bumps_early == 0, "no generation bump while LODs are still queued or running")
	_check(_lgen() == gen1 + 1, "a burst of 4 LODs bumped generation exactly once (%d)" % (_lgen() - gen1))
	_check(burst.all(func(m: ArrayMesh) -> bool: return m.has_meta(ItemModels.LOD1_META)), "every burst mesh has its LOD1")
	# lod_mesh on a mesh lod_mesh_soon was asked about: inline, and its soon-callers are flagged to pick the LOD1 up.
	var g := _dense_mesh()
	ItemModels.lod_mesh_soon(g)
	var gen2 := _lgen()
	ItemModels.lod_mesh(g)
	ItemModels._lod_queue_frame = -1
	ItemModels.poll_lods()
	_check(_lgen() == gen2 + 1, "inline search of a soon-asked mesh bumps generation once")
	# A queued mesh asked for with lod_mesh() is searched inline and leaves the queue.
	var f := _dense_mesh()
	ItemModels.lod_ahead(f)
	_check(ItemModels.lod_mesh(f) != null and not ItemModels._lod_queue.has(f), "lod_mesh on a queued mesh: inline, off the queue")
	_redress_checks()
	_mesh_c = _dense_mesh()
	ItemModels.lod_ahead(_mesh_c)
	ItemModels.lod_worker = false
	var d := _dense_mesh()
	ItemModels.lod_ahead(d)
	_check(not ItemModels._lod_queue.has(d), "--item-lod-worker=off: lod_ahead does nothing")
	var lod_d := ItemModels.lod_mesh(d)
	_check(ItemModels._mesh_tri_count(lod_d) == ItemModels._mesh_tri_count(lod_a), "off: the same LOD1 on the main thread")
	ItemModels.lod_worker = true

	# --- 3. loop offsets ---------------------------------------------------------------------------------
	var ogg := AudioStreamOggVorbis.load_from_buffer(SoundFixtures.bytes(SoundFixtures.LONG))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_8_BITS
	wav.mix_rate = 8000
	wav.data = _zeros(8000)
	_check(ogg != null and ogg.get_length() > 0.2, "the test's Ogg loads (%s)" % [str(ogg.get_length() if ogg != null else -1)])
	var ogg_max := 0.0
	var wav_max := 0.0
	for i in 40:
		ogg_max = maxf(ogg_max, Sfx._loop_offset(ogg))
		wav_max = maxf(wav_max, Sfx._loop_offset(wav))
	_check(ogg_max == 0.0, "an Ogg loop starts at 0.0 (no synchronous seek)")
	_check(wav_max > 0.0, "a WAV loop keeps its random offset")
	Sfx.loop_stagger = false
	ogg_max = 0.0
	for i in 40:
		ogg_max = maxf(ogg_max, Sfx._loop_offset(ogg))
	_check(ogg_max > 0.0, "--sfx-loop-stagger=off: an Ogg loop starts at a random point as before")
	Sfx.loop_stagger = true

	# --- 2. working sound parse ----------------------------------------------------------------------------
	if SoundBank.data_dir() == "":
		print("skip sound parse: no Factorio install")
		_phase = 99
		return
	SoundBank.prepare()
	_until = Time.get_ticks_msec() + LIMIT_MSEC


func _zeros(n: int) -> PackedByteArray:
	var p := PackedByteArray()
	p.resize(n)
	return p


func _process(_delta: float) -> bool:
	if _phase == 0 and _mesh_c != null:
		# poll_lods() applies a finished search by itself, a frame at a time.
		ItemModels.poll_lods()
		if _mesh_c.has_meta(ItemModels.LOD1_META):
			_check(ItemModels._lod_jobs.is_empty(), "poll_lods() left no job behind")
			_mesh_c = null
		elif Time.get_ticks_msec() > _until and _until > 0:
			_check(false, "poll_lods() never applied the search")
			_mesh_c = null
	if _phase == 99:
		return _finish()
	if _phase == 0 and _mesh_c == null:
		_phase = 1
	if _phase == 1:
		if SoundBank._ready:
			_phase = 2
		elif Time.get_ticks_msec() > _until:
			print("skip sound parse: the sound scan did not finish in time")
			return _finish()
		return false
	if _phase == 2:
		var entity := "assembling-machine-2"
		if not SoundBank._entity_ws.has(entity):
			print("skip sound parse: no working_sound for ", entity)
			return _finish()
		SoundBank.parse_worker = false
		var t0 := Time.get_ticks_usec()
		var off := SoundBank.working_sound_async(entity)
		var sync_ms := (Time.get_ticks_usec() - t0) / 1000.0
		_check(not SoundBank.working_pending(entity), "--sound-parse-worker=off: nothing pending")
		_check(off != null and SoundBank._working.has(entity), "off: parsed and answered at once")
		var want_files: PackedStringArray = off.sound.files if off != null else PackedStringArray()
		SoundBank._working.erase(entity)
		SoundBank.parse_worker = true
		t0 = Time.get_ticks_usec()
		var first := SoundBank.working_sound_async(entity)
		print("working_sound (headless, %s): parsed on the asking thread %.2f ms; with the worker the asking thread %.2f ms" % [entity, sync_ms, (Time.get_ticks_usec() - t0) / 1000.0])
		_check(first == null and SoundBank.working_pending(entity), "on: null and pending at the first ask")
		_until = Time.get_ticks_msec() + LIMIT_MSEC
		_phase = 3
		set_meta("want", want_files)
		return false
	if _phase == 3:
		var entity := "assembling-machine-2"
		var got := SoundBank.working_sound_async(entity)
		if got == null and SoundBank.working_pending(entity):
			if Time.get_ticks_msec() > _until:
				_check(false, "the parse never finished")
				return _finish()
			return false
		_check(got != null, "the parsed loop arrives")
		if got != null:
			_check(got.sound.files == (get_meta("want") as PackedStringArray), "same sound files as the on-thread parse (%d)" % got.sound.files.size())
		_check(SoundBank.parsed_later == 1, "one parse finished on a worker (%d)" % SoundBank.parsed_later)
		# asked for here and now: waited for.
		SoundBank._working.erase("stone-furnace")
		var n_before := SoundBank.parsed_later
		var f1 := SoundBank.working_sound_async("stone-furnace")
		var f2 := SoundBank.working_sound("stone-furnace")
		_check(f2 == null or f2.sound.files.size() > 0, "working_sound() waits for a parse in flight")
		_check(f1 == null, "a first async ask for a parsed entity is null")
		_check(SoundBank.parsed_later >= n_before, "no second parse of the same entity")
		return _finish()
	return false


func _finish() -> bool:
	JobPool.quit()
	print("S6B FAILS: ", _fails)
	quit(1 if _fails > 0 else 0)
	return true
