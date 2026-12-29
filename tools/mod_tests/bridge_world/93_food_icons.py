# Bridge test slice 93: the subject of `al`'s `no_fuel` entries: what the machine lacks, from its prototype's
# burner usage ("nutrients", "food"), or `no_fuel` for one that burns fuel or has no burner prototype.

fresh_world()
say()
tick(4)
fi_protos = g.prototypes.entity
fi_protos["assembling-machine-1"].burner_prototype = lua.table_from({"burner_usage": {"name": "nutrients"}}, recursive=True)
fi_protos["heating-tower"].burner_prototype = lua.table_from({"burner_usage": {"name": "food"}}, recursive=True)
fi_protos["boiler"].burner_prototype = lua.table_from({"burner_usage": {"name": "fuel"}}, recursive=True)
send({"t": "focus", "x": fixed(40), "y": fixed(40), "r": 32})
fi_want = {}
for fi_name, fi_x, fi_word in (("assembling-machine-1", 34.5, "nutrients"), ("heating-tower", 40.5, "food"), ("boiler", 46.5, "no_fuel"),
                               ("stone-furnace", 50.0, "no_fuel")):
    # One of each round the focus (the once-a-second read) and one far from it (the pass over every surface).
    for fi_y in (40.5, 110.5):
        fi_e = spawn(fi_name, fi_x, fi_y, force="player")
        fi_e.status = g.defines.entity_status.no_fuel
        fi_want[int(fi_e.unit_number)] = fi_word
alive(130)
fi_alerts = lua.eval('package.loaded["scripts.alerts"]')
fi_alerts.current()  # a whole pass, now
for fi_topk in (True, False):  # both ways the list is made
    g.storage.f3d_perf = lua.table_from({"alerts_topk": fi_topk})
    fi_msg = to_py(fi_alerts.message_now())
    fi_rows = {r[4]: r[5] for kind, _, rows in fi_msg["l"] if kind == "no_fuel" for r in rows}
    check(fi_rows == fi_want, f"no_fuel's subject is what the machine burns (alerts_topk {fi_topk}): {fi_rows}, want {fi_want}")
g.storage.f3d_perf = None
