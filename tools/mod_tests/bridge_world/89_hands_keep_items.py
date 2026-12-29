# Bridge test slice 89_hands_keep_items.py
# Moving things by hand (scripts/stacks.lua): whatever key, button or window moves an item, it stays what it was. In
# Factorio fruit keeps its age wherever it goes; moved by name and count it came out fresh again. Checked: half-spoiled
# fruit is half spoiled after every way Zenith has to move it, and none is made or lost; damaged things stay damaged, a
# half-empty magazine stays half empty; a part-stack onto one of another age averages by count, as the game does.

fresh_world()

send({"t": "hello", "v": 1, "sid": "hk", "w": 1})
tick(30)
take()
hk_c = g.storage.f3d.puppet
hk_main = hk_c.get_main_inventory()
hk_trash = hk_c.get_inventory(g.defines.inventory.character_trash)
hk_chest = spawn("wooden-chest", 3.5, 0.5, force="player")
hk_belt = spawn("transport-belt", 0.5, 3.5, force="player", direction=4)
hk_arm = spawn("bulk-inserter", 3.5, 3.5, force="player")
hk_box = hk_chest.get_inventory(g.defines.inventory.chest)
hk_clear = lua.eval("""function(...)
  for _, inv in ipairs({ ... }) do for i = 1, #inv do inv[i].clear() end end
end""")
hk_line_clear = lua.eval("function(line) while #line > 0 do line[1].clear() end end")
# {count, mean spoil, least, most} of the fruit in an inventory or on a line
hk_read = lua.eval("""function(inv)
  local n, sum, lo, hi = 0, 0, 1, 0
  for i = 1, #inv do
    local st = inv[i]
    if st.valid_for_read and st.name == "yumako" then
      n, sum = n + st.count, sum + st.count * st.spoil_percent
      lo, hi = math.min(lo, st.spoil_percent), math.max(hi, st.spoil_percent)
    end
  end
  return n, n > 0 and sum / n or 0, lo, hi
end""")
hk_lines = [hk_belt.get_transport_line(1), hk_belt.get_transport_line(2)]


def hk_fruit(n=10, spoil=0.5):
    return lua.table_from({"name": "yumako", "count": n, "spoil_percent": spoil})


def hk_reset():
    hk_clear(hk_main, hk_trash, hk_box)
    for line in hk_lines:
        hk_line_clear(line)
    hk_arm.held_stack.clear()
    lua.execute("for i = #F.spilled, 1, -1 do F.spilled[i] = nil end")
    F.inventory_space = 1000


def hk_everywhere():
    n, bad = 0, []
    for name, inv in (("bag", hk_main), ("trash", hk_trash), ("chest", hk_box), ("lane 1", hk_lines[0]), ("lane 2", hk_lines[1])):
        count, mean, lo, hi = hk_read(inv)
        n += count
        if count and (lo != 0.5 or hi != 0.5):
            bad.append((name, count, mean))
    if hk_arm.held_stack.valid_for_read:
        n += hk_arm.held_stack.count
        if hk_arm.held_stack.spoil_percent != 0.5:
            bad.append(("hand", hk_arm.held_stack.count, hk_arm.held_stack.spoil_percent))
    for s in F.spilled.values():
        n += s.count
        if s.spoil_percent != 0.5:
            bad.append(("ground", s.count, s.spoil_percent))
    return n, bad


def hk_bag(n=10):
    hk_main.insert(hk_fruit(n))


def hk_in_chest(n=10):
    hk_box.insert(hk_fruit(n))


def hk_on_belt():
    for lane in (1, 2):
        for k in range(2):
            F.put_on_belt(hk_belt, lane, "yumako", 0.2 + 0.4 * k, 77000 + lane * 10 + k, 0.5, None, 4)


def hk_in_hand():
    hk_arm.held_stack.set_stack(hk_fruit(6))


def hk_at(x, y):
    return {"x": fixed(x), "y": fixed(y)}


U_CHEST, U_BELT, U_ARM = hk_chest.unit_number, hk_belt.unit_number, hk_arm.unit_number
T_CHEST, T_BELT, T_ARM = target_of(hk_chest), target_of(hk_belt), target_of(hk_arm)
HK_TARGETS = {U_CHEST: T_CHEST, U_BELT: T_BELT, U_ARM: T_ARM}
HK_MOVES = [
    ("Ctrl+click into a chest", hk_bag, None, {"t": "fast", **T_CHEST, "item": "yumako", "n": 7, "hs": 1, "half": 0}, 7),
    ("Ctrl+right-click into a chest", hk_bag, None, {"t": "fast", **T_CHEST, "item": "yumako", "n": 10, "hs": 1, "half": 1}, 5),
    ("Ctrl+click out of a chest", hk_in_chest, None, {"t": "fast", **T_CHEST, "half": 0}, 10),
    ("Ctrl+right-click out of a chest", hk_in_chest, None, {"t": "fast", **T_CHEST, "half": 1}, 5),
    ("Ctrl+click onto a belt", hk_bag, None, {"t": "fast", **T_BELT, "item": "yumako", "n": 6, "hs": 1, "half": 0}, 6),
    ("Ctrl+right-click onto a belt", hk_bag, None, {"t": "fast", **T_BELT, "item": "yumako", "n": 6, "hs": 1, "half": 1}, 3),
    ("Ctrl+click off a belt", hk_on_belt, None, {"t": "fast", **T_BELT, "half": 0}, 16),
    ("Ctrl+right-click off a belt", hk_on_belt, None, {"t": "fast", **T_BELT, "half": 1}, 8),
    ("Ctrl+click on an inserter", hk_in_hand, None, {"t": "fast", **T_ARM, "half": 0}, 6),
    ("Ctrl+right-click on an inserter", hk_in_hand, None, {"t": "fast", **T_ARM, "half": 1}, 3),
    ("Z over a chest", hk_bag, None, {"t": "drop", "item": "yumako", "hs": 1, **hk_at(3.5, 0.5)}, 1),
    ("Z over the ground", hk_bag, None, {"t": "drop", "item": "yumako", "hs": 1, **hk_at(5.5, -4.5)}, 1),
    ("Z over a belt", hk_bag, None, {"t": "drop", "item": "yumako", "hs": 1, **hk_at(0.5, 3.5)}, 1),
]
for hk_k, hk_n in (("stack", 10), ("half", 5), ("all", 10), ("allhalf", 5)):
    HK_MOVES += [
        (f"window: {hk_k} from the bag to a chest", hk_bag, U_CHEST, {"t": "xfer", "from": "main", "fi": 1, "k": hk_k, "u": U_CHEST}, hk_n),
        (f"window: {hk_k} from a chest to the bag", hk_in_chest, U_CHEST, {"t": "xfer", "from": "chest", "fi": 1, "k": hk_k, "u": U_CHEST}, hk_n),
        (f"window: {hk_k} from the bag to the trash slots", hk_bag, None, {"t": "xfer", "from": "main", "fi": 1, "k": hk_k, "trash": 1}, hk_n),
        (f"belt window: {hk_k}", hk_on_belt, U_BELT, {"t": "xfer", "from": "belt_1", "fi": 1, "k": hk_k, "u": U_BELT},
         {"stack": 4, "half": 2, "all": 8, "allhalf": 4}[hk_k]),
        (f"inserter window: {hk_k}", hk_in_hand, U_ARM, {"t": "xfer", "from": "hand", "fi": 1, "k": hk_k, "u": U_ARM},
         {"stack": 6, "half": 3, "all": 6, "allhalf": 3}[hk_k]),
    ]
HK_MOVES += [
    ("take button, chest", hk_in_chest, U_CHEST, {"t": "take", "u": U_CHEST, "item": "yumako", "n": 4}, 4),
    ("put button, chest", hk_bag, U_CHEST, {"t": "put", "u": U_CHEST, "item": "yumako", "n": 4}, 4),
    ("take button, belt", hk_on_belt, U_BELT, {"t": "take", "u": U_BELT, "item": "yumako", "n": 5}, 5),
    ("take button, inserter", hk_in_hand, U_ARM, {"t": "take", "u": U_ARM, "item": "yumako", "n": 2}, 2),
    ("click: part of a stack into a chest's slot", hk_bag, U_CHEST,
     {"t": "move", "from": "main", "fi": 1, "to": "chest", "ti": 3, "n": 4, "u": U_CHEST}, 4),
    ("click: a stack out of a chest's slot", hk_in_chest, U_CHEST,
     {"t": "move", "from": "chest", "fi": 1, "to": "main", "ti": 4, "u": U_CHEST}, 10),
    ("click in the belt window", hk_on_belt, U_BELT, {"t": "move", "from": "belt_1", "fi": 1, "to": "main", "ti": 2, "u": U_BELT}, 4),
    ("click in the belt window, part", hk_on_belt, U_BELT,
     {"t": "move", "from": "belt_2", "fi": 1, "to": "main", "ti": 2, "n": 1, "u": U_BELT}, 1),
    ("click: out of an inserter's hand", hk_in_hand, U_ARM, {"t": "move", "from": "hand", "fi": 1, "to": "main", "ti": 2, "u": U_ARM}, 6),
    ("click: into an inserter's hand", hk_bag, U_ARM,
     {"t": "move", "from": "main", "fi": 1, "to": "hand", "ti": 1, "n": 2, "u": U_ARM}, 2),
]
HK_START = {hk_bag: hk_main, hk_in_chest: hk_box}

for hk_name, hk_setup, hk_open, hk_msg, hk_want in HK_MOVES:
    hk_reset()
    hk_setup()
    hk_before, _ = hk_everywhere()
    send({"t": "hello", "v": 1, "sid": "hk", "w": 1})
    if hk_open:
        send({"t": "open", **HK_TARGETS[hk_open]})

    def hk_source():
        if hk_setup is hk_in_hand:
            return hk_arm.held_stack.count if hk_arm.held_stack.valid_for_read else 0
        if hk_setup is hk_on_belt:
            return sum(hk_read(line)[0] for line in hk_lines)
        return hk_read(HK_START[hk_setup])[0]
    hk_from = hk_source()
    send(hk_msg)
    hk_after, hk_bad = hk_everywhere()
    check(hk_from - hk_source() == hk_want and hk_after == hk_before and not hk_bad,
          f"by hand, {hk_name}: {hk_want} moved, all still half spoiled: {hk_from - hk_source()} moved, {hk_before} -> {hk_after} "
          f"in all, not half spoiled any more: {hk_bad}; {[m.get('text') for m in of_type(take(), 'msg')]}")

# Two ages: 10 at 0.5 onto 10 fresh ones are 20 at 0.25 (measured in 2.1.28).
hk_reset()
hk_box.insert(hk_fruit(10, 0))
hk_bag()
send({"t": "fast", **T_CHEST, "item": "yumako", "n": 10, "hs": 1, "half": 0})
check(tuple(hk_read(hk_box)[:2]) == (20, 0.25), f"half-spoiled fruit onto fresh fruit averages by count: {hk_read(hk_box)}")

# No room: what doesn't land stays, as old as it was.
hk_reset()
hk_in_chest()
F.inventory_space = 3
send({"t": "fast", **T_CHEST, "half": 0})
check(hk_read(hk_main)[0] == 3 and hk_read(hk_box)[0] == 7 and hk_everywhere() == (10, []),
      f"room for three: three taken, seven left in the chest: {hk_read(hk_main)}, {hk_read(hk_box)}")

# Damaged things stay damaged; a half-empty magazine is neither filled up nor doubled.
hk_reset()
hk_main.insert(lua.table_from({"name": "wooden-chest", "count": 4, "health": 0.25}))
send({"t": "fast", **T_CHEST, "item": "wooden-chest", "n": 4, "hs": 1, "half": 1})
check(hk_box[1].count == 2 and hk_box[1].health == 0.25 and hk_main[1].health == 0.25, "damaged things stay damaged")
hk_reset()
hk_box.insert(lua.table_from({"name": "yumako", "count": 1}))
hk_main.insert(lua.table_from({"name": "firearm-magazine", "count": 4, "ammo": 3}))
send({"t": "fast", **T_CHEST, "item": "firearm-magazine", "n": 4, "hs": 1, "half": 1})
hk_ammo = lua.eval("function(st) return st.count, select(2, pcall(function() return st.ammo end)) end")
hk_there, hk_left = hk_ammo(hk_box[2]), hk_ammo(hk_main[1])
check(hk_there == (2, 3) and hk_left[0] == 2 and hk_left[1] != 3,
      f"half of four magazines, the top one with three rounds: it goes along, the two left are full: {hk_there}, {hk_left}")

check((F.script_inventories or 0) == 0, f"no script inventory is left behind: {F.script_inventories}")

# A recipe's change gives the ingredients back by name: they keep the age they had in the machine.
hk_reset()
hk_asm = spawn("assembling-machine-1", 6.5, 1.5, force="player")
hk_asm.set_recipe("iron-gear-wheel")
hk_give = lua.eval("""function(asm)
  local stacks = package.loaded["scripts.stacks"]
  local input = asm.get_inventory(2)
  input.insert({ name = "yumako", count = 8, spoil_percent = 0.5 })
  local was = stacks.copies(stacks.machine_stacks(asm))
  for i = 1, #input do input[i].clear() end
  stacks.give_back(storage.f3d.puppet, was, "yumako", 9, "normal")  -- (one of them in the craft under way)
  was.destroy()
end""")
hk_give(hk_asm)
check(hk_everywhere() == (9, []), f"ingredients handed back keep their age: {hk_everywhere()}")

# Z with an item of higher quality in the hand, and none of normal. The game counts a bare name as the normal quality
# alone (runtime API, ItemWithQualityID).
hk_reset()
hk_main.insert(lua.table_from({"name": "iron-plate", "count": 3, "quality": "rare"}))
send({"t": "drop", "item": "iron-plate", "x": fixed(3.5), "y": fixed(0.5), "hs": 1})
tick(2)
hk_said = [m["text"] for m in of_type(take(), "msg")]
hk_got = hk_box.get_item_count(lua.table_from({"name": "iron-plate", "quality": "rare"}))
check(hk_got == 1 and hk_main[1].count == 2, f"Z drops a rare item held alone into the chest: {hk_got}, {hk_said}")
hk_clear(hk_main, hk_box)

# The same from the ammo slot (`hr`): the held stack's quality is read in the inventory it is held from.
hk_ammo = hk_c.get_inventory(g.defines.inventory.character_ammo)
hk_clear(hk_ammo, hk_box)
hk_ammo.insert(lua.table_from({"name": "firearm-magazine", "count": 3, "quality": "rare"}))
send({"t": "drop", "item": "firearm-magazine", "x": fixed(3.5), "y": fixed(0.5), "hs": 1, "hr": "ammo"})
tick(2)
hk_said = [m["text"] for m in of_type(take(), "msg")]
hk_got = hk_box.get_item_count(lua.table_from({"name": "firearm-magazine", "quality": "rare"}))
check(hk_got == 1 and hk_ammo[1].count == 2, f"Z drops a rare magazine from the ammo slot into the chest: {hk_got}, {hk_said}")
hk_clear(hk_ammo, hk_box)
