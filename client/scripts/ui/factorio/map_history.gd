extends RefCounted
## M6: the remote view's browse history, which its title bar's back and forward arrows (and Factorio's back /
## forward controls, Alt+Left / Alt+Right) step through: the places the map jumped to (Factorio 2.0's browse
## history, FFF-397; 2.0.66 "remembered zoom levels when going back and forth in the browse history"). An entry
## is a surface, the map's middle and its zoom. A jump (another surface, a search result, an alert, the map
## opened) adds one after the entry shown, dropping any ahead of it; moving the map by hand changes the entry
## shown, so going back returns to where the view was left.

## The most entries kept (the oldest go first).
const MAX := 50

## [{"si": surface (0 the character's), "at": the middle (tiles), "zoom"}], oldest first.
var entries: Array = []
## The entry shown (-1 none).
var at := -1


## A jump to `place`: after the entry shown, the ones ahead of it dropped. The same place twice is one entry.
func push(place: Dictionary) -> void:
	if at >= 0 and same(entries[at], place):
		entries[at] = place
		return
	entries.resize(at + 1)
	entries.append(place)
	while entries.size() > MAX:
		entries.pop_front()
	at = entries.size() - 1


## The view moved (or is about to jump): the entry shown is where it is now.
func update(place: Dictionary) -> void:
	if at >= 0:
		entries[at] = place


func can(by: int) -> bool:
	return at + by >= 0 and at + by < entries.size() and by != 0


## The entry `by` steps back (-1) or forward (1), shown from now; {} when there is none.
func step(by: int) -> Dictionary:
	if not can(by):
		return {}
	at += by
	return entries[at]


static func same(a: Dictionary, b: Dictionary) -> bool:
	return int(a.get("si", 0)) == int(b.get("si", 0)) and (a.get("at", Vector2.ZERO) as Vector2).distance_to(b.get("at", Vector2.ZERO)) < 1.0
