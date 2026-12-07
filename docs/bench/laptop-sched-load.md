# The bridge's schedule under several players (laptop)

**Read ratios, not absolutes.** The laptop's CPU is held at about 40% of its speed (2.0 GHz), and Factorio and the
bridge run on one core: every UPS and millisecond figure here is lower or higher than a desktop would give. What
counts is each case against case A on this machine. Everything is headless (a scratch server, simulated players,
counters): nothing was drawn, so nothing here says what a player sees.

What ran: `tools/bench/sched_load.py` at main 25945bc9 (the drills' schedule `/f3d-bs sched`, `sched_send`, the
machine chains `/f3d-bs sched_mach`, all off by default), Factorio 2.1.24 headless with this checkout's bridge on a
map of its own holding the belt truth track (`tools/belt_truth_track.py`): station D, 54 drills on belts, and
station M, 36 machines with inserters, 21 tiles apart. `tools/bench/bridge_load.py`'s simulated players stand
round the middle of the two (8 tiles apart, straying at most 24), each with a simulated square of 64 tiles, so
every player has every source in view: 108 sources a client with `sched` (a drill and its productivity bar), 180
with `sched_mach` too. Ramp 1, 2, 4, 8 players, 20 s warm-up and 60 s measured a step, the clients reporting
their UPS to the governor (`--report-ups`), JSON and binary frames, one run each:

| Case | Switches |
|---|---|
| A | all off (today) |
| B | `sched` on |
| C | `sched` + `sched_mach` on |
| D | C, the clients saying hello `ss` and `sched_send` on (the schedule sent to each client) |

Two things about the method, both found by the first attempt:

- **The players are the `average` profile without building** (`player_profiles/average-nobuild.json`). The average
  profile's build action puts belts and inserters down round the player and mines them again; on the track that
  takes the drills' belts apart (after one ramp 47 of 54 drills stood blocked), and every later case would have run
  on a different map. Everything else is average.json's.
- **The track is built anew before every case**, so each starts from the same belts (67-69 of the 90 drills and
  machines working at the end of every case, as at its start).

The raw numbers of every step are in [laptop-sched-load/](laptop-sched-load/) (`tables.md`, `track-results.json`,
the join and second-pass files).

## Results on the track

Every one-player phase held 60 UPS (lowest 5 s 59.7 or more), so every baseline is valid. No datagram was lost in
any step, no reliable message NACKed, and no client had more than 4 messages waiting.

| | 1 player | 2 | 4 | 8 |
|---|---|---|---|---|
| **UPS mean (lowest 5 s), JSON** A | 60.0 (59.9) | 60.0 (59.8) | 58.1 (55.1) | 41.9 (35.7) |
| B | 60.0 (59.9) | 60.0 (59.9) | 58.4 (53.4) | 42.3 (33.2) |
| C | 60.0 (59.8) | 60.0 (59.8) | 58.7 (56.4) | 39.0 (33.6) |
| D | 60.0 (60.0) | 60.0 (59.3) | 58.6 (56.0) | 38.1 (33.4) |
| **UPS, binary** A | 60.0 (60.0) | 60.0 (59.5) | 59.3 (57.6) | 41.7 (34.1) |
| B | 60.0 (60.0) | 60.0 (59.6) | 59.6 (58.7) | 37.4 (28.9) |
| C | 60.0 (59.7) | 60.0 (59.8) | 59.2 (57.0) | 39.2 (33.3) |
| D | 60.0 (60.0) | 60.0 (59.7) | 58.6 (55.9) | 40.5 (34.9) |
| **Bridge ms a tick, JSON** A | 7.0 | 9.9 | 15.7 | 22.2 |
| B | 6.5 | 8.2 | 14.2 | 23.4 |
| C | 6.3 | 9.0 | 14.5 | 24.8 |
| D | 6.4 | 9.2 | 14.6 | 23.7 |
| **Bridge ms a tick, binary** A | 6.6 | 8.8 | 14.0 | 21.6 |
| B | 5.8 | 8.0 | 12.3 | 25.1 |
| C | 6.2 | 9.5 | 13.6 | 23.4 |
| D | 5.6 | 8.3 | 15.6 | 23.0 |
| **Lane reads a second a client, JSON** A | 3,153 | 2,217 | 2,097 | 889 |
| B | 2,712 | 1,552 | 1,660 | 741 |
| C | 2,954 | 1,834 | 1,659 | 807 |
| D | 2,708 | 1,649 | 1,710 | 794 |
| **Lane reads a second a client, binary** A | 2,875 | 2,069 | 2,003 | 900 |
| B | 2,619 | 1,357 | 1,248 | 907 |
| C | 2,515 | 1,838 | 1,639 | 841 |
| D | 2,712 | 1,707 | 1,714 | 840 |
| **bs KB/s a client, JSON** A | 112.9 | 105.2 | 102.6 | 44.2 |
| B | 99.8 | 72.9 | 79.4 | 35.6 |
| C | 110.8 | 85.6 | 77.3 | 40.4 |
| D | 97.1 | 81.9 | 82.7 | 43.5 |
| **bs KB/s a client, binary** A | 109.0 | 102.8 | 101.4 | 46.8 |
| B | 95.3 | 65.1 | 62.2 | 46.8 |
| C | 85.7 | 86.2 | 77.7 | 42.5 |
| D | 94.9 | 81.1 | 81.8 | 40.8 |

- **The knee is the same with and without the schedule: the game holds 60 UPS to 2 players, is just under at 4
  (58-59.6) and falls to 37-42 at 8.** No case moved it. At 8 players the schedule cases are level with A or 1-4
  UPS under it in five of six comparisons; with one run each that is "not better", not a measured loss.
- **Up to 4 players the schedule takes work off the bridge**: `sched` alone 7-17% less bridge time a tick (JSON
  7.0 / 9.9 / 15.7 -> 6.5 / 8.2 / 14.2; binary 6.6 / 8.8 / 14.0 -> 5.8 / 8.0 / 12.3), 9-38% fewer lane reads a
  client and 12-39% less belt traffic a client. With the machine chains too (C, D) the gain is smaller and uneven
  (bridge time -15% to +11%): the chains take the hands' polls away (actors polled 530 -> 90 a second with one
  player) but read lanes for their own checks (`rw_ins` 103 -> 171 a second a client).
- **At 8 players the schedule costs a little** (bridge time +5% to +16%). The governor is at the top of its
  ladder there and the game runs at 40 UPS; the schedule's own module is 0.8 ms (B) to 1.5 ms (C, D) of the 23 ms,
  and it is missing more than it hits (below).
- Where the time is, ms a tick (JSON; binary alike): `belt_items` A 2.48 / 4.49 / 7.30 / 6.28, B 2.55 / 3.22 / 6.21
  / 6.46, C 2.22 / 3.79 / 5.96 / 8.15; `bs.watch` A 1.64 / 2.84 / 4.54 / 2.96, B 1.42 / 1.46 / 3.16 / 2.24, C 1.18 /
  2.03 / 2.58 / 2.72; `bs.sched` B 0.19 / 0.30 / 0.50 / 0.77, C 0.42 / 0.58 / 1.11 / 1.50; `transport` about 2 / 1.9 /
  3.1 / 6.1 in every case.
- Lane reads by cause, a client (binary, 1 player; 4 players in brackets): watched belts 925 (822) in A, 847 (420)
  in B, 710 (546) in C; tails of unwatched belts 740 (666), 540 (334), 571 (464); inserters' belts 103 (84), 175
  (112), 171 (138). The far belts' icons (`bfar`, 640-700 a second) are read for the first client only. Belt
  traffic is `sl` nearly all of it (A 99.6 of 109 KB/s; B 88.3; C 77.5).

## 1. How the saving scales with players: the schedule is per client

The schedule lives in each client's belt state (`storage.f3d.bs` for the first client, `storage.f3d_extra[port].bs`
for the others: `src`, `srq`, `srcl`, ...), so **every client has its own copy of every source and a drill is
checked once for each client that has it in view**, not once for the world. Each check is a progress read and a
read of the drop lane's items (`check`, `find_new`), made again for the next client on the same tick.

Checks a tick, all clients together (all 108 or 180 sources in every client's view):

| | 1 player | 2 | 4 | 8 |
|---|---|---|---|---|
| B, JSON (drills) | 3.9 | 8.9 | 16.0 | 39.1 |
| B, binary | 3.8 | 10.3 | 22.0 | 44.1 |
| C, JSON (drills + chains) | 10.3 | 21.6 | 43.3 | 115.9 |
| C, binary | 10.4 | 19.7 | 43.6 | 121.9 |
| D, JSON | 10.3 | 21.5 | 41.9 | 119.9 |
| D, binary | 10.3 | 21.2 | 43.1 | 108.4 |

So the checks grow with the players in a straight line to 4 (about x2 at 2 players, 1.9-2.7; x4 to x6 at 4) and faster at 8 (x10 to x12),
and the saving a client is about the same at 1, 2 and 4 players and shrinks at 8.

**Under load the schedule stops hitting.** Drills' puts found where the schedule said, against misses, a tick: 0.48 :
0.07 with one player (87% hits), 0.86 : 0.24 and 1.84 : 0.35 at 2 and 4 (78-84%), but 2.05 : 2.38 at 8 (46%; binary
1.93 : 2.50). A miss measures the source again (two more checks), which is where the extra checks at 8 players come
from. The chains hold better (0.61 : 0.04 -> 1.0-1.2 : 0.3-0.4). At 8 players the game runs at 40 UPS with the
governor at its top; the schedule is then mostly re-measuring.

## 2. What a join costs with the schedule on

`tools/bench/sched_join.py`: one idle player joins, the 17 s from just before its hello. 180 sources is the track
alone; 1,000 is the track and 410 more drills on five belts beside it (`tools/bench/sched_scene.py`, all 410
working), every one inside the player's square.

| | bs traffic, KB | bs parts (datagrams) | Lane reads | Bridge ms a tick, mean | Slowest tick, ms |
|---|---|---|---|---|---|
| 180 sources, A (off), JSON | 2,218 | 183 | 56,378 | 11.7 | 163 |
| 180 sources, D (sent), JSON | 1,635 | 169 | 46,580 | 10.8 | 146 |
| 1,000 sources, A, JSON | 4,836 | 372 | 114,567 | 18.7 | 129 |
| 1,000 sources, D, JSON | 3,074 | 254 | 69,948 | 16.2 | 152 |
| 180 sources, A / C / D, binary | 2,437 / 1,730 / 1,719 | 189 / 173 / 170 | 55,515 / 46,981 / 46,879 | 11.1 / 9.8 / 9.9 | 134 / 137 / 151 |
| 1,000 sources, A / C / D, binary | 5,297 / 3,028 / 3,025 | 369 / 235 / 252 | 114,974 / 71,165 / 70,965 | 16.6 / 14.0 / 15.1 | 139 / 168 / 142 |

- **The `ss` burst itself** (JSON, where `/f3d-bs bytes` counts it): 180 sources 15.0 KB of `ss` in 433 records, 38.2
  KB of `sv` in 771, 6.1 KB of `sb`: 59 KB, 3.6% of that join's belt traffic. 1,000 sources: 77.4 KB of `ss` in
  2,289 records (each source is told about 2.3 times in its first 17 s: once armed, again as its rate is measured
  and its first puts re-base it), 118 KB of `sv`, 24.6 KB of `sb`: 220 KB, 7.2%. It rides in the parts that are
  sent anyway: the join with the schedule sent needs **fewer** datagrams than without it (169 against 183; 254
  against 372), because the drills' belts are no longer read in full every update.
- **A join is cheaper with the schedule on, not dearer**: 26-43% less belt traffic, 15-39% fewer lane reads, 8-16%
  less bridge time a tick over the 17 s. Sources are armed 256 a tick (1,000 take four ticks).
- **The join tick** is the first load, 130-170 ms on this laptop in every case (`bridge` 64-83 ms of it in the
  trace), and the schedule does not show in it: the six pairs differ by -17 to +29 ms either way.
- A gap in the tooling, found here: **on binary frames `/f3d-bs bytes` does not count the `ss` / `sv` / `sb`
  blocks** (`belt_sim_write.lua` `part_bin` adds its sizes up before it writes them; only the empty `lg` head they
  bring shows, 0.8 KB). The JSON writer counts them. For binary the burst is about 44 bytes an `ss` record at 4
  bytes a number (19 KB for 180 sources' 433 records, about 100 KB for 1,000), an estimate from the format.

## 3. Does the governor shed less with the schedule on?

The governor's pressure (0-16; `/f3d-status`), median / highest in the step:

| | 4 players | 8 players |
|---|---|---|
| A, JSON / binary | 7 / 10; 5 / 5 | 16 / 16; 16 / 16 |
| B | 6 / 9; 2 / 2 | 16 / 16; 15 / 16 |
| C | 6 / 8; 2 / 3 | 16 / 16; 15 / 16 |
| D | 4 / 7; 6 / 8 | 16 / 16; 16 / 16 |

**At 4 players a little less** (lower than A in five of the six schedule runs, by 1-3 steps), which matches the
bridge time it saves there. **At 8 players no**: the pressure is at the top of the ladder in every case. Every
client's rate level is 3 (its highest) at 4 and at 8 players in every case.

## 4. One schedule for the world instead of one a client (estimate and design note; not built)

**What it would save.** With every source in every client's view (this test), a world schedule makes the
one-player number of checks whatever the players: B 39-44 -> about 4 a tick at 8 players, C 109-122 -> about 10,
that is (N - 1) / N of the checks: half at 2 players, three quarters at 4, seven eighths at 8. In time: `bs.sched`
at 8 players is 0.77-0.84 ms (B) and 1.41-1.55 ms (C, D) a tick against 0.19 and 0.40 with one player, so about
0.6 ms and 1.1 ms of the 23 ms tick, 3-5% of the bridge's time at 8 players, 1-3% at 4 (0.3-0.7 ms of 12-16). The
lane reads the checks make would fall the same way (they are not counted by cause, so no number). Where players
stand apart, only the sources in more than one view are shared, and the saving is that much less. It would also
make the schedule's answer the same for every client, where today two clients can hit and miss the same put.
What it would not change: each client's own belt records still have to be brought up to date on a put
(`read_put` -> `event_belt`), and its `ss` / `sv` still have to be sent to it.

**What would change in `belt_sim_sched.lua`:**

- `state_of`: the per-client tables (`b.src`, `b.srq`, `b.srcl`, `b.srcb`, `b.srqc`, `b.srq_t`, `b.src_bi`,
  `b.src_rn`, `b.src_mach`, `b.srcm_bi`, `b.srcm_done`) become one table for the world in `storage` (say
  `storage.f3d_sched`), each source with the set of clients that have it in view; a client keeps only its
  membership and what it was last sent (`seq`).
- `M.arm`, `M.arm_mach`: add this client to the source (making it when it is the first) instead of making a
  source; the armed-from-the-actors'-list loop in `M.tick` stays per client.
- `due_at`, `next_due`, the due loop in `M.tick`: one due list, run once a tick from the world's place in
  `belt_sim.tick`, not once for each client; `sched_cap` (256 a tick each client today) one cap.
- `check`, `check_mach`, `find_new`, `plan`, `mach_measure`, `mach_event`: read the progress and the drop lane
  once (`e.ux`, the highest id seen, belongs to the source), decide hit or miss once, then for each member client
  do what is the client's own: `read_put` (its belt record through `H.event_belt`) and `send_ss` / `send_sv` into
  its payload.
- `rebase`, `mach_miss`, `to_polling`: `seq` and the parameters belong to the source; every member is told.
- `drop_src`, `set_drop`: a client leaving the view (or saying bye) leaves the source; it goes when its last
  member does. A source's drop belt must be in each member's `b.belts`.
- `M.has`, `M.mach_has`, `M.unwatched`: a belt is unwatched for a client when the source is running and that
  client is a member.
- `sending`, `send_ss`, `send_sv`, `M.collect`: read the client they send to (`storage.f3d.client`); the fan-out
  has to make each member the served client in turn, as `session.lua` does for a tick, or be given it.
- `M.report`, `M.report_mach`: sources of the world, members a client.

Determinism stays as it is as long as the world table is in `storage` and changed only in `on_tick` from game
reads; the payloads and counters stay module-local.

## 5. Two peers

Nothing non-deterministic was provoked. `tools/mod_tests/bridge_world/36_two_peer_sched.py` (the fake Factorio
API; slice 16's way) runs a host and a joiner that starts from a copy of the host's storage with every module
loaded fresh, the same ticks and packets for both, and compares the two storages leaf by leaf every five ticks for
1,500 ticks, with `sched`, `sched_mach` and `sched_send` on, six drills and three machine chains, two clients (the
first saying `ss`, the second not), and, while both peers run: a drill blocked and one off as the joiner arrives,
then freed; a third client (with `ss`) joining and leaving; the second client's rejoin (bye, then a hello with no
welcome); `sched_mach` off and on; `sched_send` off; `sched` off and on; a chain starved and a drill off; research
finishing (every source measured again). The storages stay identical. By reading: the switches are kept in
`storage.f3d_bs` and read at every tick's start (a joining peer has them), whether a client is sent the schedule
comes from `storage.f3d.client` (its hello's `ss`), and what is module-local (`BS.counts`, the payload, `/f3d-bs
bytes`) is only counted or sent.

Limits: a real second Factorio peer was not run (that needs the game's own window; headless it cannot join as a
client). In the fake world both peers share one world, so a client that joins while both run is given a
character by each: for such a client only its belt state (`bs`: the schedule's sources, due lists and lanes) is
compared, the clients that were there before the joiner are compared whole. The slice was not checked against a
deliberately broken schedule.

## Second pass: a copy of a real base

A copy of the "Lets Play Ep16 mid" save (one player holds 60 UPS on it here: 59.9 mean, 59.1 lowest 5 s), players
spread 96 tiles round the first character, cases A and C on binary frames, 1, 2, 4 players:

| | 1 player | 2 | 4 |
|---|---|---|---|
| UPS mean (lowest 5 s), A | 59.9 (59.1) | 59.8 (58.6) | 54.8 (47.8) |
| C | 60.0 (59.8) | 59.0 (51.4) | 56.9 (50.6) |
| Bridge ms a tick, A | 8.2 | 9.9 | 15.4 |
| C | 7.7 | 9.5 | 13.5 |
| Governor pressure median / max, A | - | 0 / 0 | 10 / 14 |
| C | - | 0 / 1 | 12 / 14 |

Bridge time 4-12% less with the schedule; UPS and the governor no clear difference. Two things there need a look
before anything else is read from this pass:

- **The machine chains never ran on the schedule on that base.** There are no drills in view; `sched_mach` armed
  98-341 chains a client, of which 0-20 were "running" and the rest "blocked" or "off", and **not one hit was
  counted in any run** (hit 0, held 0, miss 0-2), while the seek reads ran at 20-34 a tick a client all the time
  (`sm_seek_reads`; `max/tick` reached the cap of 256 with a carry of 5,288-12,804 in the walking runs). On the
  track the same code hits 94% of the chains' events. So on this base `sched_mach` costs reads and gives nothing.
- **Unresolved: in two of five walking runs with C the first client's lane table was empty at the end of the step**
  (0 lanes, 113 and 124 sources) and it had been sent no lane contents during it (no `sl`, no `pc`; 7 lane reads a
  second against 466 and 655 in two A runs). A repeat of the same case did not show it (310 lanes, 167 reads a
  second), an idle player never (1,860 lanes), and the A runs never for the first client (276-920 lanes). But the
  walking runs on this base differ a lot from one to the next whatever the case (A: 196, 466 and 655 reads a second
  in three runs of the same step), and clients standing where there are no belts have 0 lanes in A too, so this is
  not shown to be the schedule's doing. Worth a look with `/f3d-bs sched` and a client's `b.lanes` while a player
  walks there. The counters of one such trio of runs are in `laptop-sched-load/ep16-walk-counters.json`.

## After the fixes (`fix/sched-load`)

Three things this test found were taken up on `fix/sched-load` (bridge only; each behind a `/f3d-bs` switch, on by
default, off = as before). Same laptop, same caveat: ratios, headless, one or two runs a case.

**1. Machine chains that never run (`/f3d-bs sched_seek_lean`).** Why they never hit on the real base: nearly all of
its machines stand idle (output full or no ingredients), and an idle chain was still sought, its hand read every tick
for 400 ticks, then left 600 to 3,600 ticks, then sought again: 400 reads in every 1,000 to 4,000 ticks a chain, for
an event that does not come. Not beacons, modules or stack inserters: nothing was moving. Now a chain whose machine
made no progress while it was measured and whose hand is not moving goes straight back to polling (two checks, then
its back-off), a seek sleeps to the end of the craft while the hand can only wait for it (nothing to pick up, or no
room to put down), and a chain whose belt the client has not loaded goes back to polling instead of being sought.
On the copy of the real base, an idle player in the middle of it, 120 s:

| | Chains kept | Checks a tick | Seek reads a tick | Lane reads /s | Bridge ms a tick |
|---|---|---|---|---|---|
| Schedule off | 0 | 0 | 0 | 961 | 8.7 |
| Chains on, `sched_seek_lean` off (before) | 98 | 10.9 | 10.9 | 962 | 8.6 |
| Chains on, `sched_seek_lean` on | 4 | 0.002 | 0 | 961 | 8.4 |

Seek reads are gone and nothing accumulates. No chain runs on that base (it is idle), so there is still no hit rate
to give for it; on the track, where chains do run, they hit 98% (0.59 hits to 0.01 misses a tick) and the schedule's
checks a tick with one player fall from 10.4 to 5.3.

**2. Under load (`/f3d-bs sched_shed`, `sched_shed_p`).** While the governor's pressure is 12 or more (of 16) a
client's schedule stands down: no source is checked or measured again, every one is said off and left to the polls
and the belts' watch as with the schedule off; after 600 ticks at 6 or less the sources come back 8 a tick. With 8
players the schedule's checks go from 109-122 a tick to 0 and its module from 1.5 ms to 0.04 ms a tick; the hits no
longer fall to 46% because nothing is predicted there. Schedule off against schedule + chains, binary, two runs each
after the fix:

| | 1 player | 2 | 4 | 8 |
|---|---|---|---|---|
| UPS mean, A | 60.0, 60.0 | 60.0, 60.0 | 57.9, 56.7 | 39.5, 40.5 |
| C | 60.0, 60.0 | 59.8, 60.0 | 56.6, 57.7 | 37.5, 40.3 |
| Bridge ms a tick, A | 6.6, 6.6 | 9.6, 9.0 | 14.5, 11.7 | 22.8, 23.5 |
| C | 6.0, 6.1 | 11.1, 9.7 | 15.4, 13.3 | 26.1, 22.8 |
| Checks a tick, C | 5.3, 5.3 | 10.9, 11.9 | 18.8, 22.7 | 0, 0 |

**Whether C at 8 players is now "no worse than A" these runs cannot show.** One pair is level (22.8 against 23.5 ms,
40.3 against 40.5 UPS), the other is not (26.1 against 22.8 ms, 37.5 against 39.5 UPS), and case A alone ranges from
19.8 to 23.5 ms at 8 players over the four runs made on this branch and the one before it. What is shown is that
the schedule itself does nothing there any more. At 2 and 4 players the same spread hides the 7-17% the first run
gave `sched`: more repeats, or a machine at full speed, would be needed to say more.

**3. A walking client with no lanes: not the schedule, and not a fault.** `tools/bench/sched_walk_probe.py` samples
a walking player's lane table, its character's place and the belts within 24 tiles of it every 3 s. Eight runs from
the same start on the copy of the real base (four seeds, schedule off and on): in six the player walks out of the
base within 10-30 s (the start is at its northern edge) and has no lanes because there are no belts near it, with
the schedule off as much as on. The runs that looked different were the same thing: the path depends on the
wall-clock timing of the walk, so two runs of one seed part ways. In the one seed that stays in the base, lanes
fall to 0 for 3-6 s among 570-630 belts and come back, with the schedule off and on alike: the profile's map
activity moves the focus away (40 tiles a second) and the simulated square follows the focus, not the character.
That was not proven tick by tick (the probe does not log the focus), so it stays the likely reading, not a
measured one. With `sched_seek_lean` the chains left behind are parked rather than sought (before, 113-399 lingered
with their belts gone).

**Tooling.** On binary frames `/f3d-bs bytes` now counts the `ss` / `sv` / `sb` blocks (a join with 180 sources:
`ss` 21.5 KB, `sv` 33.9 KB, `sb` 5.5 KB, where it showed nothing).

**Tests.** `tools/mod_tests/bridge_world/37_sched_shed_lean.py` (both switches, on and off), and the two-peer slice
now holds the pressure high and low again while both peers run (both shed and come back, storages identical over
2,500 ticks). The whole mod suite passes: 524,003 checks, 523,994 on binary frames.

## How to run it again

```
python tools/bench/sched_load.py                       # the track: cases A-D, JSON and binary, 1, 2, 4, 8 players (about 50 minutes)
python tools/bench/sched_join.py --wire json           # the join: 180 and 1,000 sources, cases A, C, D
python tools/mod_tests/test_bridge.py                  # with slice 36 (two peers)
```

`bridge_load.py` gained `--home X,Y`, `--roam N`, `--hello-extra JSON`, `--step-begin CMD` / `--step-end CMD` (RCON
commands at a step's ends, their replies kept in `summary.json`) and the UPS's `mean` and `low5` (the slowest
stretch of at least 5 s). From Git Bash a command that starts with `/` is turned into a Windows path on its way to
Python: `MSYS_NO_PATHCONV=1`, or run it from a script, as `sched_load.py` does.

## What this does not say

Nothing was drawn or seen in a window. One run a case: differences of a UPS or two, or of a few percent of bridge
time, are inside what a repeat would move. The players all stand at the two stations, the best case for the
schedule and the worst for its per-client cost. No real second Factorio peer. The Ep16 pass is one run of two
cases, with the two open points above.
