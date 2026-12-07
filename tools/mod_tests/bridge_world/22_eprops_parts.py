# --- eprops-split: `eprops` in parts, each under UDP's datagram limit -------------------------------------
# With Space Age the whole message came to 84,198 bytes, over the 65,507 a datagram holds (send_udp error
# 10040), so it never arrived. The bridge now splits the list into parts (ui_actions.eprops_messages) the
# client joins (parts_join.gd), and transport refuses any datagram over the limit with a log line.

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
ep_msgs = of_type(take(), "eprops")
check(ep_msgs and all(m.get("parts") == len(ep_msgs) and m.get("part") == i + 1 for i, m in enumerate(ep_msgs)),
      f"eprops-split: the handshake's eprops come as parts 1..n: {[(m.get('part'), m.get('parts')) for m in ep_msgs]}")
check(ep_msgs and "ou" in ep_msgs[0] and all("ou" not in m and "tsd" not in m for m in ep_msgs[1:]),
      "eprops-split: the sounds' tables ride on part 1 only")
ep_list = [rec for m in ep_msgs for rec in m["l"]]

# A Space Age sized list: the fake world's records again and again under new ids, past the 84 KB the
# second PC's bridge sent, then through eprops_messages and the transport as the handshake sends them.
ep_ui = lua.eval('package.loaded["scripts.ui_actions"]')
ep_big = []
ep_next = 100000
while len(json.dumps(ep_big)) < 120000:
    for rec in ep_list:
        ep_big.append([ep_next] + rec[1:])
        ep_next += 1
ep_parts = [to_py(m) for m in ep_ui.eprops_messages(from_json(json.dumps(ep_big))).values()]
ep_sizes = [len(to_json(from_json(json.dumps({**m, "k": 123456789, "r": 123456})))) for m in ep_parts]
check(len(ep_parts) >= 4 and all(s < 40000 for s in ep_sizes),
      f"eprops-split: a {len(json.dumps(ep_big))}-byte list makes parts each well under a datagram: {ep_sizes}")
ep_joined = [rec for m in ep_parts for rec in m["l"]]
check(ep_joined == ep_big, f"eprops-split: the parts joined give the same list ({len(ep_joined)} vs {len(ep_big)} records)")

ep_tr = lua.eval('package.loaded["scripts.transport"]')
for m in ep_ui.eprops_messages(from_json(json.dumps(ep_big))).values():
    ep_tr.send_reliable(m)
tick(3)
ep_got = of_type(take(), "eprops")  # (take() checks every datagram is within the limit)
check([rec for m in ep_got for rec in m["l"]] == ep_big and len(ep_got) == len(ep_parts),
      f"eprops-split: every part arrives through the transport: {len(ep_got)} of {len(ep_parts)}")

# The guard: a message over the limit is not handed to send_udp, and the log says which.
F.printed = lua.table()
ep_tr.send_now(from_json(json.dumps({"t": "toobig", "s": "x" * 70000})))
tick(1)
ep_after = take()
ep_log = [str(p) for p in F.printed.values() if "over UDP's 65507-byte limit" in str(p)]
check(not of_type(ep_after, "toobig") and ep_log and "toobig" in ep_log[0],
      f"eprops-split: a datagram over the limit is refused with a log line naming it: {ep_log}")

# The same guard on the batched send path (a client whose hello says `b`; gc_lean's send_batch builds the
# datagram itself and calls finish_datagram directly, connected-polling merge). Batches stay under 60,000
# bytes in play, so the test raises the cap to let one pass UDP's limit.
send({"t": "hello", "v": 1, "sid": "s1", "w": 1, "b": 1})
tick(4)
take()
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "gc_lean on"}))
check(bool(lua.eval('package.loaded["scripts.perf"]').on("gc_lean")), "eprops-split: gc_lean on for the batch test")
F.printed = lua.table()
ep_tr.test_batch_bytes = 200000
ep_too_big0 = ep_tr.too_big or 0
for _ in range(2):
    ep_tr.send_now(from_json(json.dumps({"t": "toobigb", "s": "y" * 36000})))
tick(1)
ep_tr.test_batch_bytes = None
ep_after = take()
ep_log = [str(p) for p in F.printed.values() if "over UDP's 65507-byte limit" in str(p)]
check(not of_type(ep_after, "toobigb") and (ep_tr.too_big or 0) > ep_too_big0 and ep_log and "toobigb" in ep_log[0],
      f"eprops-split: a batched datagram over the limit (gc_lean) is refused with a log line naming it: {ep_log}")
