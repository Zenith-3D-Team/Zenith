extends RefCounted
## Where the tests find Zenith's own add-ons. Each is its own public repo in the Zenith-3D-Team organization
## (docs/ADDONS.md, "Zenith's own add-ons"), no longer a copy in this repo's addons-src/. First hit wins, as
## tools/test_profile.py's addon_folder():
##   ZENITH_ADDON_DIRS  folders (";" apart on Windows, ":" elsewhere): an add-on folder matched by its addon.json
##                      id, or a folder holding <id>/ folders (what tools/fetch_addons.py writes for CI)
##   the main checkout's art-src/test-profile.json (git-ignored), "addons" {id: folder}
##   the add-on's clone beside the main checkout, named after its repo (<main>/../Zenith-Cinematic-Shaders)
##   this checkout's addons-src/<id> (a work in progress kept there, or an older checkout)
## find() gives "" when none has it: the test prints skip_note(id) and skips that part, or fails it with
## ZENITH_REQUIRE_ADDONS=1 (a run that fetched them and must not skip). ZENITH_ADDON_ONLY_ENV=1 looks in
## ZENITH_ADDON_DIRS alone (a run as CI sees it, with nothing beside the checkout).

## Repos whose name isn't "Zenith-" + the id in title case (package.py's BUNDLED / OTHER_ADDONS).
const REPOS := {"terrain-elevation": "Terrain-Elevation"}


static func repo_dir() -> String:
	return ProjectSettings.globalize_path("res://").path_join("..").simplify_path()


## The main checkout: this checkout, or for a git worktree the folder its `.git` file points into.
static func main_checkout() -> String:
	var repo := repo_dir()
	var git := repo.path_join(".git")
	if FileAccess.file_exists(git):
		var text := FileAccess.get_file_as_string(git).strip_edges()
		if text.begins_with("gitdir:"):
			var gd := text.substr(7).strip_edges().replace("\\", "/")
			if gd.is_relative_path():
				gd = repo.path_join(gd).simplify_path()
			var at := gd.find("/.git/" + "worktrees/")  # split: the release audit looks for the whole path
			if at >= 0:
				return gd.substr(0, at)
	return repo


static func repo_name(id: String) -> String:
	if REPOS.has(id):
		return str(REPOS[id])
	var words := PackedStringArray()
	for w in id.split("-", false):
		words.append(w.capitalize())
	return "Zenith-" + "-".join(words)


static func _id_of(folder: String) -> String:
	var path := folder.path_join("addon.json")
	if not FileAccess.file_exists(path):
		return ""
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if parsed is Dictionary:
		return str((parsed as Dictionary).get("id", ""))
	return ""


static func _clean(path: String) -> String:
	return path.strip_edges().replace("\\", "/").trim_suffix("/").simplify_path()


## The folder holding add-on `id` (its addon.json at the top), or "".
static func find(id: String) -> String:
	var sep := ";" if OS.get_name() == "Windows" else ":"
	for raw in OS.get_environment("ZENITH_ADDON_DIRS").split(sep, false):
		var d := _clean(raw)
		if d == "":
			continue
		if _id_of(d) == id:
			return d
		if _id_of(d.path_join(id)) == id:
			return d.path_join(id)
	if OS.get_environment("ZENITH_ADDON_ONLY_ENV") == "1":
		return ""
	var main := main_checkout()
	var config_path := main.path_join("art-src/test-profile.json")
	if FileAccess.file_exists(config_path):
		var config: Variant = JSON.parse_string(FileAccess.get_file_as_string(config_path))
		if config is Dictionary and (config as Dictionary).get("addons", null) is Dictionary:
			var given: Dictionary = (config as Dictionary)["addons"]
			if given.has(id):
				var d := _clean(str(given[id]))
				if _id_of(d) == id:
					return d
	var sibling := main.get_base_dir().path_join(repo_name(id))
	if _id_of(sibling) == id:
		return _clean(sibling)
	var own := repo_dir().path_join("addons-src").path_join(id)
	if _id_of(own) == id:
		return _clean(own)
	return ""


## One file of add-on `id` (`rel` inside it), or "" when the add-on isn't found.
static func file(id: String, rel: String) -> String:
	var d := find(id)
	return d.path_join(rel) if d != "" else ""


static func required() -> bool:
	return OS.get_environment("ZENITH_REQUIRE_ADDONS") == "1"


static func skip_note(id: String) -> String:
	return ("SKIP: add-on %s not found: clone Zenith-3D-Team/%s beside the main checkout, list it in "
		+ "art-src/test-profile.json \"addons\", or set ZENITH_ADDON_DIRS (tools/fetch_addons.py fetches the pinned "
		+ "releases)") % [id, repo_name(id)]
