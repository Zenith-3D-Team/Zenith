#!/usr/bin/env python3
"""Writes client/data/weapon_fx.json: how Factorio draws what weapons fire and what they leave,
read from its own prototype data (factorio --dump-data, as tools/icon_index.py does).

    python tools/weapon_fx_index.py [--factorio DIR] [--check]

Keeps only file names and numbers: the client loads the sheets from the player's own install at
runtime (client/scripts/fx/weapon_fx.gd). --check reports sheets missing from the install and
writes nothing.

Format (every key short, the file is loaded at start):
  "ex":   {explosion: {"v": [variation, ...], "l": light, "sm": [trivial smoke, count], "rot": 1,
           "beam": 1, "h": height, "snd": sound}}
  "pr":   {projectile or artillery-projectile: {"a": variations, "l": light, "smk": [[smoke, frequency,
           deviation [x, y]], ...], "acc": acceleration, "hit": effects, "art": 1}}
  "st":   {stream: {"p": particle, "sp": spine, "hs": horizontal speed, "va": vertical
           acceleration (tiles per tick), "psi": ticks between particles, "pst": ticks it spawns
           them for, "ss": start scale, "sa": start alpha, "smk": [[smoke, frequency], ...]}}
           A stream entity stays where it was made while its particles fly inside it (2.1.23),
           and the API tells neither its source nor its target.
  "bm":   {beam: {"w": width, "start"|"ending"|"head"|"tail"|"body": variations}}
  "fi":   {fire: {"a": variations, "bp": burnt patch variations, "fin": fade-in ticks,
           "fout": fade-out ticks, "alpha": flame alpha, "l": light, "life": [initial_lifetime,
           lifetime_increase_by, lifetime_increase_cooldown, maximum_lifetime, delay_between_initial_flames]}}
  "sw":   {smoke-with-trigger: {"a": variations, "c": colour, "n": particles, "spr": [x, y],
           "dur": ticks, "fade": ticks, "cyc": 1}}
  "ts":   {trivial-smoke: {"a": variations, "dur": ticks, "fin": ticks, "fade": ticks,
           "s0": start scale, "s1": end scale, "c": colour}}
  "sc":   {scorch-mark corpse: {"a": variations of its ground patch, "life": ticks it lies there}}
  "pa":   {particle: {"a": variations, "life": ticks}}
  "ammo": {ammo or capsule item: {"k": "instant"|"projectile"|"stream"|"beam"|"line", "src": effects,
           "tgt": effects, "p": what it fires, "n": how many, "line": explosion along a line}}
  "gun":  {gun: {"cd": cooldown ticks, "pcd": projectile creation distance, "r": range,
           "k": attack type, "shell": [particle, creation distance, speed, vertical speed]}}
  "dying": {entity: explosion}
  "bits": {explosion or entity: {"ex": made with the explosion, "die": as the entity dies}}, each a list of
           rows [particle, count, count deviation, probability, [[x, y], ...] offsets, [x0, y0, x1, y1] offset
           deviation, height, deviation, vertical speed, deviation, speed from the centre, deviation, frame
           speed, deviation, ticks they are spread over, tint or null, and where it has one its streak: tail
           length, deviation, width]; tiles and tiles per tick. A particle
           source an explosion makes (the blood of a hit) is one row, a particle each tick it lasts
  "pt":   {particle in "bits": {"a": [layer, ...] with every variation's frames one after another, "n":
           frames of one variation, "life": ticks, "fade": ticks, "va": vertical acceleration, "mm":
           movement kept per tick, "mg": and once on the ground}}
  "puff": {explosion: [[trivial smoke, count, [x0, y0, x1, y1] offset deviation, speed from the centre,
           deviation], ...]}: the smoke it makes beside its own "sm"
  "wv":   {explosion: [[what each leaves, "ex" or "ts", how many, radius, starting speed, deviation, acceleration,
           how far it goes on moving or -1, deviation, copies, offset, speed from the centre], ...]}: the unseen
           projectiles an atomic bomb sends out beside that explosion, and what each leaves where it ends
  "lk":   {explosion or trivial smoke in "wv": {"s": scale, "sd": deviation, "s0": scale at first, "in": ticks to
           full size, "inc": growth per tick, "out": ticks of shrinking at the end, "s1": scale at the end,
           "fi", "fo": fade-in and fade-out ticks}}
  "cam":  {explosion or lightning: [strength, ticks, ease-in ticks, ease-out ticks, delay ticks, tiles
           away up to which it is seen in full, tiles away where it ends]}: Factorio's camera effect (the
           fullscreen flash), kept with the explosion made beside it, so whatever makes that one has it.
  "sk":   {sticker: {"a": variations, "one": 1 for a single picture (single_particle), else scattered over the
           owner's sticker box, "fire": 1 for one that burns (spread_fire_entity, Factorio's own test)}}; stickers
           without a picture (stuns) are left out
  "sb":   {unit, character, car or spider: its sticker box [x1, y1, x2, y2]} (sticker_box, else collision_box)

A variation is a list of layers; a layer is [files, width, height, frames, line length, speed
(frames per tick), scale, [shift x, shift y], additive, tint or null, [x, y] in the sheet, glow
(draw_as_glow: lit by itself, not dimmed at night)]. `files` lists one file, or Factorio's stripes as [[file, frames across,
frames down], ...]. Shadows and light-only layers are left out. Effects are [[name, only when
visible], ...]: explosions and scorch marks the effect creates. A headless server with no player
never creates the "only when visible" ones (checked in 2.1.23), so the client plays those itself.
"""

import argparse
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import icon_index  # noqa: E402

OUT = os.path.join(REPO, "client", "data", "weapon_fx.json")
SHELL_PARTICLES = ("shell-particle", "shotgun-shell-particle", "railgun-shell-particle", "artillery-shell-particle")


def num(v, digits=4):
    return round(float(v), digits)


def shift_of(s):
    if isinstance(s, dict):
        return [num(s.get("x", 0)), num(s.get("y", 0))]
    if isinstance(s, (list, tuple)) and len(s) == 2:
        return [num(s[0]), num(s[1])]
    return [0, 0]


def tint_of(t):
    if t is None:
        return None
    if isinstance(t, dict):
        t = [t.get("r", 1), t.get("g", 1), t.get("b", 1), t.get("a", 1)]
    t = [float(v) for v in t] + [1.0] * (4 - len(t))
    if max(t[:3]) > 1.0:  # 0..255
        t = [v / 255.0 for v in t[:3]] + [t[3] / 255.0 if t[3] > 1.0 else t[3]]
    return [num(v, 3) for v in t[:4]]


def layer_of(x):
    """One sprite or animation layer, or None for shadows and light-only layers."""
    if not isinstance(x, dict) or x.get("draw_as_shadow") or x.get("draw_as_light"):
        return None
    if "hr_version" in x:
        x = x["hr_version"]
    frames = int(x.get("frame_count", 1) or 1)
    if "stripes" in x:
        files = [[icon_index.file_of(s["filename"]), int(s.get("width_in_frames", 1)), int(s.get("height_in_frames", 1))]
                 for s in x["stripes"]]
        line = files[0][1]
    elif "filenames" in x:
        line = int(x.get("line_length", frames) or frames)
        per = int(x.get("lines_per_file", 1) or 1)
        files = [[icon_index.file_of(f), line, per] for f in x["filenames"]]
    elif "filename" in x:
        files = [icon_index.file_of(x["filename"])]
        line = int(x.get("line_length", 0) or 0) or frames
    else:
        return None
    if "sheet" in x:
        return None
    w = int(x.get("width", x.get("size", 0)) or 0)
    h = int(x.get("height", x.get("size", 0)) or 0)
    if isinstance(x.get("size"), list):
        w, h = int(x["size"][0]), int(x["size"][1])
    repeat = int(x.get("repeat_count", 1) or 1)
    speed = num(x.get("animation_speed", 1))
    if repeat > 1 and frames == 1:
        speed = 0
    additive = x.get("blend_mode") in ("additive", "additive-soft")
    return [files, w, h, frames, line, speed, num(x.get("scale", 1)), shift_of(x.get("shift")), 1 if additive else 0,
            tint_of(x.get("tint")), [int(x.get("x", 0)), int(x.get("y", 0))], 1 if x.get("draw_as_glow") else 0]


def variation_of(x):
    if isinstance(x, dict) and "layers" in x:
        out = []
        for l in x["layers"]:
            out.extend(variation_of(l))
        return out
    if isinstance(x, dict) and "sheet" in x:
        return variation_of(x["sheet"])
    l = layer_of(x)
    return [l] if l else []


def variations(x):
    """Animation, AnimationVariations, Sprite or a list of them -> [[layer, ...], ...]."""
    if x is None:
        return []
    if isinstance(x, dict) and "sheet" in x and isinstance(x["sheet"], dict):
        # SpriteVariations / AnimationSheet: variation_count frames across, one per variation.
        sheet = x["sheet"]
        l = layer_of(dict(sheet, frame_count=1))
        if not l:
            return []
        count = int(sheet.get("variation_count", x.get("variation_count", 1)) or 1)
        line = int(sheet.get("line_length", count) or count)
        out = []
        for i in range(count):
            v = list(l)
            v[10] = [l[10][0] + (i % line) * l[1], l[10][1] + (i // line) * l[2]]
            out.append([v])
        return out
    if isinstance(x, list):
        out = []
        for v in x:
            out.extend(variations(v))
        return out
    v = variation_of(x)
    return [v] if v else []


def light_of(l):
    if isinstance(l, list):
        l = l[0] if l else None
    if not isinstance(l, dict):
        return None
    c = tint_of(l.get("color")) or [1, 1, 1, 1]
    return [num(l.get("intensity", 1)), num(l.get("size", 1)), c[:3]]


def sound_of(s):
    if isinstance(s, dict) and "variations" in s:
        s = s["variations"]
    if isinstance(s, dict):
        s = [s]
    if not isinstance(s, list):
        return None
    out = []
    for v in s:
        if isinstance(v, dict) and "filename" in v:
            vol = v.get("volume", v.get("max_volume", 1))
            out.append([icon_index.file_of(v["filename"]), num(vol, 3)])
    return out or None


def as_list(x):
    """`x` as a flat list: a trigger, its deliveries and their effects may each be one or a list, and a
    prototype's `action` that is a list itself lies one deeper once put beside its `final_action`."""
    if x is None:
        return []
    if not isinstance(x, list):
        return [x]
    out = []
    for v in x:
        out.extend(as_list(v))
    return out


def effects(action, found=None, kinds=("explosion", "corpse"), visible_only=False):
    """The explosions and scorch marks a trigger creates, through nested results."""
    found = [] if found is None else found
    for a in as_list(action):
        if not isinstance(a, dict):
            continue
        # An area's effects happen at each thing it hits, not where the projectile landed: the game makes those
        # itself (`pj.x`), but for the "only when visible" ones, played where it landed for want of the places.
        # With target_entities off they happen at the place, as a direct one's.
        if a.get("type") == "area" and a.get("target_entities", True) and found is not None and not visible_only:
            effects([a], found, kinds, True)
            continue
        for delivery in as_list(a.get("action_delivery")):
            if not isinstance(delivery, dict):
                continue
            for key in ("target_effects", "source_effects"):
                for e in as_list(delivery.get(key)):
                    if not visible_only or (isinstance(e, dict) and e.get("only_when_visible")):
                        effect(e, found, kinds)
        for e in as_list(a.get("range_effects")):
            effect(e, found, kinds)
    return found


EXPLOSIONS = set()
CORPSES = set()


def effect(e, found, kinds):
    if not isinstance(e, dict):
        return
    t = e.get("type")
    if t in ("create-entity", "create-explosion"):
        name = e.get("entity_name")
        if name in EXPLOSIONS or name in CORPSES:
            pair = [name, 1 if e.get("only_when_visible") else 0]
            if pair not in found:
                found.append(pair)
    elif t == "nested-result":
        effects(e.get("action"), found, kinds)


def delivery_of(action):
    """(kind, what it fires, count, source effects, target effects, line explosion) of an ammo action."""
    kind, fired, count, src, tgt, line = "instant", "", 1, [], [], ""
    for a in as_list(action):
        if not isinstance(a, dict):
            continue
        if a.get("type") == "line":
            kind = "line"
            le = effects({"range_effects": a.get("range_effects")})
            line = le[0][0] if le else ""
        for d in as_list(a.get("action_delivery")):
            if not isinstance(d, dict):
                continue
            for e in as_list(d.get("source_effects")):
                effect(e, src, None)
            t = d.get("type")
            if t == "projectile":
                kind, fired = "projectile", d.get("projectile", "")
                count = max(count, int(a.get("repeat_count", 1) or 1))
            elif t == "stream":
                kind, fired = "stream", d.get("stream", "")
            elif t == "beam" and kind == "instant":
                kind, fired = "beam", d.get("beam", "")
            elif t == "artillery":
                kind, fired = "projectile", d.get("projectile", "")
            for e in as_list(d.get("target_effects")):
                if isinstance(e, dict) and e.get("type") == "nested-result":
                    k2, f2, n2, s2, t2, _ = delivery_of(e.get("action"))
                    if k2 in ("projectile", "beam", "stream"):
                        kind, fired = k2, f2
                        n = e.get("action")
                        n = n[0] if isinstance(n, list) else n
                        count = max(count, int((n or {}).get("repeat_count", 1) or 1))
                    tgt.extend(x for x in t2 if x not in tgt)
                else:
                    effect(e, tgt, None)
    return kind, fired, count, src, tgt, line


def box_of(b):
    if isinstance(b, dict):
        b = [b.get("left_top", [0, 0]), b.get("right_bottom", [0, 0])]
    return shift_of(b[0]) + shift_of(b[1]) if isinstance(b, list) and len(b) >= 2 else [0, 0, 0, 0]


def particle_of(e, count=None, tint=None):
    """One create-particle effect as "bits" lists it."""
    row = [e["particle_name"], int(e.get("repeat_count", 1) or 1) if count is None else count,
           int(e.get("repeat_count_deviation", 0) or 0), num(e.get("probability", 1)),
           [shift_of(o) for o in as_offsets(e.get("offsets"))], box_of(e.get("offset_deviation"))]
    for key in ("initial_height", "initial_vertical_speed", "speed_from_center"):
        row += [num(e.get(key, 0)), num(e.get(key + "_deviation", 0))]
    tail = [int(e.get("tail_length", 0) or 0), int(e.get("tail_length_deviation", 0) or 0), num(e.get("tail_width", 1))]
    return row + [num(e.get("frame_speed", 1)), num(e.get("frame_speed_deviation", 0)), 0, tint_of(e.get("tint")) or tint] \
        + (tail if tail[0] or tail[1] else [])


def source_rows(e, source):
    """A particle source made by an effect, as rows: one particle a tick for as long as it lasts (the docs give the
    lifetime but no rate)."""
    each = max(1, int(e.get("repeat_count", 1) or 1))
    row = [source["particle"], each * int(source.get("time_to_live", 1)), each * int(source.get("time_to_live_deviation", 0)),
           num(e.get("probability", 1)), [shift_of(o) for o in as_offsets(e.get("offsets"))], box_of(e.get("offset_deviation"))]
    for key in ("height", "vertical_speed", "horizontal_speed"):
        row += [num(source.get(key, 0)), num(source.get(key + "_deviation", 0))]
    return row + [1, 0, int(source.get("time_to_live", 1)), None]


def as_offsets(v):
    return v if isinstance(v, list) and v and isinstance(v[0], (list, dict)) else []


def particles_in(node, sources):
    """What a trigger or a list of trigger effects throws about: create-particle, and the particle `sources` it makes."""
    out = []
    for e in as_list(node):
        if not isinstance(e, dict):
            continue
        if e.get("type") == "create-particle" and e.get("particle_name"):
            out.append(particle_of(e))
        elif e.get("type") == "create-entity" and sources.get(e.get("entity_name"), {}).get("particle"):
            out.append(source_rows(e, sources[e["entity_name"]]))
        elif e.get("type") == "nested-result":
            out += particles_in(e.get("action"), sources)
        elif e.get("action_delivery") and e.get("type") != "area":
            for d in as_list(e["action_delivery"]):
                if isinstance(d, dict):
                    out += particles_in(d.get("source_effects"), sources) + particles_in(d.get("target_effects"), sources)
    return out


def leaves_of(tree):
    """What a felled tree sheds: its first variation's leaves and branches. The leaf's picture is grey and has no tint of
    its own, so it takes the middle of the tree's colours, as its crown does."""
    colours = [tint_of(c)[:3] for c in as_list(tree.get("colors")) if isinstance(c, (dict, list))]
    green = [num(sum(c[k] for c in colours) / len(colours), 3) for k in range(3)] + [1.0] if colours else None
    v = (tree.get("variations") or [None])[0]
    out = []
    for made, count in (("leaf_generation", "leaves_when_destroyed"), ("branch_generation", "branches_when_destroyed")):
        e = v.get(made) if isinstance(v, dict) else None
        n = int(v.get(count, 0) or 0) if e else 0
        if n and e.get("particle_name"):
            out.append(particle_of(e, n, green if made == "leaf_generation" else None))
    return out


def smokes_in(node):
    """The create-trivial-smoke effects of a trigger, direct ones only."""
    out = []
    for e in as_list(node):
        if not isinstance(e, dict):
            continue
        if e.get("type") == "create-trivial-smoke" and e.get("smoke_name"):
            out.append([e["smoke_name"], int(e.get("repeat_count", 1) or 1), box_of(e.get("offset_deviation")),
                        num(e.get("speed_from_center", 0)), num(e.get("speed_from_center_deviation", 0))])
        elif e.get("action_delivery") and e.get("type") != "area":
            for d in as_list(e["action_delivery"]):
                if isinstance(d, dict):
                    out += smokes_in(d.get("source_effects")) + smokes_in(d.get("target_effects"))
    return out


def effect_lists(node):
    """Every list of effects (or single one) anywhere under `node`."""
    if isinstance(node, dict):
        for k, v in node.items():
            if k in ("target_effects", "source_effects"):
                yield as_list(v)
            yield from effect_lists(v)
    elif isinstance(node, list):
        for v in node:
            yield from effect_lists(v)


def look_of(p, smoke):
    if smoke:
        spread = max(1, int(p.get("spread_duration", p.get("duration", 60)) or 1))
        s0, s1 = float(p.get("start_scale", 1)), float(p.get("end_scale", 1))
        return {"s": 1, "sd": 0, "s0": num(s0), "in": 0, "inc": num((s1 - s0) / spread, 5), "out": 0, "s1": 1,
                "fi": int(p.get("fade_in_duration", 0) or 0), "fo": int(p.get("fade_away_duration", 0) or 0)}
    # (The layer's own scale is in its width; this one is the explosion's, over it.)
    return {"s": num(p.get("scale", 1)), "sd": num(p.get("scale_deviation", 0)), "s0": num(p.get("scale_initial", 1)),
            "in": int(p.get("scale_in_duration", 0)), "inc": num(p.get("scale_increment_per_tick", 0), 5),
            "out": int(p.get("scale_out_duration", 0)), "s1": num(p.get("scale_end", 1)),
            "fi": int(p.get("fade_in_duration", 0)), "fo": int(p.get("fade_out_duration", 0))}


def waves_of(d, out):
    """Projectiles without a picture sent out in numbers over an area beside an explosion, and what each leaves."""
    shots = d.get("projectile", {})
    for shot in shots.values():
        for effects_list in effect_lists([shot.get("action"), shot.get("final_action")]):
            boom = next((e["entity_name"] for e in effects_list if isinstance(e, dict) and e.get("entity_name") in EXPLOSIONS
                         and not e.get("check_buildability")), "")
            rows = []
            for e in effects_list:
                for a in as_list(e.get("action")) if isinstance(e, dict) and e.get("type") == "nested-result" else ():
                    if a.get("type") != "area" or a.get("target_entities", True):
                        continue
                    for v in as_list(a.get("action_delivery")):
                        p = shots.get(v.get("projectile")) if isinstance(v, dict) and v.get("type") == "projectile" else None
                        if p is None or variations(p.get("animation")):
                            continue
                        for left in effect_lists(p.get("action")):
                            for m in left:
                                smoke = m.get("type") == "create-trivial-smoke"
                                name = m.get("smoke_name") if smoke else m.get("entity_name")
                                proto = d.get("trivial-smoke" if smoke else "explosion", {}).get(name)
                                if proto is None:
                                    continue
                                rows.append([name, "ts" if smoke else "ex", int(a.get("repeat_count", 1)), num(a["radius"]),
                                             num(v["starting_speed"]), num(v.get("starting_speed_deviation", 0)),
                                             num(p.get("acceleration", 0), 5), num(m.get("max_movement_distance", -1)),
                                             num(m.get("max_movement_distance_deviation", 0)), int(m.get("repeat_count", 1) or 1),
                                             max(abs(x) for x in box_of(m.get("offset_deviation"))), num(m.get("speed_from_center", 0))])
                                out["lk"][name] = look_of(proto, smoke)
            if boom and rows:
                out["wv"][boom] = rows


def strips_of(pictures):
    """([layer, ...] holding every variation's frames one after another, frames of one), for particles."""
    sheet = pictures.get("sheet") if isinstance(pictures, dict) else None
    if sheet:
        each, count = int(sheet.get("frame_count", 1) or 1), int(sheet.get("variation_count", 1) or 1)
        l = layer_of(dict(sheet, frame_count=each * count, line_length=int(sheet.get("line_length", 0) or 0) or each))
        return ([l] if l else []), each
    layers = [v[0] for v in variations(pictures) if v]
    return layers, max([l[3] for l in layers] or [1])


def bits_of(d, out):
    wanted, sources = set(), d.get("particle-source", {})
    for t, protos in d.items():
        for name, p in protos.items() if isinstance(protos, dict) else ():
            if not isinstance(p, dict):
                continue
            if t == "explosion" and smokes_in(p.get("created_effect")):
                out["puff"][name] = smokes_in(p.get("created_effect"))
            rec = {"ex": particles_in(p.get("created_effect"), sources) if t == "explosion" else [],
                   "die": particles_in(p.get("dying_trigger_effect"), sources) + (leaves_of(p) if t == "tree" else [])}
            rec = {k: v for k, v in rec.items() if v}
            if rec:
                out["bits"][name] = rec
                wanted.update(row[0] for rows in rec.values() for row in rows)
    for name in wanted:
        p = d.get("optimized-particle", {}).get(name)
        a, each = strips_of(p.get("pictures")) if p else ([], 1)
        if a:
            life = int(p.get("life_time", 600))
            out["pt"][name] = {"a": a, "n": each, "life": life, "fade": int(p.get("fade_away_duration") or min(60, life // 5)),
                               "va": num(p.get("vertical_acceleration", -0.004), 5), "mm": num(p.get("movement_modifier", 1)),
                               "mg": num(p.get("movement_modifier_when_on_ground", 0.8))}


def camera_effects(node, own, out):
    """Every camera effect below `node`, by the prototype `own` whose created effect it is or the
    explosion made beside it in the same list."""
    if isinstance(node, dict):
        node = [node]
    if not isinstance(node, list):
        return
    for v in node:
        if isinstance(v, dict) and v.get("type") == "camera-effect":
            names = [e["entity_name"] for e in node if isinstance(e, dict) and e.get("entity_name") in EXPLOSIONS
                     and not e.get("check_buildability")]
            for name in [own] if own else names[:1]:
                out[name] = [num(v.get("strength", 0)), int(v["duration"]), int(v.get("ease_in_duration", 0)),
                             int(v.get("ease_out_duration", 0)), int(v.get("delay", 0)),
                             int(v.get("full_strength_max_distance", 0)), int(v.get("max_distance", 0))]
        for w in v.values() if isinstance(v, dict) else [v] if isinstance(v, list) else []:
            if isinstance(w, (dict, list)):
                camera_effects(w, own, out)


def build(d):
    EXPLOSIONS.update(d.get("explosion", {}))
    CORPSES.update(n for n in d.get("corpse", {}) if "scorchmark" in n)
    out = {k: {} for k in ("ex", "pr", "st", "bm", "fi", "sw", "ts", "sc", "pa", "ammo", "gun", "dying", "sk", "sb", "cam", "bits",
                           "pt", "puff", "wv", "lk")}
    bits_of(d, out)
    waves_of(d, out)
    for t, protos in d.items():
        for name, p in protos.items() if isinstance(protos, dict) else ():
            if isinstance(p, dict):
                own = name if t in ("explosion", "lightning") else ""
                camera_effects(p.get("created_effect"), own, out["cam"])
                camera_effects([p.get("action"), p.get("final_action")], "", out["cam"])
    for name, p in d.get("explosion", {}).items():
        rec = {"v": variations(p.get("animations"))}
        if light_of(p.get("light")):
            rec["l"] = light_of(p.get("light"))
        if p.get("smoke"):
            rec["sm"] = [p["smoke"], int(p.get("smoke_count", 1))]
        if p.get("rotate"):
            rec["rot"] = 1
        if p.get("beam"):
            rec["beam"] = 1
        if p.get("height") is not None:
            rec["h"] = num(p["height"])
        if sound_of(p.get("sound")):
            rec["snd"] = sound_of(p.get("sound"))
        out["ex"][name] = rec
    for t in ("projectile", "artillery-projectile"):
        for name, p in d.get(t, {}).items():
            a = variations(p.get("animation") or p.get("picture"))
            rec = {"a": a, "hit": effects([p.get("action"), p.get("final_action")])}
            if light_of(p.get("light")):
                rec["l"] = light_of(p.get("light"))
            smk = []
            for s in as_list(p.get("smoke")):
                if isinstance(s, dict) and s.get("name"):
                    smk.append([s["name"], num(s.get("frequency", 1)), shift_of(s.get("deviation"))])
            if smk:
                rec["smk"] = smk
            if p.get("acceleration"):
                rec["acc"] = num(p["acceleration"], 5)
            if t == "artillery-projectile":
                rec["art"] = 1
            out["pr"][name] = rec
    for name, p in d.get("stream", {}).items():
        rec = {"p": variations(p.get("particle")), "sp": variations(p.get("spine_animation")),
               "hs": num(p.get("particle_horizontal_speed", 0.25)), "va": num(p.get("particle_vertical_acceleration", 0.01), 5),
               "psi": int(p.get("particle_spawn_interval", 2)), "pst": int(p.get("particle_spawn_timeout", 2)),
               "ss": num(p.get("particle_start_scale", 1)), "sa": num(p.get("particle_start_alpha", 1)),
               "hit": effects(p.get("action"))}
        smk = [[s["name"], num(s.get("frequency", 1))] for s in as_list(p.get("smoke_sources")) if isinstance(s, dict) and s.get("name")]
        if smk:
            rec["smk"] = smk
        out["st"][name] = rec
    for name, p in d.get("beam", {}).items():
        g = (p.get("graphics_set") or {}).get("beam") or {}
        rec = {"w": num(p.get("width", 0.5))}
        for part in ("start", "ending", "head", "tail", "body"):
            v = variations(g.get(part))
            if v:
                rec[part] = v
        out["bm"][name] = rec
    for name, p in d.get("fire", {}).items():
        rec = {"a": variations(p.get("pictures")), "bp": variations(p.get("burnt_patch_pictures")),
               "fin": int(p.get("fade_in_duration", 30)), "fout": int(p.get("fade_out_duration", 30)),
               "alpha": num(p.get("flame_alpha", 1)),
               "life": [int(p.get(k, v)) for k, v in (("initial_lifetime", 300), ("lifetime_increase_by", 20), ("lifetime_increase_cooldown", 10),
                                                      ("maximum_lifetime", 4294967295), ("delay_between_initial_flames", 10))]}
        if light_of(p.get("light")):
            rec["l"] = light_of(p.get("light"))
        out["fi"][name] = rec
    for name, p in d.get("smoke-with-trigger", {}).items():
        a = variations(p.get("animation"))
        if not a:
            continue
        spread = p.get("particle_spread")
        rec = {"a": a, "c": tint_of(p.get("color")), "n": int(p.get("particle_count", 1)),
               "spr": shift_of(spread) if spread else [0, 0], "dur": int(p.get("duration", 600)),
               "fade": int(p.get("fade_away_duration", 0) or 0)}
        if p.get("cyclic"):
            rec["cyc"] = 1
        out["sw"][name] = rec
    for name, p in d.get("trivial-smoke", {}).items():
        rec = {"a": variations(p.get("animation")), "dur": int(p.get("duration", 60)),
               "fin": int(p.get("fade_in_duration", 0) or 0), "fade": int(p.get("fade_away_duration", 0) or 0),
               "s0": num(p.get("start_scale", 1)), "s1": num(p.get("end_scale", 1)), "c": tint_of(p.get("color"))}
        out["ts"][name] = rec
    for name in CORPSES:
        p = d["corpse"][name]
        a = variations(p.get("ground_patch"))
        if a:
            out["sc"][name] = {"a": a, "life": int(p.get("time_before_removed", 36000))}
    for name in SHELL_PARTICLES:
        p = d.get("optimized-particle", {}).get(name)
        if p:
            out["pa"][name] = {"a": variations(p.get("pictures")), "life": int(p.get("life_time", 600))}
    for t in ("ammo", "capsule"):
        for name, item in d.get(t, {}).items():
            if t == "ammo":
                at = item.get("ammo_type")
                if isinstance(at, list):
                    at = next((x for x in at if x.get("source_type", "default") == "default"), at[0])
            else:
                ap = (item.get("capsule_action") or {}).get("attack_parameters") or {}
                at = ap.get("ammo_type")
            if not isinstance(at, dict):
                continue
            kind, fired, count, src, tgt, line = delivery_of(at.get("action"))
            rec = {"k": kind}
            if fired:
                rec["p"] = fired
            if count > 1:
                rec["n"] = count
            if src:
                rec["src"] = src
            if tgt:
                rec["tgt"] = tgt
            if line:
                rec["line"] = line
            out["ammo"][name] = rec
    for name, g in d.get("gun", {}).items():
        ap = g.get("attack_parameters") or {}
        rec = {"cd": num(ap.get("cooldown", 1)), "pcd": num(ap.get("projectile_creation_distance", 0)),
               "r": num(ap.get("range", 0)), "k": ap.get("type", "projectile")}
        sp = ap.get("shell_particle")
        if isinstance(sp, dict) and sp.get("name"):
            rec["shell"] = [sp["name"], num(sp.get("creation_distance", 0)), num(sp.get("speed", 0.1)),
                            num(sp.get("vertical_speed", 0.04))]
        out["gun"][name] = rec
    for t, protos in d.items():
        if not isinstance(protos, dict):
            continue
        for name, p in protos.items():
            de = p.get("dying_explosion") if isinstance(p, dict) else None
            if isinstance(de, list):
                de = de[0] if de else None
            if isinstance(de, dict):
                de = de.get("name")
            if isinstance(de, str) and de in EXPLOSIONS:
                out["dying"][name] = de
    for name, p in d.get("sticker", {}).items():
        a = variations(p.get("animation"))
        if a:
            rec = {"a": a}
            if p.get("single_particle"):
                rec["one"] = 1
            if p.get("spread_fire_entity"):
                rec["fire"] = 1
            out["sk"][name] = rec
    for t in ("unit", "character", "car", "spider-vehicle", "spider-unit"):
        for name, p in d.get(t, {}).items():
            box = p.get("sticker_box") or p.get("collision_box")
            if box:
                out["sb"][name] = [num(v) for corner in box[:2] for v in corner[:2]]
    return out


def files_in(rec, acc):
    if isinstance(rec, list) and len(rec) == 12 and isinstance(rec[0], list) and isinstance(rec[1], int):
        for f in rec[0]:
            acc.add(f[0] if isinstance(f, list) else f)
        return
    if isinstance(rec, dict):
        for v in rec.values():
            files_in(v, acc)
    elif isinstance(rec, list):
        for v in rec:
            files_in(v, acc)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--factorio", default=icon_index.FACTORIO)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--dump", help="read a data-raw-dump.json instead of running Factorio")
    args = parser.parse_args()
    if args.dump:
        with open(args.dump, encoding="utf-8") as f:
            d = json.load(f)
    else:
        d = icon_index.dump(args.factorio)
    out = build(d)
    if args.check:
        files = set()
        files_in(out, files)
        missing = [f for f in sorted(files) if not os.path.exists(os.path.join(args.factorio, "data", f))]
        for f in missing:
            print("missing:", f)
        print("%d sheets, %d missing" % (len(files), len(missing)))
        return 1 if missing else 0
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, separators=(",", ":"), sort_keys=True)
        f.write("\n")
    print("wrote %s: %s" % (OUT, ", ".join("%s %d" % (k, len(v)) for k, v in out.items())))
    return 0


if __name__ == "__main__":
    sys.exit(main())
