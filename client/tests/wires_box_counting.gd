extends "res://scripts/world/wires.gd"
## wires.gd that counts the records it looks at for a connector box (wires_box_test.gd).

var asked := 0


func _has_box(rec: WorldMirror.Rec) -> bool:
	asked += 1
	return super(rec)
