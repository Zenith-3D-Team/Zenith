extends RefCounted
## Where things are: factorio.exe (found like server/run-server.ps1 does: every Steam library,
## then the standalone installer's folder; Settings → Factorio overrides it), the repo's mod and
## server folders, the server's write-data folder and saves, and Factorio's own saves.
##
## Command-line options (after `--`): --factorio=<factorio.exe or install folder>
## --server-data=<dir> --saves-dir=<dir>, for tests that must not touch the normal folders.

const Settings := preload("res://scripts/menu/settings.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Programs := preload("res://scripts/menu/programs.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const NATIVE_CLASS := &"MenuCoreNative"

static var _nat: RefCounted = null


static func _native() -> RefCounted:
	if _nat == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(NATIVE_CLASS):
			_nat = ClassDB.instantiate(NATIVE_CLASS)
	return _nat

const EXE := "bin/x64/factorio.exe"
## Off Windows the client searches as the launcher does (launcher/app/scripts/core/factorio.gd: the same folders in
## the same order; keep the two lists alike). Steam's folder under the home folder: the usual places, Flatpak's, Snap's.
const STEAMS := [".steam/steam", ".steam/root", ".local/share/Steam", ".var/app/com.valvesoftware.Steam/.local/share/Steam",
	".var/app/com.valvesoftware.Steam/data/Steam", "snap/steam/common/.local/share/Steam", "Library/Application Support/Steam"]
## A Factorio that isn't Steam's: the download from factorio.com unpacked, and GOG's installer.
const ALONE := ["factorio", "Factorio", "Games/factorio", "Games/Factorio", "Downloads/factorio", "GOG Games/Factorio/game"]
const WINDOWS_ONE := "This is Factorio for Windows, which Steam runs through Proton. Zenith needs the one for Linux: in Steam, open Factorio's Properties, Compatibility, and switch off the forced compatibility tool."


## Where the mod and server folders are: the repo checkout the client runs from (client/..), or in
## an exported build (tools/release/package.py) the folder Zenith.exe sits in, which holds `mod/`
## and `server/` beside it.
static func repo_dir() -> String:
	if OS.has_feature("template"):
		var here := OS.get_executable_path().get_base_dir()
		if OS.get_name() == "macOS" and here.ends_with(".app/Contents/MacOS"):
			return here.path_join("../../..").simplify_path()  # beside Zenith.app
		return here
	return ProjectSettings.globalize_path("res://").path_join("..").simplify_path()


static func mod_dir() -> String:
	return repo_dir().path_join("mod/factorio-3d-bridge")


static func server_settings_file() -> String:
	return repo_dir().path_join("server/server-settings.json")


## True in an exported build: its servers' data and saves are kept in Zenith's user folder
## (user://, on Windows %APPDATA%\Godot\app_userdata\Zenith, beside settings.cfg), so they outlive
## an update, which unpacks into a new folder. A checkout keeps them in server/, where
## run-server.ps1 and the tools look. Tests set it.
static var keep_in_user_data := OS.has_feature("template")
## The user folder that keep_in_user_data uses (tests point it elsewhere).
static var user_data_dir := OS.get_user_data_dir()
static var _moved := false


## The server's config, logs, mods link and RCON password, apart from the normal game's.
static func server_data_dir() -> String:
	var dir := Settings.arg_value("--server-data=")
	if dir == "":
		dir = str(Settings.get_value("factorio", "server_data"))
	if dir != "":
		return _absolute(dir)
	if keep_in_user_data:
		_move_once()
	return default_server_data_dir()


## The server data folder when none is set: Zenith's user folder in a download, server/data in a
## checkout.
static func default_server_data_dir() -> String:
	return user_data_dir.path_join("server-data") if keep_in_user_data else repo_dir().path_join("server/data")


static func saves_dir() -> String:
	var dir := Settings.arg_value("--saves-dir=")
	if dir == "":
		dir = str(Settings.get_value("factorio", "saves"))
	if dir != "":
		return _absolute(dir)
	if keep_in_user_data:
		_move_once()
	return default_saves_dir()


## The saves folder when none is set, as default_server_data_dir().
static func default_saves_dir() -> String:
	return user_data_dir.path_join("saves") if keep_in_user_data else repo_dir().path_join("server/saves")


## Once, while the user folder has no saves and no server mod list yet: copies what earlier
## versions kept beside Zenith.exe (server/saves, the server's own mods, their mod-list.json and
## mod settings, the Mods window's choices) into it, so updating in place keeps them. Saves in folders keep their folders.
## The originals stay where they were. The bridge mod's link is made again at each start.
static func _move_once() -> void:
	if not _moved:
		_moved = true
		move_from_install(repo_dir())


## In a checkout, the saves Zenith's downloads keep in the user folder (their default_saves_dir()),
## so a world played in a dev build is there to load from source too; "" in a download, when the
## folder is missing or when it is the saves folder already.
static func download_saves_dir() -> String:
	if keep_in_user_data:
		return ""
	var dir := user_data_dir.path_join("saves")
	if not DirAccess.dir_exists_absolute(dir) or dir.simplify_path() == saves_dir().simplify_path():
		return ""
	return dir


## What _move_once does, from the folder `install` (an older Zenith's, holding server/).
static func move_from_install(install: String) -> void:
	var old_saves := install.path_join("server/saves")
	var new_saves := user_data_dir.path_join("saves")
	# (Empty since its worlds were moved among Factorio's, combine_saves.gd: those beside the program are from long ago.)
	var moved := FileAccess.file_exists(user_data_dir.path_join("saves-moved.json")) or str(Settings.get_value("factorio", "saves_combined")) != ""
	if DirAccess.dir_exists_absolute(old_saves) and not _has_zip(new_saves) and not moved:
		_copy_tree(old_saves, new_saves, func(f: String) -> bool: return f.ends_with(".zip"))
	var old_mods := install.path_join("server/data/mods")
	var new_mods := user_data_dir.path_join("server-data/mods")
	if DirAccess.dir_exists_absolute(old_mods) and not FileAccess.file_exists(new_mods.path_join("mod-list.json")):
		DirAccess.make_dir_recursive_absolute(new_mods)
		var dir := DirAccess.open(old_mods)
		if dir != null:
			for f in dir.get_files():
				if f.ends_with(".zip") or f == "mod-list.json" or f == "mod-settings.dat":
					SafeFile.copy(old_mods.path_join(f), new_mods.path_join(f), true, "%s, copied from %s" % [f, old_mods])
		# The Mods window's choices (mod_choices.gd), beside the mods folder.
		var choices := install.path_join("server/data/zenith-mods.json")
		if FileAccess.file_exists(choices):
			SafeFile.copy(choices, user_data_dir.path_join("server-data/zenith-mods.json"), true, "which mods are on")


static func _has_zip(dir_path: String) -> bool:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return false
	for f in dir.get_files():
		if f.ends_with(".zip"):
			return true
	for sub in dir.get_directories():
		if _has_zip(dir_path.path_join(sub)):
			return true
	return false


## Copies the files `keep` accepts from `from` into `to`, folders and all, without replacing any.
static func _copy_tree(from: String, to: String, keep: Callable) -> void:
	var dir := DirAccess.open(from)
	if dir == null:
		return
	DirAccess.make_dir_recursive_absolute(to)
	for f in dir.get_files():
		if keep.call(f) and not FileAccess.file_exists(to.path_join(f)):
			SafeFile.copy(from.path_join(f), to.path_join(f), false, "%s, copied from %s" % [f, from])
	for sub in dir.get_directories():
		_copy_tree(from.path_join(sub), to.path_join(sub), keep)


## The player's own Factorio mods folder, or "": the first of factorio_mods_dirs(), else the first
## of Factorio's places that has a mods folder at all.
static func factorio_mods_dir() -> String:
	var held := factorio_mods_dirs()
	if not held.is_empty():
		return held[0]
	for mods in _mods_places():
		if DirAccess.dir_exists_absolute(mods):
			return mods
	return ""


## Every mods folder of Factorio's places that holds a mod, the system's first: a save's mods are
## linked from all of them, the first one's file winning.
static func factorio_mods_dirs() -> Array[String]:
	var out: Array[String] = []
	for mods in _mods_places():
		if DirAccess.dir_exists_absolute(mods) and (not DirAccess.get_directories_at(mods).is_empty() or _has_zip(mods)):
			out.append(mods)
	return out


## Where a mods folder may be: beside Factorio's saves; the system's, saves or no saves; then the
## `write-data` of the install's config.ini, and the install itself for a zip package.
static func _mods_places() -> Array[String]:
	var places: Array[String] = []
	var saves := factorio_saves_dir()
	if saves != "":
		places.append(saves.get_base_dir())
	var appdata := OS.get_environment("APPDATA")
	if appdata != "":
		places.append(appdata.replace("\\", "/").path_join("Factorio"))
	places.append_array(_home_write_dirs())
	places.append_array(_install_write_dirs(factorio_exe()))
	var out: Array[String] = []
	for place in places:
		var mods := place.path_join("mods").simplify_path()
		if not out.has(mods):
			out.append(mods)
	return out


## Saves folders the install names beside factorio_saves_dir(): a zip package's own, or a moved
## `write-data`'s. The load screen lists them too.
static func factorio_other_saves_dirs() -> Array[String]:
	var out: Array[String] = []
	var main := factorio_saves_dir().simplify_path()
	for dir in _install_write_dirs(factorio_exe()):
		var saves := dir.path_join("saves").simplify_path()
		if saves != main and not out.has(saves) and DirAccess.dir_exists_absolute(saves):
			out.append(saves)
	return out


## The write-data folders the install's own files name, as Factorio reads them: config.ini's
## `write-data` (found through config-path.cfg), then the install for a zip package.
static func _install_write_dirs(exe: String) -> Array[String]:
	var dirs: Array[String] = []
	if exe == "":
		return dirs
	var keys: GDScript = load("res://scripts/player/factorio_keys.gd")  # (it preloads this script)
	var exe_dir := exe.get_base_dir()
	for config in keys.candidates(exe):
		if not FileAccess.file_exists(config):
			continue
		var said: String = keys.cfg_value(FileAccess.get_file_as_string(config), "write-data")
		# config_dir() fills Factorio's placeholders, for config-path.cfg's key.
		var dir: String = keys.config_dir("config-path=" + said, exe_dir, keys.system_write_dir())
		if dir != "":
			dirs.append(dir)
		break
	var install := exe_dir.path_join("../..").simplify_path()
	var cfg := install.path_join("config-path.cfg")
	if FileAccess.file_exists(cfg) and keys.cfg_value(FileAccess.get_file_as_string(cfg), "use-system-read-write-data-directories") == "false":
		dirs.append(install)
	return dirs


## Steam in a sandbox on Linux has a home folder of its own, and the Factorio it runs keeps its
## files there.
const SANDBOX_HOMES: Array[String] = [".var/app/com.valvesoftware.Steam", "snap/steam/common"]


## Factorio's write-data folders under HOME: Linux's, macOS's, then the sandboxed Steams'.
static func _home_write_dirs() -> Array[String]:
	var dirs: Array[String] = []
	var home := OS.get_environment("HOME")
	if home == "":
		return dirs
	dirs.append(home.path_join(".factorio"))
	dirs.append(home.path_join("Library/Application Support/factorio"))
	for sandbox in SANDBOX_HOMES:
		dirs.append(home.path_join(sandbox).path_join(".factorio"))
	return dirs


## The name this PC's Factorio plays multiplayer games under (player-data.json's service-username in
## its write-data folder), read once; "" when there is none. The hello says it (`pn`), so the bridge
## knows that player as this Zenith's when they join the same world, as Ctrl+F9's Factorio does, and
## hands them the character Zenith plays (L13). --factorio-player=<name> says another (empty: none).
static var _player_name := ""
static var _player_name_read := false


static func factorio_player_name() -> String:
	if Settings.has_arg("--factorio-player="):
		return Settings.arg_value("--factorio-player=").strip_edges()
	if not _player_name_read:
		_player_name_read = true
		_player_name = _read_player_name()
	return _player_name


static func _read_player_name() -> String:
	for dir in factorio_write_dirs():
		var path := dir.path_join("player-data.json")
		if not FileAccess.file_exists(path):
			continue
		var data = JSON.parse_string(FileAccess.get_file_as_string(path))
		if data is Dictionary:
			var player_name := str(data.get("service-username", "")).strip_edges()
			if player_name != "":
				return player_name
	return ""


## Where Factorio keeps its own files (player-data.json, saves, mods): beside the install when its
## config-path.cfg says not to use the system's folders (the zip package), then the system's.
static func factorio_write_dirs() -> Array[String]:
	var dirs: Array[String] = []
	var exe := factorio_exe()
	if exe != "":
		var install := exe.get_base_dir().path_join("../..").simplify_path()
		var cfg := install.path_join("config-path.cfg")
		if FileAccess.file_exists(cfg):
			var nat := _native()
			if nat != null:
				if bool(nat.call("paths_parse_config_path_cfg", FileAccess.get_file_as_string(cfg))):
					dirs.append(install)
			else:
				for line in FileAccess.get_file_as_string(cfg).split("\n"):
					if line.strip_edges() == "use-system-read-write-data-directories=false":
						dirs.append(install)
	var saves := factorio_saves_dir()
	if saves != "":
		dirs.append(saves.get_base_dir())
	return dirs


## Factorio's own saves (%APPDATA%\Factorio\saves, ~/.factorio/saves), or "".
static func factorio_saves_dir() -> String:
	var candidates: Array[String] = []
	var appdata := OS.get_environment("APPDATA")
	if appdata != "":
		candidates.append(appdata.replace("\\", "/").path_join("Factorio/saves"))
	for dir in _home_write_dirs():
		candidates.append(dir.path_join("saves"))
	for dir in candidates:
		if DirAccess.dir_exists_absolute(dir):
			return dir
	return ""


## factorio.exe: the setting or --factorio, else the install the icons come from, else Steam's
## libraries and the standalone folder (find_factorio_exe; `search_again` past what it remembers).
## "" when there is none.
static func factorio_exe(search_again := false) -> String:
	var configured := Settings.arg_value("--factorio=")
	if configured == "":
		configured = str(Settings.get_value("factorio", "executable"))
	if configured != "":
		return _exe_in(configured)
	return find_factorio_exe(search_again)


## factorio.exe from --factorio or the setting alone, "" when neither is set (no searching, so
## ItemIcons can ask while it looks for the data folder).
static func configured_exe() -> String:
	var configured := Settings.arg_value("--factorio=")
	if configured == "":
		configured = str(Settings.get_value("factorio", "executable"))
	return _exe_in(configured) if configured.strip_edges() != "" else ""


## What find_factorio_exe found and when (msec, -1: not yet), and how many searches it made (tests).
static var _found_exe := ""
static var _found_at := -1
static var exe_searches := 0
## With nothing found, how long that answer stands before a call searches again.
const NOT_FOUND_MSEC := 60000


## Searching only, without the setting (shown in Settings as what "automatic" finds). The search
## runs reg.exe and reads Steam's library list, so its answer is remembered: while that file is still
## there, or for a minute when nothing was found (Factorio installed meanwhile is found after it).
## `search_again` searches whatever it remembers (Settings → Factorio install, the copy button).
static func find_factorio_exe(search_again := false) -> String:
	if not search_again and _found_at >= 0:
		if _found_exe != "" and FileAccess.file_exists(_found_exe):
			return _found_exe
		if _found_exe == "" and Time.get_ticks_msec() - _found_at < NOT_FOUND_MSEC:
			return ""
	exe_searches += 1
	_found_exe = _search_factorio_exe()
	_found_at = Time.get_ticks_msec()
	return _found_exe


## Tests only: ZENITH_NO_FACTORIO=1 (tools/check.py --no-factorio, what CI's runners have) searches for no
## Factorio install, Steam library or data folder; --factorio= / --factorio-data= still count. Players never set it.
static func no_factorio() -> bool:
	return OS.get_environment("ZENITH_NO_FACTORIO") == "1"


static func _search_factorio_exe() -> String:
	if no_factorio():
		return ""
	if OS.get_name() != "Windows":
		return unix_factorio_exe(OS.get_environment("HOME"))
	var candidates: Array[String] = []
	var data := ItemIcons.factorio_data_dir()
	if data != "":
		candidates.append(data.path_join("..").simplify_path().path_join(EXE))
	for lib in _steam_libraries():
		candidates.append(lib.path_join("steamapps/common/Factorio").path_join(EXE))
	candidates.append("C:/Program Files/Factorio".path_join(EXE))
	for c in candidates:
		if FileAccess.file_exists(c):
			return c
	return ""


## Linux's and macOS's Steam folders under `home`, each followed by the libraries in its libraryfolders.vdf.
static func unix_steam_libraries(home: String) -> Array[String]:
	var out: Array[String] = []
	for sub: String in STEAMS:
		var steam := home.path_join(sub)
		out.append(steam)
		out.append_array(ItemIcons._steam_libraries(steam.path_join("steamapps/libraryfolders.vdf")))
	return out


## The Factorio for this system (never a factorio.exe): Steam's libraries, then the standalone folders, the download
## for servers only when there is no other. "" when there is none.
static func unix_factorio_exe(home: String) -> String:
	for lib in unix_steam_libraries(home):
		for sub: String in ["bin/x64/factorio", "factorio.app/Contents/MacOS/factorio"]:
			var found := lib.path_join("steamapps/common/Factorio").path_join(sub)
			if FileAccess.file_exists(found):
				return found
	var alone: Array[String] = []
	for sub: String in ALONE:
		alone.append(home.path_join(sub).path_join("bin/x64/factorio"))
	alone.append_array(["/opt/factorio/bin/x64/factorio", "/Applications/factorio.app/Contents/MacOS/factorio"])
	var servers := ""
	for c in alone:
		if FileAccess.file_exists(c):
			var data := c.get_base_dir().path_join("../../data").simplify_path()
			if c.get_base_dir().ends_with("Contents/MacOS"):
				data = c.get_base_dir().path_join("../data").simplify_path()
			var server_only := FileAccess.file_exists(data.path_join("base/info.json")) \
					and not DirAccess.dir_exists_absolute(data.path_join("core/graphics")) \
					and not DirAccess.dir_exists_absolute(data.path_join("base/graphics"))
			if not server_only:
				return c
			servers = c if servers == "" else servers
	return servers


## Whether Steam's folders under `home` hold Factorio for Windows and there is none for this system.
static func only_proton(home: String) -> bool:
	if unix_factorio_exe(home) != "":
		return false
	for lib in unix_steam_libraries(home):
		if FileAccess.file_exists(lib.path_join("steamapps/common/Factorio").path_join(EXE)):
			return true
	return false


## What is wrong with `exe` (factorio_exe()'s answer), when it is that only the Windows one is there; "" otherwise.
static func proton_problem(exe: String) -> String:
	if OS.get_name() == "Windows":
		return ""
	if exe.to_lower().ends_with(".exe"):
		return WINDOWS_ONE
	if exe == "" and not no_factorio() and only_proton(OS.get_environment("HOME")):
		return WINDOWS_ONE
	return ""


## The install's data folder (read-data in config.ini) for a factorio.exe: bin/x64/../../data, or
## on macOS factorio.app/Contents/MacOS/../data.
static func read_data_dir(exe: String) -> String:
	var nat := _native()
	if nat != null:
		return str(nat.call("paths_read_data_dir", exe))
	var bin := exe.get_base_dir()
	if bin.ends_with("Contents/MacOS"):
		return bin.path_join("../data").simplify_path()
	return bin.path_join("../../data").simplify_path()


## Factorio's version from the install's base mod, e.g. "2.1.23", or "".
static func factorio_version(exe: String) -> String:
	var info := read_data_dir(exe).path_join("base/info.json")
	if not FileAccess.file_exists(info):
		return ""
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(info))
	return str(parsed.get("version", "")) if parsed is Dictionary else ""


## A path given as the install folder, its bin folder or the exe itself.
static func _exe_in(path: String) -> String:
	path = _absolute(path)
	if FileAccess.file_exists(path):
		return path
	var subs := [EXE, "x64/factorio.exe", "factorio.exe", "bin/x64/factorio", "Contents/MacOS/factorio",
			"factorio.app/Contents/MacOS/factorio"]
	if OS.get_name() != "Windows":
		# This system's own program first.
		subs = ["bin/x64/factorio", "Contents/MacOS/factorio", "factorio.app/Contents/MacOS/factorio", EXE,
				"x64/factorio.exe", "factorio.exe"]
	for sub: String in subs:
		if FileAccess.file_exists(path.path_join(sub)):
			return path.path_join(sub)
	return path  # missing: the launcher reports it with this path


static func _absolute(path: String) -> String:
	var nat := _native()
	if nat != null:
		return str(nat.call("paths_absolute", path, repo_dir()))
	path = path.strip_edges().replace("\\", "/")
	if path.is_relative_path():
		path = repo_dir().path_join(path)
	return path.simplify_path()


## Steam's folder from the registry (HKCU\Software\Valve\Steam SteamPath) or its default, then
## the other libraries listed in libraryfolders.vdf (Linux's and macOS's own folders elsewhere).
static func _steam_libraries() -> Array[String]:
	var out: Array[String] = []
	if no_factorio():
		return out
	if OS.get_name() != "Windows":
		return unix_steam_libraries(OS.get_environment("HOME"))
	var steam := "C:/Program Files (x86)/Steam"
	var output: Array = []
	if Programs.run("reg", ["query", "HKCU\\Software\\Valve\\Steam", "/v", "SteamPath"], output) == 0 and not output.is_empty():
		var m := RegEx.create_from_string("SteamPath\\s+REG_SZ\\s+(.+)").search(str(output[0]))
		if m != null:
			steam = m.get_string(1).strip_edges().replace("\\", "/")
	out.append(steam)
	out.append_array(ItemIcons._steam_libraries(steam.path_join("steamapps/libraryfolders.vdf")))
	return out
