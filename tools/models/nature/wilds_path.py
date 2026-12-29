"""A seamless eight-tile course of worn fieldstone for Nauvis Ground."""

import numpy as np
from scipy.ndimage import gaussian_filter, map_coordinates
from wilds_finish import aggregate, fractures


def _cobbles(u, v, size, rng):
    """Jostle staggered sets of stones, then fit their faces to their neighbours."""
    columns, rows = 32, 58
    w, h = size/columns, size/rows
    # Lay out the centres on a triangular lattice. Measure distance in the
    # uncompressed plane to produce short, wide crowns with six chipped facets.
    scale = .8660254*w/h
    count = rows*columns
    shift = rng.uniform(-.145, .145, (2, count)).astype("f")
    nearest = np.full_like(u, np.inf)
    second = nearest.copy()
    stone = np.zeros_like(u, dtype=np.int32)
    a, b = np.zeros_like(u), np.zeros_like(v)
    for dy in (-1, 0, 1):
        row = np.floor(v/h).astype("i") + dy
        x = u - (row % 2).astype("f")*w*.5
        for dx in (-1, 0, 1):
            col = np.floor(x/w).astype("i") + dx
            index = (row % rows)*columns + col % columns
            sx = x - (col.astype("f")+.5+shift[0, index])*w
            sy = v - (row.astype("f")+.5+shift[1, index])*h
            dist = np.hypot(sx, sy*scale)
            closer = dist < nearest
            second = np.where(closer, nearest, np.minimum(second, dist))
            stone = np.where(closer, index, stone)
            a = np.where(closer, sx/w, a)
            b = np.where(closer, sy/h, b)
            nearest = np.minimum(nearest, dist)

    def random():
        return rng.uniform(-1., 1., count).astype("f")[stone]

    # Some blocks are almost buried, and the occasional missing one leaves a
    # ragged patch of compacted earth under its neighbours.
    intact = np.clip(5.*(random()+.92), 0., 1.)
    inward = np.minimum(.54*(second-nearest), 8.6-nearest) + .21*random()
    pitch = .16*random()*a + .17*random()*b
    # Intermittent planar cleavage breaks the regular domes where an edge
    # has split off. Unlike a uniform gutter this cuts only one side.
    flake = np.clip(6.*(random()*a+random()*b-.22), 0., 1.)
    crown = .605 + .195*random() + pitch - .14*(a*a+b*b) - .094*flake
    return inward, crown, intact, random(), random(), random(), flake


def make_path():
    """Return albedo, tangent normal, height and roughness as 512-square maps."""
    rng = np.random.default_rng(5803)
    size, samples = 512, 2
    y, x = (np.indices((size*samples,)*2, dtype="f") + .5) / samples

    def noise(cells):
        src = rng.standard_normal((cells, cells), dtype="f")
        dst = map_coordinates(src, (y*cells/size, x*cells/size), order=3, mode="grid-wrap")
        return dst / dst.std()

    def reduce(v):
        return v.reshape(size, samples, size, samples).mean(axis=(1, 3))

    def sat(t):
        return np.clip(t, 0., 1.)

    # Warp the shared surface, never the individual faces, so joints always fit.
    grain, grit = noise(165), noise(411)
    u = x + .96*noise(18) + .38*noise(51) + .11*grain
    v = y + 3.7 + .84*noise(17) + .36*noise(62) + .11*noise(153)
    inward, crown, intact, tone, hue, finish, flake = _cobbles(u, v, size, rng)
    gravel = aggregate(u/size, v/size, 2841, 101)
    fissure = fractures(size, samples, 328, 335, 7.5)
    fissure *= sat(.72 + .39*grain + .36*finish)
    # Thin mineral seams interrupt a few stones and stop at their edges.
    seam = sat(1.2-3.4*abs(noise(38) + .11*grain + 2.*tone))*sat(2.8*hue-1.32)
    chips = sat(.55*noise(107) + .24*grit - .45)
    t = sat((inward + .10*grain + .09*grit - .62*chips - .11)/(1.68 + .31*finish))
    face = (1.-(1.-t)**2)*intact
    vein = noise(45)
    bed = .255 + .014*vein + .014*grain + .103*np.abs(gravel)
    stone = crown + .026*vein + .023*grain - .056*chips
    stone += .028*gravel - .09*fissure + .012*seam
    height = sat(bed + (stone-bed)*face + .014*grit)
    # Weathered grey fieldstone. Pale facets catch the light, with a thin
    # contact shadow where the cobble settles into the warmer, packed fines.
    edge = height - gaussian_filter(height, 1.5*samples, mode="wrap")
    light = 39. + face*(70. + 20.*tone - 14.*chips) + 6.1*grain + 7.2*grit
    light += 135.*edge + 4.6*vein + 29.*(stone-.59)*face + 13.*(1.-intact)
    light += face*(21.*seam - 10.*flake - 43.*fissure + 18.*gravel)
    light += (1.-face)*37.*np.abs(gravel)
    warm = 9.*hue*face + 2.2*vein + 8.*(1.-face)
    colour = np.stack([reduce(light + shift + factor*warm)
                       for shift, factor in ((4., .91), (0., -.04), (-7., -.70))], axis=-1)
    rough = reduce(sat(.948 - .177*face + .035*grit + .068*finish*face - .12*edge
                       + face*(.14*fissure + .067*flake - .17*seam - .12*gravel)))
    height = reduce(height)
    h = gaussian_filter(height, .38, mode="wrap")
    # One tile is 64 texels. The two-texel stencil spans 2/64 tiles.
    nx = (np.roll(h, 1, 1)-np.roll(h, -1, 1))*(.043*32.)
    ny = (np.roll(h, -1, 0)-np.roll(h, 1, 0))*(.043*32.)
    normal = np.stack((nx, ny, np.ones_like(h)), axis=-1)
    normal /= np.linalg.norm(normal, axis=-1, keepdims=True)
    return {"": colour, "-height": height*255, "-roughness": rough*255,
            "-normal": (1.+normal)*127.5}
