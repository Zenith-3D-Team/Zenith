"""Procedural Aquilo frost on the original Nauvis paving materials."""

import numpy as np
from scipy.ndimage import gaussian_filter, map_coordinates
from wilds_finish import fractures


def _sat(value):
    return np.clip(value, 0., 1.)


def freeze(name, maps):
    """Glaze a complete paving material before stripping shared hazard channels.

    Apply the same drift to both stripe orientations and the bare slab. Only
    the colour pass sees the paint, so all three can share one packed PBR map.
    """
    stone = name == "stone-path"
    refined = name.startswith("refined-")
    rng = np.random.default_rng(2803 if stone else 7103 if refined else 5171)
    height = maps["-height"]/255.
    y, x = np.indices(height.shape, dtype="f") + .5
    y /= height.shape[0]
    x /= height.shape[1]

    def noise(cells, rows=None):
        rows = rows or cells
        field = rng.standard_normal((rows, cells), dtype="f")
        n = map_coordinates(field, (y*rows, x*cells), order=3, mode="grid-wrap")
        return n/n.std()

    # Wind sweeps broad swathes clear. Distort the finer layers together so
    # ridges break into crust and crystals without seams at the atlas repeat.
    drift = noise(5, 7)
    x += .004*noise(11)
    y += .003*noise(13)
    ripple, flurry = noise(27, 34), noise(73, 83)
    grain, sparkle = noise(162), noise(449)
    hollow = gaussian_filter(height, 2.4, mode="wrap") - height
    cover = .59 if stone else .43 if refined else .92
    snow = _sat(cover + .27*drift + .19*ripple + .12*flurry
                + .105*grain + .085*sparkle + .41*hollow)
    frost = snow*snow*(3.-2.*snow)
    crust = _sat(.38 + .31*flurry + .25*grain + .26*sparkle)
    # Rime grows in short, wind-aligned scales, with polished blue windows
    # between the drifts. All paint variants share the same relief.
    needles = fractures(height.shape[0], 1, 874, 1200, 7.5, wind=-.62)
    scales = _sat(1.2*needles+.24*grain)*_sat(.25+frost)
    glaze_ice = _sat(.42+.48*drift-.52*ripple-.21*grain)*(1.-frost)

    # Thin blue ice over the exposed stone. Keep the local contrast of the
    # substrate below the snow instead of baking in directional illumination.
    rgb = maps[""]/255.
    ice = np.array([.63, .69, .81], dtype="f")
    glaze = (.39 if "hazard" in name else .26) + .15*crust
    clear = rgb + (ice-rgb)*glaze[..., None]
    light = .023*ripple + .018*flurry + .015*grain + .021*sparkle
    light += .028*(height-.5) - .16*hollow + .054*_sat(sparkle-1.46)
    powder = np.array([.747, .778, .901], dtype="f") + light[..., None]
    colour = clear + (powder-clear)*(.79*frost[..., None])
    colour += .128*scales[..., None] - glaze_ice[..., None]*np.array([.065, .047, .011])

    # A shallow veneer follows the settled block heights. Derive the added
    # tangent slopes from that veneer alone to retain the original bevels.
    film = frost*(.028 + .009*ripple + .007*flurry + .006*grain + .004*sparkle)
    film = np.maximum(0., film + .093*frost*hollow + .043*scales + .008*glaze_ice)
    top = _sat(height + film)
    z = gaussian_filter(top-height, .44, mode="wrap")
    scale = (.043 if stone else .036 if refined else .042)*height.shape[1]/16.
    normal = maps["-normal"]/127.5 - 1.
    normal /= normal[..., 2:3]
    normal[..., 0] += (np.roll(z, 1, 1)-np.roll(z, -1, 1))*scale
    normal[..., 1] += (np.roll(z, -1, 0)-np.roll(z, 1, 0))*scale
    normal /= np.linalg.norm(normal, axis=-1, keepdims=True)
    # Wind-polished ice is slickest on the exposed high points.
    slick = .38*maps["-roughness"]/255. + .09 + .09*crust + .12*hollow
    roughness = slick + (.72 + .09*crust - slick)*frost + .08*scales - .16*glaze_ice
    return {"": _sat(colour)*255., "-height": top*255.,
            "-normal": (normal + 1.)*127.5, "-roughness": _sat(roughness)*255.}
