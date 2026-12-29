"""Two-by-four scrap shear. +Y points down the discharge belt, Z up."""
from math import cos, pi, sin, tau

from forge import Model, O, X
from mechanisms import curved_pipe, dome, gear_wheel


GREEN = "rustic_scrap_green"
STEEL = "rustic_steel"
RUST = "rust_smooth"
RIM = "rustic_cast"
BRIGHT = "rustic_chrome"
PAINT = "rustic_red"
YELLOW = "ochre_smooth"


def _wire(p, mat, pts, radius=.023):
    curved_pipe(p, mat, pts, radius, 6, bend_r=.10, bend_steps=2, flanges=False)


def _warning(p, x, y, z, width):
    """Diagonal red/cream paint on the folded lip, visible from both above and ahead."""
    p.box(PAINT, (x, y, z), (width, .14, .085))
    step = width / 3
    for i in range(3):
        x0 = x - width / 2 + step * (i + .06)
        x1 = x0 + step * .4
        for a, b, u, v in (((-.071, -.041), (-.071, .044), .0, .16),
                            ((-.071, .044), (.069, .044), .16, .5)):
            p.face("rustic_ceramic", [(xx + step * shift, y + dy, z + dz)
                                      for xx, (dy, dz), shift in
                                      ((x0,a,u), (x1,a,u), (x1,b,v), (x0,b,v))])


def _frame(p):
    p.box("iron", (0, -.05, .087), (1.78, 2.52, .174), bevel=.035)
    p.box("iron", (-.47, 1.569, .087), (.913, .824, .174), bevel=.025)
    p.box("iron", (.26, -1.61, .07), (1.13, .74, .14), bevel=.025)
    p.box("black", (0, -.30, .30), (1.47, 1.58, .31))
    # Sloping hopper cheeks with bolt-down hexagonal bearing covers.
    profile = [(-1.13, .15), (.54, .15), (.54, .47), (-.01, 1.31),
               (-.58, 1.31), (-1.13, .54)]
    for s in (-1, 1):
        p.prism(GREEN, [(.685*s, y, z) for y, z in profile], (.19*s, 0, 0))
        p.beam(RIM, (.78*s, -.63, 1.295), (.78*s, -.02, 1.295), .22, .05)
        p.box(GREEN, (.78*s, -.29, 1.334), (.18, .52, .05), bevel=.014)
        for y in (-.47, -.11):
            p.cyl("iron", (.78*s, y, 1.35), (.78*s, y, 1.38), .036, 6)
        p.cyl("iron", (.86*s, -.29, .70), (.93*s, -.29, .70), .32, 6)
        p.ring(RIM, (.918*s, -.29, .70), (.977*s, -.29, .70), .236, .177, 12)
        p.cyl("black", (.93*s, -.29, .70), (.943*s, -.29, .70), .18, 12)
        p.cyl(STEEL, (.94*s, -.29, .70), (.96*s, -.29, .70), .092, 8)
        for i in range(6):
            a = i * tau / 6
            y, z = -.29 + .272*cos(a), .70 + .272*sin(a)
            p.cyl(BRIGHT, (.927*s, y, z), (.947*s, y, z), .028, 6)
        _wire(p, RUST, [(.71*s, -1.2, .20), (.973*s, -.87, .20),
                        (.973*s, .44, .20), (.76*s, .70, .34)], .067)
    for y in (-.52, -.14):
        p.cyl(STEEL, (-.69, y, 1.225), (.69, y, 1.225), .025, 8)


def _shears(m):
    # Feed into the first nip. Interleave the blades along X so each tooth
    # passes a neighbouring disc instead of sweeping through another tooth.
    # The last bank clears the back of the cutters towards the chute.
    assert .222 + .15 < .41 and .097 < .255/2
    for i, y in enumerate((-.70, -.29, .12)):
        spin = 1 if i == 1 else -1
        r = m.part(f"ShredderRoller{i+1}", pivot=(0, y, .70), axis=X,
                   motion=lambda t, s=spin: (O, s * tau * t))
        r.cyl("iron", (-.69, y, .70), (.69, y, .70), .116, 10)
        for j in range(5):
            x = (j-2) * .255 + (.06375 if i==1 else -.06375)
            r.cyl(RIM, (x-.048, y, .70), (x+.048, y, .70), .15, 8)
            for k in range(4):
                a = k*pi/2 + j*.35 + i*pi/4
                r.box(STEEL, (x, y + .175*cos(a), .7 + .175*sin(a)), (.097, .077, .069),
                      rot=(a+.14*spin, 0, 0))
    pos = (.977, .66, .785)
    m.body.cyl("iron", (.69, *pos[1:]), (1.036, *pos[1:]), .059, 8)
    g = m.part("DriveGear", pivot=pos, axis=X, motion=lambda t: (O, 2*tau*t))
    gear_wheel(g, pos, X, 14, .028, .067, .116, spokes=4,
               rim_mat=STEEL, face_mat=RIM, hub_mat="iron")


def _intake(m):
    p = m.body
    p.box(RIM, (.26, -1.5, .176), (1.15, .96, .14), bevel=.028)
    # Steel fork around two feed shafts. The upper journals ride in slots.
    for x in (-.255, .775):
        p.prism("iron", [(x-.041, y, z) for y, z in
                         ((-1.98,.13), (-1.01,.13), (-1.01,1.22), (-1.45,1.04), (-1.98,.35))],
                (.082, 0, 0))
        p.beam(RIM, (x,-1.48,1.02), (x,-.70,1.02), .094, .13)
        p.cyl(RUST, (x-.07,-.92,.995), (x+.07,-.92,.995), .094, 8)
    p.box(GREEN, (.26, -1.12, 1.215), (1.045, .58, .125), bevel=.034)
    _warning(p, .26, -1.448, 1.196, 1.005)
    for x in (-.167, .69):
        for y in (-1.32, -.929):
            p.cyl(STEEL, (x,y,1.27), (x,y,1.295), .027, 6)
    start, end = (.926,-1.36,.219), (.926,-.905,.975)
    p.cyl("iron", start, end, .067, 8)
    # Continuous helical return spring around the inclined shock absorber.
    coil = []
    for i in range(65):
        t, a = i / 64, i*pi/4
        coil.append((.926+.084*cos(a), -1.36+.455*t+.072*sin(a), .219+.756*t-.043*sin(a)))
    p.pipe(PAINT, coil, .026, 5)
    for _, y, z in (start, end):
        p.cyl(RIM, (.785,y,z), (1.034,y,z), .084, 8)
        p.cyl(STEEL, (1.03,y,z), (1.05,y,z), .046, 6)
    p.beam("iron", (.834, -1.88, .24), (.834, -1.232, 1.117), .082, .078)
    # Keep both journals supported as the upper one opens for the next bite.
    for x in (-.255,.775):
        p.box("iron", (x,-1.614,.682), (.081,.324,.622), bevel=.025)
        p.box("black", (x+.046,-1.614,.886), (.018,.216,.274))
    for sign, z, name in ((1,.858,"RecyclerDrum"),(-1,.454,"FeedRoller")):
        def feed(t, side=sign):
            # At the gap both contact surfaces move north (+Y). Between
            # bites the spring-loaded upper drum lifts clear of the scrap.
            lift = .083*max(0.,-cos(tau*t))**2 if side==1 else 0.
            return (0,0,lift), side*tau*t
        y = -1.614
        roll = m.part(name, pivot=(.26,y,z), axis=X, motion=feed)
        roll.cyl("iron",(-.22,y,z),(.74,y,z),.152,12)
        roll.cyl(RIM,(-.319,y,z),(.884,y,z),.087,8)
        roll.cyl(STEEL,(.884,y,z),(.907,y,z),.053,6)
        for i in range(4):
            x = -.091+i*.234
            roll.cyl(STEEL,(x-.098,y,z),(x+.098,y,z),.17,12)
            roll.cyl(RIM,(x-.11,y,z),(x-.097,y,z),.175,12,caps=False)
            for k in range(6):
                a = k*tau/6 + (i%2)*pi/6 + sign*pi/12
                roll.box(BRIGHT if k%3==0 else RIM,
                         (x,y+.173*cos(a),z+.173*sin(a)),(.19,.033,.048),
                         rot=(a+sign*.14,0,0))
    # The swept tooth envelopes clear the bed, each other and the hood.
    radius = .173 + (.033/2)*cos(.14) + (.048/2)*sin(.14) + .002
    assert .454-radius > .246 and .858-.454 > 2*radius
    assert .858+.083+radius < 1.1525
    p.box("black",(.26,-1.281,.463),(.91,.30,.403))
    for x in (-.11,.12,.35,.58):
        p.beam(RIM,(x,-1.428,.632),(x,-1.071,.808),.038,.046)


def _separator(p):
    x, y = -.646, -1.46
    p.cyl("iron", (x,y,0), (x,y,.26), .284, 12)
    p.cyl(RUST, (x,y,.235), (x,y,.942), .325, 12, r2=.358)
    for z in (.31, .875):
        p.cyl(RIM, (x,y,z-.039), (x,y,z+.039), .37, 12)
    dome(p, RIM, (x,y,.936), .346, .22, segs=12, rings=3)
    for i in range(5):
        a = i*tau/5
        p.box("grille", (x+.327*sin(a), y-.327*cos(a), .584), (.301,.046,.376),
              rot=(0,0,a), bevel=.022)
    for dx in (-.112, .112):
        _wire(p, RUST, [(x+dx,y,.46), (x+dx,y-.125,.127), (x+dx,y+.41,.127)], .071)
    p.cyl("iron", (x,y,1.1), (x,y,1.214), .189, 10)
    _wire(p, RIM, [(x,y,1.166), (x,y,1.408), (x,-1.065,1.408), (x,-.812,.809)], .099)
    for j in range(4):
        v = -1.375 + j*.085
        p.cyl(RUST, (x,v,1.408), (x,v+.028,1.408), .114, 8, caps=False)


def _exhaust(m):
    p = m.body
    x, y = .516, 1.378
    def tube(mat, z0, z1, r, end=None):
        p.cyl(mat, (x,y,z0), (x,y,z1), r, 14, r2=end, caps=False)
    p.cyl("iron", (x,y,0), (x,y,.085), .475,14)
    tube(GREEN, .085,.44,.475,.537)
    tube(RIM, .44,.522,.537)
    tube(STEEL, .522,.87,.537,.45)
    tube(RIM, .87,1.177,.45,.26)
    tube("iron", 1.177,1.258,.278)
    tube(RIM, 1.258,2.161,.278,.182)
    tube(YELLOW, 2.161,2.388,.182,.174)
    p.ring(YELLOW, (x,y,2.387), (x,y,2.437), .181,.138,14)
    p.cyl("black", (x,y,2.275), (x,y,2.317), .165,14)
    for i in range(6):
        a = i*tau/6
        p.beam("iron", (x+.289*cos(a), y+.289*sin(a),1.268),
               (x+.202*cos(a), y+.202*sin(a),2.245), .059, .047)
    tube(STEEL, 1.583,1.628,.278)
    for z,radius in ((1.29,.285),(2.139,.208)):
        for i in range(6):
            a = i*tau/6
            p.cyl(STEEL,(x+radius*cos(a),y+radius*sin(a),z),
                  (x+radius*cos(a),y+radius*sin(a),z+.047),.035,6)
    p.cyl("iron", (.945,y,.69), (1.035,y,.69), .183,10)
    p.cyl("grille", (1.032,y,.69), (1.046,y,.69), .141,10)
    p.cyl("iron", (.089,1.408,.74), (.089,1.408,1.014), .099,10)
    dome(m.part("anim_glow_recycler_lamp"), "lamp", (.089,1.408,1.014), .068,.087,8,2)


def _discharge(m):
    p = m.body
    # Short descending apron and motor with vent slots, below a rocking shield.
    x = -.475
    p.box("black", (x,1.495,.32), (.804,.972,.194), rot=(-.225,0,0))
    for i in range(6):
        p.box(STEEL, (x,1.16+i*.142,.508-i*.032), (.741,.077,.036), rot=(-.225,0,0))
    for sx in (-.906, -.044):
        p.prism(RIM, [(sx-.035,y,z) for y,z in
                      ((.68,.157),(1.975,.157),(1.975,.33),(1.479,1.256),(.68,1.256))],
                (.07,0,0))
        p.cyl("iron", (sx-.077,1.844,.264), (sx+.077,1.844,.264), .097, 10)
        p.beam(RIM, (sx,.223,.68), (sx,1.021,1.416), .107, .099)
    p.box(GREEN, (x,1.011,1.073), (.857,.815,.56), bevel=.09)
    p.box("grille", (-.916,1.011,1.092), (.059,.567,.387))
    p.box("black", (-.948,1.244,.553), (.042,.941,.461), bevel=.02)
    for z in (.394,.515,.636):
        p.box(RIM, (-.974,1.239,z), (.045,.87,.058))
    p.cyl("iron", (-.952,.98,.554), (-1.012,.98,.554), .194, 12)
    p.cyl(GREEN, (-1.008,.98,.554), (-1.033,.98,.554), .137, 10)
    p.cyl(RIM, (-1.01,.98,.554), (-1.046,.98,.554), .067, 6)
    for y in (.778, 1.635):
        p.beam("iron", (-.981,y,.33), (-.981,y,.79), .052,.058)
    p.beam(RIM, (-.981,.264,.68), (-.981,.645,1.396), .054,.061)
    p.cyl(STEEL, (-.843,.264,.68), (-1.014,.264,.68), .078,8)
    p.cyl(RIM, (x,.985,1.316), (x,.985,1.384), .134, 10)
    p.cyl(GREEN, (x,.985,1.38), (x,.985,1.42), .094, 10)
    p.cyl(STEEL, (-.983,.649,1.389), (.059,.649,1.389), .067, 8)
    for i in range(4):
        p.box("iron", (-.763,.882+i*.094,1.352), (.165,.045,.028))
    # A hinged discharge flap opens after the intake closes.
    p.cyl(STEEL,(-.935,1.39,1.195),(-.025,1.39,1.195),.056,8)
    hood = m.part("RecyclerPanel", pivot=(x,1.39,1.195), axis=X,
                  motion=lambda t: (O, .48*max(0.,cos(tau*(t-.16)))**2))
    hood.box(GREEN, (x,1.518,1.139), (.807,.33,.15), bevel=.036, rot=(-.31,0,0))
    _warning(hood, x,1.692,1.11,.793)


def _drive(p):
    p.box("iron", (.437,.661,.326), (.557,.45,.448), bevel=.042)
    p.cyl(GREEN, (.023,.66,.785), (.83,.66,.785), .301,12)
    for x in (.08,.404,.741):
        p.cyl(RIM, (x,.66,.785), (x+.056,.66,.785), .316,12)
    p.cyl(STEEL, (-.117,.645,1.319), (-.117,.124,1.319), .087,8)
    # Cable carrier arcs off the drive, over the open hopper.
    for i in range(10):
        t = i / 9
        p.box(RIM, (-.116+.847*t,.132,1.384+.156*sin(pi*t)), (.077,.226,.109),
              rot=(0,-.49*cos(pi*t),0))
    p.beam("iron", (.735,.13,1.40), (.742,.55,.989), .092,.095)
    p.box(YELLOW, (-.274,.121,1.548), (.238,.25,.435), bevel=.046)
    for i in range(3):
        p.box(RUST, (-.274,-.004,1.462+i*.086), (.167,.022,.031))
    for j, mat in enumerate(("rustic_blue", PAINT)):
        _wire(p, mat, [(-.255,.093,1.578), (-.073,.084+j*.068,1.58), (.34,.084+j*.068,1.65),
                       (.64,.084+j*.068,1.58), (.66,.53,1.06)])
        _wire(p, mat, [(-.50,1.063,1.38), (-.795,1.32-j*.161,1.447),
                       (-.899,.61,1.492+j*.048), (-.927,.142,1.07), (-.867,-.118,.84)])
    _wire(p, "rustic_blue", [(-.04,1.312,1.15), (.17,.997,1.224), (.559,1.097,1.224),
                             (.853,1.322,1.054), (.902,1.356,.769)])


def build_recycler():
    m = Model("recycler", seconds=1.2, bake_ao=True)
    _frame(m.body)
    _shears(m)
    _intake(m)
    _separator(m.body)
    _exhaust(m)
    _discharge(m)
    _drive(m.body)
    return m
