"""Small-scale wear shared by the seamless paving materials.

All coordinates use the 64 px/tile atlas. Draw short features into local,
wrapped rectangles at bake time so no decal geometry is needed in game.
"""
import numpy as np


def fractures(size, samples, seed, count, length, wind=0.):
    """Tapered, branching flakes and their chipped shoulders on an 8-tile torus."""
    rng = np.random.default_rng(seed)
    n = size * samples
    cuts = np.zeros((n, n), dtype="f")

    def segment(a, b, width, strength):
        x0, y0 = np.floor((np.minimum(a, b)-2.)*samples).astype(int)
        x1, y1 = np.ceil((np.maximum(a, b)+2.)*samples).astype(int)
        rows, cols = np.arange(y0, y1)[:, None], np.arange(x0, x1)
        x, y = (cols+.5)/samples - a[0], (rows+.5)/samples - a[1]
        dx, dy = b-a
        t = np.clip((x*dx+y*dy)/(dx*dx+dy*dy), 0., 1.)
        r = np.hypot(x-dx*t, y-dy*t)
        score = strength * np.clip(.5+(width-r)*1.6, 0., 1.)
        at = (rows % n, cols % n)
        cuts[at] = np.maximum(cuts[at], score)

    def branch(at, angle, scale, weight, fork):
        steps = rng.integers(5, 11)
        for i in range(steps):
            angle += rng.normal(0., .19 if wind else .53)
            end = at + scale*rng.uniform(.65, 1.45)*np.array([np.cos(angle), np.sin(angle)])/steps
            taper = 1.-.78*i/steps
            segment(at, end, (.23+.43*taper)*weight, weight*(.5+.5*taper))
            if fork and i == steps//3:
                branch(end, angle+rng.choice([-1., 1.])*1.08, scale*.48, weight*.69, False)
            at = end

    for _ in range(count):
        start = rng.uniform(0, size, 2)
        angle = rng.normal(wind, .25) if wind else rng.uniform(0., np.pi*2)
        branch(start, angle, length*rng.uniform(.42, 1.6), rng.uniform(.55, 1.), True)
    return cuts


def aggregate(x, y, seed, count):
    """Scattered oval inclusions with a mix of quartz, shale and missing grains."""
    rng = np.random.default_rng(seed)
    # x,y are periodic coordinates in units of an entire patch. A jittered
    # grain stays inside its cell even where a warped cell crosses the seam.
    u, v = (x % 1.)*count, (y % 1.)*count
    i, j = u.astype(int) % count, v.astype(int) % count
    offsets = rng.uniform(-.22, .22, (2, count, count)).astype("f")
    a, b = u % 1.-.5-offsets[0, j, i], v % 1.-.5-offsets[1, j, i]
    skew = rng.uniform(-.86, .86, (count, count)).astype("f")[j, i]
    width = rng.uniform(.075, .24, (count, count)).astype("f")[j, i]
    tone = rng.uniform(-1., 1., (count, count)).astype("f")[j, i]
    d = np.hypot(a + .55*skew*b, b*1.35)
    return tone*np.clip(.5+(width-d)*14., 0., 1.)
