"""Generate original transparent plant sprites for the Nauvis ground pack.

Run with Python and Pillow. The blades are painted from their roots outward
with folds and colour variation, leaving illumination and shadows to Zenith.
"""
from argparse import ArgumentParser
from math import cos, sin, pi, tau
from pathlib import Path
from random import Random

from PIL import Image, ImageDraw

from pack_file import PLACEHOLDERS


OUT = PLACEHOLDERS / 'decoratives'
KINDS = ('green-hairy-grass', 'brown-hairy-grass', 'green-small-grass',
         'green-carpet-grass', 'brown-carpet-grass', 'green-bush-mini',
         'green-asterisk', 'brown-asterisk')
VARIANTS = 4
AA = 4

# Dark roots, blades, tips and seed husks. Colours in sRGB.
OLIVE = ((49, 42, 19), (94, 101, 34), (154, 147, 72), (180, 145, 77))
SAGE = ((38, 41, 20), (71, 88, 36), (141, 145, 84), (162, 136, 76))
STRAW = ((55, 37, 22), (123, 85, 42), (176, 124, 71), (194, 154, 97))
RUSSET = ((60, 35, 21), (103, 67, 36), (153, 103, 58), (170, 129, 72))
TEAL = ((36, 42, 20), (91, 106, 43), (152, 156, 88), (176, 135, 75))


def tone(rgb, value=1.):
    return tuple(min(255, round(c*value)) for c in rgb)


def mix(a, b, f):
    return tuple(x + (y-x)*f for x, y in zip(a, b))


class Plant:
    def __init__(self, name, variant):
        self.rng = Random(f'Wilds plant/{name}/{variant}')
        self.size = ((512, 512) if 'carpet' in name else (256, 256)) if 'grass' in name else (128, 96)
        self.canvas = Image.new('RGBA', tuple(i*AA for i in self.size))
        self.pen = ImageDraw.Draw(self.canvas)
        self.palette = (STRAW if variant % 2 else RUSSET) if name.startswith('brown') else (
            OLIVE if variant % 2 else SAGE)
        self.wind = (-1 if variant % 2 else 1) * self.rng.uniform(.19, .49)
        self.ripe = (variant-1)/3
        self.wiry = 'hairy' in name
        self.short = 'small' in name

    def poly(self, points, colour):
        self.pen.polygon([(round(x*AA), round(y*AA)) for x, y in points], fill=colour)

    def leaf(self, start, end, bend, width, colour, *, broad=False):
        """Two curved faces meeting at an off-centre rib; tapered or lanceolate."""
        dx, dy = end[0]-start[0], end[1]-start[1]
        length = max(.01, (dx*dx + dy*dy)**.5)
        nx, ny = -dy/length, dx/length
        steps = 8 if width > 3 else 6
        crease = self.rng.uniform(-.28, .28)
        fold = self.rng.choice((-1, 1)) * self.rng.uniform(.12, .26)
        turn = self.rng.uniform(.53, .95)
        root, tip = self.palette[0], self.palette[2]
        for i in range(steps+1):
            t = i/steps
            x = start[0] + dx*t + bend[0]*(4*t*(1-t))
            y = start[1] + dy*t + bend[1]*(4*t*(1-t))
            # A narrow twist breaks the light on the outer third of an arched blade.
            spread = sin(pi*t)**.74 if broad else (1-t)**.53 * (.54+.65*sin(pi*t))
            if not broad:
                spread *= .72 + .28 * min(1., abs(t-turn)*8)
            half = .5*width*spread
            k = crease + .20 * sin(pi*(2.*t-turn))
            edge = [(x+nx*half*s, y+ny*half*s) for s in (-1., k, 1.)]
            if i:
                c = mix(mix(root, colour, min(.98, .27+1.18*t)), tip, .33*t*t)
                light = fold if t < turn or broad else -fold
                for side in (0, 1):
                    self.poly([prev[side], prev[side+1], edge[side+1], edge[side]],
                              tone(c, 1 + light*(1-2*side)))
                if width > 2.65:
                    # A broken midrib on the blades that survive downsampling.
                    rib = mix(c, self.palette[3], .26*t*t)
                    self.pen.line([(round(x*AA), round(y*AA)) for x, y in (prev[1], edge[1])],
                                  tone(rib, 1.22), width=2)
            prev = edge

    def tuft(self, x, y, w, h, blades, dry=False):
        r = self.rng.uniform
        _, mid, tip, husk = self.palette
        vigour = r(.81, 1.13)
        sway = self.wind + r(-.18, .18)
        straw = (.22 if dry else .026) + .22*self.ripe + r(.0, .09)
        # The outer blades collapse and curl. Newer blades stand near the centre.
        for j in range(blades):
            angle = r(-1., 1.)
            extension = r(.42, .98) if j % 3 else r(.7, 1.)
            side = (angle + sway*(1-abs(angle))) * w * extension
            rise = (1.-abs(angle)**1.5*r(.80, 1.06))*h*extension
            start = (x + r(-.16, .16)*w, y + r(-.04, .065)*h)
            end = (x + side, y - rise)
            flex = -side*r(.07, .33) + w*r(-.16, .16)
            curl = -h*r(.12, .52)*abs(angle)
            c = mix(mid, husk if r(0, 1) < straw else tip, r(.04, .62))
            c = tone(c, vigour*r(.58, 1.14))
            width = max(1.24, w*r(.044, .107)) * (.83 if self.wiry else 1.17 if self.short else 1.)
            self.leaf(start, end, (flex, curl), width, c)
        if blades > 19 and self.rng.random() < (.64 if dry else .20) + self.ripe*.45:
            # The seed heads follow the curve of a single long stalk.
            for _ in range(self.rng.randint(2, 4)):
                axis = max(-.78, min(.78, sway*.68+r(-.53, .53)))
                tip_x, tip_y = x + w*axis, y - h*r(.86, 1.045)
                self.leaf((x, y), (tip_x, tip_y), (-axis*w*.16, 0.), 1.52, husk)
                for i in range(6):
                    t = i * .029
                    p = (tip_x - w*axis*t*(1.+.64*(1.-t)), tip_y + (y-tip_y)*t)
                    q = (p[0] + ((-1)**i*.065+.07*axis)*w, p[1] - h*r(.04, .077))
                    self.leaf(p, q, (0., 0.), 1.72, tone(husk, r(.81, 1.19)), broad=True)

    def tussock(self, x, y, radius, drift, dry):
        """Foreshortened, spreading leaves for the distant ground view."""
        r = self.rng.uniform
        _, blade, tip, husk = self.palette
        hue = mix(blade, husk, r(.13, .43) if dry else r(.02, .16))
        # Low, broken outer leaves lie under the new central growth.
        for j in range(self.rng.randint(16, 24)):
            a = 2.4*j + r(-.39, .39)
            reach = radius * r(.62, 1.07) * (1.-j*.023)
            dx, dy = reach*(.77*cos(a) + drift), reach*(.77*sin(a)-.24)
            curve = r(-.23, .23)
            root = (x+r(-.09, .09)*radius, y+r(-.09, .09)*radius)
            snag = j < 3 or self.rng.random() < .12*self.ripe
            colour = mix(hue, husk if snag else tip, r(.16, .57))
            width = max(1.28, r(.064, .14)*radius)
            self.leaf(root, (x+dx, y+dy), (-curve*dy, dx*curve-.14*radius),
                      width, tone(colour, r(.64, 1.14)), broad=snag or self.short)

    def runner(self, x, y, reach, angle, dry):
        """A crooked, ground-hugging shoot with alternating hooked leaves."""
        r = self.rng.uniform
        dx, dy = reach*cos(angle), .76*reach*sin(angle)
        bend = r(-.18, .18)
        self.leaf((x, y), (x+dx, y+dy), (-dy*bend, dx*bend), 1.6, self.palette[1])
        for i in range(13):
            t = (i+1)/14
            b = bend*4*t*(1-t)
            start = x + dx*t - dy*b, y + dy*t + dx*b
            a = angle + (-1)**i*r(.63, 1.5)
            length = reach*r(.17, .41) * (1.24 - .64*t)
            u, v = cos(a)*length, sin(a)*length*.78
            tip = self.palette[3 if dry or i % 5 == 0 else 2]
            c = mix(self.palette[1], tip, r(.07, .55))
            self.leaf(start, (start[0]+u, start[1]+v), (-v*.2, u*.18-length*.22),
                      max(1.25, length*.14), tone(c, r(.72, 1.07)))

    def meadow(self, name):
        """A continuous overhead patch and four upright blade bunches share a single atlas.

        Layout is shared with the meadow style in decorative_carpet.gdshader.
        Keep clear gutters for mipmaps and pin the front-view crowns to a common baseline.
        """
        dry = name.startswith("brown")
        carpet = "carpet" in name
        r = self.rng.uniform
        cell = self.size[0] // 4
        # Uneven islands of growth. The camera can pull all the way back to
        # this painting without revealing the grid of the old upright clumps.
        phase = r(0., tau)
        count = self.rng.randint(7, 9) if carpet else self.rng.randint(2, 4)
        spots = []
        for i in range(count):
            angle = phase + i*2.40 + r(-.36, .36)
            d = (i/count)**.55 * r(.72, 1.02)
            cx, cy = 2 + 1.42*d*cos(angle), 1.59 + 1.08*d*sin(angle)
            # Runners occupy the gaps between clumps. Hair grass spreads in longer,
            # narrower drifts. Keep both well inside the overhead atlas rectangle.
            for _ in range(3 if self.wiry else 2):
                a = phase + r(-.7, .7) if self.wiry else r(0, tau)
                reach = r(.56, .91) if self.wiry else r(.28, .55)
                x = min(3.13, max(.87, cx + r(-.18, .18))) - .54*reach*cos(a)
                y = min(2.34, max(.68, cy + r(-.12, .12))) - .4*reach*sin(a)
                self.runner(x*cell, y*cell, reach*cell, a, dry)
            for _ in range(self.rng.randint(6, 10) if carpet else self.rng.randint(3, 6)):
                x = min(3.5, max(.50, cx + self.rng.gauss(0, .22)))
                y = min(2.75, max(.58, cy + self.rng.gauss(0, .16)))
                spots.append((y, x))
        for y, x in sorted(spots):
            w = cell*r(.16, .31) if carpet else cell*r(.22, .39)
            drift = .21*sin(phase+x) + r(-.14, .14)
            w = min(w, (y-.10)*cell*.79, (2.96-y)*cell*1.31)
            self.tussock(x*cell, y*cell, w, drift, dry)
        # Several distinct roots per bunch, short blades sheltering the taller ones.
        # The tip colour varies together across a patch instead of sparkly white flecks.
        for i in range(4):
            x, y = (i+.5)*cell, 3.88*cell
            self.wind = r(-.44, .44)
            self.tuft(x, y, cell*.398, cell*r(.65, .73), self.rng.randint(27, 36), dry)
            for side in (-1., 1.):
                self.tuft(x + side*cell*r(.11, .22), y + r(-.02, .018)*cell,
                          cell*r(.16, .222), cell*r(.24, .54), self.rng.randint(9, 15), dry)
            if self.short or i != 1:
                self.tuft(x + cell*r(-.09, .09), y, cell*.225, cell*r(.30, .49), 10, dry)

    def rosette(self, x, y, radius):
        r = self.rng.uniform
        phase = r(0, tau)
        for j in range(10):
            a = j*2.4 + phase + r(-.25, .25)
            length = radius*(1.-j*.065)*r(.83, .96)
            self.runner(x, y, length, a, self.palette in (STRAW, RUSSET))

    def bush(self):
        r = self.rng.uniform
        self.palette = TEAL
        for i in range(14):
            a = 2.4*i + r(-.24, .24)
            reach = 36*(1-i*.061)*r(.81, 1.02)
            x, y = 64 + reach*cos(a), 46 + reach*.72*sin(a)
            self.leaf((64, 53), (x, y), (r(-5, 5), -4), 2., RUSSET[1])
            for j in range(6):
                b = j*2.4+a
                size = r(12, 20)
                p = (x+r(-3, 3), y+r(-3, 3))
                q = (p[0]+size*cos(b), p[1]+size*.78*sin(b)-1)
                c = mix(TEAL[1], TEAL[2], r(.0, .65))
                self.leaf(p, q, (0., -2.4), size*r(.57, .84), tone(c, r(.69, 1.15)), broad=True)

    def make(self, name):
        if 'grass' in name:
            self.meadow(name)
        elif 'bush' in name:
            self.bush()
        elif 'asterisk' in name:
            self.rosette(64, 49, self.rng.uniform(48, 54))
        return self.canvas.resize(self.size, Image.Resampling.LANCZOS)


def build(out):
    out.mkdir(parents=True, exist_ok=True)
    for name in KINDS:
        for n in range(1, VARIANTS+1):
            image = Plant(name, n).make(name)
            # Ignore only the faint fringe introduced by the Lanczos filter.
            alpha = image.getchannel('A').point(lambda a: 255 if a >= 8 else 0)
            bounds = alpha.getbbox()
            if not bounds or min(bounds[0], bounds[1], image.width - bounds[2],
                                 image.height - bounds[3]) < 2:
                raise ValueError(f'Empty or clipped sprite: {name}-{n}')
            if 'grass' in name:
                cell = image.width // 4
                for i in range(4):
                    area = alpha.crop((i*cell, 3*cell, (i+1)*cell, 4*cell)).getbbox()
                    if not area or min(area[0], area[1], cell-area[2], cell-area[3]) < 1:
                        raise ValueError(f'Blade clump {i} touches an atlas edge: {name}-{n}')
            image.save(out / f'{name}-{n}.png', optimize=True)


if __name__ == '__main__':
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, default=OUT)
    build(parser.parse_args().out)
