extends Node
## Report a bug: nothing private goes into the zip people attach to a public page (bug_report.gd, report_clean.gd), and the
## local server makes its console password anew once (server_launcher.gd).
## All logs, names and passwords here are made up; what fails is said without them.
##   godot --headless --audio-driver Dummy --path client res://tests/report_privacy_test.tscn

const TestEnv := preload("res://tests/test_env.gd")
const BugReport := preload("res://scripts/menu/bug_report.gd")
const ReportClean := preload("res://scripts/menu/report_clean.gd")
const ServerLauncher := preload("res://scripts/menu/server_launcher.gd")
const SafeFile := preload("res://scripts/util/safe_file.gd")
const FrontEnd := preload("res://scripts/menu/front_end.gd")

## Put together here, so that no whole path stands in this file (tools/release/leak_scan.py).
const NAME := "Jo.Quill"
const HOME := "C:/" + "Users/" + NAME
const NOW := "k3v9x2m7q1" + "w8r4t6"  # the server's password now
const BEFORE := "p5n8b1z4c7" + "h2j9d3"  # and the one an older log has

var checks := 0
var fails := 0
var base := ""


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		print("FAIL: " + what)


func _ready() -> void:
	TestEnv.isolate("report-privacy")
	base = OS.get_temp_dir().path_join("zenith-tests/report-privacy-%d-data" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(base)
	_run.call_deferred()


func _run() -> void:
	_samples()
	_spellings()
	_paths()
	_bundle()
	_huge()
	_unreadable()
	await _dialog()
	_new_password()
	TestEnv._remove_tree(base)
	TestEnv.clean()
	print("report_privacy_test: %d checks, %d failures" % [checks, fails])
	print("report_privacy_test: %s" % ("PASS" if fails == 0 else "FAIL"))
	get_tree().quit(1 if fails > 0 else 0)


func put(file: String, text: String) -> String:
	return put_bytes(file, text.to_utf8_buffer())


func put_bytes(file: String, bytes: PackedByteArray) -> String:
	var path := base.path_join(file)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()
	return path


func cleaner(password := "") -> RefCounted:
	var c: RefCounted = ReportClean.new()
	c.who = {"home": HOME.replace("/", "\\"), "user": NAME, "pc": "QUILL-TOWER"}
	if password != "":
		c.know_password_file(put("known/rcon-password.txt", password + "\r\n"))
	return c


## The zip's files as text.
func unpacked(path: String) -> Dictionary:
	var out := {}
	var zip := ZIPReader.new()
	if path == "" or zip.open(path) != OK:
		return out
	for f in zip.get_files():
		if not f.ends_with("/"):
			out[f] = zip.read_file(f).get_string_from_utf8()
	zip.close()
	return out


## The lines that the launcher's rules must clean to the same (launcher/app/tests/reading_test.gd reads the same file).
func _samples() -> void:
	var file := ProjectSettings.globalize_path("res://").path_join("../launcher/app/tests/data/report_samples.json")
	if not FileAccess.file_exists(file):  # (launcher/ isn't in the public source)
		print("report_privacy_test: no launcher here, its shared lines are not checked")
		return
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(file))
	check(data is Dictionary and (data["cases"] as Array).size() > 20, "the shared lines are there")
	if not data is Dictionary:
		return
	var put := func(text: String) -> String:
		return text.replace("{HOME_BACK}", HOME.replace("/", "\\")).replace("{HOME_JSON}", HOME.replace("/", "\\\\")).replace("{HOME}", HOME).replace("{USERS}", "Users")
	for c: Dictionary in data["cases"]:
		var cl := cleaner()
		cl.learn(put.call(str(c.get("learn", ""))))
		var out: Variant = cl.clean(put.call(str(c["in"])))
		check(out is String and out == str(c["out"]), "shared line: %s" % c["name"])


## Every way a command line is written down. The password is known from nowhere else.
func _spellings() -> void:
	var lines := {
		"with a space": "--rcon-password %s --next",
		"with =": "--rcon-password=%s --next",
		"both quoted": "\"--rcon-password\" \"%s\" \"--next\"",
		"the value quoted": "--rcon-password \"%s\" --next",
		"= and quotes": "--rcon-password=\"%s\" --next",
		"quoted together": "\"--rcon-password=%s\" --next",
		"single quotes": "'--rcon-password' '%s' --next",
		"in capitals": "--RCON-PASSWORD %s --next",
		"a JSON list": "[\"--rcon-password\", \"%s\", \"--next\"]",
		"JSON in a JSON text": "{\"args\": \"--rcon-password \\\"%s\\\" --next\"}",
		"a JSON list in a JSON text": "{\"args\": \"[\\\"--rcon-password\\\",\\\"%s\\\",\\\"--next\\\"]\"}",
		"several spaces": "--rcon-password    %s --next",
		"a JSON setting": "{\"game_password\": \"%s\", \"--next\": 1}",
		"an escaped JSON setting": "\"{\\\"password\\\":\\\"%s\\\",\\\"--next\\\":1}\"",
	}
	for how: String in lines:
		for secret: String in [BEFORE, "a9-b$c.d*e", "ab,cd(ef)#1"]:
			var out: Variant = cleaner().clean("one\n" + str(lines[how]) % secret + "\ntwo\n")
			check(out is String and not out.contains(secret) and not out.contains(secret.substr(3)) and out.contains("<removed>") and out.contains("next")
				and out.begins_with("one\n") and out.ends_with("two\n"), "a password %s" % how)
	for quoted: String in ["\"--rcon-password\" \"%s\" \"--next\"", "--rcon-password=\"%s\" --next", "\"--rcon-password=%s\" --next"]:
		var out: Variant = cleaner().clean(quoted % "two words9")
		check(out is String and not out.contains("words9") and out.contains("next"), "a password with a space in quotes")
	var inner: Variant = cleaner().clean("--rcon-password \"ab\\\"cd99\" --next, then ab\"cd99 alone")
	check(inner is String and not inner.contains("cd99") and inner.contains("next"), "a password with a quote in it")
	# A log cut off in the middle of the password, by its end or by a broken line.
	for cut: String in ["\"--rcon-password\" \"%s", "--rcon-password %s", "--rcon-password=\"%s", "{\\\"--rcon-password\\\",\\\"%s"]:
		for ending: String in ["", "\n   0.002 2026"]:
			var out: Variant = cleaner().clean("before\n" + cut % BEFORE.left(9) + ending)
			check(out is String and not out.contains(BEFORE.left(4)) and out.begins_with("before") and out.ends_with(ending), "a line cut in the password")
	for ends: String in ["says " + NOW.left(8), NOW.right(8) + " it was"]:
		var out: Variant = cleaner(NOW).clean(ends)
		check(out is String and not out.contains(NOW.left(8)) and not out.contains(NOW.right(8)) and out.contains("<removed>"), "a log that begins or ends in the known password")
	var zeros := ("--rcon-password " + BEFORE + " and " + NOW.left(5)).to_utf8_buffer()
	zeros.append_array([0, 0, 0])
	zeros.append_array((NOW.substr(5) + " end").to_utf8_buffer())
	var text: Variant = cleaner(NOW).file_text(put_bytes("zeros.log", zeros))
	check(text is String and not text.contains(NOW.substr(5)) and not text.contains(BEFORE), "zeros of a power cut in the password")
	_zeros()
	var kept := "server-data/rcon-password.txt is there. RCON password rejected. Alice joined the game"
	check(cleaner(NOW).clean(kept) == kept, "nothing else is taken for a password, and players' names stay")


func _paths() -> void:
	for form: String in [HOME, HOME.to_lower(), HOME.replace("/", "\\"), HOME.replace("/", "\\\\"), HOME.replace("/", "\\\\\\\\")]:
		check(cleaner().clean("(%s/AppData/x) \"%s\" end" % [form, form]) == "(%USERPROFILE%/AppData/x) \"%USERPROFILE%\" end", "the user's folder, spelled the %d. way" % form.length())
	var others: Variant = cleaner().clean("D:\\" + "Users\\someone\\a, C:\\\\" + "Users\\\\Mary Ann\\\\b, /" + "Users/other/c, /home/other/d, " + "C:/" + "Users/last")
	check(others is String and not others.contains("someone") and not others.contains("Mary") and not others.contains("Ann") and not others.contains("other") and not others.contains("last")
		and others.contains("/home/<user>/d") and others.contains("/<user>/c"), "anybody's folder on Windows, Linux and macOS")
	check(cleaner().clean("jo.quill on quill-tower, Jo.Quillon") == "<user> on <pc>, Jo.Quillon", "the user's and the PC's name by themselves")
	var net: Variant = cleaner().clean("peer 81.2.69.142:34197, [2a02:8071:1::5]:34197, 127.0.0.1:34200, 192.168.1.5:34197, version 2.1.25, driver 32.0.15.9636, at 12:34:56")
	check(net == "peer <address>:34197, [<address>]:34197, 127.0.0.1:34200, 192.168.1.5:34197, version 2.1.25, driver 32.0.15.9636, at 12:34:56", "players' public addresses, and not the home network's or versions")


## A power cut leaves runs of zeros in a log: what comes after them stays, and megabytes of them don't take long.
func _zeros() -> void:
	var run := PackedByteArray()
	run.resize(4096)
	var bytes := "before the cut\n".to_utf8_buffer() + run + ("after it --rcon-password " + BEFORE.left(7)).to_utf8_buffer() + run + (BEFORE.substr(7) + " the last line\n").to_utf8_buffer()
	var text: Variant = cleaner().file_text(put_bytes("zeros/middle.log", bytes))
	check(text is String and text == "before the cut\nafter it --rcon-password <removed> the last line\n", "a log with zeros in it keeps what follows, and a password split by them is taken out")
	run.resize(6 * 1048576)
	var t0 := Time.get_ticks_msec()
	text = cleaner().file_text(put_bytes("zeros/many.log", "first\n".to_utf8_buffer() + run + "last\n".to_utf8_buffer()))
	var took := Time.get_ticks_msec() - t0
	print("report_privacy_test: 6 MB of zeros in %d ms" % took)
	check(text is String and text == "first\nlast\n" and took < 5000, "megabytes of zeros are handled in a few seconds")


## All the files together: a password that one names is in others too.
func _bundle() -> void:
	var command := "   0.001 Program arguments: \"factorio\" \"--rcon-password\" \"%s\" \"--next\"\n"
	var files := [
		[put("z/godot.log", "Zenith at %s\nmenu: connecting to play.example.org:34197\nthe old one was %s.\n" % [HOME, BEFORE]), "zenith/godot.log"],
		[put("s/factorio-current.log", command % NOW + "peer 81.2.69.142:34197 play.example.org\n"), "server/factorio-current.log"],
		[put("s/factorio-previous.log", command % BEFORE + "Alice joined the game\nand %s again, xx%sxx\n" % [NOW, NOW]), "server/factorio-previous.log"],
		[put("f/factorio-current.log", command % NOW.left(7)), "factorio/factorio-current.log"],
		[put("z/empty.log", ""), "zenith/empty.log"],
	]
	var left_out: Array = []
	var path := BugReport.write_zip(base.path_join("out/one.zip"), files, "Factorio 2.1 (%s/Games/factorio.exe)\n" % HOME, cleaner(NOW), left_out)
	var zip := unpacked(path)
	check(zip.size() == 5 and left_out.is_empty() and zip.has("system.txt"), "the zip has the logs and system.txt: %s, left out %s" % [zip.keys(), left_out])
	for f: String in zip:
		var text := str(zip[f])
		for bad: String in [NOW, BEFORE, NOW.left(7), NAME, "81.2.69.142", "play.example.org"]:
			check(not text.contains(bad), "%s has something private in it (%d)" % [f, [NOW, BEFORE, NOW.left(7), NAME].find(bad)])
	check(str(zip.get("server/factorio-previous.log")).contains("Alice joined the game"), "players' names stay readable")
	# As the menu makes it, with the server folder's own password file.
	var server: String = BugReport.Paths.server_data_dir()
	if not server.begins_with(OS.get_user_data_dir()):
		BugReport.Paths.keep_in_user_data = true
		server = BugReport.Paths.server_data_dir()
	check(server.begins_with(OS.get_user_data_dir()), "the test has a server folder of its own")
	if server.begins_with(OS.get_user_data_dir()):
		DirAccess.make_dir_recursive_absolute(server)
		FileAccess.open(server.path_join("rcon-password.txt"), FileAccess.WRITE).store_string(NOW + "\n")
		FileAccess.open(server.path_join("factorio-current.log"), FileAccess.WRITE).store_string(command % NOW + "and " + NOW)
		FileAccess.open(server.path_join("factorio-previous.log"), FileAccess.WRITE).store_string(command % BEFORE)
		FileAccess.open("user://logs/godot.log", FileAccess.WRITE).store_string("said %s and %s\n" % [BEFORE, NOW])
		zip = unpacked(BugReport.make_bundle())
		check(zip.has("server/factorio-current.log") and zip.has("server/factorio-previous.log") and zip.has("zenith/godot.log"), "the menu's zip has the logs: %s" % [zip.keys()])
		for f: String in zip:
			check(not str(zip[f]).contains(NOW) and not str(zip[f]).contains(BEFORE), "the menu's zip: a password in %s" % f)


## Longer than what is kept: the cut goes through lines and through the password, and a log can be one endless line.
func _huge() -> void:
	var line := "   1.000 Info peer 81.2.69.142:34197 at 12:34:56 --rcon-password %s \"%s/x\" and %s\n" % [NOW, HOME, NOW]
	var bytes := line.repeat(int(12.0 * 1048576 / line.length())).to_utf8_buffer()
	var t0 := Time.get_ticks_msec()
	var files := [[put_bytes("huge/lines.log", bytes), "server/lines.log"], [put_bytes("huge/one.log", line.replace("\n", " ").repeat(int(12.0 * 1048576 / line.length())).to_utf8_buffer()), "server/one.log"]]
	var path := BugReport.write_zip(base.path_join("out/huge.zip"), files, "x\n", cleaner(), [])
	print("report_privacy_test: two logs of 12 MB in %d ms" % (Time.get_ticks_msec() - t0))
	var zip := unpacked(path)
	for f: String in zip:
		check(not str(zip[f]).contains(NOW.left(6)) and not str(zip[f]).contains(NOW.right(6)) and not str(zip[f]).contains(NAME) and not str(zip[f]).contains("81.2.69"), "nothing private in a very large log: %s" % f)
	check(str(zip.get("server/lines.log")).length() > 6000000 and str(zip.get("server/lines.log")).contains("MB left out here"), "its start and its end are there")
	DirAccess.remove_absolute(files[0][0])
	DirAccess.remove_absolute(files[1][0])


## Never the file as it is.
func _unreadable() -> void:
	var left_out: Array = []
	var files := [[base.path_join("not/there.log"), "server/gone.log"], [put("ok.log", "fine\n"), "server/ok.log"]]
	var zip := unpacked(BugReport.write_zip(base.path_join("out/two.zip"), files, "x\n", cleaner(), left_out))
	check(left_out == ["server/gone.log"] and zip.has("server/ok.log") and not zip.has("server/gone.log"), "a log that can't be read stays out and is named: %s" % [left_out])
	var c := cleaner(NOW)
	c._broken = true  # (as after a password file or a rule that failed)
	left_out = []
	zip = unpacked(BugReport.write_zip(base.path_join("out/three.zip"), [files[1]], "x\n", c, left_out))
	check(left_out == ["system.txt", "server/ok.log"] and zip.is_empty(), "nothing goes in as it is when it can't be cleaned: %s" % [left_out])
	var no_folder := put("a-file", "x").path_join("zip.zip")
	check(BugReport.write_zip(no_folder, [files[1]], "x\n", cleaner(), []) == "", "no zip is said, not taken for one")
	check(BugReport.problem_text("", []).contains("couldn't be written") and BugReport.problem_text("a.zip", []) == ""
		and BugReport.problem_text("a.zip", ["server/gone.log"]).contains("server/gone.log"), "the player is told what isn't there")
	check(not BugReport.issue_url("").uri_decode().contains("drag"), "and the page doesn't ask for a zip that isn't there")


func _dialog() -> void:
	for word: String in ["console password", "user name", "PC's name", "internet addresses", "Players' names", "own Factorio's last log"]:
		check(FrontEnd.BUG_TEXT.contains(word), "the dialog says what is in the zip and what isn't: " + word)
	var left_out: Array = []
	var path: String = await BugReport.make_bundle_later(get_tree(), left_out)
	check(path != "" and unpacked(path).has("system.txt"), "the same zip from a worker")


## The console password from before 0.3.4 is replaced once, and only by a server that runs.
func _new_password() -> void:
	var data := base.path_join("server")
	var file := data.path_join("rcon-password.txt")
	put("server/rcon-password.txt", BEFORE + "\n")
	var l := ServerLauncher.new()
	l._data = data
	l._password = BEFORE
	check(l._renew_password() and l._password != BEFORE and l._password.length() == 24, "the first start makes a new one")
	check(FileAccess.get_file_as_string(file).strip_edges() == BEFORE, "the file keeps the old one until that server runs (another may be running with it)")
	SafeFile.arrives_for_test = 0
	l._keep_renewed()
	SafeFile.arrives_for_test = -1
	check(FileAccess.get_file_as_string(file).strip_edges() == BEFORE and l._renew_password(), "one that couldn't be written is made again at the next start")
	var now := l._password
	l._keep_renewed()
	check(FileAccess.get_file_as_string(file) == now + "\n", "then the file has it, as run-server.ps1 and run-headless.sh read it")
	check(not l._renew_password() and l._password == now, "and the next starts keep it")
	l.free()
