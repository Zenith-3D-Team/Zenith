extends RefCounted
## How Zenith writes a file the player would miss: settings, keys, pins, blueprints, worlds' notes, add-ons' data.
##
## Godot says OK for a file of which nothing arrived: on a full disk ConfigFile.save(), store_buffer() and
## DirAccess.copy_absolute() all do, since the error only comes when the last part is handed to the system. So the new file is
## written beside the old one, put on the disk, read back and compared, and only then takes the old one's name, in one step.
## Anything wrong before that leaves the old file as it was, and the player is told (tell(), shown by front_end.gd).
##
## read() is the other half: the first good look at a file in a session leaves a spare copy beside it. A file found empty or
## damaged later (an older Zenith on a full disk, a power cut) is put right from it instead of starting from nothing.

const NativeLibrary := preload("res://scripts/native_library.gd")
const NATIVE_CLASS := &"MenuCoreNative"

## The new file while it is written (PART and this program's process id, part_of()), and the old one for the moment the native library is missing and two renames do the swap.
const PART := ".zenith-part"
const OLD := ".zenith-old"
## The copy of the last start that found the file good, and a damaged file kept for whoever wants to look into it.
const SPARE := ".zenith-spare"
const BROKEN := ".zenith-broken"
## A ConfigFile with nothing in it: never an empty file, which is what a full disk leaves.
const EMPTY_CFG := "; nothing kept\n"
## The "format" of Zenith's own notes (saves-moved.json, save-choices.json, ...); without one it is this. A change that an older Zenith
## would spoil has to raise it.
const NOTE_FORMAT := 1
const HELD_NOW := "another program has it open"
const SOON_SEC := 1.0
## A part this old was left by a crash: a write takes seconds, and a younger one may be another running Zenith's.
const PART_OLD_SEC := 600

static var _nat: RefCounted = null
static var _spared := {}  # path -> true: its spare is of this session
static var _said := {}  # path -> what was said of it, until it can be written again
static var _untold := PackedStringArray()
static var _held := {}  # path -> true: there at its last read(), and it couldn't be opened
static var _mutex := Mutex.new()  # _said, _untold and _held: a worker thread writes files too

## Tests: how many bytes of a file reach the disk (-1 all), and the free space the disk claims (-1 the real one).
static var arrives_for_test := -1
static var space_for_test := -1
static var locked_for_test := ""  # a file that look() can't open
static var no_native_for_test := false
static var system_for_test := Callable()  # (from, to): what the system answers to place(): "cannot", another text, or null to ask it
static var before_place_for_test := Callable()  # (to): in the last instant before place() gives a file its name
static var flush_for_test := Callable()  # called where the disk is waited for (a slow one)
static var later_for_test := 0  # seconds the clock is ahead, for the age of parts


static func native() -> RefCounted:
	if no_native_for_test:
		return null
	if _nat == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(NATIVE_CLASS):
			var nat: RefCounted = ClassDB.instantiate(NATIVE_CLASS)
			if nat.has_method("file_replace"):  # (an older library has the class without it)
				_nat = nat
	return _nat


# --- writing ---------------------------------------------------------------------------------

## Writes `path` whole or not at all: "" or what went wrong, and then the file is as it was. `what` names it for the player
## ("your settings"), who is told; "" tells nobody.
static func write_text(path: String, text: String, what := "") -> String:
	return write_bytes(path, text.to_utf8_buffer(), what)


static func write_cfg(path: String, cfg: ConfigFile, what := "") -> String:
	return write_text(path, cfg_text(cfg), what)


static func cfg_text(cfg: ConfigFile) -> String:
	var text := cfg.encode_to_text()
	return text if text.strip_edges() != "" else EMPTY_CFG


static func write_bytes(path: String, bytes: PackedByteArray, what := "") -> String:
	var to := real_path(path)
	if FileAccess.file_exists(to) and FileAccess.get_size(to) == bytes.size() and FileAccess.get_file_as_bytes(to) == bytes:
		return _done(to, "", what)
	DirAccess.make_dir_recursive_absolute(to.get_base_dir())
	var why := ""
	var part := part_of(to)
	var f := FileAccess.open(part, FileAccess.WRITE)
	if f == null:
		why = "%s can't be written to (%s)" % [to.get_base_dir(), error_string(FileAccess.get_open_error())]
	else:
		f.store_buffer(bytes)
		f.close()
		why = arrived(part, bytes.size(), func() -> bool: return FileAccess.get_file_as_bytes(part) == bytes)
	if why == "":
		why = swap(part, to)
	if why != "":
		_remove(part)
	return _done(to, why, what)


## Copies a file, compared with the original. `over`: one that is there is replaced; else that is what went wrong.
static func copy(from: String, path: String, over := false, what := "") -> String:
	const THERE := "there is a file with this name already"
	var to := real_path(path)
	if not over and FileAccess.file_exists(to):
		return _done(to, THERE, what)
	var why := copy_to_part(from, to)
	if why == "":
		why = swap(part_of(to), to) if over else place(part_of(to), to)
	if why == "there":
		why = THERE
	if why != "":
		_remove(part_of(to))
	return _done(to, why, what)


## The first half of copy(): `from` beside `to`, whole and on the disk.
static func copy_to_part(from: String, to: String) -> String:
	var dir := to.get_base_dir()
	if DirAccess.make_dir_recursive_absolute(dir) != OK and not DirAccess.dir_exists_absolute(dir):
		return "the folder %s can't be made" % dir
	_clear_parts(to)  # (a save's part is big: not left to pile up)
	var size := FileAccess.get_size(from)
	var left := space_left(dir)
	var needed := size + (16 * 1048576 if from.ends_with(".zip") else 65536)  # (Factorio writes beside a save, too)
	if left >= 0 and left < needed:
		return "the disk is full: %.0f MB more needed in %s" % [ceilf((needed - left) / 1048576.0), dir]
	var part := part_of(to)
	var said := DirAccess.copy_absolute(from, part)
	if said != OK:
		return "the new file can't be written in %s (%s)" % [dir, error_string(said)]
	return arrived(part, size, func() -> bool: return FileAccess.get_sha256(part) == FileAccess.get_sha256(from))


## Whether all of a file just written is on the disk: "" or why not. `same` reads it back.
static func arrived(part: String, size: int, same: Callable) -> String:
	if arrives_for_test >= 0 and size > arrives_for_test:
		var f := FileAccess.open(part, FileAccess.READ_WRITE)
		f.resize(arrives_for_test)
		f.close()
	if flush_for_test.is_valid():
		flush_for_test.call()
	var nat := native()
	if nat != null:
		var flushed := str(nat.call("file_flush", ProjectSettings.globalize_path(part)))
		if flushed != "":
			return "the new file can't be written in %s (%s)" % [part.get_base_dir(), flushed]
	if (size >= 0 and FileAccess.get_size(part) != size) or not bool(same.call()):
		var left := space_left(part.get_base_dir())
		if left >= 0 and left < maxi(size, 65536):
			return "the disk with %s is full" % part.get_base_dir()
		return "the new file in %s isn't the same as what was written (is the disk full?)" % part.get_base_dir()
	return ""


## A file unpacked or copied where nothing was before, for which a look at its size will do (thousands of them, made again
## when one is missing). False when less than `size` bytes are there.
static func is_whole(file: String, size: int) -> bool:
	return (arrives_for_test < 0 or size <= arrives_for_test) and FileAccess.get_size(file) == size


## Whether a file of FileAccess.open_compressed() has all it says it has. Godot reads one that is cut off without a word,
## with something else in the part that is missing.
static func is_whole_compressed(file: String) -> bool:
	var f := FileAccess.open(file, FileAccess.READ)
	if f == null or f.get_length() < 24:
		return false
	f.seek(8)
	var block := f.get_32()
	var total := f.get_32()
	if block == 0 or total / block > f.get_length():
		return false
	var blocks := int(total / block) + 1
	var end := 16 + 4  # (the four letters it begins with are at its end again)
	var sizes := f.get_buffer(blocks * 4)
	for i in int(sizes.size() / 4):
		if i == blocks - 1 and total > 0 and total % block == 0 and f.get_length() == end + i * 4:
			return true  # (Zenith's own library writes no empty last block)
		end += sizes.decode_u32(i * 4)
	return sizes.size() == blocks * 4 and f.get_length() == end + blocks * 4


## Bytes free where `dir` is, -1 when it isn't known.
static func space_left(dir: String) -> int:
	if space_for_test >= 0:
		return space_for_test
	var d := DirAccess.open(dir)
	return d.get_space_left() if d != null else -1


## `from` takes `to`'s name and place. "" or what the system said; then both are as they were.
static func swap(from: String, to: String) -> String:
	from = ProjectSettings.globalize_path(from)
	to = ProjectSettings.globalize_path(to)
	var nat := native()
	if nat != null:
		var why := str(nat.call("file_replace", from, to))
		for i in 3 if OS.get_name() == "Windows" else 0:
			if why == "":
				break
			OS.delay_msec(20)  # (a virus scanner looks at a new file, and Windows refuses meanwhile)
			why = str(nat.call("file_replace", from, to))
		return why
	# Without the native library two renames, the old file kept until the new one is there (mend() puts it
	# back if the program ends between them).
	var had := FileAccess.file_exists(to)
	if had:
		var said := DirAccess.rename_absolute(to, to + OLD)
		if said != OK:
			return error_string(said)
	var said := DirAccess.rename_absolute(from, to)
	if said != OK:
		if had:
			DirAccess.rename_absolute(to + OLD, to)
		return error_string(said)
	if had:
		DirAccess.remove_absolute(to + OLD)
	return ""


## `from` gets the name `to`, but only while nothing has it: a file that came there since it was looked for stays, in the last
## instant too. "", "there", "drive" (another drive: nothing is copied), or what the system said; then both are as they were.
static func place(from: String, to: String) -> String:
	from = ProjectSettings.globalize_path(from)
	to = ProjectSettings.globalize_path(to)
	var nat := native()
	if before_place_for_test.is_valid():
		before_place_for_test.call(to)
	var why := ""
	if nat != null and nat.has_method("file_move"):
		why = _system_move(nat, from, to)
		for i in 3 if OS.get_name() == "Windows" else 0:
			if why in ["", "there", "drive", "cannot"]:
				break
			OS.delay_msec(20)
			why = _system_move(nat, from, to)
		if why in ["", "there", "drive"] or (why != "cannot" and OS.get_name() == "Windows"):
			return why
	# Without the native library, and on a file system that has neither such a rename nor a second name for a file (exFAT and some
	# network drives on a Mac, folders shared with a virtual machine; there the system's words differ): a look, and then the rename,
	# with a moment in between.
	if FileAccess.file_exists(to):
		return "there"
	var said := DirAccess.rename_absolute(from, to)
	return "" if said == OK else why if why not in ["", "cannot"] else error_string(said)


static func _system_move(nat: RefCounted, from: String, to: String) -> String:
	var said: Variant = system_for_test.call(from, to) if system_for_test.is_valid() else null
	return str(said) if said != null else str(nat.call("file_move", from, to))


## What a crash while writing `path` can have left beside it, put right: the old file back if it is missing, old parts gone.
static func mend(path: String) -> void:
	if path == "":
		return
	if FileAccess.file_exists(path + OLD):
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path + OLD)
		else:
			place(path + OLD, path)
	_clear_parts(path)


static func part_of(to: String) -> String:
	return "%s%s-%d" % [to, PART, OS.get_process_id()]


## Parts a crash left beside `path`, of any Zenith and of the name without a process id.
static func _clear_parts(path: String) -> void:
	for part in old_parts(path):
		DirAccess.remove_absolute(part)


## Those parts, not written to for PART_OLD_SEC.
static func old_parts(path: String) -> PackedStringArray:
	var out := PackedStringArray()
	var dir := path.get_base_dir()
	if not DirAccess.dir_exists_absolute(dir):
		return out
	var start := path.get_file() + PART
	var now := int(Time.get_unix_time_from_system()) + later_for_test
	for file in DirAccess.get_files_at(dir):
		if not file.begins_with(start):
			continue
		var id := file.substr(start.length())
		if id != "" and not (id.begins_with("-") and id.substr(1).is_valid_int()):
			continue
		var written := FileAccess.get_modified_time(dir.path_join(file))
		if written > 0 and now - written > PART_OLD_SEC:
			out.append(dir.path_join(file))
	return out


## The file itself: a link (settings kept elsewhere by the player) is followed, or the swap would put a file in its place.
static func real_path(path: String) -> String:
	var to := ProjectSettings.globalize_path(path)
	for i in 8:
		var dir := DirAccess.open(to.get_base_dir())
		if dir == null or not dir.is_link(to):
			break
		var next := dir.read_link(to).replace("\\", "/")
		if next == "":
			break
		to = next if next.is_absolute_path() else to.get_base_dir().path_join(next).simplify_path()
	return to


static func _remove(file: String) -> void:
	if FileAccess.file_exists(file):
		DirAccess.remove_absolute(file)


# --- writing on a worker thread ----------------------------------------------------------------
# The flush in arrived() waits for the disk: up to a second on a slow or busy one. What is written while a game runs must
# not make the main thread wait for that.

## How long settle() waits for a file that another thread is writing.
const SETTLE_MSEC := 10000

static var _queue := {}  # path -> [its newest text, or a Callable that writes it; what]
static var _busy := {}  # path -> [the same, what, the thread that writes it now]
static var _writer := false  # a worker is on its way through _queue, or will be
static var _queue_mutex := Mutex.new()  # the three; never held while a file is written


## write_text() on a worker thread, one file after the other. Of several texts for one file the newest is written, never an
## older one after it; waiting() has it until then, failed() says how it went. `text` may be a Callable that changes the file itself.
## Main thread.
static func send(path: String, text: Variant, what := "") -> void:
	native()  # (loaded here, not first in the worker)
	_queue_mutex.lock()
	var work: Variant = text
	if text is Callable and _queue.has(path) and _queue[path][0] is Callable:
		var first: Callable = _queue[path][0]
		work = func() -> void:
			first.call()
			(text as Callable).call()
	_queue[path] = [work, what]
	var start := not _writer
	_writer = true
	_queue_mutex.unlock()
	if start:
		# High: of low priority few run at once, and loading would stand still behind the disk. (Not preloaded: this script is
		# read before the switches are.)
		load("res://scripts/world/workers.gd").add(_write_all, true, "write files")


static func _write_all() -> void:
	while true:
		if _write_next():
			continue
		_queue_mutex.lock()
		var done := _queue.is_empty()
		if done:
			_writer = false
		_queue_mutex.unlock()
		if done:
			return
		OS.delay_msec(1)  # (a newer text of a file that settle() is writing on another thread)


## Writes the first file in the queue that nobody is writing now; false without one.
static func _write_next() -> bool:
	var path := ""
	var entry: Array = []
	_queue_mutex.lock()
	for p: String in _queue:
		if not _busy.has(p):
			path = p
			entry = _queue[p]
			break
	if not entry.is_empty():
		_queue.erase(path)
		_busy[path] = [entry[0], entry[1], OS.get_thread_caller_id()]
	_queue_mutex.unlock()
	if entry.is_empty():
		return false
	if entry[0] is Callable:
		(entry[0] as Callable).call()
	else:
		write_text(path, str(entry[0]), str(entry[1]))
	_queue_mutex.lock()
	_busy.erase(path)
	_queue_mutex.unlock()
	return true


## The text send() has for `path` and that isn't in the file yet, else null.
static func waiting(path: String) -> Variant:
	_queue_mutex.lock()
	var entry: Array = _queue.get(path, _busy.get(path, []))
	_queue_mutex.unlock()
	return entry[0] if not entry.is_empty() and entry[0] is String else null


## Whether the last write of `path` went wrong.
static func failed(path: String) -> bool:
	_mutex.lock()
	var none := _said.is_empty()
	_mutex.unlock()
	if none:
		return false
	var to := real_path(path)
	_mutex.lock()
	var out := _said.has(to)
	_mutex.unlock()
	return out


## Everything send() has still to write is in its file after this: written here, as every worker may be busy, and what a worker is
## writing now is waited for. False when that took longer than `limit_msec` (the worker goes on). Any thread.
static func settle(limit_msec := SETTLE_MSEC) -> bool:
	var me := OS.get_thread_caller_id()
	var until := Time.get_ticks_msec() + limit_msec
	while true:
		if _write_next():
			continue
		var left := PackedStringArray()
		_queue_mutex.lock()
		for path: String in _busy:
			if int(_busy[path][2]) == me:
				_queue_mutex.unlock()
				return true  # (asked by what is being written)
			left.append(path)
		if left.is_empty() and not _queue.is_empty():
			left.append("")  # (it came in since)
		_queue_mutex.unlock()
		if left.is_empty():
			return true
		if Time.get_ticks_msec() >= until:
			print("files: not waited for any longer than %d ms: %s" % [limit_msec, ", ".join(left)])
			return false
		OS.delay_msec(1)
	return true


static var _soon := {}  # path -> [Callable that makes the text, what]
static var _soon_timer := false


## send() for a file that changes many times in a row (a building's choice, as a blueprint is built): once, SOON_SEC
## after the first change. finish() writes what still waits, for the second or for a worker.
static func soon(path: String, text: Callable, what := "") -> void:
	_soon[path] = [text, what]
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		finish()
	elif not _soon_timer:
		_soon_timer = true
		tree.create_timer(SOON_SEC, true, false, true).timeout.connect(_send)


static func _send() -> void:
	_soon_timer = false
	for path: String in _soon:
		send(path, str((_soon[path][0] as Callable).call()), str(_soon[path][1]))
	_soon.clear()


## Everything soon() and send() have still to write, written now (leaving a game, quitting, an add-on switched off).
static func finish() -> void:
	for path: String in _soon:
		send(path, str((_soon[path][0] as Callable).call()), str(_soon[path][1]))
	_soon.clear()
	settle()


# --- reading ---------------------------------------------------------------------------------

## The text of `path`, "" without one. `good` (text -> bool) says whether it is whole. One that isn't is put right from its
## spare copy; without one it is kept beside as BROKEN and "" comes back, and `what` says to the player what was lost.
## `empty_ok`: an empty file was a normal one in older versions, so without a spare it is no loss.
## A file that is there and that another program doesn't let be opened is left as it is: held() says so afterwards.
static func read(path: String, good: Callable, what := "", empty_ok := false) -> String:
	var to := real_path(path)
	mend(to)
	_mutex.lock()
	_held.erase(to)
	_mutex.unlock()
	if not FileAccess.file_exists(to):
		return ""
	var text := look(to)
	var err := FileAccess.get_open_error()
	if err != OK:
		_mutex.lock()
		_held[to] = true
		_mutex.unlock()
	if err == OK and bool(good.call(text)):
		spare_once(to, text)
		return text
	var spare := FileAccess.get_file_as_string(to + SPARE) if FileAccess.file_exists(to + SPARE) else ""
	if spare == "" and text == "" and empty_ok and err == OK:
		return ""
	var broken := FileAccess.get_size(to) > 0
	var kept := keep_broken(to) if err == OK and broken else ""
	if err == OK and broken and kept == "":
		_mutex.lock()
		_held[to] = true  # (the damaged one is all there is of it: not to be written over)
		_mutex.unlock()
	if spare != "" and bool(good.call(spare)):
		print("files: %s is %s: its spare copy is used" % [to, "damaged" if broken else "empty"])
		if err == OK and (kept != "" or not broken):
			write_text(to, spare)
		if what != "":
			tell("The file with %s was %s, so Zenith took its spare copy, from the last start before that. Changes made since are lost.\n(%s)" % [
				what, "damaged" if broken else "empty", to])
		return spare
	if err != OK:
		print("files: %s can't be opened (%s) and has no spare copy" % [to, error_string(err)])
		if what != "":
			tell("Another program has the file with %s open, so Zenith can't read it and starts without it this time.\nThe file is as it was. Close that program and start Zenith again.\n(%s)" % [what, to])
		return ""
	print("files: %s is %s and has no spare copy" % [to, "damaged" if broken else "empty"])
	if what != "":
		tell("The file with %s is %s and can't be read: Zenith starts without it.%s\n(%s)" % [what, "damaged" if broken else "empty",
			" It is kept as %s." % kept.get_file() if kept != "" else "", to])
	return ""


## Whether the last read() of `path` found the file there and couldn't open it, or couldn't keep a damaged one beside: what came back
## isn't what is in it, and nothing may be written over it.
static func held(path: String) -> bool:
	_mutex.lock()
	var is_held := _held.has(real_path(path))
	_mutex.unlock()
	return is_held


## The text of a file, tried a few times; FileAccess.get_open_error() says afterwards whether it could be opened.
static func look(to: String) -> String:
	return look_bytes(to).get_string_from_utf8()


static func look_bytes(to: String) -> PackedByteArray:
	var from := to + "/locked" if to == locked_for_test else to
	var bytes := FileAccess.get_file_as_bytes(from)
	for i in 5:
		if FileAccess.get_open_error() == OK:
			break
		OS.delay_msec(20)  # (a virus scanner or a backup has it open)
		bytes = FileAccess.get_file_as_bytes(from)
	return bytes


## A damaged file kept beside, compared with it: the copy's path, or "" when there is none. One kept earlier stays as it is.
static func keep_broken(to: String) -> String:
	var bytes := FileAccess.get_file_as_bytes(to)
	if bytes.is_empty():
		return ""
	for i in range(1, 1000):
		var kept := to + BROKEN + ("" if i == 1 else "-%d" % i)
		if not FileAccess.file_exists(kept):
			return kept if copy(to, kept) == "" else ""
		if FileAccess.get_file_as_bytes(kept) == bytes:
			return kept
	return ""


## The session's spare copy of a file found good.
static func spare_once(to: String, text: String) -> void:
	if not _spared.has(to):
		_spared[to] = true
		_spare(to, text)


## What `text` was good for: written without a word, and not waited for (the file itself is there).
static func _spare(to: String, text: String) -> void:
	if FileAccess.file_exists(to + SPARE) and FileAccess.get_file_as_string(to + SPARE) == text:
		return
	write_text(to + SPARE, text)


## A ConfigFile's text that is whole as far as can be told.
static func good_cfg(text: String) -> bool:
	return text.strip_edges() != "" and ConfigFile.new().parse(text) == OK


static func good_json(text: String) -> bool:
	var json := JSON.new()  # (parse_string prints an error for a broken file)
	return text != "" and json.parse(text) == OK and json.data is Dictionary


## JSON text that Godot and Factorio can read: Godot writes a vertical tab (a soft line break pasted from Word) as \v, which
## its own reader refuses, and the whole file with it. (\\ is a backslash of the text's own.)
static func valid_json(text: String) -> String:
	if not text.contains("\\v"):
		return text
	return text.replace("\v", "\\u000b").replace("\\\\", "\v").replace("\\v", "\\u000b").replace("\v", "\\\\")


## read() as a ConfigFile, empty without one.
static func read_cfg(path: String, what := "", empty_ok := false) -> ConfigFile:
	var cfg := ConfigFile.new()
	var text := read(path, good_cfg, what, empty_ok)
	if text != "":
		cfg.parse(text)
	return cfg


## read() as a JSON object, {} without one.
static func read_json(path: String, what := "") -> Dictionary:
	var json := JSON.new()
	return json.data if json.parse(read(path, good_json, what)) == OK and json.data is Dictionary else {}


## One of Zenith's own notes that is changed and written back: {"why", "data"}. One that is there and can't be read (another program
## holds it for longer than `wait_msec`, or a newer Zenith wrote it in another "format") says so in "why" and is never taken for an
## empty one: written anew, it would forget everything else in it. A damaged one is kept beside, and its spare copy taken.
static func read_note(path: String, wait_msec := 200) -> Dictionary:
	var out := {"why": "", "data": {}}
	path = real_path(path)
	if not FileAccess.file_exists(path):
		mend(path)
		if not FileAccess.file_exists(path):
			return out
	var until := Time.get_ticks_msec() + wait_msec
	var text := look(path)
	while FileAccess.get_open_error() != OK:
		if Time.get_ticks_msec() > until:
			out["why"] = HELD_NOW
			return out
		text = look(path)
	var json := JSON.new()
	if text != "" and json.parse(text) == OK and json.data is Dictionary:
		out["data"] = json.data
	else:
		out["data"] = read_json(path)
		if held(path):
			out["why"] = HELD_NOW
	var format: Variant = out["data"].get("format", NOTE_FORMAT)
	if not (format is float or format is int) or int(format) > NOTE_FORMAT:
		out["why"] = "a newer Zenith wrote it"
	return out


## read_note(), changed by `edit` (Dictionary -> bool: whether it did) and written. False when it can't be read or written now; then
## the file is as it was. `what` names it for the player, who is told when it can't be written.
static func change_note(path: String, edit: Callable, what := "") -> bool:
	var got := read_note(path)
	if got["why"] != "":
		print("files: %s stays as it is: %s" % [path, got["why"]])
		return false
	return not bool(edit.call(got["data"])) or write_text(path, JSON.stringify(got["data"], "  "), what) == ""


# --- telling the player ----------------------------------------------------------------------

static func _done(to: String, why: String, what: String) -> String:
	_mutex.lock()
	var known := str(_said.get(to, ""))
	if why == "":
		_said.erase(to)
	else:
		_said[to] = why
	_mutex.unlock()
	if why != "" and known == "":
		print("files: %s not written: %s" % [to, why])
		if what != "":
			tell("Zenith couldn't save %s: %s.\nThe file is as it was before. Make room or let Zenith write there; it is tried again at the next change." % [
				what, why.trim_suffix(".")])
	return why


## Something for the player to read, once: a window in the menu, a line in a game (front_end.gd).
static func tell(text: String) -> void:
	_mutex.lock()
	if not _untold.has(text):
		_untold.append(text)
	_mutex.unlock()


static func untold() -> PackedStringArray:
	if _untold.is_empty():
		return PackedStringArray()  # (asked every frame)
	_mutex.lock()
	var out := _untold.duplicate()
	_untold.clear()
	_mutex.unlock()
	return out
