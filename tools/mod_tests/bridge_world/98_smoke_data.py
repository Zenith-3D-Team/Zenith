# Bridge test slice 98_smoke_data.py
# Smoke from the prototypes (`smk`, scripts/smoke_data.lua) for a client whose hello says `smk` 1: the data stage's list in
# parts after `steps`, names as ids, a name the game hasn't left out; then the load of the generators near the player
# and the wind, only when they changed.

fresh_world()
sm_engine = spawn("steam-engine", 6.5, 6.5, force="player")
sm_far = spawn("steam-engine", 300.5, 6.5, force="player")
sm_engine.energy_generated_last_tick = 1500
send({"t": "hello", "v": 1, "sid": "sm0", "w": 1})
tick(200)
check(not of_type(take(), "smk"), "smk: a client that doesn't say it gets none")


def sm_on(n=240):
    """Four seconds on, two looks at the generators; the hello keeps the client there."""
    send({"t": "hello", "v": 1, "sid": "sm1", "w": 1, "smk": 1})
    tick(n)


sm_on(4)
msgs = take()
sm_ids = {rec[1]: rec[0] for m in of_type(msgs, "protos") for rec in m["l"]}
sm_parts = [m for m in of_type(msgs, "smk") if "part" in m]
kinds = [m["t"] for m in msgs]
check(len(sm_parts) >= 2 and [m["part"] for m in sm_parts] == list(range(1, len(sm_parts) + 1))
      and all(m["parts"] == len(sm_parts) and len(json.dumps(m, separators=(",", ":"))) < 4096 for m in sm_parts),
      f"smk: numbered parts under the smallest byte budget: {[len(json.dumps(m)) for m in sm_parts]}")
check(kinds.index("smk") > kinds.index("steps"), "smk: after steps")
sm_all = {key: [r for m in sm_parts for r in m.get(key, [])] for key in ("an", "sm", "vs", "e", "wp", "v", "dv")}
check(len(sm_all["an"]) == 62 and sm_all["an"][0][0] == "base/graphics/entity/smoke/smoke.png" and len(sm_all["sm"]) == 1,
      f"smk: the animations and smokes whole: {len(sm_all['an'])}, {len(sm_all['sm'])}")
check([r[0] for r in sm_all["e"]] == sorted([sm_ids["steam-engine"], sm_ids["stone-furnace"]]),
      f"smk: sources by prototype id, one the game hasn't left out: {sm_all['e']}")
check(sm_all["v"] == [[sm_ids["iron-ore"], [[1]], 1]], f"smk: standing effects by id: {sm_all['v']}")

sm_on()
sm_live = of_type(take(), "smk")
check(len(sm_live) == 1 and sm_live[0].get("ld") == [sm_engine.unit_number, 10] and sm_live[0].get("w") == [250, 2000],
      f"smk: once the near engine's load in hundredths, and the wind: {sm_live}")
sm_engine.energy_generated_last_tick = 1900
sm_on()
check(not of_type(take(), "smk"), "smk: nothing for a load that changed by less than a twentieth")
sm_engine.energy_generated_last_tick = 15000
F.surface.wind_orientation = 0.9
sm_on()
sm_live = of_type(take(), "smk")
check(len(sm_live) == 1 and sm_live[0].get("ld") == [sm_engine.unit_number, 100] and sm_live[0].get("w") == [900, 2000],
      f"smk: and again when load and wind changed: {sm_live}")
# Messages lost for good: the client asks for its chunks again, and hears every load and the wind again, as a whole list.
for sm_full in ({"full": 0, "c": [[0, 0]]}, {"full": 0}):
    send({"t": "resync", **sm_full})
    sm_on()
    sm_live = of_type(take(), "smk")
    check(len(sm_live) == 1 and sm_live[0].get("ld") == [sm_engine.unit_number, 100] and sm_live[0].get("w") == [900, 2000] and sm_live[0].get("all") == 1,
          f"smk: after a resync ({sm_full}) load and wind again: {sm_live}")
sm_engine.energy_generated_last_tick = 0
sm_on()
check([m.get("ld") for m in of_type(take(), "smk")] == [[sm_engine.unit_number, 0]], "smk: and when it stops")
sm_unit = sm_engine.unit_number
sm_engine.destroy()
sm_on()
check([m.get("ld") for m in of_type(take(), "smk")] == [[sm_unit, -1]], "smk: an engine that is gone is named once, so the client forgets its load")
sm_on()
check(not of_type(take(), "smk"), "smk: and not again")
send({"t": "resync", "full": 0, "c": [[0, 0]]})
sm_on()
sm_live = of_type(take(), "smk")
check(len(sm_live) == 1 and sm_live[0].get("all") == 1 and sm_live[0]["ld"] in ([], {}), f"smk: a resync with no engine near says so, for one whose end was lost: {sm_live}")
# A client kept in a save from before `smk` (its record hasn't the field) gets the list with its next hello.
lua.execute("storage.f3d.client.smk = nil")
sm_on(4)
check([m["part"] for m in of_type(take(), "smk") if "part" in m] == [m["part"] for m in sm_parts], "smk: a client from an older save gets the whole list")
