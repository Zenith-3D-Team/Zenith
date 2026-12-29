extends RefCounted
## Every World3D of our own is made here, on the main thread, with the render thread at rest.
##
## Godot 4.8 makes a world's scenario in two steps: its place at once on the calling thread, its contents later on the render
## thread. A frame drawn between the two goes through the scenario's trees all the same (RendererSceneCull::update takes a
## place without contents for a finished one), and reads whatever that memory held before: a crash when it isn't zero.
## Waiting for the render thread first leaves no frame between the two steps, as only the main thread asks for frames.
## tools/test_own_worlds.py finds worlds made anywhere else.


static func make() -> World3D:
	_wait()
	return World3D.new()


## `vp.own_world_3d = true`.
static func give(vp: Viewport) -> void:
	_wait()
	vp.own_world_3d = true


static func _wait() -> void:
	if OS.get_thread_caller_id() != OS.get_main_thread_id():
		push_error("a world is made outside the main thread: a frame may be asked for between its two steps")
	RenderingServer.force_sync()
