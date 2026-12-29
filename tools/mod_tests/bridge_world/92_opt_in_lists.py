# --- opt-in lists: `sp` (units out per spawner) and `bf` (freshness of items on belts) -------------------
# Neither is read or sent unless `/f3d-perf life_sp on` / `belt_fresh on`. A lane whose items spoil is held like
# any other while `bf` is off, yet what one of them spoils into is sent in the next update.

fresh_world()
ul_perf = lua.eval('package.loaded["scripts.perf"]')
ul_items = lua.eval('package.loaded["scripts.belt_items"]')


def ul_alive():
    send({"t": "hello", "v": 1, "sid": "ul1", "w": 1, "bl": 1})


def ul_lanes(msgs):
    """Each lane's items as the last `bi` that names it has them."""
    lanes = {}
    for m in of_type(msgs, "bi"):
        ids, at = m["l"][::4], 0
        ln = m.get("ln") or []
        for key, n in zip(ln[::2], ln[1::2]):
            lanes[key] = set(ids[at:at + n])
            at += n
    return lanes


ul_alive()
tick(10)
take()
ul_nest = spawn("gleba-spawner", 14.5, -8.5, force="enemy")
ul_nest.units = lua.table_from([spawn("small-stomper-pentapod", 8.0, -6.0, force="enemy")])
ul_life = lua.eval("""(function()
  local rate, out = package.loaded["scripts.rate"], {}
  local old = rate.read
  rate.read = function(name, n) if name == "life" then out[#out + 1] = n end return old(name, n) end
  return { out = out, restore = function() rate.read = old end }
end)()""")
tick(130)
msgs = take()
check(not of_type(msgs, "sp"), f"sp: not sent by default: {of_type(msgs, 'sp')}")
ul_reads0 = [int(n) for n in ul_life.out.values()]
ul_perf.command("life_sp on")
ul_alive()
tick(130)
sp = of_type(take(), "sp")
ul_reads = [int(n) for n in ul_life.out.values()]
check(sp and all(m["l"] == [ul_nest.unit_number, 1] for m in sp), f"sp: life_sp on: the nest and its units out: {sp}")
check(ul_reads0 and ul_reads[-1] == ul_reads0[-1] + 2, f"sp: the life pass counts no spawners without it: {ul_reads0} {ul_reads}")
ul_perf.command("life_sp default")
tick(130)
sp = of_type(take(), "sp")
check([m["l"] for m in sp] in ([[]], [{}]), f"sp: switched off again, the list is emptied once: {sp}")
ul_life.restore()

ul_belt = spawn("transport-belt", 10.5, 6.5, force="player", direction=4)
ul_key = int(ul_belt.unit_number) * 8 + 1
spoils_at = int(g.game.tick) + 150
F.put_on_belt(ul_belt, 1, "yumako", 0.25, 61, 0.5, None, None, spoils_at + 900)
F.put_on_belt(ul_belt, 1, "yumako", 0.75, 62, 0.5, None, None, spoils_at)
ul_alive()
tick(72)
msgs = take()
check(ul_lanes(msgs).get(ul_key) == {61, 62} and not of_type(msgs, "bf"),
      f"bf: not sent by default, the belt's items are: {ul_lanes(msgs)} {of_type(msgs, 'bf')}")
reads0 = int(ul_items.counts.special)
tick(48)
held = ul_lanes(take())
check(int(ul_items.counts.special) == reads0 and ul_key not in held,
      f"bl: a settled lane of spoiling items isn't read again before one spoils: {int(ul_items.counts.special) - reads0} {held}")
# One spoils: another item, with its own id, in the same place, so the lane's check sees nothing.
tick(spoils_at - int(g.game.tick))
take()
F.move_on_belt(ul_belt, 1, 62, None)
F.put_on_belt(ul_belt, 1, "spoilage", 0.75, 63)
tick(12)
held = ul_lanes(take())
check(held.get(ul_key) == {61, 63}, f"bl: what an item on a held lane spoiled into is sent in the next update: {held}")
tick(60)
take()
reads0 = int(ul_items.counts.special)
tick(48)
check(int(ul_items.counts.special) == reads0, "bl: and the lane is held again until the next one is due")
take()
# On: read, and its freshness sent, every update, a lane held since before too.
ul_perf.command("belt_fresh on")
ul_alive()
tick(48)
bf = of_type(take(), "bf")
check(len(bf) >= 3 and all(m["l"] == [61, 500] for m in bf), f"bf: every update with belt_fresh on: {bf}")
ul_perf.command("belt_fresh default")
# Quality: still read every update (`bq` is a whole list).
F.put_on_belt(ul_belt, 1, "iron-plate", 0.5, 64, None, "rare")
tick(48)
take()
reads0 = int(ul_items.counts.special)
tick(48)
bq = of_type(take(), "bq")
check(int(ul_items.counts.special) >= reads0 + 3 and len(bq) >= 3 and all(m["l"] == [[64, "rare"]] for m in bq),
      f"bq: a held lane with a quality item is still read every update: {int(ul_items.counts.special) - reads0} {bq}")
