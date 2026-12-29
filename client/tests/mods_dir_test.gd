extends SceneTree
## Where the player's Factorio mods are (paths.gd factorio_mods_dir), which a save's mods are linked
## from, with made-up Windows, Linux and macOS folders: the system's folder, a zip install that keeps
## its own (config-path.cfg), a config.ini write-data of the player's own, Flatpak and Snap Steam. Its
## own folders in user://, APPDATA and HOME pointed at them. Run headless:
##   godot --headless --path client -s res://tests/mods_dir_test.gd
## Prints "MODS DIR FAILS: 0" when all pass; quits with 1 otherwise.

const Settings := preload("res://scripts/menu/settings.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const FactorioKeys := preload("res://scripts/player/factorio_keys.gd")
const FLATPAK := ".var/app/com.valvesoftware.Steam"
const SNAP := "snap/steam/common"

var _fails := 0
var _run := ""
var _case := ""
var _count := 0


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _write(file: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(file.get_base_dir())
	var f := FileAccess.open(file, FileAccess.WRITE)
	f.store_string(text)
	f.close()


## A new case: empty folders of its own, a Factorio install with this config-path.cfg, and APPDATA
## (Windows shape) or HOME alone (Linux, macOS).
func _start(windows: bool, uses_system := true) -> void:
	_count += 1
	_case = _run.path_join("case%d" % _count)
	var install := _case.path_join("install")
	_write(install.path_join("bin/x64/factorio.exe"), "")
	_write(install.path_join("config-path.cfg"), "config-path=__PATH__%s/config\r\nuse-system-read-write-data-directories=%s\r\n" % [
		"system-write-data__" if uses_system else "executable__/../..", "true" if uses_system else "false"])
	Settings.set_value("factorio", "executable", install.path_join("bin/x64/factorio.exe"))
	OS.set_environment("APPDATA", _case.path_join("appdata") if windows else "")
	OS.set_environment("HOME", _case.path_join("home"))


func _ini(file: String, write_data: String) -> void:
	_write(_case.path_join(file), "; version=13\r\n[path]\r\nread-data=__PATH__executable__/../../data\r\nwrite-data=%s\r\n" % write_data)


func _mod(dir: String) -> void:
	_write(_case.path_join(dir).path_join("mods/some-mod_1.0.0.zip"), "")


func _folder(dir: String) -> void:
	DirAccess.make_dir_recursive_absolute(_case.path_join(dir))


func _expect(dir: String, what: String) -> void:
	var got := Paths.factorio_mods_dir()
	var want := _case.path_join(dir).path_join("mods").simplify_path() if dir != "" else ""
	_check(got.simplify_path() == want if want != "" else got == "", "%s: wanted %s, got %s" % [what, want.trim_prefix(_run), got.trim_prefix(_run)])


func _initialize() -> void:
	_run = ProjectSettings.globalize_path("user://mods_dir_test/%d" % Time.get_ticks_usec())
	DirAccess.make_dir_recursive_absolute(_run)
	Settings.path = _run.path_join("settings.cfg")
	var appdata := OS.get_environment("APPDATA")
	var home := OS.get_environment("HOME")

	_start(true)
	_folder("appdata/Factorio/saves")
	_mod("appdata/Factorio")
	_ini("appdata/Factorio/config/config.ini", "__PATH__system-write-data__")
	_expect("appdata/Factorio", "Windows, Steam or the installer")

	_start(true, false)
	_ini("install/config/config.ini", "__PATH__executable__/../..")
	_mod("install")
	_expect("install", "Windows zip install, no system folder")

	_start(true, false)
	_folder("appdata/Factorio/saves")
	_folder("appdata/Factorio/mods")
	_mod("install")
	_expect("install", "zip install never run, an empty system mods folder left over")

	_start(true)
	_folder("appdata/Factorio/saves")
	_ini("appdata/Factorio/config/config.ini", _case.path_join("mine").replace("/", "\\"))
	_mod("mine")
	_expect("mine", "config.ini's write-data moved")

	_start(true, false)
	_folder("appdata/Factorio/saves")
	_mod("appdata/Factorio")
	_mod("install")
	_expect("appdata/Factorio", "both have mods: the one that worked before stays")

	_start(true)
	_mod("appdata/Factorio")
	_expect("appdata/Factorio", "mods but no saves folder yet")

	_start(false)
	_folder("home/.factorio/saves")
	_mod("home/.factorio")
	_expect("home/.factorio", "Linux")

	for sandbox: String in [FLATPAK, SNAP]:
		_start(false)
		_folder("home/%s/.factorio/saves" % sandbox)
		_mod("home/%s/.factorio" % sandbox)
		_expect("home/%s/.factorio" % sandbox, "Linux, Steam in " + sandbox)
		var found := Paths.factorio_saves_dir().simplify_path()
		_check(found == _case.path_join("home/%s/.factorio/saves" % sandbox).simplify_path(), "its saves are found: " + sandbox)

	_start(false)
	_mod("home/Library/Application Support/factorio")
	_expect("home/Library/Application Support/factorio", "macOS, no saves folder yet")

	_start(false)
	_expect("", "no Factorio folders at all")

	_start(true, false)
	_folder("appdata/Factorio/saves")
	_folder("install/saves")
	_mod("appdata/Factorio")
	_mod("install")
	var dirs := Paths.factorio_mods_dirs()
	var want: Array[String] = [_case.path_join("appdata/Factorio/mods").simplify_path(), _case.path_join("install/mods").simplify_path()]
	_check(dirs == want, "mods are linked from every folder that holds one, the system's first: %s" % [dirs])
	var others := Paths.factorio_other_saves_dirs()
	var zip_saves: Array[String] = [_case.path_join("install/saves").simplify_path()]
	_check(others == zip_saves, "a zip install's saves are listed beside the system's: %s" % [others])

	# (still the zip install beside the system's folder)
	var saving: Node = load("res://scripts/menu/world_save.gd").new()
	for dir: String in ["appdata/Factorio/saves", "install/saves"]:
		_check(saving._first_time(_case.path_join(dir).path_join("Mine.zip"), {}), "a copy is kept before the first write into " + dir)
		_check(not saving._first_time(_case.path_join(dir).path_join("Mine.zip"), {"made": true}), "not of a world Zenith made: " + dir)
	_check(saving._first_time(_case.path_join("elsewhere/Mine.zip"), {}) == (not saving._every_time()),  # (by default any folder's)
		"outside Factorio's saves folders: a copy too, unless asked every time")
	saving.free()

	for sandbox: String in [FLATPAK, SNAP]:
		_start(false)
		var ini := _case.path_join("home/%s/.factorio/config/config.ini" % sandbox)
		_check(FactorioKeys.candidates("").has(ini), "config.ini is looked for in " + sandbox)

	var roots := Paths.unix_steam_libraries("/h")
	for root in ["/h/.steam/steam", "/h/.local/share/Steam", "/h/%s/.local/share/Steam" % FLATPAK, "/h/%s/.local/share/Steam" % SNAP]:
		_check(roots.has(root), "Factorio is searched for in Steam's " + root)

	OS.set_environment("APPDATA", appdata)
	OS.set_environment("HOME", home)
	print("MODS DIR FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
