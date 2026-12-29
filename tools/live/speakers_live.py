"""Programmable speakers against real Factorio 2.1 without a window (speakers.lua): what the API says of one, `spks` and the
alerts over the wire, one-tick pulses from a combinator clock, pitch, a cut power line, another save's welcome, and what 400
speakers cost. Its own scratch server on ports 37250 to 37253, about a minute and a half:

    python tools/live/speakers_live.py
"""
import json, pathlib, sys, time
TREE = pathlib.Path(__file__).resolve().parents[2]
sys.path[:0] = [str(TREE / "tools"), str(TREE / "tools/live")]
import live_lib, rcon
from scratch_server import ScratchServer
fails = 0
def report(ok, what, detail=""):
    global fails
    fails += not ok
    print(("PASS " if ok else "FAIL ") + what + (f"  ({detail})" if detail else ""), flush=True)
server = ScratchServer(udp_port=37250, game_port=37251, rcon_port=37252, seed=123456)
DATA = server.factorio_bin.parent.parent.parent / "data"
try:
    server.start(wait_timeout=120)
    lua = lambda code, t=30: server.rcon("/sc __factorio-3d-bridge__ " + " ".join(l.strip() for l in code.splitlines()), timeout=t).strip()
    for _ in range(2):
        server.rcon("/sc rcon.print(1)")
    sp = json.loads(lua("rcon.print(helpers.table_to_json(prototypes.mod_data['zenith-speakers'].get('sp')))"))["programmable-speaker"]
    names = json.loads(lua("local o={} for i,x in ipairs(prototypes.entity['programmable-speaker'].instruments) do o[i]=x.notes end rcon.print(helpers.table_to_json(o))"))
    files = [n[0] for i in sp["n"] for n in i]
    missing = [f for f in files if not (DATA / f).is_file()]
    report([len(i) for i in sp["n"]] == [len(i) for i in names] and not missing, "every note of the install has its file", f"{len(files)} notes, {len(names)} instruments, reach {sp['r']}, missing {missing[:3]}")
    rcon.PORT, rcon.PASSWORD = server.rcon_port, server.rcon_password
    live_lib.FACTORIO_PORT, live_lib.CLIENT_PORT = 37250, 37253
    c = live_lib.Client(37250, 37253)
    # The speakers are there before the client.
    lua("""local s=game.surfaces[1] local x,y=0,0 s.request_to_generate_chunks({x,y},3) s.force_generate_chunk_requests()
        for _,e in pairs(s.find_entities_filtered{area={{x-40,y-40},{x+40,y+40}}}) do if e.type~='character' then e.destroy() end end
        local t={} for dx=-40,40 do for dy=-40,40 do t[#t+1]={name='concrete',position={x+dx,y+dy}} end end s.set_tiles(t)
        SPK={} local f=game.forces.player
        function SPK.put(n,dx,dy) return s.create_entity{name=n,position={dx,dy},force=f} end
        function SPK.red(a,b,ia,ib) local id=defines.wire_connector_id a.get_wire_connector(id[ia or 'circuit_red'],true).connect_to(b.get_wire_connector(id[ib or 'circuit_red'],true),false) end
        SPK.eei=SPK.put('electric-energy-interface',8,8) SPK.eei.power_production=1e9 SPK.eei.electric_buffer_size=1e10 SPK.sub=SPK.put('substation',4,4)
        SPK.con=SPK.put('constant-combinator',2.5,0.5) SPK.con.get_or_create_control_behavior().enabled=false
        SPK.con.get_or_create_control_behavior().get_section(1).set_slot(1,{value={type='virtual',name='signal-A',quality='normal'},min=5})
        SPK.a=SPK.put('programmable-speaker',0.5,0.5) SPK.red(SPK.con,SPK.a)
        local b=SPK.a.get_or_create_control_behavior() b.circuit_condition={first_signal={type='virtual',name='signal-A'},comparator='>',constant=0}
        b.circuit_parameters={signal_value_is_pitch=false,stop_playing_sounds=false,instrument_id=3,note_id=2}
        SPK.w=SPK.put('programmable-speaker',0.5,-2.5) SPK.red(SPK.con,SPK.w)
        SPK.w.get_or_create_control_behavior().circuit_condition={first_signal={type='virtual',name='signal-anything'},comparator='>',constant=0}
        SPK.a.alert_parameters={show_alert=true,show_on_map=true,icon_signal_id={type='item',name='coal'},alert_message='Out of coal'}""")
    live_lib.handshake(c)
    hello = (1.0, {"t": "hello", "v": 1, "sid": c.sid, "w": 1, "spks": 1})
    c.send(hello[1])
    c.pump(3, every=hello)
    probe = lambda: lua("local b=SPK.a.get_control_behavior() rcon.print(tostring(b.circuit_condition.fulfilled)..' '..tostring(SPK.a.get_signals_changed(defines.wire_connector_id.circuit_red,game.tick-2))..' '..tostring(SPK.a.status)..' '..helpers.table_to_json(b.circuit_condition))")
    print("before:", probe())
    U = int(lua("rcon.print(SPK.a.unit_number)"))
    rows = lambda ms: [(m["k"], r) for m in ms if m["t"] == "spks" for r in m["l"] or []]
    T = int(lua("SPK.con.get_control_behavior().enabled=true rcon.print(game.tick)"))
    ms = c.pump(1.5, every=hello)
    said = probe()
    print("on:", said)
    W = int(lua("rcon.print(SPK.w.unit_number)"))
    report(said.startswith("true") and [x[1][1] for x in rows(ms) if x[1][0] == W] == [1],
           "the game's `fulfilled` for a speaker: one with Anything sounds by it", f"{said[:30]}, {[x for x in rows(ms) if x[1][0] == W]}")
    print("searching a block of 4 x 4 chunks, 100 times:", lua("local s=game.surfaces[1] local f=game.forces.player local p=helpers.create_profiler(true) p.restart() "
          "for i=1,100 do s.find_entities_filtered{type='programmable-speaker',force=f,area={{0,0},{128,128}}} end p.stop() rcon.print(p)"))
    got = [x for x in rows(ms) if x[1][0] == U]
    want = [U, 1, 128, 128, 1, 0, 1, 200, 100, "base/sound/programmable-speaker/piano1-03.ogg"]
    report(len(got) == 1 and got[0][1] == want, "a constant signal: one row", f"{got} {got and got[0][0] - T} ticks after")
    al = [r for m in ms if m["t"] == "al" for r in m["l"] or [] if r[0] == "custom"]
    report(al and al[0][2][0][3:] == ["programmable-speaker", U, "Out of coal", ["item", "coal"], 1], "its alert", f"{al[:1]}")
    T = int(lua("SPK.con.get_control_behavior().enabled=false rcon.print(game.tick)"))
    got = rows(c.pump(1, every=hello))
    report(sorted(x[1] for x in got) == sorted([[U, 0], [W, 0]]), "and one as it ends", f"{got} {got and got[0][0] - T} ticks after")
    # A clock: signal-T counts 1..10; the speaker sounds the one tick in ten it is 5.
    lua("""SPK.k=SPK.put('constant-combinator',-3.5,0.5) SPK.k.get_or_create_control_behavior().get_section(1).set_slot(1,{value={type='virtual',name='signal-T',quality='normal'},min=1})
        SPK.d=SPK.put('decider-combinator',-6.5,1) local v={type='virtual',name='signal-T'}
        SPK.d.get_or_create_control_behavior().parameters={conditions={{first_signal=v,comparator='<',constant=10}},outputs={{signal=v,copy_count_from_input=true}}}
        SPK.red(SPK.d,SPK.d,'combinator_output_red','combinator_input_red') SPK.red(SPK.k,SPK.d,nil,'combinator_input_red')
        SPK.b=SPK.put('programmable-speaker',-1.5,4.5) SPK.red(SPK.k,SPK.b) script.raise_script_built{entity=SPK.b}
        SPK.b.get_or_create_control_behavior().circuit_condition={first_signal=v,comparator='=',constant=5} SPK.b.parameters={playback_volume=0.5,playback_mode='global',allow_polyphony=true,volume_controlled_by_signal=false}""")
    c.pump(1.5, every=hello)
    B = int(lua("rcon.print(SPK.b.unit_number)"))
    got = [(k, r[1]) for k, r in rows(c.pump(4, every=hello)) if r[0] == B]
    ons, offs = [k for k, s in got if s == 1], [k for k, s in got if s == 0]
    gaps = {b - a for a, b in zip(ons, ons[1:])}
    report(len(ons) >= 15 and gaps == {10} and all(k + 1 in offs for k in ons[:-1]), "a clock's one-tick pulses, every one", f"{len(ons)} in 4 s, apart {gaps}, off a tick later {sum(k + 1 in offs for k in ons)}")
    # The clock as pitch: every tick another note, 1 the first.
    lua("""local b=SPK.b.get_control_behavior() b.circuit_condition={first_signal={type='virtual',name='signal-T'},comparator='>',constant=0}
        b.circuit_parameters={signal_value_is_pitch=true,stop_playing_sounds=false,instrument_id=3,note_id=0}""")
    c.pump(1, every=hello)
    got = [(k, r[-1][-6:-4]) for k, r in rows(c.pump(2, every=hello)) if r[0] == B and r[1] and len(r) in (4, 10)]
    run = [n for _, n in got[:24]]
    report(len(got) > 90 and all(b[0] - a[0] == 1 for a, b in zip(got, got[1:])) and set(run) == {f"{i:02d}" for i in range(1, 11)}, "the signal as pitch: a note a tick", f"{len(got)} in 2 s: {run}")
    # Power away.
    lua("SPK.con.get_control_behavior().enabled=true")
    c.pump(0.6, every=hello)
    lua("SPK.sub.destroy()")
    got = [r for _, r in rows(c.pump(1, every=hello)) if r[0] == U]
    print("no pole: status", lua("for n,v in pairs(defines.entity_status) do if v==SPK.a.status then rcon.print(n) end end"))
    report(got == [[U, 0]], "without power it falls silent", str(got))
    # 400 more, all on the clock, each sounding its own tick of ten: every note told, and the cost.
    lua("""SPK.sub=SPK.put('substation',4,4) for _,at in pairs({{-11,13},{-26,13},{-26,27},{-11,27}}) do SPK.put('substation',at[1],at[2]) end
        for i=0,399 do local e=SPK.put('programmable-speaker',-30.5+i%20,8.5+math.floor(i/20)) if e then SPK.red(SPK.k,e)
        e.get_or_create_control_behavior().circuit_condition={first_signal={type='virtual',name='signal-T'},comparator='=',constant=1+i%10} e.parameters={playback_volume=1,playback_mode='surface',allow_polyphony=true,volume_controlled_by_signal=false} end end""")
    c.pump(3, every=hello)
    n = json.loads(lua("local p=storage.f3d.spks rcon.print(helpers.table_to_json({p.n,#p.every,#p.slow}))"))
    ms = c.pump(3, every=hello)
    ticks = {m["k"] for m in ms if m["t"] == "spks"}
    ons = {}
    for k, r in rows(ms):
        if r[1] == 1:
            ons.setdefault(r[0], []).append(k)
    right = [u for u, ks in ons.items() if u not in (U, B, W) and {b - a for a, b in zip(ks, ks[1:])} == {10}]
    report(n[0] >= 370 and len(right) >= 0.97 * (n[0] - 2), "hundreds of speakers: every one-tick note told", f"{len(right)} of {n[0]} without a gap; every tick {n[1]}, in turn {n[2]}; {len(ticks)} ticks")
    cost = """local t=package.loaded['__factorio-3d-bridge__/scripts/speakers.lua'] local f=storage.f3d.puppet.force local p=helpers.create_profiler(true)
        p.restart() for i=1,100 do t.tick(f) end p.stop() rcon.print(p)"""
    print(f"cost with {n}: 100 calls in one tick:", lua(cost))
    lua("SPK.con.get_control_behavior().enabled=false SPK.d.destroy()")
    c.pump(1, every=hello)
    print("cost with them quiet: 100 calls:", lua(cost))
    # Another client in its place (another save's welcome is the same handshake): the first list says none is on.
    lua("for _,e in pairs(game.surfaces[1].find_entities_filtered{name='programmable-speaker'}) do e.destroy() end")
    c.sid += "-again"
    hello = (1.0, {**hello[1], "sid": c.sid, "w": 0})
    c.send(hello[1])
    ms = c.pump(4, every=(1.0, {**hello[1], "w": 1}))
    first = next((m for m in ms if m["t"] == "spks"), None)
    report(first is not None and "on" in first and not first["on"] and not first["l"], "with no speaker the new client is told that none is on", str(first))
    print("cost with none: 100 calls:", lua(cost))
    print("invalid messages:", c.invalid[:3])
    log = (server.data_dir / "factorio-current.log").read_text("utf-8", "replace")
    bad = [l for l in log.splitlines() if "speaker" in l and "factorio-3d-bridge" in l]
    report(not bad, "nothing logged", str(bad[:3]))
finally:
    server.cleanup()
print("LIVE FAILS:", fails)
sys.exit(1 if fails else 0)
