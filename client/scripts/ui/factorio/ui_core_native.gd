extends RefCounted
## Shared accessor for the native UiCoreNative singleton (belt_sim GDExtension).

const NativeLibrary := preload("res://scripts/native_library.gd")

static var _instance: RefCounted = null


static func get_instance() -> RefCounted:
	if _instance == null:
		NativeLibrary.ensure()
		if ClassDB.class_exists(&"UiCoreNative"):
			_instance = ClassDB.instantiate(&"UiCoreNative")
	return _instance
