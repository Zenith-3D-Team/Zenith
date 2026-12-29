"""Nauvis Wilds. Generate tapered branch networks, buttresses and clusters of foliage.

Godot space (+Y up). Cards use Zenith's crown shader and LOD ABI, including a seed
per spray. Only volume, growth and contact influence the tints, never sun direction.
"""
from math import cos, sin, tau
from random import Random
from zlib import crc32

import numpy as np
from scipy.spatial import ConvexHull

# Height, trunk radius, crown spread radius, lowest bough (fraction of height),
# number of canopy lobes, foliage and bark in sRGB. Match the middle tones
# of each crown under daylight, leaving room for PBR highlights. The near
# sprays and distant lobes both inherit this palette before per-tree tints.
SPECIES = {
    "tree-01": (6.7, .265, 1.22, .18, 8, "43682c", "776d63"),
    "tree-02": (6.8, .28, 1.4, .21, 18, "565c1f", "81775f"),
    "tree-03": (6.2, .365, 1.88, .40, 14, "837232", "997855"),
    "tree-04": (6.8, .32, 1.45, .33, 17, "3f5f39", "807660"),
    "tree-05": (5.5, .218, 1.72, .32, 18, "576520", "786f60"),
    "tree-06": (4.5, .236, 1.01, .28, 12, "89843f", "a18770"),
    "tree-07": (6.2, .293, 1.91, .29, 18, "6b5c20", "82735f"),
    "tree-08": (6.0, .30, 1.86, .45, 16, "5d681e", "aea283"),
    "tree-09": (7.9, .64, 2.46, .46, 21, "7d5217", "7a6645"),
    "tree-plant": (6.0, .216, 1.45, .28, 15, "62834e", "a69685"),
}
TINTS = {"tree-02-red": "68371b", "tree-06-brown": "936c38",
         "tree-08-red": "653826", "tree-08-brown": "6b4d1d",
         "tree-09-red": "79321f", "tree-09-brown": "784320"}
DRY = {"dead-dry-hairy-tree": (.78, .18, "918d86"), "dead-grey-trunk": (3.07, .33, "9e9e8f"),
       "dead-tree-desert": (4.25, .185, "d6c7b0"), "dry-hairy-tree": (5.18, .172, "c7bfbb"),
       "dry-tree": (1.78, .162, "afa083")}
TREE_NAMES = (*SPECIES, *TINTS, *DRY)
UP = np.array([0., 1., 0.])
EAST = np.array([1., 0., 0.])
GOLDEN = 2.39996323


def rgb(code):
    return np.array(tuple(bytes.fromhex(code)), dtype=float) / 255.


def unit(a):
    return a / max(np.linalg.norm(a), 1e-9)


def ray(angle):
    return np.array([cos(angle), 0., sin(angle)])


class Tree:
    """Collect a single bark surface and, where present, one foliage surface."""

    def __init__(self, name):
        species = name.rsplit("-", 1)[0] if name in TINTS else name
        self.kind = species
        self.rng = Random(crc32(species.encode("ascii")))
        self.wood, self.leaves = [], []
        if name in DRY:
            self.h, self.r, bark = DRY[name]
            self.bark = rgb(bark)
            self.deadwood()
            # Preserve the small broken shapes even when a fork reaches high.
            top = max(p[1] for tri in self.wood for p, *_ in tri)
            sy = min(1., self.h/top)
            if sy < 1.:
                self.wood = [[(p * (1., sy, 1.), unit(n / (1., sy, 1.)), *rest)
                              for p, n, *rest in tri] for tri in self.wood]
            return
        self.h, self.r, self.width, self.low, self.count, colour, bark = SPECIES[species]
        self.bark = rgb(bark)
        self.green = rgb(TINTS.get(name, colour))
        self.grow()
        self.canopy()

    def limb(self, points, radii, n, *, fluted=False, broken=False):
        """Parallel-transport a tapered, ridged cross section. UV follows the
        length of the limb even where a root turns back along the ground."""
        rng = self.rng
        pts = np.asarray(points)
        steps = np.diff(pts, axis=0)
        lengths = np.linalg.norm(steps, axis=1)
        axes = steps / lengths[:, None]
        path = np.r_[0., np.cumsum(lengths)]
        u0, v0, phase = rng.random(), rng.random(), rng.random() * tau
        reps = max(1, round(radii[0] * tau * .71))
        base = self.bark * rng.uniform(.88, 1.04)
        side = EAST
        rings = []
        for i, (p, radius) in enumerate(zip(pts, radii)):
            axis = unit(axes[max(i-1, 0)] + axes[min(i, len(axes)-1)])
            if abs(axis @ side) > .995:
                side = UP if abs(axis[1]) < .9 else EAST
            side = unit(side - axis * (side @ axis))
            across = np.cross(axis, side)
            ring = []
            for j in range(n):
                a = tau * j / n + phase + .065 * path[i]
                ridge = cos(3 * a - .45 * path[i])
                flute = (.19 if self.kind == "tree-09" else .11) if fluted else .036
                d = side * cos(a) + across * sin(a)
                q = p + d * radius * (1. + flute * ridge + rng.uniform(-.043, .043))
                if broken and i == len(pts) - 1:
                    q += axis * radius * rng.uniform(-.35, .97)
                v = v0 - path[i] / 1.32
                taper = (radii[max(0, i-1)] - radii[min(len(pts)-1, i+1)])
                slope = taper / (path[min(len(pts)-1, i+1)] - path[max(0, i-1)])
                normal = unit(d + axis * min(slope, .66))
                contact = np.clip(.69 + 1.08 * q[1], .58, 1.)
                tone = base * (.95 + .5 * flute * ridge) * (.79 + .21 * contact)
                ring.append((q, normal, (u0 + reps * j/n, v), tone, contact, phase / tau))
            q, normal, (u, v), *attr = ring[0]
            ring.append((q, normal, (u + reps, v), *attr))
            rings.append(ring)
        # The uprooted trunk exposes its basal cut. All other bases are buried in
        # the soil or their parent limb.
        if self.kind == "dead-dry-hairy-tree" and fluted:
            basal = [(q, -axes[0], (.5 + cos(tau*j/n)*.4, .5 + sin(tau*j/n)*.4),
                      base*.73, .81, .5) for j, (q, *_) in enumerate(rings[0])]
            core = (pts[0], -axes[0], (.5, .5), base*.48, .66, .5)
            self.wood.extend((core, basal[j+1], basal[j]) for j in range(n))
        for first, second in zip(rings, rings[1:]):
            for j in range(n):
                self.wood.append((first[j], first[j+1], second[j]))
                self.wood.append((first[j+1], second[j+1], second[j]))
        # Cut ends of snapped trunks have a recessed, splintered centre.
        if broken or radii[-1] > .025:
            centre = pts[-1] - axis * radii[-1] * (.4 if broken else 0.)
            core = (centre, axis, (.5, .5), base * .59, .71, .5)
            cap = [(q, axis, (.5 + cos(tau*j/n)*.4, .5 + sin(tau*j/n)*.4),
                    base * 1.16, .94, .5) for j, (q, *_) in enumerate(rings[-1])]
            self.wood.extend((core, cap[j], cap[j+1]) for j in range(n))

    def roots(self, count):
        r = self.r
        tall = self.kind == "tree-06"
        for i in range(count):
            a = tau * i/count + self.rng.uniform(-.28, .28)
            d, s = ray(a), ray(a + 1.57)
            span = self.rng.uniform(.7, 1.) * min(1.36, r * 2.48 + .24)
            curl = s * self.rng.uniform(-.18, .18)
            rise = .97 if tall else min(1.25, r * 2.35)
            self.limb([UP * rise + d * r*.41, UP * rise*.39 + d * span*.41,
                       UP * .082 + d * span*.76 + curl, d * span + curl*.88 - UP * .083],
                      [r*.54, r*.52, r*.29, .018], 5 if r > .25 else 4)

    def spray(self, p, normal, facing, size, stretch, colour, ao, spin):
        """A planar parallelogram, preserving the UV centre for native LOD sampling."""
        side = unit(np.cross(facing, EAST if abs(facing[1]) > .95 else UP))
        vertical = np.cross(facing, side)
        a = (cos(spin) * side + sin(spin) * vertical) * size * .5
        b = (cos(spin) * vertical - sin(spin) * side) * size * .5 * stretch
        seed = self.rng.random()
        vertices = [(p + a*x + b*y, normal, (x*.5+.5, .5-y*.5),
                     colour * (.96 + .04*y), ao, seed)
                    for x, y in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
        self.leaves.extend(((vertices[0], vertices[1], vertices[2]),
                            (vertices[2], vertices[3], vertices[0])))

    def cluster(self, centre, rad, outward, sprays, flat):
        """Broken, layered baskets of leaves, with darker interiors and new growth on the tips."""
        rng = self.rng
        colour = self.green * rng.uniform(.87, 1.07)
        phase = rng.uniform(0., tau)
        for j in range(sprays):
            a = j * GOLDEN + phase + rng.uniform(-.26, .26)
            y = rng.uniform(-.82, 1.)
            d = unit(ray(a) * (1. - y*y)**.5 + UP*y + outward*.20)
            f = rng.uniform(.28, 1.02)
            p = centre + d * rad * f * (1., flat, 1.)
            # Smooth volume normals prevent individual planes flashing in the sun.
            normal = unit(.53*d + outward*.32 + UP*.44)
            facing = unit(d + ray(a+1.57)*rng.uniform(-.57, .57) + UP*rng.uniform(-.45, .5))
            k = np.clip(.53 + .39*f + .13*d[1] + .10*outward@d, .55, 1.1)
            warm = rng.uniform(-.09, .12)
            tone = colour * (1.+warm, 1., 1.-warm) * k
            self.spray(p, normal, facing, rad*rng.uniform(.94, 1.34), rng.uniform(.84, 1.35),
                       tone, min(1., .62+.4*f), rng.uniform(0, tau))

    def canopy(self):
        """Fit the solid interior to the actual sprays, including hanging and needle foliage.

        The loader separates UV -1 geometry from the visible leaf cards. Only
        distant forest batches use these overlapping lobes and folded sprays.
        """
        cards = self.leaves[::2]  # first triangle of each parallelogram
        points = np.array([(a[0]+c[0])*.5 for a, _, c in cards])
        tones = np.array([(a[3]+c[3])*.5 for a, _, c in cards])
        sizes = np.array([np.linalg.norm(a[0]-c[0]) for a, _, c in cards])
        # Sample the full crown, including the drooping sprays of the willow.
        count = max(21, min(41, round(self.width*18)))
        centres = [points[points[:, 1].argmax()]]
        core = 5 if self.kind in ("tree-01", "tree-09") else 4
        for _ in range(1, count):
            dist = np.square(points[:, None] - centres).sum(axis=2).min(axis=1)
            centres.append(points[dist.argmax()])
        # A dark interior stops gaps when the far batch culls back faces.
        group = np.square(points[:, None] - centres[:core]).sum(axis=2).argmin(axis=1)
        for i in range(core):
            use = group == i
            lo, hi = points[use].min(axis=0), points[use].max(axis=0)
            radius = (hi-lo)*.39 + sizes[use].mean()*.19
            self._lobe((lo+hi)*.5, radius, tones[use].mean(axis=0)*.82)
        for _ in range(4):
            groups = np.square(points[:, None] - centres).sum(axis=2).argmin(axis=1)
            centres = [points[groups == k].mean(axis=0) for k in range(count)]
        origin = points.mean(axis=0)
        for k, centre in enumerate(centres):
            use = groups == k
            spread = np.linalg.norm(points[use]-centre, axis=1).mean()
            size = spread*1.04 + sizes[use].mean()*.34
            outward = unit(centre - origin)
            direction = unit(outward * (1., .48, 1.) + ray(k*GOLDEN)*.51 + UP*.67)
            self._tuft(centre*.98 + origin*.02, direction, size, tones[use].mean(axis=0))

    def _tuft(self, centre, direction, size, colour):
        # A shallow folded leaf spray. The four rim tips sit at different depths.
        rng = self.rng
        phase = rng.uniform(0., tau)
        side = unit(np.cross(direction, UP))
        axis = np.cross(direction, side)
        seed = rng.random()
        centre_vertex = (centre + direction*size*.30, direction, (-1., -1.), colour*.75, .83, seed)
        rim = []
        for i in range(4):
            a = phase + i*tau/4 + rng.uniform(-.23, .23)
            edge = side*cos(a) + axis*sin(a)
            p = centre + size*(edge*rng.uniform(.78, 1.32) + direction*rng.uniform(-.39, .22))
            n = unit(direction + edge*.72 + UP*.3)
            tint = colour * ((.91 + .15*edge[1])*rng.uniform(.76, 1.12))
            rim.append((p, n, (-1., -1.), tint, .93, seed))
        for i in range(1, 4):
            self.leaves.append((centre_vertex, rim[i-1], rim[i]))

    def _lobe(self, mid, radius, colour):
        # Stagger the upper and lower outlines. Avoid a single peak and the
        # horizontal equator of a regular octahedron. Eight points cost 12 tris.
        phase = self.rng.uniform(0., tau)
        seed = self.rng.random()
        verts = []
        for i in range(8):
            y = (i - 3.5)*.25 + self.rng.uniform(-.045, .045)
            d = ray(phase + i*GOLDEN) * (1.-y*y)**.5 + UP*y
            normal = unit(d/radius + UP*.23)
            tint = colour * ((.91 + .16*y)*self.rng.uniform(.92, 1.06))
            verts.append((mid + d*radius, normal, (-1., -1.), tint, .84+.12*y, seed))
        xyz = np.array([v[0] for v in verts])
        for a, b, c in ConvexHull(xyz).simplices:
            if np.cross(xyz[b]-xyz[a], xyz[c]-xyz[a]) @ (xyz[a]-mid) < 0:
                b, c = c, b
            self.leaves.append((verts[a], verts[b], verts[c]))

    def grow(self):
        kind = self.kind
        rng = self.rng
        h, r = self.h, self.r
        lean = {"tree-03": -.19, "tree-05": .36, "tree-06": .51, "tree-07": .28,
                "tree-08": -.18, "tree-09": .27}.get(kind, .085)
        tip = {"tree-01": .98, "tree-02": .90, "tree-06": .93, "tree-08": .68,
               "tree-09": .73}.get(kind, .78)
        bend = {"tree-01": .018, "tree-02": .037, "tree-03": .165, "tree-07": .13}.get(kind, .087)
        levels = [-.107/h, .041, .094, .184, .30, .42, .54, .62, (tip+.62)*.5, tip]
        spine = [np.array([lean*f + bend*sin(10*f)*f, f*h, bend*sin(12*f)*f]) for f in levels]
        radii = [1.53, 1.16, 1., .94, .84, .72, .51, .38, .23, .065]
        if kind in ("tree-08", "tree-09"):
            radii[2:7] = [1.06, 1.12, 1.13, 1., .63]
        self.limb(spine, np.array(radii)*r, 13 if kind == "tree-09" else 9, fluted=True)
        self.roots(6 if r > .25 else 5)
        def attach(f):
            return np.array([np.interp(f, levels, coord) for coord in zip(*spine)])
        if kind == "tree-01":
            self.spruce(attach)
        elif kind == "tree-06":
            self.willow(attach)
        else:
            self.broadleaf(attach)

    def broadleaf(self, attach):
        rng, kind, h = self.rng, self.kind, self.h
        broad = kind in ("tree-03", "tree-08", "tree-09")
        column = kind in ("tree-02", "tree-04", "tree-plant")
        flat = .71 if broad else .99
        radius = min(.84, self.width*.36) if not column else .56
        # Spiral scaffolds and lateral forks, with a different crown profile per species.
        for i in range(self.count):
            f = (i+.4)/self.count
            a = GOLDEN*i + rng.uniform(-.41, .41)
            d, side = ray(a), ray(a+1.57)
            z = self.low + (.91-self.low)*f + rng.uniform(-.045, .045)
            if kind == "tree-03" and i < 4:
                z -= .073
            profile = max(.14, sin((f*.82+.15)*3.14159))**(.32 if column else .48)
            if broad:
                profile = min(1., profile*1.18)
            reach = (self.width - radius*.73) * profile * rng.uniform(.67, 1.04)
            end = attach(min(.67, z)) * (1., 0., 1.) + d*reach + UP*h*z
            start = attach(min(z - rng.uniform(.17, .32), .61))
            if broad:
                start = attach(.25 + .30*f)
            knee = start*.58 + end*.42 + side*rng.uniform(-.18, .18) - UP*.21
            elbow = start*.21 + end*.79 + side*rng.uniform(-.17, .17) - UP*.13
            size = (self.r*.42+.018) * (1.-.45*f) * (1.12 if i%3 == 0 else .76)
            self.limb([start, knee, elbow, end], [size, size*.71, size*.42, .012], 5 if i%3 == 0 else 4)
            self.cluster(end, radius*rng.uniform(.89, 1.08), unit(d+UP*f), 19 if broad else 17, flat)
            if i % 2 == 0:
                twig = elbow + side*radius*rng.uniform(.57, 1.1) + UP*rng.uniform(.18, .58)
                self.limb([knee, elbow*.72+twig*.28, twig], [size*.48, size*.32, .009], 3)
                self.cluster(twig, radius*.74, unit(side+d), 10, flat)
        leader = attach(.99)
        tuft = leader * (1., 0., 1.) + UP*h*.911
        self.limb([leader, tuft], [self.r*.079, .007], 4)
        self.cluster(tuft, radius, UP, 24, flat)

    def spruce(self, attach):
        rng = self.rng
        for i in range(self.count):
            f = i / (self.count - 1)
            z = .247 + f*.658
            for k in range(6-i//3):
                start = attach(z + rng.uniform(-.041, .042))
                a = i*GOLDEN + tau*k/(6-i//3) + rng.uniform(-.32, .32)
                d = ray(a)
                span = (1.15 - .72*f**1.6)*rng.uniform(.75, 1.1)
                tip = start + d*span - UP*span*rng.uniform(.28, .74)
                self.limb([start, tip], [.042, .009], 3)
                for j in range(7):
                    u = .15 + j*.142
                    p = start*(1.-u) + tip*u + UP*(.095*sin(3.14*u)) + ray(a+1.57)*(.098*(-1)**j)
                    self.spray(p, unit(d*.84 + UP), unit(d*(.21+u)+UP), (.78-.25*f)*rng.uniform(.79, 1.04),
                               1.36, self.green*(.47+.37*u+.16*f), .7+.3*u, rng.uniform(-.74, .74))
        self.cluster(attach(.97), .24, UP, 12, 1.25)

    def willow(self, attach):
        rng = self.rng
        for i in range(self.count):
            f = i / self.count
            d = ray(i*GOLDEN)
            p = attach(.22 + .64*f)
            tip = p + d*(.91-.37*f) + UP*rng.uniform(.29, .78)
            knee = .4*p + .6*tip + UP*.17
            self.limb([p, knee, tip], [.069, .041, .012], 5)
            for j in range(4):
                a = knee + (tip-knee)*(j/3)
                length = rng.uniform(.35, 1.1)
                for k in range(4):
                    b = a - UP*(k*length*.24) + d*(.08*sin(.91*k))
                    self.spray(b, unit(d+UP*.4), ray(i*GOLDEN+j*1.7), .245, 2.18,
                               self.green*rng.uniform(.63, 1.), .87, rng.uniform(-.17, .17))

    def deadwood(self):
        rng, r, h = self.rng, self.r, self.h
        if self.kind == "dead-dry-hairy-tree":
            log = [(1.47, .23, .16), (.73, .24, .03), (.15, .15, .04),
                   (-.65, .13, -.12), (-1.13, .11, .02), (-1.94, .073, -.28)]
            self.limb(log, [.26, .18, .156, .123, .083, .029], 8, fluted=True, broken=True)
            for i in range(15):
                p = np.array(log[0 if i < 7 else 3+i%3])
                sign = 1 if i < 7 else -1
                tip = p + np.array([sign*rng.uniform(.33, .9), rng.uniform(-.22, .54),
                                    (-1)**i*rng.uniform(.31, 1.)])
                mid = (p + tip)*.5 + UP*.13
                self.limb([p, mid, tip], [.094, .051, .012], 4)
                self.limb([mid, mid + (tip-mid)*.7 + EAST*.26], [.036, .008], 3)
            return
        snag = self.kind in ("dead-grey-trunk", "dry-tree")
        spine = [UP*h*t + EAST*(.11*sin(t*6)) + ray(1.5)*(.085*sin(t*10))
                 for t in [-.061/h, .12, .36, .56, .69, .82, .956]]
        self.limb(spine, np.array([1.36, 1., .94, .85, .77, .65, .53])*r, 10,
                  fluted=True, broken=True)
        self.roots(5)
        for i in range(5 if snag else 10):
            a = GOLDEN*i + rng.uniform(-.45, .45)
            d = ray(a)
            j = 1+i%5
            f = rng.uniform(.35, .97)
            p = spine[j]*(1.-f) + spine[j+1]*f
            reach = rng.uniform(.13, .42) if snag else rng.uniform(.67, 1.42)
            q = p + d*reach*.53 + UP*reach*rng.uniform(.16, .62)
            tip = q + ray(a+.37)*reach*.51 + UP*reach*(.13 if p[1] > h*.8 else .55)
            self.limb([p, q, tip], [r*.51, r*.28, .037 if snag else .015], 5, broken=snag)
            if not snag:
                for j in range(rng.randint(2, 4)):
                    u = rng.uniform(.06, .97)
                    b = q*(1-u) + tip*u
                    v = -.46 if self.kind == "dry-hairy-tree" else .29
                    angle = a + (-1)**j * rng.uniform(.6, 1.76)
                    c = b + ray(angle)*rng.uniform(.1, .31) + UP*v*rng.uniform(.39, 1.18)
                    end = c + UP*v*rng.uniform(.42, 1.23) + ray(angle+.7)*.14
                    self.limb([b, c, end], [.029, .016, .005], 3)
                    if rng.random() < .38:
                        self.limb([c, c + ray(angle-.72)*.17 + UP*v*.34], [.016, .004], 3)
