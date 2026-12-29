extends RefCounted
## Which addresses Zenith connects to, for the game and the launcher: launcher/app/scripts/core/net_address.gd is this file
## byte for byte (tests/net_address_test.gd in both projects). The link to another PC (server/relay.py) isn't encrypted, so
## a public address is asked about every time (WARNING), and what was checked is an address, never a name: a name is looked
## up first and the result is what gets connected to.

const DEFAULT_PORT := 34200
const LOOK_MSEC := 10000

const WARNING_TITLE := "This address is on the internet"
const WARNING := "%s is outside your home network. Zenith's connection to it isn't encrypted. Others on the way can read it and change it: what you do, the map, the chat.\n\n" \
	+ "Zenith isn't made for playing over the internet this way."
const INSTEAD := "Do this instead:\n" \
	+ "- One of you hosts the world, the others join from Factorio itself: Multiplayer, Connect to address.\n" \
	+ "- Or use a VPN such as Tailscale and write the address it gives the other computer."
const UNDERSTOOD := "I understand, and want to connect anyway"
const WORKS := "Works on this computer, in your home network and over a VPN such as Tailscale. Not over the internet: the connection isn't encrypted."
const NOT_AN_ADDRESS := "That isn't an address. Write it like 192.168.1.20:34200."
const REFUSED := "%s is on the internet, and this connection isn't encrypted. Use Multiplayer, Connect to address: it asks you first"

## First address, bits of it that count. Whatever is in none of them is public, what embeds an IPv4 address (NAT64, 6to4) too.
const THIS_PC := [["127.0.0.0", 8], ["::1", 128]]
## 100.64.0.0/10: what Tailscale and other VPNs give.
const PRIVATE := [["10.0.0.0", 8], ["172.16.0.0", 12], ["192.168.0.0", 16], ["169.254.0.0", 16], ["100.64.0.0", 10],
	["fc00::", 7], ["fe80::", 10]]


## "host", "host:port", a port alone (this computer), "[IPv6]:port" or an IPv6 address alone -> [host, port], the host written
## one way; [] when it isn't an address. Strict: what other programs read as an address in some odd way (one number, hex,
## leading zeros, "user@host") isn't one here.
static func parse(text: String) -> Array:
	text = text.strip_edges()
	var host := text
	var port := str(DEFAULT_PORT)
	if text.begins_with("["):
		var end := text.find("]")
		var after := text.substr(end + 1)
		host = text.substr(1, end - 1)
		if end < 0 or not host.contains(":") or (after != "" and not after.begins_with(":")):
			return []
		if after != "":
			port = after.substr(1)
	elif text.count(":") == 1:
		host = text.get_slice(":", 0)
		port = text.get_slice(":", 1)
	elif _digits(text) and text.length() <= 5:
		host = "127.0.0.1"
		port = text
	if not _digits(port) or port.length() > 5 or int(port) < 1 or int(port) > 65535:
		return []
	host = _host(host)
	return [host, int(port)] if host != "" else []


## [host, port] as one text, an IPv6 address in brackets.
static func text_of(host: String, port: int) -> String:
	return ("[%s]:%d" if host.contains(":") else "%s:%d") % [host, port]


## Where the address `ip` is: "pc" (this computer), "private" (a home network, a VPN), "public"; "" when it is a name, or no
## address to connect to.
static func kind(ip: String) -> String:
	var bytes := _bytes(ip)
	if bytes.is_empty():
		return ""
	if _in(bytes, THIS_PC):
		return "pc"
	if _in(bytes, PRIVATE):
		return "private"
	if bytes.size() == 4 and (bytes[0] == 0 or bytes[0] >= 224):
		return ""
	if bytes.size() == 16 and (bytes[0] == 255 or bytes.count(0) == 16):
		return ""
	return "public"


## Of the addresses a name has, the one to connect to: a private one first (IPv4 before IPv6, a link-local one last, which
## needs its network's name too), else a public one; "" when none is any good.
static func pick(ips: Array) -> String:
	var best := ""
	var best_rank := 99
	for each: Variant in ips:
		var ip := _host(str(each))
		var at := kind(ip)
		if at == "":
			continue
		var rank := 10 if at == "public" else 5 if ip.begins_with("fe80") else 0
		if ip.contains(":"):
			rank += 1
		if rank < best_rank:
			best = ip
			best_rank = rank
	return best


## The address of `host`, "" when it has none. Waits for the name's answer: for a thread, not the main one.
static func look_up(host: String) -> String:
	host = _host(host)
	if host == "" or kind(host) != "":
		return host
	return "" if _bytes(host).size() > 0 else pick(Array(IP.resolve_hostname_addresses(host, IP.TYPE_ANY)))


## The same without holding the main thread up, to be awaited; an address itself comes back at once.
static func look_up_waiting(tree: SceneTree, host: String) -> String:
	host = _host(host)
	if host == "" or kind(host) != "":
		return host
	if _bytes(host).size() > 0:
		return ""
	var id := IP.resolve_hostname_queue_item(host, IP.TYPE_ANY)
	if id == IP.RESOLVER_INVALID_ID:
		return ""
	var until := Time.get_ticks_msec() + LOOK_MSEC
	while IP.get_resolve_item_status(id) == IP.RESOLVER_STATUS_WAITING and Time.get_ticks_msec() < until:
		await tree.process_frame
	var found: Array = IP.get_resolve_item_addresses(id) if IP.get_resolve_item_status(id) == IP.RESOLVER_STATUS_DONE else []
	IP.erase_resolve_item(id)
	return pick(found)


# --- the parts ------------------------------------------------------------------------------------------------------

static func _digits(text: String) -> bool:
	for c in text:
		if c < "0" or c > "9":
			return false
	return text != ""


## An address or name written one way (an IPv4 one inside IPv6 as IPv4, "localhost" as 127.0.0.1); "" when it is neither.
static func _host(text: String) -> String:
	text = text.to_lower()
	if text == "localhost":
		return "127.0.0.1"
	var bytes := _bytes(text)
	if bytes.size() == 4:
		return "%d.%d.%d.%d" % [bytes[0], bytes[1], bytes[2], bytes[3]]
	if bytes.size() == 16:
		return text
	if text.length() > 253:
		return ""
	var labels := text.split(".")
	for label in labels:
		if label == "" or label.length() > 63:
			return ""
		for c in label:
			if not ((c >= "a" and c <= "z") or (c >= "0" and c <= "9") or c == "-" or c == "_"):
				return ""
	# (No name ends in a number: what does is an address in some odd form, or none.)
	var last := labels[labels.size() - 1]
	return "" if _digits(last) or last.begins_with("0x") else text


## An address' 4 or 16 bytes, none when the text isn't one.
static func _bytes(text: String) -> PackedByteArray:
	if not text.contains(":"):
		return _bytes4(text)
	var halves := text.split("::")
	if halves.size() > 2:
		return PackedByteArray()
	var parts: Array[PackedByteArray] = []
	for h in halves.size():
		var out := PackedByteArray()
		var groups := halves[h].split(":") if halves[h] != "" else PackedStringArray()
		for i in groups.size():
			if groups[i].contains(".") and h == halves.size() - 1 and i == groups.size() - 1:
				var four := _bytes4(groups[i])
				if four.is_empty():
					return PackedByteArray()
				out.append_array(four)
			elif groups[i].length() in [1, 2, 3, 4] and groups[i].is_valid_hex_number() and not groups[i].begins_with("-") and not groups[i].begins_with("+"):
				var n := groups[i].hex_to_int()
				out.append(n >> 8)
				out.append(n & 255)
			else:
				return PackedByteArray()
		parts.append(out)
	var all := parts[0]
	if halves.size() == 2:
		var gap := 16 - parts[0].size() - parts[1].size()
		if gap < 2:
			return PackedByteArray()
		var zeros := PackedByteArray()
		zeros.resize(gap)
		all = parts[0] + zeros + parts[1]
	if all.size() != 16:
		return PackedByteArray()
	# ::ffff:a.b.c.d is that IPv4 address.
	return all.slice(12) if all.slice(0, 12).hex_encode() == "00000000000000000000ffff" else all


static func _bytes4(text: String) -> PackedByteArray:
	var out := PackedByteArray()
	var parts := text.split(".")
	if parts.size() != 4:
		return out
	for p in parts:
		if not _digits(p) or p.length() > 3 or int(p) > 255 or (p.length() > 1 and p[0] == "0"):
			return PackedByteArray()
		out.append(int(p))
	return out


static func _in(bytes: PackedByteArray, ranges: Array) -> bool:
	for r: Array in ranges:
		var first := _bytes(str(r[0]))
		var bits := int(r[1])
		if first.size() != bytes.size():
			continue
		var same := true
		for i in bytes.size():
			var mask := (0xff00 >> clampi(bits - i * 8, 0, 8)) & 0xff
			same = same and (bytes[i] & mask) == (first[i] & mask)
		if same:
			return true
	return false
