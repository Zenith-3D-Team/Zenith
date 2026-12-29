extends Node
## One quit through one path per run; tools/test_quit_trace.py starts this once for each and checks the "[quit] ..." line.
## Run headless: godot --headless --audio-driver Dummy --path client --log-file <abs> res://tests/quit_trace_case.tscn -- <path>
## Paths: note (QuitTrace.note then quit), killed (the same, then ended by force), unrecorded (a bare get_tree().quit(), as a test's own), boot-close (a close request
## on the boot screen), menu-close (a close request on the front end), boot-cancel (the boot screen's Cancel).

const Boot := preload("res://scripts/menu/boot.gd")
const FrontEndScript := preload("res://scripts/menu/front_end.gd")
const QuitTrace := preload("res://scripts/menu/quit_trace.gd")


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var path: String = args[0] if args.size() > 0 else "note"
	match path:
		"note":
			QuitTrace.note("test note")
			get_tree().quit()
		"killed":  # as exit_guard.gd ends a Zenith that hangs, and as a crash does
			print("what print() says")
			QuitTrace.note("test note, then killed")
			OS.kill(OS.get_process_id())
		"unrecorded":
			get_tree().quit()
		"boot-close", "boot-cancel":
			var ps := GDScript.new()
			ps.source_code = "extends \"res://scripts/menu/boot.gd\"\nfunc _ready() -> void:\n\tpass\n"
			ps.reload()
			var boot: Node = ps.new()
			add_child(boot)
			if path == "boot-close":
				boot.notification(NOTIFICATION_WM_CLOSE_REQUEST)
			else:
				boot._quit_requested()
		"menu-close":
			var fe: Node = FrontEndScript.new()
			add_child(fe)
			var stand := GDScript.new()
			stand.source_code = "extends Node3D\nvar hud = null\nvar addons = null\nvar world = null\nvar rig = null\nvar avatar = null\nvar backdrop_recorder = null\nfunc set_game_input(_on: bool) -> void:\n\tpass\n"
			stand.reload()
			var main: Node = stand.new()
			add_child(main)
			fe.main = main
			fe.notification(NOTIFICATION_WM_CLOSE_REQUEST)
		_:
			printerr("unknown path " + path)
			get_tree().quit(2)
