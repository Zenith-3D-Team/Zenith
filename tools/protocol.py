"""Checks server-to-client messages against docs/PROTOCOL.md.

Used by the tests for both the real bridge mod (tools/mod_tests) and the mock server, so the
two can't drift apart. `problems(msg)` returns a list of strings; empty means valid.
"""

RELIABLE = {"rmap", "cmdr", "welcome", "protos", "tprotos", "iprotos", "fprotos", "ready", "chunk", "ents", "add", "upd", "del", "aiu", "tiles", "st", "inv", "recipes",
            "guns", "slots", "qb", "rdet", "craftable", "techs", "rdone", "clog", "lgd", "surface", "eprops", "surfs", "planet",
            "bp", "bp_ok", "bp_up", "bpl", "hist", "quals", "iuse", "pidx", "dprotos", "dec", "ccol", "kept", "ac", "am", "steps", "cue",
            "phist", "plock", "clip", "smk", "names", "crp", "spks", "tv", "mst", "sigx"}
CRP_WIDTH = 6
HSW_WIDTH = 11
EF_WIDTH = 4
IMMEDIATE = {"gl", "btrace", "me", "mv", "bi", "ih", "ie", "gi", "sky", "msg", "gui", "hp", "tf", "ts", "afx", "atk", "died", "cq", "rs", "fl", "pw", "ht", "chart", "tags", "tr", "ln", "rc", "rb", "plat",
             "ai", "chat", "stats", "trl", "tra", "tsl", "tpath", "seg", "lt", "legs", "cp", "pg", "sp", "fz", "rk", "pst", "bf",
             "eq", "cinfo", "dead", "pl", "plp", "ach", "bq", "smap", "al", "pedia", "lnets", "lnet", "lnet_locs", "bonus", "perms", "spd", "unghost", "pick", "hinfo", "terr", "mtr", "mrp", "lpad", "cov", "bfar", "raise", "pj", "gf", "shot", "en", "acol", "ptd", "pej", "wb", "gfx", "mgui", "bs", "dg", "pol",
             "mnd", "pku", "rpatch", "ext", "pols", "lodm", "lodr", "lod", "ui_sfx", "rblk",
             "alov", "msearch", "pinp", "vsnd", "esnd", "hsw", "rd", "ef", "pb",
             "vc", "sk", "wfacts"}
CLIENT = {
    "alov", "alt", "altc", "bfar", "bfr", "blueprint", "bonuses", "bp_del", "bp_get", "bp_lib", "bp_page", "bp_rec", "bp_set",
    "bre", "gre", "budget", "build", "bye", "cancel_craft", "chat", "close", "cmd", "copy", "couple", "craft", "decon", "drive",
    "drop", "enter", "eq_move", "eq_put", "eq_take", "eq_toggle", "ext", "fast", "flip", "flush", "focus", "gfx",
    "gun", "hello", "hinfo", "inv_filter", "land", "lg_info", "lnet", "lnet_find", "lnets", "lod_sub", "lpad", "map", "mine", "mine_stop",
    "modreq", "move", "mpress", "mrp", "mset", "mtr", "nack", "open", "paste", "paste_settings", "pedia", "pedia_index", "pedia_locked",
    "perms", "photo", "pickup", "pickup_stop", "pin_q", "plat_board", "plat_del", "plat_name", "plat_new", "plat_pause",
    "put", "qb_page", "qb_sel", "qb_set", "rails", "rate", "rblk", "redo", "rename_interrupt", "repair", "research", "research_cancel",
    "pick", "respawn", "resync", "ride", "rotate", "rpatch", "set_artillery", "set_bar", "set_cb", "set_cc",
    "set_char_color", "set_char_requests", "set_chest_logistics", "set_collector", "set_color", "set_desc",
    "set_hub", "set_inserter", "set_interrupts", "set_lamp", "set_lnet_name", "set_pad", "set_panel", "set_pump", "set_recipe",
    "set_requests", "set_schedule", "set_section", "set_silo", "set_speaker", "set_splitter", "set_stop",
    "set_storage_filter", "set_switch", "set_targets", "set_train_group", "set_vehicle", "shoot", "sig_index", "silo_launch",
    "smap", "sort", "spider_go", "spider_q", "stations_list", "stats", "sub", "tag_add", "tag_del", "take", "throw", "tile",
    "tile_mine", "toggle_entity", "train_access", "train_add_stop", "train_go", "train_mode", "train_mode_id", "train_path", "train_station",
    "train_temp", "trains_list", "undo", "unghost",
    "ups", "upgrade", "view", "walk", "wfacts", "wire", "wire_clear", "xfer",
    "msearch", "tag_move",
    "filter_copy", "filter_paste",
    "mux",  # the relay's, not the player's (server/relay.py): its mux socket's port
}
# hello's fields that say yes with 1 (PROTOCOL.md "The fields of `hello`").
HELLO_FLAGS = ("w", "z", "dc", "b", "mg", "bl", "bg", "br", "bs", "ho", "rb", "rci", "dq", "lv", "fc", "lod", "sxp", "lg", "ss", "gs", "gr",
               "vl", "sp", "spm", "spl", "wlp", "hp", "sq", "cr", "ef", "gh", "pb", "cx", "sk", "spks", "tv", "smk", "ha", "clp", "calerts", "dr", "sf")
# The commands that plan: from the 2D map with the surface it shows (`si`), a drag's with its number (`st`), super-forced with `sf`.
PLAN_KINDS = ("build", "blueprint", "decon", "upgrade", "copy", "paste", "tile", "rails")
CLIENT |= {"clip_cycle"}  # QOL-GAPS B3: the clipboard history while pasting
CLIENT |= {"clip_get"}  # the clipboard once more, for a copy that hasn't arrived
CLIENT |= {"research_move"}
CLIENT |= {"set_loader", "set_editor_entity"}
RELIABLE |= {"won"}
RELIABLE |= {"mshort"}
IMMEDIATE |= {"mshst"}
IMMEDIATE |= {"goal"}
RELIABLE |= {"rdr"}  # mods' drawings in the world (drawings.lua)
# A drawing's numbers after [id, kind, flags, r, g, b, a, ttl], by kind (1 text, 2 line, 3 circle, 4 rectangle).
RDR_TAIL = {1: 8, 2: 10, 3: 5, 4: 7}


def paste_options(msg):
    """A `paste`'s build mode (`bm`: 0 normal, 1 forced, 2 super-forced; forced without it) and flip (`m`)."""
    bm = msg.get("bm", 1)
    return bm if bm in (0, 2) else 1, msg.get("m") == 1


NACK_RING_SIZE = 256
NACK_MAX_R = 64
CHARACTER_ROLES = {"main", "guns", "ammo", "armor", "trash"}
DICTIONARY_WIDTH = {"protos": 12, "tprotos": 5, "iprotos": 2, "fprotos": 5, "dprotos": 2}
GUI_KINDS = {"container", "crafter", "furnace", "lab", "combinator", "train", "stop", "roboport", "other",
             "inserter", "splitter", "switch", "turret", "vehicle", "pole", "silo", "panel", "hub", "pad", "collector", "loader"}
GUI_ROLES = {"chest", "input", "output", "fuel", "burnt", "modules", "cargo", "ammo", "trash", "robots", "repair",
             "trunk", "turret_ammo", "car_ammo", "rocket"}
LOGISTIC_MODES = {"requester", "active-provider", "passive-provider", "buffer", "storage", "none", "roboport"}
PRIORITIES = {"left", "none", "right"}
LOADER_MODES = ("none", "whitelist", "blacklist")
INFINITY_MODES = ("at-least", "at-most", "exactly")
PLANNER_ITEMS = {"", "blueprint", "blueprint-book", "deconstruction-planner", "upgrade-planner"}
RECORD_TYPES = {"blueprint", "blueprint-book", "deconstruction-planner", "upgrade-planner"}
STATS_KINDS = {"item", "fluid", "kill", "electric", "build", "pollution"}
ALERT_KINDS = {"destroyed", "attack", "fire", "no_ammo", "no_material", "no_robots", "no_repair", "train_fuel", "train_dest_full", "train_path",
               "platform_path", "platform_storage", "collector", "launch", "pipeline", "unplugged", "no_fuel", "output_full",
               "depleted", "no_storage", "no_roboport_storage", "no_network", "custom", "expansion",
               "unclaimed", "platform_tiles", "fluid_mixing"}
QUALITY_COMPARATORS = {"=", "≠", "!=", "<", "≤", "<=", ">", "≥", ">="}
SIGNAL_TYPES = {"item", "fluid", "virtual", "entity", "recipe", "space-location", "asteroid-chunk", "quality"}  # SignalIDType
PEDIA_KINDS = {"item", "fluid", "entity", "recipe", "technology", "tile", "planet", "space-location", "space-connection", "quality"}


def doc_problems(path=None):
    """docs/PROTOCOL.md's "Mod → client" table against RELIABLE and IMMEDIATE: every type has a
    row, and its second column says R exactly when the type is reliable."""
    import pathlib
    import re
    path = path or pathlib.Path(__file__).resolve().parent.parent / "docs" / "PROTOCOL.md"
    lines = pathlib.Path(path).read_text(encoding="utf-8").splitlines()
    start = lines.index("## Mod → client")
    rows = {}
    for line in lines[start + 1:]:
        if line.startswith("## "):
            break
        if line.startswith("| `") and not line.startswith("| `t` |"):
            cols = [c.strip() for c in line.split("|")]
            for t in re.findall(r"`([a-z_0-9]+)`", cols[1]):
                rows.setdefault(t, cols[2])
    out = []
    for t in sorted(RELIABLE | IMMEDIATE):
        if t not in rows:
            out.append(f"PROTOCOL.md: no row for {t} in the Mod -> client table")
        elif (rows[t] == "R") != (t in RELIABLE):
            out.append(f"PROTOCOL.md: {t}'s row says {rows[t]!r}, protocol.py has it {'reliable' if t in RELIABLE else 'immediate'}")
    for t in sorted(set(rows) - RELIABLE - IMMEDIATE):
        out.append(f"PROTOCOL.md: {t} has a row but protocol.py doesn't know it")
    return out


# Binary frames (docs/PROTOCOL.md, "Binary frames"): for a client whose hello says `bin`, every datagram is
# WIRE_MAGIC, the wire version, then frames: kind u8, flags u8, length u32, the body (little-endian). Kind 0 is
# a JSON message as text, kind 1 the datagram's `dg` line, kinds 16 and up messages in binary. A binary body
# starts with k u32 (and r u32 with flag bit 0), then the kind's scalar fields, then its blocks: width u8 (4 or
# 8), count u32, `count` signed numbers of `width` bytes.
WIRE_MAGIC = 0xF3
WIRE_VERSION = 12  # 1: mv; 2: bs and bfar too; 3: chunk, ents, st and ih too; 4: rb too; 5: bs's crossing hints (sx, a block
# after qu's text in a part that has some); 6: bs's lane groups (lg, a block after sx's, which a part with groups always
# has, maybe empty); 7: bs's sources' schedule (ss, sv, sb: three blocks after lg's, which a part with them always has,
# maybe empty); 8: bs's lane groups' summaries (gs, a block after sb's, which a part with them always has: sx's to sb's
# maybe empty), and whole group reads (gr, a block after gs's, which a part with them always has: sx's to gs's maybe
# empty); 9: bs's item spoil ticks (sp, a block after gr's, maybe empty); 10: bs's piece fingerprints (pf, a block after
# sp's, [unit, line, tick, total, mid_pos, hash] joined to stride-5 [key, tick, total, mid_pos, hash]); 11: pb (belt playback,
# only for a client whose hello says pb); 12: mst (machines' status and speed, only for a client whose hello says mst)
# (a datagram's second byte: the version answered)
SX_STRIDE = 7  # a bs crossing hint: unit, side, tick, out0, out1, in0, in1
# The sources' schedule (belt_sim_sched.lua): ss [id, kind, lane key, line pos, item id, stack, rate, prog0, t0, seq,
# state]; sv [id, seq, tick, hit, lane count, front pos, new uid, its pos, state, prog0, t0, rate]; sb [id, seq].
SCHED_FIELDS = ("ss", "sv", "sb")
SCHED_STRIDE = {"ss": 11, "sv": 12, "sb": 2}
# A lane group's summary (belt_sim_group_sum.lua): [gid, tick, count (< 0: light, -1 - count items over the front and
# back lanes), id hash (0 .. 2^31 - 1, logs only), front pos (-1: none), hash of kinds and stacks (0 .. 2^31 - 1)].
GS_STRIDE = 6
# A whole group read (belt_sim_group_read.lua), a lane a record: [gid, tick, lanes, seq, key, n, (uid, item, pos,
# stack) x n].
GR_HEAD = 6
# A piece fingerprint (belt_sim_watch.lua, wire version 10): [key, tick, total, mid_pos, hash] in JSON
# (binary splits key into (unit, line), stride 6).
PF_STRIDE = 5
# Homogeneous full-belt run state (belt_sim_group_sum.lua, optional wire v10 trailing block when hello gh=1):
# [gid, tick, state*8+stack, kind, total_n, front_uid, front_pos, back_pos].
GH_STRIDE = 8
KIND_JSON, KIND_DG, KIND_MV, KIND_BS, KIND_BFAR = 0, 1, 16, 17, 18
KIND_CHUNK, KIND_ENTS, KIND_ST, KIND_IH, KIND_RB = 19, 20, 21, 22, 23
KIND_PB = 24
KIND_MST = 25
ENT_STRIDE = 5  # an `ents` record's numbers: unit, prototype id, x, y, direction (its extras in the JSON tail)
IH_STRIDE = 4  # an `ih` hand: unit, hand x, hand y, item id
RB_STRIDE = 11  # unit, proto, t0, sx, sy, tx, ty, nx, ny, ori, flags
ST_LISTS = ("l", "lc", "ao")
FLAG_RELIABLE = 1
MV_STRIDE = 5  # unit, prototype id, x, y, orientation (-1: not oriented)
NO_ORIENTATION = -1
# bs (kind 17): its lists in this order, each a block; a lane key is two numbers (unit number, line index:
# signed as the key, so minus a key has the line negative and 0 is 0, 0). Numbers a record in JSON (0: sl,
# by its count) and the positions in a record that are keys.
BS_FIELDS = ("lm", "sl", "ew", "sh", "pc", "pu", "dl", "of")
BS_STRIDE = {"lm": 12, "sl": 0, "ew": 4, "sh": 2, "pc": 5, "pu": 3, "dl": 1, "of": 2}
BS_KEYS = {"lm": (0, 11), "sl": (0,), "ew": (0,), "sh": (0,), "pc": (0,), "pu": (0,), "dl": (0,), "of": ()}
LANE_KEYS = 8


def lane_pair(key):
    """A lane key as [unit number, line index] (docs/PROTOCOL.md, kind 17)."""
    if key == 0:
        return [0, 0]
    a = abs(key)
    unit = (a - 1) // LANE_KEYS
    line = a - unit * LANE_KEYS
    return [unit, line if key > 0 else -line]


def lane_key(unit, line):
    if line == 0:
        return 0
    key = unit * LANE_KEYS + abs(line)
    return key if line > 0 else -key


def _bs_split(field, flat):
    """A bs list in JSON's layout with its keys split (the binary layout)."""
    out = []
    if field == "sl":
        i = 0
        while i + 2 < len(flat):
            n = flat[i + 2]
            out += lane_pair(flat[i]) + flat[i + 1:i + 3 + n * 4]
            i += 3 + n * 4
        return out
    stride, keys = BS_STRIDE[field], BS_KEYS[field]
    for i in range(0, len(flat) - stride + 1, stride):
        for j in range(stride):
            out += lane_pair(flat[i + j]) if j in keys else [flat[i + j]]
    return out


def _bs_join(field, flat):
    """The binary layout back to JSON's (raises ValueError when it doesn't add up)."""
    out = []
    if field == "sl":
        i = 0
        while i < len(flat):
            if i + 4 > len(flat):
                raise ValueError("bs sl lane cut short")
            n = flat[i + 3]
            if n < 0 or i + 4 + n * 4 > len(flat):
                raise ValueError("bs sl lane's items past the block")
            out += [lane_key(flat[i], flat[i + 1])] + flat[i + 2:i + 4 + n * 4]
            i += 4 + n * 4
        return out
    stride, keys = BS_STRIDE[field], BS_KEYS[field]
    wide = stride + len(keys)
    if len(flat) % wide:
        raise ValueError(f"bs {field}: {len(flat)} numbers, not records of {wide}")
    for i in range(0, len(flat), wide):
        at = i
        for j in range(stride):
            if j in keys:
                out.append(lane_key(flat[at], flat[at + 1]))
                at += 2
            else:
                out.append(flat[at])
                at += 1
    return out


def _bs_split_pf(flat):
    """A bs pf list in JSON's layout (stride 5) with lane keys split into (unit, line) (stride 6)."""
    out = []
    for i in range(0, len(flat) - PF_STRIDE + 1, PF_STRIDE):
        out += lane_pair(flat[i]) + list(flat[i + 1:i + PF_STRIDE])
    return out


def _bs_join_pf(flat):
    """A bs pf binary block (stride 6) back to JSON's stride-5 layout."""
    wide = PF_STRIDE + 1
    if len(flat) % wide:
        raise ValueError(f"bs pf: {len(flat)} numbers, not records of {wide}")
    out = []
    for i in range(0, len(flat), wide):
        out.append(lane_key(flat[i], flat[i + 1]))
        out.extend(flat[i + 2:i + wide])
    return out


def _bs_body(msg, width=None, version=WIRE_VERSION):
    import struct
    blocks = [_bs_split(f, msg.get(f) or []) for f in BS_FIELDS]
    qu = msg.get("qu") or []
    uids, names = qu[0::2], qu[1::2]
    sx = list(msg.get("sx") or []) if version >= 5 else []
    lg = list(msg.get("lg") or []) if version >= 6 else []
    sched = [list(msg.get(f) or []) if version >= 7 else [] for f in SCHED_FIELDS]
    gs = list(msg.get("gs") or []) if version >= 8 else []
    gr = list(msg.get("gr") or []) if version >= 8 else []
    sp = list(msg.get("sp") or []) if version >= 9 else []
    pf = _bs_split_pf(msg.get("pf") or []) if version >= 10 else []
    gh = [int(v) for v in (msg.get("gh") or [])] if version >= 10 else []
    if width is None:
        width = 4 if all(-2 ** 31 <= v < 2 ** 31 for b in blocks + [uids, sx, lg, gs, gr, sp, pf, gh] + sched for v in b) else 8
    code = "i" if width == 4 else "q"
    body = struct.pack("<IIIIIiiII", msg["k"], msg["part"], msg["parts"], msg.get("p", 0), msg.get("w", 0),
                       msg.get("fx", 0), msg.get("fy", 0), msg.get("fr", 0), msg.get("ld", 0))
    for b in blocks + [uids]:
        body += struct.pack(f"<BI{len(b)}{code}", width, len(b), *b)
    text = ",".join(names).encode()
    body += struct.pack("<I", len(text)) + text
    any_sched = any(sched) or bool(gs) or bool(gr) or bool(sp) or bool(pf) or bool(gh)
    if sx or lg or any_sched:
        body += struct.pack(f"<BI{len(sx)}{code}", width, len(sx), *sx)
    if lg or any_sched:
        body += struct.pack(f"<BI{len(lg)}{code}", width, len(lg), *lg)
    if any_sched:
        for b in sched:
            body += struct.pack(f"<BI{len(b)}{code}", width, len(b), *b)
    if gs or gr or sp or pf or gh:
        body += struct.pack(f"<BI{len(gs)}{code}", width, len(gs), *gs)
    if gr or sp or pf or gh:
        body += struct.pack(f"<BI{len(gr)}{code}", width, len(gr), *gr)
    if sp or pf or gh:
        body += struct.pack(f"<BI{len(sp)}{code}", width, len(sp), *sp)
    if pf or gh:
        body += struct.pack(f"<BI{len(pf)}{code}", width, len(pf), *pf)
    if gh:
        body += struct.pack(f"<BI{len(gh)}{code}", width, len(gh), *gh)
    return body


def encode_frame(kind, body, flags=0):
    import struct
    return struct.pack("<BBI", kind, flags, len(body)) + body


def _block(numbers):
    import struct
    width = 4 if all(-2 ** 31 <= v < 2 ** 31 for v in numbers) else 8
    return struct.pack(f"<BI{len(numbers)}{'i' if width == 4 else 'q'}", width, len(numbers), *numbers)


def _head(msg):
    """A binary body's start, `k` and (a reliable message) `r`, and the frame's flags."""
    import struct
    if "r" in msg:
        return struct.pack("<II", msg["k"], msg["r"]), FLAG_RELIABLE
    return struct.pack("<I", msg["k"]), 0


def _undelta(flat, stride):
    out = list(flat)
    for i in range(stride, len(out)):
        out[i] += out[i - stride]
    return out


def encode_message(msg, version=WIRE_VERSION):
    """One message as a frame, as the bridge writes it for a `bin` client of wire `version`: `mv` in binary
    (its records as they are, not delta-coded; a `z` one is undone first), from version 2 `bs` and `bfar`
    too, from 3 `chunk` (a snapshot: not `none` or `same`), `ents`, `st` and `ih`, anything else as JSON
    text (kind 0)."""
    import json
    import struct
    t = msg.get("t")
    if version >= 3 and t == "chunk" and "tiles" in msg:
        head, flags = _head(msg)
        body = head + struct.pack("<iiIIII", msg["cx"], msg["cy"], msg.get("parts", 1), msg.get("rs", 0),
                                  msg.get("rv", 0), msg.get("n", 0)) + _block(msg.get("tiles") or [])
        return encode_frame(KIND_CHUNK, body, flags)
    if version >= 3 and t == "ents":
        head, flags = _head(msg)
        flat, xi, extras = [], [], []
        for j, rec in enumerate(msg.get("e") or []):
            flat += list(rec[:ENT_STRIDE])
            if len(rec) > ENT_STRIDE:
                xi.append(j)
                extras.append(rec[ENT_STRIDE])
        tail = json.dumps(extras, separators=(",", ":")).encode() if extras else b""
        body = head + struct.pack("<iiII", msg["cx"], msg["cy"], msg.get("part", 1), msg.get("parts", 1))             + _block(flat) + _block(xi) + struct.pack("<I", len(tail)) + tail
        return encode_frame(KIND_ENTS, body, flags)
    if version >= 3 and t == "st":
        head, flags = _head(msg)
        return encode_frame(KIND_ST, head + b"".join(_block(msg.get(f) or []) for f in ST_LISTS), flags)
    if version >= 3 and t == "ih" and "r" not in msg:
        flat = msg.get("l") or []
        if msg.get("z") == 1:
            flat = _undelta(flat, IH_STRIDE)
        body = struct.pack("<IIII", msg["k"], msg.get("part", 1), msg.get("parts", 1), msg.get("p", 0)) + _block(flat)
        return encode_frame(KIND_IH, body)
    if version >= 4 and t == "rb" and "r" not in msg:
        u_flat = msg.get("u") or []
        g_flat = msg.get("g") or []
        body = struct.pack("<IIIIII", msg["k"], msg.get("part", 1), msg.get("parts", 1),
                           msg.get("p", 0), msg.get("sm", 1000), msg.get("snap", 0))
        body += _block(u_flat) + _block(g_flat)
        return encode_frame(KIND_RB, body)
    if version >= 11 and t == "pb" and "r" not in msg:
        return encode_frame(KIND_PB, _pb_body(msg))
    if (version >= 12 and t == "mst" and all(0 < u < 2 ** 32 for u in (msg.get("l") or [])[::2])
            and all(v < 2 ** 16 for v in (msg.get("l") or [])[1::2])):  # (past it, a beacon's tiers: JSON)
        head, flags = _head(msg)
        l = msg.get("l") or []
        return encode_frame(KIND_MST, head + struct.pack(f"<I{'IH' * (len(l) // 2)}", len(l) // 2, *l), flags)
    if t == "mv" and "r" not in msg:
        flat = []
        prev = None
        for rec in msg.get("l") or []:
            rec = list(rec)
            if msg.get("z") == 1 and prev is not None:
                rec = [v + prev[j] if j < 4 else v for j, v in enumerate(rec)]
            prev = rec
            flat += rec[:4] + [rec[4] if len(rec) > 4 else NO_ORIENTATION]
        body = struct.pack("<IIII", msg["k"], msg["part"], msg["parts"], msg.get("p", 0)) + _block(flat)
        return encode_frame(KIND_MV, body)
    if version >= 2 and msg.get("t") == "bs" and "r" not in msg:
        return encode_frame(KIND_BS, _bs_body(msg, version=version))
    if version >= 2 and msg.get("t") == "bfar" and "r" not in msg:
        h = msg.get("h") or []
        body = struct.pack("<Iii", msg["k"], msg["cx"], msg["cy"])
        for b in (msg.get("l") or [], msg.get("c") or [], h):
            body += struct.pack(f"<BI{len(b)}i", 4, len(b), *b)
        return encode_frame(KIND_BFAR, body)
    return encode_frame(KIND_JSON, json.dumps(msg, separators=(",", ":")).encode())


def encode_datagram(frames, version=WIRE_VERSION):
    return bytes((WIRE_MAGIC, version)) + b"".join(frames)


def _read_block(data, at, end):
    import struct
    if at + 5 > end:
        raise ValueError("block header past the frame")
    width, count = struct.unpack_from("<BI", data, at)
    if width not in (4, 8):
        raise ValueError(f"block width {width}")
    at += 5
    if at + width * count > end:
        raise ValueError("block past the frame")
    return list(struct.unpack_from(f"<{count}{'i' if width == 4 else 'q'}", data, at)), at + width * count


def decode_frames(data):
    """A binary datagram's messages as the dicts their JSON gives (`mv` without `z`: whole records).
    Raises ValueError on a bad datagram: a wrong start or version, a length past the end, an unknown kind."""
    import json
    import struct
    if len(data) < 2 or data[0] != WIRE_MAGIC:
        raise ValueError("not a binary datagram")
    if not 1 <= data[1] <= WIRE_VERSION:
        raise ValueError(f"wire version {data[1]}")
    out = []
    at = 2
    while at < len(data):
        if at + 6 > len(data):
            raise ValueError("frame header past the datagram")
        kind, flags, length = struct.unpack_from("<BBI", data, at)
        at += 6
        end = at + length
        if end > len(data):
            raise ValueError("frame past the datagram")
        if kind == KIND_JSON:
            out.append(json.loads(data[at:end].decode("utf-8")))
        elif kind == KIND_DG:
            if length != 12:
                raise ValueError("dg frame of the wrong length")
            n, k, b = struct.unpack_from("<III", data, at)
            out.append({"t": "dg", "n": n, "k": k, "b": b})
        elif kind == KIND_MV:
            p = at
            if p + 4 > end:
                raise ValueError("mv frame too short")
            msg = {"t": "mv", "k": struct.unpack_from("<I", data, p)[0]}
            p += 4
            if flags & FLAG_RELIABLE:
                if p + 4 > end:
                    raise ValueError("mv frame too short")
                msg["r"] = struct.unpack_from("<I", data, p)[0]
                p += 4
            if p + 12 > end:
                raise ValueError("mv frame too short")
            msg["part"], msg["parts"], period = struct.unpack_from("<III", data, p)
            if period:
                msg["p"] = period
            flat, p = _read_block(data, p + 12, end)
            if len(flat) % MV_STRIDE or p != end:
                raise ValueError("mv records of the wrong size")
            msg["l"] = [flat[i:i + 4] + ([] if flat[i + 4] == NO_ORIENTATION else [flat[i + 4]])
                        for i in range(0, len(flat), MV_STRIDE)]
            out.append(msg)
        elif kind == KIND_BS and data[1] >= 2:
            out.append(_decode_bs(data, at, end, flags, data[1]))
        elif kind in (KIND_CHUNK, KIND_ENTS, KIND_ST, KIND_IH) and data[1] >= 3:
            out.append(_decode_v3(kind, data, at, end, flags))
        elif kind == KIND_RB and data[1] >= 4:
            out.append(_decode_rb(data, at, end, flags))
        elif kind == KIND_PB and data[1] >= 11 and not flags:
            out.append(_decode_pb(data, at, end))
        elif kind == KIND_MST and data[1] >= 12 and flags == FLAG_RELIABLE:
            if length < 12:
                raise ValueError("mst frame too short")
            k, r, n = struct.unpack_from("<III", data, at)
            if length != 12 + 6 * n:
                raise ValueError("mst frame of the wrong length")
            out.append({"t": "mst", "k": k, "r": r, "l": list(struct.unpack_from("<" + "IH" * n, data, at + 12))})
        elif kind == KIND_BFAR and data[1] >= 2:
            if length < 12:
                raise ValueError("bfar frame too short")
            k, cx, cy = struct.unpack_from("<Iii", data, at)
            msg = {"t": "bfar", "k": k, "cx": cx, "cy": cy}
            p = at + 12
            lists = []
            for _ in range(3):
                block, p = _read_block(data, p, end)
                lists.append(block)
            if p != end or len(lists[0]) % 5 or len(lists[1]) * 5 != len(lists[0]) * 2 or lists[2] and len(lists[2]) != len(lists[1]):
                raise ValueError("bfar blocks of the wrong size")
            msg["l"], msg["c"] = lists[0], lists[1]
            if lists[2]:
                msg["h"] = lists[2]
            out.append(msg)
        else:
            raise ValueError(f"unknown frame kind {kind}")
        at = end
    return out


def _decode_bs(data, at, end, flags, version=WIRE_VERSION):
    """A kind 17 body as the dict its JSON gives (lists absent when empty, as the bridge leaves them). From wire
    version 5 a part may end with its crossing hints' block (sx) after qu's text; before 5 the text ends it."""
    import struct
    p = at
    if p + 4 > end:
        raise ValueError("bs frame too short")
    msg = {"t": "bs", "k": struct.unpack_from("<I", data, p)[0]}
    p += 4
    if flags & FLAG_RELIABLE:
        if p + 4 > end:
            raise ValueError("bs frame too short")
        msg["r"] = struct.unpack_from("<I", data, p)[0]
        p += 4
    if p + 32 > end:
        raise ValueError("bs frame too short")
    msg["part"], msg["parts"], msg["p"], msg["w"], msg["fx"], msg["fy"], msg["fr"], ld = struct.unpack_from("<IIIIiiII", data, p)
    if ld:
        msg["ld"] = ld
    p += 32
    for field in BS_FIELDS:
        flat, p = _read_block(data, p, end)
        if flat:
            msg[field] = _bs_join(field, flat)
    uids, p = _read_block(data, p, end)
    if p + 4 > end:
        raise ValueError("bs qu names past the frame")
    n = struct.unpack_from("<I", data, p)[0]
    p += 4
    text_end = p + n
    if text_end > end or (text_end != end and version < 5):
        raise ValueError("bs qu names of the wrong length")
    if text_end != end:
        sx, q = _read_block(data, text_end, end)
        if (q != end and version < 6) or len(sx) % SX_STRIDE:
            raise ValueError("bs sx: not records of 7 ending the frame")
        if sx:
            msg["sx"] = sx
        if q != end:
            lg, q = _read_block(data, q, end)
            if (q != end and version < 7) or lg_problem(lg):
                raise ValueError("bs lg: not records [gid, flags, n, key x n] ending the frame")
            if lg:
                msg["lg"] = lg
            if q != end:
                for field in SCHED_FIELDS:
                    flat, q = _read_block(data, q, end)
                    if len(flat) % SCHED_STRIDE[field]:
                        raise ValueError(f"bs {field}: not records of {SCHED_STRIDE[field]}")
                    if flat:
                        msg[field] = flat
                if q != end and version >= 8:
                    flat, q = _read_block(data, q, end)
                    if len(flat) % GS_STRIDE:
                        raise ValueError(f"bs gs: not records of {GS_STRIDE}")
                    if flat:
                        msg["gs"] = flat
                if q != end and version >= 8:
                    flat, q = _read_block(data, q, end)
                    if gr_problem(flat, empty_ok=True):
                        raise ValueError("bs gr: not records [gid, tick, lanes, seq, key, n, items x 4n]")
                    if flat:
                        msg["gr"] = flat
                if q != end and version >= 9:
                    flat, q = _read_block(data, q, end)
                    if len(flat) % 2:
                        raise ValueError("bs sp: not pairs [uid, spoil_tick]")
                    if flat:
                        msg["sp"] = flat
                if q != end and version >= 10:
                    flat, q = _read_block(data, q, end)
                    if len(flat) % (PF_STRIDE + 1):
                        raise ValueError("bs pf: not records of 6 [unit, line, tick, total, mid_pos, hash]")
                    if flat:
                        msg["pf"] = _bs_join_pf(flat)
                    if q != end:
                        flat, q = _read_block(data, q, end)
                        if len(flat) % GH_STRIDE:
                            raise ValueError("bs gh: not records of 8 [gid, tick, state_stack, kind, total_n, front_uid, front_pos, back_pos]")
                        if flat:
                            msg["gh"] = flat
                if q != end:
                    raise ValueError("bs: the schedule's (and summaries') blocks don't end the frame")
    names = data[p:text_end].decode("utf-8").split(",") if n else []
    if len(names) != len(uids):
        raise ValueError("bs qu: ids and names differ in number")
    if uids:
        msg["qu"] = [v for pair in zip(uids, names) for v in pair]
    return msg


def _decode_v3(kind, data, at, end, flags):
    """A kind 19-22 body (`chunk`, `ents`, `st`, `ih`) as the dict its JSON gives."""
    import json
    import struct
    name = {KIND_CHUNK: "chunk", KIND_ENTS: "ents", KIND_ST: "st", KIND_IH: "ih"}[kind]
    p = at
    if p + 4 > end:
        raise ValueError(f"{name} frame too short")
    msg = {"t": name, "k": struct.unpack_from("<I", data, p)[0]}
    p += 4
    if flags & FLAG_RELIABLE:
        if p + 4 > end:
            raise ValueError(f"{name} frame too short")
        msg["r"] = struct.unpack_from("<I", data, p)[0]
        p += 4
    if kind == KIND_CHUNK:
        if p + 24 > end:
            raise ValueError("chunk frame too short")
        msg["cx"], msg["cy"], msg["parts"], msg["rs"], msg["rv"], msg["n"] = struct.unpack_from("<iiIIII", data, p)
        msg["tiles"], p = _read_block(data, p + 24, end)
        if p != end or len(msg["tiles"]) % 2:
            raise ValueError("chunk tiles of the wrong size")
    elif kind == KIND_ENTS:
        if p + 16 > end:
            raise ValueError("ents frame too short")
        msg["cx"], msg["cy"], msg["part"], msg["parts"] = struct.unpack_from("<iiII", data, p)
        flat, p = _read_block(data, p + 16, end)
        xi, p = _read_block(data, p, end)
        if len(flat) % ENT_STRIDE or p + 4 > end:
            raise ValueError("ents records of the wrong size")
        n = struct.unpack_from("<I", data, p)[0]
        p += 4
        if p + n != end:
            raise ValueError("ents extras of the wrong length")
        extras = json.loads(data[p:end].decode("utf-8")) if n else []
        recs = [flat[i:i + ENT_STRIDE] for i in range(0, len(flat), ENT_STRIDE)]
        if not isinstance(extras, list) or len(extras) != len(xi) or any(not 0 <= j < len(recs) for j in xi):
            raise ValueError("ents extras and their records differ")
        for j, x in zip(xi, extras):
            recs[j].append(x)
        msg["e"] = recs
    elif kind == KIND_ST:
        for f in ST_LISTS:
            flat, p = _read_block(data, p, end)
            if len(flat) % 2:
                raise ValueError(f"st {f} of the wrong size")
            if flat or f == "l":
                msg[f] = flat
        if p != end:
            raise ValueError("st frame of the wrong length")
    else:
        if p + 12 > end:
            raise ValueError("ih frame too short")
        msg["part"], msg["parts"], period = struct.unpack_from("<III", data, p)
        if period:
            msg["p"] = period
        msg["l"], p = _read_block(data, p + 12, end)
        if p != end or len(msg["l"]) % IH_STRIDE:
            raise ValueError("ih hands of the wrong size")
    return msg


def _pb_body(msg):
    """`pb` (belt_playback.lua) as its kind 24 body: k u32; e, on, part, parts u8; the counts of items, lanes and gone
    lanes u32; an item uid u32, item id u16, stack u8; a gone lane's key u48; a lane key u48, count u8, then uid u32,
    place u16 an item; the qualities (`qu`) as JSON text to the end, nothing for none."""
    import json
    import struct
    n, d, qu = msg.get("n") or [], msg.get("d") or [], msg.get("qu") or []
    lanes = pb_lanes(msg.get("l") or [])
    out = [struct.pack("<IBBBBIII", msg["k"], msg["e"], msg["on"], msg.get("part", 1), msg.get("parts", 1), len(n) // 3, len(lanes), len(d))]
    out += [struct.pack("<IHB", *n[i:i + 3]) for i in range(0, len(n), 3)]
    out += [int(key).to_bytes(6, "little") for key in d]
    for key, items in lanes:
        out.append(int(key).to_bytes(6, "little") + bytes((len(items),)) + b"".join(struct.pack("<IH", *it) for it in items))
    if qu:
        out.append(json.dumps(qu, separators=(",", ":")).encode())
    return b"".join(out)


def pb_lanes(flat):
    """`pb`'s `l` as [(lane key, [(uid, place), ...]), ...]; raises ValueError when a lane is cut short."""
    out, i = [], 0
    while i < len(flat):
        if i + 2 > len(flat) or flat[i + 1] < 0 or i + 2 + 2 * flat[i + 1] > len(flat):
            raise ValueError("pb lane cut short")
        end = i + 2 + 2 * flat[i + 1]
        out.append((flat[i], [(flat[j], flat[j + 1]) for j in range(i + 2, end, 2)]))
        i = end
    return out


def _decode_pb(data, at, end):
    """A kind 24 body (`pb`) as the dict its JSON gives."""
    import json
    import struct
    if at + 20 > end:
        raise ValueError("pb frame too short")
    k, e, on, part, parts, items, lanes, gone = struct.unpack_from("<IBBBBIII", data, at)
    at += 20
    if at + items * 7 + gone * 6 + lanes * 7 > end:
        raise ValueError("pb counts past the frame")
    msg = {"t": "pb", "k": k, "e": e, "on": on, "part": part, "parts": parts}
    msg["n"] = [v for i in range(items) for v in struct.unpack_from("<IHB", data, at + 7 * i)]
    at += items * 7
    msg["d"] = [int.from_bytes(data[at + 6 * i:at + 6 * i + 6], "little") for i in range(gone)]
    at += gone * 6
    flat = []
    for _ in range(lanes):
        if at + 7 > end or at + 7 + 6 * data[at + 6] > end:
            raise ValueError("pb lane past the frame")
        n = data[at + 6]
        flat += [int.from_bytes(data[at:at + 6], "little"), n]
        flat += struct.unpack_from("<" + "IH" * n, data, at + 7)
        at += 7 + 6 * n
    msg["l"] = flat
    if at < end:
        msg["qu"] = json.loads(data[at:end].decode("utf-8"))
        if not isinstance(msg["qu"], list):
            raise ValueError("pb qu isn't a list")
    return msg


def _decode_rb(data, at, end, flags):
    """A kind 23 body (`rb`) as the dict its JSON gives."""
    import struct
    p = at
    if p + 4 > end:
        raise ValueError("rb frame too short")
    msg = {"t": "rb", "k": struct.unpack_from("<I", data, p)[0]}
    p += 4
    if flags & FLAG_RELIABLE:
        if p + 4 > end:
            raise ValueError("rb frame too short")
        msg["r"] = struct.unpack_from("<I", data, p)[0]
        p += 4
    if p + 20 > end:
        raise ValueError("rb frame too short")
    msg["part"], msg["parts"], msg["p"], msg["sm"], snap = struct.unpack_from("<IIIII", data, p)
    p += 20
    if snap:
        msg["snap"] = snap
    u, p = _read_block(data, p, end)
    g, p = _read_block(data, p, end)
    if p != end or len(u) % RB_STRIDE:
        raise ValueError("rb records of the wrong size")
    msg["u"] = u
    if g:
        msg["g"] = g
    return msg


def split_datagram(data):
    """The messages in one datagram: one JSON object, several joined by newlines for a client whose hello
    says `b`, or binary frames for one whose hello says `bin` (docs/PROTOCOL.md, Transport)."""
    import json
    if isinstance(data, (bytes, bytearray)):
        if data[:1] == bytes((WIRE_MAGIC,)):
            return decode_frames(bytes(data))
        data = data.decode("utf-8")
    return [json.loads(line) for line in data.split("\n") if line]


def _int(v):
    return isinstance(v, int) and not isinstance(v, bool)


def _num(v):
    return (isinstance(v, (int, float))) and not isinstance(v, bool)


def _list(v):
    # Factorio's table_to_json may write an empty table as {}.
    return isinstance(v, list) or v == {}


def _items(v):
    return v if isinstance(v, list) else []


# (smoke_data.lua) `smk`'s records: numbers after the file in `an`, in `sm`, in one source of `e`; the keys a
# standing effect in `vs` may have, with how many numbers each is (None: any).
SMK_ANIM, SMK_SMOKE, SMK_SOURCE = 15, 14, 16
SMK_VISUAL = {"n": 2, "o": 6, "s": 2, "p": 0, "po": 0, "pr": 0, "be": 3, "f": 2, "v": 6, "d": 3, "w": 0, "g": 0, "ps": None}


def _smk_visual_ok(v, depth=0):
    if not isinstance(v, dict) or depth > 3 or not (v.get("a") or v.get("u")):
        return False
    for k, x in v.items():
        if k == "a":
            if not (_list(x) and all(isinstance(a, list) and a and all(_int(i) and i >= 1 for i in a) for a in x)):
                return False
        elif k == "u":
            if not (_list(x) and all(_smk_visual_ok(n, depth + 1) for n in x)):
                return False
        elif k not in SMK_VISUAL:
            return False
        elif SMK_VISUAL[k] == 0:
            if not _int(x):
                return False
        elif not (isinstance(x, list) and all(_int(i) for i in x) and SMK_VISUAL[k] in (None, len(x))):
            return False
    return True


def smk_problems(msg):
    """smk: the parts of the list (part, parts and slices of an, sm, vs, e, wp, v, dv, wk) or, without part, ld (all: every one) and w (wind)."""
    out = []

    def rows(k, ok):
        for r in _items(msg.get(k, [])):
            if not (isinstance(r, list) and ok(r)):
                out.append(f"smk: bad {k} record: {r!r}")
                break

    def places(v):
        return isinstance(v, list) and all(isinstance(x, list) or x == {} for x in v)

    if "part" not in msg:
        ld = msg.get("ld", [])
        if not (_list(ld) and len(_items(ld)) % 2 == 0 and all(_int(x) for x in _items(ld))
                and all(-1 <= x <= 100 for x in _items(ld)[1::2])):
            out.append(f"smk: ld must be [unit, load 0 to 100 or -1, ...]: {ld!r}")
        w = msg.get("w")
        if w is not None and not (isinstance(w, list) and len(w) == 2 and all(_int(x) and x >= 0 for x in w)):
            out.append(f"smk: w must be [orientation x 1000, speed x 100000]: {w!r}")
        if "all" in msg and (msg["all"] != 1 or "ld" not in msg):
            out.append(f"smk: all is 1 beside ld, or absent: {msg['all']!r}")
        if "ld" not in msg and "w" not in msg:
            out.append("smk: neither a part nor ld nor w")
        return out
    if not (_int(msg["part"]) and _int(msg.get("parts")) and 1 <= msg["part"] <= msg["parts"]):
        out.append(f"smk: bad part/parts: {msg['part']}/{msg.get('parts')}")
    rows("an", lambda r: len(r) == SMK_ANIM + 1 and isinstance(r[0], str) and r[0] != "" and all(_int(x) for x in r[1:]))
    rows("sm", lambda r: len(r) == SMK_SMOKE and all(_int(x) for x in r))
    for v in _items(msg.get("vs", [])):
        if not _smk_visual_ok(v):
            out.append(f"smk: bad vs record: {v!r}")
            break
    rows("e", lambda r: len(r) == 2 and _int(r[0]) and _list(r[1])
         and all(isinstance(s, list) and len(s) == SMK_SOURCE and all(_int(x) for x in s) for s in _items(r[1])))
    rows("wp", lambda r: len(r) == 1 and _int(r[0]))
    rows("v", lambda r: len(r) == 3 and _int(r[0]) and places(r[1]) and r[2] in (0, 1))
    rows("dv", lambda r: len(r) == 2 and _int(r[0]) and places(r[1]))
    rows("wk", lambda r: len(r) == 2 and _int(r[0]) and isinstance(r[1], list) and r[1] and all(_int(x) and x >= 1 for x in r[1]))
    return out


# `steps` (step_sounds.lua: the character's steps from the prototypes).
def steps_problems(msg):
    """steps: part, parts, and optional s [[prefix or [files], volume x 100, count], ...], tl and el and dl
    [[id, sound], ...], al [[item id, steps sound, moving sound], ...], u [metal, heat pipe], nv [night vision on, off],
    xl [[proto id, code, sound, ...], ...], nl [[name, sound, start sound], ...], tm [[tile id, driving, landing], ...],
    af [[item id, take-off, flight, landing], ...], ac accents, ap and at ambient sounds (docs/PROTOCOL.md).
    A sound is its place in the whole of s, from 1; 0 is none."""
    out = []
    for k in ("part", "parts"):
        if not (_int(msg.get(k)) and msg[k] >= 1):
            out.append(f"steps: {k} must be an integer from 1: {msg.get(k)!r}")
    for e in _items(msg.get("s", [])):
        key = e[0] if isinstance(e, list) and e else None
        if not (isinstance(e, list) and len(e) in (3, 6) and (isinstance(key, str) and key != "" or
                (isinstance(key, list) and key and all(isinstance(f, str) and f != "" for f in key)))
                and _int(e[1]) and e[1] >= 0 and _int(e[2]) and e[2] >= 1 and all(_int(v) and v >= 0 for v in e[3:])):
            out.append(f"steps: sound must be [prefix or [files], volume x 100, count(, reach x 100, most at once, 1 drops the rest)]: {e!r}")
    for k, width in (("tl", 2), ("el", 2), ("dl", 2), ("al", 3), ("tm", 3), ("af", 4)):
        if k in msg and not _list(msg[k]):
            out.append(f"steps: {k} must be a list: {msg[k]!r}")
        for rec in _items(msg.get(k, [])):
            if not (isinstance(rec, list) and len(rec) == width and _int(rec[0]) and rec[0] > 0
                    and all(_int(v) and v >= 0 for v in rec[1:])):
                out.append(f"steps: {k} entry must be [id{', sound' * (width - 1)}]: {rec!r}")
    for k in ("ac", "ap", "at"):
        for rec in _items(msg.get(k, [])):
            if not (isinstance(rec, list) and all(_int(v) and v >= 0 for v in rec[:7]) and all(map(_int, rec)) and rec and rec[0] > 0
                    and (len(rec) == 8 if k != "ac" else len(rec) >= 6 and len(rec) % 3 == 0 and rec[1] > 1 and rec[2] > 0)):
                out.append(f"steps: {k} entry must be " + ("[proto id, frames, speed, frame, sound, directions, ...]" if k == "ac"
                           else "[id, sound, radius, least, most, ratio, pause, darkness]") + f": {rec!r}")
    for k in ("xl", "nl", "ac", "ap", "at"):
        if k in msg and not _list(msg[k]):
            out.append(f"steps: {k} must be a list: {msg[k]!r}")
    for rec in _items(msg.get("xl", [])):
        if not (isinstance(rec, list) and len(rec) >= 3 and len(rec) % 2 == 1 and _int(rec[0]) and rec[0] > 0
                and all(isinstance(c, str) and len(c) == 2 for c in rec[1::2]) and len(set(rec[1::2])) == len(rec) // 2
                and all(_int(v) and v >= 0 for v in rec[2::2])):
            out.append(f"steps: xl entry must be [proto id, code, sound, ...]: {rec!r}")
    for rec in _items(msg.get("nl", [])):
        if not (isinstance(rec, list) and len(rec) == 3 and isinstance(rec[0], str) and rec[0] != ""
                and all(_int(v) and v >= 0 for v in rec[1:])):
            out.append(f"steps: nl entry must be [name, sound, start sound]: {rec!r}")
    if "u" in msg and not (isinstance(msg["u"], list) and len(msg["u"]) == 2 and all(_int(v) and v >= 0 for v in msg["u"])):
        out.append(f"steps: u must be [metal sound, heat pipe sound]: {msg['u']!r}")
    if "nv" in msg and not (isinstance(msg["nv"], list) and len(msg["nv"]) == 2 and all(_int(v) and v >= 0 for v in msg["nv"])):
        out.append(f"steps: nv must be [activate sound, deactivate sound]: {msg['nv']!r}")
    if "s" in msg and not _list(msg["s"]):
        out.append(f"steps: s must be a list: {msg['s']!r}")
    return out


def lg_problem(lg):
    """Why a bs `lg` list isn't records [gid, flags 0-7, n >= 1, key x n] with gid its first key and every key once,
    or None."""
    i, seen = 0, set()
    while i < len(lg):
        if i + 3 > len(lg) or not all(_int(v) for v in lg[i:i + 3]):
            return f"record at {i} cut short"
        gid, flags, n = lg[i:i + 3]
        keys = lg[i + 3:i + 3 + n]
        if n < 1 or len(keys) != n or not all(_int(k) and k > 0 for k in keys):
            return f"group {gid}: n >= 1 lane keys > 0"
        if not 0 <= flags <= 7 or keys[0] != gid:
            return f"group {gid}: flags 0-7 (1 loop, 2 soft front, 4 soft back), its id its first key"
        if seen & set(keys) or len(set(keys)) != n:
            return f"group {gid}: a lane in two groups of the part"
        seen |= set(keys)
        i += 3 + n
    return None


def bs_problems(msg):
    """bs (belt_sim.lua: belts for a client that simulates them): part, parts, p, w, fx, fy, fr and
    optional lm, sl, qu, pc, dl, of lists (docs/PROTOCOL.md)."""
    out = []
    for k in ("part", "parts", "p", "w", "fx", "fy", "fr"):
        if not _int(msg.get(k)):
            out.append(f"bs: {k} must be an integer: {msg.get(k)!r}")
    if out:
        return out
    if not (1 <= msg["part"] <= msg["parts"]) or msg["p"] < 1 or msg["w"] < 0 or msg["fr"] < 0:
        out.append(f"bs: part 1..parts, p >= 1, w >= 0, fr >= 0: {msg['part']} {msg['parts']} {msg['p']} {msg['w']} {msg['fr']}")
    for k in ("lm", "sl", "qu", "pc", "pu", "ew", "dl", "of", "sx", "lg", "ss", "sv", "sb", "gs", "gr", "sp", "pf", "gh"):
        if k in msg and not _list(msg[k]):
            out.append(f"bs: {k} must be a list")
    if out:
        return out
    lm = _items(msg.get("lm", []))
    if len(lm) % 12 or not all(_int(v) for v in lm):
        out.append("bs: lm must be flat groups of 12 integers")
    else:
        for i in range(0, len(lm), 12):
            key, kind, length, step = lm[i:i + 4]
            nxt = lm[i + 11]
            # (next: 0 by geometry, > 0 that lane, -1 leads out of what is sent, < -1 leads out into -next.)
            # Complex splitter quality/comparator filter sentinel emits negative extra in -9..-1 for kinds 5, 6; for a
            # client with hello `sf` an exact one is -10 or less, with a mask of at least one quality.
            extra = lm[i + 10]
            bad_extra = extra < 0 and not (kind in (5, 6) and (extra >= -9 or (-extra - 1) // 9 % 256 != 0))
            if key <= 0 or not 1 <= kind <= 8 or length <= 0 or step < 0 or bad_extra or nxt == key or nxt == -key:
                out.append(f"bs: lm lane {lm[i:i + 12]!r}: key > 0, kind 1-8, length > 0, step >= 0, valid extra, next not itself")
                break
    sl = _items(msg.get("sl", []))
    if not all(_int(v) for v in sl):
        out.append("bs: sl must be integers")
    else:
        i = 0
        while i < len(sl):
            if i + 3 > len(sl):
                out.append(f"bs: sl lane cut short at {i}")
                break
            key, tick, n = sl[i:i + 3]
            items = sl[i + 3:i + 3 + n * 4]
            if key <= 0 or tick < 0 or n < 0 or len(items) != n * 4:
                out.append(f"bs: sl lane {key}: key > 0, tick >= 0, then n items of 4 numbers")
                break
            pos = items[2::4]
            if not all(u > 0 and it > 0 and 1 <= st <= 4 for u, it, st in zip(items[0::4], items[1::4], items[3::4])):
                out.append(f"bs: sl lane {key}: items as [unique id > 0, item id > 0, position, stack 1-4]")
                break
            if pos != sorted(pos) or any(v < 0 for v in pos):
                out.append(f"bs: sl lane {key}: positions >= 0, front first (smallest): {pos}")
                break
            i += 3 + n * 4
    qu = _items(msg.get("qu", []))
    if len(qu) % 2 or not all(_int(u) and isinstance(q, str) and q != "normal" for u, q in zip(qu[0::2], qu[1::2])):
        out.append(f"bs: qu must be [unique id, quality name (not normal), ...]: {qu!r}"[:200])
    pc = _items(msg.get("pc", []))
    if len(pc) % 5 or not all(_int(v) for v in pc):
        out.append("bs: pc must be flat groups of 5 integers")
    else:
        for i in range(0, len(pc), 5):
            key, tick, n, front, back = pc[i:i + 5]
            if key <= 0 or tick < 0 or n < 0 or ((front, back) != (-1, -1) if n == 0 else not 0 <= front <= back):
                out.append(f"bs: pc {pc[i:i + 5]!r}: key, tick, count, front <= back (-1, -1 when empty)")
                break
    if "ld" in msg and msg["ld"] != 1:
        out.append(f"bs: ld is 1 when present: {msg['ld']!r}")
    ew = _items(msg.get("ew", []))
    if len(ew) % 4 or not all(_int(v) for v in ew) or not all(k > 0 and t >= 0 and u > 0 and pos >= 0
                                                          for k, t, u, pos in zip(ew[0::4], ew[1::4], ew[2::4], ew[3::4])):
        out.append(f"bs: ew must be [key, tick, front unique id, position, ...]: {ew!r}"[:200])
    pu = _items(msg.get("pu", []))
    if len(pu) % 3 or not all(_int(v) and v > 0 for v in pu) or not set(pu[0::3]) <= set(pc[0::5]):
        out.append("bs: pu must be [key, front unique id, back unique id, ...] for lanes in the part's pc")
    dl = _items(msg.get("dl", []))
    if not all(_int(v) and v > 0 for v in dl):
        out.append("bs: dl must be lane keys (positive integers)")
    of = _items(msg.get("of", []))
    if len(of) % 2 or not all(_int(v) for v in of) or not all(v in (0, 1) for v in of[1::2]):
        out.append(f"bs: of must be [unit number, 0 or 1, ...]: {of!r}"[:200])
    sx = _items(msg.get("sx", []))
    # (A packed row, sx_packed: out0 -1, out1 the since tick; its fronts as a hint's.)
    if "sx" in msg and (not sx or len(sx) % SX_STRIDE or not all(_int(v) for v in sx)
                        or not all(v >= 0 or (j % 7 == 3 and v == -1) for j, v in enumerate(sx))
                        or not all(u > 0 and side in (0, 1) and t >= 0 for u, side, t in zip(sx[0::7], sx[1::7], sx[2::7]))
                        or not all(since <= t for t, o0, since in zip(sx[2::7], sx[3::7], sx[4::7]) if o0 == -1)):
        out.append(f"bs: sx must be [splitter unit > 0, side 0 or 1, tick, out0, out1, in0, in1 (unique ids, 0: none), ...] "
                   f"(a packed row: out0 -1, out1 its since <= tick), not empty: {sx!r}"[:200])
    lg = _items(msg.get("lg", []))
    if "lg" in msg:
        why = "empty" if not lg else lg_problem(lg)
        if why:
            out.append(f"bs: lg must be [gid, flags, n, lane key x n, ...] (belt_sim_group.lua): {why}"[:200])
    for field in SCHED_FIELDS:
        if field in msg:
            why = sched_problem(field, _items(msg[field]))
            if why:
                out.append(f"bs: {field} (belt_sim_sched.lua): {why}"[:200])
    if "gs" in msg:
        why = gs_problem(_items(msg["gs"]))
        if why:
            out.append(f"bs: gs (belt_sim_group_sum.lua): {why}"[:200])
    if "gr" in msg:
        why = gr_problem(_items(msg["gr"]))
        if why:
            out.append(f"bs: gr (belt_sim_group_read.lua): {why}"[:200])
    if "sp" in msg:
        sp = _items(msg["sp"])
        if len(sp) % 2 or not all(_int(v) for v in sp) or not all(u > 0 and t > 0 for u, t in zip(sp[0::2], sp[1::2])):
            out.append(f"bs: sp must be [unique id (>0), spoil_tick (>0), ...]: {sp!r}"[:200])
    if "pf" in msg:
        pf = _items(msg["pf"])
        if len(pf) % PF_STRIDE or not all(_int(v) for v in pf):
            out.append("bs: pf must be flat groups of 5 integers")
        else:
            for i in range(0, len(pf), PF_STRIDE):
                key, tick, total, mid_pos, h = pf[i:i + PF_STRIDE]
                if key <= 0 or tick < 0 or total < -1 or mid_pos < -1 or not 0 <= h < 2 ** 31:
                    out.append(f"bs: pf {pf[i:i + PF_STRIDE]!r}: key > 0, tick >= 0, total >= -1, mid_pos >= -1, 0 <= hash < 2^31")
                    break
    if "gh" in msg:
        gh = _items(msg["gh"])
        if len(gh) % GH_STRIDE or not all(_int(v) for v in gh):
            out.append("bs: gh must be flat groups of 8 integers")
        else:
            for i in range(0, len(gh), GH_STRIDE):
                gid, tick, ss_val, kind, total_n, front_uid, front_pos, back_pos = gh[i:i + GH_STRIDE]
                state, stack = ss_val // 8, ss_val % 8
                if not (gid > 0 and tick >= 0 and 0 <= state <= 2 and 0 <= stack <= 4
                        and kind >= 0 and total_n >= 0 and front_uid >= 0 and front_pos >= -1 and back_pos >= -1):
                    out.append(f"bs: gh {gh[i:i + GH_STRIDE]!r}: bad homogeneous run record")
                    break
    return out


def gr_problem(flat, empty_ok=False):
    """Why a bs gr list isn't whole group reads [gid, tick, lanes, seq, key, n, (uid, item, pos, stack) x n]
    (docs/PROTOCOL.md `bs`, belt_sim_group_read.lua), or None: gid and key lane keys (> 8), tick >= 0, lanes >= 1,
    0 <= seq < lanes, n >= 0, items as `sl`'s (pos >= 0, stack 1-4)."""
    if not flat:
        return None if empty_ok else "empty"
    if not all(_int(v) for v in flat):
        return "not integers"
    i = 0
    while i < len(flat):
        if i + GR_HEAD > len(flat):
            return f"gr record cut short at {i}"
        gid, tick, lanes, seq, key, n = flat[i:i + GR_HEAD]
        if gid <= 8 or key <= 8 or tick < 0 or lanes < 1 or not 0 <= seq < lanes or n < 0 or i + GR_HEAD + 4 * n > len(flat):
            return f"gr {flat[i:i + GR_HEAD]!r}: gid, key > 8, tick >= 0, lanes >= 1, 0 <= seq < lanes, n >= 0, n items"
        for j in range(n):
            pos, stack = flat[i + GR_HEAD + 4 * j + 2], flat[i + GR_HEAD + 4 * j + 3]
            if pos < 0 or not 1 <= stack <= 4:
                return f"gr item {flat[i + GR_HEAD + 4 * j:i + GR_HEAD + 4 * j + 4]!r}: pos >= 0, stack 1-4"
        i += GR_HEAD + 4 * n
    return None


def gs_problem(flat):
    """Why a bs gs list isn't lane group summaries [gid, tick, count, id hash, front pos, hash] (docs/PROTOCOL.md
    `bs`), or None: gid a lane key (> 8), tick >= 0, count any (< 0 light), id hash 0 .. 2^31 - 1 (0 with no items),
    front pos >= -1, hash 0 .. 2^31 - 1 (belt-predict P7: kinds and stacks, no ids)."""
    if not flat or len(flat) % GS_STRIDE or not all(_int(v) for v in flat):
        return f"not empty, records of {GS_STRIDE} integers"
    for i in range(0, len(flat), GS_STRIDE):
        gid, tick, count, fu, fp, h = flat[i:i + GS_STRIDE]
        n = -1 - count if count < 0 else count
        if gid <= 8 or tick < 0 or not 0 <= fu < 2 ** 31 or fp < -1 or not 0 <= h < 2 ** 31 or (n == 0) != (fu == 0 and fp == -1):
            return f"gs {flat[i:i + GS_STRIDE]!r}: gid > 8, tick >= 0, id hash < 2^31, pos >= -1, hash < 2^31, none = 0, -1"
    return None


def sched_problem(field, flat):
    """Why a bs ss / sv / sb list isn't its records (docs/PROTOCOL.md `bs`), or None. ids are unit * 8 + kind (kinds 1
    drill, 6 its productivity bar, 4 an inserter putting a machine's products on a belt, 5 one taking from a belt into a
    machine: sched_mach; 2 a loader filling its belt, 3 one draining it: sched_loader), states 0 running, 1 blocked,
    2 starved, 3 off, 4 gone."""
    stride = SCHED_STRIDE[field]
    if not flat or len(flat) % stride or not all(_int(v) for v in flat):
        return f"not empty, records of {stride} integers"
    for i in range(0, len(flat), stride):
        r = flat[i:i + stride]
        sid = r[0]
        if sid <= 8 or sid % 8 not in (1, 2, 3, 4, 5, 6):
            return f"id {sid}: unit * 8 + kind 1-6"
        if field == "ss":
            kind, lane, pos, item, stack, rate, prog, t0, seq, state = r[1:]
            if kind != sid % 8 or lane < 0 or pos < -1 or item < 0 or not 1 <= stack <= 4 or rate < 0 or prog < 0                     or t0 < 0 or seq < 0 or not 0 <= state <= 4:
                return f"ss {r!r}: kind = id % 8, lane key >= 0, pos >= -1, item >= 0, stack 1-4, rate, prog0, t0, seq >= 0, state 0-4"
        elif field == "sv":
            seq, tick, hit, count, front, uid, upos, state, prog, t0, rate = r[1:]
            # (hit + 4: the source's next put goes unread, sched_noread; only on a hit or a held put. 9: a loader's check sent
            # unread, its fields compact: sched_noread + hello `spl`)
            if seq < 0 or tick < 0 or hit not in (0, 1, 2, 5, 6) + ((9,) if sid % 8 in (2, 3) else ()) or count < 0 or front < -1 or uid < 0 or upos < -1                     or not 0 <= state <= 4 or prog < 0 or t0 < 0 or rate < 0 or (hit >= 1 and uid == 0):
                return f"sv {r!r}: seq, tick >= 0, hit 0/1/2 (+4 next put unread, a loader's 9 unread; a hit or held put names its uid), count, front >= -1, uid, pos >= -1, state 0-4"
        elif r[1] < 0:
            return f"sb {r!r}: seq >= 0"
    return None


def entity_record_problems(rec, where):
    if not isinstance(rec, list) or len(rec) not in (5, 6):
        return [f"{where}: entity record must be a list of 5 or 6 values: {rec!r}"]
    out = []
    if not all(_int(v) for v in rec[:5]):
        out.append(f"{where}: unit, proto, x, y, direction must be integers: {rec!r}")
    elif not 0 <= rec[4] <= 15:
        out.append(f"{where}: direction out of range: {rec!r}")
    if len(rec) == 6 and not isinstance(rec[5], dict):
        out.append(f"{where}: extra must be an object: {rec!r}")
    elif len(rec) == 6 and "q" in rec[5] and not isinstance(rec[5]["q"], str):
        out.append(f"{where}: extra.q is a quality name: {rec!r}")
    elif len(rec) == 6 and "upq" in rec[5] and not isinstance(rec[5]["upq"], str):
        out.append(f"{where}: extra.upq is a quality name: {rec!r}")
    elif len(rec) == 6 and any(k in rec[5] and not _int(rec[5][k]) for k in ("gh", "up", "tg")):
        out.append(f"{where}: extra.gh (ghost's entity) and extra.up (upgrade target) are prototype ids: {rec!r}")
    elif len(rec) == 6 and "d" in rec[5] and rec[5]["d"] != 1:
        out.append(f"{where}: extra.d (marked for deconstruction) is 1 when present: {rec!r}")
    elif len(rec) == 6 and any(k in rec[5] and not (_list(rec[5][k]) and all(_int(u) for u in _items(rec[5][k])))
                               for k in ("w", "r", "g")):
        out.append(f"{where}: extra.w/r/g are lists of unit numbers: {rec!r}")
    elif len(rec) == 6 and "wn" in rec[5] and not _wire_connectors_ok(rec[5]):
        out.append(f"{where}: extra.wn is [at * 12 + kind * 4 + far * 2 + own, ...], a wire of w/r/g each, never 0 for both ends: {rec!r}")
    elif len(rec) == 6 and "wf" in rec[5] and not _wire_far_ends_ok(rec[5]):
        out.append(f"{where}: extra.wf is [at * 3 + kind, dx, dy, prototype id, ...], a wire of w/r/g each: {rec!r}")
    elif len(rec) == 6 and "pc" in rec[5] and not (_int(rec[5]["pc"]) and 0 <= rec[5]["pc"] <= 15):
        out.append(f"{where}: extra.pc (pipe connections) is a 4-bit mask: {rec!r}")
    elif len(rec) == 6 and "col" in rec[5] and not (_list(rec[5]["col"]) and len(rec[5]["col"]) == 3 and all(_int(v) and 0 <= v <= 255 for v in rec[5]["col"])):
        out.append(f"{where}: extra.col (a painted entity's colour) is [r, g, b] 0-255: {rec!r}")
    elif len(rec) == 6 and "n" in rec[5] and not isinstance(rec[5]["n"], str):
        out.append(f"{where}: extra.n (train stop name) is a string: {rec!r}")
    elif len(rec) == 6 and "rm" in rec[5] and not (_int(rec[5]["rm"]) and rec[5]["rm"] >= 0):
        out.append(f"{where}: extra.rm (what left the remnants) is a prototype id or 0: {rec!r}")
    elif len(rec) == 6 and "co" in rec[5] and rec[5]["co"] not in CLIFF_ORIENTATIONS:
        out.append(f"{where}: extra.co is a cliff orientation like \"west-to-east\": {rec!r}")
    elif len(rec) == 6 and "fa" in rec[5] and not (_int(rec[5]["fa"]) and 1 <= rec[5]["fa"] <= 3):
        out.append(f"{where}: extra.fa (a recipe's fluid in 1 / out 2, Alt-mode's arrows; a drill's fluid box 1) is 1-3: {rec!r}")
    elif len(rec) == 6 and "ai" in rec[5] and not _alt_icon(rec[5]["ai"]):
        out.append(f"{where}: extra.ai (Alt-mode icon) is [icon type, name, more filters?]: {rec!r}")
    elif len(rec) == 6 and "spr" in rec[5] and not _splitter_prio(rec[5]["spr"]):
        out.append(f"{where}: extra.spr (a splitter's priorities) is two of l/n/r, input then output, not \"nn\": {rec!r}")
    elif len(rec) == 6 and "fc" in rec[5] and not _fluid_connections(rec[5]["fc"]):
        out.append(f"{where}: extra.fc (L10) is [[dx, dy, way 0/4/8/12, \"i\"|\"o\"|\"b\", fluid], ...]: {rec!r}")
    elif len(rec) == 6 and "lp" in rec[5] and not (_int(rec[5]["lp"]) and 1 <= rec[5]["lp"] <= 3):
        out.append(f"{where}: extra.lp (lamp power/always-on hint) is 1-3: {rec!r}")
    elif len(rec) == 6 and "lc" in rec[5] and not (_int(rec[5]["lc"]) and 0 <= rec[5]["lc"] <= 0xFFFFFF):
        out.append(f"{where}: extra.lc (lamp colour hint) is 0-0xFFFFFF: {rec!r}")
    elif len(rec) == 6 and "sg" in rec[5] and not (_int(rec[5]["sg"]) and 1 <= rec[5]["sg"] <= 4):
        out.append(f"{where}: extra.sg (rail signal state hint) is 1-4: {rec!r}")
    elif len(rec) == 6 and "el" in rec[5] and rec[5]["el"] != 1:
        out.append(f"{where}: extra.el (a rail signal on elevated rails) is 1: {rec!r}")
    elif len(rec) == 6 and "mi" in rec[5] and rec[5]["mi"] != 1:
        out.append(f"{where}: extra.mi (a flipped inserter, drill, crafting machine or storage tank, B6) is 1: {rec!r}")
    elif len(rec) == 6 and "er" in rec[5] and rec[5]["er"] not in (1, 2, 3):
        out.append(f"{where}: extra.er (a pump's ends joined to elevated rails) is 1 front + 2 back: {rec!r}")
    elif len(rec) == 6 and "wk" in rec[5] and (rec[5]["wk"] != 1 or "gh" not in rec[5]):
        out.append(f"{where}: extra.wk (a ghost whose wreck still lies there) is 1, on ghosts: {rec!r}")
    elif len(rec) == 6 and "tv" in rec[5] and not (_int(rec[5]["tv"]) and 0 <= rec[5]["tv"] < 1 << 21):
        out.append(f"{where}: extra.tv (a tree's look) is a number under 2^21: {rec!r}")
    elif len(rec) == 6 and "op" in rec[5] and not (_int(rec[5]["op"]) and 1 <= rec[5]["op"] <= 11):
        out.append(f"{where}: extra.op (a combinator's operation) is 1-11: {rec!r}")
    elif len(rec) == 6 and "lm" in rec[5] and not (_int(rec[5]["lm"]) and rec[5]["lm"] != 0):
        out.append(f"{where}: extra.lm (a land mine's ticks until it is armed, -1 - those for an enemy's) isn't 0: {rec!r}")
    elif len(rec) == 6 and "dpm" in rec[5] and not _panel_message(rec[5]["dpm"]):
        out.append(f"{where}: extra.dpm (a display panel's message) is [icon type, icon name, text, show 0/1]: {rec!r}")
    return out


WIRE_KINDS = ("w", "r", "g")
# The types with a second wire connector: a combinator's output, a power switch's right side.
TWO_CONNECTORS = ("arithmetic-combinator", "decider-combinator", "selector-combinator", "power-switch")


def wire_ends(extra):
    """A record's wires as [kind, unit at the other end, own, far] (1: the second connector), in list order a kind."""
    ends = {k: [[k, u, 0, 0] for u in _items(extra.get(k, []))] for k in WIRE_KINDS}
    for n in _items(extra.get("wn", [])):
        ends[WIRE_KINDS[n // 4 % 3]][n // 12][2:] = [n & 1, n >> 1 & 1]
    return [e for k in WIRE_KINDS for e in ends[k]]


def wire_extra(ends):
    """The opposite of wire_ends: the record's `w`, `r`, `g` and `wn`, each only when there are any."""
    out, wn = {}, []
    for kind, unit, own, far in ends:
        units = out.setdefault(kind, [])
        if own or far:
            wn.append(len(units) * 12 + WIRE_KINDS.index(kind) * 4 + far * 2 + own)
        units.append(unit)
    if wn:
        out["wn"] = wn
    return out


def _wire_connectors_ok(extra):
    wn = extra["wn"]
    return (_list(wn) and bool(wn) and all(_int(n) and n >= 0 and n % 4 and n // 12 < len(_items(extra.get(WIRE_KINDS[n // 4 % 3], [])))
                                           for n in wn)
            and len({n // 4 for n in wn}) == len(wn))


def _wire_far_ends_ok(extra):
    wf = extra["wf"]
    return (_list(wf) and bool(wf) and len(wf) % 4 == 0 and all(_int(v) for v in wf)
            and all(n >= 0 and n // 3 < len(_items(extra.get(WIRE_KINDS[n % 3], []))) for n in wf[::4])
            and all(p > 0 for p in wf[3::4]))


def _panel_message(v):
    """A display panel's message (display_panel.lua): [icon type, icon name, text, show 0/1], the type and name
    both "" with no icon, never without both an icon and text."""
    return (isinstance(v, list) and len(v) == 4 and all(isinstance(x, str) for x in v[:3]) and v[3] in (0, 1)
            and (v[0] == "") == (v[1] == "") and (v[1] != "" or v[2] != ""))


def _fluid_connections(v):
    """A crafting machine's connections with their fluids (L10): [[dx, dy, way, flow, fluid name or ""], ...]."""
    return isinstance(v, list) and v and all(
        isinstance(c, list) and len(c) == 5 and _num(c[0]) and _num(c[1]) and c[2] in (0, 4, 8, 12)
        and c[3] in ("i", "o", "b") and isinstance(c[4], str) for c in v)


def _splitter_prio(v, none_ok=False):
    """A splitter's priorities for Alt-mode's arrows: input then output side, each l/n/r ("" none)."""
    return isinstance(v, str) and ((none_ok and v == "") or (len(v) == 2 and all(c in "lnr" for c in v) and v != "nn"))


def _alt_icon(v):
    """[icon type, name] or [icon type, name, [more names]]: an Alt-mode icon (issue #9). A constant combinator's can be
    any signal's type."""
    return (isinstance(v, list) and len(v) in (2, 3)
            and v[0] in ("item", "fluid", "recipe", "virtual", "entity", "space-location", "asteroid-chunk", "quality")
            and isinstance(v[1], str) and v[1] != "" and (len(v) == 2 or (_list(v[2]) and all(isinstance(x, str) for x in _items(v[2])))))


# Every pair of different sides, "none" included: 20 orientations.
_SIDES = ("west", "north", "east", "south", "none")
CLIFF_ORIENTATIONS = {f"{a}-to-{b}" for a in _SIDES for b in _SIDES if a != b}


def item_counts_problems(v, where):
    out = []
    if not _list(v):
        return [f"{where}: must be a list of [name, count]: {v!r}"]
    for rec in _items(v):
        if not (isinstance(rec, list) and len(rec) == 2 and isinstance(rec[0], str) and _int(rec[1])):
            out.append(f"{where}: entry must be [name, count]: {rec!r}")
    return out


def slot_list_problems(v, where):
    """[[item, count] or [item, count, quality] or [item, count, quality, freshness] or, for a worn tool,
    [item, count, quality, freshness or -1, durability (0-999)], or 0 for an empty slot, ...]"""
    if not _list(v):
        return [f"{where}: must be a list of slots: {v!r}"]
    out = []
    for slot in _items(v):
        if slot == 0:
            continue
        if not (isinstance(slot, list) and len(slot) in (2, 3, 4, 5) and isinstance(slot[0], str) and _int(slot[1])
                and slot[1] > 0 and (len(slot) == 2 or isinstance(slot[2], str))
                and (len(slot) != 4 or (_int(slot[3]) and 0 <= slot[3] <= 1000))
                and (len(slot) != 5 or (_int(slot[3]) and -1 <= slot[3] <= 1000 and _int(slot[4]) and 0 <= slot[4] < 1000))):
            out.append(f"{where}: slot must be 0 or [item, count, quality?, freshness (0-1000)?] "
                       f"or [item, count, quality, freshness or -1, durability (0-999)]: {slot!r}")
    return out


def _strs(v):
    return _list(v) and all(isinstance(x, str) for x in _items(v))


def amount_list_problems(v, where):
    if not _list(v):
        return [f"{where}: must be a list: {v!r}"]
    return [f"{where}: entry must be [type, name, amount]: {x!r}" for x in _items(v)
            if not (isinstance(x, list) and len(x) == 3 and isinstance(x[0], str) and isinstance(x[1], str) and _num(x[2]))]


def surface_conditions_problems(v, where):
    """A prototype's surface conditions: [[property, min, max], ...], an open side +-1e9."""
    if isinstance(v, list) and v and all(isinstance(c, list) and len(c) == 3 and isinstance(c[0], str) and c[0] and _num(c[1])
                                         and _num(c[2]) and -1e9 <= c[1] <= c[2] <= 1e9 for c in v):
        return []
    return [f"{where}: surface conditions are [[property, min, max], ...], min <= max: {v!r}"]


def recipe_detail_problems(rec):
    if not (isinstance(rec, list) and len(rec) in (10, 11)):
        return [f"rdet: record must have 10 values, or 11 with its products' chances: {rec!r}"]
    name, energy, cats, group, gorder, sub, sorder, order, ings, prods = rec[:10]
    out = []
    if len(rec) > 10 and not _details(rec[10], prods):
        out.append(f"rdet {name}: detail must be [[chance, lowest, highest], ...], one a product: {rec[10]!r}")
    if not (isinstance(name, str) and _num(energy) and _strs(cats) and all(isinstance(x, str) for x in (group, gorder, sub, sorder, order))):
        out.append(f"rdet: bad record {rec!r}")
    return out + amount_list_problems(ings, f"rdet {name} ingredients") + amount_list_problems(prods, f"rdet {name} products")


def _gui_sound(v):
    """A window sound as eprops sends it: [variations' prefix in the player's install, volume x 100]."""
    return (isinstance(v, list) and len(v) == 2 and isinstance(v[0], str) and "/" in v[0] and not v[0].startswith("__")
            and _int(v[1]) and v[1] >= 0)


def eprops_overlay_problems(x):
    """eprops' fifth entry: {ip, id: [x, y], rs, es} inserter vectors and hand speeds, {lr, cr} roboport radii, {mr, vp?}
    mining radius and drop vector, {fb: [[x, y, direction, "i"|"o"|"b"], ...]} fluid connections, fj the same for a tank's or
    valve's pipeline joins (N9, never drawn as arrows), fo: 1
    when those show only while the recipe needs fluid, cw the circuit wire reach, ww a power switch's copper
    wire reach, tb the tiles it needs and keeps off (tile_buildability_rules), ms its own mining sound, ids where
    Alt-mode draws its own icon (icon_draw_specification), isq the rows of its modules, a lab's packs, an ammo
    turret's ammo and a locomotive's fuel (K1, K2),
    rsd its own repair sound (K13), rk a mining drill's resource categories (a list) or a resource's own (a string),
    rr 1: a drill needs a resource under it to be built, hl 1: a resource Factorio marks while a drill that mines it
    is held (L8), rf 1: a resource that needs fluid to be mined (uranium ore); tr, tmr, ttr a turret's range, min range
    and turn range (B2), air a vehicle that flies: take-off speed, full-height speed, height, twin's proto id."""
    if not isinstance(x, dict) or not x:
        return [f"must be a non-empty object: {x!r}"]
    out = []
    vec = lambda v: isinstance(v, list) and len(v) == 2 and all(_num(c) for c in v)
    for k, v in x.items():
        if k in ("ip", "id", "vp"):
            ok = vec(v)
        elif k in ("fo", "rr", "hl", "rf", "tbd"):
            ok = v == 1
        elif k == "rk":
            ok = (isinstance(v, str) and v != "") or (isinstance(v, list) and v and all(isinstance(c, str) and c for c in v))
        elif k in ("lr", "cr", "mr", "cw", "ww"):
            ok = _num(v) and v >= 0
        elif k == "air":
            ok = isinstance(v, list) and len(v) == 4 and all(_num(n) and n >= 0 for n in v) and v[1] >= v[0] and _int(v[3])
        elif k in ("tr", "tmr"):
            ok = _num(v) and v > 0  # B2: a turret's range and min range (tiles)
        elif k == "ttr":
            ok = _num(v) and 0 < v < 1  # B2: the share of a full turn a turret aims over, when not all round
        elif k in ("rs", "es"):
            ok = _num(v) and v > 0  # an inserter's rotation (turns a tick) and extension (tiles a tick) speed
        elif k == "spd":
            ok = _num(v) and v > 0  # worker robot base speed (tiles a tick)
        elif k in ("low", "epm", "ept"):
            ok = _num(v) and v >= 0  # worker robot out-of-energy speed multiplier and energy costs
        elif k in ("fb", "fj"):
            # fb: the connections drawn as arrows; fj: where a tank or valve joins a pipeline (N9), never drawn.
            ok = isinstance(v, list) and all(isinstance(c, list) and len(c) == 4 and _num(c[0]) and _num(c[1]) and _int(c[2])
                                             and c[3] in ("i", "o", "b") for c in v)
        elif k == "hc":
            # Heat connections: [x, y, the way it leaves by].
            ok = (isinstance(v, list) and 0 < len(v) <= 16 and all(isinstance(c, list) and len(c) == 3 and _num(c[0]) and _num(c[1])
                                                                   and c[2] in (0, 4, 8, 12) for c in v))
        elif k in ("ms", "rsd"):
            # J11: its own mining sound, K13: its repair sound, each its variations' prefix in the player's
            # install ("base/sound/x").
            ok = isinstance(v, str) and "/" in v and not v.startswith("__")
        elif k in ("os", "cs", "bd", "md", "rd"):
            # v032-open-sounds: its window's open_sound / close_sound; v032-snd-w3: its build_sound, mined_sound,
            # rotated_sound; each [variations' prefix, volume x 100].
            ok = _gui_sound(v)
        elif k == "vs":
            # v032-snd-w3: a vehicle's [engine start, stop, no fuel, brakes, brake speed x 1000], each sound or 0.
            ok = (isinstance(v, list) and len(v) == 5 and all(e == 0 or _gui_sound(e) for e in v[:4])
                  and _int(v[4]) and v[4] >= 0 and any(e != 0 for e in v[:4]))
        elif k == "ids":
            # icon_draw_specification: [shift x, shift y, scale], only when not the default.
            ok = isinstance(v, list) and len(v) == 3 and all(_num(n) for n in v) and v[2] > 0 and v != [0, 0, 1]
        elif k == "isq":
            # icons_positioning: [[kind, shift x, shift y, scale, icons a row, rows, separation, first row's lift], ...],
            # kind "m" modules, "l" a lab's science packs, "a" an ammo turret's ammo, "f" a locomotive's fuel, "c" a cargo wagon's load.
            ok = isinstance(v, list) and 0 < len(v) <= 4 and all(
                isinstance(c, list) and len(c) == 8 and c[0] in ("m", "l", "a", "f", "c") and all(_num(n) for n in c[1:4]) and c[3] > 0
                and _int(c[4]) and c[4] >= 1 and _int(c[5]) and c[5] >= 1 and _num(c[6]) and c[6] > 0 and _num(c[7]) for c in v)
        elif k == "fg":
            # fast_replaceable_group (build cursor: what a held entity replaces).
            ok = isinstance(v, str) and v != ""
        elif k == "pb":
            # Q18: items_to_place_this[1].name when different from proto.name (e.g. curved/elevated rails -> "rail").
            ok = isinstance(v, str) and v != ""
        elif k == "cb":
            # collision_box [x1, y1, x2, y2] from its centre facing north, when not its selection box.
            ok = isinstance(v, list) and len(v) == 4 and all(_num(n) for n in v) and v[2] > v[0] and v[3] > v[1]
        elif k == "wb":
            # 1: water under it stops it being built (collision_mask has water_tile).
            ok = v == 1
        elif k == "tb":
            # Tile rules: [x1, y1, x2, y2, need, avoid], need / avoid "w" water, "g" ground, "" none.
            ok = isinstance(v, list) and 0 < len(v) <= 8 and all(
                isinstance(c, list) and len(c) == 6 and all(_num(n) for n in c[:4]) and c[4] in ("w", "g", "")
                and c[5] in ("w", "g", "") and (c[4] or c[5]) for c in v)
        else:
            ok = False
        if not ok:
            out.append(f"bad {k}: {v!r}")
    return out


def tech_problems(rec):
    # 8 values from older mods; 14 with effects, levels, the trigger's detail, saved progress and the
    # count formula.
    # 15: whether it is essential (Factorio's "Show only essential technologies").
    # 16: how many effects were left out to keep a giant record sendable.
    if not (isinstance(rec, list) and len(rec) in (8, 14, 15, 16)):
        return [f"techs: record must have 8, 14, 15 or 16 values: {rec!r}"]
    name, order, pre, ings, count, seconds, state, trigger = rec[:8]
    out = []
    if not (isinstance(name, str) and isinstance(order, str) and _strs(pre) and _int(count) and _num(seconds)
            and state in (0, 1, 2) and isinstance(trigger, str)):
        out.append(f"techs: bad record {rec!r}")
    if not _list(ings) or not all(isinstance(x, list) and len(x) == 2 and isinstance(x[0], str) and _num(x[1]) for x in _items(ings)):
        out.append(f"techs: ingredients must be [[name, amount], ...]: {rec!r}")
    if len(rec) == 16 and not (_int(rec[15]) and rec[15] > 0):
        out.append(f"techs: effects left out is a count over 0: {rec!r}")
    if len(rec) >= 15 and rec[14] not in (0, 1):
        out.append(f"techs: essential is 0 or 1: {rec!r}")
    if len(rec) >= 14:
        effects, level, max_level, detail, saved, formula = rec[8:14]
        if not (_list(effects) and all(isinstance(e, list) and len(e) == 3 and isinstance(e[0], str) and isinstance(e[1], str)
                                       and _num(e[2]) for e in _items(effects))):
            out.append(f"techs: effects must be [[type, target, value], ...]: {rec!r}")
        if not (_int(level) and _int(max_level) and (max_level == -1 or max_level >= 1)):
            out.append(f"techs: level and max level (-1 infinite) must be integers: {rec!r}")
        if not (_list(detail) and (len(_items(detail)) == 0 or (len(detail) == 3 and isinstance(detail[0], str)
                                                                and isinstance(detail[1], str) and _num(detail[2])))):
            out.append(f"techs: trigger detail is [] or [type, target, count]: {rec!r}")
        if not (_int(saved) and 0 <= saved <= 1000 and isinstance(formula, str)):
            out.append(f"techs: saved progress (thousandths) and formula: {rec!r}")
    return out


def alert_problems(msg):
    out = []
    if not _list(msg.get("l")):
        return [f"al: l must be a list: {msg.get('l')!r}"]
    for rec in _items(msg.get("l")):
        if not (isinstance(rec, list) and len(rec) == 3 and rec[0] in ALERT_KINDS and _int(rec[1]) and _list(rec[2])):
            out.append(f"al: alert must be [kind, count, entities]: {rec!r}")
            continue
        for e in _items(rec[2]):
            if rec[0] == "custom":  # a speaker's or a mod's (its message may be a LocalisedString), icon, on the map
                icon = e[6] if isinstance(e, list) and len(e) == 8 else None
                if not (isinstance(e, list) and len(e) == 8 and all(_int(v) for v in e[:3]) and isinstance(e[3], str)
                        and _int(e[4]) and isinstance(e[5], (str, list, dict)) and e[7] in (0, 1)
                        and (icon == "" or (isinstance(icon, list) and len(icon) in (2, 3) and all(isinstance(v, str) for v in icon)))):
                    out.append(f"al: custom must be [x, y, surface index, name, unit, message, [type, name, quality?] or \"\", 0/1]: {e!r}")
                continue
            if not (isinstance(e, list) and len(e) in (5, 6) and all(_int(v) for v in e[:3]) and isinstance(e[3], str)
                    and _int(e[4]) and (len(e) == 5 or isinstance(e[5], (str, int)))):
                out.append(f"al: entity must be [x, y, surface index, name, unit, subject?]: {e!r}")
        if len(_items(rec[2])) > rec[1]:
            out.append(f"al: more entities listed than counted: {rec!r}")
    return out


def speaker_problems(msg):
    out = []
    if not _list(msg.get("l")):
        return [f"spks: l must be a list: {msg.get('l')!r}"]
    if "on" in msg and not (_list(msg["on"]) and all(_int(u) for u in _items(msg["on"]))):
        out.append(f"spks: on must be the unit numbers of those that are on: {msg['on']!r}")

    if ("p" in msg or "ps" in msg) and not ("on" in msg and _int(msg.get("p")) and _int(msg.get("ps")) and 1 <= msg["p"] <= msg["ps"]):
        out.append(f"spks: a long `on` comes as part p of ps: {msg!r}")

    def sound(v):
        return isinstance(v, str) and v.endswith((".ogg", ".wav"))
    for r in _items(msg.get("l")):
        n = len(r) if isinstance(r, list) else 0
        if n not in (2, 3, 4, 10) or not all(_int(v) for v in r[:3 if n < 10 else 9]):
            out.append(f"spks: a speaker is [unit, state], with its volume and note, or ten values: {r!r}")
        elif n == 2 and r[1] not in (0, 2):
            out.append(f"spks: one that is off has state 0 or 2: {r!r}")
        elif n in (3, 4) and not (r[1] in (1, 3) and r[2] >= 0 and (n == 3 or sound(r[3]))):
            out.append(f"spks: a change is [unit, 1 or 3, volume x 100, file?]: {r!r}")
        elif n == 10 and not (r[1] in (1, 3) and r[5] in (0, 1, 2) and r[6] >= 1 and r[7] > 0 and r[8] >= 0 and sound(r[9])):
            out.append(f"spks: [unit, 1 or 3, x, y, surface index, mode 0-2, most, reach x 100, volume x 100, file]: {r!r}")
    return out


def overview_problems(msg):
    out = []
    if not (_int(msg.get("m")) and msg["m"] >= 0 and _list(msg.get("l"))):
        return [f"alov: m counts the alerts in no line, l is a list: {msg!r}"]
    for r in _items(msg["l"]):
        custom = isinstance(r, list) and len(r) == 9
        if not (isinstance(r, list) and r and len(r) == (9 if r[0] == "custom" else 7) and r[0] in ALERT_KINDS and all(_int(v) for v in r[1:6])
                and r[2] >= 1 and _list(r[6]) and all(isinstance(p, list) and len(p) == 2 and isinstance(p[0], str) and _int(p[1]) for p in _items(r[6]))
                and (not custom or (isinstance(r[7], (str, list, dict)) and (r[8] == "" or isinstance(r[8], list))))):
            out.append(f"alov: [kind, surface index, count, x, y, unit (0: several), [[name, count], ...], a speaker's message, icon]: {r!r}")
    return out


def _amounts(v):
    return _list(v) and all(isinstance(a, list) and len(a) == 3 and isinstance(a[0], str) and isinstance(a[1], str)
                            and _num(a[2]) for a in _items(v))


def _details(v, of):
    """[[chance, lowest, highest, chance of one more?], ...] beside a list of [type, name, amount] (products.lua detail)."""
    return (_list(v) and len(_items(v)) == len(_items(of))
            and all(isinstance(a, list) and len(a) in (3, 4) and all(_num(n) for n in a) and 0 <= a[0] <= 1 and a[1] <= a[2]
                    and (len(a) == 3 or 0 < a[3] < 1 <= a[2]) for a in _items(v)))


def pedia_problems(msg):
    out = []
    if msg.get("kind") not in PEDIA_KINDS and msg.get("found") != 0:
        out.append(f"pedia: unknown kind {msg.get('kind')!r}")
    if not isinstance(msg.get("name"), str) or msg.get("found") not in (0, 1):
        out.append(f"pedia: name and found (0/1): {msg!r}")
    if "ev" in msg:  # the answer to `live`: no page
        if not (_int(msg["ev"]) and msg["ev"] >= -1) or "d" in msg:
            out.append(f"pedia: ev is an evolution factor in 1/10000 or -1, without d: {msg!r}")
        return out
    d = msg.get("d")
    if not (isinstance(d, dict) or d == []):
        return out + [f"pedia: d must be an object: {d!r}"]
    d = d or {}
    for k in ("made", "used", "recycle", "mined", "recipes", "made_in", "unlocked", "pre", "succ", "items", "cats",
              "can_mine", "tiles", "packs", "fuels", "fcat", "only_recipes", "only_entities", "times"):
        if k in d and not _strs(d[k]):
            out.append(f"pedia: {k} must be a list of names: {d[k]!r}")
    for k in ("ing", "prod", "mine", "rocket"):
        if k in d and not _amounts(d[k]):
            out.append(f"pedia: {k} must be [[type, name, amount], ...]: {d[k]!r}")
    if "dmg" in d and not (_list(d["dmg"]) and all(isinstance(a, list) and len(a) == 2 and isinstance(a[0], str) and _num(a[1]) for a in _items(d["dmg"]))):
        out.append(f"pedia: dmg must be [[damage type, amount], ...]: {d['dmg']!r}")
    for k in ("prod_detail", "mine_detail", "rocket_detail"):
        if k in d and not _details(d[k], d.get(k[:-7], [])):
            out.append(f"pedia: {k} must be [[chance, lowest, highest], ...], one a product: {d[k]!r}")
    for k in ("contains", "asteroids"):
        if k in d and not (_list(d[k]) and all(isinstance(a, list) and len(a) == 2 and a[0] in PEDIA_KINDS and isinstance(a[1], str)
                                               for a in _items(d[k]))):
            out.append(f"pedia: {k} must be [[kind, name], ...]: {d[k]!r}")
    for k in ("from", "to"):
        if k in d and not isinstance(d[k], str):
            out.append(f"pedia: {k} must be a location name: {d[k]!r}")
    if "length" in d and not _num(d["length"]):
        out.append(f"pedia: length must be a number: {d['length']!r}")
    if "spawns" in d and not (_list(d["spawns"]) and all(
            isinstance(s, list) and len(s) == 3 and s[0] in PEDIA_KINDS and isinstance(s[1], str) and _list(s[2])
            and all(isinstance(p, list) and len(p) == 2 and _num(p[0]) and _num(p[1]) for p in _items(s[2]))
            for s in _items(d["spawns"]))):
        out.append(f"pedia: spawns must be [[kind, name, [[distance, probability], ...]], ...]: {d['spawns']!r}")
    tur = d.get("tur")
    if tur is not None:
        if not isinstance(tur, dict):
            out.append(f"pedia: tur must be an object: {tur!r}")
        else:
            for k in ("rate", "minr", "mrange", "dmod"):
                if k in tur and not _num(tur[k]):
                    out.append(f"pedia: tur.{k} must be a number: {tur[k]!r}")
            if "cats" in tur and not _strs(tur["cats"]):
                out.append(f"pedia: tur.cats must be a list of names: {tur['cats']!r}")
            for k in ("dmg", "fluids"):
                if k in tur and not (_list(tur[k]) and all(isinstance(a, list) and len(a) == 2 and isinstance(a[0], str)
                                                             and _num(a[1]) for a in _items(tur[k]))):
                    out.append(f"pedia: tur.{k} must be [[name, number], ...]: {tur[k]!r}")
    if "sc" in d:
        out += surface_conditions_problems(d["sc"], "pedia: sc")
    if "hres" in d and d["hres"] != 1:
        out.append(f"pedia: hres is 1 or left out: {d['hres']!r}")
    for k in ("stack", "fuel", "hp", "energy", "power", "craft", "time", "modules", "level"):
        if k in d and not _num(d[k]):
            out.append(f"pedia: {k} must be a number: {d[k]!r}")
    if "res" in d and not (_list(d["res"]) and all(isinstance(r, list) and len(r) == 3 and isinstance(r[0], str)
                                                    and _num(r[1]) and _num(r[2]) for r in _items(d["res"]))):
        out.append(f"pedia: res must be [[damage type, flat, percent], ...]: {d['res']!r}")
    for k in ("poll", "absorb", "props", "module", "mult"):
        if k in d and not (isinstance(d[k], dict) or d[k] == []):
            out.append(f"pedia: {k} must be an object: {d[k]!r}")
    if "entity" in d:
        out += pedia_problems({"kind": "entity", "name": msg.get("name"), "found": 1, "d": d["entity"]})
    return out


def lnets_problems(msg):
    out = []
    if not _list(msg.get("l")):
        return [f"lnets: l must be a list: {msg.get('l')!r}"]
    for rec in _items(msg.get("l")):
        if not (isinstance(rec, list) and len(rec) == 12 and _int(rec[0]) and _int(rec[1]) and isinstance(rec[2], str)
                and all(isinstance(rec[i], list) and len(rec[i]) == 2 and all(_int(v) for v in rec[i]) for i in (3, 4))
                and all(_int(v) for v in rec[5:11]) and isinstance(rec[11], str)):
            out.append(f"lnets: network must be [id, si, surface, [log], [con], cells, storages, providers, requesters, x, y, name]: {rec!r}")
    return out


def gui_problems(msg):
    out = []
    if not _int(msg.get("u")):
        out.append(f"gui: bad or missing u: {msg.get('u')!r}")
    if msg.get("closed") is True:
        return out
    if "closed" in msg:
        out.append(f"gui: closed must be true when present: {msg['closed']!r}")
    if not _int(msg.get("p")):
        out.append(f"gui: bad or missing p: {msg.get('p')!r}")
    kind = msg.get("kind")
    if kind not in GUI_KINDS:
        out.append(f"gui: unknown kind {kind!r}")
    inv = msg.get("inv")
    if isinstance(inv, dict):
        for role, contents in inv.items():
            if role not in GUI_ROLES:
                out.append(f"gui: unknown inventory role {role!r}")
            out += item_counts_problems(contents, f"gui inv {role}")
    elif inv != []:
        out.append(f"gui: inv must be an object of role -> [[name, count], ...]: {inv!r}")
    slots = msg.get("slots")
    if isinstance(slots, dict):
        for role, lst in slots.items():
            if role not in GUI_ROLES:
                out.append(f"gui: unknown slots role {role!r}")
            out += slot_list_problems(lst, f"gui slots {role}")
    elif "slots" in msg and slots != []:
        out.append(f"gui: slots must be an object of role -> slot list: {slots!r}")
    if "cb" in msg and not isinstance(msg["cb"], dict):
        out.append(f"gui: cb (combinator settings) must be an object: {msg['cb']!r}")
    if "cb" in msg and kind != "combinator":
        out.append(f"gui: only combinators have cb: {msg!r}")
    sig = msg.get("sig")
    if sig is not None:
        out += signals_problems(sig, "gui sig")
        if isinstance(sig, dict) and "out" in sig:
            out += signals_problems(sig["out"], "gui sig.out")
            if kind != "combinator":
                out.append(f"gui: only combinators have sig.out: {sig!r}")
    if "cc" in msg:
        out += circuit_settings_problems(msg["cc"]) if kind != "combinator" else [f"gui: combinators have cb, not cc: {msg!r}"]
    if kind == "combinator" and isinstance(msg.get("cb"), dict) and "sections" in msg["cb"]:
        out += cb_sections_problems(msg["cb"]["sections"])
    if "status" in msg and not isinstance(msg["status"], str):
        out.append(f"gui: status must be a name: {msg['status']!r}")
    if "pw" in msg and not (_int(msg["pw"]) and 0 <= msg["pw"] <= 1000):
        out.append(f"gui: pw must be thousandths: {msg['pw']!r}")
    if "far" in msg and msg["far"] != 1:
        out.append(f"gui: far must be 1 when present: {msg['far']!r}")
    if "mrq" in msg and not (_list(msg["mrq"]) and all(isinstance(v, str) for v in _items(msg["mrq"]))):
        out.append(f"gui: mrq must be each module slot's requested module or '': {msg['mrq']!r}")
    if "irq" in msg:
        if not isinstance(msg["irq"], dict):
            out.append(f"gui: irq must be role -> [[slot, item, count, quality], ...]: {msg['irq']!r}")
        else:
            for r_k, r_v in msg["irq"].items():
                if not isinstance(r_k, str) or not _list(r_v) or not all(
                        isinstance(it, list) and len(it) >= 3 and _int(it[0]) and it[0] >= 1
                        and isinstance(it[1], str) and _int(it[2]) and it[2] >= 1
                        for it in _items(r_v)):
                    out.append(f"gui: irq.{r_k} invalid: {r_v!r}")
    if "rrq" in msg:
        if not isinstance(msg["rrq"], dict):
            out.append(f"gui: rrq must be role -> [[slot, count], ...]: {msg['rrq']!r}")
        else:
            for r_k, r_v in msg["rrq"].items():
                if not isinstance(r_k, str) or not _list(r_v) or not all(
                        isinstance(it, list) and len(it) >= 2 and _int(it[0]) and it[0] >= 1
                        and _int(it[1]) and it[1] >= 1
                        for it in _items(r_v)):
                    out.append(f"gui: rrq.{r_k} invalid: {r_v!r}")
    if "temp" in msg and not _int(msg["temp"]):
        out.append(f"gui: temp must be whole degrees: {msg['temp']!r}")
    if "fb" in msg and not (_list(msg["fb"]) and all(isinstance(b, list) and len(b) == 4 and isinstance(b[0], str)
                                                      and all(_int(v) for v in b[1:]) for b in _items(msg["fb"]))):
        out.append(f"gui: fb must be [[fluid, amount, capacity, temperature], ...]: {msg['fb']!r}")
    if "recipe" in msg and not isinstance(msg["recipe"], str):
        out.append(f"gui: recipe must be a name: {msg['recipe']!r}")
    if "pr" in msg and not (_int(msg["pr"]) and 0 <= msg["pr"] <= 1000):
        out.append(f"gui: pr must be thousandths: {msg['pr']!r}")
    if "ps" in msg and not (_int(msg["ps"]) and msg["ps"] >= 0 and "pr" in msg):
        out.append(f"gui: ps (thousandths of a craft a second, with pr) must be whole and not negative: {msg['ps']!r}")
    if "rl" in msg and not (_list(msg["rl"]) and all(isinstance(v, str) for v in _items(msg["rl"]))):
        out.append(f"gui: rl must be recipe names: {msg['rl']!r}")
    if kind not in ("crafter", "furnace", "silo") and ("recipe" in msg or "pr" in msg):
        out.append(f"gui: only crafters, furnaces and silos have a recipe and progress: {msg!r}")
    out += machine_info_problems(msg, kind)
    if kind != "crafter" and "rl" in msg:
        out.append(f"gui: only crafters have a recipe list: {msg!r}")
    if "tr" in msg:
        out += train_info_problems(msg["tr"]) if kind == "train" else [f"gui: only rolling stock has tr: {msg!r}"]
    out += entity_ui_problems(msg, kind)
    out += space_problems(msg, kind)
    if "ag" in msg and not (isinstance(msg["ag"], dict) and _int(msg["ag"].get("plants")) and _int(msg["ag"].get("ready"))):
        out.append(f"gui: ag (agricultural tower) is {{plants, ready}}: {msg['ag']!r}")
    if "lg" in msg:
        out += logistics_problems(msg["lg"]) if kind in ("container", "roboport", "vehicle") else [f"gui: only logistic chests, roboports and vehicles have lg: {msg!r}"]
    if "stop" in msg:
        stop = msg["stop"]
        if kind != "stop":
            out.append(f"gui: only train stops have stop: {msg!r}")
        elif not (isinstance(stop, dict) and isinstance(stop.get("name"), str) and _int(stop.get("limit"))
                  and stop["limit"] >= -1 and _int(stop.get("count"))):
            out.append(f"gui: stop must be {{name, limit (-1 none), count}}: {stop!r}")
        else:
            if "pri" in stop and not (_int(stop["pri"]) and 0 <= stop["pri"] <= 255):
                out.append(f"gui: stop.pri is 0-255: {stop!r}")
            if "train" in stop and not _int(stop["train"]):
                out.append(f"gui: stop.train is a train id or 0: {stop!r}")
            if "named" in stop and not (_int(stop["named"]) and stop["named"] >= 1):
                out.append(f"gui: stop.named counts the stops with this name (this one too): {stop!r}")
            if "trs" in stop and not (_list(stop["trs"]) and all(
                    isinstance(t, list) and len(t) in (4, 6) and _int(t[0]) and isinstance(t[1], str) and t[2] in (0, 1) and _int(t[3])
                    and (len(t) == 4 or (_int(t[4]) and t[4] >= -1 and isinstance(t[5], str)))
                    for t in _items(stop["trs"]))):
                out.append(f"gui: stop.trs is [[train id, state, heading here, front unit, tiles left (-1 none), its stop], ...]: {stop!r}")
            cb = stop.get("cb")
            if cb is not None:
                flags = ("wired", "en", "send", "read", "stopped", "limit", "count", "pri")
                if not (isinstance(cb, dict) and all(cb.get(f) in (0, 1) for f in flags)):
                    out.append(f"gui: stop.cb needs 0/1 for {flags}: {cb!r}")
                elif not all(isinstance(cb[k], dict) and isinstance(cb[k].get("name"), str) and isinstance(cb[k].get("quality", ""), str)
                             for k in ("stopped_sig", "limit_sig", "count_sig", "pri_sig") if k in cb):
                    out.append(f"gui: stop.cb signals are {{type, name, quality?}}: {cb!r}")
    return out


def signal_id_ok(v):
    """A SignalID on the wire: {type, name, quality?}, or {} for none."""
    if v == []:  # an empty Lua table, as some JSON writers put it
        return True
    return isinstance(v, dict) and (v == {} or (isinstance(v.get("type"), str) and isinstance(v.get("name"), str)
                                                and isinstance(v.get("quality", ""), str)))


def hover_signals_ok(v):
    """A hinfo summary's `sg`: {field: [type, quality? (not normal)]} for the signals named in it, a list of them for `s`."""
    def kind(k):
        return (_list(k) and len(k) in (1, 2) and k[0] in SIGNAL_TYPES
                and (len(k) == 1 or isinstance(k[1], str) and k[1] not in ("", "normal")))
    sg = v.get("sg")
    if sg is None:
        return True
    if not (isinstance(sg, dict) and sg and set(sg) <= {"s1", "s2", "out", "o", "icon", "s"} and set(sg) <= set(v)):
        return False
    return all(_list(k) and len(k) == len(v["s"]) and all(kind(r) for r in k) if f == "s" else kind(k) for f, k in sg.items())


def condition_ok(c):
    """A circuit condition: {comparator, first_signal?, second_signal? | constant, ful? (0/1)}."""
    return (isinstance(c, dict) and c.get("comparator") in ("<", ">", "=", "\u2265", "\u2264", "\u2260", ">=", "<=", "!=")
            and all(signal_id_ok(c[k]) for k in ("first_signal", "second_signal") if k in c)
            and ("second_signal" in c or _int(c.get("constant", 0))) and c.get("ful", 0) in (0, 1))


def signals_problems(sig, where):
    if not (isinstance(sig, dict) and all(
            _list(sig.get(w, [])) and all(isinstance(x, list) and len(x) in (3, 4) and isinstance(x[0], str) and isinstance(x[1], str) and _int(x[2])
                                          and (len(x) == 3 or (isinstance(x[3], str) and x[3] not in ("", "normal")))
                                          for x in _items(sig.get(w, []))) for w in ("r", "g"))):
        return [f"{where}: must be {{r, g: [[type, name, count, quality?], ...], ri?, gi?}}: {sig!r}"]
    if not all(_int(sig[k]) and sig[k] > 0 for k in ("ri", "gi") if k in sig):
        return [f"{where}: ri and gi are network ids: {sig!r}"]
    return []


CC_FIELD_KINDS = {"b": lambda v: v in (0, 1), "s": signal_id_ok, "c": condition_ok, "e": lambda v: isinstance(v, str)}
# circuit_settings.lua's fields by kind (b: 0/1, s: signal, c: condition, e: enum name).
CC_SIGNAL_SUFFIX = ("_signal",)


def circuit_settings_problems(cc):
    """gui.cc: {o, w, ln?, nets: {r, g}, f: {field: value}} (circuit_settings.lua)."""
    if not (isinstance(cc, dict) and isinstance(cc.get("o"), str) and cc.get("w") in (0, 1) and cc.get("ln", 0) in (0, 1)
            and isinstance(cc.get("nets"), dict) and all(_int(cc["nets"].get(k)) for k in ("r", "g"))
            and isinstance(cc.get("f"), (dict, list)) and (cc["f"] == [] or isinstance(cc["f"], dict))):
        return [f"gui: cc must be {{o, w, ln?, nets: {{r, g}}, f}}: {cc!r}"]
    out = []
    for k, v in (cc["f"] if isinstance(cc["f"], dict) else {}).items():
        if k in ("input_networks", "output_networks"):  # 2.1.7's wire choice per section
            ok = isinstance(v, dict) and v.get("red") in (0, 1) and v.get("green") in (0, 1)
        elif k.endswith("_condition") and k != "circuit_condition_enabled" and not k.startswith("enable_"):
            ok = condition_ok(v)
        elif k.endswith(CC_SIGNAL_SUFFIX) and k not in ("close_signal", "read_signal"):
            ok = signal_id_ok(v)
        elif k.endswith("_mode") or k == "mode" or k == "circuit_exclusive_mode_of_operation":
            ok = isinstance(v, str)
        else:
            ok = v in (0, 1)
        if not ok:
            out.append(f"gui: cc.f.{k} has a bad value: {v!r}")
    return out


def cb_sections_problems(sections):
    """A constant combinator's cb.sections: [{g (group), on (0/1), m (multiplier), s: [[type, name, count, quality?], ...]}]."""
    if not _list(sections):
        return [f"gui: cb.sections must be a list: {sections!r}"]
    out = []
    for sec in _items(sections):
        if not (isinstance(sec, dict) and isinstance(sec.get("g"), str) and sec.get("on") in (0, 1) and _num(sec.get("m"))
                and _list(sec.get("s")) and all(isinstance(x, list) and len(x) in (3, 4) and isinstance(x[0], str)
                                                and isinstance(x[1], str) and _int(x[2]) for x in _items(sec.get("s")))):
            out.append(f"gui: cb section must be {{g, on, m, s}}: {sec!r}")
    return out


def corpse_window(x, y):
    """The `u` of a character's corpse's window, which has no unit number: from its place in 1/256 tiles
    (corpses.lua window_id, player_input.gd corpse_window)."""
    return 2 ** 41 + (x * 40503 + y) % 2 ** 31


def infinity_filter_ok(f):
    """One filter of an infinity chest: [slot, item (or "" to clear it, in a command), count, mode, quality?]."""
    return (isinstance(f, list) and len(f) in (4, 5) and _int(f[0]) and f[0] >= 1 and isinstance(f[1], str) and _int(f[2])
            and f[2] >= 0 and f[3] in INFINITY_MODES and (len(f) == 4 or isinstance(f[4], str)))


def editor_problems(where, msg):
    """What `gui` and `set_editor_entity` say the same way: ipf, link, and the energy numbers (in `eei` / as they are)."""
    out = []
    ipf = msg.get("ipf")
    if ipf not in (None, [], {}) and not (
            isinstance(ipf, list) and len(ipf) in (3, 4) and isinstance(ipf[0], str) and _num(ipf[1]) and 0 <= ipf[1] <= 100
            and ipf[2] in INFINITY_MODES + ("add", "remove") and (len(ipf) == 3 or _num(ipf[3]))):
        out.append(f"{where}: ipf must be [fluid, percent, mode, temperature]: {ipf!r}")
    if "link" in msg and not (_int(msg["link"]) and 0 <= msg["link"] <= 4294967295):
        out.append(f"{where}: link is a whole number 0..4294967295: {msg['link']!r}")
    energy = msg.get("eei") if where == "gui" else msg
    for k in ("prod", "use", "buf"):
        if isinstance(energy, dict) and k in energy and not (_num(energy[k]) and energy[k] >= 0):
            out.append(f"{where}: {k} is a number from 0 up: {energy[k]!r}")
    return out


def entity_ui_problems(msg, kind):
    """The fields entity_ui.lua adds to `gui` (inserters, splitters, chests' bars...)."""
    out = []
    owners = {"ins": "inserter", "spl": "splitter", "sw": "switch", "rk": "silo", "dp": "panel", "desc": "combinator",
              "guns": "vehicle", "veh": "vehicle", "ldr": "loader", "inf": "container", "link": "container"}
    for field, owner in owners.items():
        if field in msg and kind != owner:
            out.append(f"gui: only {owner} screens have {field}: {msg!r}")
    if "bar" in msg and kind not in ("container", "train", "collector"):
        out.append(f"gui: only chests, cargo wagons, and asteroid collectors have bar: {msg!r}")
    if "wfl" in msg:  # slot filters: a wagon's cargo's, a vehicle's trunk's
        if kind not in ("train", "vehicle"):
            out.append(f"gui: only wagons and vehicles have wfl: {msg!r}")
        if not (_list(msg["wfl"]) and all(isinstance(f, list) and len(f) == 2 and _int(f[0]) and f[0] >= 1 and isinstance(f[1], str) and f[1]
                                          for f in _items(msg["wfl"]))):
            out.append(f"gui: wfl must be [[slot, item], ...]: {msg['wfl']!r}")
    if "desc" in msg and not isinstance(msg["desc"], str):
        out.append(f"gui: desc (a combinator's description) is a string: {msg['desc']!r}")
    if "ru" in msg and not (_list(msg["ru"]) and all(isinstance(r, str) for r in _items(msg["ru"]))):
        out.append(f"gui: ru (uncraftable recipes) are recipe names: {msg['ru']!r}")
    if "rnq" in msg and not (_list(msg["rnq"]) and all(isinstance(r, str) for r in _items(msg["rnq"]))):
        out.append(f"gui: rnq (no-quality recipes) are recipe names: {msg['rnq']!r}")
    if "hp" in msg and not (isinstance(msg["hp"], list) and len(msg["hp"]) == 2 and all(_int(v) and v >= 0 for v in msg["hp"])):
        out.append(f"gui: hp must be [hp, max_hp]: {msg['hp']!r}")
    if "lgd" in msg and msg["lgd"] != [] and not (isinstance(msg["lgd"], dict) and all(
            isinstance(k, str) and isinstance(v, list) and len(v) == 2 and _int(v[0]) and v[0] >= 0
            and _list(v[1]) and all(isinstance(ic, str) for ic in _items(v[1]))
            for k, v in msg["lgd"].items())):
        out.append(f"gui: lgd must be {{group: [count, [item, ...]]}}: {msg['lgd']!r}")
    if "guns" in msg and not (_list(msg["guns"]) and all(isinstance(g, str) for g in _items(msg["guns"]))):
        out.append(f"gui: guns are gun item names: {msg['guns']!r}")
    if "bu" in msg and not (_int(msg["bu"]) and 0 <= msg["bu"] <= 1000):
        out.append(f"gui: bu (burning fuel left) is thousandths: {msg['bu']!r}")
    if "ao" in msg and msg["ao"] not in (0, 1):
        out.append(f"gui: ao (a lamp's always on) is 0 or 1: {msg['ao']!r}")
    ins = msg.get("ins")
    if ins is not None and not (isinstance(ins, dict) and _int(ins.get("n")) and _list(ins.get("f", []))
                                and len(_items(ins.get("f", []))) == ins["n"] and all(isinstance(v, str) for v in _items(ins.get("f", [])))
                                and _int(ins.get("st")) and _int(ins.get("max"))
                                and (ins["n"] == 0 or (ins.get("use") in (0, 1) and ins.get("m") in ("whitelist", "blacklist")))):
        out.append(f"gui: ins must be {{n, f: [item or \"\"] * n, st, max, use?, m?}}: {ins!r}")
    if ins is not None and isinstance(ins, dict) and ins.get("sp", "none") not in ("none", "fresh-first", "spoiled-first"):
        out.append(f"gui: ins.sp is a spoil priority: {ins!r}")
    if ins is not None and isinstance(ins, dict) and "h" in ins and not (
            isinstance(ins["h"], list) and len(ins["h"]) == 2 and isinstance(ins["h"][0], str) and _int(ins["h"][1])):
        out.append(f"gui: ins.h (the hand) is [item, count]: {ins!r}")
    spl = msg.get("spl")
    if spl is not None and not (isinstance(spl, dict) and spl.get("i") in PRIORITIES and spl.get("o") in PRIORITIES
                                and isinstance(spl.get("f"), str)):
        out.append(f"gui: spl must be {{i, o: left|none|right, f: item or \"\"}}: {spl!r}")
    ldr = msg.get("ldr")
    if ldr is not None and not (isinstance(ldr, dict) and _int(ldr.get("n")) and ldr["n"] > 0 and ldr.get("m") in LOADER_MODES
                                and all(isinstance(ldr.get(k, []), list) and len(ldr.get(k, [""] * ldr["n"])) == ldr["n"]
                                        and all(isinstance(v, str) for v in ldr.get(k, [])) for k in ("f", "q")) and "f" in ldr):
        out.append(f"gui: ldr must be {{n, f: [item or \"\"] * n, q?: [quality or \"\"] * n, m: none|whitelist|blacklist}}: {ldr!r}")
    out += editor_problems("gui", msg)
    inf = msg.get("inf")
    if inf is not None and not (isinstance(inf, dict) and inf.get("rm") in (0, 1) and _list(inf.get("f"))
                                and all(infinity_filter_ok(f) and f[1] for f in _items(inf["f"]))):
        out.append(f"gui: inf must be {{f: [[slot, item, count, mode, quality?], ...], rm}}: {inf!r}")
    if "eei" in msg and not (isinstance(msg["eei"], dict) and set(msg["eei"]) == {"prod", "use", "buf"}):
        out.append(f"gui: eei must be {{prod, use, buf}}: {msg['eei']!r}")
    if "sw" in msg and msg["sw"] not in (0, 1):
        out.append(f"gui: sw must be 0 or 1: {msg['sw']!r}")
    rk = msg.get("rk")
    if rk is not None and not (isinstance(rk, dict) and _int(rk.get("parts")) and _int(rk.get("need"))):
        out.append(f"gui: rk must be {{parts, need}}: {rk!r}")
    elif rk is not None and not (isinstance(rk.get("st", ""), str) and rk.get("auto", 0) in (0, 1)
                                 and rk.get("pf", 0) in (0, 1) and _list(rk.get("to", []))
                                 and all(isinstance(t, list) and len(t) == 3 and _int(t[0]) and isinstance(t[1], str)
                                         and t[2] in PLATFORM_STATES for t in _items(rk.get("to", [])))):
        out.append(f"gui: rk.st is a status name, auto 0/1, pf 0/1 (or left out), to [[platform, name, state], ...]: {rk!r}")
    if isinstance(rk, dict) and not (rk.get("pl", 0) in (0, 1) and rk.get("tl", 1) == 1):
        out.append(f"gui: rk.pl is 0 or 1, rk.tl only sent as 1: {rk!r}")
    dp = msg.get("dp")
    if dp is not None and not (isinstance(dp, dict) and isinstance(dp.get("text"), str)
                               and signal_id_ok(dp.get("icon", {})) and dp.get("show", 0) in (0, 1) and dp.get("chart", 0) in (0, 1)
                               and _list(dp.get("msgs", [])) and all(isinstance(m, dict) and isinstance(m.get("text"), str)
                                                                    and signal_id_ok(m.get("icon")) and condition_ok(m.get("cond"))
                                                                    for m in _items(dp.get("msgs", [])))):
        out.append(f"gui: dp must be {{text, icon?, show?, chart?, msgs?: [{{text, icon, cond}}]}}: {dp!r}")
    # `col` is a lamp's or train stop's colour, except on an asteroid collector (space_problems).
    if "col" in msg and msg.get("kind") != "collector" and not (isinstance(msg["col"], list) and len(msg["col"]) == 3 and all(_int(v) and 0 <= v <= 255 for v in msg["col"])):
        out.append(f"gui: col must be [r, g, b] in 0-255: {msg['col']!r}")
    veh = msg.get("veh")
    if veh is not None and not (isinstance(veh, dict) and veh.get("grid") in (0, 1) and isinstance(veh.get("lbl", ""), str)
                                and (veh.get("at") is None or (isinstance(veh["at"], list) and len(veh["at"]) == 2
                                                               and all(v in (0, 1) for v in veh["at"])))):
        out.append(f"gui: veh must be {{grid 0/1, lbl?, at?: [without gunner, with gunner] 0/1}}: {veh!r}")
    if "art" in msg and msg["art"] not in (0, 1):
        out.append(f"gui: art (artillery auto targeting) is 0 or 1: {msg['art']!r}")
    pl = msg.get("pl")
    if pl is not None and not (isinstance(pl, list) and len(pl) == 3 and isinstance(pl[0], str) and _int(pl[1]) and _int(pl[2])):
        out.append(f"gui: pl (pipeline contents) is [fluid or \"\", amount, capacity]: {pl!r}")
    if "pf" in msg and not isinstance(msg["pf"], str):
        out.append(f"gui: pf (pump filter) is a fluid name or \"\": {msg['pf']!r}")
    tgt = msg.get("tgt")
    if tgt is not None and not (kind == "turret" and isinstance(tgt, dict) and _list(tgt.get("l"))
                                and all(isinstance(v, str) for v in _items(tgt.get("l"))) and tgt.get("ign") in (0, 1)):
        out.append(f"gui: tgt must be {{l: [entity names], ign}} on a turret: {tgt!r}")
    spk = msg.get("spk")
    if spk is not None:
        al = spk.get("al") if isinstance(spk, dict) else None
        if not (isinstance(spk, dict) and _num(spk.get("vol")) and spk.get("mode") in ("local", "surface", "global")
                and all(spk.get(k) in (0, 1) for k in ("poly", "vctl", "pitch", "stop")) and signal_id_ok(spk.get("vsig"))
                and _int(spk.get("inst")) and _int(spk.get("note")) and isinstance(al, dict)
                and all(al.get(k) in (0, 1) for k in ("show", "map")) and signal_id_ok(al.get("icon")) and isinstance(al.get("msg"), str)
                and _list(spk.get("il")) and all(isinstance(i, list) and len(i) == 2 and isinstance(i[0], str) and _list(i[1])
                                                  for i in _items(spk.get("il")))):
            out.append(f"gui: spk must be {{vol, mode, poly, vctl, vsig, inst, note, pitch, stop, al, il}}: {spk!r}")
    if "bar" in msg and not (_int(msg["bar"]) and msg["bar"] >= 0):
        out.append(f"gui: bar must be the usable slot count: {msg['bar']!r}")
    if "gh" in msg and msg["gh"] not in (0, 1):
        out.append(f"gui: gh must be 0 or 1: {msg['gh']!r}")
    if "bl" in msg:
        bl = msg["bl"]
        if not (isinstance(bl, list) and len(bl) == 2 and all(
                _list(lane) and all(isinstance(it, dict) and isinstance(it.get("name"), str)
                                    and _int(it.get("count")) and isinstance(it.get("quality", ""), str)
                                    for it in _items(lane)) for lane in bl)):
            out.append(f"gui: bl must be [lane1, lane2] of {{name, count, quality?}}: {bl!r}")
    return out



def _amounts_ok(v):
    return _list(v) and all(isinstance(x, list) and len(x) == 3 and x[0] in ("item", "fluid", "research-progress")
                            and isinstance(x[1], str) and _num(x[2]) for x in _items(v))


def _transfers_problems(v, where):
    if not (_list(v) and all(
            isinstance(r, list) and len(r) in (2, 3) and isinstance(r[0], str) and _int(r[1]) and r[1] >= 0
            and (len(r) == 2 or isinstance(r[2], str)) for r in _items(v))):
        return [f"{where}: transfers must be [[item, count, quality?], ...]: {v!r}"]
    return []


def machine_info_problems(msg, kind):
    """machine_info.lua's fields of a gui message (production windows)."""
    out = []
    rd = msg.get("rd")
    if rd is not None:
        if not (isinstance(rd, dict) and _amounts_ok(rd.get("i", [])) and _amounts_ok(rd.get("o", [])) and _num(rd.get("e", 0))):
            out.append(f"gui: rd is {{i: [[type, name, amount]], o: [...], e: seconds}}: {rd!r}")
        elif "od" in rd and not _details(rd["od"], rd.get("o", [])):
            out.append(f"gui: rd.od is [[chance, lowest, highest], ...], one a product: {rd['od']!r}")
        if kind not in ("crafter", "furnace", "silo"):
            out.append(f"gui: only crafters, furnaces and silos have rd: {msg!r}")
    if "fixed" in msg and not (msg["fixed"] == 1 and kind == "crafter"):
        out.append(f"gui: fixed is 1 on a crafter with a fixed recipe: {msg['fixed']!r}")
    if "rp" in msg and not (isinstance(msg["rp"], str) and kind == "furnace"):
        out.append(f"gui: rp is a furnace's previous recipe: {msg['rp']!r}")
    for k in ("bp", "bn", "mp"):
        if k in msg and not (_int(msg[k]) and 0 <= msg[k] <= 1000):
            out.append(f"gui: {k} must be thousandths: {msg[k]!r}")
    for k in ("pb", "mr", "tc"):
        if k in msg and not _int(msg[k]):
            out.append(f"gui: {k} must be an integer: {msg[k]!r}")
    if "tmax" in msg and not _num(msg["tmax"]):
        out.append(f"gui: tmax must be degrees: {msg['tmax']!r}")
    if "mt" in msg and not isinstance(msg["mt"], str):
        out.append(f"gui: mt must be a resource name: {msg['mt']!r}")
    if "rw" in msg and not (isinstance(msg["rw"], list) and len(msg["rw"]) == 2 and all(_int(v) and v >= 0 for v in msg["rw"])
                            and kind == "silo"):
        out.append(f"gui: rw is a silo's [grams in the rocket, grams it lifts]: {msg['rw']!r}")
    if "ld" in msg and not (_list(msg["ld"]) and all(isinstance(r, list) and len(r) == 2 and _int(r[0]) and _int(r[1])
                                                    and 0 <= r[1] <= 1000 for r in _items(msg["ld"]))):
        out.append(f"gui: ld is [[slot, thousandths], ...]: {msg['ld']!r}")
    if "lgs" in msg and not (_list(msg["lgs"]) and all(isinstance(v, str) for v in _items(msg["lgs"]))):
        out.append(f"gui: lgs must be logistic group names: {msg['lgs']!r}")
    if "li" in msg and not (_list(msg["li"]) and all(isinstance(v, str) for v in _items(msg["li"]))):
        out.append(f"gui: li must be item names: {msg['li']!r}")
    rg = msg.get("rg")
    if rg is not None:
        if not (_list(rg) and all(isinstance(r, list) and len(r) == 4 and all(isinstance(v, str) for v in r) for r in _items(rg))):
            out.append(f"gui: rg is [[group, group order, subgroup key, order], ...]: {rg!r}")
        elif len(_items(rg)) != len(_items(msg.get("rl", []))):
            out.append(f"gui: rg must match rl: {msg!r}")
    lc = msg.get("lc")
    if lc is not None:
        if not (isinstance(lc, dict) and lc.get("tu") in (0, 1) and lc.get("rb", 0) in (0, 1)
                and lc.get("on", 0) in (0, 1) and lc.get("mv", 0) in (0, 1)
                and lc.get("no_tu", 0) in (0, 1) and lc.get("in_net", 0) in (0, 1)):
            out.append(f"gui: lc is {{tu, rb?, on?, mv?, no_tu?, in_net?, del?, pick?, sec}}: {lc!r}")
        else:
            out += sections_problems(lc.get("sec", []), "gui lc.sec")
            if "del" in lc:
                out += _transfers_problems(lc["del"], "gui lc.del")
            if "pick" in lc:
                out += _transfers_problems(lc["pick"], "gui lc.pick")
    return out

def sections_problems(v, where):
    """Logistic sections (space.lua): [{i, g, on, m, man, n?, f: [[item, quality, min, max, from, mdc, cmp?]]}]"""
    if not _list(v):
        return [f"{where}: sections must be a list: {v!r}"]
    out = []
    for sec in _items(v):
        if not (isinstance(sec, dict) and _int(sec.get("i")) and isinstance(sec.get("g"), str) and sec.get("on") in (0, 1)
                and _num(sec.get("m")) and sec.get("man") in (0, 1) and _list(sec.get("f"))):
            out.append(f"{where}: a section is {{i, g, on, m, man, n?, f}}: {sec!r}")
            continue
        if "n" in sec and not (_int(sec["n"]) and sec["n"] >= len(_items(sec["f"]))):
            out.append(f"{where}: n is how many requests the section holds, the shown ones among them: {sec['n']!r}")
        for f in _items(sec["f"]):
            if not (isinstance(f, list) and len(f) in (6, 7) and isinstance(f[0], str) and isinstance(f[1], str) and _int(f[2])
                    and _int(f[3]) and f[3] >= -1 and isinstance(f[4], str) and _int(f[5]) and f[5] >= -1
                    and (len(f) == 6 or f[6] in QUALITY_COMPARATORS)):
                out.append(f"{where}: a filter is [item, quality, min, max (-1), import from, min delivery (-1), cmp?]: {f!r}")
    return out


def space_problems(msg, kind):
    """The fields space.lua adds to `gui`: hub, pad, col, eff, rq, ql."""
    out = []
    owners = {"hub": "hub", "pad": "pad", "col": "collector"}
    for field, owner in owners.items():
        if field in msg and kind != owner and not (field == "col" and isinstance(msg[field], list)):
            out.append(f"gui: only {owner} screens have {field}: {msg!r}")
    hub = msg.get("hub")
    if hub is not None:
        if not (isinstance(hub, dict) and _int(hub.get("i")) and isinstance(hub.get("n"), str) and hub.get("st") in PLATFORM_STATES
                and hub.get("pa") in (0, 1) and _num(hub.get("sp")) and _int(hub.get("w")) and hub.get("prov") in (0, 1)
                and isinstance(hub.get("th"), list) and len(hub["th"]) == 2 and all(_int(v) for v in hub["th"])
                and _strs(hub.get("dest"))):
            out.append(f"gui: hub needs i, n, st, pa, sp, w, th [count, working], prov, dest: {hub!r}")
        else:
            if not all(isinstance(f, list) and len(f) == 3 and isinstance(f[0], str) and _int(f[1]) and _int(f[2])
                       for f in _items(hub.get("fuel", []))):
                out.append(f"gui: hub.fuel is [[fluid, amount, capacity], ...]: {hub!r}")
            if "ints" in hub and not _strs(hub["ints"]):
                out.append(f"gui: hub.ints must be the force's platform interrupt names: {hub['ints']!r}")
            sched = hub.get("sched")
            if sched is not None:
                if not (isinstance(sched, dict) and _int(sched.get("current")) and _list(sched.get("records"))):
                    out.append(f"gui: hub.sched is {{current, records, group, interrupts}}: {sched!r}")
                else:
                    for rec in _items(sched.get("records")):
                        out += [f"gui: hub.sched: {p}" for p in schedule_record_problems(rec)]
            if "sec" in hub:
                out += sections_problems(hub["sec"], "gui hub.sec")
            if ("from" in hub) != ("to" in hub):
                out.append(f"gui: hub from and to come together: {hub!r}")
    pad = msg.get("pad")
    if pad is not None:
        if not isinstance(pad, dict):
            out.append(f"gui: pad must be an object: {pad!r}")
        else:
            if "sec" in pad:
                out += sections_problems(pad["sec"], "gui pad.sec")
            cb = pad.get("cb")
            if cb is not None and not (isinstance(cb, dict) and all(cb.get(k) in (0, 1) for k in ("read", "req", "empty"))):
                out.append(f"gui: pad.cb is {{read, req, empty}} (0/1): {cb!r}")
    col = msg.get("col") if kind == "collector" else None
    if col is not None and not (isinstance(col, dict) and _int(col.get("n")) and _strs(col.get("f"))
                                and len(_items(col.get("f"))) == col["n"]):
        out.append(f"gui: col is {{n, f: [chunk or \"\"] * n}}: {col!r}")
    eff = msg.get("eff")
    if eff is not None and not (isinstance(eff, dict) and all(k in ("sp", "pr", "co", "po", "q") and _int(v) for k, v in eff.items())):
        out.append(f"gui: eff is {{sp, pr, co, po, q}} in thousandths: {eff!r}")
    if "rq" in msg and not (isinstance(msg["rq"], str) and kind in ("crafter", "furnace")):
        out.append(f"gui: rq (recipe quality) is a name on crafters and furnaces: {msg!r}")
    if "ql" in msg and not (_strs(msg["ql"]) and _items(msg["ql"])[:1] == ["normal"]):
        out.append(f"gui: ql is the unlocked qualities, normal first: {msg['ql']!r}")
    return out


def requests_problems(v, where):
    if not _list(v):
        return [f"{where}: requests must be a list: {v!r}"]
    out = []
    for r in _items(v):
        if not (isinstance(r, list) and len(r) in (3, 4, 5) and isinstance(r[0], str) and _int(r[1]) and r[1] >= 0
                and _int(r[2]) and r[2] >= -1 and (len(r) < 4 or isinstance(r[3], str))
                and (len(r) < 5 or r[4] in QUALITY_COMPARATORS)):
            out.append(f"{where}: request must be [item, min, max (-1 none), quality?, cmp?]: {r!r}")
    return out


def network_problems(net, where):
    if not (isinstance(net, dict) and _int(net.get("id")) and all(
            isinstance(net.get(k), list) and len(net[k]) == 2 and all(_int(v) for v in net[k]) for k in ("log", "con"))):
        return [f"{where}: a network is {{id, log: [available, all], con: [available, all], items?}}: {net!r}"]
    if "items" in net and not (_list(net["items"]) and all(
            isinstance(r, list) and len(r) in (2, 3) and isinstance(r[0], str) and _int(r[1]) for r in _items(net["items"]))):
        return [f"{where}: items must be [[item, count, quality?], ...]: {net['items']!r}"]
    if "members" in net and not (_list(net["members"]) and all(
            isinstance(r, list) and len(r) == 2 and isinstance(r[0], str) and _int(r[1]) and r[1] >= 0 for r in _items(net["members"]))):
        return [f"{where}: members must be [[proto, count], ...]: {net['members']!r}"]
    if "req" in net and not (_list(net["req"]) and all(
            isinstance(r, list) and len(r) in (3, 4) and isinstance(r[0], str) and _int(r[1]) and _int(r[2])
            and (len(r) == 3 or isinstance(r[3], str)) for r in _items(net["req"]))):
        return [f"{where}: req must be [[item, requested, missing, quality?], ...]: {net['req']!r}"]
    if "transit" in net:
        out = _transfers_problems(net["transit"], f"{where}.transit")
        if out:
            return out
    if "ch" in net and not (isinstance(net["ch"], list) and len(net["ch"]) == 2 and all(_int(v) and v >= 0 for v in net["ch"])):
        return [f"{where}: ch must be [charging, to_charge]: {net['ch']!r}"]
    return []


def logistics_problems(lg):
    if not (isinstance(lg, dict) and lg.get("mode") in LOGISTIC_MODES):
        return [f"gui: lg must have a logistic mode: {lg!r}"]
    out = []
    if "requests" in lg:
        out += requests_problems(lg["requests"], "gui lg")
    if "filter" in lg and not isinstance(lg["filter"], str):
        out.append(f"gui: lg.filter is an item name or \"\": {lg!r}")
    if "filter_q" in lg and not isinstance(lg["filter_q"], str):
        out.append(f"gui: lg.filter_q is a quality name: {lg!r}")
    if "cell" in lg:
        cell = lg["cell"]
        if not (isinstance(cell, dict) and all(cell.get(k) is None or (_int(cell[k]) and cell[k] >= 0) for k in ("sl", "sc", "ch", "tc"))):
            out.append(f"gui: lg.cell is {{sl, sc, ch, tc}}: {cell!r}")
    if "net" in lg:
        out += network_problems(lg["net"], "gui lg.net")
    return out


def schedule_record_problems(rec):
    if not isinstance(rec, dict):
        return [f"schedule record must be an object: {rec!r}"]
    out = []
    if not (isinstance(rec.get("station"), str) or (isinstance(rec.get("rail"), list) and len(rec["rail"]) == 2
                                                    and all(_int(v) for v in rec["rail"]))):
        out.append(f"schedule record needs a station or a rail [x, y]: {rec!r}")
    if not all(isinstance(rec.get(k, False), bool) for k in ("allows_unloading", "temporary", "created_by_interrupt")):
        out.append(f"schedule record: allows_unloading, temporary and created_by_interrupt are booleans: {rec!r}")
    for w in _items(rec.get("wait_conditions", [])):
        if not (isinstance(w, dict) and isinstance(w.get("type"), str)):
            out.append(f"wait condition needs a type: {w!r}")
    return out


def train_info_problems(tr):
    if not isinstance(tr, dict):
        return [f"gui: tr must be an object: {tr!r}"]
    out = []
    if not (_int(tr.get("id")) and isinstance(tr.get("state"), str) and tr.get("manual") in (0, 1)
            and isinstance(tr.get("station"), str) and isinstance(tr.get("dest"), str)):
        out.append(f"gui: tr must have id, state, manual (0/1), station and dest: {tr!r}")
    if not isinstance(tr.get("name", ""), str):
        out.append(f"gui: tr.name is the open rolling stock's name: {tr!r}")
    sched = tr.get("sched")
    if sched is not None:
        if not (isinstance(sched, dict) and _int(sched.get("current")) and _list(sched.get("records"))
                and isinstance(sched.get("group", ""), str)):
            out.append(f"gui: tr.sched must be {{current, records, group}}: {sched!r}")
        else:
            for rec in _items(sched.get("records")):
                out += [f"gui: tr.sched: {p}" for p in schedule_record_problems(rec)]
            for it in _items(sched.get("interrupts", [])):
                if not (isinstance(it, dict) and isinstance(it.get("name"), str) and _list(it.get("conditions", []))
                        and _list(it.get("targets", []))):
                    out.append(f"gui: tr.sched.interrupts are {{name, conditions, targets, inside_interrupt}}: {it!r}")
                    continue
                for w in _items(it.get("conditions", [])):
                    if not (isinstance(w, dict) and isinstance(w.get("type"), str)):
                        out.append(f"gui: tr interrupt condition needs a type: {w!r}")
                for rec in _items(it.get("targets", [])):
                    out += [f"gui: tr interrupt target: {p}" for p in schedule_record_problems(rec)]
    for key in ("cargo", "fuel"):
        if key in tr and not all(isinstance(r, list) and len(r) in (2, 3) and isinstance(r[0], str) and _int(r[1])
                                 for r in _items(tr[key])):
            out.append(f"gui: tr.{key} must be [[item, count, quality?], ...]: {tr[key]!r}")
    if "fluids" in tr and not all(isinstance(r, list) and len(r) == 2 and isinstance(r[0], str) and _num(r[1])
                                  for r in _items(tr["fluids"])):
        out.append(f"gui: tr.fluids must be [[fluid, amount], ...]: {tr['fluids']!r}")
    if "gc" in tr and not _int(tr["gc"]):
        out.append(f"gui: tr.gc (trains in its group) is an integer: {tr['gc']!r}")
    if "groups" in tr and not (_list(tr["groups"]) and all(isinstance(g, list) and len(g) == 2 and isinstance(g[0], str) and _int(g[1])
                                                          for g in _items(tr["groups"]))):
        out.append(f"gui: tr.groups is [[group, trains], ...]: {tr['groups']!r}")
    if "stops" in tr and not _strs(tr["stops"]):
        out.append(f"gui: tr.stops must be names: {tr['stops']!r}")
    if "ints" in tr and not _strs(tr["ints"]):
        out.append(f"gui: tr.ints must be the force's interrupt names: {tr['ints']!r}")
    if "sx" in tr and not (_strs(tr["sx"]) and len(tr["sx"]) > 0):
        out.append(f"gui: tr.sx is the schedule's stations no stop has, names: {tr['sx']!r}")
    if "sd" in tr and not (isinstance(tr["sd"], dict) and tr["sd"] and all(
            isinstance(v, list) and len(v) == 2 and _int(v[0]) and _int(v[1]) and 0 < v[1] <= v[0] for v in tr["sd"].values())):
        out.append(f"gui: tr.sd is {{name: [stops, disabled]}} for names with a disabled stop: {tr['sd']!r}")
    if "pos" in tr and not (isinstance(tr["pos"], list) and len(tr["pos"]) == 2 and all(_int(v) for v in tr["pos"])):
        out.append(f"gui: tr.pos must be [x, y] fixed: {tr['pos']!r}")
    if "dist" in tr and not (_int(tr["dist"]) and tr["dist"] >= 0):
        out.append(f"gui: tr.dist (tiles left on its path) is a whole number: {tr['dist']!r}")
    if "wp" in tr and not (_list(tr["wp"]) and all(_int(v) and -1 <= v <= 1000 for v in _items(tr["wp"]))):
        out.append(f"gui: tr.wp is each wait condition's progress, 0-1000 or -1: {tr['wp']!r}")
    return out


PLATFORM_STATES = {"waiting_for_starter_pack", "starter_pack_requested", "starter_pack_on_the_way", "on_the_path",
                   "waiting_for_departure", "no_schedule", "no_path", "waiting_at_station", "paused"}


FOG_RADIUS = 15
FOG_MAX_RUNS = (2 * FOG_RADIUS + 1) * (FOG_RADIUS + 1)  # alternating chunks in every row
FIXED_CHUNK = 32 * 256


def _fog_problems(msg, t):
    if "pf" in msg or msg.get("view") or (t == "welcome" and msg.get("lod") != 1):
        return [f"{t}: fog requires a non-platform surface and LOD support"]
    fog = msg["fog"]
    if not (isinstance(fog, list) and 0 < len(fog) <= 3 * FOG_MAX_RUNS and len(fog) % 3 == 0
            and all(_int(v) for v in fog)):
        return [f"{t}: fog must contain 1..{FOG_MAX_RUNS} integer triples [cy, x, count, ...]"]
    if not (_int(msg.get("x")) and _int(msg.get("y"))):
        return [f"{t}: fog requires a fixed-point center"]
    cx, cy = msg["x"] // FIXED_CHUNK, msg["y"] // FIXED_CHUNK
    prev_y, prev_end = cy - FOG_RADIUS - 1, 0
    for i in range(0, len(fog), 3):
        y, x, count = fog[i:i + 3]
        if abs(y - cy) > FOG_RADIUS or count < 1 or x < cx - FOG_RADIUS or x + count > cx + FOG_RADIUS + 1:
            return [f"{t}: fog run outside the chart window or empty: {fog[i:i + 3]}"]
        if y < prev_y or (y == prev_y and x < prev_end):
            return [f"{t}: fog runs must be sorted by row and x without overlap"]
        prev_y, prev_end = y, x + count
    return []


# What the game tells of in the chat (`chat` `ev`, chat_lines.lua).
CHAT_EVENTS = ("join", "leave", "died", "kick", "ban", "unban", "promote", "demote", "mute", "unmute")


def localised_ok(v, depth=0):
    """A LocalisedString: a text, or [key, parameters...] with more of them inside (Factorio takes 20 levels)."""
    if isinstance(v, list):
        return depth < 20 and bool(v) and isinstance(v[0], str) and all(localised_ok(p, depth + 1) for p in v[1:])
    return isinstance(v, (str, int, float, bool)) if depth else isinstance(v, str) and v != ""


def surface_field_problems(msg, t):
    """The surface fields of welcome and surface: name, index, and pf (platform) or planet."""
    out = []
    if not isinstance(msg.get("surface"), str):
        out.append(f"{t}: bad or missing surface: {msg.get('surface')!r}")
    if "si" in msg and not _int(msg["si"]):
        out.append(f"{t}: si is the surface index: {msg['si']!r}")
    if "pf" in msg and not (_int(msg["pf"]) and msg["pf"] > 0):
        out.append(f"{t}: pf is the platform's index: {msg['pf']!r}")
    if "planet" in msg and not isinstance(msg["planet"], str):
        out.append(f"{t}: planet is a name: {msg['planet']!r}")
    if "pf" in msg and "planet" in msg:
        out.append(f"{t}: a surface is a platform (pf) or a planet's, not both")
    if "fog" in msg:
        out += _fog_problems(msg, t)
    return out


def platform_problems(rec):
    if not isinstance(rec, dict):
        return [f"plat: platform must be an object: {rec!r}"]
    out = []
    if not (_int(rec.get("i")) and isinstance(rec.get("n"), str) and rec.get("st") in PLATFORM_STATES
            and rec.get("pa") in (0, 1) and _int(rec.get("hub")) and _num(rec.get("sp"))):
        out.append(f"plat: platform needs i, n, st (a state name), pa (0/1), hub and sp: {rec!r}")
    for k in ("loc", "from", "to", "nx"):
        if k in rec and not isinstance(rec[k], str):
            out.append(f"plat: {k} is a location name: {rec!r}")
    if ("from" in rec) != ("to" in rec) or ("from" in rec) != ("d" in rec):
        out.append(f"plat: from, to and d come together (travelling): {rec!r}")
    if "d" in rec and not (_int(rec["d"]) and 0 <= rec["d"] <= 1000):
        out.append(f"plat: d is thousandths of the way: {rec!r}")
    if "len" in rec and not _int(rec["len"]):
        out.append(f"plat: len is the connection's length in km: {rec!r}")
    if "nx" in rec and "loc" not in rec:
        out.append(f"plat: nx (the next stop) comes with loc (stopped somewhere): {rec!r}")
    if "w" in rec and not (_int(rec["w"]) and rec["w"] >= 0):
        out.append(f"plat: w is the platform's mass in kg: {rec!r}")
    sch = rec.get("sch")
    if sch is not None and not (isinstance(sch, dict) and _int(sch.get("c")) and _strs(sch.get("l"))):
        out.append(f"plat: sch must be {{c, l = [station names]}}: {sch!r}")
    return out


def equipment_grid_problems(msg):
    """eq: an equipment grid (kind "char": the character's armour, "veh": a vehicle's, with its unit)."""
    out = []
    if msg.get("kind") not in ("char", "veh"):
        out.append(f"eq: kind is \"char\" or \"veh\": {msg.get('kind')!r}")
    for k in ("u", "w", "h"):
        if not (_int(msg.get(k)) and msg[k] >= 0):
            out.append(f"eq: bad or missing {k}: {msg.get(k)!r}")
    if not _list(msg.get("l")):
        out.append(f"eq: l must be a list: {msg.get('l')!r}")
    for rec in _items(msg.get("l")):
        if not (isinstance(rec, list) and len(rec) == 11 and isinstance(rec[0], str) and all(_int(v) for v in rec[1:5])
                and isinstance(rec[5], str) and all(_int(v) and v >= 0 for v in rec[6:10]) and rec[10] in (0, 1)):
            out.append(f"eq: equipment must be [name, x, y, w, h, quality, energy, max energy, shield, max shield, ghost 0/1]: {rec!r}")
        elif _int(msg.get("w")) and _int(msg.get("h")) and not (0 <= rec[1] and rec[1] + rec[3] <= msg["w"]
                                                                and 0 <= rec[2] and rec[2] + rec[4] <= msg["h"]):
            out.append(f"eq: equipment outside the {msg.get('w')}x{msg.get('h')} grid: {rec!r}")
    if msg.get("w"):
        for k in ("sh", "msh", "bat", "mbat", "gen", "mv", "inv"):
            if not _int(msg.get(k)):
                out.append(f"eq: bad or missing {k}: {msg.get(k)!r}")
        for k in ("mvon", "nv"):
            if msg.get(k) not in (0, 1):
                out.append(f"eq: {k} must be 0 or 1: {msg.get(k)!r}")
    if "rp" in msg and not (_list(msg["rp"]) and len(msg["rp"]) == 3 and all(_int(v) and v >= 0 for v in msg["rp"])):
        out.append(f"eq: rp must be [max robots, charging spots, construction radius]: {msg['rp']!r}")
    if "rb" in msg and msg["rb"] not in (0, 1):
        out.append(f"eq: rb (roboport on) must be 0 or 1: {msg['rb']!r}")
    return out


def item_use_problems(rec):
    """[item, kind, ...]: "t" tiles, "c" capsules, "r" rail planners, "b" belts, "p" pipes, "m" modules, "h" repair tools."""
    if not (isinstance(rec, list) and len(rec) >= 3 and isinstance(rec[0], str) and rec[1] in ("t", "c", "r", "b", "p", "m", "h")):
        return [f"entry must start with item name and kind t|c|r|b|p|m|h: {rec!r}"]
    kind = rec[1]
    if kind == "t" and not (len(rec) == 5 and isinstance(rec[2], str) and isinstance(rec[3], str) and _list(rec[4])
                            and all(_int(v) for v in _items(rec[4]))):
        return [f"tile entry must be [item, \"t\", tile, other direction or \"\", [tile ids]]: {rec!r}"]
    if kind == "c" and not (len(rec) in (5, 6) and isinstance(rec[2], str) and _num(rec[3]) and _num(rec[4])
                            and (len(rec) == 5 or (_num(rec[5]) and rec[5] >= 0))):
        return [f"capsule entry must be [item, \"c\", action type, range, radius, cooldown ticks]: {rec!r}"]
    if kind == "r" and not (len(rec) == 4 and isinstance(rec[2], str) and rec[3] in (0, 1)):
        return [f"rail planner entry must be [item, \"r\", support, elevated 0|1]: {rec!r}"]
    if kind in ("b", "p") and not (len(rec) == 3 and isinstance(rec[2], str)):
        return [f"belt / pipe entry must be [item, kind, underground item]: {rec!r}"]
    if kind == "m" and not (len(rec) == 3 and isinstance(rec[2], str)):
        return [f"module entry must be [item, 'm', category]: {rec!r}"]
    if kind == "h" and not (len(rec) == 4 and _num(rec[2]) and rec[2] >= 0 and _num(rec[3]) and rec[3] >= 0):
        return [f"repair tool entry must be [item, 'h', speed, durability]: {rec!r}"]
    return []


GFX_SECTIONS = {"icons", "tiles", "decor", "ents", "sprites", "looks"}


def _gfx_ints(row, lengths):
    return isinstance(row, list) and len(row) in lengths and all(v is None or _int(v) for v in row)


def _gfx_facts_ok(key, v):
    """An entity's facts beside its pictures (gfx_extract.lua add_facts)."""
    if key in ("cp", "cp2", "cpf"):
        return isinstance(v, list) and bool(v) and all(row is None or _gfx_ints(row, (4, 6)) for row in v)
    if key == "sp":
        return isinstance(v, list) and len(v) == 9 and _num(v[0]) and _gfx_ints(v[1:], (8,))
    if key == "sy":
        return (isinstance(v, list) and any(isinstance(s, list) and len(s) == 5 for s in v)
                and all(s is None or _gfx_ints(s, (2,)) or (isinstance(s, list) and len(s) == 5 and isinstance(s[0], str)
                                                             and all(_num(n) for n in s[1:])) for s in v))
    return (isinstance(v, dict) and set(v) <= {"c", "n", "e", "s", "w", "p"} and ("n" in v or "p" in v)
            and isinstance(v.get("c"), list) and len(v["c"]) == 8
            and all(c is None or (isinstance(c, list) and len(c) == 4 and all(_num(n) for n in c)) for c in v["c"])
            and ("p" not in v or _gfx_ints(v["p"], (8,)))
            and all(isinstance(v[d], list) and v[d] and all(_gfx_pic_ok(p) for p in v[d]) for d in "nesw" if d in v))


def _gfx_colour(v):
    return isinstance(v, str) and len(v) == 8 and all(c in "0123456789abcdef" for c in v)


def _gfx_four(v):
    return isinstance(v, list) and len(v) == 4 and any(v) and all(c is None or _gfx_colour(c) for c in v)


GFX_LOOKS = {
    "rt": lambda v: _int(v) and v > 0,
    "tl": _gfx_four,
    "vt": lambda v: isinstance(v, list) and bool(v) and all(isinstance(p, list) and len(p) == 3 and isinstance(p[0], str)
                                                            and p[1] in (1, 2, 3, 4) and p[2] in (0, 1) for p in v),
    "rs": lambda v: isinstance(v, list) and len(v) > 1 and all(_num(n) for n in v),
    "bt": _gfx_four,
    "bn": _gfx_colour,
    "nw": lambda v: v in (1, 2, 3),
}


def _gfx_layer_ok(layer):
    return (isinstance(layer, list) and len(layer) == 5 and isinstance(layer[0], str) and _num(layer[1])
            and (layer[2] is None or (isinstance(layer[2], list) and len(layer[2]) == 4 and all(_num(v) for v in layer[2])))
            and (layer[3] is None or _num(layer[3]))
            and (layer[4] is None or (isinstance(layer[4], list) and len(layer[4]) == 2 and all(_num(v) for v in layer[4]))))


def _gfx_anim_ok(a):
    if not (isinstance(a, dict) and _num(a.get("f")) and _num(a.get("l", 0)) and _num(a.get("s", 1))
            and _num(a.get("x", 0)) and _num(a.get("y", 0)) and _num(a.get("o", 0)) and _num(a.get("r", 1))):
        return False
    if "q" in a and not (isinstance(a["q"], list) and all(_num(v) for v in a["q"])):
        return False
    if "fs" in a and not (isinstance(a["fs"], list) and all(isinstance(v, str) for v in a["fs"]) and _num(a.get("p", 1))):
        return False
    if "st" in a and not (isinstance(a["st"], list) and all(isinstance(t, list) and len(t) == 5 and isinstance(t[0], str)
                                                             for t in a["st"])):
        return False
    return "m" not in a or a["m"] in ("forward", "backward", "forward-then-backward")


def _gfx_pic_ok(p):
    return (isinstance(p, list) and len(p) in (8, 9, 10) and isinstance(p[0], str) and all(_num(v) for v in p[1:8])
            and (len(p) == 8 or p[8] is None or (isinstance(p[8], list) and len(p[8]) == 4))
            and (len(p) < 10 or _gfx_anim_ok(p[9])))


def _gfx_decor_pics_ok(pics):
    """[[file, x, y, w, h, scale, sx, sy, tint?], ...], tint [r, g, b, a, 0 multiplied or 1 an overlay]."""
    return isinstance(pics, list) and all(
        isinstance(p, list) and len(p) in (8, 9) and _gfx_pic_ok(p[:8])
        and (len(p) == 8 or (isinstance(p[8], list) and len(p[8]) == 5 and all(_num(v) for v in p[8][:4]) and p[8][4] in (0, 1)))
        for p in pics)


def gfx_problems(msg):
    """`gfx`: one part of the bridge's graphics list (scripts/gfx_extract.lua)."""
    out = []
    if not (isinstance(msg.get("fp"), str) and _int(msg.get("part")) and _int(msg.get("parts"))
            and 1 <= msg["part"] <= msg["parts"]):
        return [f"gfx: needs fp, part and parts: {msg.get('fp')!r} {msg.get('part')!r} {msg.get('parts')!r}"]
    d = msg.get("d")
    if not isinstance(d, dict) or not set(d) <= GFX_SECTIONS:
        return [f"gfx: d must hold only {sorted(GFX_SECTIONS)}: {list(d) if isinstance(d, dict) else d!r}"]
    for kind, names in d.get("icons", {}).items():
        for name, layers in (names.items() if isinstance(names, dict) else []):
            if not (isinstance(layers, list) and layers and all(_gfx_layer_ok(l) for l in layers)):
                out.append(f"gfx: icon {kind}/{name} must be [[file, size, tint, scale, shift], ...]: {layers!r}")
    for name, rec in d.get("tiles", {}).items():
        if not isinstance(rec, dict) or not ("main" in rec or "mat" in rec):
            out.append(f"gfx: tile {name} needs main or mat: {rec!r}")
            continue
        for e in rec.get("main", []):
            if not (isinstance(e, list) and len(e) == 9 and isinstance(e[0], str) and all(_num(v) for v in e[1:7])
                    and (e[7] is None or (isinstance(e[7], list) and all(_num(v) for v in e[7]))) and _num(e[8])):
                out.append(f"gfx: tile {name} variant must be [file, count, size, x, y, line, probability, weights, scale]: {e!r}")
        if "mat" in rec and not (isinstance(rec["mat"], list) and len(rec["mat"]) == 3 and isinstance(rec["mat"][0], str)
                                 and _num(rec["mat"][1]) and _num(rec["mat"][2])):
            out.append(f"gfx: tile {name} mat must be [file, count, scale]: {rec['mat']!r}")
        for key, n in (("tint", 3), ("liq", 5)):
            if key in rec and not (isinstance(rec[key], list) and len(rec[key]) == n and all(_num(v) for v in rec[key])):
                out.append(f"gfx: tile {name} {key} must be {n} numbers: {rec[key]!r}")
        if "bank" in rec and not (isinstance(rec["bank"], list) and len(rec["bank"]) == 2 and isinstance(rec["bank"][0], str)
                                  and rec["bank"][1] in (0, 1)):
            out.append(f"gfx: tile {name} bank must be [file, 0 or 1]: {rec['bank']!r}")
        if not (_num(rec.get("layer")) and isinstance(rec.get("group"), str) and rec.get("water") in (0, 1)):
            out.append(f"gfx: tile {name} needs layer, group and water: {rec!r}")
    for name, rec in d.get("decor", {}).items():
        if not (isinstance(rec, dict) and isinstance(rec.get("layer"), str) and isinstance(rec.get("box"), list)
                and len(rec["box"]) == 4 and rec.get("pics") and _gfx_decor_pics_ok(rec["pics"])
                and _gfx_decor_pics_ok(rec.get("more", []))):
            out.append(f"gfx: decorative {name} must be {{layer, box, pics, more?}}: {rec!r}")
    for name, rec in d.get("ents", {}).items():
        if not isinstance(rec, dict) or not rec:
            out.append(f"gfx: entity {name} needs pictures by direction: {rec!r}")
            continue
        for k, layers in rec.items():
            if k in ("cp", "cp2", "cpf", "st", "sy", "sp"):
                if not _gfx_facts_ok(k, layers):
                    out.append(f"gfx: entity {name}: bad {k}: {layers!r}")
            elif k not in ("n", "e", "s", "w", "kn", "ke", "ks", "kw"):
                out.append(f"gfx: entity {name}: unknown key {k!r}")
            elif not (isinstance(layers, list) and layers and all(_gfx_pic_ok(p) for p in layers)):
                out.append(f"gfx: entity {name} {k} must be [[file, x, y, w, h, scale, sx, sy, tint, anim?], ...]: {layers!r}")
    for kind, names in d.get("looks", {}).items():
        if kind not in GFX_LOOKS or not isinstance(names, dict):
            out.append(f"gfx: unknown looks kind {kind!r}")
            continue
        for name, v in names.items():
            if not GFX_LOOKS[kind](v):
                out.append(f"gfx: looks {kind}/{name} (docs/PROTOCOL.md): {v!r}")
    return out


# The link between add-ons and their mods (`ext`, PROTOCOL.md "Messages for add-ons and their mods").
EXT_MAX_BYTES = 4096
EXT_MAX_CHANNEL = 128
_EXT_MOD_CHARS = set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
# The bridge's own mod is no add-on's channel.
EXT_BRIDGE_MOD = "factorio-3d-bridge"
# A companion mod's error sent back (`err`): at most this many bytes of its text.
EXT_MAX_ERROR = 1000


def ext_channel_ok(ch):
    """A channel: a Factorio mod's name ([A-Za-z0-9_-]), optionally "/" and a topic without control
    characters, 1-128 bytes in UTF-8; not the bridge's own name."""
    if not isinstance(ch, str) or not ch or len(ch.encode("utf-8")) > EXT_MAX_CHANNEL:
        return False
    mod, slash, topic = ch.partition("/")
    if not mod or mod == EXT_BRIDGE_MOD or any(c not in _EXT_MOD_CHARS for c in mod):
        return False
    return not any(ord(c) < 32 or ord(c) == 127 for c in topic)


def ext_bytes(msg):
    import json
    return len(json.dumps(msg, separators=(",", ":"), ensure_ascii=False).encode("utf-8"))


def ext_problems(msg, sender):
    """An `ext` either way (sender "mod" or "client"): a channel, data, the line within 4 KB. The
    bridge's may carry `err` instead of `d`: the channel's mod's handler failed (its error's text)."""
    out = []
    if not ext_channel_ok(msg.get("ch")):
        out.append(f"ext: ch must be <mod>[/<topic>], at most {EXT_MAX_CHANNEL} bytes: {msg.get('ch')!r}")
    if sender == "mod" and "err" in msg:
        err = msg.get("err")
        if not isinstance(err, str) or not err or len(err.encode("utf-8")) > EXT_MAX_ERROR:
            out.append(f"ext: err is the mod's error text, 1-{EXT_MAX_ERROR} bytes: {str(err)[:80]!r}")
        if "d" in msg:
            out.append("ext: err comes without d")
    elif msg.get("d") is None:
        out.append("ext: d (the data) is missing")
    if ext_bytes(msg) > EXT_MAX_BYTES:
        out.append(f"ext: over {EXT_MAX_BYTES} bytes ({ext_bytes(msg)})")
    if sender == "client" and set(msg) - {"t", "ch", "d"}:
        out.append(f"ext: a client's carries only t, ch and d: {sorted(msg)}")
    return out


def nack_problems(msg):
    """A `nack` (client -> mod): r (1..64 positive integers) and optional c ([[cx, cy], ...])."""
    out = []
    if not isinstance(msg, dict):
        return [f"nack: message is not an object: {msg!r}"]
    if msg.get("t") != "nack":
        out.append(f"nack: t must be 'nack': {msg.get('t')!r}")
    extra = set(msg) - {"t", "r", "c"}
    if extra:
        out.append(f"nack: carries only t, r and optional c: {sorted(msg)}")
    r = msg.get("r")
    if not (isinstance(r, list) and 1 <= len(r) <= NACK_MAX_R and all(_int(v) and v >= 1 for v in r)):
        out.append(f"nack: r must be 1-{NACK_MAX_R} positive integers: {r!r}")
    if "c" in msg:
        c = msg["c"]
        if not (isinstance(c, list) and all(isinstance(p, list) and len(p) == 2 and _int(p[0]) and _int(p[1]) for p in c)):
            out.append(f"nack: c must be [[cx, cy], ...] integer pairs: {c!r}")
    return out


def client_problems(msg):
    """Checks a client-to-mod command against docs/PROTOCOL.md."""
    if not isinstance(msg, dict):
        return [f"message is not an object: {msg!r}"]
    t = msg.get("t")
    if t not in CLIENT:
        return [f"unknown client message type {t!r}"]
    if t == "nack":
        return nack_problems(msg)
    if t == "ext":
        return ext_problems(msg, "client")
    out = []
    if "dk" in msg and not (_int(msg["dk"]) and msg["dk"] >= 0):
        out.append(f"{t}: dk (the tick the client was drawing) is a tick: {msg['dk']!r}")
    if t in PLAN_KINDS:
        if "si" in msg and not (_int(msg["si"]) and msg["si"] >= 1):
            out.append(f"{t}: si is the index of the surface planned on: {msg['si']!r}")
        if "st" in msg and not _int(msg["st"]):
            out.append(f"{t}: st is the drag's number: {msg['st']!r}")
        if "sf" in msg and msg["sf"] not in (0, 1):
            out.append(f"{t}: sf is 1 (super-forced) or absent: {msg['sf']!r}")
    if t == "resync":
        if "full" in msg and msg["full"] not in (0, 1):
            out.append(f"resync: full must be 0 or 1: {msg['full']!r}")
        if "c" in msg:
            c = msg["c"]
            if not (isinstance(c, list) and len(c) <= 1000 and all(
                    isinstance(p, list) and len(p) == 2 and _int(p[0]) and _int(p[1]) for p in c)):
                out.append(f"resync: c must be at most 1000 [cx, cy] integer pairs: {c!r}")
    elif t == "ups":
        for k in ("u", "ul"):
            if not (_int(msg.get(k)) and 0 <= msg[k] <= 6000):
                out.append(f"ups: {k} is the UPS times 10, a whole number 0..6000: {msg.get(k)!r}")
        for k in ("ld", "h"):
            if msg.get(k) not in (0, 1):
                out.append(f"ups: {k} must be 0 or 1: {msg.get(k)!r}")
    elif t == "mux":
        if not (_int(msg.get("p")) and 1 <= msg["p"] <= 65535):
            out.append(f"mux: p is the relay's mux UDP port, a whole number 1-65535: {msg.get('p')!r}")
        if set(msg) - {"t", "p"}:
            out.append(f"mux: carries only t and p: {sorted(msg)}")
    elif t == "bfar":
        if not (_int(msg.get("r")) and 0 <= msg["r"] <= 1024):
            out.append(f"bfar: r is the far icon distance, 0..1024 tiles: {msg.get('r')!r}")
        for k, hi in (("n", 640), ("fs", 640)):
            if k in msg and not (_int(msg[k]) and 0 <= msg[k] <= hi):
                out.append(f"bfar: {k} is a whole number of tiles 0..{hi}: {msg[k]!r}")
        if "m" in msg and not (_int(msg["m"]) and (msg["m"] == 0 or 200 <= msg["m"] <= 100000)):
            out.append(f"bfar: m is 0 or 200..100,000: {msg['m']!r}")
        if msg.get("fs", 0) and "n" in msg and _int(msg.get("fs")) and _int(msg.get("n")) and msg["fs"] < msg["n"]:
            out.append(f"bfar: fs (the simulated radius) is never under n (the draw window): {msg!r}")
        if "st" in msg and msg["st"] not in (0, 1):
            out.append(f"bfar: st is 0 or 1: {msg['st']!r}")
    elif t in ("plat_del", "plat_name"):
        if not (_int(msg.get("i")) and msg["i"] > 0):
            out.append(f"{t}: i is a platform's index: {msg.get('i')!r}")
        if t == "plat_del" and msg.get("c", 1) != 1:
            out.append(f"plat_del: c is 1 (cancel) or left out: {msg['c']!r}")
        if t == "plat_name":
            n = msg.get("n")
            if not (isinstance(n, str) and n.strip() and len(n.encode("utf-8")) <= 100
                    and not any(ord(c) < 32 or ord(c) == 127 for c in n)):
                out.append(f"plat_name: n is 1-100 bytes without control characters: {n!r}")
    elif t == "research_move":
        if not (isinstance(msg.get("name"), str) and msg["name"]):
            out.append(f"research_move: name is a queued technology: {msg.get('name')!r}")
        if not (_int(msg.get("to")) and msg["to"] >= 1):
            out.append(f"research_move: to is a place in the queue, 1 the research in progress: {msg.get('to')!r}")
    elif t == "bfr":
        c = msg.get("c")
        if not (isinstance(c, list) and len(c) % 2 == 0 and len(c) <= 512 and all(_int(v) for v in c)):
            out.append(f"bfr: c must be up to 256 chunks as cx, cy integers: {c!r}")
    elif t == "bre":
        l = msg.get("l")
        if not (isinstance(l, list) and len(l) <= 512 and all(_int(v) and v > 0 for v in l)):
            out.append(f"bre: l must be up to 512 positive integer lane keys: {l!r}")
        if "lv" in msg:
            lv = msg["lv"]
            if not (_list(lv) and len(_items(lv)) == len(_items(l)) and all(_int(v) and 1 <= v <= 5 for v in _items(lv))):
                out.append(f"bre: lv must match l length with integers 1..5: {lv!r}")
    elif t == "hello":
        if msg.get("rl", 1) != 1:
            out.append(f"hello: rl is 1, set by the relay: {msg['rl']!r}")
        if "chr" in msg and not (_int(msg["chr"]) and 3 <= msg["chr"] <= 5):
            out.append(f"hello: chr is 3 to 5 chunks, absent for Factorio's 2: {msg['chr']!r}")
        for k in HELLO_FLAGS:
            if k in msg and msg[k] not in (0, 1):
                out.append(f"hello: {k} is 1, or 0 or absent: {msg[k]!r}")
        for k in ("sk", "skn", "mst", "mt", "fzc"):
            if k in msg and msg[k] not in (0, 1):
                out.append(f"hello: {k} is 1 or absent: {msg[k]!r}")
        if "ie" in msg and msg["ie"] not in (0, 1, 2):
            out.append(f"hello: ie is 1, or 2 for the samples as well: {msg['ie']!r}")
        if "pn" in msg and not (isinstance(msg["pn"], str) and len(msg["pn"]) <= 100):
            out.append(f"hello: pn is a name of at most 100 characters: {msg['pn']!r}")
        cid = msg.get("cid", "0" * 32)
        if not (isinstance(cid, str) and 32 <= len(cid) <= 64 and cid.isascii() and cid.isalnum()):
            out.append("hello: cid is a lasting random id, 32 to 64 letters and digits, or absent")
    elif t == "gre":
        l = msg.get("l")
        if not (isinstance(l, list) and 1 <= len(l) <= 32 and all(_int(v) and v > 8 for v in l)):
            out.append(f"gre: l must be 1 to 32 lane group ids (front lane keys): {l!r}")
        if "u" in msg and msg["u"] not in (0, 1):
            out.append(f"gre: u is 1 (groups held unsettled, not to read) or absent: {msg['u']!r}")
    elif t == "focus":
        if "ir" in msg and not (_int(msg["ir"]) and 0 <= msg["ir"] <= 128):
            out.append(f"focus: ir is the live inserter radius, a whole number of tiles 0..128: {msg['ir']!r}")
        if "pa" in msg:
            pa = msg["pa"]
            if not (isinstance(pa, list) and len(pa) == 3 and _int(pa[0]) and _int(pa[1]) and _int(pa[2]) and 8 <= pa[2] <= 64):
                out.append(f"focus: pa is [x, y, r], the second view's middle (fixed) and half side (tiles 8..64): {pa!r}")
    elif t in ("train_temp", "train_add_stop"):
        # A click from the map or the train's camera: a position (train_temp's rail, train_add_stop's
        # x, y) and r, all fixed; train_add_stop by name (station) instead, with the new record's waits.
        if "r" in msg and not (_int(msg["r"]) and msg["r"] > 0):
            out.append(f"{t}: r is the click's radius, fixed and positive: {msg['r']!r}")
        if t == "train_add_stop":
            if not (isinstance(msg.get("station"), str) or (_int(msg.get("x")) and _int(msg.get("y")) and "r" in msg)):
                out.append(f"train_add_stop: needs a station, or x, y and r: {msg!r}")
            if "waits" in msg and not (_list(msg["waits"]) and all(isinstance(w, dict) and isinstance(w.get("type"), str)
                                                                    for w in _items(msg["waits"]))):
                out.append(f"train_add_stop: waits are wait conditions with a type: {msg['waits']!r}")
        elif "r" in msg and not (isinstance(msg.get("rail"), list) and len(msg["rail"]) == 2 and all(_int(v) for v in msg["rail"])):
            out.append(f"train_temp: with r, rail is the click's [x, y] fixed: {msg!r}")
    elif t == "train_station":
        if not (_int(msg.get("i")) and msg["i"] >= 1 and isinstance(msg.get("station"), str)):
            out.append(f"train_station: i (the record, from 1) and station: {msg!r}")
    elif t == "msearch":
        if not (_int(msg.get("q")) and isinstance(msg.get("s"), str) and len(msg["s"]) <= 60):
            out.append(f"msearch: q and s (the text, at most 60 characters): {msg!r}")
        if "n" in msg and not (_list(msg["n"]) and len(_items(msg["n"])) <= 400 and all(isinstance(v, str) for v in _items(msg["n"]))):
            out.append(f"msearch: n is at most 400 prototype names: {msg['n']!r}")
    elif t in ("move", "xfer"):
        # Whose `trash` it is, with a building open: 1 the character's own, absent the building's.
        for k, side in (("fc", "from"), ("tc", "to")):
            if k in msg and not (msg[k] == 1 and msg.get(side) == "trash" and "u" in msg):
                out.append(f"{t}: {k} is 1, with u and `{side}` trash, or absent: {msg!r}")
    elif t == "tag_move":
        if not (_int(msg.get("id")) and _int(msg.get("x")) and _int(msg.get("y"))):
            out.append(f"tag_move: id and the new x, y (fixed): {msg!r}")
    elif t == "bp_get":
        if "i" in msg and not _int(msg["i"]):
            out.append(f"bp_get: i must be an integer: {msg['i']!r}")
        if "to" in msg and not (_int(msg["to"]) and msg["to"] >= -1):
            out.append(f"bp_get: to must be -1, 0, or a main inventory slot: {msg['to']!r}")
    elif t in ("bp_set", "bp_del", "copy"):
        if "no" in msg and not (_int(msg["no"]) and msg["no"] >= 0):
            out.append(f"{t}: no is an item's number (0: not known): {msg['no']!r}")
        if t == "bp_set" and ("a" in msg or "part" in msg):
            if msg.get("a", 1) != 1 or not (_int(msg.get("id")) and msg["id"] > 0):
                out.append(f"bp_set: a is 1, with an id above 0: {msg.get('a')!r}, {msg.get('id')!r}")
            if not isinstance(msg.get("s"), str) and not (_int(msg.get("part")) and _int(msg.get("parts"))
                                                          and 1 <= msg["part"] <= msg["parts"] <= 4096 and isinstance(msg.get("d"), str)):
                out.append(f"bp_set: s, or part of parts (at most 4096) and d: {msg.get('part')!r} of {msg.get('parts')!r}")
    elif t == "toggle_entity":
        if not all(_int(msg.get(k)) for k in ("u", "p", "x", "y")):
            out.append(f"toggle_entity: u, p, x, y (the entity under the mouse) are integers: {msg!r}")
    elif t == "pedia_locked":
        if "hide" in msg and msg["hide"] not in (0, 1):
            out.append(f"pedia_locked: hide must be 0 or 1: {msg['hide']!r}")
        if "all" in msg and msg["all"] not in (0, 1):
            out.append(f"pedia_locked: all must be 0 or 1: {msg['all']!r}")
    elif t in ("throw", "rails"):
        if "q" in msg and not (isinstance(msg["q"], str) and msg["q"]):
            out.append(f"{t}: q is a quality's name: {msg['q']!r}")
        if t == "throw" and "si" in msg and not (_int(msg["si"]) and msg["si"] >= 1):
            out.append(f"throw: si is a surface index: {msg['si']!r}")
    elif t == "decon":
        for k in ("cancel", "sf", "nh"):
            if k in msg and msg[k] not in (0, 1):
                out.append(f"decon: {k} is 0 or 1: {msg[k]!r}")
    elif t == "set_loader":
        if not _int(msg.get("u")) or ("f" in msg) != ("i" in msg) or "i" in msg and not (_int(msg["i"]) and msg["i"] >= 1) \
                or not isinstance(msg.get("f", ""), str) or not isinstance(msg.get("q", ""), str) \
                or msg.get("m", "none") not in LOADER_MODES:
            out.append(f"set_loader: u, i and f together (a slot from 1, its item or \"\"), q?, m?: {msg!r}")
    elif t == "set_editor_entity":
        if not _int(msg.get("u")):
            out.append(f"set_editor_entity: u is the open entity: {msg!r}")
        if "inf" in msg and not infinity_filter_ok(msg["inf"]):
            out.append(f"set_editor_entity: inf is one filter, [slot, item or \"\", count, mode, quality?]: {msg['inf']!r}")
        if msg.get("rm", 0) not in (0, 1):
            out.append(f"set_editor_entity: rm is 0 or 1: {msg['rm']!r}")
        out += editor_problems(t, msg)
    elif t == "chat":
        if not (isinstance(msg.get("text"), str) and msg["text"]):
            out.append(f"chat: text is what is said: {msg.get('text')!r}")
        if "to" in msg and not (isinstance(msg["to"], str) and len(msg["to"].encode()) <= 100):
            out.append(f"chat: to is \"\", \"*\" or a player's name of at most 100 bytes: {msg['to']!r}")
    elif t == "clip_cycle":
        if msg.get("s") not in (1, -1):
            out.append(f"clip_cycle: s is 1 (next clipboard) or -1 (previous): {msg.get('s')!r}")
    if t in ("copy", "clip_cycle", "clip_get") and "q" in msg and not (_int(msg["q"]) and 0 < msg["q"] <= 0x7fffffff):
        out.append(f"{t}: q must be the copy's number, from 1: {msg['q']!r}")
    if t == "paste" and "q" in msg and not (_int(msg["q"]) and 0 <= msg["q"] <= 0x7fffffff):
        out.append(f"paste: q must be the drawn copy's number, 0 when it has none: {msg['q']!r}")
    return out


def problems(msg):
    out = []
    if not isinstance(msg, dict):
        return [f"message is not an object: {msg!r}"]
    t = msg.get("t")
    if t not in RELIABLE | IMMEDIATE:
        return [f"unknown message type {t!r}"]
    if not _int(msg.get("k")):
        out.append(f"{t}: missing tick k")
    if t in RELIABLE and not _int(msg.get("r")):
        out.append(f"{t}: reliable message without sequence number r")
    if t in IMMEDIATE and "r" in msg:
        out.append(f"{t}: immediate message must not carry r")

    def need(*fields, check=_int):
        for f in fields:
            if not check(msg.get(f)):
                out.append(f"{t}: bad or missing {f}: {msg.get(f)!r}")

    if t == "welcome":
        need("v", "u", "x", "y")
        need("mp", check=lambda v: isinstance(v, bool))
        out += surface_field_problems(msg, t)
        if "mods" in msg and not (isinstance(msg["mods"], dict) and all(isinstance(v, str) for v in msg["mods"].values())):
            out.append(f"welcome: mods must be {{name: version}}: {msg['mods']!r}")
        if "gf" in msg and not (isinstance(msg["gf"], str) and _int(msg.get("gn")) and msg["gn"] >= 1):
            out.append(f"welcome: gf is the graphics list's fingerprint, gn its parts: {msg.get('gf')!r} {msg.get('gn')!r}")
        if "sq" in msg and not (_int(msg["sq"]) and msg["sq"] >= 1):
            out.append(f"welcome: sq is the furthest square subscription, in chunks: {msg['sq']!r}")
        if "pv" in msg and not (_int(msg["pv"]) and msg["pv"] >= 1):
            out.append(f"welcome: pv is the version of Factoriopedia's pages, 1 or more: {msg['pv']!r}")
        if "sid" in msg and not (isinstance(msg["sid"], str) and msg["sid"]):
            out.append(f"welcome: sid is the name of the client's copies of the save, a string: {msg['sid']!r}")
        if "wid" in msg and not (isinstance(msg["wid"], str) and msg["wid"]):
            out.append(f"welcome: wid is the save's own name, a string: {msg['wid']!r}")
        if "bin" in msg and not (_int(msg["bin"]) and 1 <= msg["bin"] <= WIRE_VERSION):
            out.append(f"welcome: bin is the binary wire version the bridge sends, 1..{WIRE_VERSION}: {msg['bin']!r}")
        if "psi" in msg and msg["psi"] != 1:
            out.append(f"welcome: psi is 1 when the planning commands take a surface: {msg['psi']!r}")
        if "ext" in msg and not (_int(msg["ext"]) and msg["ext"] >= 1):
            out.append(f"welcome: ext is the add-on link's version, 1 or more: {msg['ext']!r}")
        if "sfq" in msg and not (_strs(msg["sfq"]) and _items(msg["sfq"])[:1] == ["normal"]):
            out.append(f"welcome: sfq is the qualities by level, normal first (hello sf): {msg['sfq']!r}")
        if msg.get("ct", 1) != 1:
            out.append(f"welcome: ct is 1 when `chat` takes `to`: {msg['ct']!r}")
        if msg.get("ra", 1) != 1:
            out.append(f"welcome: ra is 1 when `throw` takes `si`: {msg['ra']!r}")
        if "lod" in msg and not (_int(msg["lod"]) and msg["lod"] == 1):
            out.append(f"welcome: lod is 1 when supported: {msg['lod']!r}")
        if "tv" in msg and msg["tv"] != 1:
            out.append(f"welcome: tv is 1 when trees' records say how each looks: {msg['tv']!r}")
        if "cue" in msg and not (_int(msg["cue"]) and msg["cue"] >= 0):
            out.append(f"welcome: cue is the scene's cue tick, 0 or more: {msg['cue']!r}")
        if "intro" in msg and not localised_ok(msg["intro"]):
            out.append(f"welcome: intro is a LocalisedString: {msg['intro']!r}")
    elif t == "cue":
        if not (_int(msg.get("c")) and msg["c"] >= -1):
            out.append(f"cue: c is the cue tick, or -1 when cleared: {msg.get('c')!r}")
    elif t == "ext":
        out += ext_problems(msg, "mod")
    elif t == "surface":
        need("si", "x", "y")
        out += surface_field_problems(msg, t)
    elif t == "plat":
        need("on")
        need("l", check=_list)
        need("dest", check=_strs)
        if "here" in msg and not isinstance(msg["here"], str):
            out.append(f"plat: here is a planet name: {msg['here']!r}")
        if "k" in msg and not _int(msg["k"]):
            out.append(f"plat: k is the game's tick: {msg['k']!r}")
        if "days" in msg and not _list(msg["days"]):
            out.append(f"plat: days is a list: {msg['days']!r}")
        for d in _items(msg.get("days")):
            # [planet, ticks per day, daytime (hundred-thousandths), frozen 0/1]
            if not (isinstance(d, list) and len(d) == 4 and isinstance(d[0], str) and _int(d[1]) and d[1] > 0
                    and _int(d[2]) and 0 <= d[2] < 100000 and d[3] in (0, 1)):
                out.append(f"plat: a day is [planet, ticks per day, daytime 0-99999, frozen 0/1]: {d!r}")
        for rec in _items(msg.get("l")):
            out += platform_problems(rec)
        if "dl" in msg:
            if not _list(msg["dl"]):
                out.append(f"plat: dl is a list: {msg['dl']!r}")
            for rec in _items(msg["dl"]):
                if not (isinstance(rec, list) and len(rec) == 4 and _int(rec[0]) and isinstance(rec[1], str)
                        and _int(rec[2]) and rec[2] > 0 and isinstance(rec[3], str)):
                    out.append(f"plat: a platform being deleted is [index, name, ticks left (over 0), by whom or \"\"]: {rec!r}")
            both = {rec[0] for rec in _items(msg["dl"]) if isinstance(rec, list) and rec} & {
                rec.get("i") for rec in _items(msg.get("l")) if isinstance(rec, dict)}
            if both:
                out.append(f"plat: a platform is in l or in dl, not in both: {both}")
        if "dt" in msg and not (_int(msg["dt"]) and msg["dt"] >= 0):
            out.append(f"plat: dt is how many ticks a deletion takes: {msg['dt']!r}")
    elif t in DICTIONARY_WIDTH:
        need("part", "parts")
        need("l", check=_list)
        width = DICTIONARY_WIDTH[t]
        for rec in _items(msg.get("l")):
            # An item record may add the entity it builds and, for spoiling items, [res_id, trigger(, next_ticks)].
            widths = (2, 3, 5, 6) if t == "iprotos" else (width,)
            if not isinstance(rec, list) or len(rec) not in widths:
                out.append(f"{t}: record must have {width} values: {rec!r}")
            elif t == "iprotos" and len(rec) >= 3 and not isinstance(rec[2], str):
                out.append(f"iprotos: the third value is the entity it builds: {rec!r}")
            elif t == "iprotos" and len(rec) >= 5 and not (_int(rec[3]) and rec[3] >= 0 and rec[4] in (0, 1)):
                out.append(f"iprotos: spoil fields 4..5 must be result_id >= 0 and trigger 0/1: {rec!r}")
            elif t == "iprotos" and len(rec) == 6 and not (_int(rec[5]) and rec[5] > 0):
                out.append(f"iprotos: sixth value (next spoil ticks) must be positive integer: {rec!r}")
            elif not (_int(rec[0]) and isinstance(rec[1], str)):
                out.append(f"{t}: record must start with id and name: {rec!r}")
            elif t == "protos" and not (isinstance(rec[2], str) and all(_num(v) for v in rec[3:7]) and all(_int(v) for v in rec[7:12])):
                out.append(f"protos: bad record {rec!r}")
            elif t in ("tprotos", "fprotos") and not all(_int(v) for v in rec[2:5]):
                out.append(f"tprotos: bad colour {rec!r}")
    elif t == "chunk":
        need("cx", "cy")
        for k in ("rs", "rv", "n", "same"):
            if k in msg and not _int(msg[k]):
                out.append(f"chunk: {k} must be an integer")
        if "same" in msg:
            if "rs" not in msg:
                out.append("chunk: same needs rs")
        elif msg.get("none") is not True:
            need("parts")
            tiles = msg.get("tiles")
            if not isinstance(tiles, list) or len(tiles) % 2 or not all(_int(v) for v in tiles):
                out.append("chunk: tiles must be [id, count, ...] integers")
            elif sum(tiles[1::2]) != 1024:
                out.append(f"chunk: tiles cover {sum(tiles[1::2])} tiles, not 1024")
    elif t == "kept":
        need("rs")
        need("l", check=_list)
        l = msg.get("l")
        if isinstance(l, list) and (len(l) % 4 or not all(_int(v) for v in l)):
            out.append("kept: l must be [cx, cy, rv, n, ...] integers")
    elif t == "ents":
        need("cx", "cy", "part", "parts")
        need("e", check=_list)
        for rec in _items(msg.get("e")):
            out += entity_record_problems(rec, "ents")
            if isinstance(rec, list) and len(rec) >= 4 and _int(rec[2]) and _int(rec[3]):
                if (rec[2] // 256 // 32, rec[3] // 256 // 32) != (msg.get("cx"), msg.get("cy")):
                    out.append(f"ents: entity {rec!r} is not inside chunk ({msg.get('cx')}, {msg.get('cy')})")
    elif t == "dec":
        need("cx", "cy", "part", "parts")
        l = msg.get("l")
        if not _list(l) or len(_items(l)) % 4 or not all(_int(v) for v in _items(l)):
            out.append("dec: l must be [decorative id, x, y, amount, ...] integers")
        else:
            items = _items(l)
            for i in range(0, len(items), 4):
                if not (0 <= items[i + 1] < 32 and 0 <= items[i + 2] < 32 and items[i] > 0 and items[i + 3] > 0):
                    out.append(f"dec: decorative {items[i:i + 4]!r} must be an id, a tile within the chunk and an amount")
                    break
    elif t == "tv":
        # (tree_watch.lua) How trees of a chunk look now: bands of four rows `b` (a bit each), and in them the trees that aren't
        # whole: [x, y in the chunk (1/256), leaves lost + 16 * greyed, ...].
        need("cx", "cy", "b")
        l = msg.get("l")
        if not (_int(msg.get("b")) and 1 <= msg["b"] <= 255):
            out.append(f"tv: b is 1-255: {msg.get('b')!r}")
        elif not _list(l) or len(_items(l)) % 3 or not all(_int(v) for v in _items(l)):
            out.append("tv: l must be flat groups of 3 integers")
        else:
            for i in range(0, len(_items(l)), 3):
                x, y, state = _items(l)[i:i + 3]
                if not (0 <= x < FIXED_CHUNK and 0 <= y < FIXED_CHUNK and 1 <= state <= 255 and msg["b"] >> (y // 1024) & 1):
                    out.append(f"tv: bad tree {[x, y, state]!r} for bands {msg['b']}")
                    break
    elif t == "crp":
        # (remains.lua) A chunk's stumps and dead enemies: [corpse prototype, what died, x, y (1/256), direction, variation, ...].
        need("cx", "cy")
        l = msg.get("l")
        if not _list(l) or len(_items(l)) % CRP_WIDTH or not all(_int(v) for v in _items(l)):
            out.append(f"crp: l must be flat groups of {CRP_WIDTH} integers")
        else:
            rows = [_items(l)[i:i + CRP_WIDTH] for i in range(0, len(_items(l)), CRP_WIDTH)]
            if "off" in msg and (rows or msg["off"] not in (0, 1)):
                out.append(f"crp: off is 0 or 1, on an empty list only: {msg['off']!r}")
            if len(rows) > 256:
                out.append(f"crp: at most 256 a chunk: {len(rows)}")
            for r in rows:
                if r[0] <= 0 or r[1] < 0 or not 0 <= r[4] < 16 or r[5] < 0 or (r[2] // 8192, r[3] // 8192) != (msg.get("cx"), msg.get("cy")):
                    out.append(f"crp: bad record: {r!r}")
                    break
    elif t in ("add", "upd"):
        out += entity_record_problems(msg.get("e"), t)
    elif t in ("del", "died"):
        need("u", "p", "x", "y")
        if t == "del" and "by" in msg and msg["by"] not in ("p", "r"):
            out.append(f"del: by must be \"p\" (a player) or \"r\" (a robot): {msg['by']!r}")
        if t == "died":
            for f in ("cx", "cy"):
                if f in msg and not _int(msg[f]):
                    out.append(f"died: {f} must be an integer: {msg[f]!r}")
            if "dt" in msg and not isinstance(msg["dt"], str):
                out.append(f"died: dt must be a string: {msg['dt']!r}")
            if "dmg" in msg and (not _int(msg["dmg"]) or msg["dmg"] < 0):
                out.append(f"died: dmg must be an integer >= 0: {msg['dmg']!r}")
            if "src" in msg and not isinstance(msg["src"], str):
                out.append(f"died: src must be a string: {msg['src']!r}")
    elif t == "mnd":
        need("u", "p", "x", "y")
        if msg.get("g") not in (0, 1) or msg.get("gi", 0) not in (0, 1):
            out.append(f"mnd: g (gone) and gi (an item on the ground) are 0 or 1: {msg!r}")
        l = msg.get("l")
        if not (_list(l) and all(isinstance(r, list) and len(r) == 2 and isinstance(r[0], str) and _int(r[1]) and r[1] > 0
                                 for r in _items(l))):
            out.append(f"mnd: l must be [[item, count > 0], ...]: {l!r}")
    elif t == "pku":
        need("k")
        l = msg.get("l")
        # [item, count, x, y, lane key, unique id, left, item id]: lane key and unique id both 0 on the ground,
        # both set on a belt.
        if not (isinstance(l, list) and l and all(
                isinstance(r, list) and len(r) == 8 and isinstance(r[0], str) and r[0] != "" and all(_int(v) for v in r[1:])
                and r[1] > 0 and r[4] >= 0 and r[5] >= 0 and r[6] >= 0 and r[7] >= 0 and (r[4] == 0) == (r[5] == 0)
                for r in l)):
            out.append(f"pku: l must be [[item, count > 0, x, y, lane key, unique id, left, item id], ...]: {l!r}")
    elif t == "tiles":
        l = msg.get("l")
        if not isinstance(l, list) or len(l) % 3 or not all(_int(v) for v in l):
            out.append("tiles: l must be [x, y, id, ...] integers")
    elif t == "st":
        l = msg.get("l")
        if not _list(l) or len(_items(l)) % 2 or not all(_int(v) for v in _items(l)) \
                or not all(v in (0, 1, 2, 3, 4, 5) for v in _items(l)[1::2]):
            out.append("st: l must be [unit, state 0-5, ...]")
        # K10: lit lamps' colours, [unit, 0xRRGGBB or -1 (white, the plain light), ...]; never empty.
        lc = msg.get("lc")
        if "lc" in msg and not (isinstance(lc, list) and lc and len(lc) % 2 == 0 and all(_int(v) for v in lc)
                                and all(v == -1 or 0 <= v <= 0xFFFFFF for v in lc[1::2])):
            out.append(f"st: lc must be [unit, colour 0xRRGGBB or -1, ...]: {lc!r}")
        # K20: lit lamps set to Always on (shining by day too), [unit, 1 or 0, ...]; never empty.
        ao = msg.get("ao")
        if "ao" in msg and not (isinstance(ao, list) and ao and len(ao) % 2 == 0 and all(_int(v) for v in ao)
                                and all(v in (0, 1) for v in ao[1::2])):
            out.append(f"st: ao must be [unit, 0/1, ...]: {ao!r}")
        if "lc" not in msg and "ao" not in msg and not _items(l):
            out.append("st: an empty l comes only with lc or ao")
    elif t == "mst":
        # (machine_state.lua) Each machine's status and second byte, those that changed: [unit, status + 256 * second, ...];
        # for a client whose hello says mt, a beacon's two tiers above those, two bits each.
        l = msg.get("l")
        if not _list(l) or len(_items(l)) % 2 or not all(_int(v) for v in _items(l)):
            out.append("mst: l must be [unit, value, ...] integers, or empty (forget them all)")
        elif any(u <= 0 for u in _items(l)[::2]) or any(not 0 <= v < 2 ** 20 for v in _items(l)[1::2]):
            out.append("mst: a unit is above 0, a value 0 to 1048575")
    elif t == "mv":
        need("part", "parts")
        if msg.get("z", 1) != 1:
            out.append(f"mv: z must be 1 (delta-coded) or absent: {msg.get('z')!r}")
        if "p" in msg and not (_int(msg["p"]) and msg["p"] >= 1):
            out.append(f"mv: p (ticks between updates) must be a positive integer: {msg['p']!r}")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not isinstance(rec, list) or len(rec) not in (4, 5) or not all(_int(v) for v in rec):
                out.append(f"mv: mover must be 4 or 5 integers: {rec!r}")
    elif t == "rb":
        need("part", "parts", "p", "sm")
        if _int(msg.get("p")) and msg["p"] < 1:
            out.append(f"rb: p must be >= 1: {msg['p']!r}")
        if _int(msg.get("sm")) and msg["sm"] < 1:
            out.append(f"rb: sm (speed multiplier x 1000) must be >= 1: {msg['sm']!r}")
        if "snap" in msg and msg["snap"] not in (0, 1):
            out.append(f"rb: snap must be 0 or 1: {msg['snap']!r}")
        u = msg.get("u")
        if not _list(u) or len(_items(u)) % RB_STRIDE or not all(_int(v) for v in _items(u)):
            out.append(f"rb: u must be flat groups of {RB_STRIDE} integers")
        else:
            items = _items(u)
            for i in range(0, len(items), RB_STRIDE):
                ori, fl = items[i + 9], items[i + 10]
                if not (0 <= ori <= 1000) or fl < 0:
                    out.append(f"rb: bad ori/flags in record: {items[i:i + RB_STRIDE]!r}")
        g = msg.get("g")
        if "g" in msg and (not _list(g) or not all(_int(v) for v in _items(g))):
            out.append(f"rb: g must be a list of integers: {g!r}")
    elif t == "hsw":
        # (hand_puts, belt_sim_hand.lua) Inserters' swings: flat groups of HSW_WIDTH integers
        # [kind, unit, tick, item, count, quality, ticks, belt, line, place, since pickup].
        need("k", "part", "parts")
        l = msg.get("l")
        if not _list(l) or len(_items(l)) % HSW_WIDTH or not all(_int(v) for v in _items(l)):
            out.append(f"hsw: l must be flat groups of {HSW_WIDTH} integers")
        elif msg.get("z", 0) != 1:
            for i in range(0, len(_items(l)), HSW_WIDTH):
                r = _items(l)[i:i + HSW_WIDTH]
                if not (1 <= r[0] <= 5) or r[1] <= 0 or r[2] < 0 or r[4] < 0 or r[6] < 0 or r[8] < 0 or r[9] < -1:
                    out.append(f"hsw: bad record: {r!r}")
                    break
        if "bs" in msg:
            bs = msg.get("bs")
            if not _list(bs) or len(_items(bs)) % 2 or not all(_int(v) for v in _items(bs)):
                out.append(f"hsw: bs must be flat pairs of integers: {bs!r}")
            else:
                b_items = _items(bs)
                for i in range(0, len(b_items), 2):
                    if b_items[i] <= 0 or not (1 <= b_items[i + 1] <= 16):
                        out.append(f"hsw: bad bs pair: {b_items[i:i + 2]!r}")
                        break
    elif t == "ef":
        # (edge_flow, belt_sim_edge.lua) Runs of the lanes leading out of the square: flat groups of EF_WIDTH integers
        # [lane key, start tick, distance (1/256 tile; -1 open, -2 handed back), ticks]; delta-coded for a `z` client.
        need("k", "part", "parts")
        l = msg.get("l")
        if not _list(l) or len(_items(l)) % EF_WIDTH or not all(_int(v) for v in _items(l)):
            out.append(f"ef: l must be flat groups of {EF_WIDTH} integers")
        elif msg.get("z", 0) != 1:
            for i in range(0, len(_items(l)), EF_WIDTH):
                r = _items(l)[i:i + EF_WIDTH]
                if r[0] <= 0 or r[1] < 0 or r[2] < -2 or r[3] < 0 or (r[2] != -2 and r[3] < 1):
                    out.append(f"ef: bad record: {r!r}")
                    break
    elif t == "pb":
        # (playback, belt_playback.lua) The lanes near the camera read whole this tick, those that changed: see _pb_body.
        need("k", "e", "on", "part", "parts")
        n, l, d, qu = (_items(msg.get(f, [])) for f in ("n", "l", "d", "qu"))
        if not all(_list(msg.get(f)) for f in ("n", "l", "d")) or not all(_int(v) for f in (n, l, d) for v in f):
            out.append("pb: n, l and d must be lists of integers")
        elif not (4 <= msg.get("e", 0) <= 12 and msg.get("on") in (0, 1) and 1 <= msg.get("part", 0) <= msg.get("parts", 0) <= 255):
            out.append(f"pb: bad head: {({f: msg.get(f) for f in ('e', 'on', 'part', 'parts')})!r}")
        elif msg["on"] == 0 and (n or l or d or qu):
            out.append("pb: on 0 says nothing else")
        else:
            if len(n) % 3 or any(not (0 <= n[i] < 2 ** 32 and 0 <= n[i + 1] < 65536 and 1 <= n[i + 2] <= 4) for i in range(0, len(n) - 2, 3)):
                out.append("pb: n must be [uid, item id, stack 1-4] groups")
            if any(key <= 0 for key in d):
                out.append("pb: d must be lane keys")
            if len(qu) % 2 or not all(_int(qu[i]) and isinstance(qu[i + 1], str) for i in range(0, len(qu) - 1, 2)):
                out.append(f"pb: qu must be [uid, quality name] pairs: {qu[:6]!r}")
            try:
                for key, items in pb_lanes(l):
                    places = [p for _, p in items]
                    if key <= 0 or places != sorted(places) or any(not (0 <= u < 2 ** 32 and 0 <= p < 65536) for u, p in items):
                        out.append(f"pb: bad lane {key}: {items!r}")
                        break
            except ValueError as err:
                out.append(f"pb: {err}")
    elif t in ("bi", "ih", "ie", "gi", "fl", "pw", "ht"):
        need("part", "parts")
        l = msg.get("l")
        width = {"gi": 3, "fl": 6, "pw": 2, "ht": 2, "ie": 9}.get(t, 4)
        if not _list(l) or len(_items(l)) % width or not all(_int(v) for v in _items(l)):
            out.append(f"{t}: l must be flat groups of {width} integers")
        elif t == "ht" and "hr" in msg and not (
                _list(msg["hr"]) and len(_items(msg["hr"])) % 3 == 0 and all(_int(v) and v >= 0 for v in _items(msg["hr"]))):
            out.append(f"ht: hr must be [entity prototype id, minimum glow, maximum temperature, ...]: {msg['hr']!r}")
        elif t in ("bi", "ih", "ie") and msg.get("z", 1) != 1:
            out.append(f"{t}: z must be 1 (delta-coded) or absent: {msg.get('z')!r}")
        elif t in ("bi", "ih", "ie") and "p" in msg and not (_int(msg["p"]) and msg["p"] >= 1):
            out.append(f"{t}: p (ticks between updates) must be a positive integer: {msg['p']!r}")
        elif t == "ie" and not (_int(msg.get("n")) and msg["n"] >= 1):
            out.append(f"ie: n (the ticks the events cover) must be a positive integer: {msg.get('n')!r}")
        elif t == "ie" and msg.get("z", 0) != 1 and any(not (1 <= v <= 6) for v in _items(l)[::9]):
            out.append(f"ie: each record's kind must be 1-6: {_items(l)[:9]!r}")
        elif t == "ie" and "sp" in msg and (
                not _list(msg["sp"]) or len(_items(msg["sp"])) % 2 or not all(_int(v) and v > 0 for v in _items(msg["sp"]))):
            out.append(f"ie: sp must be [unique id (>0), spoil_tick (>0), ...]: {msg['sp']!r}")
        elif t == "bi" and any(k in msg for k in ("fx", "fy", "fr")) and not (
                all(_int(msg.get(k)) for k in ("fx", "fy", "fr")) and msg["fr"] >= 0):
            out.append(f"bi: fx, fy (1/256 tile) and fr (tiles, >= 0) come together, as integers: {msg.get('fx')!r} {msg.get('fy')!r} {msg.get('fr')!r}")
        elif t == "bi" and "w" in msg and not (_int(msg["w"]) and msg["w"] >= 0):
            out.append(f"bi: w (the update's work units) must be a non-negative integer: {msg['w']!r}")
        elif t == "bi" and "ln" in msg and not (
                _list(msg["ln"]) and len(_items(msg["ln"])) % 2 == 0 and all(_int(v) and v >= 0 for v in _items(msg["ln"]))
                and sum(_items(msg["ln"])[1::2]) == len(_items(l)) // 4):
            out.append(f"bi: ln must be [lane key, count, ...] (non-negative integers) whose counts add up to the part's items: {msg['ln']!r}")
        elif t == "bi" and "dl" in msg and not (_list(msg["dl"]) and all(_int(v) and v > 0 for v in _items(msg["dl"]))):
            out.append(f"bi: dl must be a list of lane keys (positive integers): {msg['dl']!r}")
        elif t == "bi" and "st" in msg and not (
                _list(msg["st"]) and len(_items(msg["st"])) % 2 == 0 and all(_int(v) for v in _items(msg["st"]))
                and all(2 <= v <= 4 for v in _items(msg["st"])[1::2])):
            out.append(f"bi: st must be [unique id, stack size (2-4), ...] as integers: {msg['st']!r}")
        elif t == "pw" and not all(v in (0, 1, 2) for v in _items(l)[1::2]):
            out.append(f"pw: states must be 0 (no power), 1 (low power) or 2 (not connected): {l!r}")
    elif t == "btrace":
        if not all(_int(msg.get(k)) for k in ("part", "parts", "lost", "missing")) or not (
                1 <= msg["part"] <= msg["parts"] <= 40 and min(msg["lost"], msg["missing"]) >= 0):
            out.append("btrace: invalid part or omission counters")
        totals = msg.get("totals", {})
        if totals != [] and (not isinstance(totals, dict) or any(
                not isinstance(key, str) or not _int(n) or n < 0 for key, n in totals.items())):
            out.append("btrace: invalid per-trigger totals")
        rows = msg.get("rows")
        if not _num(msg.get("sp")) or not _list(rows) or len(_items(rows)) > 40:
            out.append("btrace: missing game speed or invalid row count")
        elif any(not isinstance(row, list) or len(row) != 10 or not isinstance(row[1], str)
                 or not all(_int(v) for v in row[:1] + row[2:]) for row in _items(rows)):
            out.append("btrace: expected lane, trigger, count, kind and six coordinates")
        if "fr_meta" in msg:
            fm = msg["fr_meta"]
            if fm != []:
                if not isinstance(fm, dict):
                    out.append("btrace: fr_meta must be a dict or empty list")
                else:
                    bc = fm.get("by_cause")
                    if bc is not None and bc != []:
                        if not isinstance(bc, dict) or any(
                                not isinstance(ck, str) or not isinstance(cv, list) or len(cv) != 8
                                or not all(_num(x) for x in cv) for ck, cv in bc.items()):
                            out.append("btrace: invalid fr_meta.by_cause")
                    for fk in ("dc_total", "dc_reused", "dup_suppressed", "reads_avoided"):
                        if fk in fm and not (_int(fm[fk]) and fm[fk] >= 0):
                            out.append(f"btrace: invalid fr_meta.{fk}")
                    ch = fm.get("chains")
                    if ch is not None and ch != []:
                        if not isinstance(ch, dict) or any(
                                not isinstance(ck, str) or not isinstance(cv, str) for ck, cv in ch.items()):
                            out.append("btrace: invalid fr_meta.chains")
        if "sp_bridge" in msg:
            sb = msg["sp_bridge"]
            if sb != []:
                if not isinstance(sb, dict):
                    out.append("btrace: sp_bridge must be a dict or empty list")
                else:
                    if "checks_avoided" in sb and not (_int(sb["checks_avoided"]) and sb["checks_avoided"] >= 0):
                        out.append("btrace: invalid sp_bridge.checks_avoided")
                    bu = sb.get("by_unit")
                    if bu is not None and bu != []:
                        if not isinstance(bu, dict) or any(
                                not isinstance(uk, str) or not isinstance(uv, list) or len(uv) != 2
                                or not (_int(uv[0]) and uv[0] >= 0) or not isinstance(uv[1], str)
                                for uk, uv in bu.items()):
                            out.append("btrace: invalid sp_bridge.by_unit")
    elif t == "bs":
        out += bs_problems(msg)
    elif t == "en":
        l = msg.get("l")
        if not _list(l) or not _items(l) or len(_items(l)) % 3 or not all(_int(v) for v in _items(l)):
            out.append("en: l must be flat groups of 3 integers (unit, target x, target y), not empty")
        elif not all(v > 0 for v in _items(l)[0::3]):
            out.append(f"en: units must be positive: {l!r}")
    elif t == "pol":
        need("si", "w")
        w = msg.get("w")
        if _int(w) and w > 0:
            need("cx", "cy", "md")
            l = msg.get("l")
            if not _list(l) or len(_items(l)) != w * w or not all(_int(v) and v >= 0 for v in _items(l)):
                out.append(f"pol: l must be w * w whole, non-negative pollution amounts, row by row: {msg!r}")
        elif _int(w) and w < 0:
            out.append(f"pol: w must be 0 (none) or the square's side in chunks: {msg!r}")
    elif t == "pols":
        need("si", "md")
        if _int(msg.get("md")) and msg["md"] < 1:
            out.append(f"pols: md must be >= 1: {msg['md']!r}")
        l = msg.get("l")
        if not isinstance(l, list) or len(l) % 3 or not all(_int(v) for v in l):
            out.append(f"pols: l must be [cx, cy, amount, ...] integers: {l!r}")
        elif any(l[i] < 0 for i in range(2, len(l), 3)):
            out.append(f"pols: amounts must be >= 0: {l!r}")
    elif t == "sky":
        need("d", "n")
        if _int(msg.get("d")) and _int(msg.get("n")) and not (0 <= msg["d"] < 1000 and 0 <= msg["n"] <= 1000):
            out.append(f"sky: d and n must be thousandths: {msg!r}")
        if msg.get("ad", 1) != 1:
            out.append(f"sky: ad is 1 or left out: {msg['ad']!r}")
    elif t == "me":
        need("u", "x", "y", "d", "w", "hp", "q")
        if "csi" in msg:
            need("csi", check=lambda v: isinstance(v, int) and v > 0)
        if "m" in msg:
            need("m", "mx", "my")
        if "mhp" in msg:
            need("mhp")
        if "sh" in msg and msg["sh"] not in (0, 1):
            out.append(f"me: sh must be 0 or 1: {msg['sh']!r}")
        if "a" in msg and not (_int(msg["a"]) and 0 <= msg["a"] < 1000):
            out.append(f"me: a must be thousandths of a turn: {msg['a']!r}")
        if "vo" in msg and not (_int(msg["vo"]) and 0 <= msg["vo"] < 1000):
            out.append(f"me: vo must be thousandths of a turn: {msg['vo']!r}")
        if ("sd" in msg) != ("msd" in msg):
            out.append(f"me: sd (shield) and msd (most shield) come together: {msg!r}")
        elif "sd" in msg:
            need("sd", "msd")
        if "hub" in msg:
            need("hub")
        if "pas" in msg and msg["pas"] != 1:
            out.append(f"me: pas is 1 for a passenger, else left out: {msg['pas']!r}")
        if "fl" in msg and msg["fl"] != 1:
            out.append(f"me: fl is 1 while flying, else left out: {msg['fl']!r}")
        if ("fl" in msg) != ("fh" in msg):
            out.append(f"me: fl (flying) and fh (flight height) come together: {msg!r}")
        elif "fh" in msg and not (_int(msg["fh"]) and msg["fh"] >= 0):
            out.append(f"me: fh must be thousandths of a tile, 0 or more: {msg['fh']!r}")
        if "rp" in msg:
            # K13: repairing, and where (the target's position).
            need("rx", "ry")
            if msg["rp"] != 1:
                out.append(f"me: rp is 1 while repairing, else left out: {msg['rp']!r}")
        if "pod" in msg:
            need("pod", "gx", "gy", "up")
            if not isinstance(msg.get("ps"), str):
                out.append(f"me: ps (the pod's state) must be a string: {msg.get('ps')!r}")
            if msg.get("up") not in (0, 1):
                out.append(f"me: up must be 0 or 1: {msg.get('up')!r}")
    elif t == "eq":
        out += equipment_grid_problems(msg)
    elif t == "cinfo":
        need("craft", "mine", "run", "speed", "eqmv", "reach", "build", "rreach", "pick", "loot", "drop", "invb", "eqinv",
             "trash", "hp", "hpb", "robots", "slots")
        if "mwf" in msg and msg["mwf"] not in (0, 1):
            out.append(f"cinfo: mwf must be 0 or 1: {msg['mwf']!r}")
        if "cde" in msg and msg["cde"] not in (0, 1):
            out.append(f"cinfo: cde must be 0 or 1: {msg['cde']!r}")
    elif t == "dead":
        need("left")
        if ("x" in msg) != ("y" in msg):
            out.append(f"dead: x and y come together: {msg!r}")
        elif "x" in msg:
            need("x", "y")
    elif t == "won":
        need("w", "sa", check=lambda v: v in (0, 1))
        need("played", check=lambda v: _int(v) and v >= 0)
        need("lv", check=lambda v: isinstance(v, str))
    elif t == "goal":
        need("text", check=lambda v: v == "" or localised_ok(v))
        need("lv", check=lambda v: isinstance(v, str))
        if "cp" in msg and not isinstance(msg["cp"], str):
            out.append(f"goal: cp must be the campaign's name: {msg['cp']!r}")
    elif t == "bonus":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 3 and isinstance(rec[0], str) and _num(rec[1]) and _list(rec[2])
                    and all(isinstance(v, str) for v in _items(rec[2]))):
                out.append(f"bonus: entry must be [kind, value, [item names]]: {rec!r}")
    elif t == "perms":
        need("me", check=lambda v: isinstance(v, str))
        need("l", check=_list)
        if "on" in msg and msg["on"] not in (0, 1):
            out.append(f"perms: on is 0 or 1: {msg!r}")
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 2 and isinstance(rec[0], str) and _list(rec[1])
                    and all(isinstance(v, str) for v in _items(rec[1]))):
                out.append(f"perms: entry must be [group name, [player names]]: {rec!r}")
    elif t == "wfacts":
        if "ml" in msg:
            need("part", check=_int)
            need("parts", check=_int)
            need("ml", check=_list)
            for rec in _items(msg.get("ml")):
                if not (isinstance(rec, list) and len(rec) == 2 and all(isinstance(v, str) and v for v in rec)):
                    out.append(f"wfacts: a mod must be [name, version]: {rec!r}")
        else:
            for key in ("tk", "rd", "rt"):
                need(key, check=lambda v: _int(v) and v >= 0)
            for key in ("pf", "rk"):
                if key in msg and not (_int(msg[key]) and msg[key] >= 0):
                    out.append(f"wfacts: {key} must be a count: {msg[key]!r}")
            for key in ("vis", "un"):
                if key in msg and not (isinstance(msg[key], list) and msg[key] and all(isinstance(v, str) for v in msg[key])):
                    out.append(f"wfacts: {key} must be names, or not there: {msg[key]!r}")
            if _int(msg.get("rd")) and _int(msg.get("rt")) and msg["rd"] > msg["rt"]:
                out.append(f"wfacts: {msg['rd']} of {msg['rt']} technologies")
            if "sp" in msg and not (isinstance(msg["sp"], list) and msg["sp"] and all(
                    isinstance(r, list) and len(r) == 2 and isinstance(r[0], str) and r[0] and r[1] in (0, 1) for r in msg["sp"])):
                out.append(f"wfacts: sp must be [[science pack, 0 or 1], ...], or not there: {msg['sp']!r}")
            if "rc" in msg and not isinstance(msg["rc"], str):
                out.append(f"wfacts: rc must be a technology's name: {msg['rc']!r}")
            if msg.get("won", 0) not in (0, 1):
                out.append(f"wfacts: won must be 0 or 1: {msg['won']!r}")
    elif t == "mgui":
        # (Not sent to a client whose hello says `mg` 0, but for one last empty one when it turns them off.)
        need("ids", check=_list)
        need("l", check=_list)
        if not all(_int(i) for i in _items(msg.get("ids"))):
            out.append(f"mgui: ids must be element indexes: {msg.get('ids')!r}")
        roots = ("top", "left", "center", "screen", "relative")
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, dict) and _int(rec.get("i")) and rec.get("r") in roots and isinstance(rec.get("e"), dict)
                    and isinstance(rec["e"].get("t"), str)):
                out.append(f"mgui: entry must be {{i index, r root, e element tree}}: {rec!r}")
            elif "at" in rec and not (isinstance(rec["at"], list) and len(rec["at"]) == 2):
                out.append(f"mgui: at must be [x, y]: {rec!r}")
            else:
                stack = [rec["e"]]
                while stack:
                    node = stack.pop()
                    if not isinstance(node, dict):
                        continue
                    if "ix" in node and not _int(node["ix"]):
                        out.append(f"mgui: ix must be the element's index: {node!r}")
                    if "mw" in node and not isinstance(node["mw"], (int, float)):
                        out.append(f"mgui: mw must be a width in pixels: {node!r}")
                    if "sz" in node and not (isinstance(node["sz"], list) and len(node["sz"]) == 4 and all(_int(v) for v in node["sz"])):
                        out.append(f"mgui: sz must be [min w, max w, min h, max h]: {node!r}")
                    if "po" in node and not (isinstance(node["po"], list) and len(node["po"]) == 2 and all(_int(v) for v in node["po"])
                                             and _int(node.get("sf"))):
                        out.append(f"mgui: po must be [x, y] in 1/256 tile, with its surface sf: {node!r}")
                    if "zm" in node and not (_num(node["zm"]) and node["zm"] > 0):
                        out.append(f"mgui: zm must be a zoom above 0: {node!r}")
                    if ("ent" in node and not isinstance(node["ent"], str)) or ("u" in node and not _int(node["u"])):
                        out.append(f"mgui: ent must be an entity's name and u its unit number: {node!r}")
                    for flag in ("ml", "ck", "ig", "fs", "hs", "vs", "of"):
                        if flag in node and node[flag] is not True:
                            out.append(f"mgui: {flag} is true when present: {node!r}")
                    stack.extend(_items(node.get("a")))
                    for pair in _items(node.get("tb")):
                        stack.extend(_items(pair))
        if "ds" in msg and not (isinstance(msg["ds"], list) and len(msg["ds"]) == 3 and all(isinstance(v, (int, float)) for v in msg["ds"])):
            out.append(f"mgui: ds must be [width, height, scale]: {msg['ds']!r}")
    elif t == "pl":
        need("me", "u")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) in (11, 12) and _int(rec[0]) and isinstance(rec[1], str) and rec[2] in (0, 1)
                    and all(_int(v) and 0 <= v <= 255 for v in rec[3:6]) and _int(rec[6]) and isinstance(rec[7], str)
                    and rec[8] in (0, 1) and _int(rec[9]) and isinstance(rec[10], str)
                    and all(isinstance(v, str) for v in rec[11:])):
                out.append(f"pl: entry must be [index, name, connected 0/1, r, g, b, character unit, surface, admin 0/1, "
                           f"afk ticks, tag, armour?]: {rec!r}")
    elif t == "plp":
        need("si")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 4 and all(_int(v) for v in rec) and rec[0] > 0 and 0 <= rec[3] < 16):
                out.append(f"plp: entry must be [player index, x, y (1/256 tile), direction 0-15]: {rec!r}")
    elif t == "guns":
        need("sel")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) in (3, 5) and isinstance(rec[0], str) and isinstance(rec[1], str)
                    and all(_int(v) for v in rec[2:])):
                out.append(f"guns: slot must be [gun, ammo, count, rounds?, magazine size?]: {rec!r}")
        if "v" in msg and not (_int(msg["v"]) and msg["v"] >= 0):
            out.append(f"guns: v must be the vehicle's unit number: {msg!r}")
    elif t == "ts":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) in (4, 6) and all(_int(v) for v in rec)
                    and 0 <= rec[1] < 1000 and rec[2] >= 0 and rec[3] >= 0):
                out.append(f"ts: entry must be [unit, orientation 0-999, shots, gun, target x?, target y?]: {rec!r}")
    elif t == "tf":
        need("u", "x", "y")
        if _int(msg.get("u")) and msg["u"] <= 0:
            out.append(f"tf: u must be the turret's unit number: {msg!r}")
    elif t == "afx":
        # (Its kind is `fx`: the transport writes the tick over `k`.)
        need("u", "x", "y")
        if msg.get("fx") not in ("blood", "burn"):
            out.append(f"afx: fx must be blood or burn: {msg.get('fx')!r}")
        if _int(msg.get("u")) and msg["u"] < 0:
            out.append(f"afx: u must be a unit number, or 0 for a character without one: {msg['u']!r}")
        for f in ("cx", "cy"):
            if f in msg and not _int(msg[f]):
                out.append(f"afx: {f} must be an integer: {msg[f]!r}")
        if "dt" in msg and not isinstance(msg["dt"], str):
            out.append(f"afx: dt must be a string: {msg['dt']!r}")
        if "dmg" in msg and (not _int(msg["dmg"]) or msg["dmg"] < 0):
            out.append(f"afx: dmg must be an integer >= 0: {msg['dmg']!r}")
        if "hp" in msg and (not _int(msg["hp"]) or not (0 <= msg["hp"] <= 1000)):
            out.append(f"afx: hp must be an integer 0..1000: {msg['hp']!r}")
        if "src" in msg and not isinstance(msg["src"], str):
            out.append(f"afx: src must be a string: {msg['src']!r}")
    elif t == "atk":
        # An enemy unit's melee attack landed (combat.lua attack_cue): its attack roar.
        need("u", "p", "x", "y")
        if _int(msg.get("u")) and msg["u"] <= 0:
            out.append(f"atk: u must be the attacker's unit number: {msg['u']!r}")
        if _int(msg.get("p")) and msg["p"] <= 0:
            out.append(f"atk: p must be a prototype id: {msg['p']!r}")
    elif t == "hp":
        need("part", "parts")
        l = msg.get("l")
        if not _list(l) or len(_items(l)) % 2 or not all(_int(v) for v in _items(l)):
            out.append("hp: l must be flat pairs of integers")
        elif not all(0 <= v <= 1000 for v in _items(l)[1::2]):
            out.append(f"hp: health must be thousandths: {l!r}")
        s = msg.get("s", [])
        if not _list(s) or len(_items(s)) % 2 or not all(_int(v) for v in _items(s)) or not all(0 <= v <= 1000 for v in _items(s)[1::2]):
            out.append(f"hp: s must be flat pairs of [unit, shield in thousandths]: {s!r}")
        if "v" in msg or "vs" in msg:
            need("v", "vs")
    elif t == "inv":
        out += item_counts_problems(msg.get("l"), "inv")
    elif t == "gui":
        out += gui_problems(msg)
    elif t == "chart":
        # `same`: the client's picture (its stamp) is still the chunk's: only the live parts come, no n.
        if "same" in msg:
            need("cx", "cy", "same")
            if not (_int(msg["same"]) and msg["same"] >= 0) or "px" in msg or "pal" in msg:
                out.append(f"chart: same is a stamp (a whole number >= 0) and comes without a picture: {msg.get('same')!r}")
        else:
            need("cx", "cy", "n")
        if "st" in msg and not (_int(msg["st"]) and msg["st"] >= 0 and _int(msg.get("n")) and msg["n"] > 0):
            out.append(f"chart: st is a stamp (a whole number >= 0) on a chart with a picture: {msg['st']!r}")
        if "si" in msg:
            need("si")
        n = msg.get("n", 0)
        if _int(n) and n > 0:
            if n not in (1, 2, 4, 8, 16):
                out.append(f"chart: n must be 32 / (2, 4, 8, 16 or 32): {n!r}")
            pal, px = msg.get("pal"), msg.get("px")
            if not (isinstance(pal, list) and pal and all(
                    isinstance(c, list) and len(c) == 3 and all(_int(v) and 0 <= v <= 255 for v in c) for c in pal)):
                out.append(f"chart: pal must be [[r, g, b], ...] (0-255): {pal!r}")
                pal = []
            if not (isinstance(px, list) and len(px) == n * n and all(_int(v) and 0 <= v < len(pal) for v in px)):
                out.append(f"chart: px must be n * n indices into pal: {px!r}")
        elif n != 0:
            out.append(f"chart: n must be 0 (not charted) or the side in pixels: {n!r}")
        if "pol" in msg and not (_int(msg["pol"]) and msg["pol"] >= 0):
            out.append(f"chart: pol must be a whole number >= 0: {msg['pol']!r}")
        ov = msg.get("ov")
        if ov is not None:
            sizes = {"e": 4, "w": 5, "t": 4, "l": 5, "s": 4, "g": 4, "c": 4, "b": 3, "a": 4}
            # A stop's state (0, 1 disabled, 2 full) and a chain signal's chain state come after.
            longer = {"s": 5, "g": 5}
            if not isinstance(ov, list):
                out.append(f"chart: ov must be a list: {ov!r}")
            else:
                for r in ov:
                    if not (isinstance(r, list) and r and r[0] in sizes and len(r) in (sizes[r[0]], longer.get(r[0], 0))
                            and _int(r[1]) and _int(r[2])):
                        out.append(f"chart: ov entries are [kind, x, y, ...] (e t l s g c b a): {r!r}")
                        break
                    if r[0] in ("e", "t", "l", "a") and not all(isinstance(v, (int, float)) and v >= 0 for v in r[3:]):
                        out.append(f"chart: ov radii must be numbers >= 0: {r!r}")
                    if r[0] == "w" and not (_int(r[3]) and _int(r[4])):
                        out.append(f"chart: ov wire needs the other pole's x, y: {r!r}")
                    if r[0] in ("s", "c") and not isinstance(r[3], str):
                        out.append(f"chart: ov {r[0]} needs a name: {r!r}")
                    if r[0] == "g" and r[3] not in (0, 1, 2, 3):
                        out.append(f"chart: ov signal state must be 0-3: {r!r}")
                    if r[0] == "g" and len(r) == 5 and r[4] not in (0, 1, 2, 3):
                        out.append(f"chart: ov chain signal state must be 0-3: {r!r}")
                    if r[0] == "s" and len(r) == 5 and r[4] not in (0, 1, 2):
                        out.append(f"chart: ov stop state must be 0 (normal), 1 (disabled) or 2 (full): {r!r}")
        rc = msg.get("rc")
        if rc is not None:
            if not isinstance(rc, list):
                out.append(f"chart: rc must be a list: {rc!r}")
            else:
                for r in rc:
                    if not (isinstance(r, list) and len(r) in (8, 9) and isinstance(r[0], str) and r[0]
                            and _int(r[1]) and _int(r[2]) and _int(r[3]) and r[3] >= 0
                            and _int(r[4]) and r[4] >= 1 and _int(r[5]) and r[5] >= 1
                            and _int(r[6]) and _int(r[7])
                            and (len(r) == 8 or (_int(r[8]) and r[8] >= 0))):
                        out.append(f"chart: rc entries must be [name, cx8, cy8, a, c, r, fx, fy, y?]: {r!r}")
                        break
    elif t == "planet":
        need("name", check=lambda v: isinstance(v, str))
        props = msg.get("props")
        if not (isinstance(props, dict) or props == []) or not all(isinstance(k, str) and _num(v) for k, v in (props or {}).items()):
            out.append(f"planet: props is {{property: value}}: {props!r}")
        for k in ("day", "always", "mb", "sol", "dusk", "evening", "morning", "dawn"):
            if k in msg and not _int(msg[k]):
                out.append(f"planet: {k} must be an integer: {msg[k]!r}")
        if not (_list(msg.get("heat")) and all(isinstance(h, list) and len(h) == 2 and _int(h[0]) and _num(h[1])
                                                for h in _items(msg.get("heat")))):
            out.append(f"planet: heat is [[entity prototype id, heating radius], ...]: {msg.get('heat')!r}")
        if "nb" in msg and not (_list(msg["nb"]) and all(isinstance(r, list) and len(r) == 4 and _int(r[0]) and isinstance(r[1], str)
                                                        and _num(r[2]) and _num(r[3]) for r in _items(msg["nb"]))):
            out.append(f"planet: nb is [[entity prototype id, property, min, max], ...]: {msg['nb']!r}")
        if "lut" in msg and not (_list(msg["lut"]) and all(isinstance(r, list) and len(r) == 2 and _int(r[0]) and isinstance(r[1], str)
                                                         and "__" not in r[1] for r in _items(msg["lut"]))):
            out.append(f"planet: lut is [[daytime in thousandths, 'mod/path' or ''], ...]: {msg['lut']!r}")
        if "ic" in msg and msg["ic"] != 1:
            out.append(f"planet: ic is 1 or left out: {msg['ic']!r}")
    elif t == "seg":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 3 and _int(rec[0]) and _int(rec[1]) and _list(rec[2])
                    and len(_items(rec[2])) % 4 == 0 and all(_int(v) for v in _items(rec[2]))):
                out.append(f"seg: entry must be [unit, proto id, [segment proto id, x, y, orientation, ...]]: {rec!r}")
    elif t == "lt":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 3 and _int(rec[0]) and _int(rec[1]) and rec[2] in (0, 1)):
                out.append(f"lt: strike must be [x, y, caught 0/1]: {rec!r}")
        if "f" in msg and not (isinstance(msg["f"], list) and len(msg["f"]) == 9 and all(_int(v) for v in msg["f"]) and min(msg["f"][2:]) >= 0):
            out.append(f"lt: f must be [x, y, strength, duration, ease in, ease out, delay, full distance, distance]: {msg['f']!r}")
    elif t == "legs":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 2 and _int(rec[0]) and _list(rec[1])
                    and len(_items(rec[1])) % 2 == 0 and all(_int(v) for v in _items(rec[1]))):
                out.append(f"legs: entry must be [unit, [x, y, ...]]: {rec!r}")
    elif t == "cp":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) in (4, 6) and _int(rec[0]) and all(isinstance(v, str) for v in rec[1:4])
                    and all(_int(v) for v in rec[4:])):
                out.append(f"cp: entry must be [unit, state, destination type, destination surface(, landing x, y)]: {rec!r}")
    elif t in ("pg", "sp", "fz", "bf"):
        if t == "bf":
            need("part", "parts")
        l = msg.get("l")
        width = {"pg": 4, "sp": 2, "fz": 1, "bf": 2}[t]
        if not (_list(l) and len(_items(l)) % width == 0 and all(_int(v) for v in _items(l))):
            out.append(f"{t}: l must be flat groups of {width} integers: {l!r}")
        elif t in ("pg", "bf") and not all(0 <= v <= 1000 for v in _items(l)[width - 1::width]):
            out.append(f"{t}: growth or freshness is in thousandths: {l!r}")
        if t == "fz" and ("cx" in msg or "cy" in msg):
            need("cx", "cy")  # one 32 x 32 cell's list, for a client whose hello says fzc
    elif t == "pj":
        # Flat groups: p [id, name, x, y], b [id, name, sx, sy, tx, ty], x [name, x, y], e [id, x, y].
        for key, width, names in (("p", 4, (1,)), ("b", 6, (1,)), ("x", 3, (0,)), ("e", 3, ())):
            l = msg.get(key)
            items = _items(l) if _list(l) else None
            if items is None or len(items) % width:
                out.append(f"pj: {key} must be flat groups of {width}: {l!r}")
                continue
            for i, v in enumerate(items):
                if (i % width in names and not (isinstance(v, str) and v)) or (i % width not in names and not _int(v)):
                    out.append(f"pj: {key} group {i // width} is wrong: {items[i - i % width:i - i % width + width]!r}")
                    break
    elif t == "vc":
        l = msg.get("l")
        items = _items(l) if _list(l) else None
        if not items or len(items) % 3 or not all(_int(v) for v in items) or not all(
                -1 <= items[i + 1] <= 0xFFFFFF and 0 <= items[i + 2] <= 255 for i in range(0, len(items), 3)):
            out.append(f"vc: l must be flat groups of [unit, 0xRRGGBB or -1, alpha 0-255], not empty: {l!r}")
    elif t == "rdr":
        for rec in (_items(msg["a"]) if _list(msg.get("a")) else ([] if "a" not in msg else [None])):
            row = _items(rec) if _list(rec) else None
            if not row or len(row) < 8 or row[1] not in RDR_TAIL or len(row) != 8 + RDR_TAIL[row[1]] \
                    or not all(_int(v) for v in (row[:-1] if row[1] == 1 else row)):
                out.append(f"rdr: a record must be [id, kind, flags, r, g, b, a, ttl, ...the kind's numbers]: {rec!r}")
        if "x" in msg and not (_list(msg["x"]) and all(_int(v) for v in _items(msg["x"]))):
            out.append(f"rdr: x must be ids: {msg['x']!r}")
    elif t == "sk":
        l = msg.get("l")
        items = _items(l) if _list(l) else None
        names = _items(msg["n"]) if _list(msg.get("n")) else None
        if "n" in msg and (names is None or not all(isinstance(v, str) and v for v in names)):
            out.append(f"sk: n must be the stickers' names: {msg['n']!r}")
        elif items is None or len(items) % 3 or not all(
                _int(v) if i % 3 != 1 else isinstance(v, str) and v if names is None else _int(v) and 1 <= v <= len(names)
                for i, v in enumerate(items)):
            out.append(f"sk: l must be flat groups of [unit, sticker's name or its number in n, ticks left]: {l!r}")
    elif t == "gf":
        l = msg.get("l")
        items = _items(l) if _list(l) else None
        if items is None or len(items) % 5 or not all(
                (isinstance(v, str) and v) if i % 5 == 1 else _int(v) for i, v in enumerate(items)):
            out.append(f"gf: l must be flat groups of [id, name, x, y, ticks to live or -1]: {l!r}")
        if "m" in msg:
            m = msg["m"]
            marks, names = _items(m) if _list(m) else None, _items(msg.get("mn")) if _list(msg.get("mn")) else None
            if names is None or not all(isinstance(v, str) and v for v in names):
                out.append(f"gf: mn must be the names m counts: {msg.get('mn')!r}")
            elif marks is None or len(marks) % 3 or not all(_int(v) for v in marks) or not all(1 <= v <= len(names) for v in marks[2::3]):
                out.append(f"gf: m must be flat groups of [x, y, number of a name in mn]: {m!r}")
        if "ma" in msg:
            ma = msg["ma"]
            if "m" not in msg or not (isinstance(ma, list) and len(ma) == 3 and all(_int(v) for v in ma) and ma[2] >= 0):
                out.append(f"gf: ma must be [x, y, r] beside m: {ma!r}")
        # The force's artillery flares on the whole surface `si`, for the map; empty once they are gone.
        fl = msg.get("fl")
        if ("fl" in msg) != ("si" in msg) or ("fl" in msg and not (
                _int(msg["si"]) and _list(fl) and len(_items(fl)) % 3 == 0 and all(_int(v) for v in _items(fl)))):
            out.append(f"gf: fl is flat groups of [id, x, y] and comes with si, their surface: {fl!r} {msg.get('si')!r}")
    elif t == "shot":
        need("u", "x", "y")
        if not (isinstance(msg.get("g"), str) and msg.get("g") and isinstance(msg.get("a"), str)):
            out.append(f"shot: g (gun) and a (ammo) must be names: {msg!r}")
    elif t == "ach":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 5 and isinstance(rec[0], str) and all(_int(v) for v in rec[1:])):
                out.append(f"ach: chunk must be [name, x, y, vx, vy]: {rec!r}")
    elif t == "ptd":
        need("si")
        need("l", check=_list)
        flat = _items(msg.get("l"))
        if len(flat) % 3 or len(flat) > 900 or not all(_int(v) for v in flat) or not all(1 <= v <= 49 for v in flat[2::3]):
            out.append(f"ptd: l is [x, y, lost health 1-49, ...], at most 300 tiles: {flat[:12]!r}")
    elif t == "pej":
        need("si")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 7 and all(_int(v) for v in rec) and rec[6] > rec[5]):
                out.append(f"pej: an item is [item id, x, y, vx, vy, born, ends]: {rec!r}")
    elif t == "acol":
        if "l" not in msg and "g" not in msg:
            out.append(f"acol: needs l (collectors) or g (caught chunks): {msg!r}")
        if "l" in msg:
            need("l", check=_list)
            for rec in _items(msg.get("l")):
                filters = _items(rec[4]) if isinstance(rec, list) and len(rec) == 5 and _list(rec[4]) else None
                if not (filters is not None and all(_int(v) for v in rec[:4]) and rec[1] >= 1 and rec[2] >= 0 and rec[3] in (0, 1, 2)
                        and all(isinstance(f, str) and f for f in filters)):
                    out.append(f"acol: collector must be [unit, arms, speed, moving 0/1/2, [chunk filter, ...]]: {rec!r}")
        if "g" in msg:
            need("g", check=_list)
            for rec in _items(msg.get("g")):
                if not (isinstance(rec, list) and len(rec) == 4 and _int(rec[0]) and isinstance(rec[1], str) and rec[1]
                        and _int(rec[2]) and _int(rec[3])):
                    out.append(f"acol: caught chunk must be [unit, chunk name, x, y]: {rec!r}")
    elif t == "bq":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 2 and _int(rec[0]) and isinstance(rec[1], str) and rec[1] != "normal"):
                out.append(f"bq: entry must be [unique id, quality (not normal)]: {rec!r}")
    elif t == "smap":
        need("loc", "con", check=_list)
        for rec in _items(msg.get("loc")):
            if not (isinstance(rec, list) and len(rec) in (6, 9) and isinstance(rec[0], str) and isinstance(rec[1], str)
                    and _int(rec[2]) and _int(rec[3]) and rec[4] in (0, 1) and rec[5] in (0, 1)
                    and (len(rec) == 6 or (_int(rec[6]) and rec[7] in (0, 1) and _int(rec[8])))):
                out.append(f"smap: location must be [name, type, x, y, unlocked, has surface, magnitude, draw orbit, "
                           f"label orientation]: {rec!r}")
        for rec in _items(msg.get("con")):
            if not (isinstance(rec, list) and len(rec) == 4 and isinstance(rec[0], str) and isinstance(rec[1], str)
                    and _int(rec[2]) and _int(rec[3]) and 0 <= rec[3] <= 1000):
                out.append(f"smap: connection must be [from, to, length, danger 0-1000]: {rec!r}")
    elif t == "rk":
        need("u", "x", "y")
        need("s", check=lambda v: isinstance(v, str))
    elif t == "pst":
        need("i")
        need("st", "old", "loc", check=lambda v: isinstance(v, str))
    elif t == "ln":
        need("id")
        if msg.get("id"):
            out += network_problems(msg, "ln")
    elif t == "rc":
        l = msg.get("l")
        if not (_list(l) and len(_items(l)) % 3 == 0 and all(_int(v) for v in _items(l))):
            out.append(f"rc: l must be flat [unit, item id, count, ...]: {l!r}")
        if "q" in msg:
            q = msg["q"]
            qi = _items(q) if _list(q) else []
            if not (_list(q) and len(qi) % 2 == 0 and all(_int(qi[i]) and isinstance(qi[i + 1], str) for i in range(0, len(qi), 2))):
                out.append(f"rc: q must be flat [unit, quality, ...]: {q!r}")
    elif t == "lgd":
        if msg.get("lgd") != [] and not (isinstance(msg.get("lgd"), dict) and all(
                isinstance(k, str) and isinstance(v, list) and len(v) == 2 and _int(v[0]) and v[0] >= 0
                and _list(v[1]) and all(isinstance(ic, str) for ic in _items(v[1]))
                for k, v in msg["lgd"].items())):
            out.append(f"lgd: {{group: [count, [item, ...]]}}: {msg.get('lgd')!r}")
    elif t == "clog":
        if not (msg.get("on") in (0, 1) and msg.get("trash") in (0, 1)):
            out.append(f"clog: on and trash are 0 or 1: {msg!r}")
        out += requests_problems(msg.get("l"), "clog")
        if "sec" in msg:
            out += sections_problems(msg["sec"], "clog.sec")
        if "lgs" in msg and not (_list(msg["lgs"]) and all(isinstance(g, str) for g in _items(msg["lgs"]))):
            out.append(f"clog: lgs are group names: {msg['lgs']!r}")
        if "del" in msg:
            out += _transfers_problems(msg["del"], "clog.del")
        if "pick" in msg:
            out += _transfers_problems(msg["pick"], "clog.pick")
    elif t == "ccol":
        c = msg.get("c")
        if not (isinstance(c, list) and len(c) == 3 and all(_int(v) and 0 <= v <= 255 for v in c)):
            out.append(f"ccol: c must be [r, g, b] in 0-255: {c!r}")
    elif t == "tr":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) in (7, 8) and _int(rec[0]) and isinstance(rec[1], str) and rec[2] in (0, 1)
                    and _int(rec[3]) and _int(rec[4]) and isinstance(rec[5], str) and _list(rec[6])
                    and all(_int(u) for u in _items(rec[6]))
                    and (len(rec) == 7 or (_list(rec[7]) and len(_items(rec[7])) == len(_items(rec[6]))
                                           and all(_int(c) and -1 <= c <= 0xFFFFFF for c in _items(rec[7]))))):
                out.append(f"tr: entry must be [id, state, manual 0/1, speed, station unit, destination, [units], [cols]?]: {rec!r}")
    elif t == "spd":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            # Bridges before T3 sent [unit, points] only.
            if not (isinstance(rec, list) and len(rec) in (2, 7) and _int(rec[0]) and _list(rec[1])
                    and all(isinstance(p, list) and len(p) == 2 and _int(p[0]) and _int(p[1]) for p in _items(rec[1]))
                    and (len(rec) == 2 or (all(_int(v) and v >= 0 for v in rec[2:4]) and _int(rec[4]) and _int(rec[5])
                                           and isinstance(rec[6], list) and len(rec[6]) == 3
                                           and all(_int(c) and 0 <= c <= 255 for c in rec[6])))):
                out.append(f"spd: entry must be [unit, [[x, y], ...], patrol, follow unit, follow x, follow y, [r, g, b]]: {rec!r}")
    elif t == "pinp":
        need("l", check=_list)
        need("g", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 4 and all(_int(v) for v in rec) and rec[0] > 0 and rec[3] > 0):
                out.append(f"pinp: entry must be [unit, x, y, surface index]: {rec!r}")
        for u in _items(msg.get("g")):
            if not (_int(u) and u > 0):
                out.append(f"pinp: g must list unit numbers: {u!r}")
    elif t == "trl":
        need("part", "parts")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) in (13, 14, 16) and _int(rec[0]) and isinstance(rec[1], str) and rec[2] in (0, 1)
                    and isinstance(rec[3], str) and isinstance(rec[4], str) and all(_int(v) for v in rec[5:11])
                    and _list(rec[11]) and _list(rec[12]) and (len(rec) == 13 or (_int(rec[13]) and rec[13] >= -1))
                    and (len(rec) < 16 or (_strs(rec[14]) and _int(rec[15]) and rec[15] >= len(_items(rec[14]))))):
                out.append(f"trl: entry must be [id, state, manual, stop, group, carriages, front unit, x, y, surface, speed, "
                           f"[[item, count]...], [[fluid, amount]], tiles left (-1 none), [route's stop names], route's stops]: {rec!r}")
    elif t == "tra":
        need("u")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 3 and isinstance(rec[0], str) and _int(rec[1]) and _int(rec[2])
                    and 0 <= rec[1] < rec[2]):
                out.append(f"tra: entry must be [name, accessible stops, stops], fewer accessible than stops: {rec!r}")
    elif t == "tsl":
        need("part", "parts")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 8 and _int(rec[0]) and isinstance(rec[1], str)
                    and all(_int(v) for v in rec[2:8]) and rec[2] >= 1 and rec[4] >= -1
                    and all(0 <= v <= rec[2] for v in (rec[5], rec[6], rec[7]))):
                out.append(f"tsl: entry must be [surface, name, stops, trains, limit or -1, stops without a limit, "
                           f"circuit-limited stops, circuit-disabled stops]: {rec!r}")
    elif t == "tpath":
        need("id", "u", "si", check=_int)
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) >= 5 and len(rec) % 2 == 1 and all(_int(v) for v in rec)):
                out.append(f"tpath: entry must be [train id, x, y, x, y, ...] (at least two points): {rec!r}")
    elif t == "surfs":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 5 and _int(rec[0]) and all(isinstance(v, str) for v in rec[1:4])
                    and _int(rec[4]) and ((rec[2] == "") != (rec[3] == "") or (rec[2] == rec[3] == "" and rec[4] == 0))):
                out.append(f"surfs: entry must be [index, name, planet or \"\", platform name or \"\", platform index] "
                           f"(both \"\" for another surface): {rec!r}")
    elif t == "unghost":
        need("q", "n")
    elif t == "pick":
        need("q")
        if "u" in msg:
            need("u", "p", "x", "y")
        if "cars" in msg:
            cars = msg["cars"]
            if not (isinstance(cars, list) and len(cars) % 5 == 0 and len(cars) <= 5 * 32 and all(_int(v) for v in cars)):
                out.append("pick cars: want 5 ints a carriage (x, y, orientation, length, width), at most 32 carriages")
    elif t == "rpatch":
        need("q")
        if "n" in msg:
            need("n", check=lambda v: isinstance(v, str) and v != "")
            need("a", "c")
            need("o", check=_list)
            for row in _items(msg.get("o", [])):
                if not (_list(row) and len(row) >= 3 and len(row) % 2 == 1 and all(_int(v) for v in row)
                        and all(row[i] > 0 for i in range(2, len(row), 2))):
                    out.append(f"rpatch: an outline row is [y, x, length, x, length, ...]: {row!r}")
            if "y" in msg and not (_int(msg["y"]) and msg["y"] >= 0):
                out.append(f"rpatch: y is the yields summed in percent: {msg!r}")
            if "more" in msg and msg["more"] != 1:
                out.append(f"rpatch: more is 1 when the patch was cut short: {msg!r}")
    elif t == "msearch":
        need("q", "si")
        for key in ("p", "res", "st"):
            need(key, check=_list)
        for rec in _items(msg.get("p", [])):
            if not (_list(rec) and len(rec) == 5 and isinstance(rec[0], str) and all(_int(v) for v in rec[1:4]) and rec[3] > 0
                    and _list(rec[4]) and len(_items(rec[4])) == 3 * rec[3] and all(_int(v) for v in _items(rec[4]))):
                out.append(f"msearch: a p entry is [recipe, x, y, n, [bx, by, size, ...] (n machines)]: {rec!r}")
        for rec in _items(msg.get("res", [])):
            if not (_list(rec) and len(rec) == 5 and isinstance(rec[0], str) and all(_int(v) for v in rec[1:4]) and rec[3] > 0
                    and _list(rec[4]) and len(_items(rec[4])) % 3 == 0 and all(_int(v) for v in _items(rec[4]))
                    and all(v > 0 for v in _items(rec[4])[2::3])):
                out.append(f"msearch: a res entry is [resource, x, y, n, [cy, cx, length, ...]]: {rec!r}")
        for rec in _items(msg.get("st", [])):
            if not (_list(rec) and len(rec) == 3 and isinstance(rec[0], str) and _int(rec[1]) and _int(rec[2])):
                out.append(f"msearch: an st entry is [name, x, y]: {rec!r}")
        if "more" in msg and msg["more"] != 1:
            out.append(f"msearch: more is 1 when a list was cut short: {msg!r}")
    elif t == "hinfo":
        need("q", "u")
        if "pl" in msg and not (_list(msg["pl"]) and len(msg["pl"]) == 2 and all(_int(v) and v > 0 for v in msg["pl"])):
            out.append(f"hinfo: pl is [extent, limit] in tiles (L11): {msg!r}")
        if "ox" in msg and msg["ox"] != 1:
            out.append(f"hinfo: ox is 1 for an overextended pipeline: {msg!r}")
        if "fseg" in msg:
            fseg = msg["fseg"]
            if not (_list(fseg) and len(fseg) == 4 and isinstance(fseg[0], str)
                    and _int(fseg[1]) and fseg[1] >= 0
                    and _int(fseg[2]) and fseg[2] >= 0
                    and _int(fseg[3])):
                out.append(f"hinfo: fseg is [fluid_or_empty, amount, capacity, temperature]: {msg!r}")
        if "ra" in msg and not (_int(msg["ra"]) and msg["ra"] >= 0):
            out.append(f"hinfo: ra is a resource's amount: {msg!r}")
        if "eff" in msg and not (isinstance(msg["eff"], dict) and all(k in ("sp", "pr", "co", "po", "q") and _int(v) for k, v in msg["eff"].items())):
            out.append(f"hinfo: eff is {{sp, pr, co, po, q}} in thousandths: {msg!r}")
        for rec in _items(msg.get("m", [])):
            if not (_list(rec) and len(rec) >= 2 and isinstance(rec[0], str) and _int(rec[1])):
                out.append(f"hinfo: a module is [name, count, quality?]: {rec!r}")
        for k in ("b", "n", "de"):
            if k in msg:
                need(k)
        if "el" in msg and not (isinstance(msg["el"], dict) and set(msg["el"]) == {"e", "b", "mx", "mn"}
                                and all(_num(v) and v >= 0 for v in msg["el"].values())):
            out.append(f"hinfo: el is {{e, b, mx, mn}}: joules in the buffer, its size, max. and min. consumption (W): {msg!r}")
        if "rn" in msg and not (_list(msg["rn"]) and len(_items(msg["rn"])) % 2 == 0 and all(_int(v) for v in _items(msg["rn"]))):
            out.append(f"hinfo: rn is [x, y, ...]: the linked roboports' positions in 1/256 tiles: {msg!r}")
        for rec in _items(msg.get("inv", [])):
            if not (_list(rec) and len(rec) == 2 and isinstance(rec[0], str) and _list(rec[1]) and rec[1]
                    and all(_list(it) and len(it) in (2, 3) and isinstance(it[0], str) and _int(it[1]) and it[1] > 0
                            and (len(it) == 2 or isinstance(it[2], str)) for it in _items(rec[1]))):
                out.append(f"hinfo: inv is [[role, [[item, count, quality?], ...]], ...], none empty: {rec!r}")
        if "inv" in msg and not _list(msg["inv"]):
            out.append(f"hinfo: inv must be a list: {msg!r}")
        for k in ("pr", "bn"):
            if k in msg and not (_int(msg[k]) and 0 <= msg[k] <= 1000):
                out.append(f"hinfo: {k} must be thousandths: {msg!r}")
        if "ps" in msg and not (_int(msg["ps"]) and msg["ps"] >= 0 and "pr" in msg):
            out.append(f"hinfo: ps (thousandths of a craft a second, with pr) must be whole and not negative: {msg!r}")
        for k in ("reason", "last"):
            if k in msg and not (isinstance(msg[k], str) and msg[k]):
                out.append(f"hinfo: {k} must be a nonempty string: {msg!r}")
        if "rawq" in msg and not (_int(msg["rawq"]) and msg["rawq"] < 0):
            out.append(f"hinfo: rawq must be a negative integer: {msg!r}")
        if "pollution" in msg and not _int(msg["pollution"]):
            out.append(f"hinfo: pollution must be thousandths per minute: {msg!r}")
        for k in ("finished", "hp", "kills"):
            if k in msg and not (_int(msg[k]) and msg[k] >= 0):
                out.append(f"hinfo: {k} must be a nonnegative integer: {msg!r}")
        for k in ("cs", "ms", "maxhp"):
            if k in msg and not (_int(msg[k]) and msg[k] > 0):
                out.append(f"hinfo: {k} must be a positive integer: {msg!r}")
        if "pw" in msg:
            pw = msg["pw"]
            if not (isinstance(pw, dict) and pw and set(pw) <= {"out", "max", "e", "b", "in", "sol"}
                    and all(_num(v) and v >= 0 for v in pw.values())):
                out.append(f"hinfo: pw is {{out?, max?, e?, b?, in?, sol?}} of nonnegative numbers: {msg!r}")
        if "temp" in msg:
            temp = msg["temp"]
            if not (_list(temp) and len(temp) in (2, 3) and _int(temp[0]) and _int(temp[1]) and temp[1] >= 0
                    and (len(temp) == 2 or (_int(temp[2]) and temp[2] >= 0))):
                out.append(f"hinfo: temp is [current, max, min_work?] integers with max >= 0: {msg!r}")
        if "held" in msg:
            held = msg["held"]
            if not (_list(held) and len(held) in (2, 3) and isinstance(held[0], str) and held[0] != ""
                    and _int(held[1]) and held[1] > 0 and (len(held) == 2 or isinstance(held[2], str))):
                out.append(f"hinfo: held is [item, count, quality?]: {msg!r}")
        if "st" in msg and msg["st"] not in ("working", "full", "power", "idle"):
            out.append(f"hinfo: st must be working, full, power or idle: {msg!r}")
        if "io" in msg:
            io = msg["io"]
            rows = lambda k: _items(io.get(k, [])) if isinstance(io, dict) else []
            if not (isinstance(io, dict) and set(io) <= {"i", "o"} and all(_list(io.get(k, [])) for k in ("i", "o"))
                    and all(_list(r) and (len(r) == 3 or len(r) == 4 and k == "o" and _num(r[3]) and 0 <= r[3] <= 1)
                            and r[0] in ("item", "fluid") and isinstance(r[1], str) and _int(r[2]) and r[2] >= 0
                            for k in ("i", "o") for r in rows(k))):
                out.append(f"hinfo: io is {{i, o}}: [[item or fluid, name, thousandths a second, a product's chance?], ...] each: {msg!r}")
        if "fl" in msg:
            fl = msg["fl"]
            if not (_list(fl) and all(
                isinstance(b, dict) and isinstance(b.get("fluid"), str) and b["fluid"] != ""
                and _num(b.get("amount")) and b["amount"] >= 0
                and _num(b.get("capacity")) and b["capacity"] >= 0
                and ("temperature" not in b or _num(b["temperature"]))
                and ("role" not in b or b["role"] in ("input", "output"))
                for b in _items(fl)
            )):
                out.append(f"hinfo: fl is [{{fluid, amount, capacity, temperature?, role?}}, ...]: {msg!r}")
        if "ln" in msg:
            ln = msg["ln"]
            if not (isinstance(ln, dict) and _int(ln.get("id")) and ln["id"] >= 0
                    and ("name" not in ln or isinstance(ln["name"], str))
                    and ("mode" not in ln or isinstance(ln["mode"], str))
                    and ("f" not in ln or isinstance(ln["f"], str))
                    and ("fq" not in ln or isinstance(ln["fq"], str))
                    and all(k not in ln or (isinstance(ln[k], list) and len(ln[k]) == 2 and all(_int(v) and v >= 0 for v in ln[k]))
                            for k in ("log", "con", "ch"))
                    and ("req" not in ln or requests_problems(ln["req"], "hinfo.ln.req") == [])):
                out.append(f"hinfo: ln is {{id, name?, mode?, log?, con?, ch?, f?, fq?, req?}}: {ln!r}")
        # QOL E4: a ghost's or an item request proxy's pending deliveries (rq) and pickups (pu), and what robots
        # are bringing it (ow): [[item, count, quality?], ...], counts over 0.
        for k in ("rq", "pu", "ow"):
            if k in msg and not (_list(msg[k]) and all(
                    _list(it) and len(it) in (2, 3) and isinstance(it[0], str) and it[0] != "" and _int(it[1]) and it[1] > 0
                    and (len(it) == 2 or isinstance(it[2], str)) for it in _items(msg[k]))):
                out.append(f"hinfo: {k} is [[item, count, quality?], ...]: {msg!r}")
        if "tc" in msg and not (_int(msg["tc"]) and "temp" in msg):
            out.append(f"hinfo: tc (hundredths of a degree) is whole and comes with temp: {msg!r}")
        for k in ("dr", "nb", "pflow", "lc_id"):
            if k in msg and not (_int(msg[k]) and msg[k] >= 0):
                out.append(f"hinfo: {k} must be a nonnegative integer: {msg!r}")
        for k in ("recq", "pf", "hi", "lt", "sig", "lbl"):
            if k in msg and not (isinstance(msg[k], str) and msg[k]):
                out.append(f"hinfo: {k} must be a nonempty string: {msg!r}")
        if "bay" in msg and not isinstance(msg["bay"], str):
            out.append(f"hinfo: bay must be a string (empty when disconnected): {msg!r}")
        for k in ("rk", "md", "ag", "ac", "en", "ins", "ts", "plat", "rad", "tur", "mine", "cb", "lp", "sw", "dp", "spk"):
            if k in msg and not isinstance(msg[k], dict):
                out.append(f"hinfo: {k} must be an object: {msg!r}")
        for k, inner in (("cb", "c"), ("sw", "cc"), ("dp", None), ("spk", "cond")):
            for v in (msg.get(k), msg[k].get(inner) if isinstance(msg.get(k), dict) else None):
                if isinstance(v, dict) and not hover_signals_ok(v):
                    out.append(f"hinfo: {k}'s sg is {{signal's field: [type, quality?]}}, a list of them for s: {v!r}")
        if "slots" in msg and not (_list(msg["slots"]) and len(msg["slots"]) in (2, 3) and all(_int(v) and v >= 0 for v in msg["slots"])):
            out.append(f"hinfo: slots is [used, usable, total?]: {msg!r}")
        if "la" in msg and not (_list(msg["la"]) and len(msg["la"]) == 2 and all(_int(v) and v >= 0 for v in msg["la"])):
            out.append(f"hinfo: la is [range, eff_x1000]: {msg!r}")
        if "ug" in msg and not (_list(msg["ug"]) and len(msg["ug"]) in (1, 3) and all(_int(v) and v >= 0 for v in msg["ug"])):
            out.append(f"hinfo: ug is [connected, dist?, max?]: {msg!r}")
        if "ip" in msg and not (_list(msg["ip"]) and len(msg["ip"]) == 4 and isinstance(msg["ip"][0], str)
                and _int(msg["ip"][1]) and _int(msg["ip"][2]) and isinstance(msg["ip"][3], str)):
            out.append(f"hinfo: ip is [fluid, pct, temp, mode]: {msg!r}")
    elif t == "cmdr":
        need("id")
        need("l", check=_list)
        if not all(isinstance(v, str) for v in _items(msg.get("l"))):
            out.append(f"cmdr: l is the answer's lines as strings: {msg.get('l')!r}")
        if msg.get("ok", 0) not in (0,):
            out.append(f"cmdr: ok is only sent as 0 (the bridge doesn't run that command): {msg.get('ok')!r}")
        if msg.get("na", 1) != 1:
            out.append(f"cmdr: na is only sent as 1 (the sender may not run console commands): {msg.get('na')!r}")
        if "dbg" in msg:
            d = msg["dbg"]
            if not (isinstance(d, dict) and {"dt", "fz", "sp", "pa", "ad", "s"} <= set(d)
                    and set(d) <= {"dt", "fz", "sp", "pa", "hd", "ad", "s", "x", "y", "sx", "sy"}
                    and _num(d["dt"]) and 0 <= d["dt"] <= 1 and _num(d["sp"]) and d["sp"] > 0
                    and all(d[k] in (0, 1) for k in ("fz", "pa", "ad")) and d.get("hd", 0) in (0, 1) and isinstance(d["s"], str)
                    and all(_int(d[k]) for k in ("x", "y", "sx", "sy") if k in d)):
                out.append(f"cmdr: dbg is {{dt, fz, sp, pa, hd?, ad, s, x?, y?, sx?, sy?}} (/f3d-debug's state): {d!r}")
    elif t == "bfar":
        need("cx", "cy")
        need("l", check=_list)
        lanes = _items(msg.get("l"))
        if len(lanes) % 5 or not all(_int(v) for v in lanes) or any(not 0 <= lanes[i + 2] < 16 for i in range(0, len(lanes), 5)):
            out.append(f"bfar: l is [x, y, direction (0-15), lane 1 item, lane 2 item, ...] as integers: {lanes[:10]!r}")
        elif "c" in msg:
            counts = _items(msg.get("c"))
            if not _list(msg.get("c")) or len(counts) != len(lanes) // 5 * 2 or not all(_int(v) and 0 <= v <= 4 for v in counts):
                out.append(f"bfar: c is two counts (0-4) per belt in l: {counts[:10]!r}")
        if "h" in msg:
            piles = _items(msg.get("h"))
            if not _list(msg.get("h")) or len(piles) != len(lanes) // 5 * 2 or not all(_int(v) and 1 <= v <= 4 for v in piles):
                out.append(f"bfar: h is two pile heights (1-4) per belt in l: {piles[:10]!r}")
    elif t == "mtr":
        need("si", "part", "parts")
        need("l", check=_list)
        cars = _items(msg.get("l"))
        if len(cars) % 6 or not all(_int(v) for v in cars):
            out.append(f"mtr: l is [x, y, orientation, length, width, colour, ...] as integers: {cars[:12]!r}")
        elif any(not (0 <= cars[i + 2] < 1000 and cars[i + 3] > 0 and cars[i + 4] > 0 and 0 <= cars[i + 5] <= 0xFFFFFF)
                 for i in range(0, len(cars), 6)):
            out.append(f"mtr: orientation 0-999, sizes above 0, colour 0xRRGGBB: {cars[:12]!r}")
        if "cov" in msg:
            cov = _items(msg.get("cov"))
            if not _list(msg.get("cov")) or len(cov) % 3 or not all(_int(v) for v in cov):
                out.append(f"mtr: cov is [cx, cy, d, ...] as integers: {msg.get('cov')!r}")
        if "all" in msg and (msg["all"] != 1 or "cov" not in msg):
            out.append(f"mtr: all is 1, in the part with cov: {msg!r}")
        if "lp" in msg:
            ids = _items(msg.get("lp"))
            if not _list(msg.get("lp")) or not all(_int(v) and v >= 0 for v in ids) or len(ids) * 6 != len(cars):
                out.append(f"mtr: lp is one entity prototype id per carriage of l: {msg.get('lp')!r}")
        if "v" in msg:
            vs = _items(msg.get("v"))
            if not _list(msg.get("v")) or len(vs) % 6 or not all(_int(v) for v in vs):
                out.append(f"mtr: v is [x, y, orientation, length, width, prototype id, ...] as integers: {vs[:12]!r}")
            elif any(not (0 <= vs[i + 2] < 1000 and vs[i + 3] > 0 and vs[i + 4] > 0 and vs[i + 5] >= 0)
                     for i in range(0, len(vs), 6)):
                out.append(f"mtr: v orientation 0-999, sizes above 0, prototype id 0 or more: {vs[:12]!r}")
    elif t == "mrp":
        need("si", "q", "part", "last")
        need("l", check=_list)
        ports = _items(msg.get("l"))
        if len(ports) % 4 or not all(_int(v) for v in ports):
            out.append(f"mrp: l is [x, y, logistic radius, construction radius, ...] as integers: {ports[:12]!r}")
        elif any(ports[i + 2] < 0 or ports[i + 3] < 0 for i in range(0, len(ports), 4)):
            out.append(f"mrp: radii are not negative: {ports[:12]!r}")
        if msg.get("last") not in (0, 1):
            out.append(f"mrp: last is 0 or 1: {msg!r}")
    elif t == "lpad":
        need("si", "q")
        if ("x" in msg) != ("y" in msg) or ("x" in msg and not (_int(msg["x"]) and _int(msg["y"]))):
            out.append(f"lpad: x and y together, as integers: {msg!r}")
    elif t == "wb":
        need("b", "avg", "max", "over", "n")
        if _int(msg.get("b")) and msg["b"] <= 0:
            out.append(f"wb: the budget b is above 0: {msg!r}")
        q = msg.get("q")
        if not (isinstance(q, dict) or q == []) or not all(isinstance(k, str) and _int(v) and v >= 0 for k, v in (q or {}).items()):
            out.append(f"wb: q maps queue names to lengths: {q!r}")
        if "ph" in msg and msg["ph"] != 1:
            out.append(f"wb: ph (photo mode on) is 1 when given: {msg!r}")
        if "gv" in msg:
            gv = msg["gv"]
            if not (isinstance(gv, list) and len(gv) == 6 and all(_int(v) and v >= 0 for v in gv)):
                out.append(f"wb: gv is [pressure, p_max, level, entity_cap, item_cap, updates_cap], six whole numbers >= 0: {gv!r}")
        if "cr" in msg:
            cr = msg["cr"]
            if not (isinstance(cr, list) and len(cr) == 8 and all(_int(v) for v in cr)
                    and all(v >= 0 for v in cr[:7]) and 0 <= cr[7] <= 1000 and cr[3] + cr[4] <= cr[2]):
                out.append(f"wb: cr is [unc_groups, unc_lanes, checks, ok, drift, stale_max, lat_max, min_score]: {cr!r}")
    elif t == "cov":
        need("si")
        need("l", check=_list)
        cov = _items(msg.get("l"))
        if len(cov) % 3 or not all(_int(v) for v in cov):
            out.append(f"cov: l is [cx, cy, d, ...] as integers: {msg.get('l')!r}")
        if ("x" in msg) != ("y" in msg) or ("x" in msg) != ("cr" in msg):
            out.append(f"cov: the character's x, y and cr come together: {msg!r}")
        elif "x" in msg and not (_int(msg["x"]) and _int(msg["y"]) and _num(msg["cr"]) and msg["cr"] > 0):
            out.append(f"cov: x, y integers (1/256 tile), cr a radius in tiles: {msg!r}")
        if "all" in msg and msg["all"] != 1:
            out.append(f"cov: all is 1 when given: {msg!r}")
    elif t == "terr":
        need("part", "parts")
        if "si" in msg:
            need("si")
        if "c" in msg:
            need("c")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (_list(rec) and len(_items(rec)) % 2 == 0 and all(_int(v) for v in _items(rec))):
                out.append(f"terr: a territory is its chunks [x1, y1, x2, y2, ...]: {rec!r}")
                break
    elif t == "tags":
        if "si" in msg:
            need("si")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 6 and _int(rec[0]) and _int(rec[1]) and _int(rec[2])
                    and all(isinstance(v, str) for v in rec[3:])):
                out.append(f"tags: entry must be [id, x, y, text, icon type, icon name]: {rec!r}")
    elif t == "recipes":
        need("l", check=_list)
        if not all(isinstance(v, str) for v in _items(msg.get("l"))):
            out.append("recipes: l must be names")
        if "part" in msg or "parts" in msg:
            need("part", "parts", check=_int)
    elif t == "gl":
        need("u")
        need("lk", check=lambda v: v in ("rl", "rg", "stops"))
        need("l", check=_list)
    elif t == "rmap":
        need("lk", check=lambda v: v in ("cm", "sc"))
        need("l", check=_list)
    elif t == "msg":
        need("text", check=lambda v: isinstance(v, str))
        # v032-snd-w2: a refusal's utility sound (cannot_build), optional.
        if "s" in msg and not (isinstance(msg["s"], str) and msg["s"]):
            out.append(f"msg: s is a utility sound's name: {msg!r}")
        # A refusal in Factorio's own words: a LocalisedString, [key, params...].
        if "ls" in msg and not (isinstance(msg["ls"], list) and msg["ls"] and isinstance(msg["ls"][0], str)):
            out.append(f"msg: ls is a LocalisedString: {msg!r}")
        # v032-snd-w2b: rf = 1 a refusal beyond building and reach (needs s). (`r` is the reliable sequence number.)
        if "rf" in msg and not (msg["rf"] == 1 and "s" in msg):
            out.append(f"msg: rf is 1, with s: {msg!r}")
        # The defines.input_action names the player's permission group doesn't allow, with rf.
        if "pm" in msg and not (isinstance(msg["pm"], list) and 1 <= len(msg["pm"]) <= 8 and "rf" in msg
                                and all(isinstance(v, str) and v.islower() and v.replace("_", "").isalpha() for v in msg["pm"])):
            out.append(f"msg: pm is 1 to 8 input action names, with rf: {msg!r}")
        # (Bridges before `rdone` named a finished research's technology here.)
        if "tech" in msg and not isinstance(msg["tech"], str):
            out.append(f"msg: a research notification's tech is its name: {msg!r}")
    elif t == "rdone":
        need("tick")
        need("l", check=lambda v: isinstance(v, list) and len(v) > 0)
        for e in _items(msg.get("l")):
            if not (isinstance(e, list) and len(e) == 2 and isinstance(e[0], str) and e[0] and _int(e[1]) and e[1] >= 0):
                out.append(f"rdone: each finished research is [technology, level done or 0]: {e!r}")
        if len(_items(msg.get("l"))) > 100:
            out.append(f"rdone: at most 100 named, n counts the rest: {len(msg['l'])}")
        if "n" in msg and not (_int(msg["n"]) and msg["n"] > 0):
            out.append(f"rdone: n is how many more finished than l names: {msg['n']!r}")
    elif t == "slots":
        lists = msg.get("l")
        if not isinstance(lists, dict) or not lists:
            out.append(f"slots: l must be an object of role -> slot list: {lists!r}")
        else:
            for role, lst in lists.items():
                if role not in CHARACTER_ROLES:
                    out.append(f"slots: unknown role {role!r}")
                out += slot_list_problems(lst, f"slots {role}")
        fl = msg.get("fl", [])
        if not (_list(fl) and all(isinstance(f, list) and len(f) == 2 and _int(f[0]) and f[0] >= 1 and isinstance(f[1], str)
                                  for f in _items(fl))):
            out.append(f"slots: fl must be [[slot, item], ...]: {fl!r}")
        ic = msg.get("ic", [])
        if not (_list(ic) and all(isinstance(e, list) and (len(e) == 2 or (len(e) == 3 and e[2] == 1)) and _int(e[0]) and e[0] >= 1 and _list(e[1])
                                  and all(isinstance(i, list) and len(i) == 2 and all(isinstance(v, str) for v in i) for i in _items(e[1]))
                                  for e in _items(ic))):
            out.append(f"slots: ic must be [[slot, [[type, name], ...](, 1)], ...]: {ic!r}")
    elif t == "qb":
        need("p", "sel")
        need("held", check=lambda v: isinstance(v, str))
        l = msg.get("l")
        if not (isinstance(l, list) and len(l) == 100 and all(isinstance(v, str) for v in l)):
            out.append("qb: l must be 100 item names or \"\"")
        lq = msg.get("lq", [])
        if not (isinstance(lq, list) and all(isinstance(p, list) and len(p) == 2 and _int(p[0]) and 1 <= p[0] <= 100
                                             and isinstance(p[1], str) for p in lq)):
            out.append(f"qb: lq must be [[i, quality], ...]: {lq!r}")
        for rec in msg.get("rec", []) if isinstance(msg.get("rec", []), list) else [None]:
            # I3: library records on the quickbar, {i, src, path (mine) | ix (game, player), item, label, ic}.
            if not (isinstance(rec, dict) and _int(rec.get("i")) and 1 <= rec["i"] <= 100
                    and rec.get("item") in ("blueprint", "blueprint-book", "deconstruction-planner", "upgrade-planner")
                    and isinstance(rec.get("label", ""), str)
                    and ((rec.get("src") == "mine" and _list(rec.get("path")) and len(rec["path"]) >= 1 and all(_int(v) for v in rec["path"]))
                         or (rec.get("src") in ("game", "player") and _int(rec.get("ix")) and rec["ix"] >= 1))
                    and _list(rec.get("ic", []))
                    and all(isinstance(c, list) and len(c) == 2 and all(isinstance(v, str) for v in c) for c in _items(rec.get("ic", [])))):
                out.append(f"qb: rec must be [{{i, src, path | ix, item, label, ic}}, ...]: {rec!r}")
    elif t == "rdet":
        need("part", "parts")
        need("l", check=_list)
        if "hc" in msg and not _strs(msg["hc"]):
            out.append(f"rdet: hc must be category names: {msg['hc']!r}")
        if "cm" in msg:
            cm = msg["cm"]
            if not isinstance(cm, dict) or any(not isinstance(k, str) or not _strs(v) for k, v in cm.items()):
                out.append(f"rdet: cm must map category name to entity name lists: {cm!r}")
        if "sc" in msg:
            if not isinstance(msg["sc"], dict) or msg.get("part") != 1:
                out.append(f"rdet: sc is {{recipe: conditions}}, on part 1 only: {msg['sc']!r}")
            else:
                for name, conds in msg["sc"].items():
                    out += surface_conditions_problems(conds, f"rdet: sc {name}")
        for rec in _items(msg.get("l")):
            out += recipe_detail_problems(rec)
    elif t == "craftable":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 2 and isinstance(rec[0], str) and _int(rec[1]) and rec[1] > 0):
                out.append(f"craftable: entry must be [recipe, count > 0]: {rec!r}")
    elif t == "cq":
        need("pr")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 4 and _int(rec[0]) and isinstance(rec[1], str) and _int(rec[2]) and rec[3] in (0, 1)):
                out.append(f"cq: entry must be [index, recipe, count, prerequisite 0|1]: {rec!r}")
    elif t == "techs":
        need("part", "parts")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            out += tech_problems(rec)
    elif t == "eprops":
        need("l", check=_list)
        # eprops-split: in parts (`part` 1..`parts`, the client joins the slices of `l`); a bridge before sends it whole.
        if "part" in msg or "parts" in msg:
            pa, ps = msg.get("part"), msg.get("parts")
            if not (_int(pa) and _int(ps) and 1 <= pa <= ps):
                out.append(f"eprops: part must be 1..parts: {pa!r} {ps!r}")
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) in (4, 5) and _int(rec[0]) and all(_num(v) and v >= 0 for v in rec[1:4])):
                out.append(f"eprops: entry must be [proto id, underground reach, wire reach, supply area, overlay?]: {rec!r}")
            elif len(rec) == 5:
                out += [f"eprops: overlay of {rec[0]}: {p}" for p in eprops_overlay_problems(rec[4])]
        # v032-open-sounds: UtilitySounds machine_gui_open/close (`ou`) and the entity-ghost's own (`og`),
        # [open, close], 0 for one missing; optional (older bridges send neither).
        for key in ("ou", "og"):
            v = msg.get(key)
            if v is not None and not (isinstance(v, list) and len(v) == 2 and all(e == 0 or _gui_sound(e) for e in v)):
                out.append(f"eprops: {key} must be [open, close], each [prefix, volume x 100] or 0: {v!r}")
        # v032-snd-w3, each optional: the entity-ghost's build sounds by size (`gb`), UtilityConstants' area
        # thresholds (`ua` entities', `ba` a blueprint's, rising), tiles' [id, build small, medium, large, mined]
        # (`tsd`), use-on-self capsules' eat sounds (`cu`).
        gb = msg.get("gb")
        if gb is not None and not (isinstance(gb, list) and len(gb) == 4 and all(e == 0 or _gui_sound(e) for e in gb)):
            out.append(f"eprops: gb must be [small, medium, large, huge], each [prefix, volume x 100] or 0: {gb!r}")
        for key, n in (("ua", 4), ("ba", 3)):
            v = msg.get(key)
            if v is not None and not (isinstance(v, list) and len(v) == n and all(_num(e) and e > 0 for e in v)
                                      and all(v[i] < v[i + 1] for i in range(n - 1))):
                out.append(f"eprops: {key} must be {n} rising area sizes: {v!r}")
        tsd = msg.get("tsd")
        if tsd is not None:
            if not _list(tsd):
                out.append(f"eprops: tsd must be a list: {tsd!r}")
            for rec in _items(tsd):
                if not (isinstance(rec, list) and len(rec) == 5 and _int(rec[0]) and rec[0] > 0
                        and all(e == 0 or _gui_sound(e) for e in rec[1:]) and any(e != 0 for e in rec[1:])):
                    out.append(f"eprops: tsd entry must be [tile id, small, medium, large, mined], each sound or 0: {rec!r}")
        cu = msg.get("cu")
        if cu is not None and not (isinstance(cu, dict) and all(isinstance(k, str) and _gui_sound(e) for k, e in cu.items())):
            if not (isinstance(cu, list) and len(cu) == 0):  # an empty Lua table arrives as []
                out.append(f"eprops: cu must be {{capsule: [prefix, volume x 100]}}: {cu!r}")
    elif t == "iuse":
        need("part", "parts")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            out += [f"iuse: {p}" for p in item_use_problems(rec)]
    elif t == "ai":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) in (3, 4) and _int(rec[0]) and rec[1] in ("item", "fluid", "recipe", "virtual")
                    and isinstance(rec[2], str) and (len(rec) == 3 or (_list(rec[3]) and all(isinstance(v, str) for v in _items(rec[3]))))):
                out.append(f"ai: entry must be [unit, icon type, name, more filters?]: {rec!r}")
    elif t == "ac":
        need("g")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and 1 <= len(rec) <= 3 and _int(rec[0])
                    and (len(rec) == 1 or (isinstance(rec[1], str) and rec[1] != ""))
                    and (len(rec) < 3 or (_list(rec[2]) and _items(rec[2]) and all(isinstance(x, str) and x for x in _items(rec[2]))))):
                out.append(f"ac: entry must be [unit, item, [more items]?] or [unit]: {rec!r}")
    elif t == "am":
        need("g")
        need("l", check=_list)
        item = lambda x: (isinstance(x, str) and x != "") or (isinstance(x, list) and len(x) == 2 and all(isinstance(v, str) and v for v in x)
                                                             and x[1] != "normal")
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and 1 <= len(rec) <= 3 and _int(rec[0])
                    and (len(rec) == 1 or rec[1] == 0 or (_list(rec[1]) and _items(rec[1]) and all(item(x) for x in _items(rec[1]))))
                    and (len(rec) < 3 or (_list(rec[2]) and _items(rec[2]) and all(item(x) for x in _items(rec[2]))))
                    and not (len(rec) == 2 and rec[1] == 0)):
                out.append(f"am: entry must be [unit, modules or 0, [science packs, ammo or fuel]?] or [unit], each item a name or [name, quality]: {rec!r}")
    elif t == "aiu":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) >= 2 and _int(rec[0])
                    and ((len(rec) == 2 and rec[1] == "") or _alt_icon(rec[1:]))):
                out.append(f"aiu: entry must be [unit, icon type, name, more filters?] or [unit, \"\"]: {rec!r}")
        for rec in _items(msg.get("fa", [])):
            if not (isinstance(rec, list) and len(rec) in (2, 3) and _int(rec[0]) and _int(rec[1]) and 0 <= rec[1] <= 3
                    and (len(rec) == 2 or (rec[1] > 0 and _fluid_connections(rec[2])))):
                out.append(f"aiu: fa entry must be [unit, fluid mask 0-3, connections?]: {rec!r}")
        for rec in _items(msg.get("spr", [])):
            if not (isinstance(rec, list) and len(rec) == 2 and _int(rec[0]) and _splitter_prio(rec[1], True)):
                out.append(f"aiu: spr entry must be [unit, two of l/n/r or \"\"]: {rec!r}")
        for rec in _items(msg.get("dpm", [])):
            if not (isinstance(rec, list) and len(rec) >= 2 and _int(rec[0])
                    and ((len(rec) == 2 and rec[1] == "") or _panel_message(rec[1:]))):
                out.append(f"aiu: dpm entry must be [unit, icon type, icon name, text, show 0/1] or [unit, \"\"]: {rec!r}")
    elif t == "clip":
        need("l", check=_list)
        if "w" in msg and not (msg["w"] == 1 and not _items(msg.get("l"))):  # the copy asked for is still being made
            out.append(f"clip: w is only sent as 1, without rows: {msg['w']!r}")
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) in (4, 5) and all(_int(v) for v in rec[:4])
                    and (len(rec) == 4 or isinstance(rec[4], dict))):
                out.append(f"clip: entry must be [proto id, x, y, direction, extra?]: {rec!r}")
        if "part" in msg or "parts" in msg:  # a copy too big for one: only to a client whose hello says `clp`
            pa, ps = msg.get("part"), msg.get("parts")
            if not (_int(pa) and _int(ps) and 1 <= pa <= ps and ps > 1):
                out.append(f"clip: part must be 1..parts, of more than one: {pa!r} {ps!r}")
        for key in ("q", "g"):  # the copy's number, and the `clip_get`'s it answers
            if key in msg and not (_int(msg[key]) and msg[key] > 0):
                out.append(f"clip: {key} must be a number from 1: {msg[key]!r}")
    elif t == "ui_sfx":
        need("s", check=lambda v: isinstance(v, str) and v != "")
    elif t == "esnd":
        need("p", check=lambda v: _int(v) and (v > 0 or v == 0 and msg.get("c") == "bd"))
        need("c", check=lambda v: v in ("pl", "hv", "hr", "im", "bd", "bt"))
        need("x", check=_int)
        need("y", check=_int)
        if msg.get("c") == "im":  # a crash: the sound of what was hit, by its number in `steps` `s`, and its loudness
            need("s", check=lambda v: _int(v) and v > 0)
            need("v", check=lambda v: _int(v) and 0 < v <= 100)
        if msg.get("c") == "bt":  # a vehicle was placed, facing o
            need("o", check=lambda v: _int(v) and 0 <= v < 1000)
    elif t == "vsnd":
        # v032-snd-w3: a vehicle's sound the client plays from its prototype's (`s` "nf": its sound_no_fuel).
        need("u", check=_int)
        need("s", check=lambda v: v in ("nf",))
    elif t == "rd":
        # R4: remote driving locomotive unit (0 when stopped).
        need("u", check=lambda v: _int(v) and v >= 0)
    elif t == "bp":
        need("q", "part", "parts", "i")
        need("s", check=lambda v: isinstance(v, str))
        need("item", check=lambda v: v in PLANNER_ITEMS)
        if _int(msg.get("part")) and _int(msg.get("parts")) and not 1 <= msg["part"] <= msg["parts"]:
            out.append(f"bp: part {msg['part']} of {msg['parts']}")
        if "err" in msg and not isinstance(msg["err"], str):
            out.append("bp: err must be a string")
        if "no" in msg and not (_int(msg["no"]) and msg["no"] > 0):
            out.append(f"bp: no is the item's number: {msg['no']!r}")
        if "src" in msg and msg["src"] not in ("game", "player"):
            out.append(f"bp: src must be game or player: {msg['src']!r}")
    elif t == "bp_ok":
        need("q", "i")
        need("item", check=lambda v: v in PLANNER_ITEMS)
        if "no" in msg and not (_int(msg["no"]) and msg["no"] > 0):
            out.append(f"bp_ok: no is the item's number: {msg['no']!r}")
    elif t == "bp_up":
        need("q", "id")
        need("w", check=lambda v: _int(v) and v >= 1)
    elif t == "bpl":
        need("src", check=lambda v: v in ("game", "player"))
        need("who", check=lambda v: isinstance(v, str))
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 4 and _int(rec[0]) and rec[1] in RECORD_TYPES
                    and isinstance(rec[2], str) and _list(rec[3])
                    and all(isinstance(i, list) and len(i) == 2 and all(isinstance(s, str) for s in i) for i in _items(rec[3]))):
                out.append(f"bpl: record must be [index, type, label, [[icon type, name], ...]]: {rec!r}")
    elif t == "hist":
        need("h")
        need("what", check=lambda v: v in ("blueprint", "deconstruction", "cancel deconstruction", "upgrade", "cancel upgrade",
                                           "settings", "rotation", "wire", "wire removal", "tiles", "tile removal"))
        if "n" in msg and not (_int(msg["n"]) and msg["n"] >= 0):
            out.append(f"hist: n counts what the entry touched: {msg['n']!r}")
        if "again" in msg and msg["again"] != 1:
            out.append(f"hist: again is 1 when the client has the entry already: {msg['again']!r}")
        if "nm" in msg and not isinstance(msg["nm"], str):
            out.append(f"hist: nm is the one name they all have: {msg['nm']!r}")
    elif t == "quals":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 4 and isinstance(rec[0], str) and _int(rec[1]) and rec[2] in (0, 1)
                    and isinstance(rec[3], str) and len(rec[3]) == 6):
                out.append(f"quals: entry must be [name, level, unlocked 0|1, colour rrggbb]: {rec!r}")
        if msg.get("up", 1) != 1:
            out.append(f"quals: up is 1 (bp_set's a is answered) or left out: {msg['up']!r}")
    elif t == "chat":
        need("from", "text", check=lambda v: isinstance(v, str))
        if "c" in msg and not (isinstance(msg["c"], list) and len(msg["c"]) == 3 and all(_num(v) for v in msg["c"])):
            out.append(f"chat: c is the player's colour [r, g, b]: {msg['c']!r}")
        if "to" in msg and not (isinstance(msg["to"], str) and msg["to"]):
            out.append(f"chat: to is \"*\" or the name of who it was whispered to: {msg['to']!r}")
        if "tg" in msg and not (isinstance(msg["tg"], str) and msg["tg"] and msg.get("from")):
            out.append(f"chat: tg is the tag of the player `from` names: {msg['tg']!r}")
        if "ev" in msg:
            if not (msg["ev"] in CHAT_EVENTS and msg.get("from") == "" and msg.get("text") and _int(msg.get("pi")) and msg["pi"] >= 0
                    and isinstance(msg.get("ls"), list) and localised_ok(msg["ls"])):
                out.append(f"chat: a line of the game's own has from \"\", ev (one of {CHAT_EVENTS}), pi, ls and text: {msg!r}")
        elif "ls" in msg or "pi" in msg:
            out.append(f"chat: ls and pi come with ev: {msg!r}")
    elif t == "al":
        out += alert_problems(msg)
    elif t == "spks":
        out += speaker_problems(msg)
    elif t == "alov":
        out += overview_problems(msg)
    elif t in ("pidx", "sigx"):
        need("part", "parts")
        need("l", check=_list)
        kinds = PEDIA_KINDS if t == "pidx" else SIGNAL_TYPES
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 5 and rec[0] in kinds and all(isinstance(v, str) for v in rec[1:])):
                out.append(f"{t}: entry must be [kind, name, group, subgroup, order]: {rec!r}")
        if "g" in msg and not (_list(msg["g"]) and all(isinstance(g, list) and len(g) == 2 and all(isinstance(v, str) for v in g)
                                                        for g in _items(msg["g"]))):
            out.append(f"{t}: g must be [[group, order], ...]: {msg['g']!r}")
    elif t == "names":
        need("part", "parts")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 3 and rec[0] in ("item", "entity", "fluid", "recipe", "tile") and isinstance(rec[1], str)
                    and (isinstance(rec[2], str) or isinstance(rec[2], list) and rec[2] and isinstance(rec[2][0], str))):
                out.append(f"names: entry must be [kind, name, localised name]: {rec!r}")
    elif t == "phist":
        need("part", "parts")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 4 and isinstance(rec[0], str) and rec[0]
                    and _list(rec[1]) and all(isinstance(m, str) and m for m in _items(rec[1]))
                    and rec[2] in ("item", "entity", "fluid", "recipe", "technology", "tile")
                    and isinstance(rec[3], list) and rec[3] and all(isinstance(n, str) for n in rec[3])):
                out.append(f"phist: entry must be [created, [changed, ...], kind, [names...]]: {rec!r}")
            elif rec[0] == "base" and not _items(rec[1]):
                out.append(f"phist: the base mod's own unchanged prototypes aren't listed: {rec!r}")
    elif t == "mshort":
        need("part", "parts")
        need("s", "hk", check=_list)
        for rec in _items(msg.get("s")):
            if not (isinstance(rec, list) and len(rec) == 7 and rec[0] and all(isinstance(rec[i], str) for i in (0, 1, 2, 3, 6))
                    and rec[4] in (0, 1) and isinstance(rec[5], (str, list))):
                out.append(f"mshort: s must be [[name, action, item, technology, toggleable 0/1, title, control], ...]: {rec!r}")
        for rec in _items(msg.get("hk")):
            if not (isinstance(rec, list) and len(rec) == 4 and rec[0] and all(isinstance(v, str) for v in rec[:3])
                    and isinstance(rec[3], (str, list))):
                out.append(f"mshort: hk must be [[name, default keys, linked control, title], ...]: {rec!r}")
    elif t == "mshst":
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 3 and isinstance(rec[0], str) and rec[1] in (0, 1) and rec[2] in (0, 1)):
                out.append(f"mshst: entry must be [name, available 0/1, switched on 0/1]: {rec!r}")
    elif t == "plock":
        need("part", "parts")
        need("l", check=_list)
        if msg.get("hide") not in (0, 1):
            out.append(f"plock: hide must be 0 or 1: {msg.get('hide')!r}")
        if "all" in msg and msg["all"] not in (0, 1):
            out.append(f"plock: all must be 0 or 1: {msg['all']!r}")
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 2 and rec[0] in PEDIA_KINDS and isinstance(rec[1], str)):
                out.append(f"plock: entry must be [kind, name]: {rec!r}")
        if msg.get("hide") == 0 and msg.get("all") != 1 and _items(msg.get("l")):
            out.append(f"plock: nothing is locked while unresearched things are shown: {msg!r}")
    elif t == "pedia":
        out += pedia_problems(msg)
    elif t == "gfx":
        out += gfx_problems(msg)
    elif t == "lnets":
        out += lnets_problems(msg)
    elif t == "lnet":
        need("id")
        if msg.get("found") == 1:
            out += network_problems(msg, "lnet")
        elif msg.get("found") != 0:
            out.append(f"lnet: found must be 0 or 1: {msg!r}")
    elif t == "lnet_locs":
        need("id", "si")
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 4 and _int(rec[0]) and _int(rec[1])
                    and isinstance(rec[2], str) and _int(rec[3]) and rec[3] >= 0):
                out.append(f"lnet_locs: entry must be [x, y, proto, count]: {rec!r}")
    elif t == "stats":
        need("prec")
        need("kind", check=lambda v: v in STATS_KINDS)
        need("l", check=_list)
        for rec in _items(msg.get("l")):
            if not (isinstance(rec, list) and len(rec) == 5 and isinstance(rec[0], str) and all(_num(v) for v in rec[1:])):
                out.append(f"stats: row must be [name, in rate, out rate, in total, out total]: {rec!r}")
        if "si" in msg and not _int(msg["si"]):
            out.append(f"stats: si is a surface index (0 all): {msg['si']!r}")
        for g in _items(msg.get("gr", [])):
            if not (isinstance(g, list) and len(g) == 3 and isinstance(g[0], str) and all(
                    _list(g[i]) and all(_num(v) for v in _items(g[i])) for i in (1, 2))):
                out.append(f"stats: graph line must be [name, [in...], [out...]]: {g!r}")
        for rec in _items(msg.get("st", [])):
            if not (isinstance(rec, list) and len(rec) == 3 and isinstance(rec[0], str) and all(_num(v) for v in rec[1:])):
                out.append(f"stats: storage row must be [name, stored over the time scale, stored now]: {rec!r}")
        for g in _items(msg.get("sgr", [])):
            if not (isinstance(g, list) and len(g) == 2 and isinstance(g[0], str)
                    and _list(g[1]) and all(_num(v) for v in _items(g[1]))):
                out.append(f"stats: storage graph line must be [name, [stored...]]: {g!r}")
        if "q" in msg and not isinstance(msg["q"], str):
            out.append(f"stats: q must be a quality filter string: {msg['q']!r}")
        if "prec" in msg and not (_int(msg["prec"]) and 1 <= msg["prec"] <= 9):
            out.append(f"stats: prec is 1-8 (5 s ... 1000 h) or 9 (All): {msg['prec']!r}")
        if "ef" in msg and not (isinstance(msg["ef"], list) and len(msg["ef"]) == 6 and all(_num(v) for v in msg["ef"])):
            out.append(f"stats: ef must be [met, demand, used, available, stored, capacity]: {msg['ef']!r}")
    elif t == "rs":
        need("pr")
        need("cur", check=lambda v: isinstance(v, str))
        need("q", check=_strs)
        if "ds" in msg:  # Disco Science in the game (disco_science.lua); absent without it
            ds = msg["ds"]
            colors = ds.get("c") if isinstance(ds, dict) else None
            labs = ds.get("l") if isinstance(ds, dict) else None
            if not (isinstance(colors, list) and colors and len(colors) % 3 == 0
                    and all(_int(v) and 0 <= v <= 255 for v in colors)):
                out.append(f"rs: ds.c must be colours as r, g, b of 0..255: {ds!r}")
            elif ds.get("q") not in (0, 1):
                out.append(f"rs: ds.q must be 0 or 1: {ds!r}")
            elif not (labs == {} or isinstance(labs, list) and all(
                    isinstance(x, list) and len(x) == 2 and isinstance(x[0], str) and _num(x[1]) and x[1] > 0 for x in labs)):
                out.append(f"rs: ds.l must be [name, scale] rows: {ds!r}")
    elif t == "rblk":
        need("b", check=_list)
        for rec in _items(msg.get("b")):
            if not (isinstance(rec, list) and len(rec) == 2 and _int(rec[0]) and _int(rec[1])):
                out.append(f"rblk: entry must be [rail_unit, block_id]: {rec!r}")
                break
    elif t == "steps":
        out += steps_problems(msg)
    elif t == "smk":
        out += smk_problems(msg)
    elif t == "lodm":
        need("si", "q", "part", "parts")
        need("w", check=lambda v: isinstance(v, list))
        if _int(msg.get("part")) and _int(msg.get("parts")):
            if not (1 <= msg["part"] <= msg["parts"]):
                out.append(f"lodm: bad part/parts: {msg['part']}/{msg['parts']}")
        for row in _items(msg.get("w")):
            if not (isinstance(row, list) and len(row) >= 3 and len(row) % 2 == 1 and all(_int(v) for v in row)):
                out.append(f"lodm: row must be [cy, x, count, ...]: {row!r}")
                break
            if any(row[i] < 1 for i in range(2, len(row), 2)):
                out.append(f"lodm: run count must be >= 1: {row!r}")
                break
    elif t == "lodr":
        need("si", "q")
        need("l", check=lambda v: isinstance(v, list))
        l = msg.get("l")
        if isinstance(l, list):
            if len(l) % 3 or not all(_int(v) for v in l):
                out.append(f"lodr: l must be [rx, ry, rev, ...] integers: {l!r}")
            elif any(l[i] < 0 for i in range(2, len(l), 3)):
                out.append(f"lodr: rev must be >= 0: {l!r}")
    elif t == "lod":
        need("si", "cx", "cy")
        res = msg.get("res")
        if not (_int(res) and res in (2, 4, 8, 16, 32)):
            out.append(f"lod: bad or missing res: {res!r}")
        elif "none" in msg:
            if not (_int(msg["none"]) and msg["none"] == 1):
                out.append(f"lod: none must be 1: {msg['none']!r}")
        else:
            if not (_int(msg.get("rv")) and msg["rv"] >= 0):
                out.append(f"lod: bad or missing rv: {msg.get('rv')!r}")
            if "pol" in msg and not (_int(msg["pol"]) and msg["pol"] >= 0):
                out.append(f"lod: pol must be a whole number >= 0: {msg['pol']!r}")
            cells = (32 // res) ** 2
            tl = msg.get("tl")
            if not (isinstance(tl, list) and len(tl) >= 2 and len(tl) % 2 == 0 and all(_int(v) for v in tl)):
                out.append(f"lod: tl must be non-empty [tile_id, count, ...] integers: {tl!r}")
            elif any(tl[i] < 1 for i in range(0, len(tl), 2)) or any(tl[i] < 1 for i in range(1, len(tl), 2)):
                out.append(f"lod: tl tile_id and count must be >= 1: {tl!r}")
            elif sum(tl[1::2]) != cells:
                out.append(f"lod: tl covers {sum(tl[1::2])} cells, not {cells}")
            el = msg.get("el")
            if not (isinstance(el, list) and len(el) >= 3 and len(el) % 3 == 0 and all(_int(v) for v in el)):
                out.append(f"lod: el must be non-empty [proto_id, flags, count, ...] integers: {el!r}")
            else:
                total_e = 0
                for i in range(0, len(el), 3):
                    pid, flags, cnt = el[i], el[i + 1], el[i + 2]
                    if pid < 0 or not (0 <= flags <= 255) or cnt < 1:
                        out.append(f"lod: bad el triple [{pid}, {flags}, {cnt}]")
                        break
                    dens = flags % 16
                    if (pid == 0 and dens != 0) or (pid > 0 and dens == 0):
                        out.append(f"lod: bad density {dens} for proto_id {pid}")
                        break
                    total_e += cnt
                else:
                    if total_e != cells:
                        out.append(f"lod: el covers {total_e} cells, not {cells}")
    return out
