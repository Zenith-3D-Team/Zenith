"""Original orbital terminal. All motion uses Zenith's existing named part drivers."""
from math import cos, sin, pi, tau, sqrt, hypot
from forge import Model, X, add, sub, mul, dot, cross, unit, basis

APERTURE = 2.65
FAN = (-3.89,-3.24,1.28)
LIFT = (2.13,-3.47)


def polar(r,a,z):
    return (r*cos(a),r*sin(a),z)


def fastener(p,x,y,z,r):
    # Recessed hex bolt. Only the head and the sides are visible.
    axis=(x,y,z)
    ring=[add(axis,polar(r,i*tau/6,.68*r)) for i in range(6)]
    p.face('steel',ring)
    p.cyl('gunmetal',axis,(x,y,z+.68*r),r,6,caps=False)


def drives(p):
    """Three protective gear cases aligned with the shaft's articulated clamps.

    The pivots belong to the client's shaft. Leave the full swept volume under
    the coaming free for them, including the strip traversed by the doors.
    """
    for k in range(3):
        angle=-.35-k*tau/3
        def loc(r,z,t=0.):
            return add(polar(r,angle,z),polar(t,angle+pi/2,0))
        p.box('black',loc(3.231,1.217),(.54,.77,.123),rot=(0,0,angle))
        # Paired triangular cheek plates carry the cross-shaft.
        for side in (-1,1):
            points=[loc(r,h,side*.254) for r,h in
                    ((2.826,.66),(2.766,1.023),(3.062,1.492),(3.392,1.475),
                     (3.521,.925),(3.395,.852))]
            p.prism('iron',points,polar(.093*side,angle+pi/2,0))
        p.cyl('gunmetal',loc(3.178,1.404,-.39),loc(3.178,1.404,.39),.199,10)
        for t in (-1,1):
            p.cyl('steel',loc(3.178,1.404,t*.38),loc(3.178,1.404,t*.43),.107,6)
        p.beam('black',loc(2.802,.742),loc(3.186,1.405),.471,.319)
        # A forked hydraulic shoe and bright ram in place of a solid painted block.
        for side in (-1,1):
            p.beam('gunmetal',loc(2.719,.944,side*.177),loc(3.042,1.487,side*.177),.088,.104)
        p.cyl('steel',loc(2.719,.947),loc(3.055,1.489),.073,6,caps=False)
        p.beam('gunmetal',loc(3.238,1.394),loc(3.523,.826),.426,.299)
        p.pipe('black',[loc(3.531,.775),loc(3.534,1.223),
                        loc(3.402,1.434),loc(3.27,1.451)],.062,6)


def deck(p):
    """Octagonal concrete foundation. Leave the game shaft completely open."""
    def outer(a,k,z):
        x,y = cos(a),sin(a)
        diagonal = 7.72 if x<0 and y>0 else 8.24
        return polar(k*min(4.46/max(abs(x),abs(y)),diagonal/(abs(x)+abs(y))),a,z)
    sections = [(3.81,.49),(3.71,.64),(3.56,1.04),(3.31,1.24),(3.19,1.24),
                (3.12,1.19),(2.86,1.012),(2.67,.68),(2.64,.428),(2.625,.335)]
    mats = ['black','iron','deck','iron','gunmetal','rustic_steel','iron','black','black']
    for i in range(40):
        a,b = tau*i/40,tau*(i+1)/40
        aa,bb = outer(a,.984,.49),outer(b,.984,.49)
        p.face('deck',[polar(3.81,a,.49),aa,bb,polar(3.81,b,.49)])
        p.face('gunmetal',[outer(a,1,.398),outer(b,1,.398),bb,aa])
        p.face('black',[outer(a,1,0),outer(b,1,0),outer(b,1,.398),outer(a,1,.398)])
        for j,mat in enumerate(mats):
            r,z = sections[j]
            s,t = sections[j+1]
            edge = .005 if j in (2,5,6) and i%2==0 else 0
            if edge:
                p.face('black',[polar(r,a,z),polar(r,a+edge,z),polar(s,a+edge,t),polar(s,a,t)])
            p.face(mat,[polar(r,a+edge,z),polar(r,b,z),polar(s,b,t),polar(s,a+edge,t)],
                   [(0,1),(1,1),(1,0),(0,0)])
    for i in range(10):
        a=tau*(i+.5)/10
        # Hooded warning lamps on the sloped side, clear of the door sweep.
        p.cyl('iron',polar(2.73,a,.707),polar(2.634,a,.765),.071,6,caps=False)
        p.cyl('signal_red',polar(2.65,a,.75),polar(2.626,a,.769),.042,6)
    # Leave the full 0.14 drop path under each sliding door clear.
    for i in range(40):
        a,b=tau*i/40,tau*(i+1)/40
        p.face('black',[polar(2.734,b,.010),polar(2.734,a,.010),
                        polar(2.734,a,.507),polar(2.734,b,.507)])


def paint_leaf(p, top):
    """Clip stripes to the half-disc. Sharp at close range on a small atlas."""
    def cut(loop, boundary, sign):
        pts=[]
        for i,b in enumerate(loop):
            a=loop[i-1]
            d=sign*(a[0]+a[1]-boundary)
            e=sign*(b[0]+b[1]-boundary)
            if (d<0)!=(e<0):
                pts.append(add(a,mul(sub(b,a),d/(d-e))))
            if e>=0:
                pts.append(b)
        return pts
    pitch=.516
    # Each band spans a range of x+y. Cover every clipped corner of the aperture.
    for k in range(-8,8):
        lo=k*pitch+.11
        pts=cut(cut(top,lo,1),lo+pitch,-1)
        if len(pts)>2:
            uv=[(.5+(x-y)/7.6,(x+y-lo)/pitch) for x,y,z in pts]
            p.face('gate' if k%2 else 'black',pts,uv)


def hatches(m):
    """Interlocking doors. Clip the painted face to both sides of a shared dogleg seam."""
    # Knots on the 40-sided circular rim avoid sliver triangles at the stripe cuts.
    arc=[polar(APERTURE,-pi/2+pi*i/20,.178) for i in range(21)]
    seam=[(0,0.),(3,-.14),(8,-.14),(9,.205),(11,.205),(12,-.14),(17,-.14),(20,0.)]
    for side,suffix in ((1,'e'),(-1,'w')):
        p=m.part('anim_door_silo_'+suffix)
        rim=[(side*x,y,z) for x,y,z in arc]
        for (i,x0),(j,x1) in zip(seam,seam[1:]):
            y0,y1=arc[i][1],arc[j][1]
            top=rim[i:j+1]
            if j<20:
                top.append((x1,y1,.178))
            if i>0:
                top.append((x0,y0,.178))
            top=top[::side]
            paint_leaf(p,top)
            p.face('black',[(x,y,.150) for x,y,z in top[::-1]])
            p.face('black',[(x0,y0,.15),(x0,y0,.178),(x1,y1,.178),(x1,y1,.15)][::side])
            # Raised steel lip. Pull both ends back so the runners stay inside the sill.
            lo=max(y0,-2.58)
            hi=min(y1,2.58)
            lip=[(x0+(x1-x0)*(y-y0)/(y1-y0)+side*d,y,.15)
                 for y,d in ((lo,.003),(lo,.089),(hi,.089),(hi,.003))]
            p.prism('iron',lip,(0,0,.148))
        for a,b in zip(rim,rim[1:]):
            p.face('iron',[(a[0],a[1],.15),(b[0],b[1],.15),b,a][::side])
        for y in (-1.98,-1.10,-.39,.39,1.10,1.98):
            end = sqrt(2.62**2-(abs(y)+.077)**2)
            offset=.205 if abs(y)<.415 else -.14
            start=.081+side*offset
            p.box('black',(side*(end+start)/2,y,.219),(end-start,.138,.091))
            p.box('gunmetal',(side*(end+start)/2,y,.268),(end-start,.089,.019))
            fastener(p,side*.23+offset,y,.276,.037)
        for x in (.86,1.69):
            end=sqrt(2.593**2-x*x)
            p.box('iron',(side*x,0,.193),(.065,end*2,.040))
        p.box('black',(side*.24+.205,0,.208),(.276,.52,.077),.018)
        p.box('iron',(side*2.29,0,.213),(.343,.57,.081),.018)
        for k in (-1,1):
            pts=[(.205+side*.233,k*.121,.241),(.205+side*.47,k*.121,.267),
                 (side*.91,k*.213,.269),(side*1.34,k*.151,.274),
                 (side*1.75,k*.112,.269),(side*2.24,k*.174,.248)]
            p.pipe(('red' if side<0 else 'green') if k==1 else 'black',pts,.039,5)
        p.box('steel',(side*1.34,0,.287),(.086,.457,.054))


def trunk(p,points,r,material='conduit',n=10):
    """Swept ribbed duct with fixed end collars and a transported cross section."""
    centers=[]
    for i in range(len(points)-1):
        a,b=points[i],points[i+1]
        prev=points[max(i-1,0)]
        nxt=points[min(i+2,len(points)-1)]
        for j in range(2):
            t=j/2
            centers.append(tuple(.5*(2*y+(-x+z)*t+(2*x-5*y+4*z-w)*t*t+
                                      (-x+3*y-3*z+w)*t**3) for x,y,z,w in zip(prev,a,b,nxt)))
    centers.append(points[-1])
    u,v=basis(unit(sub(centers[1],centers[0])))
    for i,c in enumerate(centers):
        d=unit(sub(centers[min(i+1,len(centers)-1)],centers[max(i-1,0)]))
        u=unit(sub(u,mul(d,dot(d,u))))
        v=cross(d,u)
        normals=[add(mul(u,cos(j*tau/n)),mul(v,sin(j*tau/n))) for j in range(n)]
        ring=[add(c,mul(q,r)) for q in normals]
        if i:
            for j in range(n):
                p.face(material,[last[j-1],last[j],ring[j],ring[j-1]],
                       [((j-1)%5/5,0),((1+(j-1)%5)/5,0),((1+(j-1)%5)/5,.5),((j-1)%5/5,.5)],
                       [old[j-1],old[j],normals[j],normals[j-1]])
        last,old=ring,normals
    for c,k in ((points[0],1),(points[-1],-2)):
        d=unit(sub(points[k],c))
        p.cyl('iron',add(c,mul(d,-.043)),add(c,mul(d,.135)),r*1.18,10)
        p.cyl('steel',add(c,mul(d,.098)),add(c,mul(d,.146)),r*1.19,10,caps=False)


def compressor(m):
    """Shared intake, shaft and impeller axis for the native fan cycle."""
    p=m.body
    x,y,z=FAN
    def axis(a):
        return (a,y,z)
    for a in (-3.64,-2.51):
        p.box('black',(a,y,.624),(.235,1.54,.29),.033)
        p.box('iron',(a,y,.727),(.205,1.026,.283))
    p.cyl('gunmetal',axis(-3.68),axis(-2.25),.689,18,r2=.47)
    p.cyl('olive',axis(-3.17),axis(-2.64),.661,18,r2=.58,caps=False)
    p.ring('iron',axis(-4.063),axis(-3.659),.766,.659,20)
    p.ring('rustic_steel',axis(-4.085),axis(-4.025),.775,.652,20)
    p.cyl('black',axis(-3.74),axis(-3.659),.655,18)
    p.cyl('steel',axis(-3.89),axis(-3.702),.118,10)
    for t,r in ((-3.56,.713),(-3.21,.687),(-2.66,.597)):
        p.cyl('black',axis(t-.047),axis(t+.041),r,16,caps=False)
    p.box('olive',(-2.041,-3.63,1.04),(.83,1.075,1.052),.074)
    p.box('vent',(-2.022,-4.174,1.01),(.623,.048,.577))
    p.box('iron',(-2.043,-3.661,1.563),(.64,.756,.067),.022)
    p.cyl('black',(-2.05,-3.7,1.583),(-2.05,-3.7,1.655),.208,10)
    f=m.part('anim_fan_silo',FAN,axis=X)
    f.cyl('black',axis(-3.982),axis(-3.786),.205,12)
    f.cyl('steel',axis(-4.016),axis(-3.958),.123,10,r2=.18)
    for i in range(10):
        a=i*tau/10
        blade=[(x+dx,y+r*cos(a+u),z+r*sin(a+u)) for dx,r,u in (
            (-.044,.177,0),(-.044,.613,.14),(.031,.634,.44),(.031,.177,.32))]
        f.prism('collar',blade,(.028,0,0))


def service_lift(m):
    """Recessed guide sleeve. The stem always stays captured at full extension."""
    p=m.body
    x,y=LIFT
    def axis(z):
        return (x,y,z)
    p.ring('iron',axis(.48),axis(1.208),.583,.426,18)
    p.ring('rustic_steel',axis(1.18),axis(1.261),.613,.425,18)
    p.ring('black',axis(.54),axis(1.222),.428,.368,16)
    f=m.part('anim_lift_silo',axis(1.29))
    # The rising plug uncovers a louvred relief band, then seals on its shoulder.
    f.cyl('gunmetal',axis(.159),axis(.512),.334,16)
    f.cyl('vent',axis(.501),axis(1.204),.332,16,caps=False)
    f.cyl('gunmetal',axis(1.196),axis(1.345),.334,16)
    for j in range(4):
        a=tau*j/4
        f.box('steel',(x+.333*cos(a),y+.333*sin(a),.852),(.026,.062,.71),rot=(0,0,a))
    f.cyl('olive',axis(1.265),axis(1.463),.456,16,r2=.412)
    f.cyl('iron',axis(1.459),axis(1.532),.368,16)
    f.box('deck',(x,y,1.547),(.42,.41,.056),.02)
    # The control cabinet feeds the vent via two short lateral connections.
    p.box('black',(3.473,-3.389,.68),(1.18,1.47,.38),.066)
    p.box('olive',(3.503,-3.41,1.35),(1.054,1.265,1.39),.11)
    p.box('vent',(3.49,-4.043,1.31),(.716,.07,.856))
    for sx in (-1,1):
        p.box('gunmetal',(3.50+.43*sx,-3.44,1.99),(.095,1.28,.14))
    p.box('deck',(3.49,-3.38,2.067),(.677,.955,.066))
    p.box('black',(3.49,-3.40,2.096),(.463,.63,.047))
    p.cyl('steel',(3.51,-3.45,2.11),(3.51,-3.45,2.223),.178,10)
    # Closed low-level feed lines from the actuator block to the sleeve.
    for k in (-1,1):
        p.pipe('oxide',[(3.14,y+.26*k,.936),(2.853,y+.26*k,.936),
                      (2.698,y+.163*k,.879),(2.575,y+.122*k,.879)],.068,7)


def service_bay(p):
    # Northern fan housing, motor end bell and return manifold.
    p.box('black',(2.077,3.44,.693),(1.84,1.462,.435),.076)
    p.cyl('iron',(1.25,3.48,1.36),(2.885,3.48,1.36),.61,16)
    p.cyl('rustic_steel',(1.52,3.48,1.36),(2.43,3.48,1.36),.644,16,caps=False)
    for x in (1.35,2.47):
        p.cyl('gunmetal',(x,3.48,1.36),(x+.093,3.48,1.36),.687,16)
    p.cyl('oxide',(2.743,3.48,1.36),(3.142,3.48,1.36),.39,12)
    p.cyl('black',(1.937,3.48,1.85),(1.937,3.48,2.127),.371,12)
    p.cyl('steel',(1.937,3.48,2.089),(1.937,3.48,2.178),.391,12)
    p.box('vessel',(3.58,3.49,1.206),(1.227,1.297,1.469),.104)
    p.box('vent',(3.58,2.836,1.209),(.814,.043,.778))
    p.cyl('black',(3.58,3.49,1.93),(3.58,3.49,1.966),.387,14)
    p.ring('steel',(3.58,3.49,1.951),(3.58,3.49,2.04),.405,.322,16)
    for t in (-1,1):
        p.pipe('gunmetal',[(1.77,3.076,1.411+t*.19),(1.77,2.747,1.411+t*.19),
                  (2.019,2.511,1.411+t*.19),(2.501,2.511,1.411+t*.19),
                  (2.851,2.871,1.411+t*.19),(3.078,3.094,1.411+t*.19)],.076,7)
    # West service pit. Recessed vent, maintenance tread and red cable pair.
    p.box('black',(-2.716,3.321,.642),(1.515,1.512,.312),.083)
    p.box('vent',(-2.684,3.348,.798),(1.291,1.125,.058))
    for i in range(5):
        p.box('gunmetal',(-2.68,2.924+.213*i,.851),(1.285,.066,.071))
    p.box('iron',(-3.789,2.169,.806),(.965,1.328,.692),.071)
    p.cyl('gunmetal',(-3.789,2.213,1.022),(-3.789,2.213,1.563),.392,12)
    p.cyl('oxide',(-3.789,2.213,1.547),(-3.789,2.213,1.624),.354,12)
    p.cyl('deck',(-3.789,2.213,1.613),(-3.789,2.213,1.741),.281,10)
    for j in (0,.116):
        p.pipe('red',[(-4.112,2.17,1.2+j),(-4.282,2.42,1.36+j),
                (-4.199,2.868,1.266+j),(-3.93,3.027,1.215+j),
                (-3.272,3.273,.751+j),(-3.16,3.31,.718)],.043,6)


def plumbing(p):
    # Supported return lines along both sides. Each starts and ends in a housing.
    for i in range(3):
        x=-4.185+.181*i
        p.pipe(('gunmetal','oxide','steel')[i],[(x,1.703,.812),(x,.891,.814),
               (x,-1.291,.814),(x+.17,-1.928,.923),(x+.714,-2.553,1.169),
               (x+.834,-2.80,1.26)],.077,7)
    for y in (-1.28,.256,1.229):
        p.box('black',(-4.018,y,.633),(.646,.125,.286))
        p.box('iron',(-4.018,y,.909),(.641,.118,.072))
    for i in range(2):
        x=4.17-.243*i
        p.pipe(('gunmetal','oxide')[i],[(3.894,3.068,1.331+i*.221),(x,2.56,1.324+i*.213),
            (x,1.92,.951),(x,-1.643,.951),(x-.12,-2.274,1.31),(x-.32,-2.911,1.46)],.094,8)
        for y in (-1.41,-.3,1.09):
            p.cyl('iron',(x,y-.064,.951),(x,y+.064,.951),.129,8)
    for y in (-1.41,1.09):
        p.box('black',(4.062,y,.683),(.539,.122,.42))
    # Northern heat exchanger and corrugated duct, tied into the lip.
    p.box('iron',(-1.319,3.863,.7),(1.146,.855,.45),.043)
    p.cyl('olive',(-1.287,3.854,.892),(-1.287,3.854,1.126),.402,12)
    p.cyl('iron',(.317,3.076,1.032),(.317,3.076,1.376),.354,12)
    trunk(p,[(-1.287,3.854,1.109),(-1.247,3.801,1.762),(-.817,3.666,2.043),
             (-.077,3.34,1.969),(.269,3.137,1.75),(.317,3.076,1.338)],.261)
    p.pipe('gunmetal',[(-1.626,4.004,.727),(-1.978,4.008,.732),(-2.829,4.004,.751),
            (-3.456,3.761,.872),(-3.729,3.468,.92),(-3.757,2.509,1.247)],.105,8)
    p.pipe('iron',[(-.914,4.061,.817),(.773,4.061,.819),
                   (1.188,3.879,1.148),(1.469,3.845,1.242)],.145,8)
    # Southern loop over the rim with strain relief and a separate control lead.
    p.cyl('iron',(-.972,-3.066,1.038),(-.972,-3.066,1.382),.273,10)
    trunk(p,[(-2.05,-3.70,1.631),(-1.795,-3.58,2.013),
             (-1.313,-3.314,2.096),(-1.053,-3.096,1.821),(-.972,-3.066,1.329)],.183)
    p.cyl('iron',(1.122,-3.023,1.021),(1.122,-3.023,1.328),.289,12)
    trunk(p,[(3.319,-2.981,1.728),(3.105,-2.615,1.873),(2.518,-2.482,1.919),
             (1.74,-2.686,1.7),(1.122,-3.023,1.261)],.179,n=8)
    p.pipe('gunmetal',[(-1.747,-3.805,1.101),(-1.24,-4.032,.822),(.91,-4.032,.822),
            (1.624,-3.672,.98)],.122,9)
    for x in (-.87,.68):
        p.box('iron',(x,-4.034,.625),(.136,.32,.281))
        p.cyl('steel',(x-.062,-4.032,.822),(x+.062,-4.032,.822),.144,9)
    p.pipe('red',[(-1.688,-3.739,1.268),(-1.01,-3.776,1.339),(-.53,-3.776,1.113),
                   (.295,-3.878,1.164),(1.37,-3.678,1.059),(1.697,-3.589,1.03)],.051,6)


def feed_lines(p):
    """Booster plumbing and tie-downs above the clamp drives and compressor."""
    # The scavenge duct crosses the apron under the elbow of the larger hose.
    trunk(p,[(-1.79,-3.64,1.39),(-1.24,-3.66,1.58),(-.67,-3.58,1.35),
             (.39,-3.46,1.47),(.66,-3.21,1.79),(1.11,-3.04,1.52)],.107,n=7)
    # Pressure regulator on the compressor can. Route the elbow above the lip of the fan.
    p.cyl('iron',(-3.15,-3.21,1.79),(-3.15,-3.21,2.009),.197,10)
    p.pipe('gunmetal',[(-3.15,-3.21,1.99),(-3.15,-3.21,2.19),
            (-3.02,-3.37,2.25),(-2.55,-3.55,2.22),(-2.32,-3.63,1.94),
            (-2.32,-3.63,1.49)],.094,8)
    p.cyl('steel',(-2.32,-3.63,1.55),(-2.32,-3.63,1.70),.122,8,caps=False)
    # Metallic supply and return pairs feed the western gearbox and the rear tank.
    for q in (-1,1):
        p.pipe('gunmetal',[(-3.77,.12+q*.12,.76),(-3.63,.12+q*.12,1.27),
            (-3.29,-.29+q*.13,1.42),(-3.13,-1.03+q*.11,1.42),
            (-2.80,-1.80+q*.09,1.32),(-2.36,-2.029+q*.11,1.20)],.073,6)
        p.pipe('iron',[(2.46+q*.12,3.43,1.59),(2.46+q*.12,3.28-q*.086,2.088),
            (2.27+q*.096,3.011-q*.091,2.137),(1.79+q*.092,2.655-q*.091,1.74),
            (1.52+q*.115,2.753,1.15)],.079,6)
    for x,y,h in ((-3.214,-.68,1.429),(1.52,2.753,1.32)):
        p.box('steel',(x,y,h),(.474,.089,.121))
    # Strapped starter and auxiliary lead down the outer face of the service cabinet.
    for x in (3.242,3.758):
        p.box('rustic_steel',(x,-4.086,1.35),(.078,.086,1.41))
        p.box('steel',(x,-3.922,2.041),(.078,.351,.088))
    for z in (.99,1.31,1.63):
        p.box('gunmetal',(3.50,-4.088,z),(.47,.052,.066))
    p.pipe('red',[(3.409,-3.54,2.142),(3.035,-3.345,2.148),
                  (2.899,-3.168,1.862),(3.022,-3.065,1.414)],.041,5)
    for x,y in ((3.95,3.93),(3.20,3.93),(3.15,3.063),(3.95,3.063)):
        fastener(p,x,y,1.934,.062)


def build():
    m=Model('rocket-silo',seconds=4.25,bake_ao=True)
    deck(m.body)
    drives(m.body)
    hatches(m)
    compressor(m)
    service_lift(m)
    service_bay(m.body)
    plumbing(m.body)
    feed_lines(m.body)
    return m


def validate():
    # z height of the lowest point of the moving stem at full extension.
    overlap=1.222-(.159+.9)
    clearance=.659*cos(pi/20)-.634
    guide=.368*cos(pi/16)-hypot(.346,.031)
    assert overlap>.15 and clearance>.016 and guide>.013
    return {'fan_radial_margin':clearance,'lift_minimum_overlap':overlap,'guide_margin':guide,
            'door_time':4.25,'nominal_radius':APERTURE}
