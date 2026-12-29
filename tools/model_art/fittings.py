"""Pipe interfaces measured at the tile boundary, in Blender coordinates.

The artist pack uses a flat 16-sided joint. Other pipe kits have different
heights, bevels or even different sections in the two world directions.
The generator picks a profile without changing the client's pack resolver.
"""
from math import cos, pi, sin, tau

# axis height, radius at face, lip opening, facets, extra radius at rear of bevel
PROFILES = {
    'zenith': (.5, .45, .36, 16, 0.),
    'fue5': (.378, .369075, .30555, 20, .008925),
    'placeholders': (.42, .40, .30, 14, .007),
    'cozy': (.38, .27, .21, 10, .015),
}
DIRECTIONAL = {'placeholders', 'cozy'}


def section(profile, horizontal):
    if horizontal and profile == 'placeholders':
        return .42, .34, .27, 14, .006
    return PROFILES[profile]


def coupling(part, face, normal, profile, horizontal=False, *, flush=False):
    """One grounded end casting with a recessed throat. No geometry beyond face."""
    nx, ny = normal
    height, outer, inner, count, bevel = section(profile, horizontal)
    phase = pi/count if profile == 'cozy' and horizontal else 0
    depth = .050 if profile == 'zenith' else .064
    # Cover the transition from a small pump regulator or rectangular steam
    # header to the full pipe bore. Use matching end circles in both axes.
    def at(d, side=0., lift=0.):
        return face[0]-nx*d-ny*side, face[1]-ny*d+nx*side, height+lift

    def band(material, back, r0, front, r1):
        def vertex(i,d,r):
            a = phase + i*tau/count
            return at(d, r*cos(a), r*sin(a))
        for i in range(count):
            part.face(material, [vertex(i,back,r0),vertex(i+1,back,r0),
                                 vertex(i+1,front,r1),vertex(i,front,r1)])

    neck = inner*.98
    # The heavier flush casting runs up to the bolt heads. Only the hex
    # faces show on its back, with the same pitch and end plane as the studs.
    back = depth + .037 if flush else depth
    if flush:
        band('iron', .253, inner*.69, back, neck)
    else:
        band('iron', .253, inner*.69, .118, neck)
        band('iron', .118, neck, depth, neck)
    band('iron', back, neck, back, outer+bevel)
    band('rustic_steel', back, outer+bevel, .009 if bevel else 0, outer+bevel)
    if bevel:
        band('iron', .009, outer+bevel, 0, outer)
    band('iron', 0, outer, 0, inner)
    # A legacy south-facing underground pipe ends in a bare 0.26-radius
    # barrel. Seat it on the north gasket inside the wider 0.30 socket.
    if profile == 'placeholders' and normal == (0,1) and not horizontal:
        # Bridge the fourteen-sided flange to the sixteen-sided pipe lip.
        rim = [at(0,inner*cos(i*tau/count),inner*sin(i*tau/count)) for i in range(count+1)]
        lip = [at(0,.26*cos(i*tau/16),.26*sin(i*tau/16)) for i in range(17)]
        i = j = 0
        while i < count or j < 16:
            if (i+1)*16 <= (j+1)*count:
                part.face('rubber', [rim[i],rim[i+1],lip[j]])
                i += 1
            else:
                part.face('rubber', [rim[i],lip[j+1],lip[j]])
                j += 1
        inner, count = .26, 16
    band('black', 0, inner, .087, inner*.80)
    # This back wall is inside the socket, leaving the edge free for a live
    # pipe, opposing generator or the client's optional blind cover.
    part.face('rubber', [at(.087,inner*.80*cos(phase+i*tau/count),
                           inner*.80*sin(phase+i*tau/count)) for i in range(count)])
    # Use the straight pipe's bolt circle. Some artist elbows clock the
    # fasteners half a pitch away from it, as on their own pipe-to-pipe joins.
    bolts, offset, pitch, radius, sides = {
        'zenith': (12, 0., .405, .028, 6),
        'fue5': (12, .5, .343, .022, 4),
    }.get(profile, (8, .5, (outer+inner)*.5, .020, 6))
    if profile == 'placeholders':
        pitch = .305 if horizontal else .365
    for i in range(bolts):
        a = (i+offset)*tau/bolts
        u,v = pitch*cos(a), pitch*sin(a)
        # A single open-bottom extrusion, aligned radially on the bolt circle.
        end = [at(depth+.039,u+radius*cos(a-j*tau/sides),
                  v+radius*sin(a-j*tau/sides)) for j in range(sides)]
        part.face('rustic_steel',end)
        if flush:
            continue
        root = [at(depth,u+radius*cos(a-j*tau/sides),
                   v+radius*sin(a-j*tau/sides)) for j in range(sides)]
        for j in range(sides):
            part.face('black',[root[j-1],root[j],end[j],end[j-1]])


def heat_pipe_junction(p, x, y, dx, dy):
    """Twin copper heat-pipe socket flush at tile edge matching orbital_infra.py heat-pipe."""
    # Exact heat-pipe cross-section: side=+-0.09, z=0.085, r=0.076, brass saddle 0.28x0.06.
    nx, ny = -dy, dx
    p0 = (x - dx * 0.62, y - dy * 0.62, 0.085)
    p1 = (x, y, 0.085)
    is_x = abs(dx) > abs(dy)
    # Brass saddle plate under twin copper bars (kept strictly flush at tile boundary).
    cx_s, cy_s = x - dx * 0.31, y - dy * 0.31
    p.box("rustic_brass", (cx_s, cy_s, 0.03), (0.62 if is_x else 0.28, 0.28 if is_x else 0.62, 0.06))
    for side in (-0.09, 0.09):
        a = (p0[0] + nx * side, p0[1] + ny * side, 0.085)
        b = (p1[0] + nx * side, p1[1] + ny * side, 0.085)
        p.cyl("rustic_copper", a, b, 0.076, 8)
    # Bolted cast-iron socket collar slightly recessed inward so bars project flush to edge.
    cx, cy = x - dx * 0.14, y - dy * 0.14
    p.box("iron", (cx, cy, 0.095), (0.20 if is_x else 0.40, 0.40 if is_x else 0.20, 0.19))
    p.box("charcoal", (cx + dx * 0.08, cy + dy * 0.08, 0.09), (0.04 if is_x else 0.30, 0.30 if is_x else 0.04, 0.15))
    for kx in (-1, 1):
        bx = cx + (0.0 if is_x else kx * 0.14)
        by = cy + (kx * 0.14 if is_x else 0.0)
        p.cyl("rustic_steel", (bx, by, 0.185), (bx, by, 0.205), 0.018, 4)
