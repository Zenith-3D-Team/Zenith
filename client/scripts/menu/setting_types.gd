extends RefCounted
## A saved value as the type Zenith writes it. A settings file edited by hand, or written by another tool, can hold a quoted
## boolean or number, or something else altogether, and bool() of a text or a list stops the function that asks for it.


## `value` as `like`'s type: a quoted true, false or number is what it says, a number where a text belongs its text. null for
## what can't be read so. A whole number and a fraction stand for each other, as ever.
static func as_like(value: Variant, like: Variant) -> Variant:
	if like is bool:
		return _flag(value)
	if like is int or like is float:
		var n: Variant = value
		if value is String:
			var text := (value as String).strip_edges()
			if not text.is_valid_float():
				return null
			n = text.to_int() if text.is_valid_int() else text.to_float()
		return n if n is int or (n is float and is_finite(n)) else null
	if like is String:
		return value if value is String else str(value) if value is int or value is float or value is StringName else null
	return value if typeof(value) == typeof(like) else null


static func _flag(value: Variant) -> Variant:
	if value is bool:
		return value
	if value is int or value is float:
		return bool(value)
	if value is String:
		match (value as String).strip_edges().to_lower():
			"true", "yes", "on", "1":
				return true
			"false", "no", "off", "0":
				return false
	return null
