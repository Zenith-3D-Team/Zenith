extends RefCounted
## Takes the private parts out of what goes into a bug report's zip (bug_report.gd), which people attach to a public page:
## the local server's console password and any other, the user's folder and name, this PC's name, and the public internet
## addresses of players and servers. What players are called stays, and so do the home network's addresses.
##
## The rules and the words put in are those of the launcher's reports (launcher/app/scripts/core/bug_report.gd clean()): keep
## the two alike. launcher/app/tests/data/report_samples.json has lines that both must clean to the same, letter for letter.
##
## A file that can't be read or cleaned gives null: it is left out of the zip, never put in as it is.

const Paths := preload("res://scripts/menu/paths.gd")
const Settings := preload("res://scripts/menu/settings.gd")

## Of a longer log the start (versions, hardware, mods) and the end (what happened) are kept.
const KEEP_START := 1024 * 1024
const KEEP_END := 7 * 1024 * 1024
const REMOVED := "<removed>"
## A shorter word is no password that could be looked for in a whole log.
const SECRET_MIN := 4
## Names of users and computers that are ordinary words in a log, and those a Linux gives every computer.
const PLAIN_NAMES := ["user", "users", "admin", "administrator", "player", "root", "steam", "factorio", "zenith", "game", "default", "public", "home", "godot",
	"localhost", "linux", "ubuntu", "debian", "fedora", "arch", "archlinux", "mint", "manjaro", "bazzite", "steamdeck"]

## A value: quoted (the quotes escaped or not, the closing one maybe cut off) or up to the next space.
const VALUE := "(\\\\+\"[^\"\\r\\n]*\"?|\\\\+'[^'\\r\\n]*'?|\"(?:[^\"\\\\\\r\\n]|\\\\.)*\"?|'[^'\\r\\n]*'?|[^\\s\"']+)"
## The option and its value in quotes together, and each by itself: with a space, "=", or as a list's next entry.
const OPTION_QUOTED := "(?i)(\"--?rcon-password[= ])([^\"\\r\\n]+)"
const OPTION := "(?i)(--?rcon-password(?:\\\\*[\"'])?(?:\\s*[=,:]\\s*|\\s+))" + VALUE
const NAMED_SECRET := "(?i)((?:password|passwd|token|secret)(?:\\\\*[\"'])?(?:\\s*[=:]\\s*|\\s+(?=\\\\*[\"'])))" + VALUE

## A host in a line of Zenith's log, or after an option.
const NAMED_HOST := "(?:menu: connecting to |menu: (?:no )?local RCON at |menu: RCON through the relay at |menu: in the game \\(|bridge: relay at |--mp-connect[\"']?[\\s=]+[\"']?|--menu-connect=|--factorio-host=|--host=)([^\\s,\"')]+(?=:\\d+)|[^\\s,\"')]+)"
const VERSION_BEFORE := "(?i)\\b(?:versions?|driver|build|release|ver|api|factorio|zenith|mods?|dlss|fsr|streamline|runtime|windows|linux|vulkan|opengl|direct3d|nvidia|amd|intel|mesa|sdk|dll|v)[\"']?[ :=(]*v?$"

var who := {}  # {home, user, pc}
var _secrets: Array[String] = []  # the longest first: one may be the start of another
var _hosts := {}
var _broken := false  # something needed for cleaning couldn't be read: nothing counts as clean


## For this PC, its user and its local server. On the main thread: it asks the settings.
static func here() -> RefCounted:
	var c: RefCounted = new()
	var home := OS.get_environment("USERPROFILE") if OS.get_name() == "Windows" else OS.get_environment("HOME")
	c.who = {"home": home, "user": _first([OS.get_environment("USERNAME"), OS.get_environment("USER"), home.replace("\\", "/").get_file()]),
		"pc": _first([OS.get_environment("COMPUTERNAME"), OS.get_environment("HOSTNAME"), _line_of("/proc/sys/kernel/hostname"), _line_of("/etc/hostname")]).get_slice(".", 0)}
	for dir: String in [Paths.server_data_dir(), Paths.repo_dir().path_join("server/data")]:
		c.know_password_file(dir.path_join("rcon-password.txt"))
	c.know_host(str(Settings.get_value("factorio", "last_address")))
	return c


static func _line_of(file: String) -> String:
	var f := FileAccess.open(file, FileAccess.READ) if FileAccess.file_exists(file) else null
	return f.get_line().strip_edges() if f != null else ""


static func _first(values: Array) -> String:
	for v: String in values:
		if v != "":
			return v
	return ""


# --- what it knows -------------------------------------------------------------------------------------------------

## The password in a file (rcon-password.txt). One that is there and can't be read: nothing can be called clean.
func know_password_file(file: String) -> void:
	if not FileAccess.file_exists(file):
		return
	var f := FileAccess.open(file, FileAccess.READ)
	if f == null:
		_broken = true
		return
	_know(f.get_as_text().trim_prefix("\ufeff").strip_edges())


func _know(secret: String) -> void:
	if secret.length() < SECRET_MIN or secret.begins_with("<"):
		return
	for form: String in [secret, secret.json_escape(), secret.uri_encode()]:
		if not _secrets.has(form):
			_secrets.append(form)
	_secrets.sort_custom(func(a: String, b: String) -> bool: return a.length() > b.length())


## Notes the host of "host", "host:port", "[v6]:port" or a v6 address, unless it is local.
func know_host(address: String) -> void:
	var host := address.strip_edges()
	if host.begins_with("["):
		host = host.get_slice("]", 0).trim_prefix("[")
	elif host.count(":") == 1:
		host = host.get_slice(":", 0)
	if host.length() < 3 or host.is_valid_int() or host.to_lower() == "localhost" or host.begins_with("<"):
		return
	if host.is_valid_ip_address() and not (_public_v6(host) if host.contains(":") else _public_v4(host)):
		return
	_hosts[host] = true


## The passwords and hosts that `text` names, to be taken out of every file.
func learn(text: String) -> void:
	for pattern: String in [OPTION_QUOTED, OPTION]:
		for m in _re(pattern).search_all(text):
			var value := _bare(m.get_string(2))
			if not value.begins_with("--"):  # (an option without a value)
				_know(value)
	for m in _re(NAMED_HOST).search_all(text):
		know_host(m.get_string(1))


## A value without its quotes.
static func _bare(value: String) -> String:
	var v := value.lstrip("\\")
	for quote: String in ["\"", "'"]:
		if v.begins_with(quote):
			var closed := v.length() > 1 and v.ends_with(quote)
			v = v.substr(1, v.length() - (2 if closed else 1))
			return v.rstrip("\\") if value.begins_with("\\") else v.c_unescape() if v.contains("\\\"") else v
	return v


# --- taking it out ---------------------------------------------------------------------------------------------------

## A file's text as it may go into the zip, null when it can't be read or cleaned.
func file_text(file: String) -> Variant:
	var text: Variant = read(file)
	return clean(text) if text is String else null


## `text` without the private parts, null when that didn't work.
func clean(text: String) -> Variant:
	if _broken:
		return null
	if text == "":
		return ""
	learn(text)
	var out := _without_passwords(text)
	out = _without_names(out)
	out = _without_addresses(out)
	var left := out.replace(REMOVED, "")
	if _broken or out == "" or _secrets.any(func(s: String) -> bool: return left.contains(s)):
		return null
	return out


## A log as it is, null when it can't be read. Only for clean() and learn().
static func read(file: String) -> Variant:
	var f := FileAccess.open(file, FileAccess.READ)
	if f == null:
		return null
	var size := f.get_length()
	if size <= KEEP_START + KEEP_END:
		var bytes := f.get_buffer(size)
		return _decoded(bytes) if bytes.size() == size else null
	# Whole lines at the cut, so no half of a path or password gets past clean().
	var start := f.get_buffer(KEEP_START)
	f.seek(size - KEEP_END)
	var end := f.get_buffer(KEEP_END)
	if start.size() != KEEP_START or end.is_empty():
		return null
	var last := start.rfind(10)
	var first := end.find(10)
	return _decoded(start.slice(0, last + 1)) + "\n(%d MB left out here)\n\n" % ((size - KEEP_START - KEEP_END) / 1048576) \
		+ (_decoded(end.slice(first + 1)) if first >= 0 else "")


## Without what isn't text. A power cut leaves zeros in a log: get_string_from_utf8() stops at the first, and they would
## split a word that is looked for. So what stands between them is decoded piece by piece and joined without them.
static func _decoded(bytes: PackedByteArray) -> String:
	if bytes.find(0) < 0:
		return bytes.get_string_from_utf8().replace("\ufffd", "")
	var parts := PackedStringArray()
	var at := 0
	while at < bytes.size():
		var zero := bytes.find(0, at)
		if zero < 0:
			zero = bytes.size()
		if zero > at:
			parts.append(bytes.slice(at, zero).get_string_from_utf8())
		at = zero + 1
	return "".join(parts).replace("\ufffd", "")


func _without_passwords(text: String) -> String:
	var out := text
	for secret in _secrets:
		out = out.replace(secret, REMOVED)
		# A log cut off in the middle of it.
		for n in range(secret.length() - 1, SECRET_MIN - 1, -1):
			if out.ends_with(secret.left(n)):
				out = out.left(out.length() - n) + REMOVED
			if out.begins_with(secret.right(n)):
				out = REMOVED + out.substr(n)
	for pattern: String in [OPTION_QUOTED, OPTION, NAMED_SECRET]:
		out = _sub(out, pattern, "$1" + REMOVED)
	return out


func _without_names(text: String) -> String:
	var out := text
	var home := str(who.get("home", "")).replace("\\", "/").trim_suffix("/")
	# The home folder as it is, with either slash, doubled in JSON or not, in any case.
	if home.length() > 3:
		var parts := PackedStringArray()
		for p in home.split("/"):
			parts.append(_escaped(p))
		out = _sub(out, "(?i)" + "[\\\\/]+".join(parts) + "(?![\\w.-])", "%USERPROFILE%" if home.contains(":") else "/home/<user>")
	# Anybody's: another account's folder, the same one seen from WSL or a server, a short name (NAME~1). A name may have
	# spaces when the path goes on after it.
	const NAME := "(?!%|<)(?:[^\\\\/\\r\\n\"'<>|:*?,;)]{1,64}(?=[\\\\/])|[^\\\\/\\s\"'<>|:*?,;)]+)"
	out = _sub(out, "(?i)\\b[a-z]:[\\\\/]+users[\\\\/]+" + NAME, "%USERPROFILE%")
	out = _sub(out, "(?i)([\\\\/]users[\\\\/]+)" + NAME, "$1<user>")
	out = _sub(out, "(?i)([\\\\/]home[\\\\/]+)(?!%|<)[^\\\\/\\s\"'<>|:*?,;)]+", "$1<user>")
	# Linux puts a USB drive at /media/<user>/ or /run/media/<user>/.
	out = _sub(out, "(?i)(?<![\\w.-])((?:/run)?/media/)(?!<)[^\\/\\s\"'<>|:*?,;)]+", "$1<user>")
	for n: Array in [[who.get("user", ""), "<user>"], [who.get("pc", ""), "<pc>"]]:
		var name := str(n[0])
		if name.length() >= 3 and not PLAIN_NAMES.has(name.to_lower()):
			out = _sub(out, "(?i)(?<![A-Za-z0-9])" + _escaped(name) + "(?![A-Za-z0-9])", str(n[1]))
	return out


## The internet addresses of players and servers, and the names of the servers Zenith was connected to. This computer's
## and the home network's stay: they say nothing about anybody, and often what is wrong.
func _without_addresses(text: String) -> String:
	var out := text
	if not _hosts.is_empty():  # all in one go: a long log can name hundreds
		var any := PackedStringArray(_hosts.keys().map(func(host: String) -> String: return _escaped(host)))
		out = _sub(out, "(?i)(?<![\\w.-])(?:" + "|".join(any) + ")(?![\\w-]|\\.\\w)", "<address>")
	out = _replace_some(out, "(?i)(?<![\\w:.])(?:[0-9a-f]{0,4}:){2,7}(?:(?:\\d{1,3}\\.){3}\\d{1,3}|[0-9a-f]{0,4})(?![\\w:])", _is_public_v6)
	return _replace_some(out, "(?<![\\w.-])(?:\\d{1,3}\\.){3}\\d{1,3}(?![\\w-]|\\.\\w)", _is_public_v4)


## `pattern`'s matches that `wanted` says yes to (text, where it starts, where it ends) become <address>.
func _replace_some(text: String, pattern: String, wanted: Callable) -> String:
	var parts := PackedStringArray()
	var at := 0
	for m in _re(pattern).search_all(text):
		if bool(wanted.call(text, m.get_start(), m.get_end())):
			parts.append(text.substr(at, m.get_start() - at))
			parts.append("<address>")
			at = m.get_end()
	if at == 0:
		return text
	parts.append(text.substr(at))
	return "".join(parts)


static func _is_public_v6(text: String, from: int, to: int) -> bool:
	return _public_v6(text.substr(from, to - from))


static func _public_v6(address: String) -> bool:
	var a := address.to_lower()
	if not a.is_valid_ip_address() or not (a.contains("::") or a.count(":") == 7):  # 12:34:56 is a time
		return false
	if a.contains("."):  # ::ffff:127.0.0.1
		return _public_v4(a.get_slice(":", a.count(":")))
	if RegEx.create_from_string("\\d").search(a) == null:  # Add::Face is code
		return false
	return a != "::1" and not a.begins_with("fe80:") and RegEx.create_from_string("^f[cd][0-9a-f]{2}:").search(a) == null


## Four numbers with dots are also a version. With a port they are an address; without one, what stands before decides.
static func _is_public_v4(text: String, from: int, to: int) -> bool:
	var address := text.substr(from, to - from)
	if not _public_v4(address):
		return false
	if RegEx.create_from_string("^:\\d{2,5}(?!\\d)").search(text.substr(to, 7)) != null:
		return true
	if address.begins_with("2.0.") or address.begins_with("2.1."):  # Factorio's versions
		return false
	var before := text.substr(maxi(0, from - 24), mini(from, 24))
	return RegEx.create_from_string(VERSION_BEFORE).search(before) == null


static func _public_v4(address: String) -> bool:
	var n := PackedInt32Array()
	for part in address.split("."):
		n.append(int(part))
		if part.length() > 3 or n[-1] > 255:
			return false
	return n.size() == 4 and not (n[0] in [0, 10, 127] or n[0] >= 224 or (n[0] == 192 and n[1] == 168) or (n[0] == 169 and n[1] == 254)
		or (n[0] == 172 and n[1] >= 16 and n[1] <= 31))


func _re(pattern: String) -> RegEx:
	var re := RegEx.create_from_string(pattern)
	if re == null or not re.is_valid():
		_broken = true
		return RegEx.create_from_string("(?!)")
	return re


func _sub(text: String, pattern: String, by: String) -> String:
	var out := _re(pattern).sub(text, by, true)
	if out == "" and text != "":  # how RegEx says that it gave up
		_broken = true
	return out


static func _escaped(words: String) -> String:
	return RegEx.create_from_string("([\\\\.^$|?*+()\\[\\]{}])").sub(words, "\\$1", true)
