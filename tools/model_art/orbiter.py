"""Foundry orbital cargo vehicle. One static mesh, animated by Zenith's launch system.

Z up, north +Y before export. All measurements are game-art tiles. The origin is
the centre of the elevator footprint. Never give the GLB its own flight track.
"""
from math import cos, hypot, pi, sin, tau

from forge import Model, unit

NAME = 'rocket-silo-rocket'
SHAFT = 2.65
SINK = 7.0
CROWN = 13.78
BELL_RING = 1.525
BELL_Z = .73
RACK = -1.662
TANK = -1.933
SKIN = 'rustic_rocket_skin'
FRAME = 'rustic_rocket_frame'
FUEL = 'rustic_rocket_red'
GREEN = 'rustic_rocket_green'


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
    # Follow the surface distance so one rolled panel spans the entire dome
    # without repeating its rivets or collapsing UVs on horizontal flanges.
    distance = [0.]
    for (z,r,_),(h,s,_) in zip(outline,outline[1:]):
        distance.append(distance[-1]+hypot(h-z,s-r))
    for k,((z,r,mat),(h,s,_)) in enumerate(zip(outline,outline[1:])):
        if k == 0 or mat != outline[k-1][2]:
            start = distance[k]
            end = next(distance[j] for j in range(k+1,len(outline)) if outline[j][2] != mat)
        lo,hi = (distance[k]-start)/(end-start),(distance[k+1]-start)/(end-start)
        bot,top = loop(z,r),loop(h,s)
        normals = [unit((x*(h-z),y*(h-z),r-s)) for x,y in rays]
        for i in range(n):
            j = (i+1)%n
            u,v = (i%panels)/panels,(i%panels+1)/panels
            p.face(mat,[bot[i],bot[j],top[j],top[i]],[(u,lo),(v,lo),(v,hi),(u,hi)],
                   [normals[i],normals[j],normals[j],normals[i]])


def skirt(p):
    """Heat-stained centre bell, outboard motors and the return manifold."""
    shell(p,[(.88,.39,'black'),(.015,.846,'iron'),(0,.928,'gunmetal'),(.092,.936,'oxide'),
             (.16,.894,'patina'),(.48,.78,'iron'),(.52,.81,FRAME),
             (.57,.81,'patina'),(1.21,.55,'black'),(1.29,.87,'iron'),(1.56,1.32,'patina'),
             (1.67,1.55,'black'),(2.27,1.68,'iron'),(2.33,1.72,'rib'),(2.84,1.72,'iron'),
             (2.92,1.79,'black'),(3.36,1.78,FRAME),(3.495,1.809,'iron'),(3.72,1.81,None)],16,panels=2)
    p.cyl('black',(0,0,.86),(0,0,.91),.42,8)
    # Isolate the four lower lips. The plume rig samples their centroids below
    # BELL_Z + .42, ignoring the large bell on the centreline.
    for i in range(4):
        a = i*pi/2
        origin = radial(a,BELL_RING,0)[:2]
        shell(p,[(1.26,.178,'black'),(BELL_Z,.404,'iron'),(BELL_Z,.472,'gunmetal'),
                 (.798,.472,'tank_steel'),(1.17,.299,'iron'),(1.23,.338,'patina'),
                 (1.38,.253,'black'),(1.51,.283,'gunmetal'),(1.83,.272,None)],8,origin,panels=2)
        p.cyl('black',(*origin,1.22),(*origin,1.285),.2,6)
        p.beam('iron',radial(a,.86,1.446),radial(a,1.575,1.61),.315,.21)
        for s in (-1,1):
            p.pipe(FUEL if s>0 else 'gunmetal',
                   [radial(a,1.62,1.48,.135*s),radial(a,1.82,1.75,.22*s),
                    radial(a,1.83,2.21,.34*s),radial(a,1.575,2.39,.42*s)],.089,5)
        p.pipe('black',[radial(a,1.71,2.57,-.312),radial(a,1.91,2.69,-.312),
                        radial(a,1.91,3.21,.267),radial(a,1.74,3.54,.283)],.113,6)
        # Paired turbine housings and bolted flanges between the main castings.
        b = a+pi/4
        plate(p,'iron',b,1.69,3.044,(.304,.75,1.15))
        plate(p,FRAME,b,1.87,3.056,(.09,.57,.736))
        p.pipe('gunmetal',[radial(b,1.27,1.58),radial(b,1.83,1.86),
                           radial(b,1.92,2.18),radial(b,1.777,2.65)],.126,5)
        p.cyl('iron',radial(b,1.22,1.51),radial(b,1.53,1.51),.205,8,caps=False)
        p.cyl(FRAME,radial(b,1.51,1.51),radial(b,1.58,1.51),.162,6)
        for z in (2.34,3.364):
            sector = [radial(a+k*pi/8,1.834,z) for k in range(5)]
            p.pipe('iron',sector,.095,5)


def truss(p):
    """Recessed olive shutters under a wide, braced, open steel cage."""
    shell(p,[(3.61,1.695,'iron'),(3.681,2.014,FRAME),(3.882,2.014,'black'),
             (3.882,1.666,'black'),(5.345,1.666,'iron'),(5.345,2.02,FRAME),
             (5.533,2.02,'patina'),(5.533,1.24,None)],8,phase=RACK)
    for i in range(8):
        b = RACK+i*pi/4
        a = b+pi/8
        plate(p,FRAME,b,1.977,4.594,(.176,.177,1.831))
        for z in (3.77,5.35):
            plate(p,'patina',b,1.971,z,(.197,.266,.294))
            plate(p,'gunmetal',b,2.072,z,(.026,.091,.096))
        for k in range(5):
            z = 4.031+k*.321
            lo = [radial(a,1.751,z-.153,s) for s in (-.667,.667)]
            hi = [radial(a,1.60,z+.163,s) for s in (-.667,.667)]
            back = [radial(a,1.57,z-.153,s) for s in (-.667,.667)]
            p.face(GREEN if k>2 else 'rustic_olive',[lo[0],lo[1],hi[1],hi[0]])
            p.face('iron',[lo[1],lo[0],back[0],back[1]])
        s = 1 if i%2 else -1
        p.beam('patina',radial(a,1.804,3.903,-s*.674),radial(a,1.804,5.28,s*.674),.117,.115)
        plate(p,'iron',a,1.81,4.61,(.156,.216,.234))
        # The paired vertical fuel lines occupy two bays.
        if i not in (0,4):
            p.pipe('iron',[radial(a,1.66,3.931,-.438),radial(a,1.89,4.088,-.401),
                           radial(a,1.89,4.088,.401),radial(a,1.66,3.931,.438)],.088,5)


def dock_z():
    # Runtime RVFX clamps pivot 0.28 below grade and rotate to 0.42 rad.
    return SINK-.28+1.06*sin(.42)+.10*cos(.42)


def collar(p):
    """Three narrow swept slots leave the rest of the armour uninterrupted."""
    h = dock_z()
    shell(p,[(5.5,1.30,'rib'),(h,1.30,'iron'),(h+.228,1.901,FRAME),
             (h+.328,1.901,'black'),(h+.328,.35,None)],12,panels=2)
    for i in range(3):
        a = -.35-i*tau/3
        plate(p,'gunmetal',a,1.394,h+.117,(.486,.552,.234))
        plate(p,'iron',a,1.454,h+.292,(.721,.404,.162))
        # Fold the lower tank jackets back around the three docking pockets.
        b = a+pi/3
        def wall(t,z,r=1.875):
            return radial(b+t,r,z)
        for j in range(4):
            u,v = (j-2)*.409,(j-1)*.409
            p.face('rib',[wall(u,5.424,1.72),wall(v,5.424,1.72),wall(v,6.185),wall(u,6.185)])
            p.face('rustic_enamel',[wall(u,6.185),wall(v,6.185),wall(v,7.53),wall(u,7.53)])
            p.beam('patina',wall(u,6.177,1.938),wall(v,6.177,1.938),.102,.125)
            p.beam(FRAME,wall(u,6.208,1.894),wall(v,7.49,1.894),.091,.077)
        for s in (-1,1):
            t = s*.818
            p.beam('iron',wall(t,5.4),wall(t,7.51),.165,.142)
            p.beam('patina',wall(t,5.5,1.52),wall(t,7.48,1.52),.125,.691,up=radial(b+t,1,0))
        p.beam(FRAME,wall(0,5.407),wall(0,7.51),.145,.179)
        plate(p,'iron',b,1.927,6.39,(.118,.218,.254))


def tank(p,a):
    """Four riveted pressure vessels under broad straps and a brass lock."""
    d = 1.045
    origin = radial(a,d,0)[:2]
    shell(p,[(7.398,.806,'patina'),(7.573,.907,'rustic_enamel'),(8.977,.918,'iron'),
             (9.061,.966,FRAME),(9.295,.962,'black'),(9.34,.927,SKIN),
             (10.068,.903,SKIN),(10.485,.782,SKIN),(10.802,.579,SKIN),
             (11.061,.308,'iron'),(11.09,.23,None)],12,origin,a,panels=3)
    p.cyl('gunmetal',(*origin,11.046),(*origin,11.167),.251,6)
    p.beam('iron',radial(a,d,11.089),radial(a,.558,11.359),.294,.211)
    for s in (-1,1):
        # Spine, hinge and two narrow tie straps over the rolled seam.
        p.beam(FRAME,radial(a,1.821,7.44,s*.43),radial(a,1.918,9.292,s*.394),.117,.099)
        p.beam('iron',radial(a,1.969,7.515),radial(a,1.916,9.107,s*.429),.085,.082)
        p.beam('tank_steel',radial(a,1.977,8.774,s*.215),
               radial(a,1.954,9.701,s*.214),.103,.104)
        plate(p,'iron',a,1.967,9.24,(.138,.157,.216),s*.213)
        plate(p,'black',a,2.04,9.309,(.026,.073,.071),s*.214)
    plate(p,'iron',a,1.979,8.2,(.094,.17,1.459))
    plate(p,FRAME,a,2.009,8.402,(.119,.33,.35))
    for s in (-1,1):
        plate(p,'ochre',a,2.047,8.408,(.069,.063,.17),s*.118)
    p.cyl('black',radial(a,2.049,8.4),radial(a,2.084,8.4),.089,6)


def umbilical(p,a,paired,bend):
    """Fuel and purge lines break out over the vent rack and return under the cowl."""
    route = [(1.49,2.318),(1.88,2.605),(1.96,3.146),(1.87,3.563),
             (1.959,3.95),(1.975,5.229),(1.925,5.582),(1.972,6.155),
             (1.967,7.157),(1.765,7.693),(1.58,8.187),(1.592,9.429)]
    def turn(z):
        return bend*min(1.,max(0.,(9.-z)*.55))
    for s in ((-1,1) if paired else (0,)):
        path = [radial(a+turn(z),r,z,s*.137+.136*cos(z*1.84)) for r,z in route]
        p.pipe(FUEL if paired else 'black',path,.106 if paired else .131,5)
    for z,r in ((3.146,1.951),(3.98,1.957),(5.32,1.944),(6.528,1.934),(8.986,1.529)):
        plate(p,FRAME,a+turn(z),r,z,(.202,.51 if paired else .311,.111),.136*cos(z*1.84))
    a += bend
    # Bent steel hood and stepped fitting above the lower elbow.
    plate(p,'iron',a,1.936,3.567,(.218,.619,.393))
    p.beam(FRAME,radial(a,2.003,3.416),radial(a,1.915,3.836),.674,.117)
    plate(p,'tank_steel',a,1.952,3.762,(.175,.663,.077))
    p.pipe('iron',[radial(a,1.55,5.72,-.55),radial(a,1.932,5.84,-.421),
                   radial(a,1.916,6.158,-.293),radial(a,1.74,6.61,-.179)],.096,5)


def spring(p,a):
    """The four inclined shock struts slope inwards under the cap."""
    def rod(z):
        return radial(a,1.69-.205*(z-9.55),z)
    p.cyl(GREEN,rod(9.03),rod(10.706),.235,8,.204,caps=False)
    p.cyl('iron',rod(9.063),rod(9.212),.276,8,caps=False)
    p.cyl('gunmetal',rod(10.589),rod(10.699),.259,8,caps=False)
    p.cyl('black',rod(10.64),rod(11.812),.188,8,caps=False)
    # Shared sloping stem under alternating ridges and undercuts.
    for k in range(6):
        z = 10.696+.166*k
        p.cyl('tank_steel',rod(z),rod(z+.066),.205,7,.312,caps=False)
        p.cyl('iron',rod(z+.066),rod(z+.127),.312,7,.206,caps=False)
    p.beam('iron',radial(a,.596,10.697),rod(10.512),.33,.205)
    p.beam('gunmetal',radial(a,.632,11.732),rod(11.713),.354,.246)
    p.cyl('iron',rod(11.615),rod(11.724),.365,8)
    p.cyl(SKIN,rod(11.713),rod(12.441),.378,8,.256,caps=False)
    p.cyl(FRAME,rod(12.439),rod(12.534),.297,8,.314)
    p.beam('iron',radial(a,1.196,12.377),radial(a,.601,13.168),.538,.356)
    p.beam('ochre',radial(a,1.337,12.616),radial(a,.921,13.113),.338,.074)
    p.beam('iron',radial(a,1.365,12.669),radial(a,1.012,13.077),.265,.058)
    for s in (-1,1):
        p.beam(FRAME,radial(a,1.326,12.461,s*.236),radial(a,.731,13.114,s*.236),.077,.115)


def capsule(p):
    shell(p,[(7.466,.821,'black'),(10.078,.839,'rib'),(10.965,.85,'iron'),
             (11.683,.797,'patina'),(12.852,.666,'iron'),(12.989,.573,'black'),
             (13.068,.507,'gunmetal'),(13.163,.539,SKIN),(13.361,.524,SKIN),
             (13.566,.421,SKIN),(13.711,.268,'iron'),(13.727,.163,'gunmetal'),
             (CROWN,.153,'black'),(13.703,.112,None)],12,panels=3)
    p.cyl('black',(0,0,13.69),(0,0,13.713),.12,8)
    for i in range(4):
        a = TANK+i*pi/2
        p.beam('black',radial(a,.693,12.79),radial(a,.934,10.494),.552,.203)
        p.beam(FRAME,radial(a,.806,12.653),radial(a,1.011,10.698),.393,.162)
        plate(p,'gunmetal',a,.917,12.541,(.216,.423,.393))
        plate(p,'steel',a,1.036,12.567,(.042,.314,.241))
        for z in (10.882,11.327,11.772):
            plate(p,'iron',a,1.032-(z-10.882)*.095,z,(.197,.471,.121))
        p.beam('patina',radial(a,.481,13.261),radial(a,.726,12.752),.126,.11)
        plate(p,'black',a,.522,13.196,(.078,.251,.088))
        tank(p,a)
        spring(p,a+pi/4)
        # Keep the service looms out of all three clamp channels.
        umbilical(p,a+pi/4,i%2==0,(0.,.05,.28,-.244)[i])


def build():
    vehicle = Model(NAME, bake_ao=True)
    for assemble in (skirt, truss, collar, capsule):
        assemble(vehicle.body)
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
