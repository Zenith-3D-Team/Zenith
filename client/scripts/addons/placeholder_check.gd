extends Node
## Which of Zenith's placeholder models for Factorio's mods are out (addon_recommend.gd): one HTTPS GET to GitHub's
## public "latest release" page of their one repository, which has every pack's zip as "<id>_<version>.zip". Asked at most
## once a run, for a world with a mod a pack is for, and only by a player who has "Auto check for updates on open" on
## (update_check.gd; off by default, and never with --update-check=off or test, on the dev channel or without a window).
## Nothing is sent but the request itself, nothing is downloaded, and no address is taken from the answer.
## No connection, GitHub's limit or an answer that makes no sense leave it unknown; a repository that isn't there (it is
## private until its first release) has no packs. None of these is told to the player.

const UpdateCheck := preload("res://scripts/menu/update_check.gd")
const Switches := preload("res://scripts/switches.gd")

const URL := "https://api.github.com/repos/Zenith-3D-Team/Zenith-Mod-Models/releases/latest"
const MOST_BYTES := 1024 * 1024

signal done

var url := URL  # (tests: a server on this computer)
var busy := false
var known := false
var ids: Array = []  # the packs that are out, when it is known


static func allowed() -> bool:
	return UpdateCheck.enabled() and UpdateCheck.auto_on() and Switches.value("--update-check") != "test"


## {"known": bool, "ids": [the packs with a zip in the release]}.
static func parse(code: int, body: PackedByteArray) -> Dictionary:
	if code == 404:
		return {"known": true, "ids": []}
	var json := JSON.new()  # (not parse_string: that logs an engine error for a bad body)
	if code != 200 or json.parse(body.get_string_from_utf8()) != OK or not json.data is Dictionary:
		return {"known": false, "ids": []}
	var out: Array = []
	var files: Variant = (json.data as Dictionary).get("assets")
	var zip := RegEx.create_from_string("^([a-z0-9][a-z0-9-]*)_\\d+(\\.\\d+)+\\.zip$")
	for f: Variant in files if files is Array else []:
		var m: RegExMatch = zip.search(str((f as Dictionary).get("name", ""))) if f is Dictionary else null
		if m != null:
			out.append(m.get_string(1))
	return {"known": true, "ids": out}


func ask() -> void:
	busy = true
	var http := HTTPRequest.new()
	http.timeout = UpdateCheck.TIMEOUT_SEC
	http.body_size_limit = MOST_BYTES
	add_child(http)
	http.request_completed.connect(func(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
		http.queue_free()
		_answered(code if result == HTTPRequest.RESULT_SUCCESS else 0, body))
	if http.request(url, PackedStringArray(["Accept: application/vnd.github+json", "User-Agent: Zenith/" + UpdateCheck.current_version()])) != OK:
		http.queue_free()
		_answered.call_deferred(0, PackedByteArray())


func _answered(code: int, body: PackedByteArray) -> void:
	var said := parse(code, body)
	known = said["known"]
	ids = said["ids"]
	busy = false
	print("[add-ons] placeholder models that are out: %s" % (", ".join(PackedStringArray(ids)) if not ids.is_empty() else "none" if known else "not known (HTTP %d)" % code))
	done.emit()
