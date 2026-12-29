"""Tier one uses the common geared press in a low, unpainted riveted skirt."""
from math import hypot, pi

import assemblers
from forge import Model


def shell(p):
    """Flared armored skirt over a dark plinth. The two corner shoulders step up."""
    def outline(r, corner):
        return [(r,-corner), (r,corner), (corner,r), (-corner,r),
                (-r,corner), (-r,-corner), (-corner,-r), (corner,-r)]

    lo, hi = outline(1.407, 1.09), outline(1.185, .936)
    # A narrow foot at each end exposes the six replaceable apron shoes.
    lo = [(x, max(-1.335, min(1.335, y))) for x, y in lo]
    p.prism("black", [(x, y, 0) for x, y in lo], (0, 0, .142))
    p.box("iron", (0, 0, .247), (2.175, 2.175, .218))
    for i in range(8):
        j = (i+1) % 8
        a, b = lo[i], lo[j]
        c, d = hi[i], hi[j]
        def at(u, v):
            return tuple((1-v)*((1-u)*a[k]+u*b[k])+v*((1-u)*c[k]+u*d[k])
                         for k in (0,1)) + (.142+v*.821,)
        dx, dy = b[0]-a[0], b[1]-a[1]
        length = hypot(dx, dy)
        nx, ny = dy/length, -dx/length
        slope = ((a[0]-c[0])*nx + (a[1]-c[1])*ny) / .821
        p.prism("iron", [at(0.,0.), at(1.,0.), at(1.,1.), at(0.,1.)],
                (-.074*nx, -.074*ny, -.074*slope))
        panels = 1 if i%2 else 4
        # Rivet pairs on the clipped corners. The service ladder sits on the SE one.
        bolts = [] if i == 7 else [(.24,.77), (.76,.285)]
        if panels == 4:
            bolts = [(u,v) for u in (.154,.846) for v in (.254,.792)]
            for j in range(1,4):
                ends = []
                for t in (.107,.945):
                    x,y,z = at(j/panels, t)
                    ends.append((x+.051*nx, y+.051*ny, z))
                p.beam("iron" if j%2 else "brown", *ends, .051, .038)
        for k in range(panels):
            left, right = (k+.024)/panels, (k+.976)/panels
            pts = [at(left,.15), at(right,.15), at(right,.895), at(left,.895)]
            color = "charcoal" if i%2 or (i in (0,4) and k == 3) else "rustic_steel"
            if k%2:
                pts = pts[2:] + pts[:2]
            p.prism(color, pts, (.045*nx,.045*ny,.045*slope))
            for u, v in bolts:
                assemblers.fastener(p, at((k+u)/panels, v), (nx,ny,slope))
        p.beam("iron" if i%2 else "brown", at(0,.98), at(1,.98), .084, .08)
        p.beam("rust_smooth" if i%2 else "rustic_steel", at(0,.08), at(1,.08), .064, .045)


def _equipment(p):
    # The first tier has a shallow, lidded rear contactor, two exposed
    # supply tubes and a short brass guide instead of the chain cover.
    p.box("iron", (0,.700,.467), (2.09,.77,.25), .031)
    p.box("grille", (.076,-.570,.377), (1.67,.96,.032))
    p.box("rustic_steel", (-.172,.707,1.398), (.622,.51,.121), .046)
    p.box("rustic_brass", (-.172,.704,1.456), (.327,.308,.041), .016)
    for x in (-.392,.048):
        for y in (.56,.847):
            p.cyl("iron", (x,y,1.453), (x,y,1.482), .027, 6)
    for z in (1.072,1.219):
        p.cyl("rustic_copper", (.12,.712,z), (.912,.712,z), .046, 8)
        for x in (.225,.696):
            p.cyl("rustic_brass", (x-.033,.712,z), (x+.033,.712,z), .077, 8)
    # Machined rails and the removable strainer on the right side of the bed.
    for y in (.393,.478):
        p.cyl("rustic_steel", (.162,y,1.026), (.878,y,1.026), .042, 8)
    p.box("rustic_drive_case", (.851,.385,1.037), (.22,.36,.35), .035)
    p.box("grille", (.851,.392,1.219), (.137,.249,.019))
    p.pipe("rustic_copper", [(.851,.271,1.086), (.906,.159,1.086),
                             (.906,-.276,1.086), (.88,-.412,1.135)], .036, 8)
    # A banded return pipe links the oil strainer to the right hand cylinder.
    p.pipe("rustic_brass", [(.851,.330,1.133), (.728,.303,1.184),
                            (.693,.258,1.186), (.648,.156,1.202)], .042, 8)
    for x in (.173,.832):
        for y in (.393,.478):
            p.cyl("rustic_brass", (x-.024,y,1.026), (x+.024,y,1.026), .054, 8)
    # Individual shoes under the riveted apron and a three-rung step.
    for i in range(6):
        p.box("rustic_drive_case", (-.904+i*.362,-1.327,.078), (.336,.127,.156))
    for i in range(3):
        x = 1.246-i*.048
        p.box("rustic_steel", (x,-x,.348+i*.208), (.278,.078,.043), rot=(0,0,pi/4))


def build():
    m = Model("assembling-machine-1", seconds=assemblers.DURATION)
    shell(m.body)
    _equipment(m.body)
    assemblers.fit_mechanism(m, 1, "rustic_steel")
    return m


def validate():
    return assemblers.validate()
