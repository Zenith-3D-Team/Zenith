"""Steam turbine for the Foundry pack.

Blender coordinates: Z up, +Y north, -Y south (3x5 tile footprint).
Follows Factorio 2.1 HR steam-turbine-V / steam-turbine-H silhouettes:
- Exact Zenith fluid ports at North (0, +2.5) and South (0, -2.5).
- North massive dark stator drum + wide pale-cream/grey intake cowl ring enclosing a
  32-blade swept rotor fan (`TurbineFan`) with radial blade-tip clearance.
- Midsection pale weathered stator casing flanked by fat corrugated copper cooling
  manifolds on both sides, dark East finned junction cabinet, and a fixed four-arm bearing.
- South 3-stage stepped concentric turbine expansion cones funneling into the exhaust barrel.
"""
from math import cos, sin, tau

from fittings import coupling
from forge import Model, Z
from mechanisms import corrugated_hose, curved_pipe

# Each eight-frame reverse pass advances approximately two blade pitches.
BLADES = 32
DURATION = (8 / 60) * BLADES / 2
FAN_CENTER = (.015, .715, 1.707)
FAN_INNER_WALL_R = .952
FAN_TIP_R = .899
ZERO = (0.0, 0.0, 0.0)


def _stator_and_housings(p, profile):
    # Exact 2 opposed Zenith ports at (0, +2.5) N and (0, -2.5) S.
    coupling(p, (0.0, 2.5), (0, 1), profile, horizontal=False)
    coupling(p, (0.0, -2.5), (0, -1), profile, horizontal=False)

    # Heavy ground frame skids & base cradle across the 3x5 footprint (x in [-1.22..1.22], y in [-2.35..2.35]).
    p.box("iron", (0.0, -0.05, 0.14), (1.81, 3.97, 0.28))
    p.box("charcoal", (0.0, -0.10, 0.34), (1.76, 3.68, 0.24))
    for sy in (-1.75, -0.85, 0.05, 0.95, 1.85):
        p.box("rustic_steel", (0.0, sy, 0.22), (2.00 if abs(sy)>1.5 else 2.30, 0.24, 0.18))

    # NORTH SECTION: tall weathered stator drum + pale cream intake cowl ring + North exhaust elbow.
    fx, fy, _ = FAN_CENTER
    p.cyl("rustic_olive", (fx,fy,.24), (fx,fy,1.48), 1.048, 24)
    for z in (.36,1.27,1.46):
        p.cyl("iron", (fx,fy,z), (fx,fy,z+.092), 1.085, 24)
    p.ring("grey", (fx,fy,1.49), (fx,fy,1.86), 1.105,FAN_INNER_WALL_R,32)
    p.ring("gunmetal", (fx,fy,1.85), (fx,fy,1.92), 1.116,FAN_INNER_WALL_R,32)
    p.cyl("black", (fx,fy,1.52), (fx,fy,1.556), .974, 32)
    # The fixed bridge carries the upper journal above the swept blades.
    p.ring("iron", (fx,fy,1.821), (fx,fy,1.957), .145,.073,16)
    p.cyl("rustic_brass", (fx,fy,1.945), (fx,fy,1.991), .116, 12)
    for k in range(4):
        a = (k+.34)*tau/4
        end = (fx+1.035*cos(a),fy+1.035*sin(a),1.945)
        p.beam("patina", (fx,fy,1.882), end, .046,.048)
        p.cyl("iron", (end[0],end[1],1.86), end, .061, 8)
    for k in range(16):
        a = (k+.5)*tau/16
        x,y = fx+1.044*cos(a),fy+1.044*sin(a)
        p.cyl("iron",(x,y,1.918),(x,y,1.944),.026,6)
    for sign in (-1,1):
        curved_pipe(p,"deck",[(0,2.189,.50),(sign*.63,2.04,.50),(sign*.858,1.87,.66),
                             (sign*.886,1.61,1.08),(sign*.782,1.30,1.16)],
                    .268, n=12,bend_r=.23,flanges=False)
        p.cyl("iron",(sign*.78,1.33,1.15),(sign*.84,1.50,1.115),.303,12)
    p.cyl("iron",(0,2.32,.50),(0,1.52,.50),.35,14)

    # MIDSECTION: pale weathered generator stator body + fat corrugated copper manifolds on West & East.
    p.box("rustic_enamel", (0.0, -0.34, 1.06), (1.95, 1.14, .96))
    p.box("grey", (0.0, -.60, 1.52), (1.70, .58, .18))
    p.box("iron", (0.0, -0.34, 0.52), (1.84, 1.24, 0.22))
    # Ribbed stator frame vertical stiffeners & dark East junction box cabinet.
    for sy in (-0.80, -0.34, 0.12):
        p.box("tarnish", (0.0, sy, 1.06), (1.78, 0.14, 1.08))
    p.box("charcoal", (1.02, -0.44, 0.88), (0.34, 0.66, 0.64))
    for lz in (0.70, 0.88, 1.06):
        p.box("rustic_steel", (1.20, -0.44, lz), (0.04, 0.52, 0.06))

    # Fat twin corrugated copper cooling loops curving out on West and East flanks of midsection.
    for sx in (-1, 1):
        corrugated_hose(p, "rustic_copper", [
            (sx * 0.78, 0.32, 1.48),
            (sx * 1.18, 0.24, 1.38),
            (sx * 1.24, -0.22, 0.96),
            (sx * 0.84, -0.48, 0.96),
        ], 0.12, segs=8, ring_step=0.12, rib_mat="iron")
        corrugated_hose(p, "rustic_copper", [
            (sx * 0.82, -0.10, 1.50),
            (sx * 1.14, -0.32, 1.44),
            (sx * 1.18, -0.68, 1.08),
            (sx * 0.82, -0.82, 1.06),
        ], 0.10, segs=8, ring_step=0.11, rib_mat="rustic_brass")

    # Over-the-shoulder arched steel steam bypass tubes on East & West flanks.
    curved_pipe(p, "rustic_steel", [(1.04, 0.76, 1.12), (1.36, 0.68, 1.56), (1.28, 0.05, 1.88), (0.94, 0.18, 1.92)],
                0.085, n=8, bend_r=0.14, flange_mat="iron")
    curved_pipe(p, "rustic_steel", [(-1.02, 0.66, 1.02), (-1.28, 0.32, 1.48), (-1.18, -0.12, 1.66), (-0.82, -0.08, 1.58)],
                0.075, n=8, bend_r=0.14, flange_mat="iron")

    # SOUTH EXHAUST SECTION: 3 stepped concentric turbine stages tapering smoothly to South port (0,-2.5,0.5).
    steps = (
        (-0.88, -1.24, 1.025, .93, 1.02, .89),
        (-1.24, -1.62, .89, .82, .89, .80),
        (-1.62, -1.96, .83, .69, .80, .56),
    )
    for y0, y1, z_c, r0, r_col, r1 in steps:
        p.cyl("rustic_olive", (0.0, y0, z_c), (0.0, y1, z_c - 0.06), r0, 16, r2=r1)
        p.cyl("iron", (0.0, y0 - 0.02, z_c), (0.0, y0 + 0.06, z_c), r_col, 16, caps=False)
        p.cyl("rustic_steel", (0.0, y0 - 0.18, z_c - 0.03), (0.0, y0 - 0.12, z_c - 0.03), (r0 + r1) * 0.53, 16, caps=False)

    # Split casing bolts and the dark row of guide vanes.
    for k in range(20):
        a = k*tau/20
        c,s = cos(a),sin(a)
        p.cyl("iron", (.942*c,-.906,.962+.942*s),(.942*c,-.977,.962+.942*s),.035,6)
        p.beam("deck", (.81*c,-1.20,.974+.81*s),
               (.96*cos(a+.09),-1.095,.974+.96*sin(a+.09)),.062,.086,up=(0,1,0))
    p.ring("iron",(0,-1.16,1.00),(0,-1.095,1.00),.995,.947,28)
    p.ring("gunmetal",(0,-1.722,.83),(0,-1.66,.83),.784,.71,24)
    # Final horizontal tapered exhaust barrel meeting South coupling cleanly at (0, -2.5, 0.50).
    p.cyl("tarnish", (0.0, -1.90, 0.76), (0.0, -2.26, 0.54), 0.44, 14, r2=0.36)
    p.cyl("iron", (0.0, -2.20, 0.52), (0.0, -2.35, 0.50), 0.36, 14)


def _rotating_elements(m):
    fx, fy, fz = FAN_CENTER
    fan = m.part("TurbineFan", pivot=FAN_CENTER, axis=Z,
                 motion=lambda t: (ZERO, -tau*t))
    fan.cyl("gunmetal", (fx,fy,1.51), (fx,fy,1.91), .064, 12)
    fan.cyl("iron", (fx,fy,1.58), (fx,fy,1.8), .189, 16)
    # Four closed sections carry the twist from the hub to each swept tip.
    for k in range(BLADES):
        a = k*tau/BLADES
        sections = []
        for r, sweep, spread, lift in ((.161,0,.074,.029),(.46,.095,.083,.062),
                                        (.71,.134,.086,.078),(FAN_TIP_R,.105,.086,.085)):
            sections.append([(fx+r*cos(a+sweep+sign*spread),fy+r*sin(a+sweep+sign*spread),
                              fz + sign*lift + dz)
                             for sign,dz in ((-1,-.009),(1,-.009),(1,.009),(-1,.009))])
        for inner,outer in zip(sections,sections[1:]):
            for i in range(4):
                j = (i+1)%4
                mat = "deck" if i==2 else "iron" if i==1 else "black"
                fan.face(mat, [inner[i],inner[j],outer[j],outer[i]])
        fan.face("iron",sections[-1])
        fan.face("black",sections[0][::-1])


def build(profile="zenith"):
    m = Model("steam-turbine", seconds=DURATION, bake_ao=True)
    _stator_and_housings(m.body, profile)
    _rotating_elements(m)
    return m


def validate():
    # Use the inscribed radius of the liner, not its outer vertices.
    tip_gap = FAN_INNER_WALL_R*cos(tau/64) - FAN_TIP_R
    shaft_gap = .073*cos(tau/32) - .064
    upper_gap = 1.882 - .024 - (FAN_CENTER[2]+.094)
    lower_gap = FAN_CENTER[2]-.094 - 1.556
    assert min(tip_gap,shaft_gap,upper_gap,lower_gap) > .006
    return dict(tip_gap=tip_gap, shaft_gap=shaft_gap, upper_gap=upper_gap,
                lower_gap=lower_gap, rpm=60/DURATION)
