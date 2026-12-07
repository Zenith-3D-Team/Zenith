# mp-gc-transport (R&D): garbage and send cost per client

Read-only plan. No repo file changed, no commit, no branch, no Factorio or Godot started. Scratch scripts and
their outputs are in this run folder (`measure.py`, `spool_check*.py`, `measure-*.txt`).

## Short answer

1. **The biggest thing in this area is a fault, not tuning.** `inserters.lua` keeps one module-local state for "the
   client" and throws it away when the client it is serving is not the one it served last. With 2+ clients that is
   every client turn of every tick: the square is searched again from scratch, no hand is ever sampled or checked,
   and the state it built becomes garbage. This is the `inserters` line that "grows fastest" on the laptop
   (under 1.1 ms at 1 player, 4.5 / 7.6 / 10.6 ms at 2 / 4 / 8). It also means **no client gets inserter hands
   while two or more are connected** (seen in the fake API, not in a window).
2. **`transport` is almost all `helpers.send_udp`, about 1.6-2.2 ms a datagram on the laptop, one datagram a client
   a tick.** The Lua around it is under 1% of that. Only fewer datagrams helps: a datagram every second tick per
   client (2+ clients), or one datagram a tick for all players who come through `server/relay.py`.
3. **`gc` is about 1-1.3 ms a client a tick and cannot be attributed from here.** The fake API's objects are not
   Factorio's. The plan's first step for gc is a KB-per-module column in `/f3d-profile`, then trims where it points.
4. **`ins_driven` is already on.** It has been the default since commit `4c6965a30`, which is older than the
   laptop's `a5f385cc`, so the laptop's numbers include it. The brief's "switch exists, off" and the
   `PROGRESS.md#ins-driven` entry are out of date. Nothing to gain by switching it on.
5. **These changes alone do not reach 10 ms at 4 players.** Estimate: 48 ms -> about 36 ms at 4 (spread 0). The
   other ~27 ms is the per-client `bridge` loop (belt_items, world, robots, movers), which needs per-area sharing:
   outside this brief.

A second fault found on the way: belt_sim's `spool` (update parts waiting for the next tick) is one list for all
clients, so one client's `bs` parts are sent to whichever client is served next.

## What was measured (fake API, this PC, Lua only)

`measure.py` runs the bridge on `tools/mod_tests/fake_factorio.lua` with a small base (720 belts, 360 inserters,
360 chests), 1 / 2 / 4 clients in one spot, 600 ticks, the default client hello (no `ie`), JSON. It times each step
with `os.clock` and counts KB allocated with the collector stopped. Game API calls cost nothing in the fake, so the
times are relative, and the PC was in use. "Fixed" is the inserters' state swapped per client from outside the
module (debug upvalues, in the scratch script only).

| Clients | `bridge` Lua ms/tick | `inserters` ms/tick | Garbage KB/tick | Chunk searches in 600 ticks | Bytes/tick a client |
|---|---|---|---|---|---|
| 1 | 1.10 | 0.08 | 17 | 25 | 815 |
| 2, as main is | 8.02 | 5.44 | 725 | 2,400 | 185 / 151 (hands missing) |
| 2, fixed | 2.45 | 0.18 | 34 | 50 | 819 / 784 |
| 4, as main is | 16.60 | 11.41 | 851 | 4,800 | 193 / 159 / 160 / 161 |
| 4, fixed | 5.16 | 0.48 | 68 | 100 | 827 / 793 / 794 / 795 |

- With a client that asks for events (`ie` 2, `ho`): the same picture, and checks of hands fall from 7,557 (1 client)
  to 0 (2 or 4 clients) until fixed (15,116 and 30,197).
- Fixed, garbage is linear: about 17-20 KB a tick a client in this small base (inserters 4.7, belt_items 2.6,
  world 1.5, movers 1.4, inventory 1.2, puppet 0.7).
- `transport`'s own Lua (flush + end_tick): 0.003-0.03 ms a tick. The laptop's 2.2 ms a client is the send call.
- **Same bytes for two clients:** in one spot 90% of client 1's message bytes were byte-for-byte what client 2 got
  (80% with events on); 48 tiles apart 5.5%. Messages are cut by each client's own square, so they only match when
  the squares match.
- Binary runs in the fake are not usable for garbage: the fake's `string.pack` is written in Lua and allocates.

Spool check (`spool_check.py`, `/f3d-bs send_cap` forced to 300 so updates spool; two clients 64 tiles apart): each
client got parts of the other's update (client A's 24-part update arrived as parts 1, 2, 7, 8, ... with B's 18-part
parts 3-6 in between); 5 of 67 updates incomplete on each. One client alone: 0 of 67. At the default cap this happens
when an update is too big for one tick (a new area loading on a busy base).

## Where the code does it

- `mod/factorio-3d-bridge/scripts/inserters.lua:108-127` (module state `S`, `chunks`, `dirty`, `due`, `events`,
  `inside`, `order`, `square`, `look_job`, `client_seen`) and `:1331` (`if s.client ~= client_seen ... reset()`).
  `robots.lua:104` and `movers.lua:82` already keep theirs per client state in a weak-keyed table: the pattern to copy.
- `scripts/belt_sim.lua:1639` (`local spool = {}`), `spool_step` at `:1644`, called at `:2063` for whichever client
  is served; `pays` beside it is already per state.
- `scripts/alt_mode.lua:1224`: the inventory read cache is cleared when the served client changes. Only a cost, and
  only when two clients have Alt-mode on.
- `scripts/transport.lua:128` `finish_datagram` is the one place a datagram leaves; `:452` `end_tick` sends every
  port's batch each tick. The comment at `:179` already records 0.6-2.7 ms a send for 100 bytes to 60 KB.
- `control.lua:164`: every step runs once per client (`session.each_client`), each client a whole state of its own.

## Recommended plan

In this order. Each step is its own small branch with a switch.

**Step 1. Inserters: state per client** (`inserters.lua`, new test slice)
- Keep the state in `local per = setmetatable({}, { __mode = "k" })` keyed by `storage.f3d` (the state table), and
  load it into the module's locals at the top of `M.tick`, `M.put_by_hand`, `M.reset` and the command; drop the
  `client_seen` reset for another client (keep it for the same state's client changing).
- `touched` (tracker listener) marks the chunk dirty in every client's state.
- Switch: `/f3d-perf ins_clients` (on by default; off = one state for all, as now).
- Determinism: unchanged. Everything stays module-local and only decides reads and what is sent.
- Tests: new slice in `tools/mod_tests/bridge_world/`: two clients, `counts.searches` flat after the first look,
  both get non-empty `ih` (and `ie` with `ie` in the hello), an inserter built is seen by both, a client's `bye`
  leaves the other's hands running; the switch off reproduces the old counts.

**Step 2. belt_sim spool per client** (`belt_sim.lua`)
- `spool` kept per state like `pays`; `M.spooled()` and the two resets follow. Switch `/f3d-bs spool_clients`.
- Test: `spool_check.py`'s case as a slice (two clients, small `send_cap`, every update whole on its own port).

**Step 3. KB per module in `/f3d-profile`** (`profile.lua`, `tools/bench/bridge_load.py`)
- `profile.run` and `profile.stop` add `collectgarbage("count")` before and after while profiling; the report gains
  KB a tick per module. Exact while `gc_pace` holds the collector stopped during the tick (the default); a negative
  difference is dropped. Module-local, measuring only.
- `bridge_load.py`: the KB column in `summary.md`, and `--setup-cmd <rcon command>` (repeatable, run after the
  server is up) so a run can set `/f3d-perf` and `/f3d-bs` switches for A/B.
- Then one trim round on the top two or three modules the laptop names. Not planned further until measured.

**Step 4. A datagram every second tick with 2+ clients** (`transport.lua`)
- `end_tick` holds a client's batch on its off tick when 2+ clients are connected, clients alternating, unless the
  batch holds a priority message (`flush_priority` and the priority lane mark it) or is over about 16 KB (a chunk
  stream goes every tick as now, so the 64 KB Windows keeps unread is never doubled).
- Messages keep their own `k`, so the client's timing maths is unchanged; some arrive one tick later.
- Switch: `/f3d-perf dg_stride` (on; off = every tick). One client: every tick as now.
- Tests: mod slice (two clients: about half the datagrams, no message lost, priority replies the same tick,
  reliable `r` unbroken); `mock_server.py --stride 2` and the headless client tests for arms, belts and movers.
- Risk: the client's tick clock and interpolation with two ticks arriving together. To check in the client tests
  before a window.

**Step 5. One datagram a tick for the relay's players** (`transport.lua`, `session.lua`, `server/relay.py`,
`docs/PROTOCOL.md`, `tools/protocol.py`, mock)
- The relay opens one more UDP socket on 127.0.0.1 and tells the bridge once per link (`{"t":"mux","p":port}`).
  For those clients `finish_datagram` appends `[client port u16][length u32][bytes]` to one buffer, and `end_tick`
  sends it in one `send_udp` (split at 60 KB). The relay cuts it up and queues each piece to its Zenith.
- Client unchanged, no protocol bump (an older bridge ignores `mux`, an older relay never sends it).
- Switches: `relay.py --no-mux`, `/f3d-perf relay_mux`.
- A player on the server's own PC without the relay keeps their own datagram.
- Tests: relay unit test with a fake bridge, mod slice for the framing and the 60 KB split, `protocol.py`.
- Do after step 4's laptop numbers: with both, step 5 adds only the difference.

## Expected saving (laptop, average JSON, spread 0, Turbo: 12.7 / 30.1 / 48.1 ms at 1 / 2 / 4)

| Change | 1 player | 2 players | 4 players | Based on |
|---|---|---|---|---|
| 1. Inserters per client | 0 | about -3.5 ms | about -5.5 ms | laptop `inserters` 4.5 / 7.6 ms; about 0.5 ms a client after is my estimate (it was under 1.1 ms at 1) |
| 2. Spool per client | 0 | 0 | 0 | correctness only |
| 3. KB profile + trims | 0 to -0.3 | 0 to -0.8 | 0 to -2 | guess: gc is 1 / ? / 5.4 ms; nothing measured yet |
| 4. Every second tick | 0 | about -2.2 ms | about -3.8 ms | half of `transport` 4.5 / 7.6 ms |
| 5. Relay mux (instead of 4) | 0 | about -2 ms | about -5 ms | one send instead of four; size adds about 0.04 ms a KB |
| Together (1 + 5 + some gc) | 12.7 | about 24 | about 36 | |

After step 1 clients also receive the hands they were missing (about +630 bytes a tick each in the fake), so part
of the saving is spent on work that was not being done.

## Not recommended now

- **"Encode once, send the same bytes" as a transport feature.** Bytes are not the cost; the datagram and the game
  reads are. It pays only together with per-area work done once, and that needs messages cut by chunk instead of by
  each client's square (90% the same in one spot, 5% at 48 tiles): a protocol change in all five places. For the
  shared-area plan, not this one.
- **One shared inserter state for all clients** (hands checked once, chunk lists searched once). After step 1 the
  step is about 0.5 ms a client; sharing would save at most that for overlapping views, and events mode ties each
  hand's check to a client's own belt simulation. Revisit if step 3's numbers say so.
- **More buffer reuse across clients.** Scratch buffers (`gc_lean`) are module-local and already shared; what is
  per client is its `storage` state, which cannot be.

## For the laptop

Before any coding (current main):
1. `python tools/bench/bridge_load.py --players 1,2,4 --profile average --binary --spread 0`
   and the same without `--spread 0`: the new baseline (main has moved since `a5f385cc`).
2. During a 2-player step: `python tools/rcon.py /f3d-ih` twice, ten seconds apart. `searches` climbing by hundreds
   and `checks` standing still confirms fault 1 on real Factorio.
3. `python tools/rcon.py "/f3d-bs"` : `ins_driven` should read on. A/B if wanted: `/f3d-bs ins_driven off`, rerun 1.
4. The send call alone (results in `factorio-current.log`), for steps 4 and 5:
   `/c for _, n in pairs({100, 3000, 12000, 60000}) do local d = string.rep("x", n) local p = helpers.create_profiler() for i = 1, 200 do helpers.send_udp(36999, d, 0) end p.stop() log({"", "f3d send_udp x200 of " .. n .. " bytes: ", p}) end`

After each step (with step 3's `--setup-cmd`; until then start the server by hand and use `--port 34200`):
- Step 1: `... --players 1,2,4 --binary --spread 0 --setup-cmd "/f3d-perf ins_clients off"` against the same without
  it. Expect `inserters` at 2 / 4 players near 2x / 4x its 1-player figure.
- Step 4: the same pair with `/f3d-perf dg_stride off`. Expect `transport` halved at 2 and 4, pkts/s a player
  halved, hinfo and build p50 not worse by more than a tick.
- Step 5: needs the tool's players to come through `relay.py` (a `--relay` option, part of step 5's work).

## Open questions for the owner

1. Step 4 for a single player too? It would save about 1 ms a tick alone, for up to one tick's delay. I recommend
   2+ clients only.
2. Step 5 only helps players who join through the relay. Is a 4-player game normally a headless server with all
   four through the relay, or a host on the server PC plus three?
3. Step 1's old behaviour is a fault. I kept a switch for it because the bounds ask for one; say if it should go.
4. Order: I recommend steps 1 and 2 first (they are also bug fixes), then 3 and 4, then 5 after the laptop's numbers.

## Not done / limits

- Nothing run on real Factorio. Every ms figure in the estimate table comes from the laptop's runs at `a5f385cc`.
- The inserter fault is read from the code and reproduced in the fake API; the missing hands are not seen in a window.
- The spool fault is reproduced only with a forced small `send_cap`.
- gc's sources per module: not measured (step 3).
- `Bridge error in puppet: LuaEntity ... invalid` from the laptop's runs: not looked into.
- `PROGRESS.md#ins-driven` still says off: a records fix for the manager.
