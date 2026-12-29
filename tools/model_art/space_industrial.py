"""Batch 009 — Space Age Industrial generators for the Foundry pack.

Builds 5 Factorio 2.1 HR-matched machines (6 GLBs) in Z-up tile space (+X east, +Y north, +Z up):
  - crusher / crusher-east (2x3 & 3x2, counter-rotating spiked drums + meshed east flywheel gear)
  - recycler               (2x4, moss-olive & rust shredder, cutters, feed rollers and discharge chute)
  - big-mining-drill       (5x5, brick-red gantry & carriage, spinning drill head, 12:24 gear & 4 ports)
  - cryogenic-plant        (5x5, refrigeration vessel, hoses and six ports)
  - biochamber             (3x3, bioluminescent culture tank, algae vat, rotor fan, hoses & 4 ports)

Run standalone:
  python tools/model_art/space_industrial.py
"""
from math import cos, pi, radians, sin, tau
from pathlib import Path

import finish
from big_mining_drill import build_big_mining_drill
from biochamber import build_biochamber
from cryogenic_plant import build_cryogenic_plant
from forge import Model, O, X, Y, Z, add, cross, dot, mul, sub, unit
from mechanisms import check_gear_mesh, curved_pipe, gear_wheel
from power_grid import _bellows_hose, _quad_curve
from recycler import build_recycler

ROOT = Path(__file__).resolve().parents[2]
PACK_OUT = ROOT / "model-packs" / "foundry"


# ---------------------------------------------------------------------------
# Local compact helpers
# ---------------------------------------------------------------------------

def _crusher_roll(part, center, axis, offset, spacing):
    """Six dark cutter plates. The opposite roll cuts in the axial gaps."""
    u = unit(cross(Z,axis))
    v = cross(axis,u)
    pitch, width = .20,.091
    shaft, tip = .178,.344
    assert tip+shaft < spacing and width < pitch/2
    assert center[2]-tip > .19
    part.cyl("black",add(center,mul(axis,-.667)),add(center,mul(axis,.667)),shaft,14)
    for i in range(6):
        c = add(center,mul(axis,(i-2.5)*pitch+offset*pitch/4))
        start = add(c,mul(axis,-width/2))
        # Ground tips and relieved trailing faces. Each plate leads the
        # previous one by a sixth of a tooth, like the helical sprite rows.
        profile = []
        for k in range(6):
            a = tau*k/6 + offset*(i*.171+.08)
            for angle,r in ((a-.46,.222),(a-.18,.235),(a-.084,tip),(a+.207,tip),(a+.28,.233)):
                profile.append(add(start,add(mul(u,r*cos(angle)),mul(v,r*sin(angle)))))
        part.prism("black",profile,mul(axis,width))
        for k in range(6):
            a,b = profile[5*k+2:5*k+4]
            outward = mul(unit(add(sub(a,start),sub(b,start))),.0015)
            a,b = add(a,outward),add(b,outward)
            part.face("rustic_steel",[a,b,add(b,mul(axis,width)),add(a,mul(axis,width))])


def _crusher_drive(b, part, center, axis):
    # The drive passes through the side plate to a supported coaxial gear.
    part.cyl("gunmetal",add(center,mul(axis,-.311)),add(center,mul(axis,.078)),.077,10)
    part.cyl("rustic_steel",add(center,mul(axis,.072)),add(center,mul(axis,.101)),.052,6)
    b.cyl("charcoal",add(center,mul(axis,-.159)),add(center,mul(axis,-.061)),.155,10)


def _hopper(b, east):
    # Taper the end walls into the throat, with replaceable folded wear
    # plates, retaining straps and small fasteners on the four corners.
    def pt(x,y,z):
        return (-.42-y,.02+x,z) if east else (x,y,z)
    for side in (-1,1):
        b.beam("rustic_steel",pt(.612*side,-.732,.804),pt(.612*side,.732,.804),.036,.096)
        edge = .762 if east else .832
        b.beam("iron",pt(-.597,edge*side,.744),pt(.597,edge*side,.744),.148,.094)
        b.prism("charcoal",[pt(x,y*side,z) for x,y,z in
                ((-.59,edge,.765),(-.59,.635,.44),(-.59,edge,.309))],
                (0,1.18,0) if east else (1.18,0,0))
        for end in (-1,1):
            b.beam("rustic_enamel",pt(side*.652,end*.534,.835),
                   pt(side*.468,end*edge,.823),.096,.118)
            _rivet_row(b,pt(side*.662,end*.561,.895),pt(side*.487,end*edge,.886),
                       3,Z,"gunmetal",.024)
    for i in range(5):
        b.beam("rustic_steel",pt(-.572,-.64+.296*i,.217),pt(.572,-.64+.296*i,.217),.056,.047)


def _rivet_row(part, start, end, count, normal, mat="rustic_steel", r=0.018):
    """Row of raised rivet heads standing slightly proud along `normal`."""
    n = unit(normal)
    for i in range(count):
        t = i / max(1, count - 1)
        p = tuple(a + (b - a) * t for a, b in zip(start, end))
        part.cyl(mat, p, add(p, mul(n, 0.022)), r, 5)


def _louver_panel(part, center, normal, width, height, slats=4, mat="black"):
    """Recessed dark vent louver frame with horizontal steel slats."""
    nx, ny, nz = normal
    if abs(ny) > abs(nx):
        part.box("iron", center, (width + 0.06, 0.05, height + 0.06), bevel=0.01)
        part.box(mat, add(center, (0, ny * 0.018, 0)), (width, 0.03, height))
        for i in range(slats):
            z = center[2] - height * 0.36 + i * (height * 0.72 / max(1, slats - 1))
            part.box("rustic_steel", (center[0], center[1] + ny * 0.03, z), (width * 0.90, 0.025, 0.024))
    else:
        part.box("iron", center, (0.05, width + 0.06, height + 0.06), bevel=0.01)
        part.box(mat, add(center, (nx * 0.018, 0, 0)), (0.03, width, height))
        for i in range(slats):
            z = center[2] - height * 0.36 + i * (height * 0.72 / max(1, slats - 1))
            part.box("rustic_steel", (center[0] + nx * 0.03, center[1], z), (0.025, width * 0.90, 0.024))


# ---------------------------------------------------------------------------
# 1. Crusher (2x3 N/S) & Crusher-East (3x2 E/W)
# ---------------------------------------------------------------------------

# 48 frames at half speed advance a drum by one third of a turn.
# Three drum turns close the 12:18 drive after two flywheel turns.
_CRUSHER_SECONDS = 3 * 3 * 48 / (0.5 * 60)


def build_crusher():
    """Factorio 2.1 HR crusher (2x3, N/S): dirty-cream armored hopper, counter-rotating drums & east gear train."""
    m = Model("crusher", seconds=_CRUSHER_SECONDS)
    b = m.body

    # Chamfered lower base chassis + soot floor inside crushing trough.
    base_pts = [
        (-0.88, -1.10, 0.0), (-0.56, -1.38, 0.0), (0.56, -1.38, 0.0), (0.86, -1.12, 0.0),
        (0.86, 1.18, 0.0), (-0.88, 1.18, 0.0),
    ]
    b.prism("tarnish", base_pts, (0, 0, 0.16))
    b.box("black", (0.0, -0.10, 0.16), (1.30, 1.80, 0.06))

    # Armored cream hopper rim walls (open crushing bay in center).
    for c, s in (
        ((-0.76, -0.10, 0.48), (0.22, 2.02, 0.66)),   # West wall
        ((0.72, -0.10, 0.48), (0.20, 2.02, 0.66)),    # East wall
        ((-0.02, 0.92, 0.50), (1.64, 0.24, 0.70)),    # North wall
        ((-0.02, -1.12, 0.46), (1.56, 0.24, 0.62)),   # South wall
    ):
        b.box("rustic_enamel", c, s, bevel=0.02)
    b.box("rustic_enamel", (-0.86, -0.26, 0.48), (0.08, 0.56, 0.44))
    _rivet_row(b, (-0.76, -0.90, 0.82), (-0.76, 0.70, 0.82), 5, Z, "rustic_steel", 0.016)
    _rivet_row(b, (0.72, -0.90, 0.82), (0.72, 0.70, 0.82), 5, Z, "rustic_steel", 0.016)

    # Counter-rotating spiked crusher drums (12T meshed pinions at x=0.913, center dist = 0.540).
    mod = 0.045
    n_drum, n_fly = 12, 18
    c_drum = 0.5 * mod * (n_drum + n_drum)  # 0.540
    c_fly = 0.5 * mod * (n_drum + n_fly)    # 0.675
    y_n, y_s, z_d = 0.27, -0.27, .561
    check_gear_mesh(n_drum, n_drum, mod, c_drum, 3, -3, phase2=pi / n_drum)
    fly_ang = radians(26.0)
    fly_c = (.913, y_n + c_fly * cos(fly_ang), z_d + c_fly * sin(fly_ang))
    # Resolve the flywheel's clocking on the inclined line of centres.
    fly_phase = (pi + (n_drum+n_fly)*fly_ang) / n_fly
    check_gear_mesh(n_drum, n_fly, mod, c_fly, 3, -2,
                    phase1=-fly_ang, phase2=fly_phase-fly_ang)
    _hopper(b,False)

    # DrumN (+3 turns, top rolls South into nip) & DrumS (-3 turns, top rolls North into nip).
    dn = m.part("DrumN", pivot=(0.0, y_n, z_d), axis=X, motion=lambda t: (O, 3 * tau * t))
    _crusher_roll(dn,(0.,y_n,z_d),X,1,c_drum)
    gear_wheel(dn, (.913, y_n, z_d), X, n_drum, mod, 0.08, 0.10, spokes=0,
               rim_mat="rustic_steel", face_mat="gunmetal", hub_mat="charcoal")

    ds = m.part("DrumS", pivot=(0.0, y_s, z_d), axis=X, motion=lambda t: (O, -3 * tau * t))
    _crusher_roll(ds,(0.,y_s,z_d),X,-1,c_drum)
    gear_wheel(ds, (.913, y_s, z_d), X, n_drum, mod, 0.08, 0.10, spokes=0,
               rim_mat="brown", face_mat="tarnish", hub_mat="charcoal", phase=pi / n_drum)

    # Large exposed East flywheel gear meshing with DrumN (18T at -2 turns).
    dg = m.part("DriveGear", pivot=fly_c, axis=X, motion=lambda t: (O, -2 * tau * t))
    gear_wheel(dg, fly_c, X, n_fly, mod, 0.10, 0.26, spokes=4,
               rim_mat="brown", face_mat="tarnish", hub_mat="iron", phase=fly_phase)
    # Flywheel shroud arch on east edge.
    for roll,center in ((dn,(.913,y_n,z_d)),(ds,(.913,y_s,z_d)),(dg,fly_c)):
        _crusher_drive(b,roll,center,X)
    b.box("rustic_enamel", (.913,.89,1.373), (.154,.777,.097),bevel=.027)
    for y in (.525,1.243):
        b.beam("iron",(.789,y,.805),(.817,y,1.363),.086,.066)
    _rivet_row(b,(.913,.592,1.422),(.913,1.191,1.422),4,Z,r=.025)

    # North end machinery: corrugated brown exhaust arch (NW), vent grille (center), motor block (NE).
    _bellows_hose(b, "hose_brown", _quad_curve((-0.46, 0.92, 0.84), (-0.42, 1.28, 1.46), (-0.16, 1.12, 0.92), 9),
                  0.135, segs=7, amp=0.14)
    b.cyl("rustic_steel", (-0.46, 0.92, 0.78), (-0.46, 0.92, 0.90), 0.18, 8)
    b.box("tarnish", (0.04, 1.12, 0.86), (0.50, 0.34, 0.42))
    _louver_panel(b, (0.04, 1.295, 0.96), Y, 0.36, 0.20, slats=4, mat="vent")
    b.box("rustic_enamel", (0.52, 1.14, 0.96), (0.54, 0.42, 0.50))
    b.cyl("iron", (0.30, 1.18, 1.24), (0.76, 1.18, 1.24), 0.16, 8)

    # West conduit pipes & South gearbox/intake bay.
    curved_pipe(b, "rustic_copper", [
        (-0.56, 1.18, 0.92), (-0.90, 1.08, 0.84), (-0.92, 0.10, 0.66), (-0.84, -0.96, 0.40), (-0.52, -1.24, 0.26)
    ], 0.055, n=6, bend_r=0.10, flanges=False)
    curved_pipe(b, "rustic_green", [(-0.88, -0.60, 0.36), (-0.56, -1.26, 0.34), (0.18, -1.30, 0.34)], 0.018, n=5, flanges=False)
    curved_pipe(b, "rustic_red", [(-0.22, 1.06, 0.86), (0.18, 1.06, 0.86)], 0.018, n=5, flanges=False)

    b.box("rustic_enamel", (-0.18, -1.25, 0.48), (0.48, 0.26, 0.58))
    _louver_panel(b, (-0.18, -1.40, 0.46), (0, -1, 0), 0.34, 0.32, slats=4, mat="vent")
    b.box("rustic_enamel", (0.36, -1.24, 0.52), (0.42, 0.30, 0.64))
    b.box("charcoal", (0.36, -1.40, 0.54), (0.18, 0.04, 0.16))
    b.box("rustic_steel",(.36,-1.233,.854),(.323,.279,.052),bevel=.015)
    b.box("charcoal",(.36,-1.231,.883),(.177,.163,.019))
    for x in (-.61,.64):
        b.beam("rustic_enamel",(x,-1.305,.536),(x*1.3,-1.062,.601),.17,.26)
    for i in range(6):
        b.box("black",(-.327+i*.062,-1.246,.775),(.029,.148,.027))
    for x in (.332,.727):
        b.cyl("rustic_steel",(x,1.18,1.24),(x+.042,1.18,1.24),.183,10)
    b.box("black",(.496,.938,1.057),(.384,.035,.176))
    b.pipe("rustic_green",[(-.344,1.069,1.024),(.192,1.112,1.107),(.291,1.08,.98)],.023,6)
    return m


def build_crusher_east():
    """Factorio 2.1 HR crusher-east (3x2, E/W): west hopper with N-S drums, east motor bay & south gears."""
    m = Model("crusher-east", seconds=_CRUSHER_SECONDS)
    b = m.body

    base_pts = [
        (-1.42, -0.78, 0.0), (-1.16, -1.04, 0.0), (1.36, -1.04, 0.0), (1.46, -0.72, 0.0),
        (1.46, 0.96, 0.0), (-1.42, 0.96, 0.0),
    ]
    b.prism("tarnish", base_pts, (0, 0, 0.14))
    b.box("black", (-0.42, 0.02, 0.14), (1.44, 1.38, 0.06))

    # Hopper walls around the west two-thirds.
    for c, s in (
        ((-1.32, -0.08, 0.44), (0.20, 1.46, 0.62)),  # West wall
        ((-0.29, 0.79, 0.38), (1.70, 0.20, 0.50)),   # North rail
        ((-0.42, -0.76, 0.42), (1.84, 0.22, 0.58)),  # South rail
        ((0.46, 0.02, 0.46), (0.22, 1.66, 0.66)),    # Divider wall
    ):
        b.box("rustic_enamel", c, s, bevel=0.03)
    # Clipped shoulder beside the copper bypass, with a bolted keeper
    # across the middle of the rear rail.
    b.beam("rustic_enamel",(-1.33,.509,.421),(-1.041,.795,.384),.196,.539)
    b.box("rustic_enamel",(-.029,.782,.71),(.41,.237,.188),bevel=.046)
    _rivet_row(b,(-.146,.784,.805),(.086,.784,.805),2,Z,r=.027)
    b.box("rustic_enamel", (-1.293, -0.64, 0.42), (0.265, 0.36, 0.54), bevel=0.02)

    # Two N-S counter-rotating spiked drums + South exposed meshed gears (x=-0.70 & x=-0.14, dist=0.56).
    mod = 0.56 / 12.0
    n_drum = 12
    c_drum = 0.5 * mod * (n_drum + n_drum)  # 0.560
    x_w, x_e, z_d = -0.70, -0.14, .551
    _hopper(b,True)
    check_gear_mesh(n_drum, n_drum, mod, c_drum, 3, -3, phase2=pi / n_drum)

    dw = m.part("DrumW", pivot=(x_w, 0.02, z_d), axis=Y, motion=lambda t: (O, 3 * tau * t))
    _crusher_roll(dw,(x_w,.02,z_d),Y,1,c_drum)
    gear_wheel(dw, (x_w, -.967, z_d), Y, n_drum, mod, 0.07, 0.09, spokes=4,
               rim_mat="brown", face_mat="tarnish", hub_mat="charcoal")

    de = m.part("DrumE", pivot=(x_e, 0.02, z_d), axis=Y, motion=lambda t: (O, -3 * tau * t))
    _crusher_roll(de,(x_e,.02,z_d),Y,-1,c_drum)
    gear_wheel(de, (x_e, -.967, z_d), Y, n_drum, mod, 0.07, 0.09, spokes=4,
               rim_mat="rustic_steel", face_mat="gunmetal", hub_mat="charcoal", phase=pi / n_drum)

    # Third meshed brown gear on south gearbox apron (12T:12T meshing with DrumE).
    eg_c = (x_e + c_drum, -.967, z_d)
    check_gear_mesh(n_drum, n_drum, mod, c_drum, -3, 3, phase1=pi / n_drum, phase2=0.0)
    dg = m.part("DriveGear", pivot=eg_c, axis=Y, motion=lambda t: (O, 3 * tau * t))
    gear_wheel(dg, eg_c, Y, n_drum, mod, 0.07, 0.10, spokes=4,
               rim_mat="brown", face_mat="tarnish", hub_mat="iron")
    for roll,center in ((dw,(x_w,-.967,z_d)),(de,(x_e,-.967,z_d)),(dg,eg_c)):
        _crusher_drive(b,roll,center,(0,-1,0))
    for x in (-.974,.666):
        b.beam("rustic_steel",(x,-.894,.21),(x,-.894,.826),.091,.064)
    b.box("rustic_enamel",(-.152,-.918,.914),(.434,.251,.077),bevel=.024)
    _rivet_row(b,(-.312,-.96,.953),(.008,-.96,.953),3,Z,r=.024)

    # East machinery housing, angled drive belt/chain over NE shoulder & SE corrugated exhaust hose.
    b.box("rustic_enamel", (0.98, 0.10, 0.54), (0.86, 1.62, 0.88), bevel=0.04)
    b.box("rustic_enamel", (1.06, 0.50, 1.04), (0.62, 0.78, 0.36), bevel=0.03)
    b.box("rustic_enamel",(.893,-.753,.567),(.474,.356,.583),bevel=.079)
    _louver_panel(b,(.893,-.927,.573),(0,-1,0),.266,.234,slats=4,mat="vent")

    # NE angled drive chain/belt loop.
    b.beam("brown", (0.04, 0.90, 0.86), (1.04, 0.90, 1.24), 0.14, 0.12)
    b.beam("brown", (1.04, 0.90, 1.24), (1.42, 0.88, 0.84), 0.14, 0.12)
    b.box("rustic_enamel", (1.04, 0.88, 1.22), (0.24, 0.22, 0.20), bevel=0.02)

    # SE corrugated exhaust hose & South copper manifold pipes.
    # Ribbed elbow passes over the cover from the banded motor to the
    # front filter, leaving the top louvres exposed alongside it.
    b.cyl("iron",(1.303,.448,1.141),(1.303,.171,1.141),.143,12)
    b.cyl("rustic_steel",(1.303,.238,1.141),(1.303,.149,1.141),.171,12)
    b.cyl("iron",(.904,-.668,.84),(.904,-.668,1.042),.154,12)
    b.cyl("rustic_steel",(.904,-.668,.978),(.904,-.668,1.058),.172,12)
    _bellows_hose(b,"hose_brown",
                  _quad_curve((1.303,.186,1.141),(1.444,-.658,1.194),
                              (1.061,-.668,1.182),13)
                  + [(1.003,-.668,1.162),(.948,-.668,1.123),(.915,-.668,1.079),
                     (.904,-.668,1.019)], .112,segs=10,amp=.124)
    curved_pipe(b, "rustic_copper", [
        (-1.12, -0.96, 0.167), (0.20, -0.98, 0.167), (0.98, -0.96, 0.18), (1.36, -0.70, 0.44)
    ], 0.055, n=7, bend_r=0.08, flanges=True)
    # Vent crown, banded motor and the short chain above the drive case.
    b.box("black",(.907,-.206,1.016),(.461,.523,.121),bevel=.034)
    for i in range(5):
        b.box("rustic_steel",(.907,-.411+i*.097,1.083),(.38,.033,.051))
    b.cyl("charcoal",(.747,.52,1.227),(1.368,.52,1.227),.165,12)
    for x in (.81,1.207,1.32):
        b.cyl("rustic_steel",(x,.52,1.227),(x+.055,.52,1.227),.19,12)
    for i in range(10):
        b.box("rustic_steel",(.094+.093*i,.899,.947+.03534*i),(.046,.176,.045),rot=(0,-.363,0))
    b.pipe("rustic_green",[(.706,-.485,.844),(.613,-.394,1.046),(.613,.305,1.051),(.806,.33,1.142)],.026,6)
    b.pipe("rustic_copper",[(-1.412,-.626,.444),(-1.443,-.481,.748),
                           (-1.443,.429,.726),(-1.156,.778,.583)],.041,6)
    b.box("tarnish",(-1.33,-.265,.825),(.202,.428,.151),bevel=.028)
    _rivet_row(b,(-1.33,-.419,.901),(-1.33,-.111,.901),3,Z,r=.023)
    # Angled clamps on the wraparound return pipe and the vent's service line.
    b.pipe("rustic_red",[(1.096,-.808,.56),(1.334,-.806,.56),(1.334,-.667,.624)],.018,6)
    for y in (-.509,.345):
        b.cyl("rustic_steel",(-1.443,y,.737),(-1.443,y+.078,.737),.056,8)
        b.box("iron",(-1.405,y+.039,.693),(.122,.078,.099))
    return m


# ---------------------------------------------------------------------------
# Entrypoint & self-verification
# ---------------------------------------------------------------------------

BUILDERS = (
    ("crusher", build_crusher),
    ("crusher-east", build_crusher_east),
    ("recycler", build_recycler),
    ("big-mining-drill", build_big_mining_drill),
    ("cryogenic-plant", build_cryogenic_plant),
    ("biochamber", build_biochamber),
)


def main():
    from build import verify
    PACK_OUT.mkdir(parents=True, exist_ok=True)
    for name, factory in BUILDERS:
        m = factory()
        stats = verify(m)
        indices = {
            int(finish.GRID * u) + finish.GRID * int(finish.GRID * v)
            for p in m.parts
            for verts, _ in p.groups.values()
            for _, _, (u, v) in verts
        }
        out_path = PACK_OUT / f"{name}.glb"
        m.save(out_path)
        print(f"{name:18s} tris={stats['triangles']:5d}  swatches={len(indices):2d}/16  "
              f"surfaces={stats['surfaces']}  moving={stats['moving']}")


if __name__ == "__main__":
    main()
