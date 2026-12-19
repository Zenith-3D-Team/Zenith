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


def coupling(part, face, normal, profile, horizontal=False):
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
    band('iron', .253, inner*.69, .118, neck)
    band('iron', .118, neck, depth, neck)
    band('iron', depth, neck, depth, outer+bevel)
    band('rustic_steel', depth, outer+bevel, .009 if bevel else 0, outer+bevel)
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
        root = [at(depth,u+radius*cos(a-j*tau/sides),
                   v+radius*sin(a-j*tau/sides)) for j in range(sides)]
        part.face('rustic_steel',end)
        for j in range(sides):
            part.face('black',[root[j-1],root[j],end[j],end[j-1]])
