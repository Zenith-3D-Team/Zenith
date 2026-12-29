"""Independent GLB and enhanced Zenith cargo-silo clearance checks.

Uses NumPy and Pillow. Run from the checkout with
python tools/model_art/check_orbit.py --report art-src/model-review/batch-002/orbit-check.json
Use --baseline-only to inspect the built-in models before generating the pack.
All positions use Godot axes in tiles. No simulation or generator imports.
"""
import argparse
from collections import defaultdict
from io import BytesIO
import json
import math
from pathlib import Path
import re
import struct
import sys

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
WORLD = ROOT / "client/scripts/world"
BASELINE = ROOT / "client/assets/models/packs/placeholders"
sys.path.insert(0, str(ROOT / "tools/models"))
from check import node_matrix  # noqa: E402

XZ = [0, 2]
DOORS = ("anim_door_silo_e", "anim_door_silo_w")


def number(file, constant):
    source = (WORLD / file).read_text(encoding="utf8")
    return float(re.search(r"const " + constant + r" := ([\d.]+)", source)[1])


def contract(path=None):
    args = {key: number("rockets.gd", key) for key in
            ("DOOR_TIME", "RISE_TIME", "RISE_DEPTH_3D", "LIFT_AFTER", "CLIMB_SCALE",
             "CLIMB_POWER", "CLEAR_OF_SHAFT", "CLAMP_ENGAGE_TIME", "CLAMP_RELEASE_TIME", "IGNITE_AFTER")}
    # art_launch.gd sends fixed bridge phase changes. Pack timing changes the
    # response of the meshes, never the simulated event schedule.
    stage = (ROOT / "client/tests/art_launch.gd").read_text(encoding="utf8")
    args["wait"] = float(re.search(r"const SEND := READY \+ ([\d.]+)", stage)[1])
    args["stage_open"] = float(re.search(r"const OPEN := ([\d.]+)", stage)[1])
    args["stage_door"] = args["DOOR_TIME"]
    args["stage_rise"] = args["RISE_TIME"]
    args["close_request"] = args["LIFT_AFTER"] + float(re.search(r"if t >= LIFT\+([\d.]+):", stage)[1])
    args["sink"] = number("visuals.gd", "ROCKET_SINK")
    args["depth"] = number("rocket_vfx.gd", "SHAFT_DEPTH")
    lib = (WORLD / "model_library.gd").read_text(encoding="utf8")
    for node in DOORS:
        line = next(s for s in lib.splitlines() if '"' + node[5:] + '": {"slide"' in s)
        args[node] = [float(n) for n in line.split("Vector3(")[1].split(")")[0].split(",")]
        if float(line.split('"time": ')[1].split("}")[0]) != args["DOOR_TIME"]:
            raise ValueError("Hatch and rise timing sources disagree")
    values = {}
    if path and (path / "pack.json").exists():
        doc = json.loads((path / "pack.json").read_text(encoding="utf-8-sig"))
        args["sink"] = doc.get("rocket_sink", args["sink"])
        values = doc.get("animations", {}).get("rocket-silo", {})
    launch = values.get("launch", {})
    parts = values.get("parts", {})
    for key in ("DOOR_TIME", "RISE_TIME", "LIFT_AFTER", "CLIMB_SCALE", "CLIMB_POWER",
                "CLAMP_ENGAGE_TIME", "CLAMP_RELEASE_TIME", "IGNITE_AFTER", "sink"):
        args[key] = launch.get(key.lower(), args[key])
    args["CLEAR_OF_SHAFT"] = launch.get("clearance", args["CLEAR_OF_SHAFT"])
    args["RISE_DEPTH_3D"] = launch.get("rise_depth", args["RISE_DEPTH_3D"])
    args["depth"] = args["sink"] + args["RISE_DEPTH_3D"]
    for name, default in dict(clamp_count=3, clamp_radius=.94, clamp_angle=.35, clamp_height=-.28,
                              clamp_open_pitch=-1.48, clamp_closed_pitch=.42, clamp_open_scale=1.,
                              clamp_closed_scale=1., shake_scale=1.).items():
        args[name] = launch.get(name, default)
    for node in DOORS:
        part = parts.get(node[5:], {})
        args[node] = [v * part.get("open", 1) for v in part.get("slide", args[node])]
        args[node+"_time"] = part.get("time", args["DOOR_TIME"]) / abs(part.get("speed", 1))
    if parts.get("fan_silo", {}).get("axis", [1, 0, 0]) != [1, 0, 0]:
        raise ValueError("Fan sweep requires the authored X-axis")
    slide = parts.get("lift_silo", {}).get("slide", [0, .9, 0])
    if slide[0] or slide[2] or slide[1] < 0:
        raise ValueError("Lift sweep requires positive vertical travel")
    args["service_travel"] = slide[1]
    return args


def decode(path):
    raw = path.read_bytes()
    magic, version, length, size, kind = struct.unpack_from("<4s4I", raw)
    if (magic, version, length, kind) != (b"glTF", 2, len(raw), 0x4E4F534A):
        raise ValueError("Invalid GLB header")
    data = memoryview(raw)[28+size:]
    doc = json.loads(raw[20:20+size])

    def array(index):
        a = doc["accessors"][index]
        if "sparse" in a or a.get("normalized"):
            raise ValueError("Expected dense mesh attributes")
        view = doc["bufferViews"][a["bufferView"]]
        dtype = np.dtype({5126:"<f4", 5121:"u1", 5123:"<u2", 5125:"<u4"}[a["componentType"]])
        n = {"VEC3":3, "VEC2":2, "SCALAR":1}[a["type"]]
        start = view.get("byteOffset", 0) + a.get("byteOffset", 0)
        stride = view.get("byteStride", dtype.itemsize*n)
        v = np.ndarray((a["count"], n), dtype, data, start, (stride, dtype.itemsize))
        if not np.isfinite(v).all():
            raise ValueError("Non-finite mesh attribute")
        return v.astype(float) if dtype.kind == "f" else v

    return doc, data, array


def maps(doc, data, materials):
    pages = {}
    for index in materials:
        m = doc["materials"][index]
        pbr = m["pbrMetallicRoughness"]
        orm = pbr["metallicRoughnessTexture"]["index"]
        if m["occlusionTexture"]["index"] != orm or m.get("alphaMode", "OPAQUE") != "OPAQUE":
            raise ValueError("Expected opaque PBR with packed ORM")
        for usage, tex in (("albedo", pbr["baseColorTexture"]["index"]), ("orm",orm),
                           ("normal", m["normalTexture"]["index"])):
            image = doc["images"][doc["textures"][tex]["source"]]
            view = doc["bufferViews"][image["bufferView"]]
            start = view.get("byteOffset", 0)
            with Image.open(BytesIO(data[start:start+view["byteLength"]])) as im:
                channels = im.convert("RGB").getextrema()
                if usage == "orm" and (channels[1][1] == 0 or channels[2][1] == 0):
                    raise ValueError("Empty material channel")
                if usage == "normal" and channels[2][1] < 128:
                    raise ValueError("Invalid normal map")
                pages[usage] = {"size": im.size, "range":channels}
    return pages


def cross2(a,b):
    return a[...,0]*b[...,1] - a[...,1]*b[...,0]


def mesh(path):
    doc, data, array = decode(path)
    parts, pivots, materials = defaultdict(list), {}, set()
    stats = dict(vertices=0, surfaces=0, triangles=0, degenerate=0, bad_uv=0, bad_normals=0, winding=0)

    def visit(idx, transform):
        node = doc["nodes"][idx]
        world = transform @ np.array(node_matrix(node))
        if "mesh" in node:
            name = node.get("name", "body")
            pivots[name] = world[:3,3]
            for prim in doc["meshes"][node["mesh"]]["primitives"]:
                if prim.get("mode",4) != 4:
                    raise ValueError("Expected triangles")
                at = prim["attributes"]
                pos, uv, normal = (array(at[k]) for k in ("POSITION","TEXCOORD_0","NORMAL"))
                indices = (array(prim["indices"]) if "indices" in prim else np.arange(len(pos))).reshape(-1,3)
                materials.add(prim["material"])
                stats["vertices"] += len(pos)
                stats["surfaces"] += 1
                stats["triangles"] += len(indices)
                stats["bad_normals"] += int((abs(np.linalg.norm(normal,axis=1)-1) > 0.002).sum())
                a,b,c = pos[indices].transpose(1,0,2)
                n = np.cross(b-a,c-a)
                stats["degenerate"] += int((np.linalg.norm(n,axis=1) < 1e-10).sum())
                stats["winding"] += int(((n*normal[indices].mean(axis=1)).sum(axis=1) < 0).sum())
                a,b,c = uv[indices].transpose(1,0,2)
                stats["bad_uv"] += int((abs(cross2(b-a,c-a)) < 1e-12).sum())
                parts[name].append((pos @ world[:3,:3].T + world[:3,3])[indices])
        for child in node.get("children", []):
            visit(child,world)

    for root in doc["scenes"][doc.get("scene",0)]["nodes"]:
        visit(root, np.eye(4))
    pieces = {name:np.concatenate(group) for name,group in parts.items()}
    vertices = np.concatenate(list(pieces.values())).reshape(-1,3)
    stats.update(parts={name:len(group) for name,group in pieces.items()}, materials=len(materials),
                 min_xyz=vertices.min(axis=0).round(6).tolist(), max_xyz=vertices.max(axis=0).round(6).tolist(),
                 maps=maps(doc,data,materials))
    return pieces, pivots, stats


def radial_min(points):
    """Distance from centre to projected triangles, including edge interiors."""
    p, q = points, np.roll(points,-1,axis=1)
    turn = cross2(p,q)
    if (turn.min(axis=1)>0).any() or (turn.max(axis=1)<0).any():
        return 0.
    edge = q-p
    t = np.clip(-np.sum(p*edge,axis=-1) / np.maximum(1e-20,np.sum(edge**2,axis=-1)),0,1)
    return float(np.linalg.norm(p+edge*t[...,None],axis=2).min())


def radius_in_slab(tri, low, high):
    """Clip each edge at the contact heights so long triangles cannot escape a slice."""
    a,b = tri.reshape(-1,3), np.roll(tri,-1,axis=1).reshape(-1,3)
    pts = [a[(a[:,1]>=low) & (a[:,1]<=high)]]
    for h in (low,high):
        m = (a[:,1]-h)*(b[:,1]-h)<0
        t = (h-a[m,1])/(b[m,1]-a[m,1])
        pts.append(a[m]+t[:,None]*(b[m]-a[m]))
    return float(np.linalg.norm(np.concatenate(pts)[:,XZ],axis=1).max(initial=0.))


def aperture(parts, pivots, config):
    doors = np.concatenate([parts[k] for k in DOORS])
    plane = doors.reshape(-1,3)[:,XZ]
    centre = (plane.max(axis=0)+plane.min(axis=0))/2
    r = float(np.clip(np.ptp(plane,axis=0).max()/2,2.,3.2))
    moved = np.concatenate([parts[k]+config[k] for k in DOORS])
    static, stripped = [], 0
    for key, tri in parts.items():
        if key in DOORS:
            continue
        points = tri[:,:,XZ]-centre
        if key == "anim_fan_silo":
            # Sweep the local X-axis fan through a complete turn.
            sweep = np.linalg.norm(tri[:,:,1:]-pivots[key][1:],axis=-1).max()
            x = max(0.,points[:,:,0].min(),-points[:,:,0].max())
            z = max(0.,abs(pivots[key][2]-centre[1])-sweep)
            static.append(math.hypot(x,z))
            continue
        # Mirror ModelLibrary._strip_silo_pit_cap on the static shell only.
        keep = np.ones(len(tri),dtype=bool)
        if not key.startswith("anim_"):
            a,b,c = tri.transpose(1,0,2)
            normals = np.cross(b-a,c-a)
            flat = abs(normals[:,1]) > .90*np.linalg.norm(normals,axis=1)
            inside = np.linalg.norm(points.mean(axis=1),axis=1) < .94*r
            within = np.linalg.norm(points,axis=-1).max(axis=1) < r+.18
            keep = ~(flat & inside & within & (tri[:,:,1].max(axis=1)<.09) & (tri[:,:,1].min(axis=1)>-.56))
            stripped += int((~keep).sum())
        if keep.any():
            static.append(radial_min(points[keep]))
    return dict(centre_xz=centre.round(6).tolist(), radius=r, shell_radius=min(static),
                removed_cap_triangles=stripped, open_leaf_radius=radial_min(moved[:,:,XZ]-centre),
                low_y=float(min(doors[:,:,1].min(),moved[:,:,1].min())),
                high_y=float(max(doors[:,:,1].max(),moved[:,:,1].max())))


def vertical_hit(tri, xz, h):
    """Closest face on a line through a clamp's top edge."""
    a,b,c = tri.transpose(1,0,2)
    u,v,p = (b-a)[:,XZ], (c-a)[:,XZ], xz-a[:,XZ]
    det = cross2(u,v)
    good = abs(det)>1e-12
    s = np.divide(cross2(p,v),det,where=good,out=np.zeros_like(det))
    t = np.divide(cross2(u,p),det,where=good,out=np.zeros_like(det))
    inside = good & (s>=-1e-7) & (t>=-1e-7) & (s+t<=1+1e-7)
    levels = (a[:,1]+s*(b[:,1]-a[:,1])+t*(c[:,1]-a[:,1]))[inside]
    return None if not levels.size else float(levels[np.argmin(abs(levels-h))]-h)


def arm_contacts(cargo, radius, cfg):
    axis = radius * cfg["clamp_radius"]
    pivot = cfg["sink"] + cfg["clamp_height"]
    length = 1.06 * cfg["clamp_closed_scale"]
    pitch = cfg["clamp_closed_pitch"]
    c,s = math.cos(pitch),math.sin(pitch)
    height = pivot + length*s + .1*c
    reach = axis - length*c + .1*s
    contacts, sector_margins = [], []
    arm_reach = math.hypot(1.06*max(cfg["clamp_open_scale"],cfg["clamp_closed_scale"]),.10)
    for i in range(cfg["clamp_count"]):
        angle = cfg["clamp_angle"]+i*math.tau/cfg["clamp_count"]
        u,v = math.cos(angle),math.sin(angle)
        gaps = [vertical_hit(cargo,[reach*u+offset*v,reach*v-offset*u],height)
                for offset in (-.18,0.,.18)]
        contacts.append(gaps)
        # Pitch changes, yaw does not. Project into the radial half-plane of
        # each pivot and keep every triangle touching the full 0.36-wide band.
        # Include those straddling the band even when no vertex lies inside.
        tangent = cargo[:,:,0]*v-cargo[:,:,2]*u
        radial = cargo[:,:,0]*u+cargo[:,:,2]*v
        band = (tangent.min(axis=1)<=.18) & (tangent.max(axis=1)>=-.18)
        sector = cargo[band & (radial.max(axis=1)>=0)]
        # Bound the swept arc under the seated shoe, excluding the exact
        # contact plane to account for glTF float32 position quantization.
        lower = radius_in_slab(sector,pivot-arm_reach,height-1e-6)
        sector_margins.append(axis-arm_reach-lower)
    return dict(contact_y=height, contact_radius=reach, vertical_errors=contacts,
                radial_margin_below_pad=min(sector_margins,default=0.), sector_margins=sector_margins)


def box_hits(tri, centre, half):
    """Triangle vs box separating-axis test. Keep exact face contact legal."""
    half = np.array(half)-1.e-6
    p = tri-centre
    broad = (p.min(axis=1)<half) & (p.max(axis=1)>-half)
    p = p[broad.all(axis=1)]
    if not len(p):
        return 0
    edges = np.roll(p, -1, axis=1)-p
    normals = np.cross(edges[:,0],edges[:,1])
    cross_axes = np.cross(edges[:,:,None,:],np.eye(3)).reshape(-1,9,3)
    axes = np.concatenate([normals[:,None],cross_axes],axis=1)
    span = np.sum(abs(axes)*half,axis=2)
    projected = p @ axes.transpose(0,2,1)
    separated = (projected.min(axis=1)>span) | (projected.max(axis=1)<-span)
    return int((~separated.any(axis=1)).sum())


def arm_sweep(cargo, gap, cfg):
    """Inspect the full pair of moving boxes per arm during the nominal wait."""
    wait = cfg["wait"]
    elapsed = np.arange(0.,wait+cfg["CLAMP_RELEASE_TIME"]+1./60.,1./60.)
    seal = np.minimum(elapsed,wait)/cfg["CLAMP_ENGAGE_TIME"]
    release = np.maximum(elapsed-wait,0.)/cfg["CLAMP_RELEASE_TIME"]
    amount = np.clip(np.minimum(seal,1.)-release,0.,1.)
    eased = amount**2*(3-2*amount)
    angles = cfg["clamp_open_pitch"] + (cfg["clamp_closed_pitch"]-cfg["clamp_open_pitch"])*eased
    scales = cfg["clamp_open_scale"] + (cfg["clamp_closed_scale"]-cfg["clamp_open_scale"])*eased
    counts = []
    axis_r = cfg["clamp_radius"]*gap["radius"]
    for k in range(cfg["clamp_count"]):
        a = cfg["clamp_angle"]+k*math.tau/cfg["clamp_count"]
        u,v = math.cos(a), math.sin(a)
        # Godot YXZ order. Remove the arm's yaw then undo its current pitch.
        local = cargo @ np.array([[v,0.,u],[0.,1.,0.],[-u,0.,v]])
        local -= [0.,cfg["sink"]+cfg["clamp_height"],axis_r]
        extent = math.hypot(1.06*scales.max(),.10)
        half = np.array([.18,extent,extent])
        local = local[((local.min(axis=1)<half) & (local.max(axis=1)>-half)).all(axis=1)]
        hits = 0
        for p, scale in zip(angles, scales):
            c,s = math.cos(p),math.sin(p)
            tri = local @ np.array([[1.,0.,0.],[0.,c,-s],[0.,s,c]])
            tri[:,:,2] /= scale
            hits += box_hits(tri,[0.,0.,-.40],[.14,.09,.42])
            hits += box_hits(tri,[0.,0.,-.92],[.18,.10,.14])
        counts.append(hits)
    # The pivot side is the outermost corner at every pitch. Its full circle
    # bounds all arm positions against the silhouette of the static GLB.
    outer = math.hypot(axis_r+math.hypot(.02*scales.max(),.09),.14)
    if not cfg["clamp_count"]:
        outer = 0.
    return dict(poses_per_arm=len(angles), seated_poses=int((amount==1.).sum()),
                triangle_intersections=counts, shell_margin=gap["shell_radius"]-outer)


def crossing(cargo, gap, config):
    # Horizontal shake in EnvironmentNative::rkt_step_launch is bounded by
    # .045+.025 on each axis at every instant. Use a conservative continuous
    # cylinder in addition to measuring the nominal 60 Hz animation.
    r, sink = gap["radius"], config["sink"]
    radial = np.linalg.norm(cargo[:,:,XZ],axis=-1)
    reach = float(radial.max())
    shake_max = .07 * config["shake_scale"]
    worst = reach+math.hypot(shake_max,shake_max)
    pitch = config["clamp_open_pitch"]
    folded = (r * config["clamp_radius"] - 1.06 * config["clamp_open_scale"] * math.cos(pitch)
              - .1*abs(math.sin(pitch)))
    # Shaft wall rings use 36 segments, elevator rings 24. The three struts
    # have square cross sections and hold position around the whole body.
    rail = min(math.hypot(abs(.91*math.cos(a))-.055,abs(.91*math.sin(a))-.055)
               for a in (.25+i*math.tau/3 for i in range(3)))
    clearances = dict(shaft_rings=r*.935*math.cos(math.pi/36)-worst,
                      elevator_rings=r*.86*math.cos(math.pi/24)-worst,
                      elevator_posts=r*rail-worst,
                      retracted_arms=folded-worst if config["clamp_count"] else 0.,
                      open_doors=gap["open_leaf_radius"]-worst,
                      fixed_silo=gap["shell_radius"]-worst)
    # Until the doors have opened the body is below the deck. In_shaft()
    # postpones closing until the base is CLEAR_OF_SHAFT above ground.
    top = float(cargo[:,:,1].max())-sink
    clearances["opening_vertical"] = gap["low_y"]-top+config["RISE_DEPTH_3D"]
    clearances["closing_vertical"] = config["CLEAR_OF_SHAFT"]+float(cargo[:,:,1].min())-gap["high_y"]
    # A crossing witness at the widest point, at the actual hatch midplane.
    x,y,z = cargo.reshape(-1,3)[radial.argmax()]
    climb = sink-y+(gap["low_y"]+gap["high_y"])/2
    sample = None
    if climb >= 0:
        t = config["LIFT_AFTER"]+(climb/config["CLIMB_SCALE"])**(1/config["CLIMB_POWER"])
        shake = shake_max*max(0.,1-climb/45.)
        u = (math.sin(t*53)*.7+math.cos(t*19)*.3)*shake
        v = (math.cos(t*47)*.7+math.sin(t*23)*.3)*shake
        sample = dict(point=[x,y,z],time_after_order=t,radius_with_shake=math.hypot(x+u,z+v))
    return dict(max_radius=reach, approach_above_ground=top, radius_margin_nominal=r-reach,
                raised_above_hatch=top-gap["high_y"], fully_seated_seconds=config["wait"]-config["CLAMP_ENGAGE_TIME"],
                worst_radius=worst, margins=clearances, widest_point_crossing=sample)


def sequence(cargo, gap, config):
    """Nominal in-order states. Check shutter overlap at every 60 Hz pose."""
    c = config
    lift, sink = c["LIFT_AFTER"], c["sink"]
    close = lift+((sink+c["CLEAR_OF_SHAFT"])/c["CLIMB_SCALE"])**(1/c["CLIMB_POWER"])
    # Same nominal sequence as the staged art_launch.gd fixture, starting
    # when the shutters begin to travel and ending once they finish closing.
    close = max(close, c["close_request"])
    wait = c["stage_door"] + c["stage_rise"] + c["wait"]
    durations = [c[k+"_time"] for k in DOORS]
    time = np.arange(0.,wait+close+max(durations)+1./60.,1./60.)
    t = time-wait
    k = np.clip((time-c["stage_door"])/c["RISE_TIME"],0.,1.)
    y = -sink-c["RISE_DEPTH_3D"]*(1.-k*k*(3.-2.*k))+c["CLIMB_SCALE"]*np.maximum(t-lift,0.)**c["CLIMB_POWER"]
    opening = np.minimum.reduce([np.clip(np.minimum(time,d+close-t)/d,0.,1.) for d in durations])
    opening = opening**2 * (3. - 2. * opening)  # Blast-door smoothstep in anim_vertex.
    tight = (y+cargo[:,:,1].max()>=gap["low_y"]) & (y+cargo[:,:,1].min()<=gap["high_y"])
    return dict(hz=60, poses=len(time), order_time=c["stage_open"]+wait,
                rise_start=c["stage_open"]+c["stage_door"], door_duration=max(durations),
                rise_duration=c["RISE_TIME"], simultaneous_poses=int(tight.sum()),
                shutter_open_fraction_min=float(opening[tight].min(initial=1.)),
                clamp_release_lead_seconds=c["IGNITE_AFTER"]-c["CLAMP_RELEASE_TIME"],
                earliest_close_seconds_after_order=close,
                below_pit_peak_poses=int((y+cargo[:,:,1].min() < -c["depth"]+.70*c["depth"]/26).sum()))


def door_channel(shell, gap):
    # The door shader discards fragments beyond radius+0.06. Test all
    # stationary triangles whose Y range overlaps the moving leaf sweep.
    low, high = gap["low_y"], gap["high_y"]
    clip = gap["radius"]+.06
    p = shell[:,:,XZ] - gap["centre_xz"]
    band = (shell[:,:,1].max(axis=1)>=low) & (shell[:,:,1].min(axis=1)<=high)
    lip = (shell[:,:,1].min(axis=1)>high) & (np.linalg.norm(p,axis=2).min(axis=1)<clip+.1)
    return dict(leaf_to_sill=radial_min(p[band])-clip,
                leaf_to_lip=shell[lip,:,1].min()-high, leaf_to_ground=low)


def mechanisms(parts, pivots, config):
    """Bound the full blade sweep and full independent travel of the service head."""
    fan, lift, shell = (parts[k] for k in ("anim_fan_silo","anim_lift_silo","body"))
    fp,lp = (pivots[k] for k in ("anim_fan_silo","anim_lift_silo"))
    radius = float(np.linalg.norm((fan-fp)[:,:,1:],axis=2).max())
    nearby = shell[(shell[:,:,0].max(axis=1)>=fan[:,:,0].min()) &
                   (shell[:,:,0].min(axis=1)<=fan[:,:,0].max())]
    # Exclude the fixed axle captured inside the rotating hub.
    radial = np.linalg.norm((nearby-fp)[:,:,1:],axis=2)
    axle = nearby[radial.max(axis=1)<.15]
    if not len(axle):
        raise ValueError("Missing fan spindle")
    intake_radius = radial_min((nearby[radial.max(axis=1)>=.15]-fp)[:,:,1:])
    captured = min(fan[:,:,0].max(),axle[:,:,0].max())-max(fan[:,:,0].min(),axle[:,:,0].min())

    # Identify the sliding stem by its lowest ring and the wider moving
    # shoulder immediately above. The stem retracts into the opaque plinth.
    moving = lift.reshape(-1,3)
    bottom = moving[:,1].min()
    r = np.linalg.norm((moving-lp)[:,XZ],axis=1)
    stem = r[moving[:,1] < bottom+1.e-5].max()
    shoulder = moving[r>stem+.03,1].min()
    # Include longitudinal guide-strip corners, not just the circular core.
    stem = r[moving[:,1]<shoulder].max()
    radial = np.linalg.norm((shell-lp)[:,:,XZ],axis=2)
    sleeve = shell[(shell[:,:,1].max(axis=1)>.65) & (radial.max(axis=1)<.65)]
    inner = radial_min((sleeve-lp)[:,:,XZ])
    guide = sleeve[(np.linalg.norm((sleeve-lp)[:,:,XZ],axis=2).min(axis=1) <= inner+.015)]
    travel = config["service_travel"]
    head = shell[(shell[:,:,1].max(axis=1)>=shoulder) &
                 (shell[:,:,1].min(axis=1)<=moving[:,1].max()+travel)]
    return dict(fan_tip_radius=radius, fan_radial_margin=intake_radius-radius,
                spindle_axial_overlap=captured, stem_radial_margin=inner-stem,
                guide_overlap_at_top=guide[:,:,1].max()-bottom-travel,
                head_to_lip_at_rest=shoulder-sleeve[:,:,1].max(),
                head_to_structures=radial_min((head-lp)[:,:,XZ])-r.max())


def inspect(path, candidate):
    parts, pivots, silo_stats = mesh(path/"rocket-silo.glb")
    vehicle, _, cargo_stats = mesh(path/"rocket-silo-rocket.glb")
    cargo = np.concatenate(list(vehicle.values()))
    cfg = contract(path)
    gap = aperture(parts,pivots,cfg)
    arms = arm_contacts(cargo,gap["radius"],cfg)
    arms.update(arm_sweep(cargo,gap,cfg))
    sweep = crossing(cargo,gap,cfg)
    cycle = sequence(cargo,gap,cfg)
    limits = []
    for name,stats in (("silo",silo_stats),("cargo",cargo_stats)):
        for key in ("bad_uv","winding","degenerate","bad_normals"):
            if stats[key]:
                limits.append(f"{name} {key}")
        size = 4.5 if name=="silo" else 2.3
        if any(abs(stats[key][i])>size+.0001 for key in ("min_xyz","max_xyz") for i in XZ):
            limits.append(f"{name} horizontal bounds")
        if stats["triangles"]>10000:
            limits.append(f"{name} triangle budget")
    if abs(cargo_stats["min_xyz"][1])>.0001:
        limits.append("base origin")
    cargo_stats["nose_at_ready"] = cargo_stats["max_xyz"][1]-cfg["sink"]
    if candidate and abs(cargo_stats["nose_at_ready"]-6.78)>.001:
        limits.append("ready rocket height over deck")
    if any(error is None or abs(error)>.001 for group in arms["vertical_errors"] for error in group):
        limits.append("clamp contacts")
    if arms["radial_margin_below_pad"] < 0 or arms["shell_margin"] < 0:
        limits.append("clamp radial bounds")
    if any(arms["triangle_intersections"]) or arms["seated_poses"] == 0:
        limits.append("clamp sweep")
    if cycle["shutter_open_fraction_min"]<.9999 or cycle["clamp_release_lead_seconds"]<0:
        limits.append("phase overlap")
    for name,margin in sweep["margins"].items():
        if margin<0:
            limits.append("clearance bound "+name)
    result = dict(config=cfg, silo=silo_stats, cargo=cargo_stats, aperture=gap, arms=arms,
                  sweep=sweep, timing=cycle, limits_exceeded=limits)
    if candidate:
        result["mechanisms"] = mechanisms(parts,pivots,cfg)
        result["mechanisms"].update(door_channel(parts["body"],gap))
        for key,value in result["mechanisms"].items():
            if value<=0:
                limits.append(key)
    result["status"] = ("FAIL" if limits else "PASS") if candidate else "BASELINE"
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pack",type=Path,default=ROOT / "model-packs/foundry-orbital")
    parser.add_argument("--report",type=Path)
    parser.add_argument("--baseline-only",action="store_true")
    args = parser.parse_args()
    summary = dict(before=inspect(BASELINE,False))
    if not args.baseline_only:
        summary["after"] = inspect(args.pack,True)
    summary["scope"] = [
        "Enhanced renderer, normal automatic sequence with a 1.75 s wait. No live or ridden launch.",
        "Analytical radial bounds cover the complete sweep, including maximum lateral shake.",
        "A negative clearance bound requires inspection and does not itself prove an intersection.",
        "The native cone peaks 0.70 tile above the stock floor, scaling with shaft depth. The floor and concealed "
        "mechanism interiors are excluded from the through-shaft clearance result.",
        "Moving-arm geometry follows EnvironmentNative and rocket_vfx.gd at the tested revision.",
        "Each arm uses a 0.36-tile tangential band over its full pitch arc. In addition, both boxes "
        "are tested against the vehicle triangles every 1/60 second during engagement, hold and release."
    ]
    if args.report:
        args.report.parent.mkdir(parents=True,exist_ok=True)
        args.report.write_text(json.dumps(summary,indent=2,allow_nan=False)+"\n",encoding="utf8")
    for k in ("before","after"):
        if k in summary:
            data = summary[k]
            print(k, data["status"], "tris", data["silo"]["triangles"], data["cargo"]["triangles"],
                  "poses",data["timing"]["poses"],"radial margin",round(data["sweep"]["radius_margin_nominal"],6))
    if summary.get("after",{}).get("limits_exceeded"):
        raise SystemExit(", ".join(summary["after"]["limits_exceeded"]))


if __name__ == "__main__":
    main()
