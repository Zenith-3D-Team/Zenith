extends SceneTree
## tips_window.gd's unlocked tips: a research trigger not done hides the tip and its dependants.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/tips_locked_test.gd

const SOURCE := """
data:extend({
  {
    type = "tips-and-tricks-item",
    name = "rails",
    category = "trains",
    trigger =
    {
      type = "research",
      technology = "railway"
    }
  },
  {
    type = "tips-and-tricks-item",
    name = "rail-planner",
    category = "trains",
    dependencies = {"rails"}
  },
  {
    type = "tips-and-tricks-item",
    name = "start",
    category = "trains",
    starting_status = "unlocked",
    trigger =
    {
      type = "research",
      technology = "railway"
    }
  }
})
"""


func _initialize() -> void:
	var Tips = load("res://scripts/ui/factorio/tips_window.gd")
	var items: Array = []
	Tips.parse_into(SOURCE, {}, items)
	var locked: Dictionary = Tips.locked(items, {"railway": {"state": 1}})
	var open: Dictionary = Tips.locked(items, {"railway": {"state": 2}})
	var ok: bool = items.size() == 3 and locked.has("rails") and locked.has("rail-planner") and not locked.has("start") \
		and open.is_empty() and Tips.locked(items, {}).is_empty()
	print(("PASS" if ok else "FAIL") + ": locked tips %s, researched %s" % [locked.keys(), open.keys()])
	quit(0 if ok else 1)
