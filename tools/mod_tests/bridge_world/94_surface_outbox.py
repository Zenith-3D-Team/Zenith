# Bridge test slice 94_surface_outbox.py
# What waits in the bulk outbox as the client goes to another surface. `surface` goes out before it (the priority lane), so
# what waits of the surface left behind must be dropped (session.lua BULK_KINDS): stumps of Nauvis lay on Vulcanus.
import re as so_re

so_scripts = {p.name: so_re.sub(r"--[^\n]*", "", p.read_text(encoding="utf-8")) for p in sorted((MOD / "scripts").glob("*.lua"))}
# The kinds sent from a variable: (file, what stands in the call) -> kinds. A new such call must be entered here, with its kind
# in BULK_KINDS.
SO_KNOWN = {
    ("crafting.lua", "msg"): ["rdet"], ("drawings.lua", "msg"): ["rdr"], ("logistics.lua", "msg"): ["clog"], ("mod_owners.lua", "msg"): ["phist"],
    ("pedia.lua", "msg"): ["pidx"], ("planets.lua", "M.planet_message"): ["planet"], ("planners.lua", "msg"): ["bp"],
    ("research.lua", "open"): ["rdone"], ("session.lua", "msg"): ["steps"], ("session.lua", "gfx.welcome_fields"): ["welcome"],
    ("session.lua", "t = kind"): so_re.findall(r'send_records\("(\w+)"', so_scripts["session.lua"]),
    ("smoke_data.lua", "msg"): ["smk"], ("ui_actions.lua", "msg"): ["eprops"],
    ("transport.lua", "msg"): ["st"], ("transport.lua", "kind"): [],  # (send_states, and the lanes' own fallbacks)
}
so_found, so_unknown = set(), []
for so_file, so_text in so_scripts.items():
    for so_m in so_re.finditer(r"(function )?\b(?:transport|M)\.send_reliable(_text|_frame)?\(\s*", so_text):
        if so_m[1] or (so_m[0].startswith("M.") and so_file != "transport.lua"):
            continue
        so_args = so_text[so_m.end():so_m.end() + 200]
        so_kind = so_re.match({"_text": r'"(\w+)"', "_frame": r'[\w.]+,\s*"(\w+)"', None: r'\{\s*t = "(\w+)"'}[so_m[2]], so_args)
        if so_kind:
            so_found.add(so_kind[1])
            continue
        so_key = "t = kind" if so_args.startswith("{ t = kind") else so_re.match(r"[\w.]*", so_args)[0]
        if (so_file, so_key) in SO_KNOWN:
            so_found |= set(SO_KNOWN[(so_file, so_key)])
        else:
            so_unknown.append(f"{so_file}: {so_args[:60]!r}")
    if so_file != "transport.lua":
        so_lists = r'transport\.send_list\(transport\.send_reliable,\s*\{ t = "(\w+)"'  # (long lists, in parts)
        so_found |= set(so_re.findall(so_lists, so_text))
        so_text = so_re.sub(so_lists, "", so_text)
        for so_m in so_re.finditer(r"send_reliable(_text|_frame)?\b(?!\s*\()", so_text):
            so_unknown.append(f"{so_file}: used without a call: {so_text[so_m.start():so_m.start() + 60]!r}")
fresh_world()
so_kinds = {str(k): bool(v) for k, v in g.package.loaded["scripts.session"].BULK_KINDS.items()}
check(not so_unknown, f"every message sent through the bulk outbox has a kind this slice can read: {so_unknown}")
check(len(so_found) >= 30 and so_found <= set(so_kinds), f"and every kind is in session.lua's BULK_KINDS: missing {sorted(so_found - set(so_kinds))}")
check(set(so_kinds) <= so_found, f"which holds none that isn't sent any more: {sorted(set(so_kinds) - so_found)}")
check({k for k, v in so_kinds.items() if v} >= {"chunk", "ents", "dec", "kept", "crp", "tv"}, "those of a chunk are dropped with their surface")

for so_w in (0, 1):
    send({"t": "hello", "v": 1, "sid": "so", "w": so_w, "cx": 1, "tv": 1})
    tick(6)
send({"t": "focus", "x": fixed(16), "y": fixed(16), "r": 32})
send({"t": "sub", "c": [[0, 0]]})
tick(40)
F.make_surface(50, "so-other")


def so_sent():
    """[(kind, a message of this slice's own), ...] in the order they went."""
    return [(m["t"], "so" in m) for item in F.take_sent().values() for m in protocol.split_datagram(sent_data(item))]


def so_view(si):
    lua.execute("storage.f3d.view_si, storage.f3d.view_from, storage.f3d.view_at = "
                + ("nil, nil, nil" if si is None else f"{si}, 1, {{ x = 0, y = 0 }}"))


def so_queue():
    """One message of every kind, as if they had waited behind chunks: a `tv` and a `crp` as the modules send them, too."""
    lua.execute("""
local transport, session = package.loaded["scripts.transport"], package.loaded["scripts.session"]
local kinds = {}
for kind in pairs(session.BULK_KINDS) do kinds[#kinds + 1] = kind end
table.sort(kinds)
for _, kind in ipairs(kinds) do
  if kind ~= "welcome" and kind ~= "ready" then
    if kind == "crp" then
      transport.send_reliable_text("crp", ',"cx":0,"cy":0,"so":1,"l":[]')
    else
      transport.send_reliable({ t = kind, so = 1, cx = 0, cy = 0 }, kind == "tv" and "0,0" or nil)
    end
  end
end
-- (A change that waits for the old chunk's snapshot goes with it.)
transport.send_reliable_priority({ t = "del", so = 1 }, 0, 0)""")


so_sent()
so_queue()
so_view(50)
tick(20)
so_got = so_sent()
so_after = [k for k, mine in so_got[[k for k, _ in so_got].index("surface"):] if mine] if ("surface", False) in so_got else None
so_stay = sorted(k for k, v in so_kinds.items() if not v and k not in ("welcome", "ready"))
check(so_after is not None and sorted(so_after) == so_stay,
      f"another surface: after `surface` only what holds on any: too many {sorted(set(so_after or []) - set(so_stay))}, missing {sorted(set(so_stay) - set(so_after or []))}")
check(not any(k in so_kinds and so_kinds[k] and mine for k, mine in so_got), "and nothing of the old one before it either")
check(not lua.eval("next(storage.f3d.outbox_chunks) or next(storage.f3d.outbox_chunk_wait)"), "no chunk is left counted as waiting")
# Those of the surface looked at now stay.
lua.execute("""package.loaded["scripts.transport"].send_reliable_text("crp", ',"cx":0,"cy":0,"so":1,"l":[]')""")
tick(3)
check(("crp", True) in so_sent(), "a chunk's remains of the surface looked at are sent")
so_view(None)
tick(3)
F.take_sent()
