extends RefCounted
## What is said at a relay's door (server/relay.py; docs/PROTOCOL.md "Over the network"), for the game's link (bridge.gd)
## and RCON (menu/rcon.gd): what this is, and that it knows the relay's password, which is never sent: each side sends
## random bytes and answers the other's with an HMAC-SHA256 of both. That protects the password, not what comes after.

const GAME := "ZRL1"
const RCON := "ZRC1"
const WITH_PASSWORD := {GAME: "ZRL2", RCON: "ZRC2"}
const CHALLENGE := "ZRL?"
const REFUSED := "ZRL!"
const NONCE := 32
const WHY_MAX := 2048  # bytes of a refusal's text
## How the refusals begin that ask for the password, or for another one.
const ASKS := ["needs a password", "didn't take the password"]
const OLD_RELAY := "it closed the connection without a word: it is no Zenith relay, one too old to know passwords, or its --allow doesn't name this computer"

var _kind := GAME
var _password := ""
var _mine := PackedByteArray()
var _theirs := PackedByteArray()


func _init(kind := GAME, password := "") -> void:
	_kind = kind
	_password = password


## Whether a refusal asks for the password.
static func asks_password(why: String) -> bool:
	for a: String in ASKS:
		if why.trim_prefix("refused: ").begins_with(a):
			return true
	return false


## Whether a refusal says that the relay has no password (any more).
static func has_none(why: String) -> bool:
	return why.trim_prefix("refused: ").begins_with("has no password")


## What to send first. Nothing else may follow before read() says "in" or "prove".
func first() -> PackedByteArray:
	if _password == "":
		return _kind.to_ascii_buffer()
	_mine = Crypto.new().generate_random_bytes(NONCE)
	return str(WITH_PASSWORD[_kind]).to_ascii_buffer() + _mine


## What the relay's answer says so far: [what, how many bytes of `buf` it took, a text or bytes]. "wait" for more; "prove":
## send those bytes; "in"; "refused" with the reason; "not" a relay.
func read(buf: PackedByteArray) -> Array:
	if buf.size() < 4:
		return ["wait", 0]
	var said := buf.slice(0, 4).get_string_from_ascii()
	if said == REFUSED:
		if buf.size() < 8:
			return ["wait", 0]
		var size := (buf[4] << 24) | (buf[5] << 16) | (buf[6] << 8) | buf[7]
		if size > WHY_MAX:
			return ["not", 0]
		return ["wait", 0] if buf.size() < 8 + size else ["refused", 8 + size, buf.slice(8, 8 + size).get_string_from_utf8()]
	if _password == "":
		return ["in", 4] if said == _kind else ["not", 0]
	if said != (CHALLENGE if _theirs.is_empty() else _kind):
		return ["not", 0]
	if buf.size() < 4 + NONCE:
		return ["wait", 0]
	var bytes := buf.slice(4, 4 + NONCE)
	if _theirs.is_empty():
		_theirs = bytes
		return ["prove", 4 + NONCE, _proof("zenith")]
	return ["in", 4 + NONCE] if Crypto.new().constant_time_compare(_proof("relay"), bytes) \
		else ["refused", 0, "it couldn't show that it knows the password itself: this isn't your relay"]


func _proof(who: String) -> PackedByteArray:
	return Crypto.new().hmac_digest(HashingContext.HASH_SHA256, _password.to_utf8_buffer(),
		("zenith relay %s %s" % [who, WITH_PASSWORD[_kind]]).to_ascii_buffer() + _mine + _theirs)
