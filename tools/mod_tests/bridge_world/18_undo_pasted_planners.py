# Bridge test slice 18: what goes into the undo list after Shift+left click (planners.lua paste_settings), a right-drag
# with an upgrade planner that maps nothing, and a blueprint in a book in a book.

fresh_world()
send({"t": "hello", "v": 1, "sid": "up18", "w": 1})
tick(4)
take()
up_me = g.storage.f3d.puppet
up_x, up_y = math.floor(up_me.position.x), math.floor(up_me.position.y)
for up_i in (-1, 0, 1):
    for up_j in (-1, 0, 1):
        F.charted[f"{math.floor(up_x / 32) + up_i},{math.floor(up_y / 32) + up_j}"] = True


def up_do(cmd):
    send(cmd)
    tick(3)
    return take()


def up_paste(src, dst):
    return up_do({"t": "paste_settings", "f": list(target_of(src).values()), **target_of(dst)})


def up_hist(msgs):
    return [m for m in of_type(msgs, "hist") if m["what"] == "settings"]


def up_recipe(e):
    r = e.get_recipe()
    return r[0].name if r and r[0] else None


# --- only a paste that changed something is one to undo ----------------------------------------------------------------
up_src = spawn("assembling-machine-1", up_x + 3.5, up_y + 3.5, force="player")
up_dst = spawn("assembling-machine-1", up_x + 7.5, up_y + 3.5, force="player")
up_foe = spawn("assembling-machine-1", up_x + 11.5, up_y + 3.5, force="enemy")
up_box = spawn("wooden-chest", up_x + 3.5, up_y + 7.5, force="player")
up_src.set_recipe("iron-gear-wheel")
up_foe.set_recipe("transport-belt")
up_got = up_hist(up_paste(up_src, up_foe))
check(not up_got and up_recipe(up_foe) == "transport-belt",
      f"18: a refused paste onto another force's machine is nothing to undo: {up_got}")
up_got = up_hist(up_paste(up_src, up_box))
check(not up_got, f"18: nor is one the target can't take: {up_got}")
up_got = up_hist(up_paste(up_src, up_dst))
check(len(up_got) == 1 and up_recipe(up_dst) == "iron-gear-wheel", f"18: a paste that changes the target is: {up_got}")
up_again = up_hist(up_paste(up_src, up_dst))
check(not up_again, f"18: pasting the same settings again isn't another: {up_again}")

# --- a right-drag with a planner that has nothing to reverse upgrades nothing ------------------------------------------
up_belt = spawn("transport-belt", up_x + 0.5, up_y + 10.5, force="player")
F.upgrades = lua.table_from({"transport-belt": "fast-transport-belt"})  # (what a blank planner does)
up_me.get_main_inventory().insert(lua.table_from({"name": "upgrade-planner", "count": 1}))
up_inv = up_me.get_main_inventory()
up_slot = next(i for i in range(1, 200) if up_inv[i].valid_for_read and up_inv[i].name == "upgrade-planner")
up_area = {"x1": fixed(up_x), "y1": fixed(up_y + 10), "x2": fixed(up_x + 1), "y2": fixed(up_y + 11)}


def up_marked():
    return F.upgrade_marks[up_belt] is not None


up_msgs = up_do({"t": "upgrade", "i": up_slot, "down": 1, **up_area})
check(not up_marked() and "This upgrade planner has nothing to downgrade" in texts(up_msgs),
      f"18: a blank planner's right-drag marks nothing and says why: {up_marked()} {texts(up_msgs)}")
up_do({"t": "upgrade", "i": up_slot, **up_area})
check(up_marked(), "18: (dragged the usual way it still upgrades)")
up_do({"t": "upgrade", "i": up_slot, "cancel": 1, **up_area})
up_inv[up_slot].set_mapper(1, "to", lua.table_from({"type": "entity", "quality": "rare"}))
up_do({"t": "upgrade", "i": up_slot, "down": 1, **up_area})
check(not up_marked(), "18: nor does one with a quality and no entity")

# --- a book in a book stands for the blueprint open in it --------------------------------------------------------------
up_me.get_main_inventory().insert(lua.table_from({"name": "blueprint-book", "count": 1}))
up_book = next(i for i in range(1, 200) if up_inv[i].valid_for_read and up_inv[i].name == "blueprint-book")
up_inv[up_book].import_stack("0FAKE|blueprint-book|outer|")
up_pages = up_inv[up_book].get_inventory(g.defines.inventory.item_main)
up_pages[1].import_stack("0FAKE|blueprint-book|inner|")
up_inner = up_pages[1].get_inventory(g.defines.inventory.item_main)
up_inner[1].import_stack("0FAKE|blueprint|in|wooden-chest")
F.blueprint = lua.table_from([{"name": "wooden-chest", "x": 0, "y": 0}], recursive=True)
up_msgs = up_do({"t": "blueprint", "i": up_book, "x": fixed(up_x + 0.5), "y": fixed(up_y + 14.5), "d": 0, "bm": 1})
up_made = [e for e in F.surface.entities.values() if e.type == "entity-ghost" and e.ghost_name == "wooden-chest"]
check(len(up_made) == 1 and "That isn't a blueprint" not in texts(up_msgs),
      f"18: the blueprint in the book in the book is placed: {len(up_made)} {texts(up_msgs)}")
