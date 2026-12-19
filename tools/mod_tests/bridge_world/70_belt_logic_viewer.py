# Debug lane decisions must be observable without changing the belt traffic.
import json

fresh_world()
view_x, view_y = 9100.5, 9100.5
view_belt = spawn("transport-belt", view_x, view_y, force="player", direction=4)
other_belt = spawn("transport-belt", view_x+18, view_y, force="player", direction=4)
F.put_on_belt(view_belt, 1, "iron-plate", 0.25, 62001)
F.put_on_belt(view_belt, 2, "iron-plate", 0.5, 62002)
send({"t":"hello","v":1,"sid":"view70","w":1,"z":0,"bl":1,"bs":1,"sxp":1})
send({"t":"focus","x":fixed(view_x),"y":fixed(view_y),"r":64})
send({"t":"bfar","r":0,"n":48,"m":0})
tick()
F.take_sent()

def view_drain(n=1):
    result = []
    for _ in range(n):
        tick()
        for item in F.take_sent().values():
            packets = protocol.split_datagram(sent_data(item))
            for m in packets:
                if m["t"] == "btrace":
                    check(not protocol.problems(m), f"viewer wire {protocol.problems(m)}")
                result.append(m)
    return result

def view_command(text, cid):
    send({"t":"cmd","id":cid,"text":text})
    data = view_drain(4)
    replies = [m for m in data if m.get("t")=="cmdr" and m["id"]==cid]
    check(bool(replies), f"viewer command {text} had a reply")
    return replies[0]

check(not of_type(view_drain(6), "btrace"), "viewer off by default")
view_bs = g.package.loaded["scripts.belt_sim"]
view_bs.option_command("grp off")
state = json.loads(view_command("/f3d-bs viewer state",7001)["l"][0])
check(state["flags"]["grp"] is False, "viewer reads effective false overrides")
check(set(view_bs.OPTIONS.keys()) == set(state["flags"]), "every belt setting visible")
check(view_command("/f3d-bs viewer on 6",7002)["l"][0]=="viewer on", "viewer accepted")
key = int(view_belt.unit_number)*8
view_drain(30)
send({"t":"bre","l":[key+2]})
events = of_type(view_drain(20), "btrace")
check(not any(row[0]==key+1 and row[1]=="read_asked" for msg in events for row in msg.get("rows", [])), "second lane request does not flag the first")
send({"t":"bre","l":[key+1, int(other_belt.unit_number)*8+1]})
events += of_type(view_drain(20), "btrace")
view_rows = [row for msg in events for row in msg.get("rows", [])]
check(len(events)>=40, "an event packet even for each quiet tick")
check(all((row[0]-1)//8 == view_belt.unit_number for row in view_rows), "range excludes far belt")
check(any(row[0]==key+2 and row[1]=="read_asked" for row in view_rows), f"exact second lane request {view_rows[:4]}")
check({row[0] for row in view_rows} == {key+1, key+2}, "two sides have independent lane keys")
check(len({tuple(row[4:]) for row in view_rows})==2, "lane geometry distinct")
check(sum((m.get("totals") or {}).get("read_asked", 0) for m in events) >
      sum(row[1]=="read_asked" for row in view_rows), "global counts include requested off-camera lane")
slow = view_command("/f3d-debug speed 1/60",7003)
check(abs(g.game.speed-1/60)<1e-8 and abs(slow["dbg"]["sp"]-1/60)<1e-6, "exact 1/60 speed")
view_command("/f3d-debug speed 1",7004)
check(g.game.speed==1, "normal speed restored")
view_command("/f3d-bs viewer off",7005)
check(not of_type(view_drain(5), "btrace"), "off immediately removes telemetry")
