extends RefCounted
## The views a window has shown, for its title bar's back and forward buttons (trains_window.gd).

const KEEP := 50

var _views: Array = []
var _at := -1


## The view shown now; one like the current isn't added again. A new one after going back drops what
## was ahead.
func push(view: Array) -> void:
	if _at >= 0 and _views[_at] == view:
		return
	_views.resize(_at + 1)
	_views.append(view)
	if _views.size() > KEEP:
		_views.pop_front()
	_at = _views.size() - 1


func can_back() -> bool:
	return _at > 0


func can_forward() -> bool:
	return _at < _views.size() - 1


## The view `step` places away (-1 back, 1 forward), made the current one; [] if there is none.
func go(step: int) -> Array:
	var to := _at + step
	if to < 0 or to >= _views.size():
		return []
	_at = to
	return _views[_at]
