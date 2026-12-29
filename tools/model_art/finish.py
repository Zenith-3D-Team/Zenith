"""Original industrial finishes. Pillow only, sRGB base colour, linear ORM and GL normals."""
from functools import lru_cache
from io import BytesIO
import math
import random

from PIL import Image, ImageFilter

# Colour, metallic, roughness. Each swatch has its own 6-pixel bleed.
PALETTE = {
    'steel': ('a6a29c', .86, .46), 'iron': ('5c5954', .82, .64), 'black': ('33312d', .62, .68),
    'chrome': ('d4d9dd', 1, .22), 'rubber': ('2f302e', 0, .8), 'rust': ('854829', 0, .82),
    'copper': ('ba693a', .94, .42), 'brass': ('b58b4e', .90, .46),
    'yellow': ('c28b2c', 0, .54), 'ivory': ('c9c7b5', 0, .56), 'grey': ('858979', 0, .56),
    'red': ('8e3a26', 0, .56), 'blue': ('4d728f', 0, .51), 'green': ('568432', 0, .54),
    'teal': ('476e6b', 0, .56), 'orange': ('ca6025', 0, .51), 'brown': ('7c5b41', 0, .6),
    'charcoal': ('44423e', 0, .66), 'ceramic': ('dddbce', 0, .44), 'concrete': ('888780', 0, .87),
    'refractory': ('985634', 0, .84), 'hazard': ('e3aa31', 0, .5), 'grille': ('646661', .9, .57),
    'perforated': ('c4c7b4', 0, .56), 'hot': ('72351e', 0, .58), 'lamp': ('ffbb46', 0, .4),
    'lime': ('bcdf52', 0, .4),
    'jacket': ('847d70', .44, .64), 'gunmetal': ('85827c', .93, .49),
    'patina': ('554c44', .52, .67), 'scale': ('674e39', .07, .79),
    'enamel': ('b3b0a3', 0, .54), 'olive': ('767b4b', 0, .57), 'ochre': ('b08b3c', 0, .61),
    'oxide': ('7e482f', .14, .76), 'rib': ('665d51', .76, .56),
    'deck': ('636666', .76, .61), 'collar': ('84837b', .8, .55),
    'conduit': ('946043', .55, .61), 'gate': ('947139', 0, .62),
    'vessel': ('516775', 0, .55), 'vent': ('484545', .88, .65),
    'glass': ('343e42', .08, .22), 'cyan': ('4ea4b8', 0, .40),
    'moss': ('415232', 0, .68), 'tarnish': ('7a7468', .56, .58),
    'terracotta': ('78422b', 0, .68), 'verdigris': ('465c4d', 0, .66),
    'fulgora_blue': ('475870', 0, .58), 'fulgora_cream': ('aba28e', 0, .60),
    'ochre_smooth': ('b88a34', 0, .58), 'rust_smooth': ('6e3d26', .14, .78),
    'molten': ('f0550c', 0, .35), 'arc': ('34b2f0', 0, .30),
    'reactor_cream': ('9c9e84', 0, .58), 'hose_brown': ('563729', .38, .62),
    'hose_crimson': ('6b3329', .10, .72), 'cap_steel': ('6c7c8f', .80, .40),
    'solar_cell': ('246987', .18, .28), 'pole_rust': ('5e4434', .42, .72),
    'pylon_steel': ('5e6b78', .76, .56), 'reactor_glow': ('1e6b2c', 0, .30),
    'tank_steel': ('7c7569', .56, .58), 'signal_red': ('c93224', 0, .35),
    'purple': ('642c78', 0, .55), 'plasma': ('c4489e', 0, .32), 'wood': ('75573c', 0, .74),
    # Dark rustic Factorio 2.1 palette swatches (appended to preserve existing indices).
    'rustic_steel': ('726f68', .78, .58),
    'rustic_enamel': ('7e7a6f', 0, .68),
    'rustic_concrete': ('5c5952', 0, .90),
    'rustic_red': ('5f2a21', .08, .70),
    'rustic_yellow': ('886628', 0, .68),
    'rustic_hazard': ('8e6b29', 0, .66),
    'rustic_olive': ('52503f', .06, .74),
    'rustic_green': ('3a4c29', 0, .72),
    'rustic_terracotta': ('563629', 0, .86),
    'rustic_sienna': ('442b21', 0, .88),
    'rustic_flesh': ('705038', 0, .74),
    'rustic_flesh_dark': ('4a3222', 0, .80),
    'rustic_copper': ('7e4d32', .80, .56),
    'rustic_brass': ('7d623a', .78, .58),
    'rustic_chrome': ('929699', .90, .36),
    'rustic_blue': ('394e5e', .14, .60),
    'rustic_purple': ('4c2459', 0, .68),
    'rustic_solar': ('1c4c63', .18, .36),
    # Dedicated matte sedimentary sandstone / rock-strata swatches for Nauvis cliffs.
    'cliff_rock': ('674b2e', 0, .92),
    'cliff_cleft': ('3b2817', 0, .96),
    'cliff_crest': ('8c7250', 0, .90),
    'cliff_scree': ('5a432a', 0, .95),
    # Dedicated rails & Space Age cliff swatches (appended to preserve existing indices).
    'rail_ballast': ('5a5042', 0, .95),
    'rail_tie': ('634c31', 0, .86),
    'rail_steel': ('8c8a84', .86, .48),
    'vulcanus_rock': ('3e3936', 0, .93),
    'vulcanus_cleft': ('1d1a19', 0, .97),
    'vulcanus_crest': ('5d554e', 0, .90),
    'gleba_rock': ('555744', 0, .92),
    'gleba_cleft': ('282b20', 0, .96),
    'gleba_root': ('7d4d24', 0, .82),
    'fulgora_rock': ('6c413e', 0, .91),
    'fulgora_crest': ('8a5c54', 0, .88),
    # Dedicated biochamber swatches (appended to preserve existing indices).
    'bio_vat': ('626332', .04, .30),
    'bio_pulp_glow': ('4d581c', 0, .36),
    'bio_armor': ('545d2a', .06, .66),
    'bio_pewter': ('685a4e', .72, .54),
    # Dedicated biolab swatches (appended to preserve existing indices).
    'biolab_flesh': ('99605c', 0, .49),
    'biolab_flesh_dark': ('653b41', 0, .57),
    'biolab_bellows': ('68767d', .06, .48),
    'biolab_vial': ('522e5f', 0, .34),
    'biolab_bulb': ('836954', 0, .31),
    # Dedicated Wave D PBR swatches (strict dielectric metallic=0.0; metallic only on ore/chipped metal).
    'crash_ochre': ('6c682a', 0.0, .68),
    'crash_scorch': ('241e1a', 0.0, .88),
    'fulgurite_glass': ('35454a', 0.0, .24),
    'fulgurite_core': ('4d6368', 0.0, .20),
    'sulfur_crust': ('645222', 0.0, .90),
    'nauvis_granite': ('585249', 0.0, .93),
    'nauvis_granite_dark': ('332f2a', 0.0, .96),
    'fluorine_pool': ('283854', 0.0, .18),
    'stroma_iron': ('383c32', 0.0, .86),
    'stroma_copper': ('3e4422', 0.0, .86),
    'lithium_ice': ('5e7d94', 0.0, .24),
    'lithium_ice_deep': ('385164', 0.0, .30),
    'crude_tar': ('141210', 0.0, .14),
    # Calibrated Wave D colour-match swatches (appended to preserve existing indices).
    'crash_shroud': ('827b68', 0.18, .56),       # warm dirty khaki-cream nacelle cowl (wreck-medium-2)
    'crash_soil': ('473420', 0.0, .95),          # dark Nauvis impact dirt berm
    'fulgora_ruin_stone': ('523a35', 0.0, .90),  # dusty rose-brown Fulgora masonry
    'fulgora_ruin_dark': ('342624', 0.0, .95),   # dark mauve-brown crevice/shadow stone
    'fulgora_ruin_slate': ('363434', 0.0, .88),  # muted dark grey-mauve stone (ruin-small base & bell ports)
    'fulgurite_clay': ('5a3c42', 0.0, .86),      # dusty rose-mauve fused clay (H=348°)
    'fulgurite_tip': ('7a5a60', 0.0, .82),       # lighter dusty pink-mauve fractured rim/top
    'vulcanus_basalt': ('262423', 0.0, .94),     # deep neutral charcoal-ash basalt
    'vulcanus_ash': ('373432', 0.0, .91),        # muted cool volcanic ash upper slab edge
    'nauvis_rock_mid': ('4c3620', 0.0, .93),     # deep earthy umber-sandstone boulder body
    'nauvis_rock_top': ('664b30', 0.0, .90),     # muted sunlit sandstone brow
    'nauvis_sand_top': ('745937', 0.0, .91),     # warm desert sandstone crest (big-sand-rock)
    'fluorine_ice': ('5e6c88', 0.0, .24),        # cool periwinkle-slate ice rim (H=220°)
    'fluorine_ice_deep': ('36425a', 0.0, .30),   # shadowed slate-indigo ice slabs
    'stroma_iron_cap': ('4c5045', 0.0, .84),     # muted olive-slate upper iron stromatolite cap
    'stroma_copper_cap': ('6e4d18', 0.0, .82),   # deep dark burnt-amber copper stromatolite dome
    'lithium_ice_dark': ('263847', 0.0, .34),    # deepest glacial blue underside crevice
    # Chipped enamel for the two open-frame assemblers.
    'rustic_assembly_blue': ('1d4268', 0, .56),
    'rustic_assembly_green': ('606c20', 0, .58),
    'rustic_cast': ('75543c', .58, .59),
    'rustic_drive_case': ('644937', .75, .57),
    'rustic_lab_frame': ('b2ad98', .4, .48),
    'lab_smoke': ('29323d', 0, .18),
    'lab_discharge': ('284697', 0, .26),
    # Salvage equipment, kiln linings, cryogenics and orbital housings.
    'rustic_scrap_green': ('778335', 0, .62),
    'rustic_firebrick': ('91442a', 0, .80),
    'rustic_sage': ('536442', 0, .64),
    'rustic_ceramic': ('b29874', 0, .62),
    'cryo_enamel': ('5b8585', 0, .52),
    'cryo_glass': ('494449', .08, .20),
    'cryo_bellows': ('986f47', .24, .66),
    'collector_shell': ('aca998', 0, .54),
    'bio_glass': ('8b8957', .02, .18),
    # Heating tower casting and warm copper loop. The cold sockets use rustic_copper.
    'rustic_violet_steel': ('6b5d68', .68, .58),
    'thermal_copper': ('a05f44', .74, .52),
    # Orbital transport. Dull aluminium under an ageing ceramic coat, heat-stained
    # frame, textile fuel lines and the green lacquer on the shock absorbers.
    'rustic_rocket_skin': ('aaa9a0', .29, .49),
    'rustic_rocket_frame': ('6d6354', .68, .58),
    'rustic_rocket_red': ('923943', .04, .62),
    'rustic_rocket_green': ('355a3c', .18, .54),
    # The pale tops of Nauvis' cliffs (nauvis_cliffs_thin.py) and the artillery turret's yellow, both after Factorio's sprites.
    'cliff_cap': ('b8a383', 0, .88),
    'warning_yellow': ('d9a514', 0, .56),
}
# A translucent swatch shares the PBR atlas, but needs a separate draw surface.
BLEND = {'lab_smoke': .42}
GLOW = {'hot': [1, .22, .009], 'lamp': [1, .55, .06], 'lime': [.42, 1, .06],
        'cyan': [.16, .62, .95], 'molten': [1.05, .28, .018], 'arc': [.18, .68, .95],
        'reactor_glow': [.08, .52, .14], 'signal_red': [1.0, .14, .08],
        'plasma': [0.95, 0.22, 0.78], 'bio_pulp_glow': [.11, .17, .025],
        'biolab_bulb': [.045, .029, .025], 'biolab_vial': [.047, .005, .076],
        'fluorine_pool': [.04, .08, .16], 'lab_discharge': [.025, .17, .97],
        'thermal_copper': [.166, .035, .006]}
N, PAD, GRID = 128, 6, 16


def uv(name, u, v):
    i = list(PALETTE).index(name)
    return ((i % GRID * N + PAD + u * (N - PAD * 2)) / (GRID*N),
            (i // GRID * N + PAD + (1-v) * (N - PAD * 2)) / (GRID*N))


def tile(name, spec):
    rgb = tuple(bytes.fromhex(spec[0]))
    cliff_stone = name.startswith('cliff_') or name in (
        'vulcanus_rock', 'vulcanus_cleft', 'vulcanus_crest', 'gleba_rock', 'gleba_cleft',
        'fulgora_rock', 'fulgora_crest', 'nauvis_granite', 'nauvis_granite_dark',
        'stroma_iron', 'stroma_copper',
        'crash_soil', 'fulgora_ruin_stone', 'fulgora_ruin_dark', 'fulgora_ruin_slate',
        'fulgurite_clay', 'fulgurite_tip', 'vulcanus_basalt', 'vulcanus_ash',
        'nauvis_rock_mid', 'nauvis_rock_top', 'nauvis_sand_top',
        'stroma_iron_cap', 'stroma_copper_cap',
    )
    rail_mat = name in ('rail_ballast', 'rail_tie', 'rail_steel')
    wave_d_plain = (
        'fulgurite_glass', 'fulgurite_core', 'sulfur_crust',
        'fluorine_pool', 'lithium_ice', 'lithium_ice_deep', 'crude_tar',
        'fluorine_ice', 'fluorine_ice_deep', 'lithium_ice_dark',
    )
    paint = spec[1] == 0 and (not cliff_stone) and (not rail_mat) and name not in BLEND and name not in (
        'gleba_root', 'bio_vat', 'bio_pulp_glow',
        'biolab_flesh', 'biolab_flesh_dark', 'biolab_bellows', 'biolab_vial', 'biolab_bulb',
        'crash_scorch', 'rustic_ceramic', 'rustic_firebrick',
    ) and name not in wave_d_plain and name not in ('rubber', 'rust', 'concrete', 'ceramic', 'refractory')
    rng = random.Random(name)
    rng_grime = random.Random(name + '_grime')
    def grain(k):
        return Image.frombytes('L', (k, k), rng.randbytes(k*k)).resize((N, N), Image.Resampling.BICUBIC)
    cloud, pits, flecks = [g.load() for g in (grain(9), grain(34), grain(N))]
    streaks = Image.frombytes('L', (28, 5), rng_grime.randbytes(28 * 5)).resize((N, N), Image.Resampling.BICUBIC).load()
    strata = Image.frombytes('L', (6, 36), rng_grime.randbytes(6 * 36)).resize((N, N), Image.Resampling.BICUBIC).load()
    rustic = name.startswith('rustic_') or name in ('bio_armor', 'bio_pewter', 'crash_ochre', 'crash_scorch', 'crash_shroud')
    chipped_enamel = name.startswith('rustic_assembly_') or name in (
        'rustic_scrap_green', 'rustic_sage', 'collector_shell', 'cryo_enamel')
    heavy_rust = (not rustic) and (not cliff_stone) and name in ('rust_smooth', 'terracotta', 'moss', 'verdigris',
                          'jacket', 'rust', 'oxide', 'scale', 'pole_rust')
    weathered = rustic or heavy_rust or chipped_enamel or name in ('tarnish', 'ochre_smooth', 'fulgora_blue', 'fulgora_cream',
                                       'iron', 'steel', 'charcoal', 'brass', 'copper', 'red', 'yellow', 'black', 'grille',
                                       'reactor_cream', 'hose_brown', 'hose_crimson', 'cap_steel', 'pylon_steel', 'tank_steel', 'signal_red', 'purple', 'wood')
    col, orm = Image.new('RGB', (N,N)), Image.new('RGB', (N,N))
    height = Image.new('L', (N,N))
    c, m, h = col.load(), orm.load(), height.load()
    for y in range(N):
        for x in range(N):
            a,b,d = (g[x,y]/255-.5 for g in (cloud, pits, flecks))
            s = streaks[x,y]/255-.5
            i,j = (x-PAD)/(N-2*PAD), (y-PAD)/(N-2*PAD)
            edge = min(i,1-i,j,1-j)
            metal, rough = spec[1:]
            color, ao, relief = rgb, 1., 128
            if cliff_stone:
                # Procedural sedimentary rock: vertical fissures + horizontal bedding strata + dusty crest ledges.
                st = strata[x, y] / 255.0 - 0.5
                fiss_w = math.sin(i * math.tau * 3.0 + a * 3.8 + st * 1.4)
                fiss2 = math.sin(i * math.tau * 7.0 + b * 4.5 + s * 2.2)
                crack = max(0.0, 1.0 - abs(fiss_w) * 7.5) * (0.55 if name == 'cliff_rock' else 0.35)
                crack += max(0.0, 1.0 - abs(fiss2) * 10.0) * 0.25
                crack = min(0.85, crack)
                bed = math.sin(j * math.tau * 5.0 + st * 3.2 + a * 1.6)
                band = 0.88 + 0.14 * bed + 0.18 * st + 0.12 * a
                if name == 'cliff_scree':
                    band = 0.82 + 0.28 * b + 0.18 * d + 0.14 * a
                    crack *= 0.45
                elif name == 'cliff_crest':
                    band = 0.90 + 0.16 * a + 0.12 * st + 0.10 * b
                    crack *= 0.50
                elif name == 'cliff_cleft':
                    band = 0.72 + 0.18 * a + 0.16 * st
                    crack = min(0.92, crack + 0.20)
                dark_rgb = (40, 27, 15)
                if name.startswith('vulcanus_'):
                    dark_rgb = (18, 16, 15)
                    band = 0.84 + 0.22 * bed + 0.16 * st + 0.10 * a
                elif name.startswith('gleba_'):
                    dark_rgb = (24, 27, 18)
                    band = 0.86 + 0.18 * bed + 0.18 * st + 0.12 * a
                elif name.startswith('fulgora_'):
                    dark_rgb = (44, 24, 22)
                    band = 0.86 + 0.22 * bed + 0.18 * st + 0.10 * a
                elif name.startswith('nauvis_granite'):
                    dark_rgb = (38, 35, 31)
                    band = 0.84 + 0.20 * bed + 0.18 * st + 0.14 * b + 0.08 * a
                elif name in ('stroma_iron', 'stroma_iron_cap'):
                    dark_rgb = (26, 28, 22)
                    band = 0.84 + 0.22 * bed + 0.18 * st + 0.10 * a
                elif name in ('stroma_copper', 'stroma_copper_cap'):
                    dark_rgb = (36, 24, 10)
                    band = 0.84 + 0.22 * bed + 0.18 * st + 0.10 * a
                elif name in ('vulcanus_basalt', 'vulcanus_ash'):
                    dark_rgb = (12, 11, 11)
                    band = 0.84 + 0.22 * bed + 0.16 * st + 0.10 * a
                elif name.startswith('fulgora_ruin') or name in ('fulgurite_clay', 'fulgurite_tip'):
                    dark_rgb = (32, 20, 22)
                    band = 0.86 + 0.20 * bed + 0.18 * st + 0.10 * a
                elif name in ('nauvis_rock_mid', 'nauvis_rock_top', 'nauvis_sand_top', 'crash_soil'):
                    dark_rgb = (30, 20, 11)
                    band = 0.86 + 0.16 * bed + 0.18 * st + 0.12 * a
                base_c = tuple(k * band for k in color)
                color = tuple(k * (1.0 - crack * 0.72) + q * (crack * 0.72) for k, q in zip(base_c, dark_rgb))
                metal = 0.0
                rough = max(0.84, min(0.98, spec[2] + 0.05 * crack + 0.06 * b))
                if name in ('stroma_iron', 'stroma_iron_cap') and crack < 0.15 and (b + d * 0.5) > 0.30:
                    metal = 0.85
                    rough = 0.45
                    color = tuple(min(255, k * 1.15 + 14) for k in color)
                elif name in ('stroma_copper', 'stroma_copper_cap') and crack < 0.15 and (b + d * 0.5) > 0.30:
                    metal = 0.92
                    rough = 0.38
                    color = (145, 86, 48)
                ao = max(0.32, 1.0 - crack * 0.58 - max(0.0, -bed) * 0.12)
                relief = 128 + 26 * bed + 22 * st + 16 * b + 10 * d - 44 * crack
            if name in ('fulgurite_glass', 'fulgurite_core'):
                rip = math.sin(i * math.tau * 3.0 + a * 3.4) * 0.5 + math.sin(j * math.tau * 4.0 + b * 2.8) * 0.5
                sheen = 0.90 + 0.16 * rip + 0.10 * a
                color = tuple(max(0, min(255, k * sheen)) for k in color)
                metal = 0.0
                rough = max(0.14, min(0.34, spec[2] + 0.06 * abs(b)))
                ao = max(0.72, 0.95 + 0.10 * rip)
                relief = 128 + 12 * rip + 6 * b
            if name == 'sulfur_crust':
                gran = 0.80 + 0.28 * b + 0.20 * d + 0.14 * a
                color = tuple(max(0, min(255, k * gran)) for k in color)
                metal = 0.0
                rough = max(0.80, min(0.96, spec[2] + 0.06 * d))
                ao = max(0.50, 0.88 + 0.18 * b)
                relief = 128 + 24 * b + 14 * d
            if name == 'fluorine_pool':
                sw = math.sin(i * math.tau * 2.0 + a * 2.8) * math.cos(j * math.tau * 2.0 + b * 2.8)
                color = tuple(max(0, min(255, k * (0.90 + 0.16 * sw + 0.10 * a))) for k in color)
                metal = 0.0
                rough = max(0.12, min(0.26, spec[2] + 0.04 * abs(b)))
                ao = 0.94
                relief = 128 + 5 * sw
            if name in ('lithium_ice', 'lithium_ice_deep', 'fluorine_ice', 'fluorine_ice_deep', 'lithium_ice_dark'):
                fac = abs(math.sin((i + j * 0.7) * math.tau * 2.0 + a * 2.2))
                color = tuple(max(0, min(255, k * (0.90 + 0.15 * fac + 0.08 * a))) for k in color)
                metal = 0.0
                rough = max(0.14, min(0.36, spec[2] + 0.06 * (1.0 - fac)))
                ao = max(0.74, 0.94 + 0.08 * fac)
                relief = 128 + 10 * (fac - 0.5)
            if name == 'crude_tar':
                rip = math.sin(i * math.tau * 2.0 + a * 3.0) * math.cos(j * math.tau * 2.0 + s * 2.5)
                color = tuple(max(0, min(255, k * (0.88 + 0.18 * rip + 0.08 * a))) for k in color)
                metal = 0.0
                rough = max(0.08, min(0.22, spec[2] + 0.04 * abs(b)))
                ao = 0.92
                relief = 128 + 4 * rip
            if name == 'gleba_root':
                bark = math.sin(i * math.tau * 7.0 + a * 2.8 + s * 3.0)
                fib = 0.82 + 0.20 * bark + 0.18 * s + 0.12 * d
                color = tuple(max(0, min(255, k * fib)) for k in color)
                rough = max(0.76, min(0.92, spec[2] + 0.08 * (1.0 - abs(bark))))
                ao = max(0.45, 0.88 + 0.14 * bark)
                relief = 128 + 20 * bark + 12 * s
            if name in ('bio_vat', 'bio_glass'):
                bio_m = 0.94 + 0.05 * math.sin(i * math.tau * 2.0 + a * 2.4) + 0.06 * s + 0.04 * a
                pulp_mask = max(0.0, min(0.32, 0.14 - 0.10 * math.sin(i * math.tau * 2.0 + a * 2.4) - 0.08 * s + 0.08 * j))
                base_c = tuple(max(0, min(255, k * bio_m)) for k in color)
                color = tuple(k * (1.0 - pulp_mask) + q * pulp_mask for k, q in zip(base_c, (52, 54, 24)))
                metal = spec[1]
                rough = spec[2] + .05*b
                ao = max(0.78, 0.96 - 0.14 * pulp_mask)
                relief = 128 + 3 * s + 2 * a
            if name in ('biolab_flesh', 'biolab_flesh_dark'):
                mottle = 0.86 + 0.18 * a + 0.12 * b + 0.08 * s
                crease = max(0.0, min(0.65, 0.22 - 0.50 * a - 0.34 * b))
                base_c = tuple(max(0, min(255, k * mottle)) for k in color)
                color = tuple(k * (1.0 - crease) + q * crease for k, q in zip(base_c, (54, 30, 32)))
                metal = 0.0
                rough = max(0.34, min(0.68, spec[2] + 0.11 * b))
                ao = max(0.62, 0.94 - 0.28 * crease)
                relief = 128 + 10 * a + 6 * b
            if name == 'biolab_bellows':
                sil = 0.93 + 0.08 * a + 0.05 * b
                color = tuple(max(0, min(255, k * sil)) for k in color)
                metal = spec[1]
                rough = max(0.36, min(0.48, spec[2] + 0.05 * b))
                ao = max(0.84, 0.95 + 0.06 * a)
                relief = 128 + 4 * a + 3 * b
            if name == 'rail_ballast':
                peb = 0.72 + 0.42 * b + 0.28 * d + 0.18 * a
                color = tuple(max(0, min(255, k * peb)) for k in color)
                rough = max(0.90, min(0.99, spec[2] + 0.06 * d))
                ao = max(0.42, 0.86 + 0.22 * b)
                relief = 128 + 30 * b + 18 * d
            if name == 'rail_tie':
                grain_w = math.sin(i * math.tau * 5.0 + s * 3.5 + a * 1.4)
                creosote = max(0.0, 0.22 + s * 0.45 + b * 0.28)
                base_c = tuple(k * (0.86 + 0.14 * grain_w + 0.12 * a) for k in color)
                color = tuple(k * (1.0 - creosote) + q * creosote for k, q in zip(base_c, (34, 24, 15)))
                rough = max(0.78, min(0.95, spec[2] + 0.08 * creosote))
                ao = max(0.50, 0.90 + 0.12 * grain_w)
                relief = 128 + 18 * grain_w + 10 * s
            if name == 'rail_steel':
                streak = s * 0.20 + d * 0.10
                rust_edge = max(0.0, 1.0 - edge * 8.0) * max(0.0, 0.35 + a * 0.9)
                base_c = tuple(k * (0.94 + streak) for k in color)
                color = tuple(k * (1.0 - rust_edge * 0.55) + q * (rust_edge * 0.55) for k, q in zip(base_c, (78, 46, 28)))
                metal = spec[1] * (1.0 - rust_edge * 0.65)
                rough = max(0.38, min(0.78, spec[2] + rust_edge * 0.28 + d * 0.06))
                relief = 128 + 8 * s + 6 * d
            if name in ('enamel','rustic_enamel','deck','collar','olive','vessel','ochre','oxide','gate','reactor_cream'):
                # Worn panel joins, fastener shadows and bare steel exposed at the corners.
                dx,dy = min(abs(i-.088),abs(.912-i)),min(abs(j-.093),abs(.907-j))
                rivet = math.hypot(dx,dy)
                if name in ('enamel','rustic_enamel','deck','collar','reactor_cream') and rivet < .043:
                    raised = rivet<.027
                    if name == 'rustic_enamel':
                        color = (104,98,88) if raised else (40,32,26)
                        relief,metal,rough,ao = (152,.78,.54,.96) if raised else (106,.06,.82,.64)
                    else:
                        color = (153,146,131) if raised else (59,44,36)
                        relief,metal,rough,ao = (154,.89,.43,1.) if raised else (108,.09,.78,.68)
                elif edge < .024 + a*.017:
                    color,ao,metal,rough,relief = (48,40,34) if name == 'rustic_enamel' else (64,54,44),.70 if name == 'rustic_enamel' else .73,.24 if name == 'rustic_enamel' else .28,.80 if name == 'rustic_enamel' else .75,110
                else:
                    stain = max(0,1-edge*7)*max(0,.39+a*1.23+b*.71+d*.21)
                    if name in ('collar','deck','enamel','rustic_enamel','reactor_cream'):
                        stain += .5*max(0.,1-abs(dx+.01*b)*27)*max(0.,1-j*2.5)
                    stain = min(.9,stain)
                    stain_rgb = (64,42,26) if name == 'rustic_enamel' else (107,59,34)
                    color = tuple(k*(1-stain)+q*stain for k,q in zip(color,stain_rgb))
                    metal,rough = metal*(1-stain),rough*(1-stain)+.82*stain
            if name == 'rustic_rocket_skin':
                # Each curved panel has two lines of flush fixings, with oxide
                # running down from the heads. Use the same mask in all PBR maps.
                dx = min(abs(i-.11), abs(i-.89))
                dy = (j*4-.5)/4 - round(j*4-.5)/4
                pit = math.hypot(dx, dy*1.45)
                drip = max(0., 1.-abs(dx+.013*b)*40) * max(0., 1.-abs(dy-.04)*12.)
                corrosion = min(.9, max(0., .46-4*edge+.45*a+.4*b+.28*d, .68*drip, 1.3-pit*22))
                color = tuple(k*(1-corrosion)+q*corrosion for k,q in zip(color, (84,49,26)))
                rough += corrosion*.31
                metal *= 1.-corrosion
                relief -= corrosion*13
                if pit < .023:
                    color, metal, rough, relief = (107,99,83), .83, .38, 153
            if name in ('rib','conduit','vent','hose_brown','hose_crimson'):
                # Corrugations follow the local length coordinate of the pipe.
                f = (j*(11 if name in ('hose_brown','hose_crimson') else (9 if name=='conduit' else 12)))%1
                valley = min(f,1-f)
                slope = min(1.,valley*4.7)
                if name == 'vent':
                    slope = float(.11 < f < .58)
                color = tuple(k*(.63+.37*slope) for k in color)
                relief,ao = 102+42*slope,.6+.4*slope
            if name in ('solar_cell', 'rustic_solar'):
                # Factorio solar wafer grid with diagonal busbars and wafer sheen.
                gx, gy = (i * 3.0) % 1.0, (j * 2.0) % 1.0
                diag = abs(((i * 2.0 + j * 2.0) % 1.0) - 0.5)
                if min(gx, 1.0 - gx, gy, 1.0 - gy) < 0.045 or diag < 0.032:
                    color, rough, metal, relief, ao = ((42, 86, 102), 0.42, 0.48, 140, 0.88) if name == 'rustic_solar' else ((56, 118, 138), 0.34, 0.55, 142, 0.92)
                elif edge < 0.055:
                    color, rough, ao = ((18, 38, 50), 0.54, 0.74) if name == 'rustic_solar' else ((24, 52, 68), 0.48, 0.78)
                else:
                    wafer = 0.88 + 0.22 * (a + 0.5 * b)
                    color = tuple(max(0, min(255, round(k * wafer))) for k in color)
            if name == 'jacket':
                # Rust blooms below the drum seam, streaking down the jacket.
                # Direction follows the drum axis. No lighting in base colour.
                seam = max(0., 1.-abs(j-.07)*11)
                trail = max(0., 1.-abs(i-.36-b*.026)*14)*max(0.,1.-j*1.25)
                film = min(1., max(0., .52*seam + .67*trail + .24*a + .16*b))
                color = tuple(k*(1.-film)+q*film for k,q in zip(rgb,(92,46,22)))
                metal, rough = .54*(1.-film), .56+.25*film
            if name == 'hazard' and (3*i+j)%1 < .49:
                color = (42,40,37)
            if name == 'rustic_hazard' and (3*i+j)%1 < .49:
                color = (34,32,30)
            if name == 'grille':
                s = (j*9)%1
                if s < .56 and .035<i<.965:
                    color, ao, relief = (31,30,28), .58, 85
            if name == 'perforated':
                dist = min(math.hypot((i-u)*.92, (j-v)*1.65) for u,v in ((.32,.32),(.68,.70)))
                if dist<.156:
                    color, ao, relief, rough = (29,27,24), .49, 54, .89
                elif dist<.18:
                    color, metal, relief = (148,143,127), .95, 150
            # Worn paint and oxide share one height mask. Underlying metal only shows at chips.
            chip = .065 + a*.116+b*.085+d*.067 - edge
            if chipped_enamel:
                # Expose primer through scoured edges and isolated worn areas.
                # A thinner topcoat over the primer changes both roughness and relief.
                scuff = a*.43 + b*.19 + d*.08 + s*.12
                chip = max(chip + .029, scuff - .145)
                if .025 < chip <= .06:
                    color = tuple(.65*k + .35*q for k,q in zip(rgb, (95, 59, 32)))
                    rough += .17
                if scuff < -.175:
                    color = tuple(.75*k + .25*q for k,q in zip(rgb, (103, 116, 91)))
            if paint and chip > .06 and not name in GLOW and relief==128:
                if chip > .104:
                    color, metal, rough = (164,157,142), .95, .4
                else:
                    color, metal, rough = (127,72,39), 0, .81
                relief -= 12
            soot = 0.0
            if weathered and name not in GLOW and name not in ('glass', 'chrome'):
                if rustic:
                    # Dark umber/charcoal grime & subtle soot instead of bright orange rust.
                    rm = min(0.46, max(0.0, 0.08 + a*0.64 + b*0.48 + s*0.26))
                    rt = (56, 36, 24) if b < 0.0 else (46, 32, 24)
                    color = tuple(k*(1.0 - rm) + q*rm for k, q in zip(color, rt))
                    rough = min(0.94, rough + 0.08 + rm * 0.24)
                    metal *= (1.0 - rm * 0.65)
                    ao *= (1.0 - rm * 0.20)
                    relief -= rm * 9.0
                elif heavy_rust:
                    rm = min(0.68, max(0.0, 0.16 + a*0.78 + b*0.58 + s*0.32))
                    rt = (92, 46, 24) if b < 0.0 else (122, 62, 30)
                    color = tuple(k*(1.0 - rm) + q*rm for k, q in zip(color, rt))
                    if rm > 0.08:
                        rough = max(rough, 0.80)
                    metal *= (1.0 - rm * 0.78)
                    ao *= (1.0 - rm * 0.20)
                    relief -= rm * 11.0
                else:
                    rm = min(0.30, max(0.0, -0.02 + a*0.64 + b*0.48 + s*0.26))
                    color = tuple(k*(1.0 - rm) + q*rm for k, q in zip(color, (88, 52, 29)))
                    rough = min(0.86, rough + rm * 0.25)
                    metal *= (1.0 - rm * 0.65)
                    ao *= (1.0 - rm * 0.14)
                    relief -= rm * 7.0
                jc = max(0.0, min(1.0, j))
                drip = max(0.0, 0.22 + s*1.10 + a*0.38) * (0.28 + 0.72 * (jc ** 1.45))
                soot_cap = 0.42 if rustic else (0.44 if heavy_rust else 0.30)
                soot = min(soot_cap, drip * 0.42 + max(0.0, jc - 0.56) * 0.32)
                soot_rgb = (24, 20, 17) if rustic else (26, 22, 18)
                color = tuple(k*(1.0 - soot) + q*soot for k, q in zip(color, soot_rgb))
                ao *= (1.0 - soot * 0.34)
            grime = max(0, j-.56)*max(0, .52+a+b*.53) if paint else 0
            if name == 'rustic_lab_frame':
                # Oxide accumulates unevenly under the rolled flanges.
                oxide = min(.83, max(0., .25 - 1.17*edge + .65*a + .34*b + .13*d))
                color = tuple(k*(1.-oxide)+q*oxide for k,q in zip(color, (93, 48, 25)))
                metal *= 1.-oxide
                rough += oxide*.29
            if name == 'lab_smoke':
                # Dust concentrates along the edge seals of each triangular pane.
                seal = min(j, (i - .5*j)*.89, (1-i - .5*j)*.89)
                haze = max(0., .16 - seal + .046*a + .027*b) * 2.6
                rough += haze
                color = tuple(k + haze*48 + a*19 + s*4 for k in rgb)
            if name == 'cryo_glass':
                frost = max(0., min(1., .49 - 3.8*edge + .43*a + .24*b + .22*s))
                rough += frost*.48
                color = tuple(k + frost*q for k,q in zip(rgb, (86, 106, 110)))
                relief += frost*7
            scale = .08 if name in BLEND or name in ('cryo_glass', 'bio_glass') else (.23 if name == 'chrome' else 1)
            variation = (a*.19+b*.13+d*.14)*scale
            c[x,y] = tuple(max(0, min(255, round(k*(1+variation-grime*.65)))) for k in color)
            ro_val = max(0.0, min(1.0, rough+variation*.4+grime*.19+soot*.12))
            ao_val = max(0.0, min(1.0, ao))
            mt_val = max(0.0, min(1.0, metal))
            m[x,y] = (int(255*ao_val), int(255*ro_val), round(255*mt_val))
            pit_h = 0 if name in (
                'bio_vat', 'bio_glass', 'biolab_flesh', 'biolab_flesh_dark', 'biolab_bellows', 'biolab_vial', 'biolab_bulb',
                'fluorine_pool', 'lithium_ice', 'lithium_ice_deep', 'crude_tar',
            ) else ((b*11+d*8) if weathered and name not in GLOW else ((b*9+d*6) if cliff_stone else (b*7+d*6)))
            h[x,y] = max(0, min(255, int(relief+pit_h*scale)))
    normal = Image.new('RGB',(N,N),(128,128,255))
    pix, h = normal.load(), height.filter(ImageFilter.GaussianBlur(.84)).load()
    for y in range(1,N-1):
        for x in range(1,N-1):
            u,v = (h[x-1,y]-h[x+1,y])*.035, (h[x,y+1]-h[x,y-1])*.035
            k = 127/math.sqrt(u*u+v*v+1)
            pix[x,y] = (round(128+k*u),round(128+k*v),round(128+k))
    return col, orm, normal


@lru_cache
def textures(indices):
    images = [Image.new('RGB',(4*N,4*N)) for _ in range(3)]
    for i, index in enumerate(indices):
        name = list(PALETTE)[index]
        spec = PALETTE[name]
        for atlas, patch in zip(images,tile(name,spec)):
            atlas.paste(patch,(i%4*N,i//4*N))
    result = []
    for image in images:
        stream = BytesIO()
        image.save(stream, 'PNG')
        result.append(stream.getvalue())
    return result
