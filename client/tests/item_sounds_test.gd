extends SceneTree
## The items' own sounds (item_sounds.gd) read from a stand-in install whose prototype files are made up here
## in the real files' shapes, with Zenith's own names (no Factorio data): `item_sound(...)` tables, base's
## entity/sounds.lua one-file entries, and an item file naming its sounds as a table key, a plain
## "__mod__/file.ogg" and a `{filename = ..., volume = ...}` table. Checks pick, move and drop per item, drop
## falling back to the move sound, open/close only from item files (an entity's window sound left out), an
## unknown item generic (move/pick) or without a window sound, and set_sound over what the scan found.
##   godot --headless --audio-driver Dummy --path client -s res://tests/item_sounds_test.gd
## Prints "ITEM SOUNDS FAILS: 0" when all pass; quits with 1 otherwise.

const ItemSounds := preload("res://scripts/fx/item_sounds.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const TestEnv := preload("res://tests/test_env.gd")

const ITEM_SOUNDS := "local item_sounds = {}\nitem_sounds.zt_plate_move = item_sound(\"zt-plate-move.ogg\", 0.8)\nitem_sounds.zt_plate_pick = item_sound(\"zt-plate-pick.ogg\")\nitem_sounds.zt_planner_move = item_sound(\"zt-planner-move.ogg\", 0.7)\nreturn item_sounds\n"
const SOUNDS := "local sounds = {}\nsounds.zt_suit_open = { filename = \"__base__/sound/zt-suit-open.ogg\", volume = 0.8 }\nsounds.zt_suit_close = { filename = \"__base__/sound/zt-suit-close.ogg\", volume = 0.8 }\nsounds.zt_crate_open = { filename = \"__base__/sound/zt-crate-open.ogg\", volume = 0.6 }\nreturn sounds\n"
const ITEMS := "data:extend({\n  {\n    type = \"item\",\n    name = \"zt-plate\",\n    inventory_move_sound = item_sounds.zt_plate_move,\n    pick_sound = item_sounds.zt_plate_pick,\n    drop_sound = item_sounds.zt_plate_move,\n  },\n  {\n    type = \"copy-paste-tool\",\n    name = \"zt-copy\",\n    pick_sound = \"__base__/sound/zt-copy-cursor.ogg\"\n  },\n  {\n    type = \"blueprint\",\n    name = \"zt-print\",\n    inventory_move_sound = item_sounds.zt_planner_move,\n    open_sound = \"__base__/sound/zt-item-open.ogg\",\n    close_sound = {filename = \"__base__/sound/zt-item-close.ogg\", volume = 0.5}\n  },\n  {\n    type = \"armor\",\n    name = \"zt-suit\",\n    open_sound = sounds.zt_suit_open,\n    close_sound = sounds.zt_suit_close\n  }\n})\n"
const ENTITIES := "data:extend({\n  {\n    type = \"container\",\n    name = \"zt-crate\",\n    open_sound = sounds.zt_crate_open,\n    close_sound = sounds.zt_crate_open\n  }\n})\n"

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _initialize() -> void:
	TestEnv.isolate("item-sounds-test")
	var install := ProjectSettings.globalize_path("user://item-sounds/install")
	_write(install.path_join("base/prototypes/item_sounds.lua"), ITEM_SOUNDS)
	_write(install.path_join("base/prototypes/entity/sounds.lua"), SOUNDS)
	_write(install.path_join("base/prototypes/item.lua"), ITEMS)
	_write(install.path_join("base/prototypes/entity/entities.lua"), ENTITIES)
	ItemIcons.data_dir = install
	ItemIcons._searched = true
	ItemSounds._started = true  # scanned here, not on a worker
	ItemSounds._scan()

	check(ItemSounds.pick_sound("zt-plate") == ["base/sound/item/zt-plate-pick.ogg", 1.0], "a table key's pick sound, volume 1 by default: %s" % [ItemSounds.pick_sound("zt-plate")])
	check(ItemSounds.move_sound("zt-plate") == ["base/sound/item/zt-plate-move.ogg", 0.8], "its move sound: %s" % [ItemSounds.move_sound("zt-plate")])
	check(ItemSounds.drop_sound("zt-plate") == ["base/sound/item/zt-plate-move.ogg", 0.8], "its drop sound: %s" % [ItemSounds.drop_sound("zt-plate")])
	check(ItemSounds.pick_sound("zt-copy") == ["base/sound/zt-copy-cursor.ogg", 1.0], "a plain file name's pick sound: %s" % [ItemSounds.pick_sound("zt-copy")])
	check(ItemSounds.drop_sound("zt-print") == ["base/sound/item/zt-planner-move.ogg", 0.7], "no drop_sound: the move sound: %s" % [ItemSounds.drop_sound("zt-print")])
	check(ItemSounds.open_sound("zt-print") == ["base/sound/zt-item-open.ogg", 1.0], "a plain file name's open sound: %s" % [ItemSounds.open_sound("zt-print")])
	check(ItemSounds.close_sound("zt-print") == ["base/sound/zt-item-close.ogg", 0.5], "a {filename, volume} table's close sound: %s" % [ItemSounds.close_sound("zt-print")])
	check(ItemSounds.open_sound("zt-suit") == ["base/sound/zt-suit-open.ogg", 0.8] and ItemSounds.close_sound("zt-suit") == ["base/sound/zt-suit-close.ogg", 0.8],
		"sounds.lua keys for the armour's window: %s %s" % [ItemSounds.open_sound("zt-suit"), ItemSounds.close_sound("zt-suit")])
	check(ItemSounds.open_sound("zt-crate").is_empty(), "an entity's window sound is not an item's: %s" % [ItemSounds.open_sound("zt-crate")])
	check(ItemSounds.pick_sound("zt-none") == [ItemSounds.GENERIC, 1.0] and ItemSounds.drop_sound("zt-none") == [ItemSounds.GENERIC, 1.0]
		and ItemSounds.open_sound("zt-none").is_empty(), "an unknown item: generic pick/drop, no window sound")
	ItemSounds.set_sound("open", "zt-print", ["base/sound/zt-given.ogg", 0.3])
	check(ItemSounds.open_sound("zt-print") == ["base/sound/zt-given.ogg", 0.3], "set_sound over the scan's")
	ItemSounds.set_sound("open", "zt-print", [])
	check(ItemSounds.open_sound("zt-print") == ["base/sound/zt-item-open.ogg", 1.0], "set_sound with [] gives the scan's back")
	print("ITEM SOUNDS FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
