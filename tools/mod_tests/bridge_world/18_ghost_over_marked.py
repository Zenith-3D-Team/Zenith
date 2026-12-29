# Bridge test slice 18: a plain ghost goes where only things marked for deconstruction stand (building.lua build_ghost).

fresh_world()
send({"t": "hello", "v": 1, "sid": "gm18", "w": 1})
tick(4)
take()
gm_me = g.storage.f3d.puppet
gm_x, gm_y = math.floor(gm_me.position.x), math.floor(gm_me.position.y)
for gm_i in (-1, 0, 1):
    for gm_j in (-1, 0, 1):
        F.charted[f"{math.floor(gm_x / 32) + gm_i},{math.floor(gm_y / 32) + gm_j}"] = True


def gm_place(n, marked):
    at = (gm_x + 3.5 + 3 * n, gm_y + 3.5)
    tree = spawn("tree-01", *at)
    if marked:
        tree.order_deconstruction("player")
    send({"t": "build", "item": "wooden-chest", "x": fixed(at[0]), "y": fixed(at[1]), "d": 0, "ghost": 1})
    tick(3)
    take()
    return len([e for e in F.surface.entities.values() if e.type == "entity-ghost" and e.position.x == at[0]
                and e.position.y == at[1]])


check(gm_place(0, True) == 1, "18: a ghost goes over a tree marked for removal")
check(gm_place(1, False) == 0, "18: not over one that isn't")
