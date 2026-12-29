"""Original Foundry assets. Blender axes, analytic direct drives, tile dimensions.

The melter vents through powered roof impellers. The separator's fixed jacket
surrounds a driven basket, seen above the rim and carried by a top steady.
Neither mechanism needs a per-instance update or secondary animation clock.
"""
from math import atan2, cos, hypot, pi, sin, sqrt, tau

from forge import Model


# Both three-blade fans advance clockwise by one blade in four sprite
# frames at 30 fps. Six full turns close the 2.4 second clip.
FANS = ((-.655, .015, 1.342, .313, -6), (.102, .867, 1.231, .234, -6))
# x, y, jacket lip, x and y offsets to the mast.
PODS = ((0., .767, 1.72, -.82, .42), (-.766, -.595, 1.31, -.48, .757),
        (.766, -.595, 1.31, .48, .757))


def _spin(m, name, x, y, z, turns):
    return m.part(name, pivot=(x, y, z),
                  motion=lambda t: ((0, 0, 0), turns * tau * t))


def _blower(m, index, x, y, z, r, turns):
    p = m.body
    # The inlet lip is open and dark below the blades. The hub rides on a
    # pedestal fixed to the fan well. Three blade roots seat inside the boss.
    p.cyl('iron', (x, y, .94), (x, y, z-.128), r+.051, 14)
    p.cyl('black', (x, y, z-.129), (x, y, z-.105), r+.018, 14)
    p.ring('rustic_steel', (x, y, z-.131), (x, y, z+.071), r+.048, r, 14)
    p.cyl('black', (x, y, z-.105), (x, y, z-.034), r*.245, 9)
    p.ring('rustic_brass', (x, y, z+.048), (x, y, z+.079), r+.056, r, 16)
    for i in range(8):
        a = tau*i/8
        u, v = x+(r+.028)*cos(a), y+(r+.028)*sin(a)
        p.cyl('iron', (u,v,z+.078), (u,v,z+.091), .016, 6)
    rotor = _spin(m, f'Impeller{index}', x, y, z, turns)
    rotor.cyl('rustic_steel', (x, y, z-.034), (x, y, z+.041), r*.208, 10)
    rotor.cyl('rustic_brass', (x, y, z+.041), (x, y, z+.063), .034, 6)
    for i in range(3):
        a = tau*i/3
        rotor.box('rustic_chrome', (x+.514*r*cos(a), y+.514*r*sin(a), z),
                  (.81*r, .264*r, .017), rot=(.39, 0, a))


def _hood(p):
    # Chamber is an actual wedge. Every retainer and hairpin references the
    # same sloping plane to prevent detached or buried heater elements.
    profile = [(-1.454, .08), (-.46, .1), (-.46, .94), (-.674, .94), (-1.454, .16)]
    p.prism('teal', [(-.953, y, z) for y, z in profile], (1.906, 0, 0))

    def at(x, along, depth):
        return x, -1.105+(along-depth)/sqrt(2), .509+(along+depth)/sqrt(2)

    def plate(mat, w, h, z, d, chamfer=0):
        p.box(mat, at(0, 0, z), (w, h, d), bevel=chamfer, rot=(pi/4, 0, 0))

    plate('rust_smooth', 1.23, .887, .021, .06, .025)
    plate('enamel', 1.17, .855, .058, .066, .026)
    plate('rustic_steel', .94, .691, .087, .053, .019)
    plate('black', .841, .613, .107, .04)
    for sign in (-1, 1):
        for x in (i*.098 for i in range(-5,6)):
            p.cyl('iron', at(x, sign*.379, .09), at(x, sign*.379, .119), .027, 6)
        for j in range(-3, 4):
            p.cyl('iron', at(sign*.521, j*.095, .086), at(sign*.521, j*.095, .117), .027, 6)
        p.beam('rustic_steel', at(.936*sign, -.443, .012), at(.700*sign, .521, .012),
               .071, .043, up=(0, -1, 1))
        for j in range(11):
            u = j/10
            x, d = (.936-.236*u)*sign, -.443+.964*u
            p.cyl('iron', at(x,d,.027), at(x,d,.052), .023, 6)
    # Ceramic supports and three U-shaped resistance elements with both
    # terminals recessed into the insulated header.
    p.box('refractory', at(0, .248, .154), (.79, .092, .079), rot=(pi/4, 0, 0))
    for x in (-.245, 0., .245):
        p.pipe('hot', [at(x+u, v, .154) for u, v in
                       ((-.081, .23), (-.081, -.147), (-.04, -.21),
                        (.04, -.21), (.081, -.147), (.081, .23))], .025, 6)


def _condenser(p):
    # Three staggered porcelain feed-throughs carry the bus down the right
    # side. Each exposed lead returns into the cabinet wall, not open air.
    p.box('charcoal', (.896, .932, 1.045), (.891, .757, .252), bevel=.048)
    p.box('grille', (.899, .94, 1.174), (.76, .66, .023))
    for x in (.68, .918, 1.156):
        p.box('iron', (x, .944, 1.218), (.081, .736, .09), bevel=.014)
    p.pipe('rustic_steel', [(1.18, .668, 1.224), (1.326, .523, 1.162),
                     (1.384, .373, 1.056), (1.384, -.586, .792),
                     (1.266, -.699, .79), (.89, -.699, .79)], .084, 8)
    for i in range(3):
        y, z = .377-i*.372, 1.231-.073*i
        p.cyl('enamel', (.272, y, z), (.853, y, z), .17, 12, caps=False)
        for x in (.254, .855):
            p.cyl('rustic_brass', (x-.032, y, z), (x+.032, y, z), .181, 12)
        for x in (.357,.773):
            p.cyl('rustic_steel', (x-.009,y,z), (x+.009,y,z), .175, 12)
        p.cyl('iron', (.083, y, z), (.23, y, z), .119, 9)
        p.pipe('rustic_steel', [(.886, y, z), (1.041, y, z), (1.213, y, z-.146),
                         (1.213, y, .781)], .061, 7)
    p.box('iron', (.161, -.009, 1.065), (.14, 1.12, .459), bevel=.026)
    p.box('grille', (.775, 1.32, .554), (.922, .056, .634))
    for i in range(5):
        p.box('rustic_steel', (.788, 1.372, .313+i*.126), (.956, .069, .038),
              rot=(.357, 0, 0))


def _plenum(p):
    x, y = -.833, .716
    p.cyl('rustic_steel', (x, y, .126), (x, y, 1.214), .587, 16)
    for z in (.292, .655, 1.014, 1.155):
        p.cyl('iron', (x, y, z), (x, y, z+.056), .613, 16)
    # Oval return-air duct with open throat and fixed bars.
    def pt(j, d, h):
        a = j*tau/14
        return -.744+(.406-d)*cos(a), .785+(.268-d)*sin(a), h

    p.face('black', [pt(i, .042, 1.290) for i in range(14)])
    for i in range(14):
        p.face('rustic_steel', [pt(i, 0, 1.206), pt(i+1, 0, 1.206),
                         pt(i+1, 0, 1.407), pt(i, 0, 1.407)])
        p.face('rustic_chrome', [pt(i, 0, 1.407), pt(i+1, 0, 1.407),
                          pt(i+1, .042, 1.407), pt(i, .042, 1.407)])
        p.face('iron', [pt(i+1, .042, 1.290), pt(i, .042, 1.290),
                        pt(i, .042, 1.407), pt(i+1, .042, 1.407)])
    for x in (-.958, -.82, -.679, -.539):
        span = .469*sqrt(1-((x+.744)/.364)**2)
        p.box('rustic_steel', (x, .785, 1.322), (.047, span, .073))
    p.pipe('rustic_steel', [(-1.318, .881, 1.137), (-1.318, .881, 1.286),
                     (-1.236, 0.924, 1.369), (-1.076, 0.924, 1.369)], .051)
    p.pipe('rustic_steel', [(-1.296, .557, 1.182), (-1.416, .473, 1.163),
                     (-1.42, -.153, .583), (-1.227, -.27, .421)], .062)
    # The return duct enters the lower cabinet behind a bolted cover.
    p.box('teal', (-.021, 1.342, .554), (.501, .071, .735), bevel=.025)
    p.box('charcoal', (-.021, 1.389, .551), (.397, .046, .552), bevel=.018)
    p.box('rustic_steel', (-.126, 1.433, .551), (.061, .055, .152))
    for x in (-.173, .131):
        for z in (.331, .771):
            p.cyl('rustic_brass', (x, 1.412, z), (x, 1.431, z), .024, 6)


def furnace():
    m = Model('electric-furnace', seconds=2.4)
    p = m.body
    p.box('iron', (0, 0, .08), (2.831, 2.802, .16), bevel=.052)
    p.box('rustic_steel', (.032, .383, .564), (2.536, 1.876, .835), bevel=.051)
    _hood(p)
    _plenum(p)
    _condenser(p)
    for j, fan in enumerate(FANS):
        _blower(m, j, *fan)
    for s in (-1, 1):
        p.box('iron', (1.164*s, -.949, .308), (.398, .812, .378), bevel=.048)
    for i in range(3):
        y = -.684 - i*.17
        p.cyl('rustic_brass', (-1.175,y,.91-i*.13), (-1.175,y-.04,.88-i*.13), .082, 8)
    p.box('grille', (1.161, -1.36, .32), (.321, .023, .289))
    p.pipe('rustic_steel', [(-1.175, -1.144, .49), (-1.175, -1.144, .562),
                     (-1.175, -.514, 1.041), (-1.012, -.444, 1.093),
                     (-.34, -.444, 1.093), (-.212, -.449, .904)], .068)
    for x in (-.382, -.336, -.29, -.244):
        p.box('enamel', (x,-.448,1.281), (.019,.194,.019))
    p.box('teal', (-.31, -.448, 1.074), (.346, .296, .375), bevel=.032)
    p.box('grille', (-.31, -.448, 1.263), (.239, .224, .021))
    p.cyl('rustic_steel', (-1.175, -1.144, .55), (-1.175, -1.144, .706), .113, 10)
    p.cyl('rustic_enamel', (-1.175, -1.144, .706), (-1.175, -1.144, .718), .088, 10)
    p.box('rustic_red', (-1.159, -1.13, .722), (.112, .022, .009), rot=(0, 0, .732))
    p.box('rustic_steel', (1.319, -.008, .558), (.061, .972, .653), bevel=.022)
    p.box('grille', (1.358, -.008, .558), (.032, .806, .49))
    p.pipe('iron', [(-1.138, -.056, .875), (-1.276, -.165, .814),
                    (-1.346, -.589, .397), (-1.239, -.821, .377)], .061)
    return m


STROKE = .398
PEAKS = (0., 57/64, 30/64)


def _drop(index, t):
    return STROKE * (.5 - .5*cos(tau*(t-PEAKS[index])))


def _arm_angle(length, drop):
    return atan2(.106, length) - atan2(.106+drop, length)


def _mast(m, index, pod):
    # The guided basket carries a non-spinning thrust bearing. Its cross pin
    # slides in the fork as the distance to the fixed mast pivot changes.
    x, y, lip, dx, dy = pod
    length = hypot(dx, dy)
    ux, uy = -dy/length, dx/length
    top = lip+.761
    p = m.body

    def pos(t, half, z):
        return (x+t*dx+ux*half, y+t*dy+uy*half, z)

    pivot = pos(1, 0, top)
    arm = m.part(f'LiftFork{index}', pivot, (ux,uy,0),
                 lambda t: ((0,0,0), _arm_angle(length, _drop(index,t))))
    bearing = m.part(f'ThrustBearing{index}', (x,y,lip+.655),
                     motion=lambda t: ((0,0,-_drop(index,t)), 0))
    p.cyl('iron', pos(1,-.216,top), pos(1,.216,top), .057, 9)
    bearing.cyl('iron', (x,y,lip+.546), (x,y,lip+.704), .113, 10)
    bearing.cyl('rustic_brass', (x,y,lip+.704), (x,y,lip+.735), .08, 8)
    bearing.cyl('rustic_steel', pos(0,-.202,top-.106), pos(0,.202,top-.106), .031, 8)
    for s in (-1, 1):
        foot, knee = pos(1,s*.085,.187), pos(1,s*.085,top)
        p.beam('rustic_yellow', foot, knee, .073)
        p.cyl('iron', foot, pos(1, s*.085, .396), .089, 8)
        p.beam('rustic_steel', pos(1,s*.085,top-.36), pos(.848,s*.085,top-.194), .047)
        p.beam('rustic_steel', pos(.848,s*.085,top-.194), pos(1,s*.085,top-.17), .047)
        def rail(t, h=0):
            return pos(t, s*.154, top-(1-t)*.106+h)
        arm.beam('yellow', rail(1), rail(.13), .059, .075)
        for h in (-.058,.058):
            arm.beam('yellow', rail(.14,h), rail(-.224,h), .059, .04)
        for t in (.13,-.224):
            arm.beam('rustic_yellow', rail(t,-.07), rail(t,.07), .052)
        bearing.cyl('rustic_brass', pos(0,s*.187,top-.106), pos(0,s*.217,top-.106), .049, 8)
    for t in (.91,.62,.34):
        level = top-(1-t)*.106
        arm.beam('rustic_yellow', pos(t,-.154,level), pos(t,.154,level), .044)
    for z in (.519, lip-.133, top-.357):
        p.beam('rustic_steel', pos(1,-.085,z), pos(1,.085,z), .053)


def _jacket(part, x, y, base, lip, radius, moving=False):
    # Match the physical pitch of the staggered vent rows. Two adjacent
    # facets share one swatch on the large jacket. Keep the UVs off the
    # chipped panel border so a continuous spun shell has no vertical seams.
    n, span = (18, 1) if moving else (24, 2)
    rows = 2 if lip-base > .8 else 1
    dz = (lip-base)/rows
    # 92% of tile height, elliptical distance weights from finish.tile().
    dv, aspect = .92, 1.65/.92
    du = dv * aspect * (2 * radius * sin(pi/n)) / dz
    assert .7 <= du*span <= .95

    def point(i, h):
        return x+radius*cos(i*tau/n), y+radius*sin(i*tau/n), h

    for row in range(rows):
        a = base+row*dz
        for i in range(n):
            u = .5+du*(i%span-span/2)
            xyz = [point(i, a), point(i+1, a), point(i+1, a+dz), point(i, a+dz)]
            uv = [(u, .04), (u+du, .04), (u+du, .96), (u, .96)]
            part.face('perforated', xyz, uv,
                      [(cos(j*tau/n), sin(j*tau/n), 0) for j in (i, i+1, i+1, i)])
    if moving:
        part.face('iron', [point(i, base) for i in reversed(range(n))])


def _pod(m, index, x, y, lip, dx, dy):
    p = m.body
    # Low motor shoe, oxidised skirt and vented shell. The top of the jacket
    # is a real aperture. Only the inside basket carries the polished rings.
    p.cyl('iron', (x, y, .2), (x, y, .396), .661, 24, r2=.619, caps=False)
    p.cyl('rust_smooth', (x, y, .396), (x, y, .476), .619, 24, caps=False)
    _jacket(p, x, y, .476, lip-.092, .619)
    p.ring('rustic_enamel', (x, y, lip-.092), (x, y, lip), .619, .536, 24)
    # A dark well encloses the full sliding stroke. The small spindle
    # runs into the fixed lower drive rather than floating over a flat lid.
    p.ring('black', (x,y,lip-.132-STROKE), (x,y,lip-.08-STROKE), .54, .096, 20)
    p.ring('iron', (x,y,.217), (x,y,lip-.1-STROKE), .165, .093, 12)
    p.ring('iron', (x,y,lip-.08-STROKE), (x,y,lip-.048), .552, .53, 20)
    for h in (.26,.352):
        radius = .665-(h-.26)*.22
        p.ring('rustic_brass', (x,y,h), (x,y,h+.035), radius, radius-.034, 24)
    # Direct drive from the plinth. A stepped retaining cone and two
    # symmetrical keys make the rotation legible without fictitious gears.
    rotor = m.part(f'Basket{index}', pivot=(x,y,lip),
                   motion=lambda t: ((0,0,-_drop(index,t)), tau*t))
    rotor.cyl('rustic_steel', (x, y, lip-.135-STROKE), (x, y, lip-.061), .074, 8, caps=False)
    _jacket(rotor, x, y, lip-.061, lip+.232, .474, moving=True)
    rotor.cyl('rustic_steel', (x, y, lip+.232), (x, y, lip+.27), .483, 18)
    rotor.cyl('iron', (x, y, lip+.27), (x, y, lip+.49), .39, 14, r2=.191)
    for i, r in enumerate((.411, .343, .277)):
        z = lip+.28+.071*i
        rotor.cyl('rustic_chrome', (x, y, z), (x, y, z+.04), r, 14, r2=r-.024)
    rotor.cyl('rustic_steel', (x, y, lip+.49), (x, y, lip+.546), .08, 9)
    for s in (-1, 1):
        rotor.box('rustic_brass', (s*.445+x, y, lip+.266), (.047, .078, .062))
    for i, r in enumerate((.372, .304)):
        z = lip+.318+.071*i
        rotor.cyl('lime', (x,y,z), (x,y,z+.016), r, 16, caps=False)
    _mast(m, index, (x,y,lip,dx,dy))


def _manifold(p):
    p.cyl('iron', (0, -.191, .159), (0, -.191, 1.321), .194, 12)
    p.cyl('rustic_steel', (0, -.191, 1.321), (0, -.191, 1.49), .239, 12)
    p.cyl('rustic_copper', (0, -.191, 1.49), (0, -.191, 1.513), .169, 12)
    p.ring('iron', (0,-.191,1.49), (0,-.191,1.542), .213, .149, 14)
    for i in range(8):
        x,y = .184*cos(i*tau/8), -.191+.184*sin(i*tau/8)
        p.cyl('rustic_chrome', (x,y,1.542), (x,y,1.564), .019, 6)
    for side in (-1,1):
        for j in range(3):
            x = side*(.204+.044*j)
            y,z = -.217-.027*j, 1.199-.034*j
            p.cyl('rustic_brass', (x,y,z), (x+.026*side,y-.017,z-.020), .082, 8)
    p.pipe('rustic_copper', [(0, -.327, 1.251), (0, -.6, 1.252),
                      (0, -.782, 1.083), (0, -.782, .424),
                      (0, -.948, .286), (0, -1.151, .297)], .093, 8)
    for i in range(9):
        z = .493+i*.072
        p.cyl('rustic_brass', (0, -.782, z), (0, -.782, z+.036), .109, 8)
    p.pipe('rustic_copper', [(0, -.034, 1.202), (0, .184, 1.202)], .076, 8)
    for s in (-1, 1):
        p.pipe('rustic_copper', [(.175*s, -.191, 1.224), (.341*s, -.296, 1.095)], .058, 7)
        p.pipe('rustic_steel', [(0, -1.127, .294), (.186*s, -1.336, .294),
                         (.739*s, -1.336, .294), (.836*s, -1.141, .294)], .063, 7)
        for x in (.454, 1.089):
            p.cyl('iron', (s*x, -1.192, .128), (s*x, -1.192, .32), .141, 9)
            p.cyl('rustic_steel', (s*x, -1.192, .32), (s*x, -1.192, .383), .082, 6)
    p.box('iron', (0, -1.115, .292), (.238, .224, .219), bevel=.026)


def centrifuge():
    m = Model('centrifuge', seconds=64/60)
    p = m.body
    outline = [(-1.433, -.999), (-1.06, -1.352), (-.49,-1.352), (0,-1.166), (.49,-1.352), (1.06, -1.352),
               (1.433, -.999), (1.433, .489), (1.094, 1.433),
               (-1.094, 1.433), (-1.433, .489)]
    p.prism('iron', [(x, y, 0) for x, y in outline], (0, 0, .213))
    for i, pod in enumerate(PODS):
        _pod(m, i, *pod)
    _manifold(p)
    # A single bolted motor controller in the northeast gap feeds three
    # separately driven rotors through the base cable race.
    p.box('charcoal', (.914, .835, .615), (.524, .668, .827), bevel=.047)
    p.box('grille', (.914, 1.176, .644), (.36, .045, .488))
    p.cyl('rustic_steel', (.917, .838, 1.021), (.917, .838, 1.131), .194, 12)
    p.cyl('iron', (.917, .838, 1.131), (.917, .838, 1.155), .149, 12)
    for x in (.838, .997):
        p.pipe('rubber', [(x, .543, .789), (x, .412, .782), (x, .312, .601),
                          (x, .312, .289), (x, .019, .276)], .049, 7)
    p.pipe('rustic_copper', [(.69, .886, .424), (.536, .886, .424)], .058, 8)
    p.pipe('rustic_steel', [(-.576, .905, .305), (-.983, .905, .305),
                     (-1.196, .715, .305), (-1.196, .326, .305),
                     (-.997, .046, .305), (-.997, -.082, .305)], .067)
    return m


def _clip_to_height(vertices, level, sense):
    """Polygon clipping for a single horizontal half-space."""
    out = []
    for i, (x, y, z) in enumerate(vertices):
        a, b, c = vertices[i-1]
        inside = (z-level)*sense >= 0
        if inside != ((c-level)*sense >= 0):
            t = (level-c)/(z-c)
            out.append((a+t*(x-a), b+t*(y-b), level))
        if inside:
            out.append((x, y, z))
    return out


def _nearest_axis(polygon):
    distances, signs = [], []
    for i, (x, y, _) in enumerate(polygon):
        a, b, _ = polygon[i-1]
        dx, dy = x-a, y-b
        t = max(0, min(1, -(a*dx+b*dy)/max(1e-15, dx*dx+dy*dy)))
        distances.append(hypot(a+t*dx, b+t*dy))
        signs.append(a*y-b*x)
    if min(signs) > 0 or max(signs) < 0:
        return 0.  # Axis contained in the projected convex polygon.
    return min(distances)


def _check_sweep(model):
    # Rigid coaxial drives sweep a cylinder. Test its entire continuous
    # envelope against the actual fixed triangles, excluding only the two
    # mating planes at the bearings. Vertex positions are already Y-up.
    for part in model.parts[1:]:
        if part.name.startswith(('LiftFork', 'ThrustBearing')):
            continue  # Non-spinning linkage checked by its own pin and slot geometry.
        px, py, pz = part.pivot
        points = [v[0] for verts, _ in part.groups.values() for v in verts]
        radius = max(hypot(x, y) for x, z, y in points)
        low = min(z for x, z, y in points)+1e-6
        basket = part.name.startswith('Basket')
        if basket:
            low = -.061 - STROKE + 1e-6
        high = max(z for x, z, y in points)-1e-6
        for verts, indices in model.body.groups.values():
            for i in range(0, len(indices), 3):
                tri = [verts[j][0] for j in indices[i:i+3]]
                local = [(x-px, -y-py, z-pz) for x, z, y in tri]
                if basket:
                    shaft = _clip_to_height(_clip_to_height(local, -.135-2*STROKE, 1), low, -1)
                    assert not shaft or _nearest_axis(shaft) > .074, (part.name, tri)
                clipped = _clip_to_height(_clip_to_height(local, low, 1), high, -1)
                assert not clipped or _nearest_axis(clipped) > radius, (part.name, tri)


def validate():
    _check_sweep(furnace())
    _check_sweep(centrifuge())
    for i, (_, _, _, dx, dy) in enumerate(PODS):
        length = hypot(dx,dy)
        for k in range(257):
            drop = _drop(i,k/256)
            angle = atan2(.106, length) - _arm_angle(length,drop)
            reach = hypot(length,.106+drop)
            assert abs(reach*cos(angle)-length) < 1e-8
            assert abs(reach*sin(angle)-.106-drop) < 1e-8
            assert .87*hypot(length,.106)+.06 < reach < 1.224*hypot(length,.106)-.06
    # The swept blade's far corner bounds every position analytically. Leave
    # room for the housing's polygonal bore, not just its nominal radius.
    radial = min(r*(cos(pi/14)-hypot(.514+.405, .132)) for _, _, _, r, _ in FANS)
    axial = min(.071-(.132*r*sin(.39)+.0085*cos(.39)) for _, _, _, r, _ in FANS)
    plenum = FANS[0][2]-.105-1.214
    bus = FANS[1][1]-.551-FANS[1][3]-.048
    basket = .536*cos(pi/24)-.483
    column = min(hypot(dx, dy)-.089-.661 for _, _, _, dx, dy in PODS)
    frame = .655-.037-.49
    gap = min(hypot(px-x, py-y)-2*.661 for x, y, *_ in PODS
              for px, py, *_ in PODS if (px, py) != (x, y))
    assert min(radial, axial, basket, column, frame, gap, plenum, bus) > 0
    return dict(impeller_tip_gap=radial, blade_axial_gap=axial, basket_gap=basket,
                column_gap=column, rail_gap=frame, adjacent_shoe_gap=gap,
                plenum_gap=plenum, header_gap=bus)
