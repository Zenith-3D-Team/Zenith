"""Foundry orbital cargo vehicle. One static mesh, animated by Zenith's launch system.

Z up, north +Y before export. All measurements are game-art tiles. The origin is
the centre of the elevator footprint. Never give the GLB its own flight track.
"""
from math import cos, hypot, pi, sin, tau

from forge import Model, unit

NAME = 'rocket-silo-rocket'
SHAFT = 2.65
SINK = 15.5
CROWN = 22.28
BELL_RING = 1.525
BELL_Z = .73


def radial(a, r, z, side=0.):
    c, s = cos(a), sin(a)
    return (c*r - s*side, s*r + c*side, z)


def plate(p, mat, a, r, z, size, side=0., bevel=0.):
    p.box(mat, radial(a,r,z,side), size, bevel, (0,0,a))


def shell(p, outline, n, centre=(0,0), phase=0., panels=1):
    """Sweep contiguous skins. Each swatch covers a panel instead of a facet.

    Rows run from bottom to top along the outer wall. Descending profiles
    therefore model the visible insides. Material labels apply above a row.
    """
    rays = [(cos(phase+i*tau/n),sin(phase+i*tau/n)) for i in range(n)]
    def loop(z,r):
        return [(centre[0]+x*r,centre[1]+y*r,z) for x,y in rays]
    assert n % panels == 0
    for (z,r,mat),(h,s,_) in zip(outline,outline[1:]):
        bot,top = loop(z,r),loop(h,s)
        normals = [unit((x*(h-z),y*(h-z),r-s)) for x,y in rays]
        for i in range(n):
            j = (i+1)%n
            u,v = (i%panels)/panels,(i%panels+1)/panels
            p.face(mat,[bot[i],bot[j],top[j],top[i]],[(u,0),(v,0),(v,1),(u,1)],
                   [normals[i],normals[j],normals[j],normals[i]])


def skirt(p):
    # The recessed dark return behind each lip is also visible during ascent.
    shell(p,[(.88,.39,'black'),(.015,.821,'iron'),(0,.891,'steel'),(.095,.904,'oxide'),
             (.17,.852,'patina'),(.66,.74,'oxide'),(.74,.76,'iron'),(1.43,.555,'iron'),
             (1.43,.895,'black'),(1.78,1.14,'iron'),(1.84,1.53,'steel'),(1.93,1.61,'oxide'),
             (2.48,1.74,'black'),(2.62,1.74,'rib'),(3.64,1.74,'steel'),(3.72,1.81,'iron'),
             (3.96,1.82,None)],20,panels=2)
    p.cyl('black',(0,0,.86),(0,0,.91),.42,14)
    # The renderer samples each quadrant's lowest lip vertices in the
    # 0.65 .. 2.85 band. Keep the next row and support beams out of that band
    # of lip samples so the four VFX markers stay at the visible mouths.
    for i in range(4):
        a = i*pi/2
        origin = radial(a,BELL_RING,0)[:2]
        shell(p,[(1.26,.178,'black'),(BELL_Z,.366,'iron'),(BELL_Z,.424,'steel'),
                 (.798,.424,'patina'),(1.25,.245,'steel'),(1.31,.278,'black'),
                 (1.63,.24,'iron'),(1.925,.294,None)],10,origin,panels=2)
        p.cyl('black',(*origin,1.22),(*origin,1.285),.2,8)
        # Short arms seat the four cast housings in the underside of the skirt.
        p.beam('iron',radial(a,.86,1.646),radial(a,1.575,1.77),.315,.21)
        for s in (-1,1):
            p.pipe('gunmetal',[radial(a,1.62,1.54,.135*s),radial(a,1.776,1.81,.18*s),
                               radial(a,1.81,2.25,.36*s),radial(a,1.595,2.39,.42*s)],.074,6)
        # Bolt-on return channels between the four castings.
        b = a+pi/4
        plate(p,'iron',b,1.76,3.26,(.304,.62,.84),bevel=.066)
        plate(p,'patina',b,1.924,3.26,(.055,.46,.594))
        p.pipe('steel',[radial(b,1.49,2.18),radial(b,1.92,2.42),
                        radial(b,1.92,2.72),radial(b,1.799,3.0)],.101,7)


def truss(p):
    # An octagonal rack, with slotted louvres set well behind the struts.
    # The inner drum closes the spaces between the slats at oblique angles.
    shell(p,[(3.778,1.685,'iron'),(3.87,2.055,'gunmetal'),(4.048,2.055,'black'),
             (4.048,1.715,'black'),(7.056,1.715,'iron'),(7.056,2.061,'gunmetal'),
             (7.337,2.061,'iron'),(7.47,1.956,'black'),(7.47,.31,None)],8,phase=pi/8)
    for i in range(8):
        a = i*pi/4
        b = a + pi/8
        plate(p,'iron',b,1.961,5.55,(.153,.18,3.11))
        for z in (4.082,6.994):
            plate(p,'patina',b,1.992,z,(.168,.267,.28))
        for z in (4.49,4.946,5.402,5.858,6.314,6.77):
            # Rolled profiles have a folded lip and one broad visible face.
            lo = [radial(a,1.793,z-.177,s) for s in (-.677,.677)]
            hi = [radial(a,1.63,z+.187,s) for s in (-.677,.677)]
            back = [radial(a,1.59,z-.177,s) for s in (-.677,.677)]
            p.face('olive',[lo[0],lo[1],hi[1],hi[0]])
            p.face('iron',[lo[1],lo[0],back[0],back[1]])
        for s in (-1,1):
            p.beam('gunmetal',radial(a,1.851,4.09,-s*.679),radial(a,1.851,6.997,s*.679),.103,.115)
        plate(p,'iron',a,1.858,5.55,(.136,.24,.28))
        if i%2:
            plate(p,'ochre',a,1.85,7.294,(.16,.43,.186))


def lobes(p):
    # Lower rack and braces terminate at a service collar. The three runtime
    # clamps can reach the inside of this waist without entering the cladding.
    shell(p,[(7.446,.337,'iron'),(12.529,.337,'black'),(13.211,.733,None)],12)
    for i in range(4):
        a = i*pi/2+pi/4
        d = 1.171
        origin = radial(a,d,0)[:2]
        shell(p,[(7.426,.685,'iron'),(7.62,.822,'enamel'),(9.182,.822,'gunmetal'),
                 (9.21,.852,'iron'),(9.356,.852,'gunmetal'),(9.386,.822,'enamel'),
                 (11.031,.822,'steel'),(11.08,.877,'iron'),(11.237,.877,'steel'),
                 (11.287,.822,'collar'),(12.844,.822,'iron'),(13.16,.654,None)],
              12,origin,a,panels=3)
        for s in (-1,1):
            b = a + s*.627
            def stay(angle,z,r=.858):
                x,y,_ = radial(angle,r,z)
                return x+origin[0],y+origin[1],z
            p.beam('iron',stay(b,7.434),stay(b,13.21),.102,.098)
            p.beam('gunmetal',stay(a,9.269,.846),stay(b,9.269+s*1.67,.87),.068,.064)
            p.beam('steel',stay(b,11.224),stay(b,11.54,.78),.151,.082)
        plate(p,'iron',a,d+.833,9.264,(.085,.201,3.57))
        plate(p,'gunmetal',a,d+.852,10.926,(.106,.29,.445))
        plate(p,'ochre',a,d+.905,10.924,(.029,.122,.249))


def umbilicals(p):
    for i in range(4):
        a = i*pi/2
        paired = i in (0,3)
        for s in ((-1.,1.) if paired else (0.,)):
            material = 'red' if paired else 'gunmetal'
            route = [(1.59,2.32),(1.93,2.62),(1.972,3.047),(1.972,3.53),
                     (1.977,3.94),(1.977,7.357),(1.73,7.784),(1.42,8.2),
                     (1.37,11.538),(1.37,12.423),(1.608,13.17)]
            p.pipe(material,[radial(a,r,z,s*.107) for r,z in route],.083 if paired else .111,6)
        for z,r in [(3.153,2.003),(4.17,2.003),(6.971,2.003),(8.265,1.445),(11.442,1.425)]:
            width = .475 if paired else .308
            plate(p,'patina',a,r-.074,z,(.25,width,.119))
        plate(p,'iron',a,1.741,2.53,(.315,.524,.303))
        for z in (8.265,11.442):
            plate(p,'iron',a,1.31,z,(.162,.51,.152))


def dock_z():
    # Runtime RVFX clamps pivot 0.28 below grade and rotate to 0.42 rad.
    return SINK-.28+1.06*sin(.42)+.10*cos(.42)


def collar(p):
    h = dock_z()
    shell(p,[(13.073,.22,'patina'),(13.073,2.036,'gunmetal'),(13.278,2.036,'black'),
             (13.459,1.916,'oxide'),(13.554,1.916,'iron'),(14.019,1.286,'rib'),
             (15.218,1.286,'steel'),(15.292,1.303,'black'),(h+.041,1.303,'iron'),
             (h+.251,2.029,'gunmetal'),(16.102,2.029,'black'),(16.102,.373,None)],
          18,panels=3)
    for i in range(3):
        a = -.35-i*tau/3
        # These three shoes remain tangent to the upper edge of each hold-down.
        plate(p,'gunmetal',a,1.394,h+.117,(.486,.552,.234),bevel=.037)
        plate(p,'iron',a,1.454,h+.292,(.721,.404,.162))
        # Outriggers at either side of a shoe keep its centre free for the arm.
        for sign in (-1,1):
            b = a+sign*.43
            p.beam('gunmetal',radial(b,1.829,13.387),radial(b,1.851,16.018),.19,.14)
            p.beam('patina',radial(b,1.307,14.597),radial(b,1.8,15.896),.128,.139)
        plate(p,'olive',a+pi/3,1.348,14.817,(.239,.845,1.653))
        plate(p,'rib',a+pi/3,1.485,14.953,(.081,.68,.887))


def shoulders(p):
    # Four full rolled shoulders and a bolted retaining ring read above the
    # pad at rest. Keep each segment's paint border aligned around the dome.
    shell(p,[(16.04,.396,'black'),(18.373,.396,'iron'),(19.29,.727,None)],12)
    for i in range(4):
        a = i*pi/2+pi/4
        d = 1.173
        origin = radial(a,d,0)[:2]
        shell(p,[(16.017,.687,'iron'),(16.193,.809,'enamel'),(16.977,.809,'black'),
                 (17.007,.864,'patina'),(17.181,.864,'steel'),(17.217,.809,'enamel'),
                 (18.04,.799,'enamel'),(18.654,.657,'enamel'),(19.093,.436,'gunmetal'),
                 (19.175,.244,None)],12,origin,a,panels=3)
        p.cyl('iron',(*origin,19.142),(*origin,19.29),.222,8)
        p.beam('gunmetal',radial(a,d,19.219),radial(a,.563,19.635),.254,.194)
        for sign in (-1,1):
            side = sign*.398
            p.beam('patina',radial(a,1.863,16.052,side),radial(a,1.91,17.356,side),.116,.113)
        plate(p,'iron',a,1.992,17.042,(.106,.222,.411))
        plate(p,'ochre',a,2.049,17.02,(.034,.124,.24))
        # Scarlet cable pairs rise from their recessed terminal saddles.
        b = a-pi/4
        plate(p,'black',b,1.686,16.198,(.448,.585,.228))
        if i in (0,3):
            for s in (-1,1):
                p.pipe('red',[radial(b,r,z,s*.098) for r,z in [
                    (1.734,16.215),(1.753,16.598),(1.331,17.331),(1.331,18.292),
                    (1.207,18.744)]],.078,6)
            plate(p,'patina',b,1.348,17.844,(.187,.446,.106))
        else:
            p.beam('iron',radial(b,1.67,16.16),radial(b,1.189,18.814),.203,.184)
        spring(p,b)


def spring(p,a):
    # Stacked, relieved spring covers around a darker stem. The raised arrises
    # catch real light under the helmet rim even from the gameplay camera.
    pos = radial(a,1.182,0)[:2]
    shell(p,[(18.581,.207,'gunmetal'),(18.699,.232,'olive'),(19.172,.212,'iron'),
             (19.246,.218,'black'),(20.171,.132,'iron'),(20.308,.172,None)],8,pos)
    for k in range(5):
        z = 19.262 + .167*k
        shell(p,[(z,.126,'patina'),(z+.051,.226,'gunmetal'),(z+.112,.126,None)],8,pos)
    p.beam('iron',radial(a,.631,18.883),radial(a,1.205,18.764),.262,.178)
    p.beam('iron',radial(a,.667,20.209),radial(a,1.278,20.192),.329,.235)
    p.beam('collar',radial(a,1.184,20.238),radial(a,.743,21.216),.526,.265)
    p.beam('ochre',radial(a,1.065,20.774),radial(a,.866,21.172),.352,.142)


def capsule(p):
    shell(p,[(19.198,.655,'black'),(19.291,.833,'rib'),(19.947,.833,'patina'),
             (20.143,.778,'enamel'),(21.077,.655,'steel'),(21.153,.701,'iron'),
             (21.344,.609,'black'),(21.481,.49,'steel'),(21.825,.491,'gunmetal'),
             (22.054,.432,'steel'),(22.191,.266,'iron'),(22.222,.145,'gunmetal'),
             (CROWN,.145,None)],16,panels=4)
    p.cyl('black',(0,0,CROWN-.035),(0,0,CROWN),.146,16)
    for i in range(4):
        a = i*pi/2+pi/4
        p.beam('black',radial(a,.701,21.109),radial(a,.799,20.224),.492,.169)
        p.beam('gunmetal',radial(a,.786,21.034),radial(a,.898,20.339),.346,.122)
        plate(p,'steel',a,.907,20.813,(.099,.235,.186))
        p.beam('patina',radial(a,.444,21.647),radial(a,.735,21.035),.138,.134)


def build():
    vehicle = Model(NAME)
    skirt(vehicle.body)
    truss(vehicle.body)
    lobes(vehicle.body)
    umbilicals(vehicle.body)
    collar(vehicle.body)
    shoulders(vehicle.body)
    capsule(vehicle.body)
    return vehicle


def validate():
    vehicle = build()
    verts = [v for vertices,_ in vehicle.body.groups.values() for v,n,uv in vertices]
    outer = max(hypot(x,z) for x,y,z in verts)
    assert outer < 2.23 and min(v[1] for v in verts) == 0
    assert max(v[1] for v in verts) == CROWN
    # Reproduce the client's four lower-lip sampling groups on exported axes.
    quadrants = [[],[],[],[]]
    for x,y,z in verts:
        if .65 <= y <= 2.85 and hypot(x,z)>1.02:
            q = (0 if x>=0 else 1) if abs(x)>=abs(z) else (2 if z>=0 else 3)
            quadrants[q].append((x,y,z))
    centres = []
    for group in quadrants:
        assert len(group)>=100
        bottom = min(y for x,y,z in group)
        lip = [v for v in group if v[1] <= bottom+.42]
        x,y,z = [sum(g)/len(g) for g in zip(*lip)]
        assert abs(hypot(x,z)-BELL_RING)<.001 and abs(y-BELL_Z)<.055
        centres.append([round(d,5) for d in (x,y,z)])
    return dict(height=CROWN, radial_extent=outer, shaft_clearance=SHAFT-outer,
                pod_above_surface=CROWN-SINK, docking_height=dock_z(), plume_centres=centres)
