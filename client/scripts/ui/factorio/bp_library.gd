extends RefCounted
## The client's own blueprint library ("My blueprints"), as Factorio's: blueprints, books and
## planners in the order the player arranged them, books holding pages (Factorio's library has no
## folders: books are its folders, and open in place). Kept as the decoded exchange strings in
## user://blueprint-library.json, outside the repo and the game, so it outlives saves and servers,
## like Factorio's blueprint-storage file does.
##
## A place in it is a path: [] the top, [3] inside the fourth record (a book), [3, 0] inside that
## book's first page if it is a book too.
##
## Several Zeniths on one PC share the file. So before each change it is read again when another has written it, and
## the one change goes into what is there now (catch_up): the paths a change names are looked up by the records they
## stood for. A record another Zenith changed meanwhile is never written over: this one's version is added beside it.

const BpString := preload("res://scripts/ui/factorio/bp_string.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")

signal changed
## remove() left a record where it is, or found it gone: another Zenith had changed or deleted it.
signal not_deleted
## Another Zenith wrote the library, and it was read again. `where` (path, whether the record must be the very same one)
## gives the path a record or a book has now, or null when it isn't there any more.
signal reread(where: Callable)

const WHAT := "your blueprints"
## The book that takes the pages found of a damaged one, whose name and end are lost.
const TORN := "Pages of a damaged book"
const HELD := "Until then Zenith doesn't write over the file and your changes aren't kept. It is tried again at each change, " \
	+ "when the library is opened and when you leave the game."

## Tests point this elsewhere.
static var save_path := "user://blueprint-library.json"

## [record, ...] at the top.
var records: Array = []
## The MD5 of the file as this Zenith last read or wrote it.
var _disk := ""
## The file (or its spare copy) couldn't be opened, or it is damaged and couldn't be kept beside (`_no_room`): it isn't
## written over. catch_up() tries again.
var _held := false
var _no_room := false
## `records` has changes that aren't in the file.
var _unsaved := false
var _told := ""


func _init() -> void:
	SafeFile.mend(SafeFile.real_path(save_path))  # (not later: another Zenith may be writing)
	load_file()


## Reads the file into `records`; whether it was there and whole. Of one that isn't whole, see _rescue.
func load_file() -> bool:
	records = []
	_disk = ""
	_held = false
	_no_room = false
	_unsaved = false
	var file := SafeFile.real_path(save_path)
	if not FileAccess.file_exists(file):
		return false
	var bytes := SafeFile.look_bytes(file)
	var err := FileAccess.get_open_error()
	if err != OK or not _read(bytes, records):
		_rescue(file, err)
		return false
	var text := bytes.get_string_from_utf8()
	_disk = text.md5_text()
	_told = ""
	SafeFile.spare_once(file, text)
	return true


## Reads the library again if another Zenith has written it since, or if it was held and isn't any more. Returns what
## `reread` gives: where a path of before is now.
func catch_up() -> Callable:
	var same := func(path: Array, _same: bool) -> Variant: return path
	var file := SafeFile.real_path(save_path)
	if _no_room:
		if FileAccess.file_exists(file) and FileAccess.get_size(file) > 0 and SafeFile.keep_broken(file) == "":
			return same  # (not all of it read again at each change)
	elif not _held:
		if not FileAccess.file_exists(file):
			return same
		var md5 := FileAccess.get_md5(file)
		if md5 != "" and md5 == _disk:
			return same
	var was := records
	var disk := _disk
	var changes := _unsaved
	var whole := load_file()
	if whole and not changes:
		var where := func(path: Array, very: bool) -> Variant: return _place_now(was, path, very)
		reread.emit(where)
		return where
	# What was here comes first, so that every place stays right.
	if _held:
		records = was
		_disk = disk
		_unsaved = changes
		return same
	records = was if whole and _disk == disk else _with(was, records)
	_write()
	return same


## Leaving the game: what isn't in the file yet is tried once more.
func finish() -> void:
	if _unsaved:
		catch_up()
		if _unsaved and not _held:
			_write()


## Where the record at `path` of the list `was` is in `records`, or null. `same`: only the very same one, not one
## another Zenith has changed (a book another put a page into is still the book to add to, but not to write over).
func _place_now(was: Array, path: Array, same: bool) -> Variant:
	var now := records
	var out: Array = []
	for n in path.size():
		var i := int(path[n])
		if i < 0 or i >= was.size():
			return null
		var last := n == path.size() - 1
		var at := _find(now, was[i], i, same and last)
		if at < 0:
			return null
		out.append(at)
		if not last:
			was = _pages(was[i])
			now = _pages(now[at])
	return out


## The record's index in the list, looked for at `i` first; unless `same`, else one of its kind and name.
static func _find(list: Array, r: Dictionary, i: int, same: bool) -> int:
	var alike: Array = range(list.size()).filter(func(k: int) -> bool:
		return BpString.kind(list[k]) == BpString.kind(r) and BpString.label(list[k]) == BpString.label(r))
	if alike.has(i):
		alike.erase(i)
		alike.push_front(i)
	var key := _key(r)
	for k: int in alike:
		if _key(list[k]) == key:
			return k
	return -1 if same or alike.is_empty() else int(alike[0])


## What a record holds, as the file has it. (Its body: a page also carries its place in the book.)
static func _key(r: Dictionary) -> String:
	return JSON.stringify(BpString._plain(BpString.body(r)))


static func _pages(book: Dictionary) -> Array:
	if BpString.kind(book) != "blueprint_book":
		return []
	return BpString.pages(book).map(func(p: Array) -> Dictionary: return p[1])


func save() -> void:
	if _held:
		_unsaved = true
	else:
		_write()
	changed.emit()


## (Not written, a full disk: this list stays the one that counts, and the next change tries again.)
func _write() -> void:
	var text := SafeFile.valid_json(JSON.stringify({"version": 1, "records": BpString._plain(records)}))
	_unsaved = SafeFile.write_text(save_path, text, WHAT) != ""
	_disk = FileAccess.get_md5(save_path) if _unsaved else text.md5_text()


## A file that is empty, damaged or can't be opened: `records` is what could be read of it, and what only the spare copy of an
## earlier start has comes after. The file is kept beside before it is written anew, and the player is told.
func _rescue(file: String, err: int) -> void:
	var found := records.size()
	var spare_err := OK
	if FileAccess.file_exists(file + SafeFile.SPARE):
		var bytes := SafeFile.look_bytes(file + SafeFile.SPARE)
		spare_err = FileAccess.get_open_error()
		var spare: Array = []
		_read(bytes, spare)
		records = _with(records, spare)
	var damaged := FileAccess.get_size(file) > 0
	var kept := SafeFile.keep_broken(file) if err == OK and damaged else ""
	_no_room = err == OK and spare_err == OK and damaged and kept == ""
	_held = err != OK or spare_err != OK or _no_room  # (the next start's spare copy would take the place of this one)
	if not _held:
		_write()
	var said := "The file with %s " % WHAT
	if err != OK:
		said += "can't be opened (%s)." % error_string(err)
	elif damaged:
		said += "was damaged. %d blueprints, books and planners in it could be read." % found
	else:
		said += "was empty."
	if records.size() > found:
		said += " %d came from its spare copy, from an earlier start." % (records.size() - found)
	elif err == OK and not damaged and spare_err == OK:
		said += " Nothing could be read from a spare copy of it: the library starts empty."
	if kept != "":
		said += " The damaged file is kept as %s." % kept.get_file()
	if _no_room:
		said += " There is no room to keep the damaged file beside."
	if spare_err != OK:
		said += " Its spare copy can't be opened (%s)." % error_string(spare_err)
	if _held:
		said += " " + HELD
	if said != _told:  # (catch_up() comes here again each time)
		_told = said if _held else ""
		print("files: ", said, " ", file)
		SafeFile.tell("%s\n(%s)" % [said, file])


## The records of a library file, added to `out`. False when it isn't whole: then those that are.
static func _read(bytes: PackedByteArray, out: Array) -> bool:
	var text := bytes.get_string_from_utf8()
	var json := JSON.new()
	# (valid_json: older versions wrote what they couldn't read)
	if text != "" and json.parse(SafeFile.valid_json(text)) == OK and json.data is Dictionary and json.data.get("records") is Array:
		var list: Array = json.data["records"]
		if list.all(func(r: Variant) -> bool: return r is Dictionary and BpString.kind(r) != ""):
			out.append_array(list)
			# Letters that weren't UTF-8 are others now, and a zero byte ends the text: damaged, though it can be read.
			return text.to_utf8_buffer() == (bytes.slice(3) if bytes.slice(0, 3) == PackedByteArray([0xEF, 0xBB, 0xBF]) else bytes)
	out.append_array(_salvage(_pieces(bytes)))
	return false


## The texts between the runs of zero bytes, which are what a power cut leaves of a block. (Godot ends a text at the first.)
static func _pieces(bytes: PackedByteArray) -> PackedStringArray:
	const BLOCK := 4096
	var zeros := PackedByteArray()
	zeros.resize(BLOCK)
	zeros.fill(0)
	var out := PackedStringArray()
	var at := 0
	while at < bytes.size():
		var end := bytes.find(0, at)
		if end < 0:
			end = bytes.size()
		if end > at:
			out.append(bytes.slice(at, end).get_string_from_utf8())
		at = end
		while at + BLOCK <= bytes.size() and bytes.slice(at, at + BLOCK) == zeros:
			at += BLOCK
		while at < bytes.size() and bytes[at] == 0:
			at += 1
	return out


## Every record that is whole in the pieces of a damaged text, in order (none goes from one piece into the next). The whole
## pages of a book that isn't are put in a new book.
static func _salvage(pieces: PackedStringArray) -> Array:
	var out: Array = []
	var books: Array = []  # [the new book, its pages]
	for piece in pieces:
		var text := SafeFile.valid_json(piece)
		var kinds := _starts(text)
		var starts := kinds.keys()
		starts.sort()
		# From the last to the first, so that a book's end is found past its pages' ends, not through them again.
		var ends := {}
		for i in range(starts.size() - 1, -1, -1):
			ends[starts[i]] = _end_of(text, starts[i], starts[i + 1] if i + 1 < starts.size() else text.length(), ends)
		var past := 0
		for from: int in starts:
			if from < past:
				continue  # (in the one before)
			var json := JSON.new()
			if int(ends[from]) > 0 and json.parse(text.substr(from, int(ends[from]) - from)) == OK:
				past = ends[from]
				var r: Dictionary = json.data
				if r.has("index") and not books.is_empty():  # (only a page has its number)
					if (books[-1][1] as Array).is_empty():
						out.append(books[-1][0])
					books[-1][1].append(r)
				else:
					r.erase("index")
					out.append(r)
			elif kinds[from] == "blueprint_book":
				var book := BpString.empty("blueprint_book")
				book["blueprint_book"]["label"] = TORN
				books.append([book, []])
	for b: Array in books:
		BpString.set_pages(b[0], b[1])
	return out


## Where a record begins in the text -> its kind.
static func _starts(text: String) -> Dictionary:
	var before := RegEx.create_from_string("\\{\\s*(?:\"index\"\\s*:\\s*[0-9.]+\\s*,\\s*)?$")
	var after := RegEx.create_from_string("^\\s*:\\s*\\{")
	var out := {}
	for kind: String in BpString.ITEMS:
		var key := "\"%s\"" % kind
		var at := text.find(key)
		while at >= 0:
			# (Looked at in short pieces: a search of all the text for each record would take its length each time.)
			if after.search(text.substr(at + key.length(), 32)) != null:
				var left := maxi(0, at - 64)
				var m := before.search(text.substr(left, at - left))
				if m != null:
					out[left + m.get_start()] = kind
			at = text.find(key, at + key.length())
	return out


## Where the JSON object that begins at `from` is over, -1 when the text ends before. `next`: where the next record begins;
## `ends`: where those after this one are over.
static func _end_of(text: String, from: int, next: int, ends: Dictionary) -> int:
	# Most often just before the next one.
	var alone := text.substr(from, next - from).strip_edges(false, true).trim_suffix(",")
	if JSON.new().parse(alone) == OK:
		return from + alone.length()
	var depth := 0
	var i := from
	while i < text.length():
		if i > from and ends.has(i):  # a page
			i = ends[i]
			if i < 0:
				return -1
			continue
		match text.unicode_at(i):
			0x22:  # a text: on to its closing quote, past those with an odd number of backslashes before them
				while true:
					i = text.find("\"", i + 1)
					if i < 0:
						return -1
					var back := i
					while text.unicode_at(back - 1) == 0x5C:
						back -= 1
					if (i - back) % 2 == 0:
						break
			0x7B, 0x5B:
				depth += 1
			0x7D, 0x5D:
				depth -= 1
				if depth == 0:
					return i + 1
		i += 1
	return -1


## `list`, and after it what of `more` isn't in it.
static func _with(list: Array, more: Array) -> Array:
	var have := {}
	for r in list:
		var key := JSON.stringify(BpString._plain(r))
		have[key] = int(have.get(key, 0)) + 1
	var out := list.duplicate()
	for r in more:
		var key := JSON.stringify(BpString._plain(r))
		if int(have.get(key, 0)) > 0:
			have[key] -= 1
		else:
			out.append(r)
	return out


## The records at a place: the top list, or a book's pages in order.
func list_at(path: Array) -> Array:
	var list := records
	for i in path:
		if i < 0 or i >= list.size() or BpString.kind(list[i]) != "blueprint_book":
			return []
		list = BpString.pages(list[i]).map(func(p: Array) -> Dictionary: return p[1])
	return list


## Writes the list back to that place (a book's pages are renumbered).
func set_list_at(path: Array, list: Array) -> void:
	if path.is_empty():
		records = list
		save()
		return
	var parent := path.slice(0, path.size() - 1)
	var siblings := list_at(parent)
	var i: int = path[-1]
	if i < 0 or i >= siblings.size():
		return
	var book: Dictionary = siblings[i]
	BpString.set_pages(book, list)
	siblings[i] = book
	set_list_at(parent, siblings)


func record_at(path: Array) -> Dictionary:
	if path.is_empty():
		return {}
	var list := list_at(path.slice(0, path.size() - 1))
	var i: int = path[-1]
	return list[i] if i >= 0 and i < list.size() else {}


## Replaces the record at a place (the editors' save) and returns its place now. With that record gone, or changed by
## another Zenith, it is added as one more.
func set_record(path: Array, record: Dictionary) -> Array:
	var where := catch_up()
	var parent := path.slice(0, maxi(0, path.size() - 1))
	var at: Variant = where.call(path, true)
	if at is Array and not (at as Array).is_empty():
		parent = (at as Array).slice(0, (at as Array).size() - 1)
		var list := list_at(parent)
		var i: int = at[-1]
		if i >= 0 and i < list.size():
			list[i] = record
			set_list_at(parent, list)
			return at
	else:
		var book: Variant = where.call(parent, false)
		parent = book if book is Array else []
	return add(parent, record)


## Adds a record at the end of a place (or at `at`), at the top when the place is gone; returns its place.
func add(path: Array, record: Dictionary, at := -1) -> Array:
	var now: Variant = catch_up().call(path, false)
	var to: Array = now if now is Array and (now.is_empty() or BpString.kind(record_at(now)) == "blueprint_book") else []
	var list := list_at(to)
	if at < 0 or at > list.size():
		at = list.size()
	list.insert(at, record)
	set_list_at(to, list)
	return to + [at]


## (One another Zenith has changed meanwhile stays: it isn't the one that was shown.)
func remove(path: Array, index: int) -> void:
	var at: Variant = catch_up().call(path + [index], true)
	if not (at is Array):
		changed.emit()
		not_deleted.emit()
		return
	path = (at as Array).slice(0, (at as Array).size() - 1)
	index = at[-1]
	var list := list_at(path)
	if index >= 0 and index < list.size():
		list.remove_at(index)
		set_list_at(path, list)


## Drag and drop inside one place: the record moves to `to`, the others close up. (Here and below only the very record
## that was dragged: with it gone, one that looks like it, as all without a name do, stays where it is.)
func move(path: Array, from: int, to: int) -> void:
	var where := catch_up()
	var at: Variant = where.call(path + [from], true)
	var beside: Variant = where.call(path + [to], false)
	if not (at is Array):
		changed.emit()
		return
	path = (at as Array).slice(0, (at as Array).size() - 1)
	from = at[-1]
	to = beside[-1] if beside is Array else to
	var list := list_at(path)
	if from < 0 or from >= list.size() or from == to:
		return
	var r = list[from]
	list.remove_at(from)
	list.insert(clampi(to, 0, list.size()), r)
	set_list_at(path, list)


## Drops a record onto a book at the same place: it becomes the book's last page (a book can't
## go into itself).
func into_book(path: Array, from: int, book: int) -> bool:
	var where := catch_up()
	var at: Variant = where.call(path + [from], true)
	var into: Variant = where.call(path + [book], false)
	if not (at is Array and into is Array):
		changed.emit()
		return false
	path = (at as Array).slice(0, (at as Array).size() - 1)
	from = at[-1]
	book = into[-1]
	var list := list_at(path)
	if from == book or book < 0 or book >= list.size() or BpString.kind(list[book]) != "blueprint_book":
		return false
	var r: Dictionary = list[from]
	var pages: Array = BpString.pages(list[book]).map(func(p: Array) -> Dictionary: return p[1])
	pages.append(r)
	BpString.set_pages(list[book], pages)
	list.remove_at(from)
	set_list_at(path, list)
	return true


## Moves a page out of a book to the place above it (Factorio: dragging a page out of the book).
func out_of_book(path: Array, index: int) -> void:
	if path.is_empty():
		return
	var at: Variant = catch_up().call(path + [index], true)
	var r := record_at(at) if at is Array else {}
	if r.is_empty():
		changed.emit()
		return
	path = (at as Array).slice(0, (at as Array).size() - 1)
	remove(path, at[-1])
	add(path.slice(0, path.size() - 1), r)


## Every record whose label (or a page's, inside books) holds the text: [[path, record], ...].
func search(text: String) -> Array:
	var out: Array = []
	_search(records, [], text.strip_edges().to_lower(), out)
	return out


func _search(list: Array, path: Array, q: String, out: Array) -> void:
	for i in list.size():
		var r: Dictionary = list[i]
		if q == "" or BpString.label(r).to_lower().contains(q):
			out.append([path + [i], r])
		if BpString.kind(r) == "blueprint_book":
			_search(BpString.pages(r).map(func(p: Array) -> Dictionary: return p[1]), path + [i], q, out)
