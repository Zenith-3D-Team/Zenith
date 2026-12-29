extends SceneTree
## A copy on its way to the clipboard (clip_inbox.gd): a big one's parts count together only, an older copy's never
## for it, one that stays away is asked for again and in the end given up on with a word.

const ClipInbox := preload("res://scripts/ui/factorio/clip_inbox.gd")

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _rows(from: int, n: int) -> Array:
	var out: Array = []
	for i in n:
		out.append([5.0, float((from + i) * 256), -512.0, 4.0])
	return out


func _initialize() -> void:
	# In parts: nothing until the last, then all in order.
	var c := ClipInbox.new()
	var q: int = c.copy(100)
	check(q > 0 and c.waiting and c.text(100) == "" and c.text(120) != "", "a copy is waited for, and said to be after a moment")
	check(c.take({"t": "clip", "q": q, "part": 1, "parts": 3, "l": _rows(0, 2)}, 105) == null
		and c.take({"t": "clip", "q": q, "part": 2, "parts": 3, "l": _rows(2, 2)}, 106) == null and c.waiting, "two parts of three: not yet")
	check(c.text(106).contains("2 of 3"), "the player sees how far it is: %s" % c.text(106))
	var l: Variant = c.take({"t": "clip", "q": q, "part": 3, "parts": 3, "l": _rows(4, 1)}, 107)
	check(l is Array and (l as Array).size() == 5 and (l as Array)[4] == {"p": 5, "at": Vector2(4, -2), "d": 4}, "the third: the whole copy, in order: %s" % [l])
	check(not c.waiting and c.text(200) == "" and c.said() == "" and c.step(1000).is_empty(), "and nothing more is waited for")

	# Two copies one after the other: what is left of the first is not the second.
	var a: int = c.copy(1000)
	c.take({"t": "clip", "q": a, "part": 1, "parts": 2, "l": _rows(0, 2)}, 1001)
	var b: int = c.copy(1002)
	check(a != b and c.take({"t": "clip", "q": a, "part": 2, "parts": 2, "l": _rows(2, 2)}, 1003) == null
		and c.take({"t": "clip", "q": a, "l": _rows(0, 1)}, 1003) == null and c.waiting, "an older copy still coming in is not taken for the new one")
	c.take({"t": "clip", "q": b, "part": 1, "parts": 2, "l": _rows(10, 1)}, 1004)
	l = c.take({"t": "clip", "q": b, "part": 2, "parts": 2, "l": _rows(11, 1)}, 1004)
	check(l is Array and (l as Array).size() == 2 and (l as Array)[0]["at"] == Vector2(10, -2), "the new one is")

	# It stays away: asked for again; what comes then is it.
	q = c.copy(2000)
	check(c.step(2100).is_empty() and c.step(2180) == {"t": "clip_get", "q": q} and c.step(2181).is_empty(), "nothing for three seconds: asked for once more")
	l = c.take({"t": "clip", "q": q, "g": q, "l": _rows(0, 1)}, 2200)
	check(l is Array and (l as Array).size() == 1 and c.said() == "", "the answer is the copy")
	check(c.take({"t": "clip", "q": q, "g": q, "part": 1, "parts": 2, "l": _rows(0, 1)}, 2201) == null and not c.waiting, "a second answer changes nothing")
	# The game never got the copy: it says which one it has.
	q = c.copy(3000)
	c.step(3180)
	l = c.take({"t": "clip", "q": q - 1, "g": q, "l": _rows(0, 1)}, 3190)
	check(l is Array and not c.waiting and c.said() == ClipInbox.NOT_COPIED and c.said() == "", "a copy the game never made: said once, the one before stays")
	# Nobody answers: given up with a word, and asked for anew by the player.
	q = c.copy(4000)
	var asked := 0
	for t in range(4000, 5000):
		if not c.step(t).is_empty():
			asked += 1
	check(asked == ClipInbox.TRIES and not c.waiting and c.lost and c.said() == ClipInbox.LOST, "after %d times it is given up" % asked)
	check(c.ask_again(5000) == {"t": "clip_get"} and c.waiting and not c.lost, "Paste asks for it again")
	l = c.take({"t": "clip", "q": q, "l": _rows(0, 3)}, 5003)
	check(l is Array and (l as Array).size() == 3 and c.said() == "", "whichever copy the game has then is taken")
	# The game stands still (paused, an autosave): no time passes. An earlier save: it starts over.
	c.copy(6000)
	check(c.step(6000).is_empty() and c.step(6000).is_empty() and c.step(50).is_empty() and not c.step(230).is_empty(), "only the game's time counts")

	# A step through the history: clicks wait, the clipboard stays, a big one's first part starts the wait.
	c = ClipInbox.new()
	check(c.take({"t": "clip", "l": _rows(0, 1)}, 1) is Array, "an older bridge's copy (no number) is taken")
	q = c.cycle(10)
	check(c.stepping and not c.waiting, "a step is asked for: the clipboard stays")
	check(c.take({"t": "clip", "q": q, "part": 1, "parts": 2, "l": _rows(0, 1)}, 11) == null and c.waiting, "a big one is coming")
	check(c.take({"t": "clip", "q": q, "part": 2, "parts": 2, "l": _rows(1, 1)}, 12) is Array and not c.stepping and not c.waiting and c.drawn == q, "and is in")
	# Two steps, the second one lost: the first one's copy isn't taken for the end of it; asked, the game says that it
	# has that one, and it is what is drawn.
	a = c.cycle(1000)
	b = c.cycle(1001)
	check(c.take({"t": "clip", "q": a, "l": _rows(0, 1)}, 1003) == null and c.stepping and c.drawn == q, "a step before the last one's copy: clicks still wait")
	check(c.step(1040).is_empty() and c.step(1061) == {"t": "clip_get", "q": b}, "no answer to the last step: the game is asked which copy it has")
	l = c.take({"t": "clip", "q": a, "g": b, "l": _rows(0, 1)}, 1064)
	check(l is Array and c.drawn == a and not c.stepping and c.said() == "", "that one is drawn, without a word")
	# The step comes after all, after the question: its copy is the clipboard then.
	check(c.take({"t": "clip", "q": b, "l": _rows(0, 2)}, 1066) is Array and c.drawn == b, "a step that comes late still counts")
	# The answer comes late (a slow server, an autosave: the tick stands still): no clock lets the clicks through.
	a = c.cycle(1100)
	OS.delay_msec(1100)
	check(c.step(1100).is_empty() and c.step(1101).is_empty() and c.stepping, "more than a second without a tick: still waited for")
	check(c.take({"t": "clip", "q": a, "l": _rows(0, 1)}, 1102) is Array and not c.stepping and c.drawn == a, "and taken")
	# The two steps got to the game in the other order: the copy of the first comes last, and is the clipboard.
	a = c.cycle(1200)
	b = c.cycle(1201)
	check(c.take({"t": "clip", "q": b, "l": _rows(0, 1)}, 1203) is Array and not c.stepping, "the last step is answered")
	check(c.take({"t": "clip", "q": a, "l": _rows(0, 2)}, 1203) == null and c.stepping and c.step(1203) == {"t": "clip_get", "q": b},
		"another copy after it: asked at once which one it is")
	l = c.take({"t": "clip", "q": a, "g": b, "l": _rows(0, 2)}, 1205)
	check(l is Array and (l as Array).size() == 2 and c.drawn == a, "the game's is drawn")
	# A paste of another copy than the game's is answered with the game's, though nothing was waited for.
	l = c.take({"t": "clip", "q": b, "g": a, "l": _rows(0, 1)}, 1210)
	check(l is Array and c.drawn == b and not c.stepping, "a refused paste: the game's copy comes in")
	# A bridge without a history answers nothing: the clicks are let through in the end, without a word.
	c.cycle(1300)
	asked = 0
	for t in range(1300, 1300 + ClipInbox.STEP_AGAIN_TICKS * (ClipInbox.TRIES + 1) + 1):
		if not c.step(t).is_empty():
			asked += 1
	check(asked == ClipInbox.TRIES and not c.stepping and not c.lost and c.said() == "", "a step nobody answers doesn't block pasting for good: %d" % asked)

	# A copy the game takes long to make: each time it is asked for it says so, and the client goes on waiting.
	q = c.copy(2000)
	asked = 0
	for t in range(2000, 2000 + ClipInbox.AGAIN_TICKS * (ClipInbox.TRIES + 3)):
		if not c.step(t).is_empty():
			asked += 1
			check(c.take({"t": "clip", "l": [], "w": 1, "q": q, "g": q}, t + 1) == null and c.waiting, "still being made: nothing to paste yet")
	l = c.take({"t": "clip", "q": q, "l": _rows(0, 2)}, 4000)
	check(asked > ClipInbox.TRIES and not c.lost and c.said() == "" and l is Array and c.drawn == q, "a copy that takes long is waited for: asked %d times" % asked)

	# A new handshake: the bridge's clipboard, whatever its number; parts of before it don't count.
	q = c.copy(20)
	c.take({"t": "clip", "q": q, "part": 1, "parts": 2, "l": _rows(0, 1)}, 21)
	c.on_welcome()
	check(c.take({"t": "clip", "q": q, "part": 1, "parts": 2, "l": _rows(0, 1)}, 22) == null, "a handshake starts the parts over")
	l = c.take({"t": "clip", "q": q, "part": 2, "parts": 2, "l": _rows(1, 1)}, 22)
	check(l is Array and (l as Array).size() == 2, "and they make the copy")
	# Another save's big copy after one of ours was in: nobody asked for a copy, so none failed.
	q = c.copy(30)
	c.take({"t": "clip", "q": q, "l": _rows(0, 1)}, 31)
	c.on_welcome()
	c.take({"t": "clip", "q": 3, "part": 1, "parts": 2, "l": _rows(0, 1)}, 40)
	l = c.take({"t": "clip", "q": 3, "part": 2, "parts": 2, "l": _rows(1, 1)}, 41)
	check(l is Array and (l as Array).size() == 2 and c.said() == "" and c.drawn == 3, "another save's big copy is taken without a word")
	c.on_welcome()
	l = c.take({"t": "clip", "l": []}, 50)
	check(l is Array and (l as Array).is_empty() and c.drawn == 0, "a save without one empties the clipboard")

	print("clip_inbox_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)
