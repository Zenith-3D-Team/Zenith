"""Glowing slits and mouths that can be seen, and the check that they can.

A light laid inside a solid box shows nothing: Factorio's fusion reactor glows through a dozen slits, ours had twelve
plasma blocks buried in their own frames. So a slit here is a single sheet of the glowing material a little over the
surface it lies on, between four bars that stand prouder still, and `hidden_glow` says which glowing triangles have
something opaque in front of them.
"""
from math import cos, sin, tau

import finish
from forge import add, cross, dot, godot, mul, sub, unit

LIFT = .025  # tiles the glowing sheet lies over its surface
RAIL = .05   # width of a bar round it
PROUD = .055  # and how far that stands over the surface
SEEN = .15   # nothing opaque this near in front of a glowing triangle


def quad(part, mat, points, outward):
    """A flat face seen from the side `outward` points to."""
    if dot(cross(sub(points[1], points[0]), sub(points[2], points[0])), outward) < 0:
        points = points[::-1]
    part.face(mat, points)


def slit(body, glow, path, across, half, frame, mat="plasma"):
    """A glowing slit along `path`, [(point on the surface, its normal), ...], `half` wide to either side along
    `across` (a unit vector, the same all along)."""
    def at(k, side, lift):
        point, normal = path[k]
        return add(point, add(mul(across, side), mul(normal, lift)))

    for k in range(len(path) - 1):
        out = add(path[k][1], path[k + 1][1])
        quad(glow, mat, [at(k, -half, LIFT), at(k + 1, -half, LIFT), at(k + 1, half, LIFT), at(k, half, LIFT)], out)
        for s in (-1, 1):
            near, far = s * half, s * (half + RAIL)
            quad(body, frame, [at(k, near, PROUD), at(k + 1, near, PROUD), at(k + 1, far, PROUD), at(k, far, PROUD)], out)
            quad(body, frame, [at(k, near, -.02), at(k + 1, near, -.02), at(k + 1, near, PROUD), at(k, near, PROUD)], mul(across, -s))
            quad(body, frame, [at(k, far, -.05), at(k + 1, far, -.05), at(k + 1, far, PROUD), at(k, far, PROUD)], mul(across, s))
    for k, before in ((0, 1), (len(path) - 1, len(path) - 2)):
        point, normal = path[k]
        end = mul(unit(sub(point, path[before][0])), RAIL * .5)
        middle = add(add(point, end), mul(normal, (PROUD - .05) * .5))
        body.beam(frame, add(middle, mul(across, -half - RAIL)), add(middle, mul(across, half + RAIL)), RAIL, PROUD + .05, up=normal)


def mouth(glow, centre, normal, radius, segs=10, mat="plasma"):
    """A glowing disc, seen from the side `normal` points to."""
    u = unit(cross((0, 0, 1) if abs(normal[2]) < .9 else (0, 1, 0), normal))
    v = cross(normal, u)
    glow.face(mat, [add(centre, add(mul(u, radius * cos(tau * i / segs)), mul(v, radius * sin(tau * i / segs)))) for i in range(segs)])


def _triangles(model, glowing):
    """The model's triangles at rest, in its own place, of glowing materials or of the opaque rest; with their normals."""
    import numpy as np
    points = []
    for part in model.parts:
        pivot = np.array(godot(part.pivot))
        turn = np.eye(3)
        if part.motion:
            shift, angle = part.motion(0)
            pivot = pivot + np.array(godot(shift))
            x, y, z = godot(part.axis)
            c, s = cos(angle), sin(angle)
            k = np.array([[0, -z, y], [z, 0, -x], [-y, x, 0]])
            turn = np.eye(3) + s * k + (1 - c) * (k @ k)
        for key, (vertices, indices) in part.groups.items():
            if (key in finish.GLOW) != glowing or key in finish.BLEND:
                continue
            xyz = np.array([v[0] for v in vertices]) @ turn.T + pivot
            points.append(xyz[np.array(indices).reshape(-1, 3)])
    out = np.concatenate(points) if points else np.zeros((0, 3, 3))
    normals = np.cross(out[:, 1] - out[:, 0], out[:, 2] - out[:, 0])
    return out, normals / np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1e-12)


def hidden_glow(model, reach=SEEN):
    """The middles (x, height, south) of glowing triangles with an opaque one in front, within `reach` along their
    normal. A face turned away from the viewer hides nothing: it isn't drawn."""
    import numpy as np
    glow, out = _triangles(model, True)
    solid, facing = _triangles(model, False)
    a, e1, e2 = solid[:, 0], solid[:, 1] - solid[:, 0], solid[:, 2] - solid[:, 0]
    hidden = []
    for tri, ray in zip(glow, out):
        middle = tri.mean(axis=0)
        p = np.cross(ray, e2)
        det = np.einsum("ij,ij->i", e1, p)
        front = np.einsum("ij,j->i", facing, ray) > .05
        with np.errstate(divide="ignore", invalid="ignore"):
            inv = 1.0 / det
            t = middle - a
            u = np.einsum("ij,ij->i", t, p) * inv
            q = np.cross(t, e1)
            v = np.einsum("ij,j->i", q, ray) * inv
            far = np.einsum("ij,ij->i", e2, q) * inv
            hit = front & (np.abs(det) > 1e-12) & (u >= 0) & (v >= 0) & (u + v <= 1) & (far > 1e-4) & (far < reach)
        if hit.any():
            hidden.append(tuple(round(float(x), 2) for x in middle))
    return hidden


def check_glow(model, reach=SEEN):
    """Fails when a glowing triangle can't be seen from in front; says how many there are."""
    hidden = hidden_glow(model, reach)
    assert not hidden, f"{model.name}: {len(hidden)} glowing triangles are behind something: {hidden[:6]}"
    return len(_triangles(model, True)[0])
