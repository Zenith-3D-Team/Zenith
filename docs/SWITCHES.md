# Switches and Settings Reference

All `--flag` client switches, `/f3d-perf`, and `/f3d-bs` bridge commands, moved from [RUNNING.md](RUNNING.md). Deep probe and optimization logs live in [PROFILING-NOTES.md](PROFILING-NOTES.md).

> **Contents:** [Bridge Cost, `/f3d-bs` & `/f3d-perf`](#what-the-bridge-costs) · [Client Controls & Gameplay](#client-controls) · [Looks & Shaders](#looks) · [Decoratives, Trees & Skies](#decoratives) · [Additional Client Flags (A–Z)](#additional-client-flags-from-troubleshooting) · [Menu, Mock, Relay & Native Flags](#menu-launch-mock-relay--native-switches-from-running-guide)

### What the bridge costs

#### Profiling & Busy Base

`/f3d-profile` turns per-module timing on (and off); after 10 s `/f3d-status` lists each module's
average script time per tick (`transport`, `world` (chunk snapshots), `movers`, `belt_items`,
`inserters`, ...). To try it on a busy base, `python3 tools/busy_base.py` builds one next to the
bridge's character on a test save (loops of belts full of moving plates, a block of assemblers
fed by inserters, power), profiles for 12 s and prints the report; `--clear` removes it again.
`--big` adds a main bus, a train, a robot network and a block of walls (20,000+ entities), and
`--measure out.json` connects a client of its own instead of needing one: it records each
module's time, the game's UPS with and without the bridge serving, chunk snapshot time, bytes per
second by message type and a call-by-call breakdown of reading belt items. CI's `busy` job runs
`--big --measure` against `tools/busy_budget.json` and fails when the bridge costs more than
twice the budget. On CI's runners the bridge costs about 6 ms per tick with 3,700 belt items in
view, nearly all of it `belt_items`; the game keeps 60 UPS. On a laptop with `--big` (about 25,000
entities) and the windowed client connected it costs about 15 ms a tick. For a client that says
`bl` in its hello (Zenith does; `busy_base.py --measure`'s own client doesn't), a belt lane whose
item count and front and back items haven't moved isn't read or sent again: on the owner's save
at its busiest belts that took `belt_items` from 12-15 to about 5 ms a tick. (A full belt that
flows moves whole item gaps between some checks and would look unchanged, so every other update
is read a tick early, and a check that can't tell reads the lane in full.) If a module is expensive, the "Belt item, ground item and inserter radius" and "update interval"
settings below are the first things to turn down.

#### Work Budget & Update Rates

Two things keep the bridge from making a slow tick. **The work budget** (`scripts/budget.lua`):
everything that can be big (chunk snapshots, map charts, the handshake, another planet's remote
view, Factoriopedia, statistics, the trains on the map, hover info) is done in slices, paid from
300 work units a tick by default (about one entity read each); the client may change it
(`budget`, 50 to 20000) and hears once a second how it is used (`wb`, docs/PROTOCOL.md "Work
budget"). **Update rates** (`scripts/rate.lua`): at `rate` level 1 to 3 the costliest periodic
updates (belt items, far lanes, movers, then machine states, enemies, plants and spawners, then
fluids, trains, turrets, inserter hands) come less often, each level doubling their interval; the character's own
updates never slow. A `bs` client's belt updates (reads of the input spots, not glided positions) slow
not at all by default (`/f3d-bs own_rate` and `period_max`, below: `period_max 0` stretches them to 12 ticks at level 3, as before). Hold the game at 60 UPS sets both; `/f3d-rate 0-3` sets the level by hand, `/f3d-rate <0-3> hold` holds it against the clients' `rate` commands until `/f3d-rate free` (measuring one level). While the bridge makes its first load of the belts (joining, a jump: `bs` with `ld` while the square loaded is
under 3/4 of the belt item distance) and 8 s after, Hold 60 UPS takes no step and keeps the budget at 150
or more; in v2 (`--governor-v2=on`, default), when the load ends while UPS is still below 58.5, the budget
stays cut rather than snapping back to 300 and grows back once UPS recovers. Under v2 (`--governor-v2=off`
restores legacy v1 behavior), Hold 60 UPS also pulls outer moving belts down (`near` 96, 64, 48) ahead of
`view`/`fps`/`far`, tolerates single client frame hitches up to 0.6 s in `_measure()`, uses a 30-unit
budget floor and 1.5 s step interval below 45 UPS, and on `NO_GAIN` (25 s) unwinds distance/view/fps/map
steps while keeping `rate` and budget holds active (`ups_governor.gd`).

**Fast budget cut** (`--budget-fast=on|off`, on; `ups_governor.gd`): Lua can't read a clock, so the client times the
ticks' arrival. When the ticks that arrived over the last quarter second come to under 50 a second (a normal quarter
second holds 15; a 130 ms tick in it reads about 50 or less), the work budget is cut by 30% at once (to 60 units at
least) and sent with the usual `budget` command, at most every quarter second, instead of waiting for the 3 s
reading and the half-second cadence. The growing back is unchanged (the 10 s reading at 59 UPS). Nothing is cut
while the first load runs or for 8 s after, during a screenshot's full detail, with Hold 60 UPS off, with
`--bridge-budget=` pinned, in the first 10 s after joining, or when no tick at all arrived in the window (a save's or pause's first quarter second reads as a long tick and may
cut once or twice; after that nothing more). Off: only the 3 s rule. It cannot make a long tick shorter, only shrinks the next ones'
slices of chunk, map and train work.

**Bridge governor** (`--bridge-governor=on|off`, on; `ups_governor.gd`; docs/multiplayer/bridge-governor.md): the bridge holds 60 UPS for every client. While the world is ready the client sends `ups` once a second (the UPS it measures over 3 and 10 s, whether it is loading, whether Hold 60 UPS is on). While the bridge's `wb` carries a `gv` array under 3 s old, the client's Hold 60 UPS takes no new step in `rate`, `entity`, `updates`, `near` or `far`, gives the ones already taken back one every 5 s (newest first), and takes a minimap, view distance or FPS cap step only once the bridge is at its last step; the work budget is unchanged. F4 and the settings say "server holds 60 UPS: step n of m". Off: no `ups` is sent and `gv` is ignored, as before.

**Megabase saves and ticks over 33 ms**: a save stalls the server for as long as the map takes to write (seconds on a
megabase), and every client sees it as one huge tick. Choose a longer autosave interval in Settings → Other (the
server's autosave interval; 10-20 minutes on a big base, `autosave_interval` in `server-settings.json`) and fewer
slots. `non_blocking_saving` (`server-settings.json`, off by default; the performance test's settings file keeps it
off) lets a Linux server save in a forked process so the game doesn't stop for the write; Factorio marks it
experimental and it needs Linux (a Windows server ignores it), and it uses extra memory while the save runs. It
needs no change in Zenith. A save made by hand with `/server-save` stalls the same way.

#### Belt Simulation Switches (`/f3d-bs`)

**Belt simulation switches** (`scripts/belt_sim.lua`, a `bs` client): `/f3d-bs` (console or RCON, no
restart) lists them; `/f3d-bs <name> on|off|default` sets one for every client (kept in the save), the
old behaviour back when off. `feed_edges`: lanes fed from outside what is sent are checked on every
update's tick, never quiet, and sent whenever they changed. `full_area`: every belt within the client's
belt item distance is simulated (off: its Belt updates cap and the entity distance bound the square, as
before). `inputs_first`: inserters and drills that use belts are checked themselves (their hands, their
mining progress) and wake their belts; input spots come before the other checks, the accuracy reads
outside the steady limit. `line_rereads`: lanes asked for again (`bre`) are read in groups on one tick
with their packed runs. `/f3d-bs bound <share>`: the share of the work budget the belts' work a tick may
take before the square is cut from the outside (default 0.6; 0: never cut). What they cost at 160 tiles:
`actor_backoff` (inserters whose hand stood for 4 checks are checked every other update, drills about when
their progress comes round), `drift_far` (drift checks half as often from 48 tiles, a quarter as often from
96), `bre_cap <lanes>` (at most that many asked lanes read an update, in the order asked, the rest
waiting their turn, at most 2,048; default 192, 0: all), `quiet_backoff` (watched lanes standing for 6 and 12 checks are checked 2 and 4 times
less often), `pc_ids` (every packed lane's drift check carries its front and back items' ids, `pu`,
outside the accuracy extras' share: off, only while that share has room, which at 160 tiles was 61 of
85,080 packed checks, so a packed lane the client had a whole gap or more off by its ids never showed;
off by default, as it changed nothing measured), `hold_inputs` (a splitter's input found at its check as the
client's last read of it left it, a packed one by its front and back items' ids too, is sent in `sh`: the
client puts it back so and holds its items there, not crossing into the outputs, until its next read; the
game's own update order holds a backed-up balancer's input a tick or more where the belt rules let its item
go, and a watched lane is sent only when the game's changes, so the client's balancers drained where the
game's stood). The others on by default. `area square|trace` (the owner's design; default square): with
`trace` the bridge loads only the belts within `trace_near` tiles of the focus (default 48: what the
player sees at the normal zoom, about 107 x 60 tiles), the belts feeding them traced back to their
origins (at most `trace_hops` belts back, default 200; an origin is a belt nothing loaded feeds, whose
inserters and drills are the input checkpoints) and the belts they feed `trace_down` belts on (default 8;
where a line is cut its exit lane's wall is watched every update, `ew`). Belts within the belt item
distance that don't feed what is seen aren't loaded (their far lane icons stay); `fr` is then the near
square, and the far lanes leave out the traced belts beyond it. `checkpoints` (off by default): the lanes
where our copy of the belt rules is known to go a tick from the game's (a splitter's inputs, a lane an
inserter takes from, an underground entrance an inserter drops on) are checked every update, never
quiet, packed ones by their ids. `crossings sim|game|hints` (default `hints`): with `hints` splitters' outputs are
watched as with `sim` (quiet when standing), and when a side's outputs changed, unless its lanes are all packed
end to end with one kind of item (stacked or not; 2 items fill a splitter's output or input, 4 a belt's lane), a
few crossing hints go (`bs` `sx`: the items on its outputs and at its inputs' fronts, by unique id; no input sent
in full), which the client follows (`--belt-sim-split-hints`); an output packed with mixed items is checked by its
ids too, so a packed flow sends hints and no `sl`. Hints and those id checks have their own `hint_units` (400 work units an
update, apart from the 2,000 `extra_units`, so the id and tail reads can't starve them; none once the square is cut,
never over the bound) and go only to a client that reads them (JSON, or
binary wire version 5 or later). `sx_packed` (on; off: as before) and `sx_beat` (300 ticks): a side that gets no
hints (packed with one kind, or over `hint_units`) sends packed rows instead to a client whose hello says `sxp`
(`sx` records with out0 -1: the items at its inputs' fronts, from the watch's own id checks or read for it out of
`sx_units` (3000 an update), held once they stood 2 checks, sent when that changes and every `sx_beat` ticks; its
inputs then get no `sh`, and a splitter holding a front is checked every update), which the client follows (`--belt-sim-split-packed`): a backed-up balancer's input the
game holds is held, an item crossing only once a row no longer has it at the front. The old way: `crossings sim` with the client's
`--belt-sim-split-hints=off`. With `game` every splitter's output
lanes (lines 5-8, a lane splitter's 3-4) are checked on every update, never quiet, packed ones by their ids,
and read (`sl`) whenever anything but an even flow happened, so each crossing reaches the client within an
update of the game making it; measured offline on the 80 x 80 recording at -62,-26 (docs/BELT-SIM-PLAN.md,
the cross round) reads of the outputs every 6 ticks made the simulation worse than running the splitters
itself, so `game` isn't the default. With `/f3d-profile`, `/f3d-status` also lists the belt simulation's parts
quiet, packed ones by their ids. `own_rate` (on): the updates follow their own rate job (`bs` in
rate.lua: tier 3, at most 12 ticks), so the client's `rate` levels 1-2 (Hold 60 UPS's first steps) leave
them every 6 ticks and level 3 doubles them once; every update is a read of every input spot, so a
longer period is a staler bus, not a smoother glide (off: the glided belt items' job `bi`, 12, 24, 48
ticks at levels 1-3, as before, which under Hold 60 UPS left the owner's bus with gaps along every lane).
Hold 60 UPS then buys its UPS from the steps after `rate` (the minimap, the entity distance, the belt
item distance, which shrinks the square the bridge reads; its Moving belt items steps, 3000 and 1500, are the
belt cap, which a `bs` client's square ignores under `full_area`, so the governor skips them: `--ups-updates-steps=on`
takes them again). `period_max` (6, the detail interval: never stretched; 0: rate.lua's 12 ticks at level 3, as
before): the longest period `bs` is stretched to (measured at -62,-26: 6 ticks at level 3 cost 1-2.5 ms a tick of
bridge and about 1 UPS, and kept phantoms under the 2% gate in 4 of 5 runs where 12 ticks did in 1 of 6; visible the
same: "Update rates at the owner's belts", below).
Measured live at -62,-26 (Hold 60 UPS on, `--record 60`, 2 runs each): before, updates of 24-48 ticks at
rate 2-3, live visible 78-80%, phantoms 7-8%, the copper and iron buses mostly empty with streaks; with
`own_rate`, 12-tick updates at rate 3, live visible 79-81%, phantoms 8-10%, the buses mostly full with
scattered gaps (the score doesn't tell the pictures apart). The game ran at 30-50 UPS in every run with
the client's ~1 s jobs up, so the governor reached level 3 either way. `drift_watched` (off): on, watched belts' lanes (an inserter's or
drill's belt, the belt behind a pickup belt, a splitter, a loader, a wired belt) get drift checks (`pc`) in
the same turns as the rest, their own checks' quiet timing left as it was; off, as before, they had none:
a watched lane is sent only when the game's changes, so one the client got wrong while the game's stood
(a backed-up bus) stayed wrong. On the every-tick capture at -62,-26, 2.0% of the game's items were holes
on lanes that never got a drift check, 0.6% on lanes not read for 400 ticks or more. Off by default: on that
recording through the offline harness (600 ticks after a fast first load, `bre` answered) it sent a third
more drift checks and asks for nothing measurable (by place 95.42% on, 95.49% off; phantoms 2.21 / 2.17%). With `/f3d-profile`, `/f3d-status` also lists the belt simulation's parts
the client's ~1 s jobs up, so the governor reached level 3 either way. `walk_load` (units a tick, default 1200; 0 or off: as before) and `walk_near` (tiles, default 96): while the
square every belt of which is loaded (`fr`) reaches less than `walk_near` tiles from the focus (walking,
a jump: the view isn't all loaded), first loads get at least `walk_load` work units a tick instead of their
share of the work budget, which at Hold 60 UPS's budget floor is LOAD_MIN (400). Walking laps at
-62,-26 at the character's own speed, the bridge loaded about 14 lanes a tick: along the bus the loaded
square fell to 4-8 tiles round the character and the view showed a third of the bus's items
(tools/belt_walk_check.py, docs/BELT-SIM-PLAN.md's walk round); with `walk_load` 1200, 2 runs each,
visible while walking went from 65.0 / 87.2% to 91.2 / 93.6%, phantoms 2.1-2.2% on recorded lanes either way,
for about 0.5 ms a tick more while walking. Standing with the square loaded it changes nothing. `send_cap` (bytes a
tick, default 30000; 0 or off: as before): an update's parts (about 28 KB each) are sent over the ticks after its
due tick, about `send_cap` bytes a tick and one part at least, oldest update first, each part still stamped with its
update's tick (`k`), instead of all on the due tick; under a cap below 30000 the parts are made smaller with it
(about cap / 7.5 numbers), so a tick's bytes stay near the cap. Windows gives the client's UDP socket 64 KB: of three or more
parts sent in one tick the client lost the last ones whenever it hadn't read between them (0.1-1% of parts in
every join at -62,-26, always an update's last parts, lanes that then waited for their next read or a `bre`), and
the due tick carried the whole text cost (`bse.text`, 7-16 ms a due tick at 6 ticks). The spool is module-local:
only what is sent depends on it. Measured at -62,-26 (perfbridge round, 2 runs each, the join's first 90 s traced):
ticks sending over 64 KB 280 / 303 -> 6 / 9, `bs.emit` ticks over 20 ms 40 / 47 -> 3 / 5, the bridge's worst tick
130 / 130 -> 104 / 91 ms; lost parts 0.34 / 0.17% -> 0.67 / 0.05% (the client's I/O thread, polling every 1 ms at
below-normal priority, still misses two ticks' datagrams now and then), game UPS unchanged (median 40-44 either
way: the bridge's steady cost and the client beside it). With `/f3d-profile`, `/f3d-status` also lists the belt simulation's parts
(`bs.watch` watched belts, `bs.feed`/`bs.edge` lanes fed from outside and leading out, `bs.actor`
inserters and drills, `bs.drift`, `bs.bre`, `bs.load` first loads, `bs.scan`, `bs.queue` the update's
queue, `bs.emit` the message text; `bsq.*`, `bse.*` their pieces), each inside `belt_items`.
`extra_spread` (on; the perfbridge2 round): the reads made for accuracy alone (`extra_units`, 2,000 work units an
update: the packed runs round lanes the client asked for again, the tails of changed watched belts, the reads round
a settled one) are spread over the update's ticks, twice an even share (2 * 2000 / (period - 1)) a tick at most, the
rest of the steady queue waiting a tick (never on the due tick); off, they land wherever their step comes, which for
the asked lanes' runs was all on the round's first tick (`bs.bre` 6-11 ms there at -62,-26, the update's worst tick
after the due one; at an even share the asked groups took a tick apiece and held the watched belts' checks back to the
due tick). The same round made the bridge cheaper without a switch: the parts' numbers are written as text where they
are read, so a part's text is one `table.concat` a range instead of a loop in Lua over every number (most of
`bse.text`, 9-10 ms an update at -62,-26: 1.3 -> 0.4 ms a tick live); each lane's meta is kept for its re-sends (`bre`,
reloads); a lane of one item is read by its totals (one call instead of four); the lines' lengths are cached; the
movers' list is written as text with each mover's prototype id read once a search (a send of ~150 movers was 6.6 ms,
`helpers.table_to_json` and five calls a mover); the belts' scan reads at most two fresh chunks a tick once a scan
exists (`bs.scan` 30-85 ms on one tick when the chunk lists expired together). Measured at -62,-26 (the perfbridge2 round, docs/BELT-SIM-PLAN.md: the join's first 90 s traced, 2 runs each): the
bridge 13.1 / 12.0 -> 11.5 / 12.3 ms a tick median, p90 31 / 30 -> 26 / 26.5; the join's first 10 s 23.4 / 22.6 ->
18.6 / 18.4 ms median, ticks over 16.7 ms there 423 / 432 -> 353 / 333 of 600; game UPS median 40.8 / 43.0 -> 45.3 /
45.8, p10 31 -> 35.5; `bse.text` 1.3 -> 0.45 ms a tick, movers 2.0 -> 1.0-1.2; live visible 95.9% either way, phantoms
2.4-2.6% -> 2.0-2.8%.

The 0.2.1 hotfix's belt housekeeping (the bridge performance plan's change 3; each on by default, off: as before):
`quiet_first` (a watched belt whose lanes are all quiet is passed over before its `valid` is read: one call per
watched belt per update less; one gone without an event is dropped when its check comes up), `watch_nosort` (the
watched belts' order made with number sorts of their scan indices, no Lua comparator, and only when the watched
set, a spot or the scan changed, not whenever any belt loaded; the actors' list walked to its length at the round's
start instead of copied), `scan_step` (a new scan once the focus moved max(1, r / 32) tiles, 11 at 352, instead of
every tile; the square's middle lags the character by as much, its far edge alone), `far_load_cap` (first loads of
belts past `walk_near` get 400 units a tick unless the tick's work budget is three quarters unused, instead of half
the budget: the far edge on laps; only once the client's square has been loaded whole, so a join, a resync or a new
surface loads at the full share: capped from the join on, a cached join's belts finished loading at 23-27 s instead
of 9.6, with no better UPS meanwhile), `near_spool` (on; `/f3d-bs near_spool on|off|default`: belt simulation
spools (`bs`) generated within the near bubble around the player focus jump to the front of the `bs` send spool via
`near_spool`, so local belt builds, rotations, and lane edits flush even when outer chunks have parts waiting under
`send_cap`; off queues all `bs` chunks FIFO). `walk_far_fix` (off by default; `/f3d-bs walk_far_fix on|off|default`): inside `far_tick`, an unloaded chunk inside `sq` keeps `far.done[key]` only when `far.sent[key]` is already non-nil and clears `far.done[key]` otherwise, so chunks never sent before `sq` moves or shrinks queue immediately for `bfar` instead of waiting for `bfar_safety`. `walk_load_prio` (off by default; `/f3d-bs walk_load_prio on|off|default`): only for a client whose hello says `wlp` (`--belt-walk-handover`; a client without it is served as with the option off): refreshes `b.thin` / `b.thin_fr` per tick in `belt_sim.tick()`, triggers `step_load()` before steady sweeps whenever an unloaded ring lies `< max(56, draw_radius())` (taking at most half the budget left, at least 400 units), keeps `near_floor` at the walk floor up to `draw_radius()` instead of collapsing to `LOAD_FLOOR = 200` above `56`, keeps at least half the steady queue's limit so watched belts' and actors' checks never stand a tick, and thins non-actor `pc` drift checks to a quarter of the queue's limit a tick (running in full again after 120 ticks without finishing) and `read_runs` extras while `b.thin` is true. `sxp_fix` (off by default; `/f3d-bs sxp_fix on|off|default`): inside `belt_sim_watch.lua` `sxp_side`, when `urgent` exhausts `sxp_left` budget, retains `f[h] = st[7 + h]` and preserves the held streak `st[si]` (keeping `known[h] = false`) instead of resetting `st[si] = 0` (`s[h] = 0`). Measured on the owner's base (art-src/perf-plans/after.md): the bridge's
belt part about as before settled, `bs.load` on laps 1.3-1.5 -> 1.07 ms.

#### Bridge Performance & Responsiveness (`/f3d-perf`)

**Performance switches** (`scripts/perf.lua`, the 0.2.1 hotfix): `/f3d-perf` (console or RCON, no restart) lists
them; `/f3d-perf <name> on|off|default` sets one for every client (kept in the save), the old behaviour back when
off. All on by default. `chunk_text`: chunk snapshots (`chunk`, `ents`, `dec`) are written as JSON text in the
snapshot's own slices, under the work budget, instead of `helpers.table_to_json` in the outbox's flush (which cost
0.3-0.5 ms a KB outside the budget: 1.4-2 ms a tick while chunks streamed on the owner's base, 40-65 ms ticks in
photo mode); the same messages on the wire, except that an empty list is `[]` instead of `{}`. `far_lanes`: a
belt-simulating client gets no far lane icons read where its square covers them: none at all once the square
reaches the far distance (the client's belt item distance is its far one, so every chunk once loaded), and chunks
wholly past the far distance from the square's middle aren't read for a margin. `bfar_rounds` (off by default, far-static):
on, far lane icons are read round and round for every client and a chunk re-sent whenever its counts changed, as
before; off, a client saying `bfar` st 1 (`--far-static`) gets each chunk once and again only after a belt in it
changed, a `bfr` or the safety refresh, numeric `bfar_safety` (seconds, 300; 0 off; `/f3d-perf bfar_safety 60` or
`bfar_safety=60`). `wire_strips`: the look for wires
changed without an event (another player's hand, a blueprint pasted over poles, a script) reads the focus square in
8 strips, one every 30 ticks, so such a wire shows within 4 s instead of half a second (the whole square was 13.5 ms,
up to 49, twice a second); the client's own wire tools send theirs at once. `lightning_planets`: lightning is looked
for every 12 ticks only on planets whose prototype has it (Fulgora; the data stage lists them in the `zenith-planets`
mod-data), elsewhere every 300 ticks, for a script's `execute_lightning`. `states_near`: machine states within 64
tiles of the focus every 30 ticks as before, the rest of the focus square a quarter a round, so a machine further out
starts or stops its animation up to 2 s late. `requeue_slices`: a chunk queue of more than 512 put in a new order
(the view turned, the middle moved) by a job over the next ticks, 1,024 chunks a tick under the chunks' share of the
work budget, chunks still taken in the old order meanwhile, instead of all at once in the packet handler. Without a
switch, the chunk queue is taken from its head (`table.remove(queue, 1)` shifted the whole queue for each chunk:
60 us with 10,201 queued) and compacted every 1,024, and the chunks told as kept likewise. Not measured in the game
yet: the Lua tests check each against the old behaviour.

`/f3d-perf paste_any_type` (on; off: as before, QOL-GAPS E1): Shift+click pastes between different types go to
`LuaEntity.copy_settings` and the engine decides, as Factorio's own special pastes (assembler -> inserter, "enable when
the product < N"; assembler -> constant combinator; assembler or furnace -> requester or buffer chest...); a pair the
engine pastes nothing for says "Can't paste those settings here". Turning the target stays with the old pairs. Off:
only the same type, assembler -> logistic chest and chest <-> chest are tried, the rest refused before the engine.
`/f3d-perf paste_reach_limit` (off): the character's reach applies to copying and pasting settings.
`/f3d-perf st_low_power` (on; off: as before): a machine or lamp whose status is `low_power` counts as working in `st`
(1). In a brownout (a base drawing more than its plant gives, as roboports refilling) Factorio gives every powered
machine and lamp that status at once and keeps them running, slowed; with only `working` counted the client was told 0
for all of them, and every animation, lamp and working sound stopped until the power came back (v032-low-power). The
client already dims a lamp at low power (`pw`); machines are drawn at full speed. `no_power` stays 0. Off: only the
exact status `working` is 1.

`/f3d-perf undo_wires_tiles` (on; off: as before, QOL-GAPS U1): wires made and removed (a pole's cables removed is one)
and tiles laid and removed (a drag of the brush is one, the client's `st`) are undo entries (`hist` `wire`, `wire
removal`, `tiles`, `tile removal`), as in Factorio 2.0: undo takes a wire away or puts it back; undoing laid tiles marks
them for deconstruction (a ghost of the placed tile they went over instead, which deconstructing wouldn't bring back) and
takes their ghosts away, undoing a removal puts ghosts back; redo the other way round. Off: not remembered.
`/f3d-perf stock_replace` (on; off: as before, QOL-GAPS B7): a locomotive or wagon built (`build`) over one of its
fast-replace group, of another quality or another prototype of the group, replaces it where it stands, as 2.1.7's
manual fast replace (`create_entity` with `fast_replace` at its position and orientation, measured in 2.1.24: its
train, schedule, manual mode, colour, fuel and cargo kept; an automatic train comes out in manual mode), the old one
handed to the character and the new one paid from the hand. Off: rolling stock goes onto the nearest rail, where the
old one stands, and is refused.
`/f3d-perf clip_history` (on; off: one clipboard, as before, QOL-GAPS B3): Ctrl+C and Ctrl+X keep the last 20 copies
in a script inventory and `clip_cycle` steps through them; Alt+B leaves the clipboard alone, and a copy of nothing (or an
area too big) keeps the last copy. `/f3d-perf engine_flip` (on; off: as before, B6): H and V flip with 2.1.7's
`LuaEntity.flip`, Factorio's own (over the map's axis: an east-facing inserter's H turns it west; an underground
swaps its ends); off, `mirroring` is toggled and V also turns it half way, which was V's flip for an entity facing
east or west.

`/f3d-perf net_icons` (on; off: as before): the alerts' pass reads logistic and infinity chests too and lists those,
and rocket silos, whose status is out_of_logistic_network as `no_network` (`al`), for Factorio's no-network icon over
them (Interface → "Show missing logistic network icon"). `/f3d-perf ghost_info` (on; off: as before, QOL-GAPS E4): the
hover panel's answer for a ghost, or a building with an item request proxy, has its pending deliveries and pickups and
what construction robots are bringing it (`hinfo` `rq`, `pu`, `ow`; at most 600 flying robots read, while some are busy).

**Wide shots' effects radius** (`/f3d-perf shots_radius <8-256>|default`, a number, not on/off; kept in the save): projectiles, flame and acid streams, beams, explosions and ground fires (`pj`, `gf`) are sent within 48 tiles of the focus (the focus radius if smaller). A set value is the range round the focus whatever the focus radius, and the flying cap (400 projectiles, 2,400 beams' worth, 300 ground fires) grows in proportion (x radius/48). For a camera high over a base: `python tools/rcon.py "/f3d-perf shots_radius 256"` (a scratch server: the same through its RCON port). Cost: a quiet base nothing; in a big fight about 25-30 bytes per projectile, 40 per beam, 25 per fire per scan (every 2 ticks), so the cap's worst case at 256 is roughly 60 KB per scan; the search itself covers 28x the area at 256. `default` puts 48 back. The client draws whatever it is sent (no distance cut of its own).

The round after the hotfix (the bridge performance plan's changes 8-15), also `/f3d-perf` switches unless said:
`records_by_prototype` (on): a chunk record takes its prototype's type and id from a table made once a name instead
of reading `entity.type` five or six times, and natural entities (trees, rocks, ore, cliffs, fish) read only their
deconstruction mark, not their quality, upgrade and wires; the records are the same. `alerts_quiet` (on): the alerts
pass, which looks for the force's machines without power, fuel or ammo through every surface 32 chunks a tick, passes
over a chunk where it found none (a quarter of a chunk's price) until something is built, mined or changed there or
every tenth pass, and steps once a tick whatever the number of clients (its results are the same for all; with
clients of different forces the first one's). `one_search` (on): cargo pods (`cp`), spiders (`legs`), rolling stock
(`tr`) and enemy units (`en`) come from the movers' search of the focus square, which finds them anyway, by kind, not
from a search each of the same square (3-4 ms each on the owner's base); worms, which don't move, are searched every 300
ticks. How many of each the movers' search found goes into storage on its tick, so what those jobs keep there is the
same on every peer. A pod or train appearing with nothing else changed shows with the movers' next search (8-32 ticks
later) unless a rocket launch or a cargo pod setting off or arriving (their events) brings that search forward; a new
worm shows within 300 ticks. `robot_opt` (on by default; `/f3d-perf robot_opt off` to restore 60 Hz polling) caches force robot speed modifiers for 60 ticks, scales robot/charging/roboport cadences by rate factor and movement distance, uses `inv.is_empty()` for cargo reads, and caps work via the adaptive budget. `/f3d-bs two_call` (on by default; `/f3d-bs two_call off` for the four-call check every
time, kept in the save, and a save that never set it takes the default): a watched lane's check
reads its item count and its front item's place first and takes it as unchanged when both are as last seen, the
four-call check (stacks, back item) only when either differs and every fourth check anyway; not for lanes leading out
of the square or fed from outside it. What it adds to the check's blind spots: a stack count or the back item changing
with the count and the front the same, seen up to three checks late. Measured on the owner's base: 0.35 ms of bridge a
tick less settled, and as many of the game's items drawn at -62,-26 (97.8% visible, 1.2% phantoms). `/f3d-bs far_tier`
(off by default: no gain at 352 tiles on the owner's base, 40% more asks, a worse p99; it changes
when far belts are read), with `far_ring <tiles>` (96) and `far_units <belt units>` (1200; under 1 ms a tick at 6-tick
updates): the watched belts and the inserters and drills using belts within `far_ring` of the focus are checked every
update as before; those further out are checked in turn by a cursor that carries on where the last update stopped,
`far_units` an update (each at most once an update), an actor just before its belt so one that acted gets its belt read
in the same pass. Far watches skip downstream tail catch-up and `read_runs`, and `bre` asked groups run nearest-first
by scan index so `extra_units` stay near the character. The whole square stays loaded and simulated; every read still names its own tick, so a far input spot
read every second to fifth update reaches the client that much later (an inserter's drop 200 tiles away up to half a
second instead of 0.1 s). The far list is made again when the scan changes, else at most every 16 updates for one scan.
The plan's estimate: 0.9-1.4 ms a tick at the owner's settings; not measured.
`/f3d-bs target_spots` (on; off: as before): an inserter's or drill's belt is its pickup or drop target when the game
has one set and alive, else the belt on the tile of its pickup or drop spot. In 2.1 a drill has no `drop_target` until it
first puts something out (a replaced target stays a dead entity until then), and the bridge reads a chunk's targets
once and keeps them, so a drill placed before its belt, or a belt laid or replaced under a running drill, was never an
input spot: its belt wasn't watched and its items reached the client only when a drift check happened on one and the
client asked again (the owner's fresh world: on a copy of a new map, a drill feeding a 30-tile belt, 17-22% of the
game's items drawn on the 8 tiles nearest the drill, 85-88% over the belt; with 650 ms main-thread hitches every 2.5 s
0-10% of the moving items, 71-73% over the belt). An actor still without a target at an end is looked at again every
300 ticks, so one whose belt comes without an event (and a scan to find that belt) is found too.
`/f3d-bs built_now` (on; off: as before, K16, K22): a belt built, turned, replaced or removed is worked out on the next
tick, not at the next round's scan of the whole square. One built inside the square is loaded there and then (`lm`, `sl`,
read on that tick, in the next update), the loaded belts round it read again with it (its feeders and what it feeds, an
underground's other end, those within 7.5 tiles), a removed one's lanes leave (`dl`) in the next update, and a loaded
belt under a new one whose entity is gone is dropped (a fast-replace raises nothing for the old belt). Up to 2,400 belt
units a tick (`belt_sim.built_units`); the rest the next tick or the round's queue. Before, a new belt waited for the
round's start, any scan in progress and a scan of its own, each reading at most two chunks a tick whose lists had
expired (empty ones too): offline (the mod in Lua against the fake API, a belt built every 257 ticks), at a belt item
distance of 320 a new belt's `lm` came 9-200 ticks after it was built (half of them past 55), at 640 up to 550, and the
line it extended stood in Zenith meanwhile; on, 1-6 ticks at both, its read on the build's tick. Also on with it: a belt
loaded again after an event reads its lines' lengths again (a belt turned into a curve kept its straight lengths for the
catch-up and the packed checks). `/f3d-perf mined_tell` (on; off: as before, K22): what a player-less character mines
(a headless server; Factorio raises no event then) is told to what listens, as on_player_mined_entity does for a
player, so the belt simulation drops a mined belt's lanes the next tick and reads the belts round it; before, they
stayed until a check of that belt came round (seconds for a belt nothing watched) and its neighbours were never read
again for it.
`/f3d-perf zenith_join` and `/f3d-perf no_crash_site` (on; off: as before, L13): the player who joins with this
Zenith's Factorio takes over its character, and freeplay's crash site stays away from a world the bridge played before
anyone joined it (see "A world made in Zenith, joined from Factorio" above).
`/f3d-bs lane_next` (on; off: as before, E31): each lane's `lm` next says whether that lane leads out of what is sent,
from the belt its own items go on into (a splitter's output lanes each by their half's belt, found by where they end;
an underground entrance's hidden lines by its exit), and is sent again, with the lane's items read on that tick, when
that changes: when the belt it feeds loads (no longer negative) and when that belt leaves the square (negative, in the
update whose `dl` says so). A lane read twice in one tick sends its meta with the second read too, and reloads a round
didn't get to wait for the next round. Each drift check, lane leading out and watched belt checked also looks at its
lanes' next against what the client was told (counted in `/f3d-bs counts` as `next_fix`; `next_sent` counts the
changes sent where they happened). Before (the second PC, at the end of the owner's bus west of -62,-26): a belt
loading read its feeders' lanes again without their meta, so their -1 stayed though their next was sent (first loads
chain at most 4 rings out, so a line going outwards had every fourth ring loaded before its next, and the square's edge
did the same at every step walked); a belt leaving had its feeders' -1 sent only with the next round's reload, the
lanes saying 0 meanwhile with nothing after them (the client stopped their front items at the end: jumps); a reload
after a catch-up's read of the same lane in the tick lost its `lm` (a curve straightened by a belt built behind it kept
its curve in Zenith); a splitter with one half's belt not loaded had all four output lanes -1. Offline only (the mod in
Lua against the fake API, test_bridge.py's E31 section): not yet run against real Factorio.

`/f3d-bs ins_driven` (on by default; off: as before, the owner's idea): a belt watched for its inserters
alone (an inserter's pickup or drop belt, the belt behind a pickup belt: not a drill's drop belt, a splitter, a loader
or a loader's neighbour, nor a belt with a circuit connection, which keep their watch) gets no look every update. When
an inserter's own check (its hand's count; the bridge's reads, not inserters.lua's `ie`, so the same on
every peer) finds the hand fuller, its pickup belt and the belt behind are read, and when it finds it emptier, its drop
belt is read. "Read" here means: each lane in full, except a lane holding items that stands as its last read left it, plus
the belts they feed as far as an item can have gone since the hand's check before. Then the belt is watched as before
for `ins_window` updates (default `4`, old: `20`; `0`: not) or until it settles, so the reads while the hole closes up and the settled read
still come; Zenith's packed-lane lattice takes a lane's motion and phase from those reads. Such belts get drift checks
(`pc`) as unwatched ones do. An inserter at one is checked every update while active or every 2 rounds when belt-waiting, or sleeps behind `machine_sleep` when blocked on a machine/chest. `/f3d-bs ins_ho` (on; only
under `ins_driven`): a put by an inserter within the detail radius of the focus, for a client whose hello says `ie` and
`ho`, isn't read at all: the client got the item itself (`ie` PLACED). Needs `inputs_first`; off under `checkpoints`.

`/f3d-bs machine_sleep` (on; off: every blocked inserter polled up to every update): when an inserter is blocked on an assembling machine, furnace, or container (`waiting_for_space_in_destination` on pickup, `waiting_for_source_items` on drop), `actor_check` checks the shared target machine `(status, products_finished)` or container `get_item_count()` at most once per round (shared across all 2-6 inserters on that machine) with a `MACHINE_SAFETY_TICKS` (60) safety net; inserters blocked on a full drop belt or empty pickup belt back off by `BELT_WAIT_SKIP` (2 rounds = 12 ticks, shorter than the 24-tick fastest vanilla cycle). `/f3d-bs splitter_sleep` (on; off: as before): quiet dead-end splitter outputs (`per[o] == 0`) count as quiescent for `splitter_side_active`, and inputs whose side outputs stayed unchanged skip redundant `front_moved` ID checks for `SPLIT_PC_TICKS`. `/f3d-bs drift_ins_quiet` (on; off: `ins_driven` belts skipped from `quiet_pc` growth): lets quiet untouched `ins_driven` belts grow `quiet_pc` backoff and obey `quiet_due` until woken by an inserter or upstream belt. `/f3d-bs splitter_tier` (on; off: all splitters treated identically across the square): keeps splitters within `splitter_near` tiles (default `56`, Chebyshev distance from focus) at full cadence with `hold_inputs` and `crossings hints`, while splitters farther out skip `hold_inputs`/`crossings hints` and check only every `splitter_far_skip` rounds (default `3`, woken immediately on events).
`/f3d-bs step_dc` (on; off: every lane read asks the game, as before the connected-polling merge): a splitter's step keeps each lane's `get_detailed_contents()` for that step and tick (`front_moved` and the crossing hints read it once; `/f3d-bs counts` `dc_cache_hits`). **Removed** in the connected-polling merge (`feat/connected-polling`): `/f3d-bs actor_sleep_ext` and `/f3d-bs splitter_upstream_sleep`; the bridge now always does what their "off" did (`machine_sleep` only, splitters not put to sleep for their upstream).
`/f3d-bs spool_clients` (on; multiplayer; off: one spool for every client, as before): the `bs` update parts waiting under `send_cap` are each client's own, so a client's waiting parts no longer go to whichever client is served next (each client got broken updates). [docs/multiplayer/mp-gc-transport.md](multiplayer/mp-gc-transport.md), step 2.
Full-view belt simulation, bridge side (`belt-fullsim` W2; nothing changes unless the client's `bfar` `fs` sets a simulated radius, `storage.f3d.fs_r`, client switch `--belt-fullsim`): every belt within `fs` tiles (at least the Belt item distance, at most 640) is loaded and simulated, and the watched belts, inserters and drills are checked by distance from the focus: band 0 (within `fs_near`, default `64`, raised to the client's view + 8 up to 96) every update as before, each further band of `fs_band` tiles (`48`) every `fs_growth`^k updates (`2`: 2, 4, 8 ... updates), a cursor per band carrying on where the last update stopped; drift checks, the square's outer ring and its edge lanes the same; every period at most `fs_max` ticks (`3600`). From band `fs_tails_band` (`2`) far checks go without tails, packed-run reads, settle reads, crossing hints and input holds. Over the bound the bands 2+ are squeezed first (`fs_squeeze_max`, `8`: periods x2, x4, x8; also x2 a rate level 1-3), the square cut only then and never inside the Belt item distance. The bands replace `far_tier`, `drift_far` and `splitter_tier` for that client. `/f3d-bs fs_bands` (on; off: every belt within `fs` checked every update), `/f3d-bs bands` (the radius, lanes, squeeze, and per band its size, period, checks and reads a second, quotas missed).
Full-view loading (`belt-fullsim` W3, only with `fs` set): the draw window loads as before (walk loads included) and `ld`, the bound's loading state and the square's whole-once flag go by it alone; past it belts load in the background, `LOAD_MIN` units a tick while the tick's budget is busy and their share when idle, held while `fs_parts` (`4`) parts' worth of far loads wait to be sent (an estimate kept in storage, `bs.fsp`/`bs.fsn`: the spool itself is module-local); `/f3d-bs fs_cap` (`200000` items + lanes, `0` none) caps the whole square with the ring cap's steady edge, never inside the draw window (far-static icons cover the rest); `/f3d-bs fs_subs` (on; off: every chunk of the square searched) searches past the draw window only the chunks the client subscribes, and those taken so while they stay in the square; far housekeeping slower (a new scan after a quarter of the radius moved, the rescan every 4x as many updates, far chunks' belt lists searched 8x less often); `/f3d-bs fs_reload_far` (`64`): event reloads nearest first, those from `fs_tails_band` at most that many an update; `bre` lanes past the draw window at most a quarter of `bre_cap` an update. Any client's loaded belts and lanes are freed when it leaves (`bye`), so the save no longer carries them.
Lane groups (lane-group verification T1, belt_sim_group.lua): `/f3d-bs grp` (off by default; on: for a client whose hello says `lg`, binary ones at wire version 6+) works out lane groups, chains of loaded belt and underground lanes with one feeder and one next each, cut at splitters, loaders, speed changes, side-loads, a second feeder, lanes leading out, actor and circuit belts, and softly every 256 lanes, a loop at its lowest key, and sends their membership (`bs` `lg`, docs/PROTOCOL.md) with the lanes' `lm`; kept per client in `storage.f3d.bs.grp`, formed again on the tick round anything loaded, read with its meta or dropped; off drops it at the next tick. `/f3d-bs groups`: groups, lanes grouped and lanes loaded. Nothing in the client's simulation uses them yet (T2); the client logs them with `--belt-verify-groups-log`.

The drills' schedule (belt-predict P1 + P2, belt_sim_sched.lua): `/f3d-bs sched` (off by default, live; off = every drill polled each update as before) keeps, per client in `storage.f3d.bs.src` / `.srq`, a schedule for each mining drill and its productivity bar: the rate measured from two reads of its progress (modules, beacons, quality, research and low power are in it), then one check a put, on the first read that can show the item (one progress read and the drop lane's items), its drop belt read then as before (the put's `sl` and tails); states running, blocked (the lane's count each update until it changes), off (no power, no ore, disabled, no fuel, no productivity: backed off 15 -> 180 ticks), re-armed when its chunk's actors are read again (a build near it) and when research finishes. With it on, drills aren't polled by the actors' checks and a drop belt only drills put on isn't watched every update (but while woken, in a put's `ins_window`, or at the square's edge); it keeps its drift checks. `sched_cap` (256): checks a tick, the rest carried to the next. `/f3d-bs sched_send` (off): also sends the schedule to a client whose hello says `ss` (binary: wire version 7+): `bs` `ss`, `sv` (checks: the 1st, 2nd, 4th ... `sched_verify_max` (16) hits, every miss three times) and `sb` (the beat, each source every `grp_beat` (300) ticks), docs/PROTOCOL.md. `/f3d-bs sched` alone prints sources by state, hits, misses, checks, ticks with checks, the most in one tick, carried, units and the jitter (`/f3d-bs counts` has `sched_*` too). Nothing in the client's simulation uses the schedule yet (P3); the client logs it with `--belt-verify-sched-log`.

Machine chains on the schedule (belt-predict P5, bridge half, belt_sim_sched.lua): `/f3d-bs sched_mach` (off by default, live, needs `sched`; off = every inserter polled each update as before) makes each inserter between an assembling machine or furnace and a belt a source of its own (kind 4: it puts the machine's products on the belt; kind 5: it takes from the belt into the machine). The machine's crafting progress is measured (two reads), the chain's first put or take is sought (the hand read every tick, at most 400 ticks), then each next one is told from the machine's progress and the hand's leg (inserters.lua `leg_ticks`, from the prototype's rotation and extension speeds: 12 ticks a fast inserter, 35 a basic one) and checked on that tick: a put by its drop lane's new item, a take by the hand and the pickup lane's ids on the tick before and on the tick. A spot taken holds the put (the lane's count every tick, at most 60, then back to polling); a miss (early, late, slow, low_power, starved, blocked, off, lost) plans again from the game, and the source goes back to today's polling when its machine stops (no power, no ingredients, output full) or after 4 misses in a row, looked at again after 600 ticks (doubling to 3600). While a chain runs on the schedule its hand isn't polled by the actors' checks (its belt reads come from the checks: the put's or take's `sl`, as before). With `sched_send` the chains go out as `ss` / `sv` / `sb` like the drills' (docs/PROTOCOL.md `bs`). `/f3d-bs sched` prints a second line for the chains: puts, takes, scheduled, polled, hits, held, misses by cause, re-plans, checks, seek reads, hold checks, polls skipped, back-offs and the jitter (`/f3d-bs counts` has `sm_*`). Measured cases and the live run: docs/BELT-DETERMINISM.md "Machine chains".
Lane groups' summaries (belt-predict P6, belt_sim_group_sum.lua): `/f3d-bs grp_sum` (off by default, live; needs `grp`; only for a client whose hello says `lg` and `gs`, binary ones at wire version 8+) sends `bs` `gs` (docs/PROTOCOL.md): a light summary (the group's front and back lanes: count, front item, its place, a hash of the ids and stacks) when the two-call check of either changed, every group looked at once an update, and a full one (every lane) per group every `grp_beat` ticks (300, shared with the schedule's beat; times the far band's `fs_mult` and 2^rate level), a share of the groups an update so never all on one tick, round-robin; `grp_sum_units` (2000): the units an update for both (the beat at most half), the rest of the ring the next update. `grp_sum_sched` (off): also a light summary at a drill's put found on time (`sched`), of the group the put's lane leads into (a drill's belt is an actor belt, in no group). Kept per client in `storage.f3d.bs.grp` (`ring`, `gsig`, `glast`, cursors). `/f3d-bs groups` adds the counts (`gs_light`, `gs_full`, `gs_sched`, `gs_checks`, `gs_units`; also in `/f3d-bs counts`), `/f3d-bs bytes` the `gs` block's bytes and `gs/s` by cause (boundary, beat, schedule), `/f3d-profile` `bs.gsum`. The client checks its simulation against them with `--belt-verify-summary` (belt-predict P7). Off: nothing kept or sent, as before.

Summaries of what is drawn and whole group reads (belt-predict P7, belt_sim_group_sum.lua, belt_sim_group_read.lua): the `gs` hash is of the items' kinds and stacks, front to back (no ids: the client moves a packed lane without learning which items left), the front item's place is measured along the group (from its front lane's exit), and the fourth number is the ids' hash for logs only. `/f3d-bs grp_sum_min N` (60 by default, measured: on the belt truth track a stand-in client got 513 summaries / 17.2 KB/s a second at 0 (P6), 357 / 12.1 at 30, 245 / 8.4 at 60, 155 / 5.4 at 120, the beat's ~50 a second in each; 0 = every change, as P6): a group whose boundary check changed is summed lightly at most every N ticks (a change within that waits in the check, so the first look after it sends the state then; a standing group only on change); the beat is unchanged. `/f3d-bs grp_read` (off by default; needs `grp` and `grp_sum`; only for a client whose hello says `gr`, binary at wire version 8): a `gre` {l: [gid, ...]} (32 at most a message, 128 waiting, once each, in `storage.f3d.bs.grp.grq`) is answered at the next summaries' step: every lane of the group (and its soft-cut chain) read on that one tick and sent as `bs` `gr`, oldest first, under `grp_sum_units` (the first group of an update always, never more than one past the units; the beat and boundaries get what is left); a group dissolved meanwhile is dropped. `/f3d-bs groups` adds `gr_asked`, `gr_served`, `gr_lanes`, `gr_units`, `gr_dead`, `gr_full`, `gr_waiting`. Off: `gre` ignored, nothing sent. `/f3d-bs grp_nopc` and `grp_norun` (both off by default; only for a client whose hello says `vl`, `--belt-verify-lane`, with `grp_sum` on for it): no drift check (`pc`), resp. no packed-run reread, of a belt whose loaded lanes all lie inside groups (neither a group's front nor its back lane) not asked for (`gre`) in the last 600 ticks; groups' ends, actor belts (in no group) and unsettled groups keep their reads; counted as `pc_grp_skipped` / `run_grp_skipped` (`/f3d-bs counts`).
Loaders on the schedule (belt-predict P4, bridge half, belt_sim_sched.lua): `/f3d-bs sched_loader` (off by default, live, needs `sched`; off = loaders and the belts next to them watched every update as before) makes each loader a source of its own (kind 2: it fills its belt from its chest; kind 3: it drains its belt into the chest), when nothing but the loader has its belts watched (no inserter, drill or circuit at the loader or the one belt next to it, that belt fed by or feeding the loader alone). A fill is sought first (its lanes read two ticks running: the lane's speed from an item that moved, the put phase from the newest item), then checked every N = 57 / v + the next belt's lane length / its speed (the faster of the two) - 1 ticks (11 blue, 18 red, 38 yellow onto their own belts, 14 yellow onto turbo: every put since the last check is still on the loader's or the next belt's lanes): the new item ids there must be the puts predicted since, the newest at its predicted place, the item the one sent. A drain is checked every lane length / v + 2 ticks: every item on its lanes at the last check must be gone. At a check the loader's and the next belt's lanes are read in full for the client (`sl`, read cause `loader` in `/f3d-bs bytes`); between checks the watch leaves them (`sched_loader_watch_skipped` in `/f3d-bs counts`), but at the square's edge. A miss counts its cause (late, early, item, empty, blocked, full, filter, lost) and seeks again; a cause that stops the loader (empty chest, backed-up belt, full chest, a filter that stops the item) or 3 misses in a row hand it back to the watch (state 1 blocked, 2 starved), looked at again after 600 ticks (doubling to 3600, back to 600 after a hit). With `sched_send` the loaders go out as `ss` / `sv` / `sb` like the drills' (docs/PROTOCOL.md `bs`). `/f3d-bs sched` prints a third line for them: fills, drains, scheduled, polled, hits, misses by cause, checks, seek reads, takes seen, watch skips and back-offs by cause (`/f3d-bs counts` has `sld_*`). Measured cases and the live run: docs/BELT-DETERMINISM.md "Loaders".
The schedule under load and on idle bases (found by `tools/bench/sched_load.py`, docs/bench/laptop-sched-load.md; belt_sim_sched.lua): `/f3d-bs sched_shed` (on by default, live; off = as before) makes a client's schedule stand down while the governor's pressure (`storage.f3d_gov.p`, 0-16, several clients only) is at `/f3d-bs sched_shed_p` (12) or more: no source is checked or measured again, every one is said off (`ss` state 3) and left to the polls and the belts' watch as with the schedule off; once the pressure has stayed at half that or less for 600 ticks the sources come back 8 a tick. `/f3d-bs sched_seek_lean` (on by default, live; off = as before) keeps machine chains that cannot run from costing reads: one whose machine made no progress while it was measured and whose hand does not move goes straight back to polling (looked at again after its back-off, 600 ticks doubling to 3,600), a seek sleeps to the end of the craft while the hand can only wait for it, and a chain whose belt the client has not loaded goes back to polling instead of being sought. `/f3d-bs counts`: `sched_sheds`, `sched_shed_ends`, `sched_shed_ticks`, `sm_idle`, `sm_seek_sleeps`, `sm_unloaded`. `/f3d-bs bytes` now counts the `ss` / `sv` / `sb` blocks on binary frames too.

Inserters by the hand (belt_sim_hand.lua; docs/BELT-DETERMINISM.md section 12): `/f3d-bs hand_puts` (off by default, live; off = today's reads) for a client whose hello says `hp`: an inserter at a belt, outside the `ie` square, is told by its hand. The check that sees the hand holding more sends one `hsw` record (docs/PROTOCOL.md): the swing (item, count, quality, the tick its first item is on the drop belt, worked out from where the hand is) and, off a belt, the take. The reads of its pickup belt at the take and of its drop belt at the put are left out; a follow-up record goes only when the forecast fails (the hand still holding at its landing tick: blocked; a landing outside its forecast: landed, read as before; the inserter gone), and a hand still on its way at its landing tick (a stack hand that waited for more items, low power) is forecast again, three times at most. `/f3d-bs hand_verify <ticks>` (`600`): a read is still made for each hand's first put (its spot on the belt is learned from it) and then at most every that many ticks an inserter, stretched by (1 + the governor's pressure), only while the update has room for accuracy reads; `0` reads every put. `/f3d-bs hand_p <0-16>` (`6`): at that pressure or more no hand read is made at all (`sched_shed` does not change this). `/f3d-bs hand_takes off`: takes are read as before (only puts go by the hand). Counters in `/f3d-bs counts`: `hand_swings`, `hand_takes`, `hand_on_time`, `hand_blocked`, `hand_late`, `hand_early`, `hand_missed`, `hand_reforecast`, `hand_skip_put`, `hand_skip_take` (reads left out), `hand_put_reads`, `hand_take_reads`, `hand_skip_pressure`, `hand_skip_budget`, `hand_v_right` / `hand_v_near` / `hand_v_wrong` / `hand_v_unseen` (a verified put against the learned spot: within 16/256, within 64/256, else, not found), `hand_records`, `hand_bytes`. A plain client, drills, and inserters the client is told put by put (`ins_ho`) are unchanged. Measuring: `tools/belt_live/hand.py` (the scene, a save's copy, the bridge's records against the game), `tools/bench/hand_load.py` (off against on under 1, 4, 8 simulated players).
Splitters without reads (belt_sim_splitq.lua; docs/BELT-DETERMINISM.md section 13): `/f3d-bs split_quiet` (off by default, live; off = today's reads) for a client whose hello says `sq`: a splitter side that has had `split_teach` (`2`) crossing hints since it was loaded or set and has no output priority and no input lane standing full (`sq_backed`: the client does not yet hold backed-up lanes at a splitter as the game does) is settled: its four lanes get no step check, no drift check, no `sx` hints and no packed rows. `/f3d-bs split_quiet_packed` (on; off: a side packed with one kind keeps its packed rows and is never settled): such a side is hinted until taught too. It is verified after `split_verify` ticks (`300`), then twice as long each time up to `split_verify_max` (`3600`): a window of up to 48 ticks or two crossings in which its lanes are read every tick, each crossing sent as a hint of its own tick and held against the rule (two running go to different outputs unless the other had no room; a filter's side is told, not judged). A miss, the client's `bre` for one of its lanes, or the splitter set again puts the side back on hints (a miss or a `bre` holds it `split_hold` ticks, `1800`). `/f3d-bs split_p <0-16>` (`6`): at that governor pressure or more no window is opened, the side stays unread. Counters in `/f3d-bs counts`: `sq_settled`, `sq_unsettled` (`sq_un_set` / `sq_un_miss` / `sq_un_bre`), `sq_outprio`, `sq_packed_hinted`, `sq_windows`, `sq_v_ok` / `sq_v_idle` (no crossing in the window) / `sq_v_miss`, `sq_crossings`, `sq_hints`, `sq_reads` (a window's per-tick lane reads), `sq_lanes_skipped`, `sq_pc_skipped`, `sq_quiet_steps`, `sq_skip_pressure`, `sq_miss_bre`; the profile part `bs.splitq`. A plain client: unchanged. Measuring: `tools/belt_live/split_quiet.py` (how long a taught side stays right with no reads, from the recordings), `tools/bench/split_load.py` (off against on under 1, 4, 8 simulated players).

Certainty-scored verification reads (belt_sim_cert.lua): `/f3d-bs cert_reads` (off by default, live; off = plain reads unchanged) for a client whose hello says `cr`: tracks every loaded group (`sid > 0`) and ungrouped belt unit (`sid < 0`) deterministically with a 0..1000 certainty score (`CERT_INIT = 150`), gating out blind `pc` queues, `line_rereads`, `tails`, `settle_around`, and `beat_of` polls in favour of spare-budget lowest-certainty-first exact checks (`gs` full summary, `gr` after drift, or forced-id `pu` `drift_check`) plus a hard staleness ceiling. Coverage (`cov = 1` up to `1000`, `cov = 0` capped `<= 650` or `<= 400` on `leads_in`) requires covered drills (`sched.has`), covered inserters (`hand_puts`, `mach_has`, or `c.ho`), covered loaders (`sched.loader_skip`), and settled splitter sides (`splitq.quiet_side`), with no circuit control or unloaded `leads_in`. Options: `/f3d-bs cert_ceil` (`900`, max ticks before overdue trickle `<= 4/tick` while `gov.p < 14`), `cert_p` (`6`, governor pressure ceiling for spare-budget checks), `cert_confirm` (`20`, ticks before uncontested check confirms +400), `cert_high` (`850`, threshold separating uncertain from certain), `cert_units` (`60`, spare-budget units per tick), `cert_reserve` (`40`, budget headroom kept before spare checks). `/f3d-bs cert` prints status and `wb.cr` sends `[uncertain_groups, uncertain_lanes, checks, ok, drift, stale_max, lat_max, min_score]` only to clients with `cr = 1`. Counters: `cert_checks`, `cert_ok`, `cert_drift`, `cert_ceil`, `cert_gov_skip`, `cert_pc_skip`, `cert_run_skip`, `cert_settle_skip`, `cert_tail_skip`. A plain client without `cr`: unchanged.
The schedule and a client that doesn't predict (belt_sim_sched.lua): `/f3d-bs sched_plain_reads` (on by default, live; off = as before: every client's drills, chains and loaders taken off the polls and the watch) lets the schedule retire a kind's polls, belt watch, drift-check changes and put reads only for a client whose hello says it predicts that kind (`sp` drills and their productivity bars, `spm` machine chains, `spl` loaders; docs/PROTOCOL.md `hello`). For any other client it only looks on: sources are kept only for a client sent the schedule (hello `ss`, `sched_send` on), learn their rates and count hits from the schedule's own reads (a drill's progress and drop lane at each put, a chain's machine and hand, a loader's lanes every few ticks: `sched_checks` in `/f3d-bs counts`), and send nothing but `ss` / `sv` / `sb`; for a client neither predicting nor sent the schedule nothing is armed and the schedule costs nothing. Either way that client's `sl` reads, drift checks and blocks are exactly as with the schedule off (bridge slice 38). Also fixed with it on: a machine chain's first put or take, found while the chain is sought after measuring, is read for the client when the polls hadn't seen it (before, never read; `sm_seek_read` in `/f3d-bs counts`). Measuring: `/f3d-bs put_log` (off by default, live) logs, for every item the client's drills, machine-chain inserters and filling loaders put on a loaded belt, the tick it was first on the belt and the tick it was first in an `sl` read for the client (module-local, never in storage or sent); `/f3d-bs putlog` prints the latencies by kind (1 drill, 4 chain, 2 loader: puts, read, never read, mean, p50, p90, p99, max, histogram) and forgets them (tools/belt_sched_live.py `--putlog`).


Drills' puts without their drop lane's read (belt-predict P8, belt_sim_sched.lua): `/f3d-bs sched_noread` (off by default, live, needs `sched` and `sched_send`; off = every put read as before) is in force only for a client whose hello says `sp` 1 (it predicts the drills' puts itself: the client's `--belt-verify-predict`, also live from the debug menu's "Predicted drill puts"). A drill's put on schedule (a hit, or a put held by its spot taken at most 8 ticks) onto a belt only drills put on is then told by the check's `sv` alone, sent for every such put (the game's item's uid and position; 12 numbers), with no `sl` of the drop lane, no tails and no watch window after it. Back to reads, for 600 ticks after the last cause, for a drop belt with a source missing twice running, held over 8 ticks, blocked or off; always for a belt something else also puts on (an inserter, a loader, a circuit-connected belt); a source reads its first 2 hits after (re)arming. A client that stops predicting (the switch off live, a hello or rejoin without `sp`) and the switch going off have every drop belt read again at once (32 a tick). Which puts go unread is decided a put ahead and told in that put's `sv` (`hit` + 4); only an announced put goes unread (unless a fallback came on its belt since), and the client predicts only announced puts (`--belt-verify-predict-gate`, on: off predicts every put as the first P8 version). Client fix-round switches, all on by default: `--belt-verify-predict-sv-place` (a check naming the game's item puts it at the game's place; one saying nothing was put removes the prediction at once; off = P3's in-place id and two-confirmation removal). Drift checks, group reads and `bre` still read the lanes; the client adopts its items by id then. The client keeps an `sv` that comes before it reached the put and gives it to the put as it is planned, and asks once (`bre`) for the lane of a put nothing named for 120 ticks (never removing it on silence). `/f3d-bs sched` adds: puts unread / read, why read (shared, quiet, steady) and the fallbacks by cause, sweeps. Not in the debug menu: its Belt verification section has no bridge command box on this branch (P6's "Bridge summaries"), so `/f3d-bs sched_noread on|off` over RCON or the console. Measure: `python tools/belt_sched_live.py --station D --order send,noread`.
Machine chains' reads left out too (belt-predict P5, client half, belt_sim_sched.lua): the same `/f3d-bs sched_noread` is in force for the chains (`sched_mach` on) only for a client whose hello says `spm` 1 as well as `sp` (it predicts the chains' puts and takes itself: `--belt-verify-mach` with `--belt-verify-predict`, also live from the debug menu's "Predicted machine chains"). A chain's put or take on schedule (a hit, or a put held at most 8 ticks) whose item the check names is then told by its `sv` alone, sent for every such event (a put's new item, a take's taken item, with its position), with no read of its belt (`H.acted` left out: no `sl`, no `ins_window`). Read as before: an event not on time, a take whose item can't be told apart, a chain's first 2 hits after (re)arming, a belt not watched for inserters alone (`rec[16]`, `ins_driven`), a belt any actor uses that isn't a chain running on the schedule (a drill, an inserter between two belts or a chest, a chain measuring, seeking or polled; actors per belt counted from the actors' list every 600 ticks or when it grows), and for 600 ticks after a chain on the belt misses twice running, is held over 8 ticks or goes back to polling. A client that drops `spm` (live or by a rejoin without it) has every source's belt read again at once (the drills' sweep). The bridge also counts whether the client's take rule (the 4th item from the front on a packed lane, else the front one) names the item the game took: `sm_rule_same` / `sm_rule_other`. `/f3d-bs sched`'s chains line adds: unread puts / takes, read puts / takes, why read (watched, quiet, steady, shared), back to reads (miss, held, polled), take rule same / other. Measure: `python tools/belt_sched_live.py --station M --order machsend,machnoread`.
Loaders' reads left out too (belt-predict P4, client half, belt_sim_sched.lua): the same `/f3d-bs sched_noread` is in force for the scheduled loaders (`sched_loader` on) only for a client whose hello says `spl` 1 as well as `sp` (it runs the loaders itself: `--belt-verify-loader` with `--belt-verify-predict`, also live from the debug menu's "Predicted loaders"). A loader's check that hits is then told by its `sv` alone (`hit` 1 + 8, sent for every such check: a fill's puts a lane since the check before in `lane count`, lane 1's newest item in `new uid`, lane 2's in `front pos`, the newest's place in `its pos`; a drain's items taken and the newest of them), with no `sl` of the loader's lanes or the belt next to it; the check itself runs as before. Read as before: a miss (and the source's next 2 hits), a loader's first 2 hits after (re)arming, a loader whose belt in front runs at another speed, a loader or belt next to it that an actor (inserter, drill) uses (from the chains' actors-per-belt count), and a client not saying `spl` (live: the next check reads; a rejoin: the join's lanes come whole). `/f3d-bs sched`'s loaders line adds: in force, unread checks, read because steady / speed / shared. Measure: `python tools/belt_sched_live.py --station U --order loadersend,loadernoread`.
Shared world schedule (G6, belt_sim_sched.lua): `/f3d-bs sched_world` (off by default, live; off = one schedule per client in `storage.f3d.bs.src` as before; live in debug menu, Simulation, Belt verification, "Shared world schedule") keeps one shared schedule per surface in `storage.f3d_sched[surface_index]` (`src`, `srq`, `srcl`, `srcb`, `srqc`, `srq_t`, `src_rn`, `actors_bi`/`mach_bi` cursors, `e.clients` subscriber set) and runs `tick_world` once per surface per tick: Factorio's `mining_progress` / `crafting_progress` / `drop_lines` are read once per due source instead of once per viewing client, and `read_put` / `acted` / `ldr_tell` / `ss` / `sv` / `sb` fan out to each subscribed client honoring its own capabilities (`ss`, `sp`, `spm`, `spl`, `sched_plain_reads`). Client joins, `bye` / timeouts, surface changes, and runtime option toggles prune `e.clients` cleanly. Deterministic across peers (bridge slice 46).
Full-view with several players (`belt-fullsim` W6): `fs_cap` is one total for every connected full-view client, each holding what the others don't (their items + lanes at their last scan), never less than an even share, in steps of a 32nd of the cap; one alone holds it all, a client without full-view takes none.
`/f3d-bs counts` shows `ins_takes`, `ins_puts`, `ins_told`, `ins_reads`, `ins_window`. Measured offline only, on four
line-end scenes (tools/belt_line_end.py, in which every belt is an inserter's; tests/belt_bs_replay.gd `--ie-wire=0`
and tools/belt_jumps.py): the bridge's belt work 30-39 -> 14-24 units a tick (39-54% less), lane reads 53-71 -> 14-28 a
second; the client's simulation by id 99.86-100% (99.99-100% off), the game's items drawn as often (98.8-99.6%), phantoms
0.06-0.14% -> 0.15-0.21%. Without the window (`ins_window 0`) the work fell 62-73% but the lattice drew pickup belts
from the read just after a take (the hole still open): 0.5-0.7 points fewer items seen. On the owner's base the share
of the belt watch on inserters' belts is unknown: measure there before turning it on (`tools/belt_truth.py`,
`tools/live_check.py`'s belt sections, `/f3d-profile`'s `bs.watch` and `bs.actor` at -62,-26).
`/f3d-bs quiet_pc` (on; off: as before, every unwatched lane drift-checked each turn, about every 32 updates near, 64
and 128 further out): an unwatched belt whose drift checks keep agreeing, nothing touching it, has each next check twice
as far off, up to `/f3d-bs quiet_pc_max` ticks (3600, a minute, near and far: the owner's safety limit; 0: every turn).
Any touch puts it back to every turn: a full read of one of its lanes (a `bre`, a packed run's read, a tail, a settle
read, a reload after building, mining or rotating near it), a watched belt behind it that changed or was put on (as
far as its tails reach, read or not), a wired belt behind it switched on or off, a splitter behind it set again (pasted,
its window closed, Zenith's own screen). Kept in each belt's record in storage, by game.tick: the same on every peer.
Offline (two 10-minute quiet 70-belt turbo lines, flowing and stop-and-go, no rereads answered): drift checks' numbers
125,360 -> 8,100 (94% fewer), the bridge's belt work 1.05 M -> 0.70 M and 0.60 M units (33% and 43% less), the client
exactly the game's (100.00% in place, 0 items off) both ways. `/f3d-bs reads` says why lanes were read in full since
loading, by cause, watched belts' and the rest's (`load`, `reload`, `next`, `exits`, `catch`, `run`, `tail`, `settle`,
`settled`, `watched`, `asked`, `ins`, `edge`), with the drift checks made (`pc`), passed over (`pc_quiet`) and the
belts woken; the same counts are in `/f3d-bs counts` as `rw_<cause>` and `ru_<cause>`.
`/f3d-bs bytes on|off` (off by default; predictive belt verification P0c): where the belt traffic goes, per client (its port), from `on` (counted again from nothing) to `off`; `/f3d-bs bytes` prints it: parts a second, KB/s of each `bs` block written (`sl`, `lm`, `pc`, `pu`, `sx`, `sh`, `ew`, `lg`, `dl`, `of`, `qu`, `head`; the payload, not the datagram framing) and full lane reads a second by cause (`rw_`/`ru_` causes as `/f3d-bs reads`, `split` a splitter step's reads, `pc_ids` a packed drift check's ids, `bfar` a far lane's contents), then one line of all clients' counters a second (`pc` drift checks, `far_checks`, `bre_lanes`, `built_loaded`, `actors`, `mach_checks`, `sx_hinted` ...). Module-local counting (belt_sim_write.lua), nothing sent or stored changes; off costs one test a part or read.
`/f3d-bs two_call_full <N>` (default `16`; `4` before, `1` or `off` checks all four properties every time):
how many `two_call` checks pass before a watched lane gets a full 4-call check of its count and back item too.
`/f3d-bs settled_flow_only` (on; `off` restores re-reading every settled lane): skips the redundant `settled`
re-read when a lane's resting state was already sent by `sl` (`rec[14]`), still sending the settle read (and its
surrounding lanes) when `skip_flow` or `edge_walls` moved the lane without sending `sl`.
`/f3d-bs` main-bus scan/slice controls (all default on; `off` restores legacy behaviour): `scan_step_wide` (`true`;
`off` restores `r/32` scan step), `scan_step_min` (`12`), `drop_margin` (`16`), `take_slice` (`true`),
`load_budget` (`true`), and `edge_budget` (`true`).
`dec_distance` (on): Zenith's hello says how far it draws decoratives (`dd`, Settings > Graphics > Decorative distance,
320 under a screenshot's full detail), and a chunk's decoratives are sent only while the chunk is within that and 64
tiles of the square's middle; the rest are held and sent once the middle brings them inside or the distance grows. At
view distance 50 that leaves out most chunks' decoratives (a fifth to a third of a snapshot's work and bytes). A bridge
before it, or the switch off, sends every chunk's. `chart_same` (on): every minimap or map chart carries a stamp of what
its picture was made from (the chunk's change and entity counts, the resolution); Zenith names the stamps of the
pictures it holds when it asks again (every 5 s for the minimap), and an unchanged chunk is answered `same` with only
its live parts (pollution, signals, robots), not its picture; the bridge keeps a picture until something changed in
the chunk, not 30 s. Old clients get pictures as before.

Three switches for the ninth play-test list's delays, each on (off: as before). `status_near`: Factorio's warnings
over a turret out of ammo, a machine out of fuel and a drill with nothing left to mine (its resources-depleted icon)
round the focus come from the once-a-second power read, as the unplugged icon has since J5, not only from the alerts'
pass (every 10-40 s, several seconds long on a big base); a turret or burner built or removed is read again the next
tick, and after the character moves items (a machine screen's slots, Ctrl+click, Z) the buildings in its reach are
read again 2 and 20 ticks later. `mined_now`: whatever the character finishes mining is said at once (`mnd`: gone or
not, the items it got), outside the reliable outbox where the `del` waits behind chunk snapshots, and the inventory is
sent then too; Zenith takes the entity away and flies the items to the character on it. `put_lanes`: a belt the
character puts items on or takes them off (Z, Ctrl+click) has its lanes read in the next belt update, as Zenith's own
`bre` asks, instead of waiting for the lane's drift check (every 32 updates, several seconds).

`/f3d-perf drop_put` (on; the owner: "holding Z on a belt to place items takes a while to show up"): an item Zenith's
Z puts on a belt is told at once as an inserter's put is (`ie` kind 6 with no inserter, unit 0: its lane, place and
unique id; for a client whose hello says `ho`), and the belt's drift checks come every turn again (`quiet_pc`'s
wake), on top of `put_lanes`' read, which can wait behind other asked lanes. Factorio's own Z onto a belt in the game
window (hybrid) wakes the belt and reads its lanes, if Factorio raises `on_player_dropped_item_into_entity` for a
belt (not checked). Off: the lanes' read alone, as before. Zenith's side, `--belt-drop-glide` (on; `--belt-drop-glide=off`: static drop card as before) glides hand-dropped items along the lane immediately rather than holding them static until `put`, and `--belt-drop-show-now` (on; off: as before): the dropped item shows at once, standing where it lands on the nearest lane drawn, until the drawn clock
(about half a second behind the game) reaches the bridge's put; the simulated item shows there from then. One the
bridge doesn't confirm (out of reach, the belt full there, an older bridge, `--inserter-handoff=off`) goes after
1.5 s. `--belt-drop-sim` (on; `--belt-drop-sim=off`: the card and glide above, as before): the dropped item goes into
Zenith's belt simulation at once where it lands, a simulated item under an id of its own (standing there from the
drawn tick till the simulation's, a few ticks, then going with its lane, stopped by the items ahead, drawn as every
other: no stand-in card, no glide), and leaves it on the tick of the bridge's put, the game's item coming on then
where the game has it. `/f3d-perf drop_read_now` (on; off: at the back as before): the drop's belt lanes go to the
front of the bridge's asked-lanes queue, read in its next belt update. `--zdrop-anim` (on; `--zdrop-anim=off`: the
instant simulated item above, as before): a Z drop plays the pick-up's flight backwards, the item's icon flying from the
character to where it lands; on a belt nothing is put in the simulation ahead and the flight lands as the drawn clock
reaches the bridge's put of the game's item, where the game put it, so it takes over with no step back. `--zdrop-wait` (`land`, the default; `--zdrop-wait=put`: the flight waits for the put as before, up to 2 s, and nothing shows if the put never comes): the flight lasts at most 0.5 s and a stand-in goes into the belt simulation at once, unseen till the flight ends and put on the game's tick at the drop; a put in time lands the flight on the game's item (the stand-in never seen), a late one lands it on the stand-in, the game's item taking its place on the put's tick, and a drop the game never put (refused, the belt full) leaves after 1 s.

`/f3d-perf belt_pickup` (on; issue #18): F takes the items on belts too, as Factorio's "Pick up items" does: every item
within the character's item pickup distance (plus half a tile, measured from the character's middle to each item), on
the ground or on a belt's visible lanes, the nearest first, up to 16 a tick (all in range in practice). An item on a belt
goes into the character as its stack (quality and freshness kept) and off its lane; the lane is read before and after,
so what the bridge says is what the game did, and anything the lane wouldn't give up comes back out of the character.
It says what it took at once (`pku`): Zenith hides an item taken off the ground, takes one off its simulated belt on the
game's tick through the same take as an inserter's pick (belt_items.gd `ie`, with no inserter; so with
`--inserter-handoff=off` it leaves only with the lane's next read), and flies each kind to the character with the item's
own pick sound. The lanes are read again in the next belt update (`put_lanes`) and the inventory is sent at once, at most
every 6 ticks while F keeps taking. Off: the ground only, two a tick, as before.
`/f3d-perf pickup_stop` (on; the owner: F "seems to pickup for almost a second after you let go"): Zenith sends
`pickup_stop` as F is let go (also over a window, and when a text box takes the keyboard) and the bridge ends the
pickup then; off, the stop is ignored and a pickup runs on 30 ticks after the last `pickup` (sent every 0.15 s while F
is held), as before and as for clients that never send it. Zenith's side: `--pickup-stop=off` sends no stop. And
`--pickup-hide-now=off`: a belt item F took left the drawn belt only when the drawn clock, about half a second behind
the game, reached the take (its icon already flying); on (the default) the items a `pku` names, by the game's ids, hide
in the belt layer's next job, and a packed lane the lattice draws gets the take's hole from the drawn tick (where the
item was then) instead of the take's own tick.
One for the tenth list, on (off: the chests alone). `alt_machines`: while the client has Alt-mode on, the machines
whose prototype has module slots (assemblers, furnaces, silos, drills, labs, beacons) and the labs in the focus square
are read in the chests' rounds (J6) for the modules and science packs Alt-mode draws over them (`am`, K1, K2): 3 work
units a machine under the work budget, after the chests, each round sending only those that changed. Nothing is read
while Alt-mode is off.
`alt_ammo_fuel` (K1's leftover), on: with `alt_machines`, the ammo turrets and locomotives in the focus square are read
in the same rounds for the ammo and fuel Alt-mode draws over them, one icon a filled slot, where Factorio's prototypes
put them (2.1's gun turret lists its ammo a quarter tile up, its locomotive its fuel three a row; a turret without an
entry, as Space Age's rocket and railgun turrets, gets Factorio's defaults). Off: machines and labs alone, as before.
Cargo wagons (owner: "i do want to see items in cargo wagons"): the same rounds read each wagon's four most-stacked kinds
(most first, no counts, as a chest's) and the client draws them in one row over it, following it as it moves; a
locomotive's fuel is off by default (the client's `--loco-fuel-icons=on` sends `lf` 1 with `altc` and draws it again).
The client's `--alt-ammo-fuel=off` draws none of the three whatever the bridge sends. Fluid wagons show nothing.
`/f3d-perf` megabase UPS controls (all default on; `off` restores old behaviour): `mover_move_scan`,
`st_working_slice`, `splitter_throttle`, `inserter_look_budget`, `fluids_budget`, and `alt_cadence`.
`/f3d-perf prio_cap` (on): the end-of-serve `transport.flush_priority` (`flush_end`) counts what `transport.flush`
already sent that tick, so one tick sends at most the priority budget (`max(f3d-bytes-per-tick, 32 KB)`); off: each
starts its own budget (up to about 64 KB in one tick, past what Windows keeps unread), as before.
Bridge UPS round, whole-base jobs (all default on; `off` restores the old behaviour): `/f3d-perf map_trains_slice`: the
map's trains (`mtr`) are read in a job under the work budget, a train at a time from the list the ask took (the packet
handler only starts the pass, an ask while it runs waits for it), and `mtr` goes when the pass ends; the alerts' train
scan (out of fuel, no path) reads 40 trains a tick. Off: every carriage in the packet handler, every train in one tick.
`/f3d-perf alerts_topk`: `al` picks each kind's 40 nearest in one pass instead of sorting the whole list, and keeps the
pick while the scan's list, the focus and the near square are the same (a shown entity gone makes it again; a count may
include an unshown entity removed since the scan, until the next one); the alerts' pass also stops inside a chunk at
its per-tick allowance and goes on there the next tick (a chunk dense with machines or pipes was read whole). Off: every
list sorted each time, each chunk read whole. `/f3d-perf
events_enqueue`: an event about a watched entity (built, marked or unmarked for deconstruction or upgrade, flipped,
rotated in the game, recoloured) tells the listeners and queues the entity (once, by unit number); its record and the
reads round it (wires, neighbouring belts and pipes, decoratives) go from on_tick, nearest the focus first, two work
units each (at least 8 a tick); one removed while queued has its record sent before its `del`. `/f3d-status` and `wb`
list the queue as `events`. Off: all of it in the event, as before.
`/f3d-perf gc_pace` (on): the bridge's Lua garbage collector stopped and its work done once a tick after the bridge's own
(`gc_pace.lua`, `gc` in `/f3d-profile`), in small steps up to a budget of work (twice what was allocated) and of memory
freed (twice that, 1 MB at least), a cycle starting once the heap is twice what is live, with a live sentinel so Lua 5.2's sweep never starts by freeing everything the cycle
threw away at once; a heap over 4 times the paced base (or 512 MB) restarts the collector until the next tick paces it again (checked each tick, after packets and commands; `rescues` in `/f3d-status`); off: Lua's own collector restarted, its steps landing in whichever module allocates, as before.
`/f3d-perf gc_lean` (on): eliminates per-loop inline closures, caches valid `LuaEntity`/`LuaInventory`/`LuaTransportLine` handles across ticks, guards inventory scans with `is_empty()`, throttles steady-focus `find_entities_filtered` rescans, and yields to `budget.left()` across `movers`, `alerts`, `inserters`, `fluids_power`, and `alt_mode`; off: restores legacy per-tick scans and closures.
Bridge megabase UPS & budget switches (all default on; `/f3d-perf <name> off` restores legacy behavior):
- `budget_account`: charges `storage`-backed loops (`belt_sim` steady queue, `belt_items` `far_tick`, `movers`) into `budget.spend()` and caps module-local loops (`robots`, `inserters`, `alerts`) read-only against `budget.left()` / `rate` without mutating `storage`.
- `spread_bursts`: splits `planets.lua` `life` across 3 consecutive ticks, slices `send_territories()` across ticks using read-only `budget.left()`, caps `belt_sim_scan.forget_touched()` per tick, and scales `movers.send_gates()` cadence by `rate`.
- `near_rate_yield`: at `rate >= 3` (or `budget <= 100`), yields `NEAR_CHUNK_FLOOR` and `due_near`/`period_near`/near-`mv` overrides so dense megabase inner bubbles can throttle down under severe UPS loss while keeping `rate` 0–2 crisp.
- `bs_budget_yield`: under UPS pressure (`rate >= 1`), auto-engages `belt_sim` `far_tier` to prioritize near working belts while throttling outer belts, and at `rate >= 3` lets `bound_units()` follow `budget.limit()` and caps steady/due bursts.
- `robot_sched`: keeps persistent O(1) near/outer ready queues and a bucket cursor in `robots.lua`, caches roboport coordinates in a 32-tile spatial grid, slices charging polls (>48 roboports) and scales stationary roboport rescans by `rate`, and uses distance-tiered outer robot cadences (>48t and >96t) at `rate >= 1` (`/f3d-perf robot_sched off` restores legacy behavior).
- `splitter_fix`: raises `far_ring` (`>= 64`) and `b.cut` (`>= 48`) floors for viewport splitters, scales `hint_units` under `b.cut` instead of disabling hints, prioritizes `near_w` splitters ahead of non-spot tails, keeps steady `near_w`/`drift` running when `xtick >= xcap` (suppressing only extra reads), keeps `read_runs` enabled for `bre` across `far_edge`, disables `two_call` on held splitter inputs and checks IDs near the exit without `quiet_first` skipping held inputs, syncs splitter circuit/GUI filter and priority changes via `lm` instead of polling `disabled_by_control_behavior`, and samples splitter output lines (`5..8` / `3..4`) in `bfar` (`/f3d-perf splitter_fix off` restores legacy behavior). Client twins (default on, `=off` restores legacy): `--belt-sim-splitter-fix` (keeps splitter/full-lane simulation fixes active) and `--belt-draw-anti-blink` (suppresses visual item blink during brief read/handover gaps).
- `refresh_dedupe` (on; the streaming round): the belts and pipes beside what was built or removed are read and sent once at the end of tracker's on_tick step, with their final shape, not once per neighbour that changed, and none that is still queued as `add` (events_enqueue: its first record comes at its turn); the removals' belt and pipe refresh lists drain 2 units an entry from the events' half of the work budget (at least 16 a tick), the rest next tick. Measured in the lupa harness (tools/mod_tests, a 300-entity blueprint of belts and inserters landing in one tick, budget 300): the worst tick's `upd` 75 -> 35 beside 75 `add`, its bytes 13.4 -> 8.7 KB, the landing's total 105.7 -> 95.5 KB; 300 belts deconstructed in one tick: the next tick's searches 184 -> 109 (the rest over the following ticks). A 40-belt row (test_bridge): `upd` of a belt the client hadn't had yet 39 -> 0, neighbour `upd` 78 -> 39. `/f3d-perf refresh_dedupe off`: every neighbour sent as each one changes, the lists drained at once, as before.
- `send_once` (on; with refresh_dedupe): an entity whose record went out during tracker's on_tick step is not sent again as a neighbour's refresh in the same step (nothing changes the world inside the step, so the record is current), nor as the refresh of a queued neighbour whose `add` the drain sent at a later tick than the one it was queued at (the neighbour was in the world when it was read; the drained `add`s' ticks are kept 120 ticks in `evq.sa`): a row of belts placed at once goes as one `add` each, not `add` then `upd`. Harness (the same 300-entity blueprint, refresh_dedupe on): the worst tick's `upd` 35 -> 1, its bytes 8.6 -> 5.1 KB, the landing's total 95.0 -> 85.7 KB (both off: 75 `upd`, 13.4 KB, 105.7 KB); test_bridge's 40-belt row: 40 `add` and 39 `upd` -> 40 `add`, no `upd`. `/f3d-perf send_once off`: the refresh as well, as before.
- `event_gate` (on): event-gated zero-poll / idle backoff for `trains` (120t when stationary, wakes on `on_train_changed_state`, movement, or rolling-stock change), `inventory` (cheap `get_item_count()` fast-skip on `SLOTS_INTERVAL=10`, cached `planner_icons` & `filter_list`, dirty triggers + 120t safety sweep), `logistics` (`clog` gated on `on_entity_logistic_slot_changed`/commands + 300t sweep; `ln` backs off 60t -> 180t when stationary with 0 active bots), `ground_items` (skips `item-entity` scans while clean & stationary until drop/death/`pickup`/focus move or 300t sweep), `shots` (quiet flying/ground scans back off to 60t when peaceful and wake immediately on shoot/damage/death events), `pollution` (240t charted sweep with cached flat chunk list and numeric keys), and `planets` (`seg` backs off to 120t when 0 segmented units exist, `fz` skips non-heated planets via `entities_require_heating`, empty `pg`/`sp` areas cache for 300t / 16 tiles). `/f3d-perf event_gate off` restores original polling.
- `ins_per_client` (on; multiplayer): inserters.lua keeps each client's hands, schedule, events and square by the client, swapped in when it is served; the chunk cache stays shared. Off: one set, made again whenever another client was served, as before: with two or more clients the square's search began again every tick and no client got a hand (arms frozen). [docs/multiplayer/mp-share-area.md](multiplayer/mp-share-area.md), phase 1.
- `dg_stride` (on; multiplayer): with two or more clients each client's batch leaves every second tick, the clients alternating (transport.lua `end_tick`; a datagram costs the game ~1.6 ms a client a tick whatever its size). A batch holding a priority-lane message (replies, unblocked deltas) or over 16 KB goes at once; every message keeps its own `k`, so some arrive one tick (17 ms) later. One client: unchanged. Off: one datagram a client every tick, as before. [docs/multiplayer/mp-gc-transport.md](multiplayer/mp-gc-transport.md), step 4.
- `relay_mux` (on; multiplayer): the clients that come through `server/relay.py` tell the bridge the relay's one extra UDP port (`mux`); their datagrams of a tick then leave in one `send_udp` for all of them as frames `[client port u16][length u32][bytes]` (split at 60,000 bytes; a datagram too big for a frame goes on the client's own port), each client every tick, so `dg_stride` no longer holds them back (a client without `mux` keeps its stride turn). The relay's `--no-mux` leaves the extra socket out. A `mux` not said again for 300 ticks, a client that leaves, and a save load drop the entry. No `mux` ever said: unchanged. Off: each client's datagram on its own port, as before. [docs/PROTOCOL.md](PROTOCOL.md#the-relays-mux-socket), [docs/multiplayer/mp-gc-transport.md](multiplayer/mp-gc-transport.md), step 5.
- The shared budget and rates (multiplayer, `mp.lua`; one client: none of it): `mp_rate_floor` (on: with 2 clients each served at rate level 1 at least, with 3 at 2, with 4 or more at 3, `/f3d-perf mp_rate_max 0-3`, default 3; a client's own higher level and `/f3d-rate hold` win), `mp_phase` (on: each client's rate jobs and `me` run on its own (tick + slot), its datagrams on odd (tick + slot)), `mp_budget_split` (**off** by default, after the laptop's runs: new chunks' p99 17-20 s and hover replies' 650-800 ms at 4 walking players for no clear UPS gain; on: one work budget for all, `mp_budget_total` units a tick, default 300; a client that ran out in the last second gets what the others don't use, each at least 50; a client still in its handshake keeps its whole budget), `/f3d-perf mp_item_max` (32; 0 = as the client asks: with 2+ clients each player's belt item distance, `bfar` n, and far lane icons, `bfar` r, capped at this many tiles), `mp_idle` (on: a client with no input for `mp_idle_ticks`, default 1800 = 30 s, is served at level 3 until its next input; keepalives, `sub`, `rate`, `budget` and a focus that moved under a tile are not input). The belt simulation's own level-3 checks still read the client's own level (belts are the last thing slowed). Off: each client's own level, phase and 300-unit budget, as before. `/f3d-status` shows each client's slot, level and share. [docs/multiplayer/plan-4-players.md](multiplayer/plan-4-players.md).
- The bridge governor (`gov.lua`, [docs/multiplayer/bridge-governor.md](multiplayer/bridge-governor.md)): `gov` (on: the clients' `ups` reports, once a second, drive one pressure 0-16 for all clients; timed in real seconds from the reported UPS (a client's first 10 s are ignored): raised after the lowest report stays under 57 UPS for 2 s, then a step every 4 s, and lowered once they hold 59; each step serves every client less, far and repeated work first: 1-3 rate level 1-3, 4 entity radius 128, 5 at most 3000 moving belt items, 6 radius 96, 7 belt item distance 64 and 1500 items, 8 radius 64 and distance 48, 9 distance 32, 10 distance 24 and 1000 items, 11 radius 48, 12 distance 16 and 600 items, 13 radius 32, 14-16 the belt simulation's own slow-down level 1-3 (it otherwise follows only the client's own rate level); the work budget is cut too: 240 units a tick from step 6, 180 from 9, 120 from 11, 90 from 13 (never over the client's own limit or share; a client still joining keeps its whole budget); still slow at the last step for 25 s, it probes: one step down, and if the mean UPS over the next 4 s falls 1.5 or more against the 4 s before, the step mattered (back up, no probe for 60 s), otherwise it keeps stepping down every 4 s to `gov_keep` and holds steps up for 60 s (released when the number of clients changes or UPS falls 5.0 under what it was); only reports from clients with their "Hold the game at 60 UPS" on count; off: pressure 0, nothing capped), `/f3d-perf gov_max 0-16` (16: the last step allowed), `/f3d-perf gov_keep 0-9` (3: the step the probe stops at). `/f3d-status` shows the pressure, what is served and the lowest report.
- `gov_solo` (off): the bridge governor also with one client. Off (the default), a lone client's own Hold 60 UPS governs as before and the bridge governor acts with two or more clients: on the laptop in single-player the bridge's governor was no better than the client's (a tie on Ultra, about 3 UPS behind on High; docs/multiplayer/bridge-governor.md).
- **Removed** in the connected-polling merge (`feat/connected-polling`): `ins_bs_share` and `status_bus` (`storage.f3d.st_bus`); inserters, movers, fluids_power and alerts read the game directly again, as their "off" did.
`/f3d-bs watch_lean` (on): a lane's methods (`get_item_count`, `get_item_position`, `get_detailed_contents`,
`get_contents`) read off the line once and kept with it (reading a method off a game object makes a new function, 88
bytes, each time); off: read again at every call, as before. `/f3d-bs scan_incremental` (on): the belt square's scan
flattened over as many ticks as its units allow (about 1 us a belt), into the arrays of the scan before last, taken the
tick after; the scan at most half a tick's units once something is loaded; off: flattened and taken on one tick, as
before (16-27 ms on Zenith Test while walking).

`/f3d-bs bre_bump` (on): a lane the client asks for again (`bre`) while it waits in the queue moves to the queue's head, a full queue (2048) drops its oldest ask instead of the newest, and a long queue is served an eighth of it an update at least (`bre_cap`); off: a repeated ask changes nothing and a full queue drops the newest, as before (C5).

`/f3d-bs dl_repeat` (2): each lane dropped (`dl`) and each belt switched off or on (`of`) goes again in the next 2 updates' parts, since `bs` is unreliable and a lost `dl` leaves a lane (and its items) standing for good; a repeat is left out when the lane was loaded again or the belt's state changed since. A few ints per drop or switch, nothing steady (`/f3d-bs counts`: `dl_rep`, `of_rep`). 0: once, as before (C3 interim).

`/f3d-bs drift_quiet` (on): a watched belt whose lanes all stood unchanged for `4 * quiet_after` checks (`rec[7]`) gets a drift check (`pc`, two calls a lane) on every 8th of its drift turns (spread by unit number), as unwatched belts do; counted `pc_watched` in `/f3d-bs counts`. off: none, as before (C2).

`/f3d-ih place_new` (on): the uid a hand's put is told as (`ie` placed, `ho`) is one not on the drop belt at that hand's last put there (a dropped item is new), not already named by another hand's put in the last 120 ticks, nearest the hand's drop point first and the newest id among equals; with no earlier put to compare, the newest near it as before. The set of uids seen on the belt is kept per hand (a few ints, nothing in storage), counted `place_new` in `/f3d-ih`'s counts. off: the newest id near the hand, as before (A3 bridge half). `/f3d-ih sleep_space` (`on`; `off`: 3-tick cap for all belt-connected inserters): inserters waiting in `pick_wait` with `waiting_for_space_in_destination` or `drop_wait` with `waiting_for_source_items` back off like machine/chest waits up to `idle` ticks instead of polling every 3 ticks.
One for the eleventh list, on (off: as before). `research_chain` (L12): Zenith's `research` of a technology whose prerequisites aren't all researched or queued queues the missing ones first, all the way down, each after its own (by order), then the technology, as Factorio's technology screen does: 2.1.24's LuaForce.add_research alone refuses it, and refuses a trigger technology and an eighth in the queue (measured in real headless 2.1.24). When one of the missing is a trigger technology nothing is queued and the bridge says which; when the queue can't hold them all, what it queued comes off again ("Research queue full"). Off: add_research alone, as before.

Two more for the eleventh list, on. `fluid_icons` (L10): a crafting machine with a fluid recipe carries its connections and
the fluid each takes or gives (2.1 makes its fluid storages from the recipe, each filtered to its fluid: an oil refinery
on basic oil processing has two) in its record and in `aiu` (`fc`), for the arrows and fluid icons Factorio draws on a
machine hovered or in Alt-mode; off: none sent, the client draws the prototype's arrows without icons. `pipe_alerts`
(L11): a pipeline over Factorio's extent limit (UtilityConstants' default_pipeline_extent, 320 tiles; status
pipeline_overextended on every pipe of it) is an alert, `al` `pipeline`, one entity a fluid segment (the one nearest the
line 320 tiles in from the segment's far edge, where a pump would split it, as the icon stood in the owner's video): the
alerts' pass reads pipes, pipes to ground and storage tanks too (a quarter of a machine's cost each), and a pipe-type
entity or pump built, removed or turned on the focus surface has the pipelines round it read the tick after (`al` at
once when that changes). Off: no such alert, the pass as before.

One for the twelfth list, on. `under_clear` (M2): an underground belt or pipe-to-ground the character builds that
completes a pair mines what lies between its ends into the character, as Factorio's player build does (its tips and
tricks, "Fast replace belt & underground belt": "Any belts in between the entrance and exit of the underground belt
will be mined automatically. This fast replace feature also applies to pipe and pipe-to-ground"): only a plain run,
every tile between a belt going the pair's way, straight and fed by nothing from the side (a pipe connected to nothing
off the line), all of them or none (a gap, a curve, a belt the other way, a side-load, a splitter or a ghost keeps them;
building over another underground, an upgrade, never clears). A script's create_entity doesn't do it, with or without
`character` (measured in 2.1.24), so the bridge mines them itself (building.lua clear_between): each with what it
holds into the character, forced (what doesn't fit spilled, as Factorio spills it), said at once (`mnd`, then the
reliable `del`), the inventory sent once after them. And an underground fast-replacing a belt (a pipe-to-ground a
pipe) is built with `character`, so the belt and the items on it go to the character, where `spill = false` deleted the
items. Off: both as before (the belts between stay, a replaced end's items gone). Hybrid single-player with a free
cursor builds as the player, where Factorio does it itself. Ghosts and blueprints are the game's (unchanged).
`python tools/live_check.py --only underclear` checks it against the real game. The client marks the belts that will go
and hides them as the build is sent (`--underground-clear=off`, below in the controls). A drag that places both ends
hides them with the exit's build too, though the entrance's `add` hasn't come yet: the pieces just sent count as
standing until the world has them or the game has moved on without them, for the build and for the cursor's marks and
its entrance or exit model (`--underground-clear-sent=off`: only what the world has, so such a run goes when the
game's `mnd` comes, a tick later, as before).

Two for the thirteenth list's vehicles, on. `fast_take` (N2): an empty hand's Ctrl+click never takes an entity's fuel.
In 2.1 defines.inventory.fuel and chest are both 1, and a locomotive's and a burner drill's get_output_inventory is
their fuel slot (read in 2.1.24), so the bridge checks each inventory against the entity's own fuel inventory and falls
back by type (a chest's, a car's or spidertron's trunk, a wagon's cargo); off: as before, when a locomotive, boiler,
burner inserter or burner drill gave up its fuel. `vehicle_ammo` (N3): in an armed vehicle `me` `sh` and "Out of ammo"
follow the vehicle's selected gun's ammo (the game fires it for the driver); off: the character's, as before. A
vehicle's shots come in `ts` as before (turrets.gd draws them), not as `shot`. `--only vehitems` checks both.

A pipe's end after one beside it is mined, on. `mined_neighbours`: what the bridge's player-less character mines (a
headless server's; Factorio raises no event for it) has the pipes and belts beside it read again the tick after and
sent (`upd`), as a player's mining has them (tracker.lua neighbours_change): the pipe left at a run's end becomes its
ending piece, a belt beside a mined one its new shape. Off: as before, their records kept the side to what was mined
(the run's last pipe drawn as a straight, open at its end in FUE5's kit, until something else changed it). The client
also takes the side towards a mined pipe off its neighbours the moment the `mnd` or `del` comes, for any bridge
(world.gd `_unlink_pipes`); `--pipe-end=old`: its neighbours wait for the bridge, as before.

Enemies seeing the character, on. `enemy_sight`: a headless server's character has no player, and in 2.1.24 a nest's
own idle biters ignored it from 50 tiles to 1 until it shot (loose biters and worms saw it), where a real player's
woke them. Every half second the bridge does what the engine was measured doing for a real player's character
(enemy_sight.lua): a sleeping enemy unit (no distraction, no attack of its own, in no unit group) within its own
prototype's vision distance of such a character gets the distraction a sighting gives (attack the character,
`by_enemy`), and so does every sleeping unit of its nest (the units whose own spawner is in the cluster, its spawner and
the spawners within 15 tiles of it; a neighbouring nest's units stay asleep, and a new unit of a nest woken lately is
given alone); while the character stands they are kept on it, each for its own hold (spread by unit number: about half
gone by 8-10 s, the bridge's re-giving over by 15 s, then the engine's own tail keeps a few on it, as measured for a real
player's), and while it moves every one of them within its vision of it is kept on it, with no
give-up distance. Out of vision nothing wakes; worms need nothing (they shoot it on their own). Nothing is done for a
character with a player (hybrid single-player, a claimed L13 player: the engine sees those), on a hub, on a
peaceful or no-enemies surface. Cost: one `find_units` over the largest unit vision's square every 30 ticks, and one spawner
search plus one more `find_units` per nest woken (at most 4 a pass). Off: nothing done, as before.
In a vehicle, on: `enemy_sight_vehicle`. A real player driving or riding a car, tank or spidertron near a nest is
attacked in it; for the player-less character in one the same vision, nest wake, holds and chase are counted from the
vehicle and the vehicle is the target. Getting in or out, the units it woke that are on the old target are given the
new one. Nothing for a train (rolling stock is not a military target in Factorio's prototypes, and biters leave a
passing train alone), a vehicle that isn't destructible, or one a real player shares (the engine's). Off
(`/f3d-perf enemy_sight_vehicle off`): nothing done in any vehicle, as before.
`python tools/live_check.py --only enemysightfix` checks both against the real game, the car by putting the character
in one (fresh map only: it clears the enemies round its spot and runs the game fast for up to 5 minutes, twice).

Bridge responsiveness switches (all on by default, off: as before):
- `flush_end`: `transport.flush()` stays at step 1 of `STEPS_FAST` (draining bulk `outbox`) while `STEPS_FAST` moves
  `world`..`inserters` (`world`, `movers`, `robots`, `belt_items`, `belt_lanes`, `ground_items`, `fluids_power`,
  `inserters`) ahead of `map`/`lod`..`space` scans and calls `transport.flush_priority()` at the end of `serve()` to
  drain `outbox_prio` (interactive replies and unblocked deltas) onto the wire the same tick (0-tick bridge lag instead
  of 1). Off: runs `STEPS` and flushes only at step 1 via `transport.flush()`, as before.
- `near_first`: prioritises work nearest the player's focus across per-tick lists — inserter update buckets, tracked
  robots, and chunk snapshot slices (`requeue_slices` keeps queued chunks nearest focus ahead of outer chunks after
  jumps or subscribes). Off: scans/queues without near-first ordering, as before.
- `near_rate`: keeps entities and chunk snapshot progress inside the focus near-bubble (~48–64 tiles) at full cadence
  under load-shedding `rate` levels and tight work `budget`, scaling back only outer chunks. Off: throttles the whole
  focus square together, as before.
- `nack_ring`: keeps the last 256 flushed reliable packets (`NACK_RING_SIZE = 256`, cleared on `hello`/reset) so client
  `nack` requests immediately retransmit any matching `r` in place with its original sequence number, falling back to
  chunk `c` requeue only for gaps older than 256 frames. Off: does not retain sent packets in the ring and requeues
  `c` chunks directly, as before.

### Oil, resources and pipelines (the eleventh list)

- Hovering a resource (L6) shows its amount now (`hinfo` `ra`; the record's until the bridge answers), an infinite
  one's yield (its amount over its normal amount: crude oil's 100% at 300,000), the fluid mining it needs and the drills
  that mine it (Factoriopedia's page). On the map (zoomed out) a resource patch under the mouse is outlined in white and
  the entity info shows its total, an oil field's combined yield ("Crude oil combined yield 292%"), as Factorio's map
  view: the bridge sums the patch the tick it is asked (`rpatch`; resources within the prototype's
  resource_patch_search_radius of each other, 3 tiles, crude oil 12; at most 10,000 of them, about 5 microseconds each in
  2.1.24, then "at least"), once the mouse has rested 0.12 s on a tile outside the patch shown. `--map-resource-info=off`:
  none on the map.
- A held drill (L8) is red where its mining area holds no resource it mines ("Pumpjack can only be built on resources",
  "... cannot mine this resource" over ore), the well it would pump is outlined green and the wells round the cursor
  white (Factorio's highlight for crude oil and Space Age's fluid resources); its output arrow shows (an old bridge's `fo`
  hid every drill's), and no arrow in a pumpjack's middle. `--resource-hints=off`: as before. Over uranium ore (any
  resource needing fluid to be mined: the bridge's `rf`) it follows Factorio 2.1.24's rule: an electric drill (a fluid
  input) is red with "Uranium mining not researched." until the force can mine with fluid (`cinfo` mwf; even with other
  ore beside it), and the bridge refuses it in the same words; a burner drill can't mine it ("... cannot mine this
  resource" over uranium alone). `--fluid-mining-hints=off`: uranium counts as any ore in the preview, as before (the
  game still refuses it). A held pipe's preview
  joins the pipes beside it, a pipe to ground facing it and a machine's connection pointing at its tile (it was always the
  lone pipe); `--held-pipe-joins=off`: the lone pipe. FUE5's pumpjack is mirrored across its diagonal
  (`tools/models/fue5_pumpjack.py`), its outlet at Factorio's output (FUE5's was the mirror image); no switch (the old
  file is in git's history).
- A crafting machine's connections (L10) show the fluid each takes or gives, an icon on the connection's tile beside its
  arrow, hovered and in Alt-mode (with "Show machine arrows"); from the record's `fc`. `--fluid-icons=off`: the
  prototype's arrows without icons.
- Turret ranges (B2, `scripts/player/turret_ranges.gd`): a held turret (its item or ghost) tints its range on the
  ground in Factorio's red, with the ranges of the turrets of the same kind round it (built and ghosts, up to 48), one
  tint where they overlap, a min range's hole left out and a turn range drawn as its sector (the flamethrower turret);
  a held blueprint shows its turrets' ranges while Interface → "Show turret radius when blueprinting" is on
  (`interface/turret_radius`, default on, read from Factorio's config.ini); the turret under the mouse shows its own
  range alone; Alt-mode alone shows none, as in Factorio. From `eprops` `tr`, `tmr`, `ttr`. `--turret-ranges=off`: none
  drawn. `--turret-ranges-alt=on`: Alt-mode with the setting on shows every turret's range round the cursor, as before.
- The autosave indicator (H1, `scripts/ui/factorio/autosave_indicator.gd`): "Saving the map" top centre while the
  server autosaves, read from the server's own log (`Saving to _autosave<n> ...` to `Saving finished`; the Lua API has no
  autosave event). Only for a server started from the menu, or a local one whose factorio-current.log (in the server
  data folder) names this client's bridge port; a server on another PC, the relay and hybrid single-player get none.
  `--autosave-indicator=off`: none.
- Toggle entity (E2, `player_input.gd` `_toggle_entity`, the bridge's `ui_actions.lua` `toggle_entity`): Factorio's
  "Toggle entity" control, unbound by default as in Factorio (Settings → Controls → Miscellaneous, or the key bound in
  Factorio's config.ini), over the entity under the mouse: a constant combinator's or power switch's on/off, a
  locomotive's train between automatic and manual; refused for a power switch the circuit network controls or a frozen
  entity. `--toggle-entity=off`: the key does nothing.
- Mod owners in tooltips (E5, `scripts/ui/factorio/mod_owners.gd`): "Base mod › Space Age" in blue under the title of
  item, recipe, technology, Factoriopedia and hovered-entity tooltips, and atop a Factoriopedia page: the mod that made
  the thing and those that changed it (the bridge's `phist`), nothing for the base mod's own unchanged ones. Interface →
  Tooltips → "Show mod owners in tooltips" (`interface/mod_owners`, default on, read from Factorio's config.ini).
  `--mod-owners=off`: no line.
- Factoriopedia's "Show unresearched" button (E5, Factorio 2.1.7, `factoriopedia.gd`): released, the grid leaves out
  what the character's force hasn't unlocked (the bridge's `plock`: recipes not enabled, technologies not researched,
  planets and qualities not unlocked, items and fluids only locked recipes make); kept per save in the bridge's storage,
  as 2.1.9 keeps it. `--pedia-unresearched=off`: the button greyed and pressed, everything listed, as before.
- Factorio's "Activate tooltip" (QOL-GAPS E3, `scripts/ui/tooltip_keys.gd`; Settings → Controls → Miscellaneous,
  Shift by default, Factorio's `activate-tooltip` from its config.ini): while it is held, the tooltip of what the
  mouse is on shows at once, Godot's own tooltip built early (the owner's custom one or its text, Godot's place);
  moving onto something else while held shows that one's. Shift + wheel (Factorio's scroll-tooltip-up/-down)
  scrolls the entity tooltip on the side when it is taller than the room under the minimap (it is cut to that room;
  without that, the wheel zooms as before; a held blueprint book still turns pages). `--tooltip-keys=off`: neither,
  the entity tooltip as tall as its lines. (Zenith's Tooltip delay never reaches the main window's tooltips: Godot
  reads it once, as the window is made, so they wait 0.5 s whatever the setting.)
- The ghost tooltip (QOL-GAPS E4): under "Needs", Factorio's "Pending deliveries" (the modules asked for with the
  ghost) and "On the way" (what construction robots are bringing it now), as slots; a building with an item request
  proxy lists its "Pending deliveries", "Pending pickups" and "On the way" too. From `hinfo` `rq`, `pu`, `ow`
  (`/f3d-perf ghost_info`). `--ghost-tooltip=off`: "Needs" alone, and a ghost isn't asked about.
- Interface → "Show total raw in recipe tooltips" (Factorio's, on; read from its config.ini): off, recipe tooltips
  have no Total raw.
- Interface → "Show missing logistic network icon" (Factorio's, on; read from its config.ini): Factorio's no-network
  icon (too-far-from-roboport-icon.png, blinking) over logistic chests and rocket silos in no logistic network, from
  the alerts' `no_network` (`/f3d-perf net_icons`; found by the alerts' pass, so up to 10-40 s late), never in the
  alert bar. `--network-icon=off`: none, as before.
- A pipeline over the extent limit (L11): Factorio's red fluid icon blinks over one of its entities and the alert bar
  says "Pipeline has been overextended."; hovering a pipe, pipe to ground or storage tank shows "Pipeline overextended"
  (its status, red) and "Pipeline extent: 333/320" (`hinfo` `pl`, `ox`). `/f3d-perf pipe_alerts off`: no alert.
- Factorio 2.1's fluid pipeline visualization (N9, `scripts/player/pipeline_marks.gd`): hovering a pipe, pipe to ground
  or storage tank marks each joint of its pipeline with Factorio's both-ways chevron (and an underground pair's run with
  its dashes; the pictures from the install's core/graphics/fluid-visualization/, plain drawn ones without it), tinted
  to the fluid in it, white when empty, red when the pipeline is overextended (the hovered pipe's `hinfo` `ox`, or an
  `al` `pipeline` alert on one of its entities); hovering a pump, boiler or machine, the pipelines on its connections;
  with a fluid entity held, in Alt-mode, every pipeline within two chunks of the cursor (a frame where nothing changed
  costs only a look at the chunks it read). The pipeline is found in the client from the records (`pc`, underground pairs, a tank's `eprops`
  fluid boxes), stopping at pumps and machines, at most 4,000 entities, a slice a frame. Settings > Interface >
  Visualization: "Show fluid pipeline visualization" and "Show fluid pipeline visualization when selected" (Factorio's
  names, on by default, read from its config.ini as the other interface settings). `--pipeline-vis=off`: nothing drawn,
  as before. The mock's line at -24..-13, -17.5 stands for an overextended one (`pl` [340, 320], `ox`, its alert).
- The alert sound: Factorio's beep (its utility sound alert_destroyed, from the install, at half volume) when the
  bridge's alerts gain something destroyed (Factorio's changelog: the beep "only when something is destroyed, not by
  something damaged"). A turret running out of ammunition makes no sound (the owner's choice; Factorio's own beeps once,
  "only sounds once right when the ammo is used up"): `--alert-sounds=ammo` brings that beep back as before. One beep
  however many at once, none for the alerts already there when Zenith joins, none for a kind ticked Muted or Disabled
  in the Alerts configuration (Muted did nothing before). `--alert-sounds=off`: silent, as before. Factorio's own repeat while buildings keep falling isn't measured: here every update with a new one beeps,
  a second apart at most.
- Right-click an alert button to mute its kind (QOL-GAPS M7; `alerts.gd`, `alerts_config.gd`): **not in Factorio 2.1** (there it is muted in the Alerts configuration window or by `/alerts mute`), so a Zenith extra that is **off by default**; `--alert-rmb-mute=on` turns it on. On: a right-click on an alert button of a kind that has a row in Alerts configuration toggles its Muted flag (saved by that window, `settings.cfg [alerts] muted`, the one writer), dims the icon with a slash, adds the "Muted (alert sound off)" and "Right-click: mute/unmute" tooltip lines and says "Muted: ..." / "Unmuted: ..." on the HUD; a kind with no row there (power, fuel, output full ...) is refused. Left-click still cycles the alert's places. Off (default): none of that, as before. (Alerts muted in the configuration window always make no beep, switch or not.)
- Shift + mouse wheel no longer leaks out of sideways-scrolling panes (QOL-GAPS H3, Factorio 2.1.7; `kit.gd`, `model_preview.gd`, `factorio_ui.gd`, `player_input.gd`): Godot's `ScrollContainer` already scrolls sideways on Shift + wheel, but at the pane's end the notch fell through to the world (zoomed the camera, paged a held blueprint book, cycled the clipboard, scrolled an entity tooltip) and an interactive `ModelPreview` (the Model chooser's cards) ate it to zoom itself. Now a notch over a pane that scrolls sideways is left to the pane or swallowed at its end, and the preview passes it on; a notch is never swallowed when a vertical-only pane under the cursor still has room to scroll that way. `--shift-wheel-hscroll=off`: the leak fix is off, as before.
- Windows' open and close sounds (v032-open-sounds): an entity's window plays its prototype's `open_sound` as the
  bridge's answer opens it and its `close_sound` as it closes (Esc, E, the bridge closing it), flat on the UI bus at the
  prototype's volume (machines, chests, inserters, belts, pipes, vehicles' doors...: 129 entities in 2.1 with Space Age,
  the same list as the game's own `entity-open/<name>` sound paths), a ghost's window the entity-ghost's own; an entity
  with none plays the UtilitySounds `machine_gui_open` / `machine_gui_close` (Zenith's reading of those names: the
  docs don't say when Factorio plays them). A refused open ("Out of reach") opens nothing and plays nothing; opening
  another from an open window plays only the new one's open. The sounds come from the player's install, listed by the
  bridge's data stage (`eprops` `os`, `cs`, `ou`, `og`). `--open-sounds=own`: only entities' own, none for one without;
  `--open-sounds=off`: silent, as before.
- The player's actions' sounds (v032-snd-w2): Factorio's utility sounds from the install's table, at its volumes: Q's
  pipette `smart_pipette` and clearing the cursor `clear_cursor` (at 0.6, `clear_cursor_volume_modifier`), the next
  weapon `switch_gun`, Ctrl+Z / Ctrl+Y `undo` (the table has no redo sound), the held item's quality `change_quality`,
  a book's pages `cycle_blueprint_book`, Alt-mode on/off `toggle_show_entity_info`, the rail planner taking a rail end
  `rail_plan_start`, Ctrl+V `paste_activated`; the blueprint, copy, cut, deconstruction and upgrade tools' selection
  sounds as their drag starts and ends (`item.lua`'s `started_sound` / `ended_sound`, Shift the cancel ones); the wire
  tool's first end `wire_pickup`, the bridge's `ui_sfx` `wire_connect_pole` / `wire_disconnect`; and `cannot_build`
  with a refused build or an action out of reach, the client's own refusals and the bridge's (`msg` `s`, the mod's
  `puppet.refuse`). Other refused actions are still silent (`action_sounds.gd` `refuse()` and `puppet.refuse` are the
  one place to add them). `--action-sounds=off`: all of these silent, as before (the paste refusals' cannot-build
  plays as before either way).
- GUI clicks (v032-snd-w1, `client/scripts/ui/factorio/ui_sounds.gd`): every button, tab, checkbox, radio button,
  slider, switch, dropdown and list in Factorio's windows and in the menus plays the sound its Factorio style gives it:
  the style's `left_click_sound` (a dropdown's `opened_sound`) in the install's `core/prototypes/style.lua`, through its
  `parent`s and its type's default style, read at run time (nothing of Factorio's in the repo but style names). So a
  tab plays gui-tab, a recipe or filter slot gui-inventory-slot-button at 0.6, a close X or tool button
  gui-tool-button, a red button gui-red-button at 0.5, side-menu and shortcut buttons gui-square-button, technology
  cards gui-square-button-large, a switch gui-switch at 0.7, a list item the utility sound `list_box_click`; inventory
  and weapon slots play no click (their `{}`; an item's own sound is the item's). One sound a click: the clicked
  control's style wins over the menus' own calls in the same frame, so a menu's Back plays back_button's gui-click, as
  Factorio's style data has it. Right and middle clicks don't click. A chat line plays `console_message`, a player
  connecting or leaving `console_player_joined` / `console_player_left`. `--ui-clicks=old`: as before (the menus' own
  sounds only, Back gui-back, the in-game windows and chat silent); `--ui-clicks=off`: no clicks at all.
  `puppet.refuse`). v032-snd-w2b: every other refused action too (none in the inventory, inventory full, no room, can't
  insert, wrong item or kind, not researched, can't mine that, the Factorio UI's refusals: `action_sounds.gd`
  `refuse()`, the bridge's `puppet.refuse_any`, `msg` `rf` = 1), `cannot_build` for all (the install's table has no
  other refusal sound), at most once in 100 ms (a drag over many refused tiles plays it once); confirmations, status
  and the bridge's own errors stay silent. `--action-sounds=build`: only the building and reach refusals (W2), the
  other refusals said silently; `--action-sounds=off`: all of these silent, as before (the paste refusals'
  cannot-build plays as before either way).
- Building, mining out and turning sounds (v032-snd-w3): the size class from the entity's area against Factorio's own
  thresholds (UtilityConstants `small_area_size` 1.5, `medium_area_size` 6.5, `large_area_size` 15, `huge_area_size` 26,
  read from the player's data by the bridge: small, medium, large, huge, else behemoth), so a 3x3 machine plays
  `build_large` and the rocket silo `build_behemoth`, from the install's utility sound table at its volumes (rotate 1.0,
  deconstruct-small 1.0, huge builds 1.0); a prototype's own `build_sound` / `mined_sound` / `rotated_sound` instead
  when it has one (trees' tree-mined rather than the axe's swing, fish, Space Age's plants, ghosts' deconstruct-ghost);
  ghosts by size from the entity-ghost's four build sounds; a destroyed building's remnants and the ghost its death
  leaves play nothing and raise no dust; a stamped blueprint one `build_blueprint_<size>` by its ghosts' area (50, 200,
  400) instead of each ghost's; a robot's deconstruction `deconstruct_robot` (0.25) and another player's mining its
  mined sound within 16 tiles (`del` `by`); the character's tiles their tile's build sound (small / medium / large by
  how many went down at once: Zenith's reading, the docs don't give the rule) and mined sound; raw fish its eat sound;
  vehicles' engine start as they set off and stop as they come to rest, their brakes on a stop from speed and no fuel
  (`vsnd`). Lists from the bridge's data stage (`eprops` `bd`, `md`, `rd`, `vs`, `gb`, `ua`, `ba`, `tsd`, `cu`).
  `--build-sounds=old`: as before (three classes by the longest side, fixed volumes, trees the swing's sound, remnants
  and stamps as builds, none of the others).
- Alerts on the minimap and the map view: the alert bar's alerts (the kinds the bar shows, its 40 nearest of each
  kind, the ones on the surface shown) drawn as Factorio's own alert icons at the minimap's and the map view's tag size,
  destroyed over attack over turret fire over the rest, blinking as the icons over the entities do (a 1 s period, on
  55%; the steady kinds steady). Client only, from the bridge's `al`: nothing more is asked of the bridge.
  `--minimap-alerts=off`: neither view draws them, as before.

### Health bars and the hidden interface

The health bars over damaged entities are part of the interface: not drawn while it is hidden (F11, an add-on's
`api.view.hide_interface` such as the Cinematic camera's clean shot, `--clean-shot`), back with it.
`--health-bars=always` draws them even with the interface hidden (the old behaviour); `--health-bars=off` never
draws them (filming with the interface showing); `--health-bars=auto` is the default.

### The client's UDP socket (lost datagrams)

Every datagram the bridge sends a client whose hello says `dq` (Zenith does) ends with a `dg` line numbering
it (docs/PROTOCOL.md, Transport), so the client counts the datagrams the OS dropped: `Bridge.loss`
(`datagrams`, `lost`, `unnumbered`), the debug line's "datagrams lost", and `--udp-trace=<file>` (a JSON line
per datagram read: when, its number, bytes, tick, message types). With `/f3d-profile trace` on, the bridge
logs every datagram too (`f3ddg <tick> <n> <bytes> <types>`), and `tools/udp_loss_check.py --bridge-log
factorio-current.log --client udp.jsonl [--stream stream.jsonl]` reports the loss by message type, size and
burst position, the ticks' bursts, and the `bs` updates' tick gaps split by the announced period `p`.

What that found (the udp round, docs/SESSION-LOG.md): the "18% of datagrams lost" at -62,-26 read off the
`bs` updates' 12-tick gaps was mostly the bridge's rate level 3 pacing `bs` at p=12 (148 of 177 12-tick gaps
announced; `rate.lua`). The real loss was 3.3% of datagrams in an 8-minute run there (128 of 3,897) and 18%
at -272,-14 (730 of 4,018) with another agent's Python tools running beside the game: not the tick's burst
(0 of the lost came when their tick had sent over 64 KB; 99% were their tick's only datagram) but the client's
I/O thread going unscheduled: at normal priority on a 4-core PC with the game, the belt jobs and the parsing
thread, it stalled 49 / 89 times for over 100 ms (up to 0.6 / 1.3 s), and Windows keeps 64 KB of unread
datagrams per socket (Godot's `PacketPeerUDP.bind` size is only Godot's own ring; the OS buffer stays the
default, `tests/udp_burst_test.gd`): every stall filled it (the drain after it read 44-135 KB) and lost all
that came until the next read, 1-48 consecutive ticks' datagrams, every message type alike (`bs` parts and
whole updates, `ih`, `mv`, `me`, chunks, ...). `OS.delay_usec(1000)`, the thread's sleep, is 2 ms on Windows.

The fix, in the C++ extension (client/native, `UdpSocketNative`) and bridge.gd:
- `--udp-socket=native|godot` (native, the default when the extension is loaded): a socket whose OS
  receive buffer is `--udp-rcvbuf=<bytes>` (8 MB: tens of seconds of the bridge's traffic), read with
  `wait()` (select) so the I/O thread wakes as a datagram arrives. `godot`: PacketPeerUDP as before.
- `--native-decode=off`: the bridge's binary frames (`bs`, `bfar`, `chunk`, `ents`, `st`, `ih`, `mv`, `rb`) are unpacked by `WireDecodeNative` (C++, same results as `wire_decode.gd`; `tests/wire_decode_native_test.gd` compares both); `off` (or no extension) reads them in GDScript as before.
- `--udp-io-priority=high|normal` (high): the I/O thread at Thread.PRIORITY_HIGH, so an arrival gets it the CPU.
Measured live (one run each, the same harness): datagrams lost 128 of 3,897 (3.3%) -> 0 of 4,085 at -62,-26 and
730 of 4,018 (18%) -> 0 of 4,344 at -272,-14; `bs` updates lost whole 8 / 35 -> 0 / 0, parts missing 10 / 48 ->
1 / 1 (the capture's last update, cut by the stop); the I/O thread still went 50-540 ms without reading 93-106 times
a run (the game's own pauses count in that too) and the 8 MB held everything. Belts: visible / phantoms 96.1% /
2.6% -> 96.2% / 2.3% at -62,-26 (rate level 3 both times; the reference 96.2 / 1.9 is within the spread, still FAIL
there) and 97.3% / 1.0% -> 97.5% / 0.8% at -272,-14 (PASS both). The arms at -62,-26 (tools/inserter_check.py): the
drawn hand's moving error 0.37 -> 0.23 tile mean (p90 0.85 -> 0.43), swing coverage 74% -> 88%. The synthetic burst
(tests/udp_burst_test.gd --socket=native against a sender of 12 x 60 KB a tick back to back): 0 lost, against 3 of 6 x
30 KB with PacketPeerUDP.

### Update rates at the owner's belts (the belt-rate round)

Why the belts at -62,-26 sit at 96.1-96.3% visible / 1.9-2.6% phantoms under Hold 60 UPS (the target 97% / 2%)
while -272,-14 passes, measured live (tools/belt_view_check.py, `--record 60`, by day, 3-4 runs a cell at -62,-26; the
bridge profiled with `/f3d-profile`, the level held with `/f3d-rate <l> hold`, the `bs` period capped with
`/f3d-bs period_max 6`; the run folders under E:\Zenith-scratch\rate):

- **The 12-tick `bs` period is not the gap.** With `bs` at 12 ticks (rate level 3, as the governor reaches it in the
  scored window): live visible 96.1-96.3%, phantoms 1.9-2.3% (4 runs). With `bs` held at 6 ticks at level 3
  (`period_max 6`): 96.2-96.3% / 1.7-2.4% (3 runs). At level 2 held (6 ticks, the tier-3 jobs at their full rate):
  96.3% / 1.8%. Hold 60 UPS off (level 0, everything at its full rate): 96.4% / 1.6%. Visible is the same in every
  cell; phantoms lean a few tenths towards the faster updates, inside the spot's spread (1.6-2.6% over all runs).
  The remaining 0.7-0.9% of visible is the belt simulation's own accuracy at this bus (the splitter balancers: the
  replay diagnostic is 76%); -272,-14 passes at level 2 (97.6% / 0.8%, 6-tick updates there either way).
- **What the 12 ticks cost and save.** At level 3 `belt_items` 4.0-4.7 ms a tick at 12 ticks against 5.3-6.0 at 6
  (`bs.watch` 2.0-2.3 -> 3.0-3.2, `bs.bre` 0.8-0.9 either way), the bridge whole 8.7-9.8 against 10.0-11.6 ms,
  UPS 47.9-48.6 against 46.3-48.5 while scored. Level 2 held: the bridge 12.3 ms (movers 0.77 against 0.3-0.6,
  planets 0.9, tracker 0.24), UPS 45.1. Hold 60 UPS off: 16.8 ms (movers 2.1, transport 3.0, world 1.2, map 1.0 +
  0.9), UPS 36.3. The stretch goes (`period_max` 6 by default): over all the runs, 6-tick updates kept phantoms
  under the 2% gate in 4 of 5 (1.7, 1.7, 1.7, 1.8, 2.4) where 12-tick ones did in 1 of 6 (1.9, 2.1, 2.3, 2.3, 2.3,
  2.6), for 1-2.5 ms a tick of bridge and about 1 UPS here; `period_max 0` is the knob for a server that needs them.
- **Why the game runs at 46-48 UPS while scored.** The game's own update on Zenith Test is ~2.9 ms a tick (the
  server alone at `game.speed` 8 ran 345 UPS, its main thread 0.84 of a core). With the client at -62,-26 the
  bridge's Lua is 8.7-11.6 ms a tick (steady, after the first load: `bs.watch` 2-3.4, `bs.bre` 0.8-1.0, `transport`
  1.4-1.8 (the datagrams: about a millisecond each), `planets` 0.5-0.9, `alerts` 0.6, `map` + `map.strip` 1.0,
  `world` 0.5, `movers` 0.3-2.1 by level), Factorio's main thread 0.85-0.92 of a core (compute-bound, not starved:
  ~3 game + ~10 bridge + ~4 of its own round a modded tick), the client 1.9-2.2 cores and the machine's 4 cores
  87-91% busy. And the recording itself: record.py reads the square's belts over RCON every 60 ticks inside the
  game's tick, so every run shows 55-58 UPS in the 20 s before the recording and 45-49 while scored (-272,-14: 56
  -> 38). Without the recorder the game runs 55-60 at level 2-3 here, and holds 60 at ~8 ms of bridge (once `far`
  96 shrinks the square, ~100 s after joining; the scored window, 60-80 s in, sits on the ladder's way down).
- **What changed.** (1) The governor's ladder (ups_governor.gd STEPS) skips its `updates` steps (Moving belt items
  3000, 1500: `bfar` m, the belt cap): the client simulates its belts and the bridge's square ignores the cap
  (`full_area`), so they bought nothing and cost 5 s each before `far` 96 shrank the square; `--ups-updates-steps=on`
  takes them again (for a bridge with `/f3d-bs full_area off`). (2) The alerts' pass over the force's machines
  (alerts.lua, 0.6 ms a tick here: it fills its 600-tick interval on this save) is a rate job (`al`, tier 2): at
  levels 2 and 3 a pass starts 2 and 4 times less often (alerts show 20-40 s late instead of 10). (3) `/f3d-rate
  <0-3> hold` holds a level against the clients' `rate` commands until `/f3d-rate free` (measuring); `/f3d-bs
  period_max <ticks>` caps the `bs` period (6, the default: never stretched; 0: rate.lua's 12). After, with
  (1), (2) and 6 ticks: 96.3% / 1.7% and 96.3% / 1.7% at -62,-26 (before, the UDP round at 12 ticks: 96.1% / 2.6%
  and 96.2% / 2.3%), UPS 48.5 and 46.5 while scored (46.5 and 47.3), the bridge 10.0-11.6 ms a tick; 97.6% / 0.8%
  at -272,-14 (97.3-97.5% / 0.8-1.0%; level 2 there, 6-tick updates either way). Still FAIL at -62,-26 on visible.

### The belt gap at -62,-26 (the belt-accuracy round)

What the 3.7% of unseen game items (and the 1.7% phantoms) at -62,-26 were, from the belt-rate round's recorded
runs re-scored offline with every game item-tick and drawn record tagged (the same matching as section L):

- 1.99% of the game's item-ticks lie on recorded lanes past the screenshots' bounds: record.py records every belt
  whose collision box touches the recorded ground, so lanes along the edge reach up to a tile past it; the scorer
  counts their items but drops every drawn record outside the bounds before matching. 99.8% of them have a record
  of the right item within 0.15 tile at the game's place, outside the shot. A scoring artifact (the gate is the
  owner's): visible as gated 96.3%, inside the bounds 98.2%, counting those drawn right outside the shot 98.3%.
- 1.73% missed inside the bounds: 1.41% on lattice lanes (splitter lanes 0.73%: one item in ten there; straight
  0.30%, undergrounds 0.19%, curves 0.12%; a drawn slot within 0.15 tile but taken by another game item 1.03%,
  the nearest slot 0.15-0.3 tile off 0.37%), 0.33% on the lanes the simulation draws itself (one in seven of their
  items). Phantoms: lattice slots with no game item 1.39% of the drawn, the simulation's own records 0.35%
  (items taken meanwhile, items on another lane). Flat over the 20 recorded ticks, and mostly on lanes read long
  ago: the lattice's phase, not corrections.
- The phase (see `--belt-draw-lattice-world`, `--belt-draw-lattice-standing` above): with the game's own phase
  on every lattice lane the same dump scores 97.5% / 99.5% inside / 0.48% phantoms (the ceiling of phase fixes);
  the rest is the simulation's lanes that aren't full.

Measured with the two switches on, the same captures replayed offline (tests/belt_bs_replay.gd --every-tick with
`--belt-draw-dump`, scored as section L; scratch replay_score.py): -62,-26 96.42% visible / 98.34% inside / 1.68%
phantoms -> 97.11% / 99.08% / 0.99% (world all alone 96.78 / 1.22, standing obs alone 96.71 / 1.40); -272,-14
97.59% / 99.22% / 0.80% -> 98.10% / 99.75% / 0.37%. Live (Hold 60 UPS, `--record 60`, by day, 6-tick `bs`):
-62,-26 96.3% / 1.7% (the rate round's two 6-tick runs) -> 96.9% / 1.5%, 97.0% / 1.3%, 96.9% / 1.3% (three runs; inside
the bounds 98.2% -> 98.8-98.9%; the game at 46-49 UPS while scored, rate level 2-3; still FAIL on visible as gated: the gap left is the
2.0% past the bounds); -272,-14 97.6% / 0.8% -> 97.7% / 0.4% (inside 99.2% -> 99.7%), PASS. Run folders under
E:\Zenith-scratch\acc.

Found on the way: since de96093f every headless test preloading belt_items.gd (tests/belt_bs_replay.gd, so
belt_view_check's own replay, section 0) ran with belt_items.gd's statics unset (moment_hold.gd named the Bridge
autoload, a compile error outside the scene): the "replay diagnostic" of 74-76% at -62,-26 was that, not the
simulation (fixed: the autoload looked up by path). And on Godot 4.7 `hash(int)` changed, so every item's turn
drawn by the C++ paths differed from the GDScript paths' (tools/belt_draw_diff.py showed millions of differences
in the turn alone); `hash_int` follows 4.7's hash_one_uint64 now.

## Client controls

These are Zenith's built-in defaults: Factorio 2.0's, with Map on Tab (or M), Next weapon on C and Shoot
selected on Shift+Space as Wube's changelog has them since 2.0. With Factorio's `config.ini` found, Factorio's own keys replace them: the
ones you changed in Factorio's Settings → Controls, and Factorio's defaults for the rest (the `; ` lines
Factorio writes there, right for your Factorio version and keyboard layout), so both answer the same
keys (Settings → Controls → "Use the keys set in Factorio"; a binding changed in Zenith's Settings still
wins). Mouse bindings set in Factorio aren't used. Keys are matched with exactly their modifiers, so
Shift+Space doesn't also shoot at enemies, Ctrl+Keypad + doesn't grow the tile area, Ctrl+Shift+Z
doesn't undo and Ctrl+F (search) and Alt+F (the personal roboport) don't pick up (`--pickup-exact=off`: F
picks up with any modifier held too, as before; F pressed under Ctrl or Alt starts picking only when pressed
again after they are let go); G, Factorio 2.1's key for both the rail layer and getting in (its alternative), changes the
rail layer with rails in hand and gets in otherwise.
Following Factorio 2.1 takes away keys Zenith 0.2.2 had beyond Factorio's: 2.1's default lines leave the
arrow keys, the console's alternative and Keypad Enter unbound (and give getting in G as its alternative), so
the arrows don't walk or pan the map and `/` doesn't open the console. Settings → Controls → "Zenith 0.2.2's
keys" (saved; `--keys-defaults=old` turns it on for one run) brings back exactly 0.2.2's keys: the built-in
defaults Map on M, Next weapon on Tab and Shoot selected on C (1.1's), and of `config.ini` only the controls
you changed in Factorio, not its `; ` default lines, so the arrows walk and pan the map, `/` opens the console
and Keypad Enter gets in again. "Copy keys from Factorio" follows it, and its message says which it used.
Zenith finds `config.ini` where the install's `config-path.cfg` says (`%APPDATA%\Factorio\config` for
Steam and the installer, the install's own `config` folder for the zip, or a folder of your own), and
reads it at start, when its window comes back from another (a key changed in Factorio meanwhile is
followed; `--factorio-keys-refresh=off`: at start only) and when the switch is turned. Coming back
looks only at the file's modified time (in the few seconds after config.ini was written it also compares
the text's length and hash, as a write in the same second leaves the time as it was); Zenith looks for the install again when Settings → Factorio
install or `--factorio=` changed, or (with none found) at most once a minute. Rebinding one
slot in Zenith leaves the other following Factorio's (saved as `default`). **Copy keys from Factorio**
(Settings → Controls, issue #26) looks for the install afresh, drops the bindings changed in Zenith for
every control Factorio has (each then follows Factorio's changed key, else Factorio's default),
switches "Use the keys set in Factorio" on and shows what was copied, what wasn't and why (mouse
buttons and the wheel, controller bindings, controls Zenith has no key for) and the file it read,
keys named as Factorio names them ("`", "Page Up", "Numpad +"). Zenith's own controls (camera, views)
keep theirs; the message lists any copied key one of them also has (camera tilt's Page Up and Page
Down, and in dev builds the debug line's F4 and the debug menu's Control + F12), as both then act.

| Input | Action |
|---|---|
| WASD (or a gamepad's left stick; the arrows too with "Zenith 0.2.2's keys" on or Factorio's keys off) | Walk, relative to the camera, at any angle (the bridge steers Factorio's 8-way character to follow it). The stick walks only on a gamepad Godot recognises, once it has been seen centred: pedals, wheels and throttles are left alone |
| Right mouse (hold) | Mine what's under the cursor; a train, wagon, car, tank or spidertron under it first (issue #10: not the rail beneath), with what is inside it; an item lying on the ground (over ore, under belts and buildings) is picked up at once. While it mines the character stands, as in Factorio: walking goes on once mining stops. What is mined follows the cursor as Factorio's selection does (J26): a new target starts again from nothing, the cursor off it keeps its progress, and with the button held a walk goes on over nothing and stops on the next thing under the cursor, so walking along a line of belts with the cursor on it mines every belt in turn. Out of reach it says "Out of reach" and doesn't swing, no sound or sparks, as Factorio (issue #24; `--mine-reach-check=off`: the swing played anyway, as before) |
| Enter (or G; Keypad Enter instead of G with "Zenith 0.2.2's keys" on or Factorio's keys off) | Get into the nearest vehicle (car, tank, train, spidertron) or out of it |
| Spidertron remote (shortcut bar) | Drag: select spidertrons · Shift+drag: add · right-drag: remove · click: send them there · Shift+click: queue a waypoint. As Factorio 2.x's remote (T3): a right click sends them too and Shift+right click queues; on a car, tank, spidertron, wagon or character (yours too) they follow it; Shift on one of the queue's own waypoint marks (not the last) starts 2.1.7's patrol round it and the ones after it; on a pin's marker or arrow they go to the pin; the lines from each to its waypoints are drawn in its colour (a patrol's closing the loop). `--spider-orders=off`: a right click only takes spidertrons out of the selection, no follow, patrol or lines, as before |
| Alt + right mouse (`pin`) | Factorio's pin (QOL M3): pins the vehicle, wagon or building under the mouse, or the place (in the world or on the map); again on it (or on its marker) takes the pin away. Each pin shows Factorio's pin marker where it is and, off the screen with "Always visible" on, an arrow at the screen's edge with its distance and label; the list under the minimap looks at one (click), edits it (pencil: Pin settings, its label, always visible and preview distance; the preview itself isn't drawn) or removes it (×). A pinned vehicle or character is followed anywhere (the bridge's `pin_q`). Kept per save in `user://pins.cfg` (Factorio keeps a player's pins in the save; the bridge's character has no player of its own). A key can be bound in Settings → Controls. `--pins=off`: no pins, Alt+right click as before |
| WASD in a vehicle | W accelerate, S reverse, A/D steer (relative to the vehicle). As in Factorio, S while going forward brakes and then reverses; Settings > Interface > "Vehicle: opposite key brakes and holds" (or `--vehicle-brake-hold=on`, `=off` to force Factorio's way for one run) makes the opposite key brake a car, tank or locomotive to a stop and hold it there until let go (the client sends `h` 1 with `drive`; the mod stops it at its own speed, no creeping). Off by default; spidertrons unaffected. Settings > Controls > "Vehicle driving mode" (or `--vehicle-driving-mode=steering\|heading`, default `steering`) switches between Steering (relative to the vehicle) and Heading (pressing in a direction turns and accelerates cars and tanks toward that side of the screen, `hd` in `drive`; locomotives, remote driving included, and the spidertron keep plain steering input, as Factorio shows no heading mode for them; `--vehicle-driving-mode=steering` forces steering-only for one run) |
| F (hold) | Pick up items next to the character, lying on the ground or on belts (as Factorio's "Pick up items": everything within the character's item pickup distance, the nearest first), each flying to the character with its sound; not with Ctrl or Alt held, Ctrl+F and Alt+F being search and the personal roboport, as in Factorio |
| Space (hold) | Shoot at enemies near the character (the game picks the target) |
| Shift+Space (hold) | Shoot at the cursor (C with "Zenith 0.2.2's keys") |
| C | Switch to the next gun (or click a gun in the weapon slots left of the quickbar; Tab with "Zenith 0.2.2's keys") |
| E | Open the character window (the inventory on the left; on the right Factorio's Crafting and Logistics tabs, Logistics once the character's logistics are researched), whatever is under the mouse. With any window open, E closes it. The main inventory sorts itself as Factorio's does: whenever it changes while no window shows it, and when the window closes (not while the hand holds one of its stacks) |
| Esc | Close the open window, machine screen, map view, chooser or remote view; with none open, the Game menu (Resume, Load game, Save game, Save as, Settings, Exit; Players when others play too). With the mouse resting on something whose tooltip shows (a button, an item's slot), Esc still does this at once: Godot spends an Esc on hiding its tooltip, so Zenith sends the key again (`--esc-tooltip=old`: the first Esc only hides the tooltip, as before) |
| T | The technology screen: the research in progress and queue, the selected technology (cost, time, prerequisites) with Start research / Add to queue / Cancel, and the tree on the right. It opens on the research in progress; with none, on the technology looked at last while it is still to be researched, else the first available one, the list of technologies at its top (L9; `--research-open=last` opens on the one looked at last even when researched, as before); the tree scrolled to it. A Factoriopedia link opens it on its technology. Start research / Add to queue on a technology whose prerequisites aren't researched queues the missing ones first, in order, then it, as Factorio's screen does (L12, its tooltip names them); it is greyed when one of them is unlocked by doing its task (Factorio queues no trigger technology) or the queue's seven can't hold them all (`--research-chain=off` greys it whenever a prerequisite isn't researched, as before). Such a technology, one Start research can queue, is orange in the list, the tree, the details and the queue (Factorio's conditionally available slot; red stays for one a trigger technology is on the way to, and with `--research-chain=off` nothing is orange); `--research-orange=factorio` draws only Factorio's own orange ones, whose prerequisites are all researched or queued. A recipe among the Effects has Factorio's recipe tooltip (its ingredients, crafting time, products and Total raw, then the item's lines; nothing red), as do the Unlocks recipes on a technology's Factoriopedia page (M3; `--research-effect-tips=old`: the name and "Unlocked by this technology", as before). The screen covers the HUD, Zenith's Show in Factorio button with it, as Factorio's covers its mod buttons (M4: the gear sat on "Research queue"; every window now draws over the button, `--mod-button=over` keeps it on top as before). T, E, Esc or × closes it. A lab's window follows the research too: its box names the research in progress with its share, and after one finished with none started since says Factorio's "<name> finished. Press T." with that technology's icon and a full bar (`--lab-finished=old`: "No research in progress. Press T." as before) |
| Tab or M (M only with "Zenith 0.2.2's keys") | The map view: the charted map over the whole window (north up) with your character's arrow, the map tags and trains. Drag (left or middle mouse) or the movement keys (WASD, the arrows with "Zenith 0.2.2's keys" on or Factorio's keys off, or as rebound) move it (Shift: faster), the wheel zooms about the mouse. Right click: on a tag, edit or delete it; on a ghost, remove it; elsewhere, create a tag there (icon, name, Confirm). Double click also creates or edits a tag. Tab, M or Esc closes it (Esc closes the tag dialog first). The game keeps running underneath, and the character doesn't walk while it is open |
| Minimap (top right) | The charted map around the character (in the map view or remote view, around what that looks at), north up, with tags and trains. Click it to open the map; the wheel or its + / − buttons zoom it |
| Click a stack (inventory or machine) | Pick it up into the cursor, as in Factorio (right click: half). The cursor shows its icon and count; its slot shows Factorio's hand. Over the world, where the held building's ghost shows, the count alone is drawn by the pointer, as Factorio does (L7; `--cursor-count=old`: none there), counting down at once as you build (the builds sent and not yet gone from the inventory shown are taken off). The quickbar's count and the inventory's slots count those builds out at once too, and get them back if the game refuses one (L2; `--slot-counts=report`: they wait for the bridge's inventory report, up to half a second, as before) |
| With a stack in the cursor, click a slot | Put it there (a different item swaps, so the other stack is now in the cursor); right click drops one; click its own slot, or Q, to put it back. Left mouse in the world builds it (only stacks from the inventory) |
| Shift+click a stack | Move it between the inventory and the open machine (Ctrl+click: all of that item) |
| Click a recipe | Hand-craft one (right click: five, Shift: as many as possible). Hover for ingredients (red, as have/need, only where neither held nor hand-craftable from what is held), time, products and Total raw (red where fewer are held). An assembler's recipe chooser has the same tooltip, nothing red |
| Hover a machine's fixed slot or a recipe | Factorio 2.1.8's hover highlight: while the mouse is on an assembler's ingredient or product slot (a ghost one too), a lab's science pack slot or a hand-crafting recipe, the stacks of that item (a recipe's ingredients) in the inventory beside it are lit, steadily, until the mouse leaves (I2; `--inv-hover-highlight=off`: nothing lit, as before) |
| Crafting queue (bottom left) | Each queued craft with its count; the first fills with Factorio's orange pie. Click cancels one, right click five, Shift+click the whole entry. Longer than its row, it ends in "+N": hover it for the rest (opening upwards), click it to keep them open and cancel crafts there |
| 1 – 0 | Hold the item pinned to that quickbar slot (again: put it away): one stack of it from the inventory, the biggest, its slot marked with Factorio's hand and the cursor counting that stack, as Factorio's cursor holds one stack; building, Z, tiles and capsules use that stack up (the client names its slot, `hs`), then the next stack of the item comes into the hand (of the same quality first), Q puts it back, a click on a slot puts it down (L7; `--hand-stack=all`: the item with no stack in particular and all of it counted at the cursor, as before). With none in the inventory, a ghost cursor of what it builds. On an empty slot, Factorio 2.1.21's quick pipette (Settings → Interface → Quick pipette, on): the item hovered in a window is pinned to it; over the world the pipette runs on the entity, ghost or vehicle under the mouse, its item into the hand and onto the slot (B1; nothing for what no item builds, ore for one; `--quick-pipette=window`: only a window's hovered item, as before). The held item alone pins nothing (a click on the empty slot does) |
| Click a quickbar slot | Hold its item; with an item held, pin that item there. Right click clears the slot. Inventory items can also be dragged onto it |
| Click an empty quickbar slot holding a blueprint-library record | Pin the record there, as Factorio's quickbar holds one (a record of My blueprints, Game blueprints or a player's library, taken from the library with a click; middle click pins it too). The slot shows the record, its icons and no count; its key or a click puts that record in the cursor (again: puts it back), faded when it is gone from the library (one moved in My blueprints is still found). The mod keeps the pins (`qb_set`'s `rec`); a player's own quickbar (single-player, a taken-over player) holds the game's and the player's records itself, so Factorio's window shows them too. A blueprint from the inventory still pins its item (I3; `--quickbar-records=off`: a held record pins its item's name and none show, as before) |
| Left mouse (hold and drag) | Build the held item along the way, as Factorio drags: belts go along the held belt's line, each facing the held way, forward with it and backwards against it (J25: a line can be built from its end), nothing off the line or going back over it; R while dragging turns the line at its last belt towards the cursor and builds out to it (with Smart belt building, Settings → Interface, an obstacle or a crossing belt is jumped with undergrounds, the entrance upstream either way; with Lock belt building to straight line off, belts follow the cursor round corners instead); pipes go in a line (pipes-to-ground over obstacles), walls follow the cursor's path round corners and in any shape, a diagonal filled as a joined staircase (N5; the line lock is the belts' alone, as in Factorio; `--wall-drag=line`: along one line, as before), poles at their wire reach, anything else one footprint after another; a faster belt dragged over a line replaces it. Its ghost is green where it can go (a splitter or underground over belts, a pipe-to-ground over pipes replaces them), red where it can't (none left, beyond the 10-tile build reach, something in the way). None left counts the builds just sent that haven't left the inventory shown yet (the bridge reports the inventory up to half a second after a build), so a drag stops, and shows nothing, past what the hand holds, as Factorio places nothing then (L2; `--build-spend=off`: the inventory shown alone, as before, when a fast drag went on past it and the game took the extra buildings away again). What a build spends is judged by the bridge's own reach (the build distance plus 1.5 tiles, to the building's middle): a small building up to a tile past the cursor's reach has a red ghost and is still built, and counts (`--build-spend-reach=cursor`: by the cursor's reach, as before, when a drag begun there sent one or two too many). Holding an electric pole tints the supply areas of the poles round the cursor and its own in Factorio's blue; hovering a pole shows its own. Holding an underground belt or pipe-to-ground shows Factorio's underground connection to the piece it would join (yellow on the tiles between) and, green, the furthest its exit may go; past that the connection turns red, too far to connect; with nothing to join, the furthest tile its exit could go (J24). Over a plain run of belts (pipes) the tiles between show Factorio's underground_remove_belts instead, red-orange corner brackets and the yellow arrow (pipes without it): building it mines them (the bridge's `under_clear`), and Zenith hides them as the build is sent, back if the game keeps them (M2; `--underground-clear=off`: neither, as before; `--underground-clear-sent=off`: a drag's pair hides its run only when the game answers). Over a window the mouse only works the window: nothing behind it is hovered, built or mined. Where a click lands (J9): the cursor's point is sent rounded down to 1/256 tile, so the bridge snaps it to the grid exactly where the preview stood (Factorio's rule: an odd size on the tile's middle, an even one, a splitter across, on the nearest tile edge; real 2.1.24's own create_entity snaps the same in every direction). Cut towards zero, as before (`--build-wire=truncate`), a point less than 1/256 tile under a tile's edge or middle at negative coordinates was built one tile over; the tile brush's point too |
| Holding a blueprint, left click | Place its ghosts there (shown under the mouse first; robots build them; building the item over its ghost fills it in yourself). Ctrl+Shift+click: super-forced (trees and rocks in the way are marked). A book places its active page; Shift+mouse wheel picks the page |
| Holding a deconstruction or upgrade planner, left drag | Mark the area (Shift: cancel the marks). What it will take is highlighted in its colour while dragging |
| B | Blueprint library: My blueprints (kept by the client in `user://blueprint-library.json`), the save's Game blueprints and, when the bridge plays the save's own player, that player's library. Click takes one into the cursor, right click opens it (books open in place), drag moves it or drops it into a book, Del deletes; Import string takes a string copied from Factorio or a website; New book / planner buttons |
| Right click a blueprint, book or planner in the inventory | Its window: label, icons, description; a blueprint's components (click one to take it out), what it includes, snap to grid and absolute snapping; a book's pages; a deconstruction planner's filters, whitelist / blacklist, trees and rocks only, tile mode; an upgrade planner's from → to rows. Save writes it back; Export string copies Factorio's string |
| Ctrl+mouse wheel | The held item's quality (the qualities your force has) |
| Shift+mouse wheel while pasting | Factorio's Next / Previous clipboard (wheel up / down): the copy made after or before the one held, of the last 20 Ctrl+C / Ctrl+X made (round at the ends; B3, `--clipboard-history=off`: it zooms) |
| Shift+arrows / Ctrl+arrows holding a blueprint | Move its entities / its absolute grid a tile (only with absolute snapping, as Factorio's), written back to the blueprint; Toggle blueprint snap to grid has no key by default (B4, `--blueprint-nudge=off`: none) |
| Ctrl+Shift+left | Super-forced build: a ghost, and what stands in the way is marked for deconstruction |
| Holding tiles (stone brick, concrete, landfill, foundation...) | The brush shows at the cursor (green, red where the tile can't go, blue as ghosts with Shift). Left mouse paints, right mouse mines placed tiles back; Numpad + / - change the tile area; R turns hazard concrete |
| Holding rails | Click a rail end, or anywhere along a line to fork a new one off it, to start the rail planner there: the path of straight and curved rails to the cursor shows, click (or drag from the end) builds it and carries on from its end; ghosts where your rails run out. Alt+R (while holding rails; otherwise it gives red wire): rail layer (a ramp up, elevated rails with supports). Right click lets go |
| Holding grenades, cliff explosives, capsules | The throw range and blast show; left click throws at the cursor (hold to keep throwing). Fish heal you |
| R / Shift+R | Rotate the held item (rails by 45°), or the hovered entity: an underground belt turns with its other end, both swapping entrance and exit, as Factorio turns a pair (J23). While dragging belts it bends the line (see Left mouse). Building the same belt over a belt turns it; a faster belt (or anything that fast-replaces) replaces it |
| Left mouse with nothing held | Open the hovered building's screen (chests, assemblers, furnaces, labs, drills, boilers...) beside your inventory: its name, status (Working, No ingredients, No fuel, No power...), energy, slots and fluid boxes. E, Esc or its × closes it. With `--click-open-held` (on; `--click-open-held=off` builds on click as before), plain left-click while holding a placeable entity over a real openable building/mover also opens it unless upgrading/fast-replacing, rotating the same entity type in a new direction, reviving a matching ghost, or holding Shift/Ctrl |
| Recipe slot in an assembler's screen | Click to pick its recipe from the grid below; right click clears it. Items it was holding come back to you |
| Q | Put the held item (the cursor stack) away; with nothing held over an entity, a train, wagon or vehicle, the pipette: hold its item, turned the same way (a ghost cursor when you have none; Settings → Interface → "Pick ghost item if no items are available" off: nothing, "You have no ...") |
| Z (hold) | Drop one of the held item: into the machine or chest under the mouse, onto a belt, or on the ground |
| Shift+left click | Holding an item: build a ghost of it for robots. Holding nothing: paste the settings copied with Shift+right click (recipe, filters, requests, combinator settings) |
| Ctrl+left / Ctrl+right click an entity | Fast transfer: the held stack (half) into it, or with nothing held its output (half) into your inventory. When the held stack empties, the next stack of the item comes into the hand |
| H / V | Flip the item being built, or the entity under the mouse (machines with fluid boxes) |
| Alt | Alt-mode: recipe and filter icons over every machine in view (they come with the buildings, issue #9; an idle furnace keeps its last recipe's, J2), over each chest the kinds it holds most of, up to four (the bridge reads the chests round the focus about once a second while Alt-mode is on, J6), over machines the modules in them, over labs their science packs, over ammo turrets their ammo and over locomotives their fuel, in rows where Factorio puts them (its prototypes' icons_positioning; a beacon's only with the mouse on it; read in the same rounds, K1, K2; `--alt-ammo-fuel=off`: no ammo or fuel, as before), each machine's own icon shifted and scaled by its icon_draw_specification (`--alt-icon-spec=off`: centred at one size, as before), where icons overlap the one nearest the camera drawn in front (a north-south line of assemblers' recipes in the angled view, a lab's lower row of packs over its upper, a turret's ammo over the lab behind it; in the angled view, F6 and first person; `--alt-icon-order=old`: in the order found, a farther icon over a nearer one as before; the order kept steady while the camera only moves, so icons at one depth (a row of chests or inserters) no longer swap places and flicker while panning or running; `--alt-depth-order=old`: ordered by depth from the camera as before (the CPU path's: the icons drawn by the graphics card are always in the steady order); the icons are placed and drawn by the graphics card in the angled view and F6, sent to it only when they change, so a moving camera costs the CPU next to nothing (their pictures copied into one texture array, at most 16 new ones a frame, the rest blank for a frame or a few; never more layers than the card allows); first person, the remote view's fog and a headless run stay on the CPU; `--alt-icons=cpu`: every icon worked out and drawn on the CPU each frame as before, `--alt-icons=gpu`: the card even headless; chests' contents, machines' rows and pipes' fluids kept per chunk and built again only for a chunk that changed (a chunk built again or unloaded, one chest's or machine's row, a pipe whose fluid changed), in view the frame it changes (at most 3 ms of chunks a frame, the rest a frame later), so walking no longer rebuilds the whole map's icons several times a second; `--alt-incremental=off`: the whole map's built again as before; the card's icon instances sorted, packed and joined in C++, AltIconsNative, a turned view sorting every chunk at once with no GDScript per chunk; `--alt-native=off`: in GDScript as before), Factorio's fluid arrows on machines and pumps and a recycler's output arrow, inserters' arrows when chosen in Settings → Interface (kept between games; `--alt-cache=off`, `--alt-flat-batch-tex=off`, `--alt-arrows-opt=off`, and `--quality-marks-opt=off` restore uncached/unbatched Alt-mode and mark passes); it toggles when Alt is let go, unless Alt was held for an Alt+click |
| Alt+click | Factoriopedia's page of the thing under the mouse (in the world, or a slot or technology in a window) |
| F2 | Factoriopedia |
| L | Logistic networks: every network of the force, its robots and items |
| Ctrl+C / Ctrl+X, drag | Copy or cut an area to the clipboard; then left click pastes it (R turns it), right click puts the tool away. Ctrl+V pastes the clipboard again |
| Ctrl+Z / Ctrl+Y | Undo / redo your own building (marks it for deconstruction) and mining (puts a ghost back), blueprints placed, planner marks, pasted settings and rotations |
| Alt+B / Alt+D / Alt+U, drag | A new blueprint of the area in your inventory (its window opens) / mark the area for deconstruction (Shift: cancel) / the upgrade planner (a new one if you have none) |
| Alt+R / Alt+G / Alt+C (or the shortcut bar) | Red, green or copper wire: click an entity, then another to connect them (the same pair again disconnects them); the wire then hangs from the second, so a row is wired click by click. The hanging wire is drawn to the mouse with a ring for its reach (grey past it). Click a combinator's front (output) or back (input) half, a power switch's left or right side. Right click lets go of the wire, again puts the tool away |
| Shift+click a pole | Remove its copper cables |
| Open anything on a circuit network | Its circuit connection (enable/disable condition, read modes, set recipe / filters / stack size...) and logistic connection settings; combinators in full (decider conditions with and/or and red/green inputs, outputs; every selector mode; constant combinator sections); lamp and train stop colour, speaker, pump filter, turret priority targets, display panel messages |
| P / K | Production statistics (items, fluids, pollution, building counts; this surface or all; Factorio's graphs: click a row's box to draw it) / kill statistics, over Factorio's 8 time scales |
| ` (or / with "Zenith 0.2.2's keys" on or Factorio's keys off) | Chat (a line starting with / is a console command, run over RCON when this client started the server). Tab completes a command's name, or a player's name (the line's last word, from the game's players; several: what they share, and the names listed), as Factorio's console does (H5; `--chat-names=off`: commands only, as before) |
| Ctrl+F | Search the crafting recipes. A letter typed with the mouse over the crafting tab or the recipe chooser starts the search with it, no Ctrl+F first; W A S D, E and Q stay the game's, as do digits and keys with Ctrl or Alt, and nothing is taken while the chat or another text field has the keys or the mouse is elsewhere. Enter leaves a search field with its text kept (Factorio 2.1.7), in the item chooser too (I4; `--type-search=off`: neither, as before) |
| Shift+1 – 0, X | Show quickbar page 1–10, swap the two quickbar rows |
| Middle click an inventory slot | Filter it to its item (or the held one); again clears it |
| Shift+right / Shift+left click an empty slot | Factorio's copy-inventory-filter / paste-inventory-filter: copy the slot's filter (none too: its paste clears one), and paste it on another empty slot, of the inventory or an open cargo wagon, its quality and comparator kept (on a stack these clicks are still its transfer; not with a stack picked up). The mod keeps the copied filter (`filter_copy`, `filter_paste`) (I1; `--inv-filter-copy=off`: neither, as before) |
| Click a car or wagon | Open it: fuel, trunk, ammo, cargo; a train's window has Factorio's schedule (every wait condition, and/or), interrupts, Go to station now (a temporary stop), the whole train's cargo and fuel, and a camera above it. A train stop's: name, limit, priority, circuit settings |
| Map: zoom in past the closest zoom | Remote view there (in Factorio's angle, F6's view), on any surface the map shows: WASD moves it, Esc or M goes back to the character, and zooming back out goes to the map there. Ground no working radar, roboport (its construction area) or the character sees lies under a dark fog, with nothing moving there |
| Ctrl+F9 | Show in Factorio: bring Factorio's window to the front on the same game (or start it joined to the server the client started) |
| , / . | Turn the camera 90° |
| Middle-mouse drag | Turn the camera freely (left/right) and tilt it (up/down) |
| Page Up / Page Down | Tilt the camera |
| Mouse wheel | Zoom, towards the point under the mouse (M8: Settings → Interface → "Zoom towards the cursor where possible", Factorio 2.1.13's, on by default and read from its config.ini), which stays under the mouse as the zoom eases in: in the remote view the view's point moves there, as WASD's pan does; round the character the view leaves it by as much (at most 0.3 of the distance, so the character stays in view) and glides back onto it once the character moves. Not in first person, a ride, VR or an add-on's camera. The setting off: about the middle, the map view too. `--zoom-to-cursor=remote`: only in the remote view, the view round the character staying on it; `--zoom-to-cursor=off`: about the middle as before (the map view still about the mouse, as it always was) |
| F6 | Jump to Factorio's own view (north up, from above at Factorio's angle and default zoom); again to go back. Zooming, turning or tilting out of it gives the normal view its own projection back (Settings > Camera), and F6 snaps to Factorio's view again (L1; `--f6-leave=old`: it stayed orthographic) |
| F5 | First person: see through the character's eyes, mouse looks, aim with the crosshair; F5 again to go back. The mouse is freed while a window is open. The crosshair acts on what it is on (K7): the nearest entity its line of sight meets (each Factorio selection box raised to its model's height, standing on the hills), within 64 tiles, before the ground; only with nothing in the way does the ground under it decide. Hovering, mining, opening, rotating, Ctrl+click, Z and the wire tools take that entity; a held building goes just out from the side looked at (on a top, where the crosshair is). The bridge still refuses what is out of reach. `--fp-pick=ground` picks from the ground point as before |
| F7 | Perspective or orthographic for the view in use, switching what is on screen: in first person first person's, in the map's remote view the map's projection, elsewhere the normal view's (in Factorio's view, F6, the view goes perspective where it stands, out of Factorio's view, and F6 snaps back to it; L1); kept in Settings > Camera. `--f6-leave=old`: in Factorio's view it changed only the normal view's setting, used on leaving it |
| F1 | Show or hide the help panel (off by default): every control under the key bound to it now (rebound in Settings → Controls, or Factorio's own keys), grouped (moving and camera, fighting, building, blueprints and wires, inventory, windows, the map, Zenith's own), then each add-on's while it is on; the debug menu only in dev builds. When the window is too short for it, the mouse wheel over it scrolls it |
| F4 (dev builds) | Show or hide the debug line (tick, chunks, entities, packets, the game's UPS, FPS). Public builds give it no key by default (issue #26: many players have F4 on a Factorio control, Factoriopedia's alternative or their own); it stays in Settings → Controls (Miscellaneous, Debug line) to bind, and a key bound there is kept in either build |
| Alt+L / Alt+F / Alt+E | Personal logistic requests, the personal roboport, exoskeletons on or off (also on the shortcut bar) |
| Ctrl+= / Ctrl+- / Ctrl+0 | UI scale up, down, back to automatic |
| (unbound) | Factorio's "Play the next music track", "Play the previous music track" (up to 5 back) and "Pause/Resume music" (H4, `fx/ambience.gd`): no key by default, as in Factorio; bind them in Settings → Controls → Miscellaneous, or in Factorio itself (its config.ini's `play-next-track`, `play-previous-track`, `pause-resume-music`). The next track plays at once, the pause between left out; paused, no new track starts until pressed again. `--music-keys=off`: the keys do nothing |
| Ctrl+F12 | The debug menu (dev builds only, see "The debug menu" below) |
| Add-ons' keys | Each add-on's own, listed under it in Settings → Controls and in F1's help while it is on. The bundled Cinematic camera: F8 free camera, Shift+F8 its window, Ctrl+F8 idle mode, Alt+F8 camera mode, Ctrl+Shift+F8 record, F11 hide the interface, F12 screenshot; while its camera flies, WASD, E/Space and Q/Ctrl, = and -, O orbit, T follow, N next, V placement, K add a path point, P play the path, B letterbox |

Client command-line options go after `--` (Godot: Project → Project Settings → Run, or the
command line): `--factorio-port=34200 --port=34201 --models=/path/to/glb/folder
--factorio-data=/path/to/Factorio/data`.

**Model packs** (client/scripts/world/model_packs.gd): every model comes from a pack, each a set of
models found by file name (`<prototype-name>.glb` or `.gltf`). Three are built in
(`client/assets/models/packs/`: FUE5, Wube3DP and Placeholders, 481 models in all); the
`models` folder beside Zenith (the checkout's root, or beside Zenith.exe) holds any number more: the
files at its top ("Loose models"), each folder in it (models anywhere inside) and each `.zip` in it,
read as it is (a download's `models/Zenith.zip`, Vasillo's models, is one). A zip is unpacked once
into `user://model-packs/<zip name>-<size>-<modified>/` on a worker thread at start-up
(ModelLibrary's `ready()` says no until it is in, the join's loading screen counts it), again only
when the zip changes; a copy of a zip changed since (same name) is removed at the next start. A copy
of a zip this models folder doesn't have (another launcher's or checkout's: they share one user folder)
is kept until it has gone unused 7 days, so switching between launchers doesn't unpack 2 GB again
(about 12 s and 2 GB of writes); each start stamps the copies it uses (`<copy>.used` beside it).
`--pack-cache-keep=<days>` changes the 7; `--pack-cache-keep=0` removes them at once, as before.
`--pack-cache=<dir>` unpacks into `<dir>` instead of `user://model-packs` (the copies keyed the same way),
so test runs with fresh user folders share one copy (`tools/test_profile.py`); without it, as before.
`--models-dir=<dir>` is the models folder itself for the run, in place of the checkout's or the exe's
`models/` (a worktree's tests use the main checkout's; when a checkout's or main checkout's `models/` holds
`Zenith.zip` plus extra packs/entries, `tools/test_profile.py` isolates `Zenith.zip` into
`<main checkout>/art-src/test-profile/models-zenith/` unless `ZENITH_TEST_EXTRA_PACKS=1`, keeping `--pack-cache`
shared); without it, as before. **Copies of
Factorio's files** (`client/scripts/world/pack_check.gd`, the owner's rule): a pack holding any file
over 1 KB that is a byte-for-byte copy of one in the install's `data/` folder isn't loaded at all, its
card red in the Model packs window ("Show the files" lists them), one warning line in the log. Every
pack is checked but the Factorio pack and Wube3DP; there is no switch to turn it off. A pack's file is
compared first with the install's file at the same Factorio path (`sounds/<mod>/...`, `icons/...`, `tiles/...`, `decoratives/...`, a
`<mod>/` or `__mod__/` folder in its path), then with the install's files of the same size, by SHA-256.
The install's sizes are listed once, on the model packs' worker, into `user://pack-check/install.json`
(again when base's version, `base/info.json`'s modified time or the data folder's changes; it keeps the
hashes it took). Each pack's answer is kept in `user://pack-check/packs.json` by its id, its stamp (a
zip's size and modified time; a folder's file paths and modified times; a built-in pack's file paths and
Zenith's version) and the install's, so an unchanged pack takes its answer at start-up (about 3 ms for
the built-in packs) and a new or changed one waits, not in use and its card saying "Checking for copies
of Factorio's files…", until the worker has checked it (a first run against a full Space Age install:
about 1.3 s on the worker, FUE5 and Placeholders included). Without an install nothing is compared: the
packs load at once, the window's details saying so. Delete `user://pack-check/` to check every pack
again (a built-in pack's model edited in place in a checkout keeps its answer until then). One order decides,
the higher pack winning where two have a model of one name (settings.cfg `[model_packs]` `order` and
`off`, by id: `builtin:<folder>`, `loose`, `dir:<folder>`, `zip:<file>`): a new pack of the models
folder goes on top, on; a built-in one not saved yet goes under the folder's, so by default, from the
top (the owner's order), Default (when there is one), FUE5, Wube3DP, Placeholders. Placeholders is
always last and always on. With that order the seven models FUE5 and Wube3DP both have
(electric-mining-drill, iron-chest, small-electric-pole, steel-chest, steel-furnace, stone-furnace,
wooden-chest) are FUE5's, as all 39 were before the packs; Wube3DP's stay in their pack.
`choices` (family -> pack id) takes a model family (a prototype's model with its direction, curve, piece, shape, richness and pose variants; ModelPacks.family)
from that pack whatever the order: each variant it has, a tier it has only the base of as the base
recoloured, the variants it lacks from the order. The Model packs window
(client/scripts/menu/model_packs_window.gd: the main menu and the Esc menu; not in Settings) sets all three and applies them at
once (ModelLibrary `apply_packs`, `apply_choices`; world.gd `models_changed` builds the chunks drawing
those models again); trains, robots, creatures and inserter arms keep theirs until a restart. A
building window's Model button (model_chooser.gd) draws that one building from a pack of its own,
kept per save and unit number in `user://building_models.cfg` (building_models.gd, forgotten on the
building's `del`), or sets its family's choice; client only, no protocol change. The hover panel (entity
info) shows the pack drawing the building as a small picture at the right of its title bar (N8: the
pack's own picture as its row in the window has it; nothing for an entity no pack nor Factorio's card
draws), its tooltip "Model: <pack>" and its credit; a click opens the Model packs window on that pack
with the building's family shown. The panel holds its building while the mouse is on it, or for up to
0.6 s while the mouse heads straight for it from the building, so the picture can be reached.
`--entity-info-pack=off`: no picture, the panel follows the mouse as before. A zip that isn't one,
or one whose entries can't be read (a damaged file, or another compression than deflate), is left out
with a warning in the log. The start-up log says
`[models] N model(s) from M packs, the higher winning: <pack> (<where>, <count>), ...`, then the packs
off or being unpacked and the models a higher pack covers; the dev build's debug menu (Tests > Model
packs) lists each model's pack. `--models=<dir>` adds one more pack (a folder, searched the same way)
on top for that run, which only fills in entities no other pack has a model for; `--models-first`
lets it win over every pack. `--no-custom-models` leaves the models folder's packs out; the built-in
ones stay (`--models=` still applies).
A modeller's textured belts, curves, splitters and undergrounds show their return run: the belt
coming back under the rollers, its texture running the other way at the belt's speed, seen through
the frame between the rollers and where it rolls over a line's end pieces (client/scripts/world/belt_return.gd:
the inner side of the return the model carries, or its top run mirrored under it). Only at full
detail; not in the shadows, the levels of detail or far chunks. `--belt-return=off` draws none, as before.
The space under the top run (the return strip, the rollers) is shaded as a covered space: darker ambient, direct light and fill (the shader's belt_cover, belt_return.gd `cover`; the rails and the top run are not). `--belt-cover=off` is the look before.
The same belts' side plates are closed at their ends: Vasillo's build each plate as a box open at both
ends, and where a line ends or starts, or at a splitter's or underground's open side, the ground showed
through the hole (L3). Each small upright hole in a belt-family model (a closed loop of edges only one
triangle uses, at most 0.25 tiles, flat) gets a cap facing out, wearing the plate's material and UVs,
added to the model's arrays once as it is read (client/scripts/world/belt_caps.gd), so the levels of
detail and shadows have it too. Zenith's own, Wube's and FUE5's belts are closed: nothing is added to
them. `--belt-caps=off` leaves the holes, as before.
`--addons=<folder>[,<folder>...]` loads add-ons from those folders (an add-on's own folder or a
folder of add-ons), always on, ahead of installed ones with the same id ([ADDONS.md](ADDONS.md)); while one is
given, Ctrl+Shift+F5 (Settings → Controls, "Reload the add-ons given with --addons") reloads them from disk, as does
the Reload button on an add-on's page. `--addons-dev` puts Reload on every switched-on add-on's page.
`--addon-reload=off` brings back the old behaviour: no Reload or key, and switching an add-on off and on keeps
the code first loaded (a restart reads changes). Script errors in an add-on's files are listed on its page in
the Add-ons window (and a refused entry script says its line); `--addon-errors=off` leaves them in the log only.
An add-on's `dependencies` (other add-ons, and Factorio mods per game; [ADDONS.md](ADDONS.md#dependencies-17)) are
checked when it starts and set the order add-ons start in; `--addon-requires=off` loads them without checking, in the
order found, as before. `--camera=factorio`, `--camera=first-person` or
`--camera=<yaw>,<pitch>,<distance>[,ortho]` start in that view instead of the Camera setting's
(`--camera=0,48,14,ortho` is close to Factorio's own; a distance past Furthest zoom is kept for that run). The character's body
is the middle of the screen in every view (the angled view at any zoom and tilt, orthographic, Factorio's view), where it is
drawn: on an add-on's hills, flying in mech armour. Across the ground the camera stays on it; up and down it glides a little
(about 0.1 s at the default zoom, quicker zoomed in) so the hills' small kinks don't jolt it; a jump (another target, the
remote view left) glides over. Where a hill would come between the camera and the character it tilts up over it and eases
back after (an orthographic view stands back along its axis instead, so Factorio's view keeps its 48 degrees; issue #17).
`--camera-focus=off` puts the camera as it was before, to compare: at the feet, level over the hills, trailing a little. `--fp-pick=ground` makes first person pick what is under the point its crosshair's ray meets the ground, as before K7, instead of the entity the ray meets first. `--shot-note=old` leaves a screenshot's "Screenshot saved" note unshown when the shot was taken with the interface hidden (F11), as before L15; by default it waits and shows, with Open folder, when the interface comes back. `--screenshot=<file.png>[@seconds]` saves
the window once (default after 10 s; needs a window, which keeps the project's size and mode;
`--scale-like-full-screen` does full screen's Resolution sums with that window as the monitor, with `--fullscreen-resolution=old`: full screen no longer scales by Resolution). `--full-shot=<file.png or folder>[@seconds][,<width>x<height>]`
takes one the way the Cinematic camera's F12 does (`api.view.screenshot`: the moment held, full detail, the view's chunks, the game held for the picture), default after 10 s. `--open=<unit>` opens that entity's machine screen once
it has loaded (for screenshots and debugging). Also for screenshots: `--ui=inventory` opens the
character window at start, `--ui-sample` feeds sample recipe details (crafting tabs, ingredients)
through the hooks the mod's full UI data will use and pins a few quickbar items,
`--ui=research` opens the technology screen, `--ui-hold=<item>` picks up that item's first stack after 4 s,
`--ui-craft=<recipe>:<n>` hand-crafts after 3 s (to see the queue), `--ui-hover=<x>,<y>` keeps the mouse
there from 5 s on (tooltips, the cursor stack, the build ghost), `--ui-hover-unit=<unit>` keeps it over that entity
wherever it is drawn (its entity info), `--ui-press=<node name>` clicks that
button or slot after 7 s (popups: `SecondOperand`, `Signals`, `ChangeGroup`), `--map` opens the map view at start
(`--map-zoom=<GUI pixels per tile>`, 0.25 to 8; `--map-tag=<x>,<y>,<icon item>,<text>` adds a tag
after 3 s; `--map-edit=<x>,<y>` opens the tag dialog at that window point after 5 s), and `--ui-scale=1.25`
overrides the UI scale (by default 100% up to a 1080-line window, then in steps of 25%, like
Factorio's automatic scale: 150% at 2880x1659). `--alt-mode`, `--stats=<item|fluid|kill>`,
`--chat=<text>` and `--remote=<x>,<y>` turn on Alt-mode, open statistics (also `pollution`,
`build`), say a line, or look somewhere in remote view after 3 s. `--ui=networks` opens the logistic
networks window, `--pedia=<kind>:<name>` Factoriopedia on a page after 4 s (`item:assembling-machine-2`,
`technology:mining-productivity-3`), `--research=<technology>` selects one in the technology screen.

The inventory, crafting, quickbar, weapon slots, crafting queue, technology screen and machine
screens are drawn with Factorio's own GUI graphics, fonts and names (technology icons, status
dots, the hand, empty-slot pictures, locale files), read from your install like the item icons (`core/graphics/gui-new.png`, laid out as
`core/prototypes/style.lua` does, and `core/fonts`); nothing of the game's is copied into this
repo. Without an install they fall back to flat panels in Factorio's colours. The quickbar is kept
by the client (in Godot's `user://quickbar.cfg`) until the mod sends one.

Networks and ghosts are drawn like Factorio's: copper wires sag between the poles' insulators (red
and green circuit wires beside them), a machine with no power blinks Factorio's red lightning icon
(one tile wide; low power has no icon, as in Factorio: it only slows machines), lamps without power
stay dark, storage tanks show their level in the fluid's colour through a window on their south
side, and hovering an entity with fluid or a power problem lists it by the cursor. A machine no pole
reaches shows Factorio's unplugged icon within about a second round the camera (the bridge's
once-a-second power read there, and the tick after a pole or an electric machine is built or
removed; J5); further away it comes with the alerts' slower pass. The entity info
panel on the right (Settings → Interface → Entity tooltip on the side) shows the hovered entity as
Factorio does: its status (No power, Low power...), recipe, a crafting machine's ingredients and
products a second at its speed with its modules, beacons and productivity (J15), modules, the
beacons reaching it and their effects (a beacon: its modules and the machines it reaches), and for a powered building
Factorio's "Consumes electricity" (Max. and Min. consumption and the Electricity bar from its
buffer). Hovering a roboport draws orange lines to the roboports it is linked to; holding one
draws the links round where it would go. Ghosts are the entity in translucent blue-white; entities
marked for deconstruction get the red cross, for upgrade the green arrow. The icons come from your
install's `core/graphics` (plain coloured discs without one).

Items on belts and on the ground are drawn as cards with the item's icon, read from your Factorio install (the
client looks beside the factorio.exe set in Settings → Factorio first, then the usual Steam and
standalone locations; `--factorio-data` points it at the `data` folder otherwise). The install is
found once at start-up: after changing that setting, restart Zenith (Settings and the main menu say so). Without icons, items are small coloured blocks. The headless build
has no graphics, so it can't supply icons.

### Modded games

A modded game shows each mod's own icons, ground, decoratives, names and, for buildings Zenith
has no model of, the mod's own picture on a card facing Factorio's camera (docs/MOD-GRAPHICS-PLAN.md).
The bridge lists every prototype's graphics at the data stage and sends the list once per set of
mods (`gfx`, docs/PROTOCOL.md); the client keeps it in `user://mod-graphics/` and reads the pictures
from the mods themselves, never copying them: the server's mods folder (`server/data/mods`, which
the menu's servers use), then your own (`%APPDATA%\Factorio\mods`, `~/.factorio/mods`), then a
portable install's, or `--factorio-mods=<folder>[;<folder>...]` first. Mods may be folders or zips;
the version the game runs is picked when a folder holds several. Load game on a modded save links
your own mods folder's mods into the server's and runs Factorio's `--sync-mods` on the save, so the
server runs the save's mods at its versions, adds the mods turned on in the Mods window (unless Sync
mods with save is ticked; "Modded saves from the menu" above), then turns the bridge on; a mod missing
there (or there at another version) is named with its version, since Factorio, with no mod portal login
on the server, says only "unknown error". Their machines' pictures move while
they work (16 frames of each loop, when Settings > Graphics > Animate modded buildings is on; off by default). What
isn't drawn yet: those cards' working lights at night, and a mod that changes graphics in its own `data-final-fixes`
after the bridge's (its list is made before) shows the earlier pictures.

The ground uses Factorio's own tile pictures from the same install: `base/prototypes/tile/tiles.lua`
(and Space Age's) say which picture, variant sizes, weights and layer each tile has, and the
pictures come from `*/graphics/terrain/`. Each tile shows one of Factorio's 1x1, 2x2 or 4x4
variants, picked per position the way the game does, so fields don't look tiled; higher tiles
(by Factorio's layer order: grass over dirt over sand, floors over ground) spread over their
lower neighbours with a ragged edge like Factorio's transitions; concrete and other floors keep
crisp edges. Water uses Factorio's water pictures with deep and shallow water blending, and the
coast wanders off the tile grid with a wet rim instead of square banks. Pictures are loaded the
first time a tile type appears (the console prints `Terrain: <tile> ...`). Without an install,
or with `--plain-terrain`, the ground is the map colours with procedural detail.

### The map and the minimap

The map and minimap show what your force has charted, drawn by the mod like Factorio's map (tile
colours, then ore, trees and rocks, then buildings in their map colours; see "Map" in
docs/PROTOCOL.md). The mod sends at most 2 tiles per pixel and 4 chunks a tick, so the client asks
only for what is on screen, a 32 x 32 chunk block at a time from the middle out, asks again every
4 s (minimap) or 6 s (map view) for the same area, and skips ground it knows is uncharted except
at the edge of charted ground and in a full pass once a minute. The mod keeps a chunk's picture
for 30 s while as many entities stand in it and nothing was built, mined, rotated or destroyed there,
and (the perfbridge2 round) trusts the count itself for 20 s after it was made unless such an event
came, so a refresh of a kept chunk reads nothing but its pollution and signals; its robot dots come
from the movers' last search of the live-update area where that covers the chunk (a chunk outside it
is searched as before). A change no event tells of (a tree dying) shows within 20 s. Every 30 s, when it is idle, the
minimap also asks for the area the map view opens on, so the map opens filled in. Uncharted ground
is black, and charted ground no working radar (or the character) sees is dimmed, as on Factorio's
map. In Zenith roboports reveal too (Factorio's don't): ground whose chunk has its middle in a
roboport's construction area counts as seen, on the map, the minimap and in the 3D remote view.
The bridge's character has no player, so the mod charts around it itself while a client is
connected. While the map view is open the minimap shows what the map looks at, and in the 3D
remote view what that looks at, as in Factorio.

Over the chart, the map view draws what Factorio's map view settings switch (Factorio's grid of
icon buttons under the side menu, lit orange when on; also in Settings → Interface): tags, electric
networks (poles' supply areas and their copper wires), logistic networks (roboports' logistic and
construction areas), turret coverage, train stop names, worker robots, rail signal states, recipe
icons and pollution. Trains are drawn live in their own colours where radars see them. The mod sends them with each chunk's chart (`ov`, see
docs/PROTOCOL.md "Map"); the minimap, as Factorio's, draws none of them (only trains, train stops'
markers and tags). The logistic layer shows every roboport
on the surface, not only those on the charts loaded: the client asks the mod for the whole list
(`mrp`) every 10 s while a map or the remote view needs it. Overlapping areas read as one region,
as on Factorio's map.

**Other surfaces.** The map view's top-left panel lists the planets that have a surface and your
space platforms (Factorio's surface switcher); clicking one shows that surface's map and tags (tags
added there go on that surface). A planet's map centres on your cargo landing pad there (its middle
when there is none), a platform's on its hub. Closing the map goes back to the character's surface. Zooming in past the closest zoom on another surface opens the remote view
there: the mod streams that surface's world until the remote view ends.

**Building from the map.** Zooming in past the closest zoom goes to remote view (the camera moves,
the character stays). There, as in Factorio 2.0, whatever you place is a ghost for the robots,
blueprints and the copy / paste tools place ghosts, the deconstruction and upgrade planners mark
areas, and right-click (mining) marks the entity under the mouse for deconstruction. All of it only
on ground the force has charted ("You can't build in an uncharted area"), and on another surface
too. On a platform only what the platform can build is placed: nothing over empty space, nothing
its gravity forbids (both red in the preview). Mining by hand, picking up, shooting, dropping, fast
transfers, wires and throwing wait until you are back with the character. Buildings where radars
or roboports see open from the remote view for their settings; their items stay out of reach. Holding a module and
clicking a building or ghost asks for it (an item request, brought by robots or a platform's hub;
within reach it goes straight in), and so does clicking a module slot of a screen opened from the
remote view; right click on that slot takes the request back.

**Trains.** The side menu's Trains button, or "All trains" in a train's or stop's window, opens
Factorio's trains overview: Trains, Stations and Groups tabs, and a card for every train of the
force with a live view of it from above, its state, carriages and cargo; clicking a card looks at
the train in remote view.

**Picking stops for a schedule** (TRAIN-GAPS S3, S4, S7, S8). "+ Add station" opens Factorio's "Add
station" window: the force's stops in natural order with their icons, a name field that filters the
list (Enter or the tick takes the typed name, "No stops with this name exist." when none has it), and
the stops the train can't get to in red, or blue when only some of a name's stops can be reached (one
pathfinder search, asked as the window opens). Ctrl+click on a stop there, or on "+ Add station"
itself ("Add temporary station"), sends the train there now as a temporary stop. Clicking a record's
station opens "Change station"; the record keeps its wait conditions. A station no stop has is red
("No stops with this name exist."), as is one whose every stop is disabled. A time or inactivity wait
is Factorio's "30 s" button, which opens a slider (0 to 300 s; the box beside it takes any number).
With a locomotive's window open, Shift+click on the map or on the window's camera adds the stop there
to the schedule, and Ctrl+click sends the train to the stop there, else to the nearest rail, as a
temporary stop ("No rail nearby", "No path to destination"); a temporary stop waits 5 s, as
Factorio's. `--station-picker=off` gives back the drop-down list and plain station names,
`--wait-slider=off` the typed seconds, `--schedule-clicks=off` the map's and camera's own Shift and
Ctrl clicks.

The map's options are in the `[map]` section of `user://settings.cfg`;
`client/scripts/ui/ui_settings.gd` gives them limits and a `changed` signal
(`UiSettings.shared().set_value("map/minimap", false)`):

```
[map]
minimap=true        ; show the minimap
minimap_size=240    ; its side in Factorio GUI pixels (times the UI scale), 120 to 480
minimap_zoom=1.0    ; GUI pixels per tile, 0.25 to 4 (Shift + wheel over the minimap changes it)
minimap_tags=true   ; tags on the minimap
show_tags=true      ; the map view's switches (the map view only): show_tags, show_electric,
show_turrets=false  ; show_logistic, show_turrets, show_stops, show_robots, show_signals,
                    ; show_recipes, show_pollution (off by default)
```

The other connected players on the shown surface are drawn on the minimap and the map in their
player colours, with their names on the map (the bridge's `plp`); `--map-players=off` draws only your
own character, as before. Ctrl+Alt+left click in the world or on the map pings the place for every
player (its gps tag said in the chat), and Shift+left click while the chat is open puts the place in
the chat's line (Factorio's place-ping and place-in-chat); keys can be bound to both in Settings →
Controls. `--ping-clicks=off` gives those two clicks back to what they did before (fast transfer or
Factoriopedia, ghost building or pasting settings).

**Search, moving tags, surfaces and back / forward** (QOL-GAPS M4, M5, M6). The remote view's Search
(its title bar's button, or Ctrl+F while the map is open) is Factorio 2.0's surface-wide search: the
force's machines making a recipe whose name or product holds the text (a row per group of them, with
how many), resource patches, map tags and train stops (last). Each is outlined on the map in Factorio's
chart search yellow, the one clicked in teal (utility constants `chart_search_highlight`,
`selected_chart_search_highlight`); a click looks at it and the list stays for the next. A tag lying on
the machines found is that group's row, as in Factorio. The bridge does the finding once you stop typing
(`msearch`, a few 128-tile squares a tick under its work budget, so a big map answers after a moment;
items in chests and on belts aren't searched, as in Factorio). `--map-search=off`: the tags only, as
before. A left drag that starts on a tag moves it there (Factorio's move-tag; `tag_move`, the same tag
with its text, icon and last user); `--move-tag=off`: the drag moves the map, as before. In the remote
view Down and Up pick the next and previous surface of the Surfaces panel (Factorio's next-surface and
previous-surface, round at the ends; the map doesn't move with those keys there), and the title bar's
back and forward arrows, Alt+Left / Alt+Right and the mouse's buttons 4 and 5 go back and forward
through the places the map jumped to (another surface, a search result, an alert, the map opened), each
with the spot and zoom it was left at; all of these keys can be rebound in Settings → Controls.
`--remote-browse=off`: no surface keys, the arrows greyed, as before.

Train stop names on the map are in Factorio's colours (utility constants `chart_train_stop_*_text_color`):
white, red while the stop's circuit condition disables it, blue while it is full (as many trains on the
way as its limit); `--map-stop-colors=off` writes them all white, as before. Rail signals are drawn in
Factorio's chart signal colours (pure red, green, yellow, blue), a chain signal by its chain state (blue
while only some of its exits are free); `--map-signal-colors=off` colours every signal by its plain
signal state in the old colours, as before.
Vulcanus' demolisher territories (a light red wash with diagonal stripes, the border as red and dark
warning tape) are one mesh striped by a shader, in a layer of their own that only new territories, a
surface change or the view draw again; `--map-territory=old`: every stripe clipped and drawn one by one
inside the shade layer, as before (90-116 ms a map open on Vulcanus).

### Sound and effects

The client plays Factorio's own sounds and draws its smoke, explosions and flashes, read from your
install at runtime like the icons (`data/base/sound`, `data/core/sound`, and sprite sheets in
`data/base/graphics/entity`); nothing of the game's is copied into this repo. Working machines
near the camera hum with their prototype's `working_sound` (assemblers, furnaces, drills, boilers,
steam engines, labs, pumps, radars...; at most 12 at once, nearest and loudest first, at most 3
of the same sound), and cars and trains have engine sounds while they move. The character has
footsteps by ground (grass, sand, dirt, concrete, belts, rails, ore), mining hits (each thing's own
mining sound from its prototype: rocks' and the stone patch's stone, Space Age's plants and ice; trees
and plants wood, ore, rocks and fish Factorio's ore sound; a building has no mining sound of its own or
mining particles in Factorio, so its swing is silent and sparkless until it comes off with its mined sound,
M1; `--building-swing=ore` gives buildings the ore sound and sparks, as before; nothing swings at
something out of reach, issue #24: ore past the character's resource reach, anything else past its
reach, each plus the bridge's 1.5 tiles to the target's middle, from `cinfo`, else Factorio's 2.7 and
10; the bridge's refusal stops a swing: "Out of reach" on the held target until the character moves, "Can't mine that" on that target, "This needs a mining drill" or "a pump or drill" on every entity of that kind until the button is let go;
`--mine-reach-check=off` swings at whatever is clicked, as before), building,
rotating and mined-out sounds, gunshots, and biters call and die. Burner furnaces, boilers and
burner drills smoke while they work, steam engines steam, shots flash at the muzzle and where they
land, and things that die explode and leave a scorch mark and a burnt remnant for a while. Biters
and spitters collapse into their corpse, which lies in a blood puddle for Factorio's 15 minutes;
worms leave theirs too. Without an install the client is silent and the effects are plain soft blobs.
A spitter's or worm's acid lands on what it attacks (the bridge's `en` target), on the car or
character there as drawn now, or the target's point (a wall, a turret); `--acid-aim=old` keeps the old
guess: the client's character within 30 tiles, else a point mirrored through the shooter.
Laser and tesla turrets' beams start at the emitter on the head (the foremost faces of the head's upper half, turned with it as it aims), the game's beams too, and distractors' and destroyers' beams at the robot as drawn; `--laser-origin=old` keeps the old start (the head's foremost faces, and the game's beams over the turret's centre 1.2 tiles up).
`--combat-sound-limit=old` restores previous combat sound limits; on by default (`sfx.gd`, `fx.gd`): avoids doubled death sounds when an explosion plays its own sound, restores per-enemy `dying_sound` (`spitter-death*`, `worm-death*`, `spawner-death`) and idle call cues (`biter-call*`/`spitter-call-*`), raises voice polyphony (`Weapons 12`, `Explosions 10`, `Enemies 10`), and rate-limits un-aggregated sounds per file instead of dropping all repeats within 40 ms.
Bullet tracers (a look of ours, Factorio draws none; on by default): each gun turret, car or tank machine-gun and character pistol, SMG or shotgun shot draws a short additive streak from the muzzle to the hit in the ammo's colour (yellow, redder for piercing, greener for uranium; turrets' ammo isn't reported, so theirs are yellow), up to 4 a shotgun shell, at most one per shooter every 0.03 s and 96 at once, wider the further the camera; Settings → Graphics → *Bullet tracers* or `--bullet-tracers=off` turns them off.

Combat lights (a look of ours, brighter than Factorio at night): every gun shot lights its muzzle (one light per shooter, refreshed by each shot; turrets and vehicle guns their own, brighter and wider), every explosion lights the area by its size (bullet hits stay dark; the nuke very wide), flamethrower streams light their arc and where they land, and the fires they leave light 13-16 tiles round, merged a few tiles apart; the pool of 32 lights goes to those lighting the most of the screen (by the camera, not the character), with budgeted dual-paraboloid shadows (up to 6 active casters at once, `--combat-shadows=off` restores unshadowed combat lights). Settings → Graphics → *Combat light strength* (0 none, 100% default, up to 200%); `--combat-lights=old` keeps the older lights (only explosions with a prototype light, the 16 nearest the character) and ignores the slider.
Flamethrower streams (turret, tank, character) start at the gun's nozzle, turned with its head, and land where Factorio's stream entity is; `--flame-origin=old` places them as acid (which drew them from where they land). Their sound is Factorio's begin, looped middle and end from the nozzle, the 3 loudest guns at once; `--flame-sound=old` keeps the repeated one-shots.
Flamethrowers draw one stream a shooter (the turret, tank or character), the newest of the game's stream entities feeding it, landing at the gun's target (a turret's `shooting_target` or a vehicle gunner's aim from `ts`; else the enemy past the stream entity; else pushed out to the gun's range; the character's at its aim), in a higher arc (Factorio's flight × 1.35, at least 0.12 of the distance high); `--flame-streams=old` draws every live stream entity as its own arc to where the entity is, as low as before.

The sound pool (`sfx.gd`, on by default; `--sound-pool=old` keeps the 24 shared one-shot voices, the old category limits and the 12 loop voices): 96 one-shot voices, each category guaranteed a share (Walking 8, Effects 20, Weapons 28, Explosions 14, Enemies 14, Environment 12) and free to use idle voices beyond it; the player's own steps, gun, mining and own vehicle's engine always play; a full category takes its quietest voice (priority, then loudness as heard, fading as a sound plays out) instead of dropping a nearer sound; Factorio's `aggregation` keeps the nearest when it removes; a file still decoding plays another decoded variation or waits up to 0.3 s; the 40 ms repeat check only drops the same file at the same spot. Machine and vehicle loops: "Machine sounds at once" (default 32). Combat sounds Factorio plays that had none (`combat_sounds.gd`, `--combat-sounds-extra=off`): capsule throws, combat robots' guns and loops, the nuke and its aftershock, bullet hits on creatures and the character, biters' attack roars (the bridge's `atk`), spitters' spits, worms' attack roars, the character's heartbeat when badly hurt and the player-died sound.

Spatial 3D sound (`sfx.gd` `SPATIAL_*`, Settings > Sound "Spatial 3D sound", `[sound] spatial_audio`, **on by default**; off: Factorio's sound as before, heard from the middle of the screen; `--spatial-audio=on|off` for one run): the listener takes the camera's full turn (pitch too) at the point looked at, pulled back towards the camera as it zooms out (the camera itself in first person); loudness 1/distance past 5 tiles, faded out at 1.25x Factorio's audible distance; high frequencies above 3 kHz lose 0.3 dB a tile (at most 18 dB) and up to 5 dB more from behind (Godot's high-shelf filter); panning strength 1.6, surround speakers by Godot's speaker mode; machine and vehicle loops of moving sources glide between scans and shift pitch by Doppler (speed of sound 343 tiles a second, 0.75x-1.35x). Godot built-in only (no HRTF); no reverb by surroundings yet.

Volumes are in the `[sound]` section of `user://settings.cfg` (Settings → Sound):

```
[sound]
master=0.8      ; everything
effects=1.0     ; game effects: the five below and everything else in the world
walking=1.0     ; footsteps          environment=1.0 ; machines and vehicles
weapons=1.0     ; shots              explosions=1.0  ; explosions
enemies=1.0     ; biters
ambient=1.0     ; wind and the planet's background sounds
music=0.0       ; Factorio's soundtrack (the planet's own tracks), off by default
ui=1.0          ; window clicks
walking_on=true ; <name>_on=false mutes that slider
max_voices=32   ; machine and vehicle loops playing at once (4-64; 12 before the sound pool)
output_device="Default"
pack_sounds=true ; sounds from model packs (their sounds/ folders)
[graphics]
effects=true    ; smoke, dust, flashes, explosions
pack_tiles=true ; ground textures from model packs (their tiles/ folders)
pack_decoratives=true ; decoratives and 3D grass from model packs (their decoratives/ folders)
decor_models=true ; 3D .glb/.gltf models for raised decoratives (Placeholders + custom packs)
```

Command-line options (after `--`) override the file for that run: `--volume=0.5` (master),
`--sfx-volume=`, `--music-volume=0.3` (turns the soundtrack on), `--ui-volume=`, `--mute`,
`--max-voices=8`, `--no-fx` (no smoke or explosions), `--rocket-vfx=old` (legacy sprite-card rocket launch VFX, diagonal door slide, and no terrain hole or 3D shaft), `--pack-sounds=off` (no sounds from model
packs, as Settings → Sound's "Sounds from model packs" off, `[sound] pack_sounds`), `--pack-tiles=off`
(no ground textures from model packs, as Settings → Graphics' "Ground textures from model packs" off,
`[graphics] pack_tiles`), `--pack-tile-pbr=off` (ignore companion `-normal`/`-height`/`-roughness`
tile maps while keeping pack albedos), `--pack-decoratives=off` (no decoratives or 3D grass from model
packs, as Settings → Graphics' "Decoratives from model packs" off, `[graphics] pack_decoratives`),
`--decor-models=off` (draw 2D sprites and procedural 3D grass shaders instead of `.glb`/`.gltf` decorative models, `[graphics] decor_models`), `--mod-sounds=off`
(a mod's own sound files, its mining and repair sounds, aren't read from its folder or zip: the
defaults play, as before), `--steps=table` (the character's steps from Zenith's name table, as before 0.2.3,
instead of each tile's, rail's, resource's and plant's own `walking_sound` that the bridge sends in `steps`; no
silent tiles and no rustling plants), `--addon-sounds=off` (add-ons' `api.sound.replace` and `mute` are ignored:
Zenith's own sounds play; an add-on's own `play` still works), `--addon-weather=off` (ignores add-ons' `api.weather` sky, cloud, and surface wetness overrides), `--addon-fx=off` (ignores add-ons' `api.fx` machine plume/dust overrides), `--machine-plumes=gpu|old` (the GPU machine smoke, drill dust, muzzle smoke and fuel exhaust, `machine_plumes.gd`, on or off for the run whatever Settings > Graphics "Machine smoke & drill dust" says; that setting, `[graphics] smoke_plumes`, is off by default: the `SpriteFx` machine smoke and `BurnerFx` wisps as before; an add-on's `api.fx` style turns the plumes on while it is active), `--puddle-splashes=off` (disables vehicle puddle splashes and terrain puddle wakes). For debugging, `--sfx-log` prints every
sound started (and `step/grass replaced by <add-on>` or `muted by` when an add-on decided it) and, every
5 s, how many voices are busy, and `--fx-demo` plays the character
through a short script (walk, mine, build, rotate, shoot, then a staged explosion; `--fx-demo=space`
shoots at enemies instead) so sounds and effects can be checked without input. The UI plays
Factorio's GUI sounds through `Sfx.play_ui("gui-click")` (`client/scripts/fx/sfx.gd`).

Sounds follow Factorio's own rules, read from its prototypes (`client/scripts/fx/sound_bank.gd`):
each sound's volume, variations and pitch range; `audible_distance_modifier` and the attenuation
curve over the audible distance (40 tiles, heard from the middle of the view, quieter zoomed out);
`aggregation` (at most `max_count` of one sound at once, the rest dropped or quieter); working
sounds limited to `max_sounds_per_prototype` per kind of machine, faded in and out over the
prototype's `fade_in_ticks`/`fade_out_ticks`, with idle and activate/deactivate sounds; a limit per
category with `priority`; a limiter on the master output so nothing clips. Each planet plays its
`persistent_ambient_sounds` (ambience and wind crossfaded by zoom, the occasional distant sound)
and its own music (`client/scripts/fx/ambience.gd`). The engine's own constants (audible distance,
default curve, category limits) aren't in the data and are chosen by ear. `--fx-demo=stress` adds
ten volleys of 30 biter deaths, 8 explosions and 12 shots, to measure with `--sfx-log` (which also
prints the most voices at once, peaks per bus and sounds started over the same file).

What weapons fire is drawn from Factorio's own prototypes and sheets
(`client/scripts/fx/weapon_fx.gd`, data in `client/data/weapon_fx.json` from
`tools/weapon_fx_index.py`): each shot's muzzle flash, bullet hit and shell casing at the gun's own
rate; rockets with their smoke trail and light, shotgun pellets, cannon and artillery shells,
grenades and capsules on their arc, flamethrower streams, tesla and laser beams, the railgun's beam;
every explosion prototype's animation, scorch marks, fires with burnt patches, poison and slowdown
clouds, and each entity's dying explosion. A headless server doesn't make the explosions Factorio
marks "only when visible" (muzzle flashes, bullet hits, a rocket's explosion), so the client plays
them itself. `--weapons-demo` fires the character's three guns in turn and throws a grenade and a
poison capsule, printing what it drew; against the mock use
`tools/mock_server.py --guns shotgun,rocket-launcher,flamethrower` (the mock's version is
`tools/mock_shots.py`), against a server give the character guns first.

## Looks

Settings → Graphics → **Look** (`[graphics] look`) sets how the world is lit, tonemapped and
coloured (`client/scripts/world/looks.gd`):

- **Factorio** (the default): matched to Factorio's own picture of the same scene
  (`tools/look/factorio_reference.py`). Linear tonemapping; the sun held where Factorio's shadows
  fall (east and a little south), its shadows as dark as Factorio's; no sky reflection on the
  ground or grass (it was what washed the colours out); a fill light from the camera's side on
  models, as Factorio's sprites are lit; and Factorio's own colour lookup for each planet and time
  of day, read from the install (`core/graphics/color_luts`, `space-age/graphics/lut`; Nauvis by day
  is Factorio's identity, its darkening at night left to Zenith's light so lamps still light).
- **Classic Zenith**: the look before 0.1.3 (filmic tonemapping, the sun crossing the sky).
- Add-ons' looks (`api.shaders`, docs/ADDONS.md), such as the Cinematic shaders add-on
  (its own repo, Zenith-3D-Team/Zenith-Cinematic-Shaders), whose sun really sets: it sinks in the west with long shadows, a
  colour from the air it crosses and a blue hour after it, each planet in its own colours
  (docs/SUNRISE-SUNSET-PLAN.md). Its clouds (0.4.5) read their pattern from a texture the add-on
  colour from the air it crosses and a blue hour after it, each planet in its own colours.
  From 0.5.1 its noon sun stands in the north-west, the side Factorio's sprites are lit from, rising in the
  east and setting in the west across the north (the look's `sun_noon_yaw`), so models show the camera a lit
  side and a shaded one; Zenith's own noon sun, high behind the default view, lit every side the camera sees
  and drew the modeller's rocks flat. Its setting "Noon sun from the north-west" off gives the old sun back.
  Its clouds read their pattern from a texture the add-on
  draws once when it starts (`shaders/cloud_field.gdshader`, a 1024 x 1024 viewport of 16-bit floats,
  the pattern repeating every 1,800 tiles or so) instead of working the noise out on every pixel and
  every step of the sky's march. From 0.6.0, **Volumetric clouds** (on by default) combines that weather/type
  map with seamless `32 x 32 x 32` 3D Worley volumes inside a curved-horizon shell (`210–390` tiles) with
  sun self-shadowing, Beer-Powder scattering, silver linings, and **Cloud quality** (`Low`/`Medium`/`High`,
  18/28/40 steps); switching **Volumetric clouds** off or passing `--volumetric-clouds=off` keeps 0.5.3's
  lighter flat cloud layer.
  From 0.6.2 a lightning flash (Immersive Weather's, `api.weather` `flash`) lights the look's clouds and
  the sky behind them in proportion to their own brightness (about 2-4x on a stormy night, as the Factorio
  look's sky), capped, so a strike no longer turns the whole sky white under the look's exposure, AgX and
  film curve; the bolt itself is unchanged and the add-on's **Flash brightness** still scales it (0: none).
  `--cinematic-flash=old` keeps 0.6.1's fixed 0.75-0.8 added to every cloud.

A look's passes are drawn before anything else of their render priority (whatever the camera's
distance from the world's origin, where their quad sits). They read Godot's one copy of the screen,
taken before the transparent pass, so blended things drawn after them (smoke, ghosts, icons, and the
flat ground clutter and raised grass, which are blended) keep their own colours: under the Cinematic
look they get neither its grade nor its cloud shadows.

The Factorio look's ground has no sunset (Factorio's has none); from low down its sky shows the sun
going down, restrained, while the light stays where Factorio's shadows fall.
`--sky=<planet>@<daytime>` holds a time of day with Factorio's darkness for it, for screenshots.

`--look=<id>` uses a look for one run (`factorio`, `classic`, `cinematic-shaders/cinematic`);
`--look-file=<file.json>` adds looks from a JSON file, for trying values without an add-on.

A modeller's metallic-roughness picture's metal is drawn as paint: at 0.1 of it, the share part colours
and textures without such a picture get (`factorio_material.gdshaderinc`, the global
`f3d_look_texture_metal`), as far merged chunks already drew it. In full, metal shows only the sky's
reflection, which Zenith keeps dim and blue, so those models read dark and blue. The old drawing is kept:
`--texture-metal=full` for one run (`=paint`, or a share 0-1). The command line wins over the look's
`texture_metal` key (looks.gd, default 0.1). The menu and the model preview
draw 0.1 (project.godot). Factorio's own sprite pack has no metallic-roughness picture;
FUE5 (`tools/models/bake_fue5_pbr.py`), Wube3DP's non-rigged, non-belt models (`tools/models/bake_pbr.py --pack wube3dp`), and Placeholders' non-Zenith, non-rigged models (`tools/models/bake_pbr.py`) do (model_textures_test.gd checks all built-in packs).

Per-model shading: pack.json's `"shading_models": {"transport-belt": "factorio", "iron-ore-*": "pbr"}` (prototype
names, `*` wildcards, or `"items/<name>"` for items; `"pbr"` or `"factorio"`) sets single models over the pack's `"shading"` (model_packs.gd
`model_shading()`, read by `pbr(path)`, so the world, belt items, far chunks, inserter hands, item models, the Model
packs preview and the menu backdrop all follow). An exact name beats a pattern (the first that fits, in file order);
`<name>-<n>` variants follow their base unless named; an `items/` copy checks `"items/<name>"` before bare `<name>`. Only
the Factorio sprite pack (`builtin:factorio`) ignores it; FUE5 (`builtin:fue5`) uses `"shading": "pbr"` (`--fue5-pbr=off`
draws FUE5 Factorio's), Wube3DP (`builtin:wube3dp`) uses `"shading": "pbr"` with `"shading_models"` keeping rigged
creatures, the character, and belts on `"factorio"` (`--wube3dp-pbr=off` draws all of Wube3DP Factorio's), and
Placeholders (`builtin:placeholders`) uses `"shading": "pbr"` with `"shading_models"` keeping Zenith-covered models, their directional siblings, rigged creatures and Zenith-covered items on
`"factorio"` (`--placeholder-pbr=off` draws all of Placeholders Factorio's); `--pack-shading=factorio` still draws every model Factorio's. Rebuilt `placeholders/assembling-machine-{1,2,3}.glb` also win over Wube3DP/FUE5 by default (`--assembler-models=old` restores pack-order priority, letting Wube3DP supply `assembling-machine-1`).

Default model choices (0.3.1): a settings file without `[model_packs] choices` gets the owner's own
(`settings.gd DEFAULT_MODEL_CHOICES`): `big-biter`, `big-spitter` and `biter-spawner` from Placeholders (its rigged ones,
over Wube3DP's by the order), `lab` and `pumpjack` from FUE5, so a new player sees what the owner sees. Saved choices,
`{}` too (the Model packs window's reset saves it), stay the player's; nothing is added to them.
`--default-model-choices=off` gives a file without `choices` none, the pack order alone, as before 0.3.1.

Packs' own shading (0.2.2): a pack whose pack.json says `"shading": "pbr"` (model_packs.gd `shading()`;
Vasillo's, written by `tools/models/fix_pack.py` from `fixes/vasillo.json`'s `pack_json`) has its materials
drawn as their files say (`factorio_material.gdshaderinc` `modeller_tex`, set by model_library.gd
`_factorio` on the materials Load marks `PACK_PBR_META`): no `part_light` balance on its pictures but the
look's `texture_light` ((1, 1) by default, Cinematic too), Godot's SPECULAR 0.5, its own roughness and metal
(metal at the look's `texture_metal` share), its occlusion picture as ambient occlusion only
(the baked vertex occlusion keeping its 0.3 share of direct light), and a normal-map frame right whichever way `dFdy` runs. Its pictured items take the
same lit path (`item_pbr.gdshaderinc`, in item.gdshader and belt_lane_model.gdshader; the Model packs preview
draws the file's own material), and far chunks bake it the same way (far_chunks.gd: no part colour share,
`texture_light` baked in by the vertex's facing; a bake made under the other setting is redone when next
merged). Since pbr-standard step 2 that is every material of such a pack, not only those with a base colour
picture: one without draws its factors as the file says (pc 1, no part colours, no weathering, metal at the same
share), and is never merged into another's row (model_library.gd `Load.textured`); far chunks bake its factor the
same way. This is decided when the model loads (with packs' own shading on then; a change in Settings reaches
these when they next load). `--pbr-untextured=off` keeps 0.2.2's: only pictured materials, the rest by Zenith's
material classes. Since pbr-standard step 3 such a pack's metal is drawn in full (the look's `pbr_metal`, 1 by
default; the global `f3d_look_pbr_metal`, used in place of `texture_metal` on its materials and items) and
reflects a neutral surrounding instead of the planet's blue sky: `shaders/pbr_env.gdshaderinc` writes Godot's
`RADIANCE` (which replaces the sky's sample before its BRDF, energy compensation and specular occlusion), an
upper half of the ambient plus the look's `pbr_env` (0.45 by default) of the sun, as sky.gd and the look light
the moment, a lower half at 0.45 of it, blended over a width growing with roughness (looks.gd `pbr_env_now`, the
global `f3d_pbr_env`, linear; its alpha is the switch). The menu and the model preview reflect the Factorio
look's noon value (`Looks.PBR_ENV_REST`, project.godot). The preview's pictured items, a StandardMaterial3D,
draw their metal at the same share and reflect the preview's own sky. `--pbr-env=off` reflects the sky as before,
`--pbr-env=<0-2>` sets the sun's share for one run, `--pbr-metal=0.1` (or `=paint`) draws metal as 0.2.2 did with Settings' "As paint" (the default; 0.2.2 drew it at 1 on "Full, as before", so `=full` for those players);
`--pbr-env=off --pbr-metal=0.1 --pbr-untextured=off` together are 0.2.2's drawing of a pbr pack. Built-in packs
never write `RADIANCE`. Far chunks still draw a pbr pack's metal as paint.
Since pbr-light-balance such a pack is lit by direction, so the sun decides its light and shaded sides: its share of
the look's fill light from the camera is the look's `pbr_fill` (0.3 by default) and of the ambient `pbr_ambient` (1),
the ambient comes through Godot's `IRRADIANCE` from the sky above to 0.35 of it below, and the neutral reflection's
sun share comes from a broad lobe towards the sun (none from straight opposite) over the same sky-to-ground ambient
(`shaders/pbr_env.gdshaderinc`; the globals `f3d_pbr_light` (on, fill share, ambient share), `f3d_pbr_sky` (the
ambient, linear) and `f3d_pbr_sun` (towards the sun), looks.gd `pbr_light_now`, set each frame). On buildings,
items and belt items; far chunks keep the flat balance. Measured lit-to-shaded in the Factorio look at noon
(ui_test.gd `_pbr_light`, a window, `--pbr-light-models=<pack folder> --pbr-light-shots=<dir>`): a matte sphere
2.16 -> 4.54, the modeller's drill 1.63 -> 4.69, his rock 1.08 -> 2.90. `--pbr-light=flat` gives the flat balance
back for one run (the fill and ambient in full, the reflection the same all round); the menu and the model preview
are always flat (no sun there). In a dev build the debug menu's Lighting tab has sliders for these numbers (fill, ambient,
the reflection's k, the sun lobe 2.8, the downward ambient 0.35, the metal share, flat/directional), live, nothing saved, with Reset and
"Copy values" (prints them to the log; global `f3d_pbr_tune`, looks.gd `pbr_tune`). Below them the same tab moves, live and unsaved, SSAO and SSIL (on/off, radius, intensity, power, detail, light affect, horizon, sharpness), the contact shading's strength and rim and patch widths, the sun's energy, shadow softness and biases, and the ambient energy: each shows what the game has now (a look or a quality change still moves it) until dragged, then is kept over the look each frame (looks.gd `light_tune`) until its Reset. A pbr pack's extra light follows the sun and ambient these sliders set (looks.gd reads its globals after them): the neutral reflection's sun lobe and sky parts and the ambient by direction from the sun's and the ambient's energy and colour now, the fill (`model_fill` x `pbr_fill`) by the ambient's energy over the game's (`f3d_pbr_light.w`), so at sun 0 and ambient 0 a pbr model is black but for its emission and lamps; untouched, nothing changes. `--pbr-light-scene=off` reads them before the sliders as before (the sliders then don't reach a pbr model's extra light). The Factorio sprite pack stays `factorio` (FUE5 uses `"shading": "pbr"` or `--fue5-pbr=off`; `Wube3DP` and `Placeholders` use `"shading": "pbr"` with `"shading_models"`, or `--wube3dp-pbr=off` / `--placeholder-pbr=off` for `factorio`),
No model gets a camera fill any more (owner: every model, tree, item, belt item and far chunk lit by the scene's sun and ambient alone, so at sun 0 and ambient 0 everything is black but emission, lamps and the UI): the look's `model_fill` (the Factorio look's 1.1) is off by default. `--model-fill=on` brings the look's own back for one run (0.2.2's, faded by night), `--model-fill=<number>` puts that fill on every look, `=off` none; the Lighting tab's Camera fill slider (from 0) sets it live. Whatever fill there is follows the ambient slider (now over the game's), and the sky's own colour, haze and clouds follow the ambient slider and its sun the sun slider (planet_sky.gdshader `scene_light`; `--pbr-light-scene=off` leaves both as before).
as is a pack without the key. The old drawing everywhere:
Settings > Graphics > Advanced > Packs' own shading, Factorio's everywhere (`[graphics] pack_shading="factorio"`),
or `--pack-shading=factorio` for one run (`=pack` the other way); the command line wins over the setting.
They set the global `f3d_pack_shading` (looks.gd `apply_pack_shading`: at the app's start and whenever the
setting changes, from main.gd, game or not, so the menu's model preview follows; in a game also in `settle()`
and when the game's look goes; project.godot's default is 1).

Since lighting-fixes step 1 the scene's light is the only light: the sun, and one lighting environment that every
material takes its ambient light and reflections from (buildings of every pack, items, belts, ground, trees, water,
far chunks). It lives in the sky's cubemap: in a game both `planet_sky.gdshader` and `space_sky.gdshader` draw, in their
`AT_CUBEMAP_PASS` only, an upper half of the ambient (sky.gd's colour times the energy the look and time of day give,
linear), a lower half of the ground's albedo (look key `env_ground`, `Looks.LIGHT_ENV_GROUND` 0.25/0.23/0.19) times the
sun on flat ground plus that ambient, and a soft horizon; optionally a wide glow towards the sun (`env_glow`, none by
default). The camera still sees the planet's sky or dark space skybox as before. Godot's ambient is held on that sky
(`ambient_light_source` SKY, contribution 1, `reflected_light_source` SKY) each frame while a look is on, the look's own
values coming back when it goes; a look that asks for sky ambient (Cinematic at twilight, 0.5) gets that share of the
drawn sky in the upper half. The cubemap is 64 (32 before) and still updated a little each frame (incremental). In space
the lower half is half the ambient, and `SPACE_AMBIENT` is `0.65` by default (`--space-ambient=old` the same,
`--space-ambient=<0-4>` sets a custom scale; the lighting debug menu's "Space ambient" slider, 0-2, sets it live, 1.25 being the brighter
level Gemini proposed) and space platforms get the sky's ambient at all. Night vision's lifted
ambient reaches it (main.gd puts it again after). "pbr" packs' own `RADIANCE`/`IRRADIANCE` terms
(`pbr_env.gdshaderinc`, below) step back (global `f3d_light_env` 1); the menu and the Model packs preview keep them.
`--light-env=shader` gives 0.2.2's light for one run: a constant ambient colour, the planet's sky in reflections,
"pbr" packs' own terms, the looks' 0.2.2 ambient (`looks.gd put_light_env`, `light_env_switch`). Measured in a
window with ui_test.gd `_light_env_window` (`--light-env-models=<pack folder> --light-env-shots=<dir>`).

Since lighting-fixes step 2 the shade is lit by the scene's ambient, not per pack: a look's `ambient_energy_lit` is its
ambient multiplier by day under the lighting environment, moving to its `ambient_energy` by night (nights as before):
the Factorio look 0.7 (0.36), so flat ground is about 4-5:1 between sun and shadow as Factorio's own ground is
(measured at noon, ui_test `_light_env_window`: 6.0:1 on screen before, 3.87 with 0.8, so 0.7); Cinematic 0.9 (0.42):
5.85:1 sun to ambient in scene light (11.4 before), 8.7:1 on screen (15.6 before).
`--light-env=shader` keeps 0.2.2's ambient with 0.2.2's light.

Since lighting-fixes step 4 a look's `roughness_min` (Cinematic's 0.55) holds only built-in packs and icon-coloured
items: a "pbr" pack's surfaces and a modeller's item models keep the roughness their files give (the globals
`f3d_look_roughness_min` and `f3d_look_roughness_min_pbr`, 0; Godot's roughness limiter and Cinematic's bloom
luminance cap still damp the sparkle). `--pbr-rough=floor` puts the look's floor on them too (0.2.2's on buildings).
The sun's highlight (`light_specular`) is 0.5 in the Factorio look (0.25 before) and 1.0 in Cinematic (0.6 before);
`--sun-specular=<0-2>` sets it under every look for one run (`=0.25` with the Factorio look is 0.2.2's).

Since lighting-fixes step 5 (Cinematic shaders 0.5.2, defaults updated in 0.5.3) the Cinematic look's ambient occlusion
acts on indirect light: `ssao_light_affect` 0.15 (Zenith's own looks 0.85) and the look key `ao_direct` 0, which
scales the models' and the ground's own occlusion share on direct light (global `f3d_look_ao_direct`:
factorio_material's `AO_LIGHT_AFFECT`, terrain's `ssao_on_sunlight`; 1, as before, in every other look); radius 1.7,
intensity 2.45 and power 2.0 (1.75, 1.75 and 1.6 in 0.5.2; 1.4, 1.5 and 1.6 before), SSIL off by default as before.
The add-on's setting "Occlusion in sunlight too" (off by default) also enables occlusion in direct sunlight.

Since lighting-fixes step 6 the Model packs preview (and the in-game model chooser's) and the main menu's backdrop are
lit as a game is: the Factorio look at noon on Nauvis (`looks.gd noon_rig`: sky.gd's noon sun and ambient times the
look's, its held sun, ambient_energy_lit and tint, the lighting environment drawn into the sky's cubemap for ambient and
reflections, linear tonemapping at 0.9, the sun highlight 0.5; `put_noon_rig`), and with no game on the globals
`f3d_light_env` 1 and `f3d_look_ground_specular` the look's (`put_idle_globals`), and the look's fill light (step 3,
`put_noon_fill`) from the camera's side. The preview's corner's lamp button gives the studio light before (a key from the upper left, a fill, a grey sky in
reflections, filmic) while the window is open; `--preview-light=studio` makes that the default for the preview and gives
the menu's backdrop its late-afternoon light (filmic, colour ambient) as before.

Since lighting-fixes step 3 the Factorio look has a fill light (look key `fill_light`, 0.35): a second DirectionalLight3D
(`looks.gd fill_light`, made in `attach`) with no shadow, the sun's colour, a low highlight (0.25), from behind the
camera 35 degrees up and 20 to its right (it follows the camera's turn), faded out by night, none in space, on
everything but the ground: terrain and water, flat decoratives and their grass are on `Visuals.GROUND_LAYER`
(render layer 17), which its cull mask leaves out, so the ground's light and shadows stay the sun's and the ambient's
while what stands on it has its shaded fronts lifted, as Factorio's sprites are rendered with a fill. Other looks have
none. `--fill-light=off` gives the look without it (the light before), `--fill-light=<0-4>` that energy under every
look. The camera fill on model materials (`model_fill`, `--model-fill`) is unchanged and still off by default.
Measured in a window (ui_test `_light_env_window`, Nauvis noon): flat ground 4.43:1 lit to shadow with or without it
(the ground's light unchanged to 4 digits); the built-in assembler 7.59:1 without, 4.10 with 0.35 (3.51 with 0.5);
Vasillo's drill 3.32, 2.69; iron ore 4.61, 2.65.

The standard PBR reference set: `tools/models/make_pbr_reference.py` writes `client/tests/fixtures/pbr_ref/`
(39 one-tile spheres, plates and a tube, one glTF material input each: metal and roughness as factors and as
pictures, a tinted base colour, normal maps, occlusion at two strengths, emission, alpha, samplers, a texture
transform, a second UV set, vertex colours; a `.gdignore` keeps them out of Godot's import). model_textures_test.gd
`_pbr_reference` loads each as a "pbr" pack's model and checks the shader parameters it sets, and pins what Godot's
glTF reader does (no occlusion strength; a texture transform read for the base colour only). In a window,
two ui_test.gd sections (`-- --pbr-ref-shots=<dir>` saves the pictures): `--only=_pbr_look`, metal against paint
spheres in the Factorio look, which prints the parity k ("parity k"), and `--only=_pbr_reference`, the strict
pass, which draws each file by Zenith and by Godot's own StandardMaterial3D at the same place (fill 0, metal in
full, the neutral reflection off; mean within 2%, no block over 5% apart, the known differences listed in
`PBR_REF_DIFFERS`); `-- --pbr-ref-rows=alpha_mask,normal_east` draws only those rows. Godot's side is given the
MikkTSpace tangents glTF asks for (Godot's runtime glTF reader leaves a file without tangents with one fallback
tangent, so its normal maps leant the same way whichever way the UVs ran; headless, `_pbr_reference` checks that).
Each section takes about 6 frames a picture after 30 to settle, and prints its time and frame rate.

A "pbr" pack's cut-out material (glTF MASK, Blender's Alpha Clip) that its file marks single-sided (doubleSided
false, Backface Culling on in Blender) drops its back faces and their shadows, as Godot's own material does
(`clip_one_side` in `factorio_material.gdshaderinc`); a double-sided one, and every other pack's cut-outs, draw
both sides as before. `--pack-shading=factorio` turns it off with the rest of packs' own shading.

A pack whose belt is narrower than Factorio's can say how far in its items ride: pack.json `"belt_lane_offset"`
(tiles from the belt's centre line; absent: Factorio's 0.234; never wider than that). Items on belts that pack's
belt model draws are drawn on lanes moved in to it, each lane towards the centre line (straights, curves,
undergrounds, splitters, the packed lanes, the far lanes' icons);
the belt simulation's positions are untouched. Vasillo's belts say 0.21 (rails 0.375 out, a plate turned 0.35 rad
reaches 0.16 sideways). `--belt-lane-offset=<tiles>` overrides the pack for one run.
Round a curve such a lane is longer (inner) or shorter (outer) than the game's, so items there are drawn eased to
its real length (`--belt-curve-speed`, below): they keep the straight belts' speed at the curve's ends.
`"belt_item_height"` is the height of the belt surface the items rest on (absent: the belt model's top plus 0.02, 0.03
for the far lanes); an item model's lowest point sits on it. Vasillo's belt surface tops out at 0.25 on every
belt, curve, underground and splitter. `--belt-item-height=<tiles>` overrides the pack for one run.

The character's flashlight at night (avatar.gd) is Factorio's cone: its own picture
(`core/graphics/light-cone.png` from the install, or one drawn to its measure without one), 25 tiles
long from a tile ahead of the character, fading out, landed on the ground through a spot light 10
tiles over the character. Nothing casts that spot's shadow (its shadow stays on only because Godot
projects a spot's picture through the shadow's matrix), so buildings don't stop the beam, as none
stops Factorio's light, and its shadow pass draws nothing. In first person it turns to where the
crosshair looks, whichever way the body faces. `--flashlight=old` brings back 0.2.1's: a spot 3
tiles up whose shadows the buildings cast, so its beam ended at the next building. The Compatibility
renderer, which draws no projected pictures, always has the old one.

The belt step-up (avatar.gd, owner: "doesn't move camera or actual player position, just a visual
thing"): standing on a belt, underground belt, splitter, loader or linked belt (the belt family of
Factorio's walk-over types, stand_height.gd's BELTS), the character's body is drawn on its top (the
model's, else its placeholder's: 0.15 tiles for a belt), at most 0.3 tiles up (avatar.gd STAND_MAX: a
splitter's or a tall loader frame's top isn't stood on); pipes-to-ground, heat pipes and rails are walked
past at ground level. Eased up in about 0.1 s and down a touch
slower. Drawn only: `position`, reach and every command stay the game's, and the camera never follows
it (the first-person eye and the angled view's centre follow only add-on lifts set with `camera`).
The body, shadow, lantern, health bar, muzzle, flames and step sound follow it. The stand height is
looked up only when the drawn position moves (at most once a frame), never standing still.
**Graphics → Step onto belts** (on) turns it off; `--belt-step=off` turns it off for a run whatever the
setting says.

Add-ons' camera modifiers (add-on API 1.7, `api.camera.set_modifier`: a bob, sway, shake or FOV kick,
summed and capped, drawn on the angled view, Factorio's view and first person only; walking, reach and
picks' range never follow them) are off for a run with `--camera-modifiers=off`: the camera as without
any. An add-on's `take({"input": false, "aim": "center"})` aims building, mining and the hover at the
middle of the screen, as first person does.

A lit lamp's light (lamp_lights.gd) reaches 18 tiles with a soft fall-off (Godot's omni attenuation
0.42), while the 2D HDR lightmap extends the ground light pool out to 22 tiles (near lamps get an
outer ground-spread splat beyond the 3D light's grazing fall-off so flat terrain lights smoothly
wide as Factorio's 40-tile lamp pool); a coloured lamp's reaches 10.3 (`OmniLight3D`) / 12
(lightmap). `--lamp-radius=old` brings back the old reach (range 7, attenuation 1). Detailed 3D
`OmniLight3D` lamps (64 / 128 / 224 at Level of detail Low / Medium / High) and furnace, boiler and
lab fire/glow lights (`working_glow.gd`, 16 / 32 / 48) scale their reach with
`far_chunks.detail_distance()` and prioritize lights inside the camera frustum. Beyond the detailed
zone, **Settings > Graphics > Far lamp lighting** (on by default) splats remaining lamps and glows —
including distant powered lamps carried as lightweight snapshot hints (`extra.lp`/`extra.lc`) out to
View distance — into a 512x512 HDR 2D lightmap (`f3d_lamp_light`) sampled directly by terrain,
buildings, far merged chunks, trees, water, decoratives, and Distant Horizon LODs with smooth
cross-fading across the LOD boundary; `--far-lights=old` restores the fixed 48-light behaviour with no
lightmap.

Rail signals and chain signals (`signal_lights.gd`) also draw soft additive camera-facing glow beacons
(`signal_glow.gdshader`) and
2D lightmap splats in green / yellow / red / blue (from live `st` or snapshot `extra.sg` past
`focus.r`) under **Far lamp lighting**; pooled `OmniLight3D`s (16 / 32 / 64 at Low / Medium / High) are off by default (`--signal-omni-lights=on` restores them), and `--signal-lights=off` disables rail signal distance glows
and lights.

Cars, tanks and spidertrons have their own headlights (vehicle_lights.gd), Factorio's oriented
`light`s from base's prototypes: the car two cones 0.6 tiles either side and 14 ahead in a warm
yellow, the tank two 0.1 either side, a little splayed and brighter, the spidertron four of different
sizes and splays and a round light. Each is the flashlight's cone, scaled to its size and placed
where Factorio shifts it, so a car's two overlap into a beam about twice as bright and a little wider
than the character's. They shine at night (above darkness 0.3) on the vehicle the character drives
or rides in (the bridge doesn't say who drives the others), and meanwhile the character's lantern
and flashlight are out, as Factorio draws nothing of a character in a vehicle. `--vehicle-lights=off`
puts back the old way: no vehicle lights, the character's flashlight shining out of the vehicle.
Vehicles others drive light too: a car, tank or spidertron that has moved in the last 30 seconds has
a driver, so its cones shine as ours do (at most 6 besides ours; no shadow-casting lights), and each
lamp shows a glare, an unshaded card at the lens that is bright looking into the lamp and only a small
lit spot from the side, so a vehicle driving at the camera at night reads by its lamps.
`--headlight-glare=off`: as before, only the vehicle the character is in lights, no glare.
`--headlight-storm=off`: the lamps go by the game's darkness alone; by default a weather that dims the sun
(a thunderstorm's `sun_energy_scale` 0.4) also lights them, as the screen looks like night (e.g. dusk in a storm).
`--vehicle-anim=old` disables enhanced car/tank chassis suspension and engine rumble, front fender
steering (`anim_steer_front`), the car's spinning engine fan (`anim_engine_fan`), emissive
headlight meshes (`anim_headlight`), closed-loop 32-cleat caterpillar tracks with differential pivot
turning (`anim_tread_l`/`anim_tread_r`), independent gun barrel/coax recoil + cannon hull kick, and
vehicle exhaust/dust particles, keeping only basic wheel rolling and the old linear tread slide.
`--vehicle-tracks=off` disables persistent ground tread tracks (ribbed caterpillar cleats for tanks,
chevron tire treads for cars) and GPU-simulated ballistic dirt/mud clods and churning dust plumes
kicked up by moving or pivoting vehicles.

`python tools/look/factorio_reference.py [--looks factorio,classic]` makes a map, has a Factorio
window save its picture of a small scene at noon, takes Zenith's of the same place in Factorio's
view (F6) once per look on a headless server with the bridge (Zenith's default settings), and
compares the ground's colour, saturation and contrast (git-ignored `art-src/look/`). It adds and
removes a `steam_appid.txt` beside factorio.exe for the run, as `hybrid_cost.py` does.

## Decoratives

Grass, flowers, small rocks and decals lie on the ground as in Factorio, with the pictures from
your install (which picture each has is in `client/data/decoratives.json`, written by
`tools/decor_index.py` from `factorio --dump-data`; CI regenerates it and prints it when it
differs). Gleba's plants, corals and icebergs (Factorio's "object" layer) stand up as cards.
Settings → Graphics → Decoratives turns them off (`[graphics] decoratives=false`; the client then
stops asking for them, `dc` in the hello), and Decorative density draws a share of them (the
same ones each time). They are drawn round the character (or the remote view's point) out to
Decorative distance (64 to 320 tiles, default 192): all of them to 80 tiles, then half, then a
quarter past 136. The bridge sends a chunk's decoratives again when a tile is placed or mined in
it or something is built there; ones another mod's script removes stay drawn until the chunk's
next refresh.

Settings → Graphics → 3D grass raises grass and low plants near the character (off in the Low
preset): the same pictures on a small grid, tufts arching from their root and bushes rising where
the picture is thick, no shadows of their own, the flat picture left under them as their shadow.
Carpets (the wide patches of short blades most of a Nauvis meadow is) stand up as clumps of blades:
crossed cards, each a half-tile piece of the patch's own picture where it has plant, about half a
tile tall, cut out with alpha to coverage, bent by gusts from a drifting noise texture; further from
the character fewer stand. From Factorio's angle they cover what the picture shows; they fade back
into the flat picture over the range's last 10 tiles and as the camera zooms out. A chunk raises at
most 106,496 triangles' worth, tufts and bushes first and carpets from what is left: a real Nauvis
meadow (600 to 1,400 decoratives a chunk) raises nearly all of them. `-- --grass-stats` prints what it takes every
5 seconds, with the frame's GPU time and triangles.

When the camera isn't Zenith's own view round the character (an add-on's camera such as the
Cinematic camera's F8, first person, the remote view), the camera drawing leads instead
(client/scripts/world/view_priority.gd): 3D grass is centred half its range ahead of the nearest
ground the camera sees, gliding as the camera turns and fading down and up again across a jump
longer than the range; and Items in 3D's cap counts only the belt items in the camera's view (3
tiles' margin at its edges), nearest the camera first, the rest drawn as icons (both records paths,
GDScript and BeltDrawNative; the lattice's packed lanes are icons under any cap, as before). The bridge's
square of belt items already follows an add-on's shot (its focus), so nothing more is asked for.

## Trees and rocks

Nauvis's trees grow in Factorio's variations (`client/scripts/world/nature_looks.gd`, from
`client/data/nature_looks.json`, which `tools/models/nature/tree_looks.py` measures from the
sprites in your install): each tree picks one of its prototype's 8 to 12 pictures by Factorio's own
weights, by where it stands, and its model is scaled to that picture's height and width (the young
ones about 70% of the tallest), or, for the two fallen ones six types have (about 1 tree in 87),
laid on the ground at the picture's length. Each tree takes one of its prototype's leaf colours,
as Factorio tints its trees. Rocks take the size of one of their 16 to 20 pictures. The bridge
doesn't send which picture Factorio drew, so a given tree may differ from Factorio's; the mix is the
same.

With a Factorio install, the leaf cards wear patches of the tree's own leaves picture (a 4 x 4
atlas made on a worker thread, about 60 ms a tree type), its leaves' light and shade over the
model's own lighting; bark and rock take the grain of their own pictures, read along the three
axes in the model's space (one 64 x 64 layer each in a texture array, `f3d_nature_grain`). Without
an install the shader cuts its own leaves and the materials stay plain, as before.

Switches (client, after `--`): `--nature-looks=off` (one shape and colour per prototype, +-10%, no
grain or atlas, as before), `--leaf-atlas=off` (the shader's own leaves), `--nature-grain=off`.
`python tools/models/nature/raster.py out.png tree-05:atlas big-rock:atlas` draws a model beside its
sprite from Factorio's camera in plain Python (no Blender, no window; `NAME@k` places a variation
as the client does), for looking at shape and colour; the client's own look needs a screenshot.

## Creatures' skins

Enemies wear Factorio's colours from their sprites (`tools/models/creature_skin.py`,
`tools/models/space_skin.py`, `client/scripts/world/creature_models.gd`). Worms, Nauvis's spawners and
Gleba's wriggler keep Factorio's one mask layer per vertex, which each tier's tint colours; where the
mask doesn't reach (a worm's head and mouth, a spawner's egg sacs, much of a dead worm) the skin tool
writes white, which the shader reads as no mask, so those parts keep the sprite's own colour. Factorio
draws no glow on its enemies: a demolisher's lava is painted bright in its sprite, so its model's lava
shines by its own colour, 0.4 of it (`PAINT_GLOW`): about the sprite's brightness by day, not dark on
its shaded side; the crust over it doesn't glow. `--creature-glow=old` (client, after `--`) brings back
0.2.1's look: the unmasked parts in the tier's colour four times over (lime, cyan, red on worms, red and
orange spots on spawners) and the lava at its model's 2.5 times red. Organic creature surfaces (chitin and flesh)
also carry procedural 3D micro-bump, roughness breakup, and damp-organic rain wetness without roof puddles or
ripples (`factorio_material.gdshaderinc`, `weather_surface.gdshaderinc`); `--organic-surface=old` disables those.

## Chunk streaming: the view's direction, the area cache

(I18, owner: "direction based chunk culling and faster stream in time; maybe we cache everything in an
area".) Not run in a window or measured yet: only the mod, mock and protocol tests ran.

- **Direction.** The client works out the view's direction (where the camera looks on the ground,
  turned towards where the character moves; none looking straight down, as in Factorio's own view) in
  eight steps, and asks for the chunks of its square in that order: a chunk behind the view counts as
  further away, straight behind as twice its distance (world.gd `prio_order`). The bridge orders its
  queue the same way (`sub` `f`), and the client builds dirty chunks and meshes ground in that order,
  hidden chunks last. A screenshot's cover keeps its own order (no direction while it loads).
- **Hidden behind the camera** (client/scripts/world/behind_cull.gd): chunks of the square outside the
  camera's view laid on the ground (grown by 64 tiles, more at the far end), outside the ground whose
  shadows can fall into the view, and more than two chunks from the character are hidden, their nodes
  kept as they are: turning back shows them again the same frame, nothing rebuilt. Off in the remote
  view, while chunks are held, while a screenshot loads, under full detail, in VR, and while another
  camera draws the world (a train's view, the train overview, an add-on's screenshot view).
  `-- --no-behind-cull` turns it off; `-- --tight-cull=off` restores legacy view/shadow/item culling bounds instead of the tight ground-slab frustum culling; `-- --behind-cull-hide=all` hides every off-view chunk in the same
  frame instead of slicing off-view hides across frames (`HIDE_PER_FRAME`); `-- --behind-cull-show-slice=off` shows all newly in-view chunks and emits visibility signals in one frame instead of keeping a 3-chunk collar immediate while slicing far reveals.
- **Faster.** The bridge starts up to 4 chunk snapshots a tick (the Chunk snapshots per tick setting
  is the least) while the work budget has room; each further one only while its slices fit the
  chunks' share of the tick, so the UPS governor's budget still bounds it. Moving, the client asks
  for 12 chunks at a time (8 before) and asks for more once half of them are drawn, not only every
  0.15 s.
- **The area cache.** Chunks that leave the square stay built and drawn, as they last were (the bridge
  no longer updates them), up to 4 chunks past it, at most 600 (fewer at long view distances, under
  the same total as held chunks), the least recently left going first and those hidden behind the
  camera before those in view. The bridge tells the client (hello `lv`, message `kept`) the change and
  entity counts each chunk had when it left, if nothing changed there since; walking back, such a chunk
  is asked for at once with those counts and stays drawn, and the bridge's `same` needs nothing rebuilt.
  Further out the cache of chunks' messages (1,500 chunks, now also at most about 192 MB, least
  recently used first) answers as before; a chunk that got changes (`add`, `del`, `upd`, `tiles`)
  while it was in view is no longer offered from its old messages (the bridge would refuse them), but
  is confirmed by `kept` when nothing changed.
- **Letting go after a screenshot** (L14). A shot zoomed far out (F12, `api.view.screenshot`,
  `--full-shot`) loads every chunk its camera sees, thousands; when it ends the view's own subscription
  goes out at the next step and the rest are let go. An unloaded chunk is now hidden first, farthest from
  the focus first, as many a frame as the unload slice (frame_budget.gd `unload`, 1.5 ms) holds, and its
  records and nodes go after it as before; before, each stayed drawn until its records had gone, 2-3
  chunks a frame, so the renderer kept drawing thousands of chunks at full detail for half a minute.
  Their clutter (decoratives.gd's sweep every 2 s) is dropped and freed 1 ms a frame each, hidden as it is
  dropped; the sweep's one frame had dropped 4,000 chunks' (30 ms) and queued their 32,000 nodes to be
  freed together (95-100 ms). `-- --unload-hide=off` keeps the chunks drawn until their records have gone
  and drops the clutter in the sweep's frame, as before. And Hold the game at
  60 UPS takes no step while full detail is on (the shot's slow ticks, the bridge in photo mode and the
  game held for the picture, had taken its whole ladder, FPS limit 45 and view distance 5 included, which
  came into force the moment the shot ended and came back a step every 5 s); it judges afresh 10 s after.
  `-- --governor-full-detail=judge` judges the shot's ticks as before. The bridge side was already spread:
  the chunks dropped are noted and told as `kept` 16 a tick (world.lua `kept_step`; the mock does the
  same now, where it counted all 4,000 at once and stalled past the client's timeout).
  `--stutter-probe=<out.json>@shot` measures it (below): headless against the mock's `--busy` base, a
  4,708-chunk shot letting go of about 4,300, the 10 s after it went from 447 frames (45 FPS under the
  governor's limit for 16 s; 40 over 33 ms, 1 over 50 ms, the worst 117 ms) to 601 (6 over 33 ms, 1 over 50,
  the worst 53 ms), and the chunks let go were all hidden 0.3 s after it instead of 28 s.

- **Chunk draw lists kept** (`--collect-cache`, on by default; perf-rd-world task 2). A chunk's build keeps
  what its records' pass made (chunk_view.gd `DrawLists`: models' transforms, parts, cards, boxes, rings,
  belts, both what a far merge draws and what it leaves out). A build for the chunk's view alone (far
  <-> near swap, belt stand-ins ready: world.gd `redraw_view`) uses them while nothing they were made from
  changed (the chunk's `draw_rev`, its records, `ModelLibrary.generation`, the pictures' generation, LOD
  quality, the cliff wall and pipeline warm-up switches, and the machine states it read); any other
  rebuild (`_dirty[c] = true`, `redraw`) walks the records again. The far merge's gather reads the same
  lists (far_chunks.gd `fill_from_lists`) and only goes record by record for what they can't hold
  (cargo, belt ends, remnants, ore, placeholders), taking a record's model from the near build's cache.
  Replay bench (`python tools/bench/world_stream.py`, headless, the mock's busy base, 25,700 entities):
  a build for the view alone 7.3 -> 0.33 µs an entity, the far gather 17.6 -> 0.40, a far chunk's first
  build and gather together 27.6 -> 27.4; a near chunk's first build 23.8 -> 27.6 and a build for a change
  7.1 -> 9.4 (it now also notes what the merge would draw); every hash equal both ways.
  `--collect-cache=off`: every build walks its records and the gather reads each record, as before.
- **Far gather off the main thread** (`--far-gather`, `job` by default; walk-stutter task 6a). The far
  gather's loop over the kept lists (every model's transforms, and each resting part again at each of them:
  57,600 part instances on the mock's busy base) is done in C++ (`FarGatherNative`) as a job on the job pool's
  FAR lane (`--job-pool`), its input the lists' own transform arrays (a complete `DrawLists` is never changed)
  and the models as ids; the slow records (belt ends, cargo, remnants...) are read on the main thread meanwhile
  and the job's groups put in before theirs under `far_collect` (a job still queued behind longer far jobs runs
  on the main thread then, a few µs); far chunks' bakes and merges go to the job pool too, where the render
  thread's wait can't pick them up. Same groups in the same order, so the same merged meshes
  (`tests/far_gather_job_test.gd`, byte for byte). Headless, the busy base's 86 chunks: the gather's main thread
  24.7 -> 5.5 ms a pass, `_collect` 25.7 -> 8.7 ms, merges a second 218 -> 225. `--far-gather=native`: the
  same C++ on the main thread (bakes and merges on the job pool); `--far-gather=main` (or `off`, `old`): the GDScript
  loop and WorkerThreadPool, as before. With fewer than two job threads (a 4-core PC, a small `--worker-threads`)
  bakes and merges stay on WorkerThreadPool in every mode, so a model read the view waits for never queues behind a
  long bake.
- **Far merges kept, as Distant Horizon keeps its regions** (`--far-merge-cache`, `memory` by default (`disk` adds the disk cache, not yet shown to save main-thread time); walk-stutter
  task 8, `far_merge_cache.gd`). A chunk coming near keeps its merged mesh (the node goes, the mesh stays in an
  LRU); going far again with nothing in it changed (the same chunk, `content_rev`, `draw_rev` and tier) it shows
  that mesh with no gather, bake or merge. A chunk gathered again whose merge would come out the same (an MD5 of
  its baked models' arrays, their places and kinds: the key) takes the kept mesh, or reads its arrays from
  `user://far-merge-cache/<save>/s<surface>-<proto hash>/<cx>_<cy>_<key>.zfm` (Zstd, the body's MD5 checked) on
  the job pool's FAR lane; a file that fails its checks is removed and the chunk merged afresh. A merge that met a
  model not ready yet is never kept. Pack choices (layout), the quality preset, packs' shading, far trees, the
  prototypes or the far settings changing empty the memory. Caps: `--far-merge-cache-mb=<n>` (192) and
  `--far-merge-cache-count=<n>` (1024) in memory, least recently used first; `--far-merge-disk-mb=<n>` (512),
  oldest files removed when the folder is first listed. `--far-merge-cache=memory`: memory only; `off`: as before
  (merged meshes let go, every far chunk merged again). Headless, the mock's busy base (14 chunks) near and far
  again: 14 merges and ~8 ms main thread a pass -> 0 merges and ~0.6 ms (`tests/far_merge_cache_test.gd`).
- **Records resolved once, native chunk collect** (`--resolve-memo`, `--native-collect`, both on by default;
  perf-rd-world task 4). `--resolve-memo`: a record's model, its readiness and its moving parts come from one
  model_library.gd `resolve_entity` call (one `entity_models()` instead of three, kept per `generation` by the
  model names; only a ready answer is kept), used by the chunk build and the far gather; the record cache also
  keeps the record's contact rings (world.gd `Rec.cache_rings`), so a build for a change appends them instead of
  working them out again. `--native-collect`: with `--collect-cache` on, the records the record cache holds are
  walked in C++ (`ChunkBuildNative.collect_rows`, 512 at a time, the clock checked between) and the rest
  (first builds, cliffs, remnants, ores, cargo, wet drills, covers, belt ends, open underground pipes, a model
  not yet known warm) by GDScript (chunk_view.gd `_walk_rec`) as before; the lists hold the same, only the order
  of a model's instances differs (each still with its own record). `--resolve-memo=off`: the three calls and the
  rings worked out each build, as before (with `--native-collect` on, the records it walks still append their
  kept rings: the same rings, so both switches off for the old path in full); `--native-collect=off` (or a DLL without the method): every record in
  GDScript. Test: `tests/chunk_build_native_test.gd` (collect_rows against `_walk_rec` on random records).
- **A chunk's first build from shape templates** (`--walk-shape`, on by default; perf-w4-walk). With
  `--native-collect` on, a record the record cache doesn't hold yet (a chunk coming into view) no longer always
  goes to `_walk_rec`: a table of shape key -> template (chunk_view.gd `_shapes`) is filled where `_walk_rec`
  fills the record cache, and `ChunkBuildNative.collect_rows` makes such a record's row from it: the transform
  in `ModelLibrary.placed`'s order (bit-equal), the contact rings moved from the template's origin (within float
  rounding), the record cache written as `_walk_rec` writes it. The key (`ChunkBuildNative.shape_key`) packs the
  prototype id, direction, `s`, `u`, `pc`, `pw`, `wc`, `wg`, `el` and the variant the record's `zv` seed picks;
  a record with any other extra key except those known not to change the model (`q`, `w`, `r`, `g`, `d`, `up`,
  `n`, `ai`, `fa`, `fc`, `lp`, `lc`, `sg`), its own pack (`zmp`), a painted train stop, trees, rocks, ores and
  what `--native-collect` already leaves to GDScript still go to `_walk_rec`. The table is emptied when
  `ModelLibrary.generation`, the prototypes or `ModelPacks.version` (or the packs' readiness) change.
  `--walk-shape=off` (or a DLL without `shape_key`): every first build resolved by `_walk_rec`, as before.
  Test: `tests/chunk_build_native_test.gd` (first walk with shapes against `_walk_rec`).
- **A chunk's records' pass on a job thread** (`--build-walk-worker=on`, off by default: streaming drained 5-9 frames later in `chunk_in_bench`; walk-t5, walk-t5b). With
  `--native-collect` on and a DLL with `ChunkWalkNative`, a chunk's first build (coming into view) of 64 or more
  records (not a live edit's, at most 8 at once; later builds read cached rows, as cheap on the main thread) no longer runs `collect_rows` on the main thread: `ChunkWalkNative.snapshot` reads each record once
  there (what collect_rows reads, its prototype row, `FarChunks.merges`, the working state, its cached row or shape
  template) and marks shape hits `cache_gen = -2`; `run` on a JobPool thread (lane NEAR) moves the templates into
  place and makes the record caches' rows and `[rec, type]` pairs; the build waits for it without a frame's build
  budget (chunk_view.gd `walk_waiting`), then `merge` puts each slice's rows in the lists in collect_rows' order and
  writes the record caches, `_walk_rec` taking the rest between slices as before. A record changed since the
  snapshot (`cache_gen` no longer the snapshot's), new models (`ModelLibrary.generation`), shape tables or a new
  save's warm pipelines: that slice and the rest go through `collect_rows` live. The packing job
  (`ChunkPrepJob.run`) goes to JobPool too instead of WorkerThreadPool.
  walk-t5b: only on Zenith's own job threads (`--job-pool=off`: walked as before); the snapshot reads
  `COLLECT_SLICE` records a call with the build's deadline between; a walk or packing job still queued 2 frames
  after it was handed over (a 1-thread pool busy with model reads) runs on the main thread (`walk_inline`); a world
  freed without `reset()` lets its chunks' walk jobs go (world.gd `_exit_tree`). `--build-walk-worker=off`: as
  before.
  Tests: `tests/chunk_build_native_test.gd` (`_walk_job_parity`), `tests/world_stream_bench.gd` (probe split).

## Mod settings

In a game the client's menu started: the client's Settings → Mod settings, sent over RCON at once.
In Factorio: Settings → Mod settings → Map. On a headless server started by hand, set them from
the server console or RCON, for example `/c settings.global["f3d-chunks-per-tick"] = {value = 2}`.

| Setting | Default | |
|---|---|---|
| Surface to stream | nauvis | Where the server's character lives |
| Chunk snapshots per tick | 1 | The least started a tick: up to 4 are while the work budget has room (I18). Only chunks that must be read count: chunks the client kept (answered `same`) and ungenerated ones (`none`) don't wait for it, so going back to a surface (a Factorissimo building's door, a platform and back) takes a few ticks |
| Bytes sent per tick | 32768 | Caps queued world data per tick. While a screenshot loads its view (photo mode, `photo` in PROTOCOL.md) the bridge sends 4 times this and starts up to 8 chunk snapshots a tick, whatever the setting above |
| Max live-update radius | 192 | Movers and machine states beyond this aren't sent; caps the client's "Entity distance" (Settings → Graphics, default 192). A save keeps the value it had; on a server raise it with `/c settings.global["f3d-max-focus-radius"] = {value = 192}` |
| Moving entity update interval | 2 | Ticks between mover updates |
| Longest wait between searches for moving entities | 32 | The search of the live-update area for movers (6-12 ms every 8 ticks on the owner's save, finding the same few each time: 99% of what movers cost at -62,-26) waits twice as long each time it finds the same movers (by count and unit numbers), up to this many ticks; a search that finds anything else puts them back to every 8 ticks. A mover that appears while nothing else changed (a robot leaving its roboport, a train entering the area) shows up to that many ticks late; the minimap's robot dots come from the same search. 8: every 8 ticks, as before |
| Belt item, ground item and inserter radius | 24 | Items on the ground, inserter hands, fluids, heat, robots' cargo and plants' growth within this many tiles of the camera are sent; 0 turns them off. Items on belts go as far as the client's Belt item distance (Settings → Graphics), which Zenith always sends; this radius is used for them only by clients that don't. Lower it if a dense base costs too much script time |
| Belt item and inserter update interval | 6 | Ticks between updates; the client glides items and arms in between |
| Spread the bridge's periodic jobs | on | The hand-craftable counts (230 recipes, 45-80 ms on one tick whenever the inventory changed, about every 1.5 s on the owner's save), the machine states' search (every animated machine within the focus radius, 20-66 ms twice a second) and the planets' idle looks for spider legs and cargo pods (two area searches, 10-19 ms on the same 30th tick as the counts) run in slices over several ticks (32 recipes a tick; the area in 4 strips, one a tick) and on ticks of their own. The perfbridge round's trace at -62,-26 found these the bridge's biggest single-tick spikes after the belt updates' due tick. Off: as before |
| Starter kit | on | Freeplay items for the bridge's own character |
| Player to play as | (empty) | Whose character the client plays on a server; empty: the player who was online last. `/f3d-player` changes it while the game runs |
| Act as the player for other mods | on | When the client plays a player's own character (single-player, or the player to play as while they're connected), building, mining, rotating, pasting settings and opening machines go through that player, so other mods get Factorio's own player events (`on_built_entity`, `on_player_mined_entity`, `on_gui_opened`...) and Factorio's own reach and placement rules apply. The bridge's own character (no player) always acts by script |

## Add-ons

Add-ons ([ADDONS.md](ADDONS.md)) are folders with an `addon.json`, found at start-up in
`user://addons` (on Windows `%APPDATA%\Godot\app_userdata\Zenith\addons`), in `addons/` beside
the executable (in a checkout, the repo's root), and in any `--addons=<folder>`. The main menu's
Mods window lists them with a switch each (saved in the settings file's `[addons]` section) and
why one wasn't loaded (a newer add-on API than this Zenith's, a broken `addon.json`, an entry
script with an error). The log says which started. Their keys show in
Settings → Controls under each add-on's name; their data is kept in `user://addons-data/<id>/`.
An add-on with the camera turns the player's controls off until it hands it back; Zenith takes it
back itself for a ride to a space platform.

**Timed scenes.** `--cue-tick=<game tick>` names the game tick a filmed scene starts on; add-ons
read it with `api.world.cue_tick()` and the game's tick with `api.world.tick()` (add-on API 1.91),
so what they do repeats the same way each take, held by a pause and slowed with the game. Immersive
Weather's `--weather-strikes=<file>` times its lightning on it (the add-on's README, "Timed strikes";
without it the random storm as before). Its storm wind (0.3.2) is a roar with random gusts made at start;
`--weather-wind=old` (or its setting Audio > Storm wind: Classic) plays 0.3.1's whistle loop instead. Its rain and wind loops are softer from 0.3.4 (top end eased, peaks lower);
`--weather-sounds=original` (or Audio > Rain and wind tone: Original) plays the files as first bundled.
A car or tank thumps in puddles only when it drives in from dry ground, at most once in 1.6 s (tank) / 1.1 s (car)
(`fix/tank-steps`; each wheel's and track's entry thumped before, a walking rhythm over small puddles heard as
footsteps while driving); `--weather-impacts=every` (or Audio > Puddle impact sounds: Every wheel and track) as before.

An add-on is a program running with the player's rights, so one nobody switched yet is off until it is
switched on (the switch is the consent). A download's own add-ons start as its `addons/bundled.json`
says (the Cinematic camera and shaders, Immersive Weather, Immersive Enemies and Terrain Elevation on); `--addons` ones are always on. On
the first start with this rule, a settings file an earlier Zenith wrote keeps every add-on found then
on, as it was (saved as on, once; `[meta] addons_off_by_default` marks it done, and a fresh settings
file starts with it, so nothing found later is turned on that way). `--addons-default=on` brings back
the old rule: an add-on nobody switched is on.

## VR (experimental)

The client can draw the game in a VR headset through OpenXR: SteamVR (Index, Vive, Quest over
Link), Meta Quest Link or Air Link, Windows Mixed Reality. It runs on the PC next to Factorio (the
bridge is localhost-only), so a standalone headset streams from the PC. Start the headset's
runtime, then:

    godot --path client --xr-mode on -- --vr --factorio-port=34200               # tabletop
    godot --path client --xr-mode on -- --vr=first-person --factorio-port=34200  # first person
    ... --vr --vr-hand=left                                                      # left-handed

(`--factorio-port` connects at once; the menu is only on the desktop window. Without
`--xr-mode on`, or without a headset, `--vr` only prints a warning and the game runs as usual.)

**Tabletop** (the default) works like a map editor: the factory is a model on a table at waist
height in front of you. Grab it with a grip and drag it around; grab with both grips to move,
zoom (pull your hands apart or together) and turn it in one go. The chunks and live data (belts,
trains, robots) follow the table's centre, so you can look over the whole base while your
character stays where it is; clicking the other stick puts the table back on your character at
your height. **First person:** you stand where your character stands, a tile to a metre.

| | Pointer hand (right; `--vr-hand=left` swaps) | Other hand |
|---|---|---|
| Trigger | Left click: build, open, select (hold to drag-build) | Shift, while held |
| A / X | Right click: mine, cancel (hold to keep mining) | Character screen (E) |
| B / Y | Rotate (R) | Show the HUD panel in front of you, or hide it |
| Stick | Tabletop: turn the table 45° (left/right), zoom (up/down). First person: turn 30°. On the panel: scroll | Walk, the way you look |
| Stick press | Pipette (Q) | Tabletop: the table back on your character |
| Grip | Grab the table | Grab the table (both grips: move, zoom, turn) |
| Menu | | Esc |

The laser from the pointer hand is the mouse: where it meets the ground is where you build and
mine, and on the HUD panel (Factorio's windows, quickbar, minimap) it clicks like the mouse. The
desktop keyboard keeps working.

Not done yet: the main menu and the in-game Esc menu stay on the desktop window, Alt-mode labels
aren't placed on the panel, first person has no movement prediction (you feel the bridge's
delay) and no comfort options (vignette, smooth turn). Nothing of this has been tried in a
headset yet.

## Sky and clouds

Each planet has its own sky (`client/scripts/world/sky.gd`): a gradient with the sun, stars at night
and clouds, following the game's time of day. Clouds use Factorio's own cloud noise from the
install (`core/graphics/clouds-noise.png`, a generated noise without one) and cast soft shadows
that drift over the ground, as Factorio's do on Nauvis, Gleba and Fulgora (opacity 0.25, from the
planets' `surface_render_parameters`). Vulcanus and Gleba have a coloured haze (Factorio's fog),
Aquilo a cold one; Fulgora's nights have lightning flashes. Settings → Graphics → Clouds turns
clouds, shadows and haze off (`[graphics] clouds=false`); `--clean-shot` and `--review-shots` do too.
`--sky=<planet>[@<daytime>]` shows another planet's sky and holds the time of day (0 noon, 0.5
midnight), for screenshots against the mock: `--sky=fulgora@0.45`.

The planet seen from a space platform (`shaders/space_sky.gdshader`, main.gd `PLANET_CLOUDS`) layers its clouds with Factorio's own cloud, cloud-flow and cloud-normal maps from the install (`space-age/graphics/space/<planet>-cloud*.png`, read at run time): the clouds' own colour and alpha, a slow flow along Factorio's flow map (`planet_spin.gd` `cloud_flow()`, game ticks), relief and a soft warm terminator, a shadow on the ground, edges broken up by noise on the sphere (no seam or pole pinch), thinner at the limb and an atmosphere rim on the lit side, tuned per planet; `--planet-clouds=old` draws them as before (luminance as alpha, no flow, relief or shadow).

Two full-screen passes are drawn only when they can show something (0.2.1): the cloud shadows' (and
haze's) pass is hidden while it would draw nothing, at night on a planet without haze; and the smog's
(Settings → Graphics → Smog, `scripts/world/pollution.gd`) only while a chunk it can read for the
camera holds smog: the chunks between the camera and where the screen's corners meet the ground,
and two round them (with the horizon in view, any chunk the bridge has). Volumetric smog lifts from
low industrial haze into rising convective plumes and a blurred aloft smog canopy (`128 × 128` chunks),
retaining distant pollution across moving `pol` windows, charted `map_pollution`, and `pols` sweeps with
a per-surface RAM and `user://pollution-cache/` Zstd disk cache, pre-baked seamless billow noise, and
a cheaper far-horizon band out to 1,600 tiles (`--smog-look=old` keeps the earlier flat 5-tile layer;
`--smog-cache=off` restores wiping distant pollution outside the latest `pol` square and disables disk caching).

Settings → Graphics → **God rays** (`[graphics] god_rays`, `scripts/world/god_rays.gd`, default `0.5`)
draws volumetric sun shafts up to 640 tiles through gaps in the active cloud layer (Zenith's built-in
clouds or a look's `cloud_field` such as Cinematic Shaders), trees, buildings, rising plumes and aloft
smog; it is hidden with zero GPU cost when set to Off (`0%`), in deep night, on space platforms, or with
`--god-rays=off|<0..1>` / `--clean-shot`.

## Additional Client Flags (from Troubleshooting)

Full context in [PROFILING-NOTES.md](PROFILING-NOTES.md) and [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

### Flags A–D

- --aa-probe-shots: `--aa-probe-shots` (with `--ao-probe=`) saves the window under each anti-aliasing choice in turn
- --addon-settings-cache: `--addon-settings-cache=off`: an add-on's `api.settings.value()` reads Zenith's settings file every call, as before; by default the value read is kept until a setting changes (anything told to the settings' listeners, the file read again) or the setting is declared again, so add-ons that read their settings every frame (Immersive Weather: ~20 a frame) don't pay for it each time (night-perf iteration 11). Same values both ways.
- --alert-rmb-mute: `--alert-rmb-mute=on` (off by default, a Zenith extra not in Factorio 2.1): right-click on an alert button mutes its kind (only kinds with a row in Alerts configuration), its icon slash, "Right-click:"/"Muted" tooltip lines and "Muted: ..." HUD message; default = none of it.
- --all: - `tools/check.py`: `art-src/check-logs/<check>.godot.log` in the main checkout (`--all --logs <folder>`: there);
- --alt-flat-batch: ...picking instead of node-backed movers; `--alt-flat-batch=off` interleaves each quality mark after its icon in `_flat` Alt-mode instead of drawing icons before t...
- --alt-native: - `--alt-native=off`: Alt-mode's icon instances on the card sorted farthest first, packed and joined in GDScript (`_gpu_fill`, `_gpu_sort_chunks`), a turned view refilling every chunk within the 1.5 ms budget as before; on (the default, when the native library is loaded) `AltIconsNative` (`client/native/belt_sim/src/alt_icons_native.cpp`) holds each chunk's icons and sorts them, the same buffer byte for byte (`alt_overlay.gd`).
- --alt-incremental: - `--alt-incremental=off`: Alt-mode's chest contents, machine rows (modules, packs, ammo, cargo) and fluid icons rebuilt for the whole map whenever any chunk, `ac`, `am`, `aiu` or `fl` changes, as before; on (the default) only the chunks that changed are built again, in view the same frame (capped at 3 ms of chunks a frame), the rest within the card path's 1.5 ms budget (`alt_overlay.gd`).
- --alt-relift: - `--alt-relift=off`: with `--alt-incremental`, a change of the ground's heights (an add-on's hills, each step of a fade) builds every chunk's Alt-mode icons again entity by entity, as before; on (the default) the icons already worked out are lifted onto the new ground where they are looked at (`AltIconsNative.lift` in C++ when the library has it, else GDScript), a chunk whose icons did not move costing no hash and no upload, and the card path keeps each cache's pictures' layers (`alt_overlay.gd`).
- --alt-quiet-builds: - `--alt-quiet-builds=off`: with `--alt-incremental`, every `entities_changed` world.gd sends after building a chunk again (a model loaded, a LOD's MultiMeshes) marks the chunk's Alt-mode icons to be built again and asks a redraw, and every change looks at every chunk's stamps, as before; on (the default) a loaded chunk whose records are the ones its icons were built from is left alone, and the card path's stamp check runs in one pass over the loaded chunks only when the chunks' or records' counts or an "all" key changed (`alt_overlay.gd`).
- --alt-icons-later: - `--alt-icons-later=off`: an Alt-mode icon not yet read (Alt-mode turned on over a part of the base never seen, a new kind in a chest) is read and composed on the main thread as its chunk's icons are built, and the card's texture array starts at 32 layers, as before; on (the default) it is read on a worker thread (`Kit.icon_request`, the hover panel's `--icons-later` jobs) while the chunk is built without it, the chunk built again once it is in the caches, and the array starts at 256 layers (`alt_overlay.gd`).
- --alt-marks-sliced: - `--alt-marks-sliced=off`: Alt-mode's arrows (`alt_arrows.gd`) and quality marks (`quality_marks.gd`) work out every changed chunk in the frame Alt-mode comes ...
- --analyze: started or reused, and how the recorder sampled (with `--analyze`, from status.txt, settings.cfg and
- --anim-hud: (`--anim-hud` keeps the HUD), with `--anim-pose=<run|mine|aim|...>` holding the character in one
- --anim-pose: (`--anim-hud` keeps the HUD), with `--anim-pose=<run|mine|aim|...>` holding the character in one
- --anim-rate: take-off, hovering and landing every 4 s), `--anim-rate=<x>` playing it at x times its speed (0.1
- --anim-shots: `--anim-shots=<dir>@<start>,<count>,<step>` saves `count` frames `step` seconds apart
- --anim-sweep: `--anim-sweep=old` forgets the animator's states of entities gone all in one frame every 5 s, as before (`anim.gd`); by default the pass is spread over frames, about 0.2 ms each.
- --ao-probe: - `--ao-probe=<out.txt>[@seconds]`: after 20 s (or the seconds given) lists every model MultiMesh
- --ao-probe-ab: `--ao-probe-ab=<bias>,<normal bias>` saves the window before and after setting the
- --ao-probe-bias: sun's shadow biases (`<out>-a.png`, `<out>-b.png`), `--ao-probe-bias=` holds them there, and
- --ao-probe-own-shadows: `--ao-probe-own-shadows` makes every model cast its own shadow with the stand-ins hidden.
- --ao-probe-shots: SSAO and ao_zoom.gd's reading. It doesn't quit, except with `--ao-probe-shots`: then it saves the
- --armor: every worm folded, up or attacking. The mock's `--fly loop|walk` (with `--armor mech-armor`) makes
- --at: --worktree <checkout> --ports <udp>,<game>,<rcon> [--at x,y] [--size 64] [--seconds 10] [--settle 40]
- --atomic-chunk-reveal: - `--atomic-chunk-reveal=off`: show chunk terrain immediately when meshed rather than holding ground visibility (`REVEAL_HOLD_MSEC = 600` timeout) until initial...
- --background: ...cliffs are unchanged. Rebuild: `blender --background --factory-startup --python tools/models/nature/build_nature.py -- <names>`, then `tools/models/part_colors....
- --baked-anim: says (the burner drill's counterweight arm sat 7 cm off). `--baked-anim=old`: 30 frames a second, at most 512,
- --belt-capture: - `--belt-capture-thread=on`: `--belt-capture` writes each `bs` message on a thread of its own, which
- --belt-capture-thread: - `--belt-capture-thread=on`: `--belt-capture` writes each `bs` message on a thread of its own, which
- --belt-clock-margin: `--belt-clock-margin=smooth` times each belt job where it ends on its thread, drives the drawn clock's margin from the 90th percentile of the last 1.5 s of jobs and raises it by 2% of the frame's step (the old 0.5 only for the part over 3 ticks short), lowering it by 1% once 1.5 ticks too high: no half-speed frame when a job spills into a second frame (the hesitate-and-surge of every belt item, 2-3 a second at 120 fps). `=old` (the default): the margin as before. Live in the debug menu's Simulation tab, Belt verification (Smooth belt clock).
- --belt-clock-smooth: - `--belt-clock-smooth=off`: restores the unsmooth clock rate / margin / job-lead timing (`GameClock` 0.5 s window without step clamps and `2.0` steering, `BeltItems` faster upward `_margin` slew and shorter `job.lead`). On (the default): damps clock rate swings, `_margin` whiplash, and gives moving items extra renewal lead headroom.
- --belt-draw-coalesce: - `--belt-draw-coalesce=off`: every change the simulation emitted in a job's ticks is made into a record,
- --belt-draw-cut-guard: `--belt-draw-cut-guard=on` (off by default; `BeltDrawNative.cut_guard`, live in the debug menu's Simulation tab, Belt verification): guards `BeltDrawNative` against premature `_cut_at_stop` truncation (skipping stops when `it->t0 > now`, `ds - d0 <= 0`, `ch` already has a `v > 0` resume, or `_hide_why != 0` would park a visible item), spurious future-tick `_hold` (preventing `T <= now` changes from being held behind stale future entries or out-of-order `coalesce`), and stale `show_at > fold_tick` / `hide_at <= show_at` hiding live items on active lanes. (C++ only: refused with belt_sim.gd.)
- --belt-draw-sim-no-bre: `--belt-draw-sim-no-bre=on` (off by default; `BeltDrawNative.sim_no_bre`, live in the debug menu's Simulation tab, Belt verification): when `--belt-draw-lattice=off` (or a lane is not in `lat`), treats packed single-kind lanes (`BeltSimNative.is_lane_packed_one_kind(key)`) as `cls == 1` in `_ask_mismatches()` (`lat_no_bre` suppression), saving noisy `bre` asks while still asking on mixed, sparse, or starving-splitter lanes (`ask_starving_splitters`).
- --belt-draw-cap-fast: `--belt-draw-cap-fast=on` (off by default; `BeltDrawNative.cap_fast`, live in the debug menu's Simulation tab, Belt verification): in `BeltDrawNative._cap_models()` when `lat` is empty, partitions top-`sim_cap` nearest items with `O(N)` `std::nth_element` instead of `O(N log N)` `std::sort` and skips copying `sim_cap_d2` back to `res["sim_d2"]`.
- --belt-draw-dump-parks: - `--belt-draw-dump-parks=off`: the draw dump leaves out a parked item's record going (`--belt-draw-view`: an
- --belt-record: `--belt-record=<file>` (testing, bridge.gd): every datagram the bridge sends this client, as it arrived (length, arrival usec, frame, bytes), for `tools/belt_truth.py --replay`.
- --belt-truth-log: `--belt-truth-log=<file>` (testing, belt_truth_log.gd): every frame, every belt item instance the shaders show, placed from the pages uploaded to the GPU, and the simulation's lane rewrites (`tools/belt_truth.py`).
- --belt-truth-rect: `--belt-truth-rect=x0,y0,x1,y1;...`: the rectangles `--belt-truth-log` writes.
- --belt-truth-cmd: `--belt-truth-cmd=<file>`: commands the tool appends (shot, burst, log on/off, rects, switch <LIVE id>=on|off, zdrop <item> <x> <y>: a Z drop through the client's own Z path, player_input.gd `_truth_drop`: the bridge's `drop`, the flight and the simulation's stand-in as the key's, the key's cursor/reach checks left out; testing only, tools/belt_truth.py station Z).
- --belt-draw-early: 24 ticks or the command line's N), Rescue seen (`--belt-sim-rescue-seen`), Early changes (`--belt-draw-early`),
- --belt-draw-early-stop: (`--belt-draw-early-stop`), Longer lead (`--belt-sim-ahead=auto` with `--belt-draw-lead-lag`; off: a fixed lead,
- --belt-draw-edge-shut: (`--belt-draw-handover`), Shut edge ends (`--belt-draw-edge-shut`) and Items keep their turn (`--belt-draw-turn-id`;
- --belt-draw-gone-order: - `--belt-draw-gone-order=off`: a job applies every change, then removes every item gone in its ticks (an
- --belt-draw-handover: (`--belt-draw-handover`), Shut edge ends (`--belt-draw-edge-shut`) and Items keep their turn (`--belt-draw-turn-id`;
- --belt-draw-head-move: - `--belt-draw-head-move=off`: the simulation's changes say the step a head item was given (items
- --belt-draw-later-tick: `--belt-draw-later-tick`), `early_tries` and `early` (early tries and takes, summed), `drained` (items whose
- --belt-draw-lattice: - `--belt-draw-lattice=off`: every lane drawn from the simulation, as before. On (the default): a lane
- --belt-draw-lattice-close: - `--belt-draw-lattice-close=off`: as before, the lanes behind a take's hole in a standing lane stood while the
- --belt-draw-lattice-creep (step, the default): a standing packed lane whose items move a gap and stand again (a backed-up line behind a balancer, an inserter's pickup line) is drawn sliding that gap at the tick they move. A lane its steps keep sliding until its flow reaches half the belt's speed is handed to the simulation's speed from where it is drawn and keeps that phase, not its run's (no stand and jump, no step back). `--belt-draw-lattice-creep=off`: standing as before (a standing lane takes a speed only after two gaps' time of motion, so one-gap moves are drawn standing); `=on` / `=flow`: the older creep modes below. Live in the debug menu's Belt verification (`lattice_step`).
- --belt-draw-lattice-creep: - `--belt-draw-lattice-creep=on` (off by default: as before, a standing lattice lane moves only when the simulation's front
- --belt-draw-lattice-mask: - `--belt-draw-lattice-mask=ends`: as before, a lattice lane marks the mask's cells along its centre line from end
- --belt-draw-lattice-native: - `--belt-draw-lattice-native=off`: the lattice made in GDScript (`belt_lattice.gd`), as before. On (the
- --belt-draw-lattice-open: Take past the edge (`--belt-sim-take-edge`), Open lattice ends (`--belt-draw-lattice-open`), Clean handover
- --belt-draw-lattice-pile: - `--belt-draw-lattice-pile=off`: every lattice slot one item, whatever the lane's stacks (the lattice's
- --belt-draw-lattice-run-unison: - `--belt-draw-lattice-run-unison=off`: restores per-lane independent start/flow-gate transitions and direct-only `_close_behind` propagation. On (the default): synchronizes start/stop/`FLOW_GATE` across contiguous same-item runs and bridges `_close_behind` across short non-drawn tunnel/gap segments.
- --belt-draw-lattice-stack: - `--belt-draw-lattice-stack=read`: a packed lane drawn as a lattice keeps the pile height of its last read, as before (a moving packed lane is seldom read, so stacks moving onto a lane read while it held single items were drawn flat until a read came). On (the default, `=sim`): its piles are as high as the simulation's items on it now (`lane_fronts` speed_of 4), so they travel with the items; a lane holding stacks of different heights is drawn by the simulation, item by item.
- --belt-draw-lattice-phase: - `--belt-draw-lattice-phase=map`: every moving lattice lane takes the map's phase (straight lanes, and curves and splitters with `world=all`) as before. On (`run`, the default): a moving full lane fed by another moving at its speed takes that lane's phase carried over its own length, a run's first lane fed by a lane drawn from the simulation the simulation's front item's, a run whose feeder lattice is changing speed keeps its phases (`belt_lattice_native.cpp` `_run_phases`). The map's phase disagreed by 22 (inner lane) or 25 (outer) steps at every curve, so packed one-kind items jumped about 0.09 tile at each bend (belt-bends; `client/tests/belt_bends_test.gd`).
- --belt-draw-lattice-lone: - `--belt-draw-lattice-lone=full`: a lane shorter than two gaps (a curve's inner lane, 106) counts as full, and so as a lattice, with one item, as before. Default: it needs two. A lone item read on an inner curve made it a lattice that every item of a mixed run then crossed drawn as that one kind, at the lattice's phase (up to half a gap off), and the drawn count flickered.
- --belt-draw-split-glide: - `--belt-draw-split-glide=off`: as before. On (the default): an item whose motion ends at a splitter input's exit glides on a tick's travel into the output ahead until its crossing's record comes (`BeltDrawNative::_split_glide`); before, every item stood at the splitter's middle for most of a tick and then jumped ahead about 5 steps.
- --belt-curve-speed: - `--belt-curve-speed=old`: as before, a curve's lanes drawn as plain arcs at the pack's lane offset. On (the default): with a pack's narrower lanes (`belt_lane_offset`) a curve's inner lane was drawn longer than the game's (136 vs 106 steps at 0.16) and its outer shorter (266 vs 295), so items ran about 28% faster round inner curves and 10% slower round outer ones and the speed jumped at each curve's ends; now the lane's radius blends from the pack's at the ends towards the one its real length asks for mid-curve (`--belt-curve-blend`), and the length left over is eased along the curve, so at both ends an item is where the game has it and at the straight belts' speed (0.16: inner 1.00-1.27x, outer 0.93-1.00x, no jump). Drawing only (items, packed lanes, paths and motion vectors, inserter hands' meeting points, the far lanes' icons); Factorio's own offset keeps plain arcs (`belt_lane_inset.gd`, `belt_curve_map.h`).
- --belt-curve-blend: - `--belt-curve-blend=<0..1>` (default 0.75): how far towards the real length's radius a curve's lanes go mid-curve (0: none, only the easing; 1: Factorio's lane spacing there, 0.47 tiles).
- --belt-draw-lattice-settle: - `--belt-draw-lattice-settle=off`: as before, a standing lattice took its lane's new speed at once. A take
- --belt-draw-lattice-sim-full: - `--belt-draw-lattice-sim-full=off`: as before, a moving lane stays a lattice while the bridge's last read or
- --belt-draw-lattice-start: - `--belt-draw-lattice-start=off`: as before, with settle a standing lane takes a new speed only once the
- --belt-draw-lattice-tail: - `--belt-draw-lattice-tail=off`: as before, a moving lane a packed block had filled stayed a lattice after the
- --belt-draw-lattice-turns: With per-item turns (`--belt-draw-lattice-turns`) a lane that starts or stops keeps each item's turn;
- --belt-draw-lattice-unfreeze: `--belt-draw-lattice-unfreeze=on` (off by default; `BeltLatticeNative.unfreeze`, `BeltLattice.unfreeze`, live in the debug menu's Simulation tab, Belt verification): replaces the `SETTLE_GAPS * GAP` startup stall with `UNFREEZE_CHECKS = 2` consecutive `v > 0` hysteresis plus forward displacement `>= l_step` or `(tick - pend_t) * v >= GAP / 4`, skips `FLOW_GATE` re-freezing, clears `gated` after `pend_n >= 3` `v > 0` updates or an ungated moving `next` lane, and clamps overshot `start_stops` lanes immediately to `t_stop = tick` via signed phase comparison while keeping `_creep_step` and speed-tier `m[2]` checks intact. Off: restores standard `SETTLE_GAPS` and `FLOW_GATE` behavior.
- --belt-draw-lattice-unison: - `--belt-draw-lattice-unison=off`: the lattice as first built: a slice of the drawn lanes has its speed
- --belt-draw-lead: - `--belt-draw-lead=off`: a record that ends is made again only once it has ended (the item stands at
- --belt-draw-lead-lag: (`--belt-draw-early-stop`), Longer lead (`--belt-sim-ahead=auto` with `--belt-draw-lead-lag`; off: a fixed lead,
- --belt-draw-lead-max: - `--belt-draw-lead-max=N` (32): the most ticks a job's lead is (how far ahead a record that ends is made again, and
- --belt-draw-margin: - `--belt-draw-margin=N` (120): the most ticks the drawn clock is held behind the game's clock for the
- --belt-draw-native: - `--belt-draw-native=off`: a job's records are planned and written in GDScript, as before. On (the
- --belt-draw-park-lattice: - `--belt-draw-park-lattice=on`: an item whose motion lies on lanes the lattice draws all along (its place and
- --belt-draw-pile: - `--belt-draw-pile=off`: each copy of a pile (a stack on a belt, up to four in one place) gets a full
- --belt-draw-relook: `--belt-draw-relook=off`: a kind of item dressed (its model or icon come) or first seen on a belt makes the next belt_items.gd job a full one, every slot of every kind written again (as before; the first kinds' 60-95 ms frames, PROFILING-NOTES `--item-dress-usec`). On (the default): only that kind's slots are written again (`Job.relook`, `relook` in BeltDrawNative's job params); the lattice replans as before.
- --belt-draw-skip-same: - `--belt-draw-skip-same=off`: every job is given a fresh copy of the kinds' looks and a fresh list of the far
- --belt-draw-small-pages: - `--belt-draw-small-pages=off`: the records' pages (`f3d_belt_records`, `f3d_belt_lattice`) are 16 rows of
- --belt-draw-turn-id: (`--belt-draw-handover`), Shut edge ends (`--belt-draw-edge-shut`) and Items keep their turn (`--belt-draw-turn-id`;
- --belt-draw-view: - `--belt-draw-view=off`: every item gets a record wherever it is, as before. On (the default): an item
- --belt-draw-view-ground: - `--belt-draw-view-ground=off`: the camera's ground view for `--belt-draw-view` is cut 160 tiles along
- --belt-draw-view-lead: - `--belt-draw-view-lead=on`: the job's view is stretched ahead of the camera's own motion, as far as it goes in
- --belt-early-bs: - `--belt-early-bs=off`: `bs` parts that come before the world is ready (the bridge's welcome done, the
- --belt-fullsim: `--belt-fullsim` (off by default; `belt_lanes.gd` `draw_window` / `sim_radius`, `belt_items.gd` `fullsim_window`; debug menu, Simulation tab, "Full-view belt simulation", live): the bridge simulates every lane out to the far icon distance (`bfar` `fs`, at most 640 tiles), while moving items are drawn only in the draw window (`bfar` `n`: the Belt item distance or `--belt-fullsim-draw`, at most 256); the job's view, the lattice's lanes (never wider than 232 tiles from the window's centre, the mask wraps at 512) and the items' shader cut stop at the window's edge, and the far icons start there (`hand_over`); past it lanes are simulated but drawn as far icons. The UPS governor's first steps (before the rate levels) shrink the simulated radius past the window to half, then to none. Off: `bfar` has no `fs`, `n` is the Belt item distance, as before. The bridge's side (bands, load, cap) is `/f3d-bs fs_*`.
- --belt-fullsim-draw: `--belt-fullsim-draw=<tiles>` (with `--belt-fullsim`; default the Belt item distance, at most 256; debug menu slider): the draw window's half side, the square moving items are drawn in.
- --belt-fullsim-cap: `--belt-fullsim-cap=<n>` (with `--belt-fullsim`; default 200,000, the W0 measured value and the bridge's `fs_cap`, 0 none; debug menu slider): the client's cap governor shrinks the simulated radius 15% of the way toward the draw window (never below it, at most every 2 s) when its lanes + items pass this for 3 jobs running, or the simulation takes over `--belt-fullsim-ms` a tick; under 60% of both for 10 jobs it grows back a step. Once a second the client logs `belt-fullsim:` (radius, target, governor, loaded square, draw window, lanes, items, lines and the share asleep, simulation ms a tick, relinking ms a second, the job's ms, asks a second by kind, held, and the simulation's `correction_stats` this second: corrections inside / outside the draw window as items moved and mean/most tiles, changes gated, lines re-emitted, lines and items outside the window).
- --belt-fullsim-ms: `--belt-fullsim-ms=<ms>` (with `--belt-fullsim`; default 1.5): the cap governor's target for the client simulation's ms a tick.
- --belt-fullsim-window: `--belt-fullsim-window=off` (with `--belt-fullsim`; default on; `belt_items.gd` `_fullsim_tell_window`): the client simulation is told the draw window between jobs when it changes (`BeltSimNative.set_draw_window`; r -1 once full-view goes off), so lines wholly outside it emit no item changes and a line coming in re-emits its items once. Off: the simulation is never told, every line emits as before (the draw still cuts at the window).
- --belt-item-contact: a frame on the CPU; a pile's copies and inserters' hands have none. `--belt-item-contact=off`: no box (as
- --belt-items-sync: `--probe-render-times` (each read waits for that thread). `--belt-items-sync` handles belt items on
- --belt-job: - `--belt-job=pool`: belt items' jobs go back to Godot's worker pool (`--belt-job-high=off` chooses low priority)
- --belt-job-high: - `--belt-job-high=off`: belt items' job goes to Godot's worker pool as a low-priority task, as before.
- --belt-lane-vcull: ...ring retention (`0..12`, default `4`); `--belt-lane-vcull=off` skips vertex-stage lane distance culling; `--tree-shadow-decimate=off` keeps all non-core leaf ca...
- --belt-lanes-dump: - `--belt-lanes-dump=<file>` (a diagnostic): the lane icons as made and dropped, the icon shader's square
- --belt-lanes-start-sliced: - `--belt-lanes-start-sliced=off`: belt lanes' job takes every waiting chunk (each chunk's curved belts read on the main thread), as before. On (default): what ...
- --belt-lods-every-frame: ...chunk belt checks under `FrameBudget`. `--belt-lods-every-frame` checks every transform change; `--belt-lods-slice=off` runs unbudgeted full-world single-frame ...
- --belt-lods-slice: ...-frame` checks every transform change; `--belt-lods-slice=off` runs unbudgeted full-world single-frame `BeltLods` checks.
- --belt-mask-tiled: - `--belt-mask-tiled=off`: upload all 16 layers of the `f3d_belt_mask` `Texture2DArray` whenever the lattice mask
- --belt-messages-first: - `--belt-messages-first=on|off` (on): the belt simulation's updates (`bs`) are handed to the belt layer as they are
- --belt-mid-lod: `--belt-mid-lod=off` disables the 3D mid-detail belt LOD tier (`belt_lods.gd`, `chunk_view.gd`), restoring the 2-tier Full/Flat switch.
- --belt-mv-change-flag: `--belt-mv-change-flag=off` makes `belt_mv.gd` and `item_cards.gd put_mv` hash every emitted motion-vector buffer again (`hash(buf)` twice a kind a frame) to find unchanged ones, instead of the native evaluator's per-kind change flag (`BeltMvNative` compares each slot as it writes it).
- --belt-mv-native-put: `--belt-mv-native-put=off` hands every changed belt motion-vector buffer back to GDScript (`belt_mv.gd _emit_put_mv`, `item_cards.gd put_mv`) as before, instead of `BeltMvNative.step` giving a kind whose last put went through `BeltItemsNative`'s fast path with the same count, size and bounds straight to that fast path (and skipping it when unchanged) itself.
- --belt-mv-page-dirty: `--belt-mv-page-dirty=off` makes a record page update re-evaluate every slot of each belt motion-vector kind whose records it touches, as before, instead of only the slots reading a touched page (their own record, or a pile copy's item record) plus the moving ones (`BeltMvNative`).
- --belt-mv-partial: `--belt-mv-partial=off` disables `belt_mv.gd` unchanged/off-screen batch upload skipping and restores unconditional `put_mv`/`restore_kind` syncs.
- --belt-mv-threads: `--belt-mv-threads=off` makes the native belt motion-vector evaluator (`BeltMvNative.step`) evaluate its kinds one after another on the main thread, as before, instead of one task a kind on the engine's worker pool (used when at least 2 kinds and 4,096 slots are due, and only on a worker pool of 3 threads or more: on a smaller one, `Settings.worker_threads_cap()` on 3 cores or fewer or `--worker-threads=1|2`, it is off by itself, since the waiting main thread does no task itself).
- --belt-mv-tight-cap: `--belt-mv-tight-cap=off` sizes each belt motion-vector MultiMesh buffer to its records' capacity, as before, instead of to its items (a quarter more, in steps of 256, grown at once and shrunk after 120 steps a quarter too big; `BeltMvNative`): fewer bytes sent to the renderer each frame, but a kind that changes size draws one frame without motion vectors.
- --belt-native-decode: - `--belt-native-decode=off`: decode `bs` message body lists (`sl`, `sh`, `ew`, `pc`, `pu`, `of`) in GDScript instead
- --belt-path-probe: `-- --belt-path-probe=drawn.json@20` (records 20 s after 10 s, prints belt items' main-thread and worker
- --belt-return-first: blended surface draws its top run last; `--belt-return-first=off` puts them after, as before.
- --belt-sim-ahead: (`--belt-draw-early-stop`), Longer lead (`--belt-sim-ahead=auto` with `--belt-draw-lead-lag`; off: a fixed lead,
- --belt-sim-ask: - `--belt-sim-ask=view` (the default): lanes asked for again (`bre`) by what shows: a lane the lattice draws only
- --belt-sim-ask-near: - `--belt-sim-ask-near=off`: a job's asks in the simulation's order. On (the default): nearest the middle of
- --belt-sim-ask-unknown: - `--belt-sim-ask-unknown=off`: a lane read (`sl`) or checked (`pc`) whose meta never came is left out, as
- --belt-sim-dead-walls: - `--belt-sim-dead-walls=on` (off by default: as before): a lane that leads nowhere in the simulation (no next by
- --belt-sim-drop-square: `--belt-sim-drop-square=off`: an item on a lane the bridge drops inside the loaded square stands for far icons that never come (up to 40 jobs) instead of going.
- --belt-sim-hide-clear: `--belt-sim-hide-clear=off`: an item hidden for a guessed take stays hidden when a later change places it, until it is drawn again.
- --belt-sim-hold: - `--belt-sim-hold=off`: the bridge's `sh` ignored. On (the default): a splitter's input the bridge found as
- --belt-sim-lattice-no-bre: - `--belt-sim-lattice-no-bre=off`: a lane the lattice draws (full of one kind) whose drift check (`pc`) fails
- --belt-sim-load-hold: - `--belt-sim-load-hold=off`: disables holding newly loaded / unfed frontier belts during the bridge's `ld` initial load wave (restoring immediate front draining while upstream lanes are still streaming). On (the default): holds visible and frontier unfed lines standing until upstream arrives or `FRONTIER_HOLD_TICKS` elapses, and re-requests newly healed seams.
- --belt-sim-packed-stabilize: `--belt-sim-packed-stabilize=on` (off by default; `BeltSimNative.packed_stabilize` & `BeltSim.packed_stabilize`, live in the debug menu's Simulation tab, Belt verification): inside `_apply_load` (when `!verify_exact`), re-keys full packed single-kind slices matching positions `[lo, hi)` cleanly in place (`_stabilize_packed_read`, transferring `holds` and `_swap_num` via a strict UID bijection on `L`, falling through on mixed/non-full lanes or UIDs owned by another line), and prevents whole-gap `_shift_packed` cascades (`L->mode == 0`, `d % GAP == 0`) from shifting `sp_front`/`sp_back` outside `[lo, hi)`. Off: legacy `_apply_load` / `_shift_packed` behavior. Both twins.
- --belt-sim-pc-splitter-only: - `--belt-sim-pc-splitter-only=off`: restores `4c8cd970` `_apply_check` 1-gap phase suppression for non-splitter packed lanes too. On (the default): restricts 1-gap packed mismatch suppression to splitter-fed lines.
- --belt-sim-pull-fill: `--belt-sim-pull-fill=on` (off by default; `BeltSimNative.pull_fill`, live in the debug menu's Simulation tab, Belt verification): guards `_shift_packed` against pulling items at `pos < 0` across a downstream speed-change cut edge (`l_step[f0] != l_step[nx]`). (Hardened: the earlier `_apply_load` vacuum-close of unread suffix items, same-line `_push_back`, and `MAX_SHIFT_PACKED` bypass were removed after `bus-stand-uncapped` showed unread suffix shifts without `displaced_uid` continuity opening holes `38 -> 105` and `gvan 51 -> 129`. C++ only: refused with belt_sim.gd.)
- --belt-sim-read-age: `--belt-sim-read-age=off`: a read that reaches the simulation after its tick is applied as of the simulation's tick, and an older read than the lane's newest is dropped. On (the default): drops stale reads and ages both moving lines (`mode 1`) and moving tails (`mode 2`).
- --belt-sim-read-age-safe: `--belt-sim-read-age-safe=on` (off by default; `BeltSimNative.read_age_safe`, live in the debug menu's Simulation tab, Belt verification): on flowing lines (`mode 1`), skips aging-and-clamping `r1 - aged` down to `0` when aging would compress front adjacent read items `< GAP` or when `L` has downstream packed items untouched by `run_belts=6` (not read in the batch with downstream front packed), preserving `>= GAP` spacing from `0` downward. (C++ only: refused with belt_sim.gd.)
- --belt-sim-side-read: `--belt-sim-side-read=off`: a late read at a T junction is aged as any read, as before (a read from before an item went through the side-load pulled it back to the side belt's end and left a hole on the target lane that the other side lane took; a waiting side lane was aged as if it flowed; the target line, stepped every tick, wasn't aged at all: items went back and on again). On (the default, belt-tjunction): on lanes of a line whose front side-loads, of a line side-loaded onto and of the line leading into one, each item goes where the game can have it since the read (between standing and a full step a tick, the simulation's own place when that lies between, no closer than the read's gap behind the item ahead); items the simulation already moved on out of the line (through the side-load or into the next line), on into the lane ahead, or onto the lane from behind since the read stay where they are, and side items that joined the target lane after the read are kept (`BeltSimNative.side_read`, probes `n_side_kept`, `n_side_clamped`).
- --belt-side-glide: `--belt-side-glide=off`: an item side-loaded onto a belt jumps from the side belt's end to its lane, as before. `=quick`: the first glide (belt-tjunction), a smoothstep over the ticks the crossing takes (2 to 16), which darts at up to 2.5x belt speed. On (the default, side-slide2; C++ draw only): one slide that goes on from the item's motion on the side belt (on at its speed, or from still if it waited at the end), curves into the lane and ends on its simulated motion with the same speed, walked at an even pace (about 1.3x belt speed at most), following its motion along the lanes ahead rather than the plan drawn at the time (`BeltDrawNative._side_slide`).
- --belt-side-glide-len: `--belt-side-glide-len=<x>` (0.5-8, default 3): the smooth side-load slide lasts x times the ticks its belt takes to cross from where the item is drawn to where it joins (24 ticks on a yellow belt); smaller is quicker, larger gentler.
- --belt-item-yaw: `--belt-item-yaw=old`: every loose item (belts near and far, packed lanes, hands, the ground) turns by up to 20 degrees either way by its id, as before; the turn is re-rolled when an item passes between the simulation, a packed lane and the far icons, so items twist as they move. Default (item-twist): no per-item turn, every item faces the same way as Factorio draws its items, on straights, curves, splitters and every hand-over (a pile's copies still turn 0.45 rad each). One value for GDScript, the C++ belt library and the shaders (`f3d_belt_item_yaw`).
- --belt-sim-read-apply: - `--belt-sim-read-apply=off`: reads applied as before this round. On (the default): a lane's meta
- --belt-sim-read-conserve: - `--belt-sim-read-conserve=off`: reads drop what they don't have as before. On (the default): a read
- --belt-sim-read-forward: - `--belt-sim-read-forward=off`: the items a read leaves past its line's front (the read lane is the line's
- --belt-sim-read-skip-same: - `--belt-sim-read-skip-same=off`: a read (`sl`) that finds the lane exactly as the simulation has it (every
- --belt-sim-removed-now: - `--belt-sim-removed-now=off`: a belt Zenith takes away keeps its lanes and items until the bridge's `dl`, as
- --belt-sim-replace-at: - `--belt-sim-replace-at=off`: a lane the bridge drops (`dl`) goes the moment its update comes, as before. On (the
- --belt-sim-rescue-seen: 24 ticks or the command line's N), Rescue seen (`--belt-sim-rescue-seen`), Early changes (`--belt-draw-early`),
- --belt-sim-same-line-swap: - `--belt-sim-same-line-swap=off`: disables filling same-line `> 1`-gap read pull vacuums with displaced identical items in `_apply_load`. On (the default): swaps displaced identical items into pulled downstream slots instead of leaving phantom gaps.
- --belt-sim-shift-keep: - `--belt-sim-shift-keep=off`: a read's packed-run shift goes on past an item outside the lane that the
- --belt-sxp-log: `--belt-sxp-log=<file>` (measuring, off): every packed row as the client takes it, one JSON line `[update k, row tick, since, f0, f1, the simulation's tick, the drawn tick, unit, side]`, for when a hold was let go against the simulation's and drawn clocks.
- --belt-sim-split-balance: `--belt-sim-split-balance=on` (off by default; `BeltDrawNative.ask_starving_splitters`, live in the debug menu's Simulation tab, Belt verification): asks starving splitter output (and 1-hop downstream) reads past ask backoff, at most every 250 ms (`ASK_STARVE_MSEC`). (Hardened: the simulation half was removed because blocking `_carry_back` deleted items at splitters and releasing holds/forcing turns on guesses broke parity; items carry back, holds, and turns follow hints/packed rows/reads as off. C++ only: refused with belt_sim.gd.)
- --belt-sim-split-packed: `--belt-sim-split-packed=off`: the bridge's packed rows (`bs` `sx` with out0 -1, `/f3d-bs sx_packed`) are left out, as before: a splitter side packed with one kind (the main bus's balancers) or over the bridge's hint budget lets an input's item cross whenever the client's outputs have room, so a backed-up balancer's input that the game holds for hundreds of ticks drained in the simulation and was corrected later (holes, frozen lanes at the outputs). On (the default): an item a row has at an input's front doesn't cross until a later row names another front; the old front may cross from the row's since + 1 (the last tick the bridge saw it there), its input tried again then; `sh` holds give way to the rows on such a side; a side with no row for 1800 ticks goes by the rules again. Live in the debug menu's Simulation tab, Belt verification (and `tools/belt_truth.py --toggle <t>:client:split_packed=off`). The same section has `lattice_step` (`--belt-draw-lattice-creep=step` live): with the rows the bus's backed-up lines are packed and standing as the game's, and drawn standing through each one-gap move unless it is on. Both twins (`BeltSimNative.split_packed`).
- --belt-sim-split-pack-fix: `--belt-sim-split-pack-fix=on` (off by default; `BeltSimNative.split_pack_fix` & `BeltSim.split_pack_fix`, live in the debug menu's Simulation tab, Belt verification): enables the strengthened `read_age_safe` spacing/skip checks in `_apply_load` (`mode == 1`, never compressing `< GAP` and skipping aging on packed `SPLIT_OUT` or un-read downstream `lpos > 0`), stops phantom flow on packed full splitter-fed lines when downstream is blocked or unproven in `_batch_reads`, sleeps held `SPLIT_IN` (`F <= 0`, `_packed_for >= 0`) without requiring `_split_outs_asleep`, and waits boundedly (`_sp_retry = min(t + 6, a[0] + 12)`) on recent untracked `_sxp` rows without `_sx`. Paired bridge switch: `/f3d-bs sxp_fix on`. Off: legacy behavior. Both twins.
- --belt-sim-split-reconcile: - `--belt-sim-split-reconcile=off`: a read (`sl`) of a splitter's input or output lane is applied as any other.
- --belt-sim-split-wake: - `--belt-sim-split-wake=off`: splitters let an item through whenever the belt rules say. On (the default):
- --belt-sim-split-wake-held: `--belt-sim-split-wake-held=off`: a splitter input whose front item a crossing hint (`bs.sx`) or a short split wait holds, with both outputs still (a quiet base), sleeps until the next read of the splitter wakes it (the owner's "stuck for a second at the splitter's input"). On (the default): it is tried again on the tick the hold ends, the tick the game moves it across. Both twins.
- --belt-sim-drop-hold: `--belt-sim-drop-hold=off`: a Z drop the bridge puts (`ie` kind 6, no inserter) closer than 64/256 tile behind the item ahead, or an item it lands closer than 64 in front of, moves with its lane as one block, keeping the short gap, so it runs up to a quarter tile ahead of the game's until a read (the owner's "initial drops cause desync"). On (the default): they stand till 64 behind the item ahead, as the game's do (measured on Factorio 2.1), the line stepped every tick meanwhile; belt_items.gd's own stand-ins never hold anything. Both twins.
- --belt-sim-hand-dedup: `--belt-sim-hand-dedup=on` (off by default; `BeltSimNative.hand_dedup`, live in the debug menu's Simulation tab, Belt verification): deduplicates re-sent hand put UIDs across a 600-tick window (`_put_seen`: a repeat `put_at` for an already-seen UID drops cleanly as `HAND_HAD` even after the item moved off or was taken from the belt) and skips overlapping spatial `take_at` calls for the same inserter within +/-1 tick (`_take_seen`, 600-tick TTL, `ins != 0`) so `ie` `EV_PICKED` and hand records at the focus square edge cannot double-take. Off: only items still present on a belt (`_uid_line`) dedup puts, and spatial takes are not deduplicated per inserter.
- --belt-sim-side-cut: `--belt-sim-side-cut=off`: a side-loaded item onto a line the simulation steps after it (Factorio's order then: the side line first) waits behind, or goes 64 behind, a main-lane item up to 61 behind the point, as before. On (the default, split-desync): it cuts in ahead of the items behind the point however close, and they stand till 64 behind it (the drop hold's rule), as Factorio 2.1 does (a real server: 37 of 37 such joins); an item ahead within 64 still puts it behind. Both twins (`BeltSimNative.side_cut`; testing: `--belt-sim-side-cut-margin=N`, how far behind the point an item must be to be cut ahead of, 1).
- --belt-sim-side-limit: `--belt-sim-side-limit=on` (off by default): a side-loaded item joins up to 63/256 tile past its point, as Factorio 2.1.24 does (docs/BELT-DETERMINISM.md 3); off: 60, as before. Live: debug menu, Simulation, Belt verification.
- --belt-sim-side-rule: `--belt-sim-side-rule=on` (off by default): a side-loaded item's place as the game's: from the point level with its lane (one less for the lane further along the main belt) a step on, then 64 behind every main-lane item that is ahead of the point or that it would land on or in front of; an item behind where it lands is no obstacle. Takes the place of `--belt-sim-side-cut`'s placement and margin. Off: as before. Live, as above.
- --belt-sim-walk: `--belt-sim-walk=on` (off by default): a line moves by the game's walk from its front (docs/BELT-DETERMINISM.md 1): a gap under 64 opens by a step a tick (one step of opening a line a tick), the item behind it standing or going back meanwhile, instead of the line moving as one block. Takes the place of the hold rules: `--belt-sim-drop-hold`'s and `--belt-sim-side-cut`'s holds and the splitter priority input's no longer act while it is on. Off: as before. With a C++ library built before the switch, on runs belt_sim.gd. Live, as above.
- --belt-sim-walk-fix: `--belt-sim-walk-fix=on` (off by default): with `--belt-sim-walk`, fixes late reads of stopped non-side-load lanes (no advancing unknown puts or resurrecting tail items) and moving wide lanes (no resurrecting tail items), keeps late inserter puts behind slower/stopped items ahead, ages late whole-group reads (`_apply_group`) by the walk (`mode 1`, `mode 2`, and `mode 0` with `pr_v > 0`), wakes `mode 2` heads and clears stale `step_put` in `_schedule`, bounds `_r4_wait` against packed items, and stops phantom advancement on side-loaded lines (`_side_read_fix`). Off: as before. Both twins. Live: debug menu, Simulation, Belt verification.
- --belt-sim-split-state: `--belt-sim-split-state=on` (off by default): a splitter side's two turns as Factorio 2.1.24 keeps them (docs/BELT-DETERMINISM.md 2). A splitter new to the simulation starts as one just built, rebuilt or upgraded does in the game: the next item into the right output, the left input first (before: "not known", which went left first). The wait rules of `--belt-sim-split-wake` (R4 and the one before it) are not applied. A lone crossing between two of the bridge's crossing hints (`bs.sx`) sets both turns, a packed row the input's. And a side whose next crossing the rules don't settle is marked (`BeltSim.split_unpredicted(unit, side)`: an output priority whose priority output is full, an output that stood full the tick before, a side fed by a line an item was put onto while it was empty, turns never set by a hint), for whoever decides which lanes still need the game's reads. Off: as before. With a C++ library built before it, the client uses `belt_sim.gd` while it is on. Live: debug menu, Simulation, Belt verification.
- --belt-sim-side-ask: `--belt-sim-side-ask=off`: as before, a side join that came out a step off (which of a side-load's two lines Factorio updates first changes as they sleep and wake) stayed off along the whole line until the next splitter's read put it right (stuck at the splitter, or gone and back ahead: the owner's split-desync video), and a late read at a side-load kept the simulation's place when it lay between the read's and a full step a tick on. On (the default): each side join asks for its lane and the next (`bre`, at most every 250 ms a lane, in view), and a read of a flowing line side-loaded onto (not the feeding line, whose front may wait at the side-load) puts its items (not held, too far from the line's end to have waited there) where they flowed to since. Both twins (`BeltSimNative.side_ask`, take_changes' `side_ask`).
- --belt-verify-groups-log: off by default. On: once a second the client prints `[belt-groups] groups G lanes L ungrouped U differ D cut C loops O soft S received R` from the bridge's lane groups (`bs` lg, `/f3d-bs grp on` on the bridge; belt_groups.gd keeps their membership, nothing else uses it): groups and lanes known, lanes the client holds in no group (splitters, loaders, actor and circuit belts are never grouped), `differ` groups with a lane that doesn't lead into the lane before it as the simulation links them (BeltSim.next_of), `cut` groups whose front the simulation leads on from into another lane (a bridge cut: the simulation's own line may or may not be cut there; it doesn't say which lanes make its lines till T2), loops, soft-cut pieces and lg records taken. The client always says `lg` in its hello (it reads them); the bridge sends none while `grp` is off.
- --belt-verify-hand: off by default (G4a; live in the debug menu, Simulation, Belt verification, "Hand puts (hsw)", `Bridge.belt_verify_hand` / `BeltItems.Job.verify_hand` / both `BeltSim` & `BeltSimNative` `verify_hand`). On: `hello` sends `hp: 1` so the bridge sends compact inserter `hsw` forecasts (`/f3d-bs hand_puts on`, `docs/BELT-DETERMINISM.md` section 12) instead of polling belt lanes around every inserter; places provisional puts from `HSW_UID0`, resolves far-lane drop projection on the main thread (`_hsw_ins`), adopts game UIDs cleanly across `sl`/`gr`/`pc`/`EV_PLACED`, handles retries up to `HAND_HOLD_MAX` (600 ticks), `BLOCKED`, `LANDED`, `TAKE` (`take_uid_at` or expanded spatial reach), `GONE`, and `ie <-> hsw` takeover (`hsw_note_ie` + `hand_dedup` source separation). Off: zero state kept and `hsw` messages are ignored, as before.
- --bridge-bs: `--bridge-bs=<key>=<value>,<key>=<value>...` (default empty = nothing sent; `bridge_bs_launch.gd`, called from `main.gd`): once the world is ready after every join the client sends `/f3d-bs <key> <value>` for each pair through the console command path (the debug menu's "bridge" ask, without needing the menu), logging `[bridge-bs] sent ...` and the bridge's reply per pair. Words are letters, digits, `_`, `.`, `-`; other pairs are skipped with a log line. The bridge's admin check applies (single-player and a server's admin pass).
- --belt-verify-sched-log: off by default. On: once a second the client prints `[belt-sched] sources N running R blocked B off O puts/s P sv hits H held D misses M jitter mean J worst W ss S beats B stale X; by kind d/p/t: sources .. hits .. misses ..` (drills with their productivity bars, machine chains' puts, takes) from the bridge's drills' and machine chains' schedule (`bs` ss / sv / sb, `/f3d-bs sched on` and `sched_send on` on the bridge; belt_sched.gd keeps it, nothing else uses it): sources known by state, the puts a second their rates predict, the bridge's checks' hits, held puts (its spot taken: the put came when room came, the cycle going on from it) and misses, the ticks between each check's put and the put the client's table predicted for it (mean, worst), ss records taken, beats and beats whose seq the table hasn't (a lost ss or sv). The client always says `ss` in its hello; the bridge sends none while `sched_send` is off.
- --belt-verify-summary: off by default. On: the hello says `gs`, asking the bridge for its lane groups' summaries (`bs` gs; the bridge sends them only with `/f3d-bs grp` and `grp_sum` on); belt_groups.gd keeps the last one a group, and (belt-predict P7, verify before apply) each is a claim the simulation checks at its tick, before that tick's reads (queue kind 8, both twins): agreement (the same count, the same kinds and stacks in order, the front item within one tick's travel of the front lane: compared at the summary's own tick a right simulation is exact, and a tick off is under 0.13 tile on any belt) stamps the group's lanes verified at that tick, and a per-lane read (`sl`, `pc`, `sh`) of a verified lane at that tick that would change nothing drawn (kinds, stacks, places within a tick's travel; ids not looked at), or one older than a later verification, is skipped; a summary for a tick the simulation passed is late (never a mismatch); within 6 ticks of a put, take or build on the group a disagreement counts as pending; else a mismatch, which with --belt-verify-atomic asks for the group whole. Nothing drawn is taken off on a mismatch alone. Live in the debug menu's Simulation page, Belt verification ("Group summaries", the hello at the next hello; "Bridge summaries" there sends `/f3d-bs grp on` + `grp_sum on|off` + `grp_read on|off`).
- --belt-verify-summary-log: off by default. On: each summary is compared with the simulation at its tick (the job steps to each summary's tick on the way, as it does for drops: the lines move the same) and once a second the client prints `[belt-gsum] <light|full>_<outcome> N ... | pending P taken T | total ...`: `agree`, `agree_read` (a lane of the group read on that very tick, so the read put it there), `mismatch`, `mismatch_read`, `late` (a summary for a tick the simulation had passed: never a mismatch), `unknown` (a lane's line waiting to be made again), `nogroup` (no `lg` for it), and what differed first (`by_count`, `by_front`, `by_pos`, `by_hash`). `=detail` also prints `[belt-gsum-r] tick gid cause outcome x y n ours/theirs lanes L` a summary (x y: the front lane's first point in tiles, for sorting by region). Changes nothing drawn. With --belt-verify-summary on as well, the simulation's own counts instead, a line a second: `[belt-verify] agree_light, agree_full, mismatch, late, pending, unknown, by_count / by_hash / by_pos, skip_read / skip_check / skip_hold / skip_old (reads skipped as agreeing), group_applied, group_lanes, group_changed, rw_all (reads that changed a lane), rw_untouched (of those, lanes with no put, take or build in the 60 ticks before), reads_asked, reads_reasked, reads_applied, reads_timed_out, reads_dropped, nogroup, verified_lanes, grouped_lanes | waiting W | total ...`. Live in the debug menu ("Compare summaries").
- --belt-verify-groups: off by default. On: the simulation's lines (both twins' `_joinable`) also end where the bridge's lane groups (`lg`) end, but at a soft cut (the 256-lane pieces of one chain), so one line is one group; lanes the bridge hasn't grouped join as before. Off: the lines as before (the group membership is still passed to the simulation, unused). Live in the debug menu ("Lines as groups"; the lines round grouped lanes are made again).
- --belt-verify-lane: off by default. On: every read of a lane the bridge has in a group (`sl` of any cause, `pc`, `sh`), on its own tick, is first compared with the simulation's lane as drawn: the same count, the same kinds and stacks in order, every place within one tick's travel of the lane (compared at the read's own tick, so a right simulation is exact; a tick off is at most 0.125 tile on a turbo belt, under what the belt truth test counts as drawn (0.25), and covers the bridge's rounding); a check: the same count, front and back within a tick's travel. Agreeing, the lane is not rewritten: the simulation's items take the game's ids where they are (their drawn number goes with them, the old ids leave the belts; an id already elsewhere on the belts is left), the lane is stamped verified, counted as `skip_read` / `skip_check` / `skip_hold` (`read.skipped_agreeing` in the readout); otherwise the read applies as before. Lanes of a group the client has unsettled (below) and lanes in no group: as before. The hello says `vl`. Live in the debug menu ("Verify lane reads"). (Replaces round 1's rule, a lane verified by a summary at the read's tick or later, which met 21 reads in 177 s.)
- --belt-verify-exact: off by default. On: exact verify-before-apply (`BeltSimNative.verify_exact`, `exact_gre` when whole-group reads are enabled; hello sends `lg=1` and `gr=1` without `vl`): every `sl`, `sh`, `pc`, and `gr` read on its own tick is checked against the simulation within 1/256 tile rounding tolerance ONLY (never `l_step`). Exact matches adopt the game's ids with 0 rewrites (`verify_exact_ok`, `read.verify_exact_ok`) and keep `sh` splitter input holds stamped; mismatches (`verify_exact_mismatch`, `read.verify_exact_mismatch`) rebuild single-lane or fully-covered multi-lane lines atomically at `now`, or request the whole group via `gre` (`take_exact_gre()`) when grouped with `exact_gre`, falling back to `_apply_load` + sibling `bre` + `verify_exact_partial_fb` (`read.verify_exact_partial_fb`) when `grp_read` is not enabled. A partial-line read or check defers waiting for `gr` only once the bridge has served at least one `gr` (`BeltSimNative.exact_gr_served`), never for unsettled groups, and waits at most 30 ticks (`EXACT_WAIT`), then applies at its own tick unless superseded (`verify_stats`: `verify_exact_waited`, `verify_exact_released`, `verify_exact_release_dropped`). Live in the debug menu ("Exact verify reads"; C++ only: refused with belt_sim.gd).
- --belt-verify-cert: off by default. On: requests bridge certainty reads in `hello` (`cr=1, lg=1, gs=1, gr=1`, without forcing `vl`), enables `verify_exact`, `exact_gre` (unless `gre_unavailable`), and `verify_summary` (when `claims_on`), tightens exact `gs` claim checks in `BeltSimNative::_apply_claim` (`tol = 1`, checks cumulative id hash `ih == q.e` over all items in the `full`/`light` summary), and reads `wb.cr` into `BeltVerifyStats` `cert.*` (`uncertain_groups`, `uncertain_lanes`, `checks`, `ok`, `drift`, `stale_max`, `lat_max`, `min_score`) while routing local exact `ok`/`drift` totals to `cert.local_ok`/`cert.local_drift`. Bridge side toggled live via `/f3d-bs cert_reads` or Debug menu ("Bridge certainty reads"). C++ only: refused with `belt_sim.gd`.
- --belt-verify-atomic: off by default; with --belt-verify-summary. On: the hello says `gr`, and a group whose claim is a mismatch is asked for whole (`gre`, 32 ids a message, never a second while one waits); its `gr` lanes are kept until all have come, then the simulation swaps the group's lanes on the read's tick (queue kind 9: those lanes' items exactly, items of the read elsewhere moved in, others on the line kept, aged to the simulation's tick if late) and stamps them verified; a part missing after 30 of the bridge's ticks asks once more, then the read is dropped; a group dissolved meanwhile drops its read (the same group sent again with its lanes keeps it). Back-off: after a group is asked for, it is asked again only after 60 of the bridge's ticks, then 120, 240, 480, 600 at most while it keeps mismatching; a mismatch within that time is held and the group is unsettled: not asked for again, its lanes' reads apply as before (not checked) until a summary of it agrees past its back-off (the gap is kept, so a group that keeps going wrong is asked at most every 600 ticks); and at most 4 group reads are asked in 60 of the bridge's ticks for all groups together (the rest unsettled), so the reads cost a few KB/s at most. A group read's items are aged to the simulation's tick only when its line flows. Needs the bridge's `/f3d-bs grp_read`. Off: mismatches only counted. Live in the debug menu ("Ask whole groups"; the hello at the next hello).
- --belt-verify-hud: off by default; dev tools only (ignored without `Settings.dev_tools()`), also live in the debug menu's Simulation tab, Belt verification, "Corrections readout". On: a corner panel (belt_verify_hud.gd, four updates a second, no node and no counting when off) lists the counters of belt_verify_stats.gd, a line each with its total and its rate over the last 5 s (levels without a rate), grouped by the name's prefix (`pred.`, `sum.`, `grp.`, `read.`, `sched.`, `net.`, others after), with "belt corrections /s" on top: the sum of the rates of the counters that changed a drawn item other than the simulation's own stepping (the list `CORRECTIONS` in belt_verify_stats.gd): `read.replaced` (a lane dropped on a replacing lane's read), `read.asked` (lanes asked of the bridge again), `sched.misses` (the schedule's checks that missed), and, as the branches that write them are merged, `read.rewrites`, `read.rewrites_same`, `pred.adopted_moved`, `pred.late`, `pred.removed`, `sum.mismatch`, `sum.late`. Shown but not part of it: `read.changes`, `renewed`, `coalesced`, `removed_lanes`, `removed_items`, `ie` (the bridge's takes and puts), `sched.*` totals, `grp.*` levels (groups, lanes, differ, cut), `net.kb` (every datagram the bridge delivered, KB, not only `bs`). The registry's names are listed at the top of belt_verify_stats.gd; a module writes `BeltVerifyStats.add(name, n)`, `set_total` or `set_value` and the panel lists it at once.
- --belt-verify-ease: off by default (belt-predict P9; live in the debug menu's Simulation page, "Belt verification", "Corrections ease"). On: when the simulation corrects an item that is drawn (a late read, an adopted prediction, a group replaced: same unique id, a new place on its lane or the next or previous one), the item slides from where it is drawn onto its new motion instead of jumping: the offset eases out (smoothstep) at most `--belt-verify-ease-rate` belt steps a tick on top of the item's own motion and never over 0.07 tile a tick (0.14 tile a 30 fps frame), worked out in ticks so 30, 60 and 240 fps draw it alike; backwards while the item moves it slows but never goes back over the ground, and backwards by more than a quarter tile it stands where it is drawn until its belt comes up to it; a standing item eases either way. Corrections under 1/64 tile are taken as they are, over `--belt-verify-ease-max` snap. Its record is the eased path, so motion vectors (TAA, FSR, DLSS) follow what is drawn. Not on lanes the packed-lane lattice draws (they draw no item of their own; their own rules keep a row whole) nor far icons (no per-item identity); not through a side-load (`--belt-side-glide` slides those). C++ draw and the GDScript fallback alike (`BeltDrawNative::_ease`, `belt_items.gd` `Job._ease`). Off: exactly as before.
- --belt-verify-ease-rate: `--belt-verify-ease-rate=<x>` (0.25-8, default 2): with `--belt-verify-ease`, the most belt steps (the belt's own travel a tick) an eased item moves a tick on top of its motion (0.07 tile a tick at most whatever this says).
- --belt-verify-ease-max: `--belt-verify-ease-max=<tiles>` (default 1.5): with `--belt-verify-ease`, a correction larger than this snaps as before (easing that far reads as a fast item).
- --belt-verify-keep: off by default (belt-predict P9; live in the debug menu's Simulation page, "Belt verification", "Keep until confirmed"). On (`--belt-verify-keep` or `=<ticks>`, default 12): an item the simulation drops while it is drawn inside the loaded square, without the game confirming it (the simulation's change list says why: `gone_why` 1 for a take the game made, a pickup, an inserter's take; its belt removed counts as confirmed too), is drawn on with its lane for that many ticks (its record hides it on the tick) and then goes; one that comes back with the same unique id within them goes on from where it is drawn (eased with `--belt-verify-ease`) instead of popping out and in; a confirmed one goes at once. Off: exactly as before.
- --belt-verify-predict: off by default (off = as before: the schedule is only kept and logged). On (live: debug menu, Simulation, Belt verification, "Predicted drill puts"; `tools/belt_truth.py --toggle <t>:client:predict=on`): belt-predict P3, the client predicts the drills' puts from the bridge's schedule (`bs` ss / sv, needs `/f3d-bs sched on` and `sched_send on`): belt_predict.gd puts each source's item into the belt simulation (BeltSim / BeltSimNative `pred_put_at`, queue kind 8, ids from 2^36) on the tick and at the lane and line position the game's item is first on its belt (t0 + floor((k * 2^24 - prog0) / rate) + 2), by the game's put rules there (an item within 64 in front: 64 behind it, the item behind squeezed; no room: no put, tried each tick, the put the first tick with room, the source's cycle going on from it; a drill and its productivity bar wrapping on one read: one on that tick, the other the next, both later puts a tick on). A read of the lane naming the game's new item (or the check, `sv`, kind 9) gives ours its id where it is (in place within 16/256 tile, else the read moves it); a read of that tick that came first means no prediction (late); a predicted item goes only when the game says twice it isn't there (the check's miss and a read, or two reads of later ticks); a miss's new parameters are taken at once, a source a read found wrong waits for new ones. On, the hello says `sp` 1, so the bridge's `/f3d-bs sched_noread` (off by default) can leave the drop lanes' reads out: an `sv` that comes before the simulation reached its put waits for it, and a put nothing named for 120 ticks has its lane asked for once (belt-predict P8).
- --belt-verify-drill-drift: `--belt-verify-drill-drift=on` (off by default; `BeltPredict.drill_drift`, live in the debug menu's Simulation tab, Belt verification): when a drill `sv` carries `(count, front)` (`sv.size() >= 6` and `sv[4] >= 0`), compares against `BeltSimNative.lane_count_front` at the check tick (`sv[2]`). If `count` differs or `abs(sim_front - sv_front) > 1`, queues a rate-limited `bre` ask for the drill's drop lane (at most once per 120 ticks per lane) and counts `pred.drill_drift_asked` in `BeltVerifyStats`. Off: `sv[4..5]` is not checked for drift.
- --belt-verify-mach: off by default (off = as before P5: the machine chains in the schedule, `ss` kinds 4 and 5, are left alone; before, the drill predictor took them for drills' puts when the bridge's `sched_mach` was on). Needs --belt-verify-predict. On (live: debug menu, Simulation, Belt verification, "Predicted machine chains"): belt-predict P5's client half (belt_predict.gd, BeltSim / BeltSimNative `pred_take_at` / `pred_untake_at` / `pred_take_cancel`, queue kinds 10 and 11): a put chain's put goes in as a drill's (its stack from `ss`; held for room: put the tick room comes, its cycle going on from that put); a take chain's take removes, on its tick, the item the game's rule takes off the client's lane (the hindmost of the kind `ss` names, as the lane stood the tick before: docs/BELT-DETERMINISM.md section 10; one within a step of the lane's end came onto it this tick on a flowing line and stood there on a line asleep; on a line partly moving the take is unsure: nothing taken till the check names the item, `pred.take_unsure`), kept in the simulation's take records (600 ticks) and the source's ring (8): when the check's `sv` names another item ours goes back where it would now be (beside the item it had in front, as far as that moved since) and the named one goes, or, when the named one is drawn within a slot of that place and of the same kind, the named one takes our item's id there (in place, nothing seen to change); counted `pred.take_swapped` (`pred.take_swap_moved` for the visible ones, a correction in the readout's headline). One rule against doubling with the inserters' own events (`ie`, the hands' square): an inserter with an `ie` event within 3 of its chain's periods (120 ticks at least) of a planned tick, and no `ie` gone since, is left to its events (nothing made, its plan only checked: `pred.ie_live`, `pred.ie_verified`, `pred.ie_off`); an `ie` that comes after ours was made adopts our put (the game's item takes its id, no second) or puts our take back (cancels it when not yet made) (`pred.ie_conflict`). A chain in state 1-3 (handed back to polling by the bridge) is not predicted till an `ss` / `sv` says 0 again; a miss's new parameters are taken at once. The hello says `spm` 1 with `sp`, so the bridge's `sched_noread` leaves the chains' reads out too. The predictor's log line (--belt-verify-predict-log) gains a chains part; --belt-verify-hud lists `pred.*` (see belt_verify_stats.gd).
- --belt-verify-loader: off by default (off = as before P4's client half: loaders' items come with the reads only). Needs --belt-verify-predict. On (live: debug menu, Simulation, Belt verification, "Predicted loaders"): belt-predict P4's client half (belt_predict.gd sets each `ss` kind 2 / 3 source on the simulation, BeltSim / BeltSimNative `loader_set`, run inside the step by `_loader_step` after the lines, no event a put): a filling loader puts on each lane the tick the newest item of that lane (on the loader's lane, else at the back of the belt in front) is at 56/256 or less, one stack-1 item at it + 64 (120 when none is that near: a start or resume), none while backed up, one each time room opens (measured: docs/BELT-DETERMINISM.md section 11; yellow every 8 ticks, red 4, blue 3, 3, 2 at 112, 104, 120); a draining loader takes each item the tick after it is within 40/256 of its lane's end; a source in state 1-3 (empty, blocked, full: handed back to the watch) makes nothing, its items standing by the reads. Not run (left to the reads): a belt in front of another speed, one with side-loads, none in front. Ids from 2^36 + 2^35; the game's taken from the bridge's unread check (`sv` hit 9: each lane's newest put, our count checked: another count is a miss and the lanes are asked for), a read naming an item of the kind at the place, or a drift check naming the front / back there. Counters `pred.loader_put`, `pred.loader_take`, `pred.loader_adopted`, `pred.loader_miss` (--belt-verify-hud), a loaders line in --belt-verify-predict-log. The hello says `spl` 1 with `sp`, so the bridge's `sched_noread` leaves the scheduled loaders' reads out too.
- --belt-verify-split-quiet: off by default (`--belt-verify-split-quiet=on`, live in debug menu, Simulation, Belt verification, "Quiet settled splitters"). Needs `--belt-sim-split-hints` (forced off with a log line if `--belt-sim-split-hints=off`). On: hello sends `sq=1` (toggling live re-sends hello immediately when `world_ready`), activates splitter turn-learning rules (`BeltSim` and `BeltSimNative` `split_quiet`) without mutating `--belt-sim-split-state`, settles splitter sides without output priority (`outp == 0`) after 2 crossing hints, ignores packed rows emitted during verification windows (`at_tick >= settled_at`), verifies window hints (`_check_sq_hints`) and splitter `sl`/`pc` reads against the simulation, and directly queues `bre` (`split_ask`) bypassing `lat_no_bre`/`ask_view` while unsettling that side for 60 ticks. Counters `split.settled` (gauge), `split.hints`, `split.verified_ok`, `split.mismatch`, `split.bre` in `--belt-verify-hud` (`split.bre` is not added to `CORRECTIONS`, as `read.asked` already counts `resend`). Off: unchanged (`--belt-verify-split-quiet=off`).
- --belt-verify-mach-rule: `--belt-verify-mach-rule=old`: a take chain's first rule (on a packed lane the 4th item from the front, else the front one; wrong in a third of takes at station M); default: the game's (the hindmost the tick before). BeltSim / BeltSimNative `take_rule_old`.
- --belt-verify-predict-log: off by default. On: once a second `[belt-predict] sources S predicted P adopted in place A moved M (mean, worst /256) late L removed R held H (ticks) absent X left Y | sv V adopted by sv in place I moved O waited for put W unverified asks Q | drill .. bonus ..` (per kind: predicted/same/moved/late/removed; the sv part: checks taken, adoptions by an sv's id, sv kept for a put not yet reached, unverified lanes asked for).
- --belt-sim-take-edge: Take past the edge (`--belt-sim-take-edge`), Open lattice ends (`--belt-draw-lattice-open`), Clean handover
- --belt-sim-take-first: and BeltSimNative alike. Nothing is saved. Left out, as they need a restart: `--belt-sim-take-first` and
- --belt-sim-take-line: `--belt-sim-take-line` (the simulation queues takes and reads for them, left waiting if flipped), the lattice and
- --belt-sim-ug-guard: - `--belt-sim-ug-guard=off`: an underground's hidden tunnel lane the bridge sends no next for (`lm` next 0: an
- --belt-surface-blend: over the top ("chevrons pointing both ways"). `--belt-surface-blend=on` keeps it blended, as before
- --belt-surface-clock: - `--belt-surface-clock=wall`: scrolls belt surface slats and chevrons on wall clock `f3d_time` instead of the drawn belt clock (`f3d_belt_surface_time`, the default).
- --belt-walk-handover: off by default (`--belt-walk-handover`, live in the debug menu's Simulation tab, "Belt verification", "Walk handover"). On: newly-loaded lanes spawn initial `sl` items at `show_at = now` instead of holding them in `waiting` until `_drawn >= t0` (and `_apply_early` erases promoted items from `kept`), `BeltSimNative::_apply_check` marks agreed checks as snapped (`_mark_snap`), `BeltDrawNative::_keep_or_drop` keeps `kept` items inside `sq` only while `snapped_lanes` lacks the lane, `fresh_lanes` still contains it, and the lane has no live drawn item yet, `BeltSimNative::set_lane_at` skips `far_load_quantum` deferral within `_win` expanded by `16` tiles, `BeltItems` keeps `handover_sq` monotonically matched to `applied_t` via `square_ticks` (seeding `[0, state.square]`, holding `square_ticks[0][1]` before the earliest entry, never shrinking by `unapplied_lanes`), and `hello` sends `wlp` so `/f3d-bs walk_load_prio` serves this client. Off: nothing accumulates (`square_ticks`, `unapplied_lanes`, `_sl_tick`, `_snap_applied`, `fresh_lanes`/`snapped_lanes`), and toggling off live clears accumulated state. (C++ only: refused with belt_sim.gd.)
- --belts: lane reads: `--belts 40 --queue 36 --take 25 --feed 6 --ticks 2400 --hands-radius 4`, replayed with
- --bench: [rec.json] [--bench] [--tile=N]` starts from the recording's first tick, steps on by itself given only what
- --binary: the client runs them (`--binary`: each part written as a binary frame and read back first, as from a bridge
- --binary-messages: - `--binary-messages=off`: the hello leaves `bin` out and the bridge sends everything as JSON text, as before.
- --blend-clip: everywhere) stays blended, and built-in packs are unchanged. `--blend-clip=off` keeps it blended.
- --blueprint-nudge: - `--blueprint-nudge=off`: no keys for a held blueprint, and an absolutely snapped one drawn round its grid cell's middle, as before. On (the default, QOL-GAPS B4): Factorio's *Move blueprint entities* (Shift+arrows) and *Move blueprint absolute grid* (Ctrl+arrows) move a held blueprint's (or book page's) entities, or its absolute grid, a tile, and *Toggle blueprint snap to grid* (unbound by default, as 2.1.7's) turns its snapping off or back on with Factorio's message; the moves act only with absolute snapping (as Wube's staff describe them). The changed blueprint is written back to its stack. An absolutely snapped blueprint is drawn where 2.1.24 builds it: each entity at its blueprint position from the grid cell's corner (`blueprint_nudge.gd`).
- --bridge: server/data/script-output/f3d-ih-trace.jsonl, off by default) `python tools/inserter_check.py --bridge
- --bridge-governor: - `--bridge-governor=on|off` (on): the client reports its UPS to the bridge and stands down in the knobs the bridge governs (see Bridge governor above); `off` gives the client-only Hold 60 UPS back.
- --bs: --bs --capture` instead of Zenith (no Godot, no screenshots: for bridge-only runs; `--stand-in-cap`,
- --budget-floor-cap: `--budget-floor-cap=off` restores uncapped stacking of non-`messages` `FrameBudget` floors instead of capping them at 3500 us while reserving at least 1500 us for `REDUCERS`.
- --budget-hard-cap: - `--budget-hard-cap=off`: restore legacy unbounded `FrameBudget` floor stacking across low-priority systems once total work hits the frame ceiling.
- --budget-predict: - `--budget-predict=off`: sliced systems check only the clock between items. On (default): messages (by type), far belt icons (`lanes`), Distant Horizon section...
- --budget-spent: - `--budget-spent=off`: grants ignore the frame's other (unbudgeted) scripts' time already spent this frame. On (default): what they spent past their usual shar...
- --build-apply-deadline: - `--build-apply-deadline=off`: a chunk's build fills all its MultiMeshes in one go once its records
- --build-parts: - `--build-parts=each`: a chunk is built again on each `ents` part of its snapshot, as before. On:
- --queue-order: `--queue-order=old`: the build queues (pending, part-way, live and dirty chunks, finished prep jobs) sorted with `sort_custom(nearer)` and the terrain jobs by `[rank, coord]` arrays, as before. On (default): one packed key a chunk (`(live?0:1)<<62 | rank<<20 | index`) sorted natively, the same order but ties by place; dirty chunks that would only be passed over (building, prep job queued, snapshot still coming, replaying) left out before ranking.
- --build-rec-cache: ...ol` for chunks with `>= 48` instances. `--build-rec-cache=off` and `--chunk-mm-worker=off` restore uncached main-thread builds.
- --burner-fx: - `--burner-fx=on|off` (on): while a burner inserter whose model has a glowing burner (Vasillo's; the built-in
- --burner-scan: - `--burner-scan=old`: the burner inserters' wisps and crackle (`burner_fx.gd` `scan`, four times a second from `fx.gd` `_scan`) look at every moving inserter hand loaded, as before. On (default): only the inserters of the chunks within 30 tiles of the listener (a per-chunk list kept from the world's `entities_changed`); the same burners burn (perf-world-8, `client/tests/fluids_burner_scan_test.gd`).
- --cam: `--cap=N` for an Items in 3D cap of N, and `--cam=x,z` for a drifting camera leading it, so both paths'
- --camera-cone: ...fault** (it has not been run in play): `--camera-cone=on` tries it; its chunk boxes grow with Terrain Elevation's hills (`GroundHeight.lift_range()`) and it sen...
- --camera-min-pitch: `--camera-min-pitch=old` restores the old 20° minimum camera tilt floor in regular angled view (default 2°).
- --cap: `--cap=N` for an Items in 3D cap of N, and `--cam=x,z` for a drifting camera leading it, so both paths'
- --capture: --bs --capture` instead of Zenith (no Godot, no screenshots: for bridge-only runs; `--stand-in-cap`,
- --char-lod-zoom: ...s.gd`, `far_chunks.gd`, `ao_zoom.gd`): `--char-lod-zoom=off` restores fixed character-anchored LOD, belt stand-in, far-chunk merge, and SSAO distances that igno...
- --character-rig: `--character-rig=old` forces the legacy 11-bone Wube character rig (`character_pose.gd`) even when the active model pack supplies a rigged glTF character (`character_gltf.gd`). The Zenith pack's engineer is off by default anyway (`[model_packs] disabled` `zip:Zenith.zip` `character`; Model packs window Enable/Disable).
- --rig-gun: `--rig-gun=pistol` gives Vasillo's rigged engineer the pack's `character-pistol` for every weapon, holstered on its back between shots, as before; by default it holds Factorio's one gun (`avatar.gd` `_make_gun()`, as Factorio's character sheets draw one gun for all hand weapons) in the right hand only while shooting.
- --rig-muzzle: `--rig-muzzle=old` gives shots from the rigged engineer the hills' height twice (the rig's node is lifted onto the hills and the shots' shaders lift again), as before; by default `avatar.gd` `muzzle_position()` is flat like the old engineer's.
- --vehicle-sound: vehicles play every `main_sounds` layer of their prototype's `working_sound`, read from the install at run time (the tank's engine driving, tracks and idle engine; the car's engine driving and idle engine; a mod's vehicle the install doesn't define takes its type's base vehicle's), volume and pitch per layer from the vehicle's activity (`vehicle_sounds.gd`: activity = speed over the fastest seen for that prototype, at least 8 tiles/s; Factorio's docs define neither activity nor the modifiers' formula, read as activity x multiplier + offset clamped to minimum..maximum, `inverted` its reciprocal, volume at most the file's own), while it moves or someone sits in it. `--vehicle-sound=old` = before: the first layer only (the tank's driving loop), at one pitch, from fx.gd's table. Activity is now the speed in tiles a tick (LuaEntity.speed's unit; not in Factorio's docs, the reading the prototypes' numbers fit: the tank's driving and tracks layers from their file's volume standing to about twice it at top speed, its driving pitch at 1.2 from about 29 km/h); `--vehicle-sound=top` = the first layered reading (speed over the fastest seen, at least 8 tiles/s, volume held at the file's own: driving layers never louder with speed, top pitch at a crawl).
- --vehicle-sound-follow: a vehicle's loop voices (`v<unit>`, `v<unit>:<layer>`) are moved onto the vehicle as drawn every frame (`sfx.place_loops`, fx.gd `_vehicle_voice_at`); placed only at the 0.25 s sound scans they stood behind a moving vehicle and jumped onto it four times a second, a pulse in loudness and side at a fixed rate while it moved, whatever the speed. `--vehicle-sound-follow=off` = placed at scans as before.
- --vehicle-run: `--vehicle-run=on` lets the character's run cycle and its footfall count go on in a vehicle (`me` `w` stays 1 a few ticks after getting in), as before; by default it runs only on foot.
- --look-packs: `--look-packs=off`: model packs paired with a look (a look's `model_pack`, a pack.json `look`) are never switched with the look (as Settings > Graphics "Model packs follow look" off).
- --pack-icons: `--pack-icons=off|on`: packs' UI icons off or on for the run whatever Settings > Interface "Custom item icons from model packs" (`[interface] pack_icons`, on: as before) says.
- --ui-skin: `--ui-skin=<factorio|auto|cozy|cell-shaded|midnight>`: the UI skin for the run (`[interface] ui_skin`, default `factorio`: Factorio's own UI as before; `auto` follows the look).
- --chunk-disk-cache: - `--chunk-disk-cache=off` / `--chunk-disk-cache-mb=<N>` (Settings > Graphics `"chunk_disk_cache"`, default on / `512 MB`): disable or cap the persistent Zstd 1...
- --chunk-disk-cache-async: - `--chunk-disk-cache-async=off`: restore legacy main-thread disk-cache JSON stringification and region encoding instead of background `WorkerThreadPool` encodi...
- --chunk-disk-cache-mb: - `--chunk-disk-cache=off` / `--chunk-disk-cache-mb=<N>` (Settings > Graphics `"chunk_disk_cache"`, default on / `512 MB`): disable or cap the persistent Zstd 1...
- --chunk-mm-worker: ...instances. `--build-rec-cache=off` and `--chunk-mm-worker=off` restore uncached main-thread builds.
- --circuit-wire-select: `--circuit-wire-select=off`: the R / G in a circuit connection window's Input and Output headers only show which wires the entity is on, as before; on (the default) they choose the wires that section reads or sends to (2.1.7's `input_networks` / `output_networks`, set at once with `set_cc`) wherever the entity's behaviour has the choice (`circuit_window.gd`).
- --client-arg: running after writing the file, so `tools/belt_view_check.py --client-arg=--stutter-probe=<out>@join
- --client-setting: ...draw-dump on|off] [--client-arg=<arg>] [--client-setting=<key>=<value>]`. It starts that checkout's server on a copy of its `server/saves/zt.zip`
- --cliff-fit: ...at ground or no cliff near: as before. `--cliff-fit=off`: the rock on the low ground at its own height and the blocks on the terraced ground, as before. Terrain...
- --cliff-ground-normal: ...ves' and the distant horizon's levels. `--cliff-ground-normal=old`: as before. Terrain Elevation 0.1.8 fixes the field's own groove there (*Step follows the roc...
- --cliff-ground-tint: ...player's floor or the shore's shelves. `--cliff-ground-tint=off`: no tint. The tint is ragged scree (patches with a broken edge, colours between `#61492f` and t...
- --cliff-low-shadow: ... foot (cliffs near black in daylight). `--cliff-low-shadow=old` lifts them by the terraced ground as before.
- --cliff-pieces: ... at its cell's edge, so any joins any. `--cliff-pieces=old` draws the first pieces (separate columns on a ridge, kept as `cliff-<piece>-old.glb`, never picked a...
- --cliff-scree-look: ...492f` and the wall's apron `#7a6040`); `--cliff-scree-look=old`: the even band as before. Terrain Elevation 0.1.7 gives the channel (its setting *Bare ground by...
- --cliff-wall: ...all** (`cliff_wall.gd`; on by default; `--cliff-wall=off` or Settings → Graphics → *Cliffs as one wall* off gives the pack's pieces, `--cliff-wall=on` forces th...
- --clipboard-history: - `--clipboard-history=off`: Shift+mouse wheel while pasting zooms, as before. On (the default, QOL-GAPS B3): it steps through the bridge's last 20 copies (Factorio's *Next clipboard* Shift+wheel up, *Previous clipboard* down; also bindable keys), each `clip_cycle` answered with that copy's `clip`. The bridge's side: `/f3d-perf clip_history`.
- --cloud-ray-opt: `--cloud-ray-opt=off` restores fixed volumetric cloud empty-space raymarch stepping and unconditionally samples 3D detail fetches in `cinematic_grade.gdshader`.
- --coalesce-scan: `--coalesce-scan=full`: the coalescing pass over the bridge's bulk queue (bridge.gd `_coalesce_skips`, every frame of `_drain` and again after each barrier handled) reads every waiting message's Dictionary twice, as before. Default `kinds`: a byte beside each message queued (`_waiting_kind`: plain, snapshot, barrier) and a count of the snapshots waiting; the pass is skipped while the count is 0 (the usual backlog: reliable chunk/ents only) and otherwise touches only the snapshot messages. Same skips either way (tests/bridge_coalesce_scan_test.gd); stats `coalesce_scans` / `coalesce_skipped` count the passes.
- --route-budget-msec: `--route-budget-msec=N` (3): the bridge's main thread routes the parsing thread's datagrams into its queues (bridge.gd `_route_parsed`: the reorder gate, the sequence check, the lanes' books, about 6 µs a message) for at most N ms a frame, at least one datagram, the rest kept whole and in order for the next frame (their read times stay, so `--message-catchup` sees them as old as they are; stats `route_deferred` counts them). `0`: every datagram read since the last frame routed in that frame, as before, where a long frame's backlog came as one spike (4,400 messages: 27 ms). The messages' handling itself was budgeted already (`messages` slice); only the fast lanes' messages in a deferred datagram (`me`, interactions) reach their handlers a frame later, and only on such a burst.
- --coalesce-updates: - `--coalesce-updates=off`: disables live fast-lane routing (`_live_waiting`: `ie` when `_chunk_waiting` is empty, plus
- --collect-cache: `--collect-cache=off`: every chunk build walks its records and the far merge's gather reads them one by one, as before (on: a build kept for the view alone and the far gather read the lists the last build kept; [Chunk streaming](#chunk-streaming-the-views-direction-the-area-cache)).
- --collector-cache: `--collector-cache=off`: every part of an asteroid collector's arm (head, two fingers, 24 links, per arm) worked out from scratch each frame and every extra arm's instance written each frame, as before (`collectors.gd`). On (default): an arm's curve is worked out once while its head, fingers and collector stand as they were and its parts' transforms are kept, and extra arms' MultiMesh instances are written only where they changed; the same transforms (ui_test `_collectors`).
- --timed-shaders-ahead: `--timed-shaders-ahead=off`: the TIME variants of the model shaders (`looks.gd` `timed_shader`, for idle creatures such as biter spawners and worms) made where first asked for, on the main thread inside that model's make, as before (a new Shader's code and its uniform list, a wait on the render thread: 30-140 ms frames mid-flight). On (default): made on a worker after the join and taken from it.
- --tree-shape: `--tree-shape=off`: a tree the record cache doesn't hold (a chunk's first build) resolved in GDScript (`chunk_view.gd` `_walk_rec`), as before. On (default, with `--walk-shape`): a tree whose prototype, direction and model variant a build already resolved gets its row in `ChunkBuildNative.collect_rows` from a tree template (mesh, parts and NatureLooks' variations), its own transform made there from its position's hash as `_model_transform` makes it (variation, size, yaw, fallen trees); the same transforms bit for bit (`chunk_build_native_test` `_tree_parity`). A DLL without `tree_xform`: as off.
- --far-snap-fast: `--far-snap-fast=off`: `belt_lanes.gd` `take_snapshots` looks each handed-over lane's belt up in its chunk and the eight beside it (`_rec_near`, nine chunk lookups a lane) even when its summary is unknown, as before. On (default): the loaded chunks around each lane's chunk are found once a call and a lane with an unknown summary asks (`bfr`) without the lookup; the same far entries, icons and asks (`ui_test` `_far_snap_fast`). A fly's hand-over of 1,500-4,400 lanes in unloaded chunks took 9-18 ms in one frame, now 1-2 ms.
- --stream-joint: `--stream-joint=off`: the bridge's budgeted messages and World's chunk builds take only `frame_budget.gd`'s pool grants, as before. On (default): the two share one allowance of 3.5 ms a frame (`JOINT_USEC`): whichever asks second gets at most what the first left (floors: messages 1 ms, builds 0.5 ms), and with it used up the build starts no new chunk its typical first-build cost says won't fit (at most 20 frames in a row). Never clipped: `behind` catch-ups, a screenshot's boost, every other system, and the `me`, priority, live and belt messages (drained before the budgeted loop). Tested in `spikes_b_test` `_stream_joint`.
- --gh-blocks-slice: off by default (as before): a new ground-height field's changed blocks have their node lists walked and the first 3 ms of their nodes' culling boxes redone in `ground_height.gd` `set_field`'s own frame (`gh_blocks`: 24-28 frames a 4K fly of 3-16 ms). `--gh-blocks-slice=on`: `_set_grid` only queues the changed blocks; from the next frame their lists are walked and their nodes' boxes redone 1.5 ms a frame (`BLOCKS_SLICE_USEC`), blocks first. Heights, versions and the final boxes are the same; a node's box follows its blocks' new range a few frames later. On removed the spikes (worst 2.8 ms) but its 1.5 ms slices added frames over 16.7 ms on the fly, so it stays off. Tested in `ground_blocks_test`.
- --anim-write-hoist: `--anim-write-hoist=off`: the animator's custom-data write (`anim.gd` `_write`) asks for every instance whether its part is always moving, a splitter roller or starts out of step (string searches on the model's name), as before. On (default): worked out once a group and kept on it (a group's part never changes); the same values written.
- --crafting-rebuild: - `--crafting-rebuild=old`: the crafting tab's recipe grid is freed and made again on every recipes_changed (each `craftable`, `rdet`, `recipes`), 8-12 ms an open in play, as before (default: when the groups, shown tab, search and that tab's recipes are unchanged the slots are kept and only their counts, red, ghost and tooltips updated).
- --confirm-emu: recorded splitter input whose items at an update are its last read's), `--confirm-emu=split|all` reads such
- --contact-inner: `--contact-inner=hard`: as before.
- --contact-patch: drill has none past its body. `--contact-patch=wide`: as before.
- --contact-rim: `--contact-rim=clamped`: one clamped ring a foot, as the drill-border fix first had it.
- --contact-shape: time (about 13 ms each, a third of their load), 2.9 MB of atlas. `--contact-shape=box`: the rings for all, as
- --cut-detect: `--cut-detect=old`: a camera cut whenever the camera moved more than 32 tiles in one frame, as before (fast continuous motion, a long blend's middle or the rig's glide from far off cut every such frame and settled the whole world each time). On (default, cam-spike F1, `view_ahead.gd`): a cut where the camera is more than 32 tiles from where its last velocity carried it this frame, so continuous motion at any speed and frame length is never one; after a cut seen, none for 0.5 s unless announced (`api.world.mark_cut`).
- --cut-lods: - `--cut-lods=old`: levels of detail catch up over frames after a camera cut, as before. On (default, `view_ahead.gd`): a viewpoint announced ahead (`api.world.prepare_view`, the Cinematic camera's keyed shots a second before each `"cut": true` key) has its chunks' model levels, far merges and cliff wall levels picked for it under the usual budgets before the camera gets there, and a cut seen (the camera moving more than 32 tiles in one frame, or `api.world.mark_cut`) picks every chunk's levels and far merges in that frame without the frame budget, the 16-switch cap or cross-fades (the Distant Horizon's near-edge fades end and its sections are looked at next frame). Also while announced: behind-the-camera culling keeps the chunks within 3 of the viewpoint drawn (so the Distant Horizon has stepped aside there); at a cut it shows chunks and sends their visibility unsliced, and the chunks within 2 of the camera add their MultiMeshes left for later at once. A chunk come near whose merged far mesh hides nothing (cliffs alone, drawn by the cliff wall) drops that mesh; with `old` it stood, the wall hidden behind it.
- --cut-settle: `--cut-settle=whole`: a camera cut picks every chunk's model levels and far merges in its frame, as before. On (default, cam-spike F2): only the chunks in the camera's view (frustum test on each chunk's box) and round its own chunk at once; the level bands start again from the camera and take the rest under the usual budget and 16-switch cap, nearest first, without cross-fades for 2 s; the far-merge look runs its in-view chunks first and the rest a slice a frame. Viewpoints announced ahead keep the whole settle.
- --cut-shots: - `--cut-shots=<folder>`: a check: saves the first frame drawn after each camera cut and the one 30 frames on (`cut-NN-first|later-new|old.png`) and logs each cut's settle cost and the chunks round the camera (merged, wall levels, Distant Horizon cover), plus each announced viewpoint.
- --decode-thread: - `--decode-thread=off`: map charts' pictures (`chart`) and chunks' tiles (`chunk`) are decoded on the
- --decor-composite: `--decor-composite=off` draws every `FlatSheet` as before (also with `--grass-opt=old`, `--grass-backlight=old` and
- --decor-cull: - `--decor-cull=changed|old` (changed): each 0.5 tile the focus moves, the decoratives cull only the chunks whose distance band (shown, full, half, a quarter) or sheet size the focus may have taken over a threshold: a chunk at distance d waits until the focus has gone min |d - threshold| further (an odometer of the cull steps); a new draw distance, full detail or the behind-view cull turning on/off culls every chunk. `old`: every chunk culled each step as before. Same chunks shown either way (`decor_cull_test`).
- --decor-nodes: - `--decor-nodes=<n>`: at most about n new decorative MultiMeshes put in a frame, a whole chunk at a time, the first chunk of a frame always (default 96; `0` no...
- --decor-parallel-load: - `--decor-parallel-load=off`: holds `_kind_mutex` across decorative picture loading (one worker at a
- --decor-sheet: - `--decor-sheet=off`: keeps flat decoratives as separate per-kind MultiMeshInstance3Ds per chunk instead of baking them into one chunk sheet (`decor_sheet_bake...
- --decor-sheet-compress: - `--decor-sheet-compress=on`: S3TC block-compresses baked decorative chunk sheets in editor builds (off by default to avoid `Image.compress` stalling `WorkerTh...
- --decor-texture-thread: - `--decor-texture-thread=on` (the default; off as before): a decorative's atlas goes on the GPU on the
- --depleted-drill-filter: - `--depleted-drill-filter=off`: the deconstruction planner has no "Depleted mining drills only" and the selection highlight ignores it, as before U2 (default on: Factorio 2.1.25's filter, done by the mod since its Lua API has none, `depleted_drills.lua`; a planner already set keeps marking only depleted drills until it is unticked or written again without it).
- --dh-async-io: ...hold, and unload-takeover holding, and `--dh-async-io=off` restores legacy sync `LodCache` region reads and main-thread region encoding. `--distant-horizon=off|...
- --dh-handoff: ...r cross-fade at the loaded-chunk seam, `--dh-handoff=off` disables load-underneath mask grace frames, extended DH reveal hold, and unload-takeover holding, and ...
- --dh-map: `--dh-map=old` keeps one entry a chunk. Region caches live in `user://lod-cache/` (`Zstd`, 256 MB LRU), and `user://pollution-cache/` (`Zstd`, disabled by `--sm...
- --dh-palette: `--dh-palette=old` rebuilds it on the main thread, draws every section again and scans and sorts every
- --dh-retire-index: `--dh-retire-index=off`: every retiring Distant Horizon node (a section's old mesh kept until the sections over it are built) scans all sections every frame for one still building, and `has_mesh_for_chunk` walks every retiring node (`distant_horizon.gd` `_gc_retiring`), as before. On (default): a retiring node looks up only the sections over its rect by key, the one that blocked it last first, and only after something could free it (a mesh installed, the layout re-centred, `finish_all`, a reset); retiring nodes indexed by section key; same nodes freed, `tests/dh_sections_test.gd` (perf-w4-dh).
- --dh-sample-worker: - `--dh-sample-worker=off`: Distant Horizon samples each section's grid from its chunks (the majority tile and the top entity a cell) on the main thread before its mesh job starts (`distant_horizon.gd` `_sample_section_grid`), as before. On (default): the main thread only gathers the section's chunk rows (`_gather_section_rows`) and the mesh job samples them on its worker first (`lod_mesher.gd` `sample_grid`); the same grid, `tests/dh_sample_worker_test.gd` (perf-w3-bridge).
- --dh-seam-fade: ...turns off the character-anchored LODs. `--dh-seam-fade=off` disables smooth 0.30s Bayer cross-fade at the loaded-chunk seam, `--dh-handoff=off` disables load-un...
- --dh-sub-scan: `--dh-sub-scan=old`: the chunk-request scan (`_collect_want_batch`) looks up the disk cache and charted map per chunk and checks its 4 ms budget only between sections, as before. New (default): cache checks hoisted out of the chunk loop, each pending cache region looked up once a call, the charted row fetched once a chunk row, and a 1.5 ms budget checked every block row with the section's place kept to resume next time (the next call of that kind starts at the section it stopped at and goes round, so sections past the budget get their turn); same requests and flags once drained, `tests/dh_sections_test.gd` (perf-w4-dh).
- --dh-vis-incremental: `--dh-vis-incremental=off`: each time a chunk loads, unloads or finishes fading, or a section gets a mesh, Distant Horizon looks at every section to hide the level-0 ones under loaded chunks (`distant_horizon.gd` `_update_lod0_visibility`), as before. On (default): only the level-0 sections of those chunks (and the one that got a mesh) are looked at; a re-centre, a reset or all fades ending still look at all of them; same `visible`, `tests/dh_sections_test.gd` (perf-w4-dh).
- --disk-flush-sliced: - `--disk-flush-sliced=off`: the chunk disk cache's flush (every 10 s) copies every dirty region's chunks (up to 256 a region) in the frame it starts, as before...
- --dh-invalidate-wait: `--dh-invalidate-wait=on`: Distant Horizon's cache waits for its running write job before invalidating a region (lod_cache.gd `invalidate_region`, from a `lodr` message whose region revision changed), as before: the main thread blocked for the whole write, 3.0 s in one `lodr` handler on a first join against the mock (the job encoding and writing the regions just received; tests/lod_cache_invalidate_test.gd). Default: the region's books are cleared at once and its file removed when the job is done (`_write_done`), the job's stale copy with it; nothing loads the file meanwhile.
- --disk-flush-fine: `--disk-flush-fine=off`: the sliced flush checks its clock every 8 chunks, copies each chunk's extras in one go and lets the copies go on the main thread when the write is done, as before. On (default): the clock after every chunk, a chunk's extras deep-copied 64 at a time (carried on next frame), the write task empties its snapshots itself; `--stutter-probe` parts `dc_snap` and `dc_free`.
- --disk-promote-sliced: - `--disk-promote-sliced=off`: a region read from the disk cache promotes all its waiting chunks into the memory cache in that frame, as before. On (default): 1...
- --distant-horizon: ...reads and main-thread region encoding. `--distant-horizon=off|<chunks>` (`16..512`) overrides the radius and `hello` `lod` opt-in; `--distant-horizon-quality=mi...
- --distant-horizon-detail-lod: ...nt-horizon-dropoff=near|balanced|far`, `--distant-horizon-detail-lod=off|on`, and `--lod-night-glow=off|on` tune DH directly. The colour table
- --distant-horizon-dropoff: ...uality=minimal|low|medium|high|ultra`, `--distant-horizon-dropoff=near|balanced|far`, `--distant-horizon-detail-lod=off|on`, and `--lod-night-glow=off|on` tune ...
- --distant-horizon-quality: ...s the radius and `hello` `lod` opt-in; `--distant-horizon-quality=minimal|low|medium|high|ultra`, `--distant-horizon-dropoff=near|balanced|far`, `--distant-hori...
- --double-buffer-refresh: - `--double-buffer-refresh=off`: clear existing chunk entities immediately on incoming `"chunk"` headers rather than staging multi-part `"ents"` snapshots and s...
- --draw-dump: [--record-bounds view|square] [--draw-dump on|off] [--client-arg=<arg>] [--client-setting=<key>=<value>]`. It starts that checkout's server on a copy of its `se...
- --drawn-check: --drawn-check --every-tick [toggles]` replays a capture (`--belt-capture=bs.jsonl`) with a job a tick as
- --drawn-explain: simulation has it, by cause (`--drawn-explain=N` examples, `--trace=UID` one item). Without a camera every
- --drill-wet: fluid), if the drill's pack has it; a chunk is drawn again when that bit changes. `--drill-wet=off`: never.
- --drop-lane-arrow: - `--drop-lane-arrow=off`: an inserter's or drill's drop arrow at its drop, as before. On (the default, QOL-GAPS B6): where it drops right between a straight belt's two lanes, the arrow moves a quarter tile to the lane the item goes to (the belt's right lane, its left one when the entity is flipped: the record's `mi`, the held one's H / V), on hover, while placing one and in Alt-mode's inserter arrows; a flipped drill's arrow at its mirrored drop (`drop_lane.gd`).

### Flags E–L

- --east: `--job-every=30`): going east (`--east`) 1.16% of the game's item-ticks undrawn against 0.76% (the join's cell
- --elevated-trains: ...l_layer`) stand at the track's height. `--elevated-trains=old`: as before (3 tiles, rails found by selection boxes, no pitch, signals on the ground).
- --emission-strict: (KHR_materials_emissive_strength). `--emission-strict=off` reads them as before 0.2.2.
- --events: --trace=<f3d-ih-trace.jsonl> [--events] [--lose=0.18]` the layer against a real trace, fed samples or
- --every: `--view=-4,4,52,13` and scored by `tools/belt_quirks.py --every 30`, draws stop-and-go lanes standing (E46).
- --factorio-locale: for that `rate` level from the start; `--factorio-locale=<code>` uses that language's names
- --factory-startup: ...changed. Rebuild: `blender --background --factory-startup --python tools/models/nature/build_nature.py -- <names>`, then `tools/models/part_colors.py <names>` a...
- --far-belt-3d-dist: ...`, `item_models.gd`, `belt_items.gd`): `--far-belt-3d-dist=<tiles|all>` (default `48` at Medium LOD quality, `all` renders LOD1 3D models to full `bfar` distanc...
- --far-belt-items: `--far-belt-items=view` (default; `belt_lanes.gd` `far_distance`): belts past the Belt item distance, out to the real chunks drawn (View distance), show icons of what each lane last carried (the reach: the farthest chunk the view can subscribe, the square's corners and the camera's look-ahead cone, `ViewPriority.cone_radius`) (`bfar` r, the bridge's far lane reads on their own budget), the simulated square (`bfar` n) unchanged; `=<tiles>` that far (bridge cap 1024); `=off`: far icons only as far as the Belt item distance, so belts past it stay empty (as before).
- --far-static: `--far-static=on` (default; `belt_lanes.gd` `take_snapshots`/`_compose`, `belt_items.gd` `Job._far_snap`, `BeltSim.lane_summary` and its C++ twin, bridge `belt_items.lua` `far_static`): far belt icons are static pictures of what a lane last carried. The client says `bfar` `st` 1; the bridge sends each far chunk once, then again only when a belt in it is built, removed, rotated or upgraded, when the client asks (`bfr`: a lane it couldn't hand over), or by the slow safety refresh (`/f3d-perf bfar_safety <seconds>`, 300 by default, 0 off, a few chunks a round); for a belt-simulating client chunks inside its square are never read, as a lane leaving the square keeps what the simulation last had on it as its far icon. Each chunk's icons are kept in the chunk disk cache (`far-icons.bin` beside the regions) with the chunk's change count and drawn from there on a later join until the bridge's snapshot comes (a copy whose chunk changed is dropped). `--far-static=off`: no `st`, the bridge reads every far chunk round and round every 180 ticks and re-sends it whenever its counts or piles changed, and nothing is handed over or cached, as before (the bridge alone: `/f3d-perf bfar_rounds on`).
- --belt-band-sweep: `--belt-band-sweep=on` (default; `belt_items.gd` `Job._sweep_bands`, `BeltDrawNative::_sweep_bands`): a moving belt item's distance band (full model with glass, merged LOD1, box LOD2) is picked again where it is drawn now, a slice of the items a job (every item within 12 jobs), and Items in 3D's cap measures items where they are now; `=off`: an item's band was picked only when its lane was read or the LOD anchor moved 4 tiles, and an item on a straight run has one record for the whole run, so items that came from far along a quiet bus kept the far band's box or glassless mesh beside proper models at the same distance (as before).
- --far-handover: `--far-handover=hold` (default; `belt_items.gd` `Job._keep_or_drop`, `BeltDrawNative::_keep_or_drop`): an item whose lane leaves the simulated square stands where it is until a far icon is drawn on its belt's tile (stale or fresh, never both), the square takes its spot back, or 60 s; `=old`: it goes after 40 jobs (or at once where its chunk has any far icons), so a belt could stand bare until the bridge's next far round reached it.
- --far-belt-variants: ...D1 3D models to full `bfar` distance); `--far-belt-variants=on` (keeps multi-variant models on far chunks instead of 1); `--far-item-pbr=full` (keeps normal and...
- --far-coarse: ...e leaf cards in tree shadow stand-ins; `--far-coarse=off` disables the outer `0.8 m` coarse far-merge HLOD tier.
- --far-decide-runs: ... when panning. `--shadow-runs=off` and `--far-decide-runs=off` rescan all loaded chunks; `--far-prep-guard=off` skips cancelling in-flight merged worker `ChunkP...
- --far-gather: `--far-gather=main`: far chunks' gather loops over their kept lists in GDScript on the main thread and their bakes and merges run on WorkerThreadPool, as before; by default (`job`) the lists' loop is done in C++ (`FarGatherNative`) as a job on the job pool's FAR lane and the bakes and merges go to the job pool too; `--far-gather=native`: the C++ loop on the main thread; `off`/`old` = `main`; with fewer than two job threads bakes and merges stay on WorkerThreadPool ([Far gather off the main thread](#chunk-streaming-the-views-direction-the-area-cache)).
- --far-installs: - `--far-installs=N`: at most N finished far-chunk merges put in a frame (default 1; `0` no cap, as before, within the frame budget's `far_install` slice).
- --far-item-pbr: ...nt models on far chunks instead of 1); `--far-item-pbr=full` (keeps normal and ORM texture fetches on far 3D belt items); `--lattice-variants=close|all|off` (de...
- --far-merge-cache: `--far-merge-cache=off`: far chunks' merged meshes let go when they come near and merged again each time they go far, as before; `memory` (default): kept in memory; `disk`: also kept on disk; caps `--far-merge-cache-mb`, `--far-merge-cache-count`, `--far-merge-disk-mb` ([Far merges kept](#chunk-streaming-the-views-direction-the-area-cache)).
- --far-merge-cap: `--far-merge-cap=<tiles>` sets the cap, 0 none (as 0.2.0).
- --far-merge-from: `--far-merge-from=<tiles>` merges far chunks' buildings from that distance instead of about four
- --far-merge-sooner: - `--far-merge-sooner=<f>`: far chunks merge (and unpack) this many times sooner than before, by screen size or by distance from the character (default 1.3: the...
- --far-prep-guard: ...de-runs=off` rescan all loaded chunks; `--far-prep-guard=off` skips cancelling in-flight merged worker `ChunkPrepJob`s when a far chunk comes near.
- --far-priority: - `--far-priority=legacy`: keep uncovered `far_collect` / `far_install` merges at Priority 8 with a `0` frame-budget floor instead of promoting uncovered outer-...
- --far-trees: - `--far-trees=off`: keeps trees and plants as MultiMeshes in far chunks instead of merging their trunks and crowns.
- --fast-edit-rebuild: - `--fast-edit-rebuild=off`: disables live-edit rebuild priority (`_dirty_live` preemption ahead of background `_dirty`
- --fast-night-clouds: ...ng the uploaded camera focus distance; `--fast-night-clouds=off` keeps full 14-step cloud marching and solar lookups at deep night.
- --feed: lane reads: `--belts 40 --queue 36 --take 25 --feed 6 --ticks 2400 --hands-radius 4`, replayed with
- --feed-loose: Offline (`tools/belt_bursts.py --mode out --open 99999,99999 --shut 1,1 --feed --feed-loose 0.1 --tier yellow
- --first-bs: [--settle-max 180] [--first-bs 60] [--settings automatic|unlimited] [--hold60 on|off] [--record
- --fix-imports: ...ools/models/bake_pbr.py --names <names> --fix-imports`.
- --fluid-windows-index: - `--fluid-windows-index=off`: every complete `fl` draws the fluid windows again, walking every fluid box in view, as before. On (default): `fluids_power.gd` keeps the storage tanks and windowed straight pipes per chunk, draws again only when one of their first boxes' fluid, amount or capacity moved (or their chunk or the models changed), walks only those, and keeps each pipe's column placement until its chunk changes; the same windows (perf-world-8).
- --flicker-probe: - `--flicker-probe=<folder>[@degrees a frame]`: saves frames while the camera turns slowly;
- --fly: every worm folded, up or attacking. The mock's `--fly loop|walk` (with `--armor mech-armor`) makes
- --frame-budget: handed out by priority, with a floor for the near work. `-- --frame-budget=separate` gives every
- --frame-budget-belts: - `--frame-budget-belts=first|off` (first): the far belt icons' slice (belt_lanes.gd, `lanes`) ranks with the
- --frame-budget-measure: - `--frame-budget-measure=godot`: the frame budget's pool is worked out from Godot's
- --free-later: - `--free-later=off`: nodes and old meshes the world lets go of (a far chunk's merged mesh when it comes near or is merged again, a chunk's ground, decoratives,...
- --free-later-leaves: - `--free-later-leaves=off`: a node waiting in `free_later.gd` freed whole with its children in one `free()`, its meshes with it (frame-spikes2's way: one big c...
- --from-factorio: - `--from-factorio` is what server/factorio-with-zenith.ps1 passes when Ctrl+F9 in Factorio starts
- --fx-opt: `--fx-opt=off` restores legacy linear FX removal and uncached/uncapped smoke-trail updates in `sprite_fx.gd` and `weapon_fx.gd`.
- --fronts-trace: every 30 ticks seldom has the simulation's own ticks, which the plain dump needs); `--fronts-trace=K1,K2,...`
- --gate-by-id: `--gate-by-id on` makes it a gate again, under 90% failing), with the client's own pace (jobs with updates and their ms, updates
- --gate-model: ...he yellow to the stone wall's colour). `--gate-model=old` draws the model it had before (pale stripes, low rails), kept as `gate-old.glb`. Rebuild: `python tool...
- --gate-open: - `--gate-open=old`: (the guess, for gates without a real state) a gate's door opens while the
- --gate-state: - `--gate-state=guess`: a gate's doors guess from what is near whatever the bridge sends, with the fixed 4-tile
- --ghost-lod: ...d`, `model_lods.gd`, `far_chunks.gd`): `--ghost-lod=off` keeps full-detail meshes for far ghosts; `--warm-rings=<n>` sets warm ring retention (`0..12`, default ...
- --ghost-tooltip: - `--ghost-tooltip=off`: the ghost tooltip says "Needs" alone and a ghost isn't asked about (`hinfo`); no pending deliveries, pickups or what is on the way (QOL-GAPS E4), as before.
- --glide-probe: - `--glide-probe=<out.json>[@seconds]`: goes through the bridge's `rate` levels 0 to 3 (30 s each)
- --godot-arg: `--godot-arg=--gpu-profile` passes Godot its own flag so the probe also gets the render steps' times.
- --governor-apply: - `--governor-apply=held` (the default; `all` as before): a UPS governor step applies only the knobs it
- --governor-belts-last: - `--governor-belts-last=on|off` (on): Hold the game at 60 UPS cuts the belt item distance (`far` 96, 64, 32) only
- --governor-v2: - `--governor-v2=on|off` (on): enables Hold 60 UPS v2 (`near` outer belt LOD pullback, single frame-hitch tolerance, `BUDGET_FLOOR_V2 = 30` and 1.5 s cadence below 45 UPS, `NO_GAIN` keeping `rate` and budget holds active, and smooth post-load budget; `off` restores v1 behavior).
- --gpu-profile: `--godot-arg=--gpu-profile` passes Godot its own flag so the probe also gets the render steps' times.
- --grade-focus-uniform: ...ooks.gd`, `cinematic_grade.gdshader`): `--grade-focus-uniform=off` samples depth per pixel in the grade shader instead of using the uploaded camera focus distan...
- --graphics-layout: - `--graphics-layout=old`: restores the previous single-column Graphics settings window (`General`,
- --grass-backlight: values (natural 1.0 / 0.15, floors 0.8 / 0.3), `--grass-backlight=old` the plants' (specular 0.5, carpet roughness
- --grass-opt: 0.20, were 0.45 / 0.35). `--grass-opt=old` draws the previous shaders (`decorative_*_old.gdshader`: blended tufts,
- --grass-zoom-lines: ...tives.gd`, `avatar.gd`, `ao_zoom.gd`): `--grass-zoom-lines=raw` uses unclipped viewport lines for 3D grass; `--lantern-shadow=cube` uses 6-face cube shadows ins...
- --ground-relief: every distance, `--ground-relief=on|off` forces them whatever the setting; the probe's `relief off`.
- --ground-rough: behind the scene paving glared pale and back-lit grass turned white. `--ground-rough=off` gives the ground 0.2.2's
- --ground-set: Terrain Elevation's new hill fields (`ground_height.gd` `set_field`, plan F7: 9-13 ms frames headless, 11-22.6 ms on the owner's world): a fading field goes into the height texture not shown and the shaders' `f3d_ground_flip` says which texture is the field shown, so a fade uploads one 7 MB texture instead of two; the 32-tile block grid is built on a job thread (`GroundBlocksNative.build_par`, its rows over `--terrain-threads` threads) while the texture is sent. Same heights bit for bit; 768 x 768 field headless 7.2 -> 1.75 ms a call. `--ground-set=old`: as before (copy into the faded-from texture, grid built on the main thread, one thread).
- --ground-swap: ...thing is sent when no height changed). `--ground-swap=old`: the textures swapped as before.
- --ground-walk: - `--ground-walk=old`: when the hills' range grows (a new field from Terrain Elevation), the whole scene tree searched and every drawn node given room in that f...
- --hill-bounds: Terrain Elevation's hills: each drawn node with known bounds (chunks' MultiMeshes, ground, cliffs, decoratives, contact shading, far chunks) grows in height by the lift under its own 32-tile blocks (`GroundBlocksNative` makes each block's lowest/highest as a field is set), not the whole field's (a chunk's ground spans ~1.7 tiles, the field ~9); the cone's and the grass' chunk tests likewise. `--hill-bounds=field`: every node by the field's whole range, as before. Without the native library: as `field`.
- --hill-bounds-cliffs: with `--hill-bounds=chunk`, cliff rock (models whose materials sit on the low ground, `ground_low`) is boxed over its blocks and the ring of blocks round them, grown by the seat's stretch (`cliff_seat`: a terrace read 3 tiles away, maybe in the next block, stretches the rock by up to half its height), so tall cliffs on high terraces aren't culled at the screen's edge. `--hill-bounds-cliffs=own`: cliffs by their own blocks alone, as the first block boxes.
- --ground-version: Terrain Elevation's hills: heights read under things that stay put (Alt-mode icons' relift, lamps, signals, working glows, turrets) are read again only where a new field changed them (`GroundHeight.version_in()`/`version_at()`, per 32-tile block by a hash of its texels), so a field moved with the character or a fade leaves the unchanged ground's readers alone. `--ground-version=field`: all of them on every field and every fade step, as before.
- --terrain-threads: `--terrain-threads=<n>`: threads Terrain Elevation's native hills use (default the cores less 2, at least 1, at most 8, so the main and render threads keep theirs); `--terrain-threads=all`: up to 8 by the cores, as before.
- --groups: `--groups` to say `bg` too, `--runs` to say `br` (straight runs moved by the client). It warms up for
- --hands-radius: items unseen, phantoms). Its `--hands-radius R` sets the bridge's f3d-detail-radius so only the inserters within
- --headless: (`python tools/belt_sim/record.py`): `godot --headless --path client -s res://tests/belt_sim_replay.gd --
- --heat-glow: - `--heat-glow=heat|always` (heat): a heat pipe model's glow (FUE5's heat pipes' copper) follows its temperature,
- --heavy-lods: - `--heavy-lods=off`: old level thresholds for heavy building models. On (default): a model's levels switch in sooner (smaller on screen) by sqrt(triangles / 10...
- --hold-emu: the live client never got: -62,-26 replayed 91.9% visible with it, 87.5% without). `--hold-emu` makes the bridge's `sh` from the recording (a
- --hold60: [--settle-max 180] [--first-bs 60] [--settings automatic|unlimited] [--hold60 on|off] [--record
- --hover-highlight-cache: `--hover-highlight-cache=off` disables caching unchanged hover/build highlight state in `player_input.gd`.
- --hover-prebuild: - `--hover-prebuild=off`: the entity info panel's (the hover panel's) first build does its first-time work at the first hover, as before (16-19 ms once a run on the 4K walk). On (default): while the panel is hidden after join, one step a frame, `entity_info.gd` makes the status dots, the title's and lines' fonts' glyphs, every active pack's picture (or its model's name) and then builds the lines once for a common machine (`assembling-machine-2` or the first the prototypes have), hidden and asking the mod nothing, so the first hover costs what a later one does.
- --hover-rate: - `--hover-rate=off`: the entity info panel (the hover panel) is rebuilt for every new entity under the cursor while the character runs too, as before. On (defa...
- --icons-ahead: - `--icons-ahead=off`: technology and inventory icons are read when first drawn, on the main thread, as before (the tech tree's first open read its 277 icons inside the slots' first draw, ~600 ms). On (default): after join `icons_ahead.gd` reads every technology's icon on the WorkerThreadPool, three at a time, then the inventory's items, the recipes' icons and the science packs (Kit's reads), four at a time, the textures made on the main thread; an icon drawn while its read runs waits for that read (`GuiAssets.tech_icon`), one not started is read at once as before. Keeps the technology textures (~92 MB) from join.
- --icons-later: - `--icons-later=off`: the entity info panel (the hover panel) reads an icon that isn't cached yet at once,
- --idle-dims-glow-paint: picture already didn't). `--idle-dims-glow-paint=on` dims it as before 0.2.2.
- --ih-apply: `-- --ih-apply=quick|old` (quick): an inserter hand update (`ih`) binds an arm to its record again only when the
- --recipe-cache: - `--recipe-cache=off`: a recipe's tooltip asks for its product's Factoriopedia item page (the stats under the recipe: stack size, weight, the building's lines) on its first hover and shows them from the next one, as before. On (default): `recipe_ahead.gd` asks for every recipe's products' pages after join, two at a time, hand-craftable recipes first, so the first hover has them; the pages stay for the session and on disk (`--pedia-cache`, by the mod-graphics fingerprint), so a later start with the same mods asks for none and a mod change asks again. The recipe's own lines were already local (`recipes`).
- --recipe-tooltip: - `--recipe-tooltip=full`: item and recipe tooltips list every building's Health and resistances, as before. Default: only where Factorio's tooltips do, the prototype's `hide_resistances` false (`pedia` `hres`; walls, gates, turrets in the base game; by type where the runtime doesn't give it); Factoriopedia and the hover panel unchanged.
- --inventory-prebuild: - `--inventory-prebuild=off`: the inventory's slots (`character_window.gd`) and the crafting tab's recipe grid (`crafting_panel.gd`) are made at the window's first open, as before (on: made 16 a frame while the window is shut after join, so the first open finds them; the open still shows the model as it stands).
- --inserter-arms-clock: - `--inserter-arms-clock=belt|wall` (belt): with `belt` the arms are drawn at the game tick the belt items
- --inserter-arms-trace: - `--inserter-arms-trace=<file>`: a JSON line per frame with every drawn hand (unit, x, y, held item),
- --inserter-events: - `--inserter-events=off|items|on` (off): with `on` (and the belt clock) the hello asks the mod for `ie`: what each
- --inserter-fast-upload: ...per-chunk `MultiMeshInstance3D` nodes; `--inserter-fast-upload=off` restores per-instance `set_instance_transform()` uploads for live inserter arms instead of b...
- --inserter-glow: - `--inserter-glow=hand|always` (hand): an inserter model's glow (a modeller's lit burner, Vasillo's
- --inserter-grip: - `--inserter-grip=on|off` (on): the item a hand carries is drawn in its grip, from the pick to the drop (owner,
- --inserter-hand-stack: - `--inserter-hand-stack=on|off` (on): stacks up to 4 held items vertically in an inserter's hand (matching belt piles via `pile_step` and `PILE_TURN`) when it carries more than one; `off` draws a single item as before.
- --inserter-handoff-margin: `--inserter-handoff-margin=N` (0): the drawn clock held N more jobs behind the game, so the job that learns
- --inserter-handoff-slack: `--inserter-handoff-slack=N` (3): the simulation is stepped at most N ticks short of the newest update so
- --inserter-rest-arms: - `--inserter-rest-arms=on|off` (on): an inserter the bridge sends no hand for draws its arm at rest, the hand
- --interrupt-list: - `--interrupt-list=off`: "+ Add interrupt" only asks for a new name and an interrupt has no rename button, as before S2. On (default): Factorio's "Add interrupt" dialog lists the force's interrupts (`tr.ints` / `hub.ints`; "No interrupts found."), adds one by a click or its typed name (it comes with its conditions and targets), greys those already in the schedule, and the pencil renames one for every train or platform (`rename_interrupt`).
- --interrupt-params: - `--interrupt-params=off`: a train's interrupts offer no wildcard signals and no typed target stop, as before S1. On (default): an interrupt's conditions and its targets' waits offer Factorio's wildcards in the chooser's Unsorted tab (cargo the Item parameter, fluid the Fluid one, fuel the Fuel one, a circuit condition all four), and a target stop can be typed with a signal's or wildcard's icon (`[virtual-signal=signal-item-parameter] Unload`). Nothing outside interrupts offers them.
- --item-dress-usec: - `--item-dress-usec=N` (0, off): item kinds whose model or icon has come dressed for at most N µs a
- --item-geom-lod: ...stead of distance-banded MultiMeshes); `--item-geom-lod=off` (disables auto geometric LOD1 and LOD2 proxy fallback on near belt items, falling back to `--item-l...
- --item-glass: own-look items' glass and liquid (science-pack flasks) are alpha-hashed in the opaque pass, so overlapping flasks no longer blend in an unstable order; `--item-glass=old` blends them in the transparent pass as before (older: so a liquid shows inside its glass); `--item-glass=dither` dithers them in the opaque pass instead (stippled,
- --item-kinds-follow: when the packs change (an int compare a frame otherwise). `--item-kinds-follow=off`: they keep the model
- --item-light-shadows: Medium / High / Ultra (was 30 / 45 / 60 / 80). `--item-light-shadows=on` puts them back in the
- --item-lod: ...tead of smooth nearest-first scaling); `--item-lod-split=off` (legacy single-MultiMesh multi-surface shader collapse across all items instead of distance-banded...
- --item-lod-bands: ...stead of per-instance distance rings); `--item-lod-bands=all` (keeps the flat character-anchored band edges, 28 / 56 tiles at Medium, at any zoom; the default `...
- --item-lod-blend: ...0-triangle model-matched proxy boxes); `--item-lod-blend=off` (disables gradual shader shading fade and per-item distance jitter between item LOD bands); `--ite...
- --item-lod-mode: ...tem-lod=off`-controlled distance LOD); `--item-lod-mode=global` (restores legacy zoom-based global item LOD tiers instead of per-instance distance rings); `--it...
- --item-lod-split: ...tead of smooth nearest-first scaling); `--item-lod-split=off` (legacy single-MultiMesh multi-surface shader collapse across all items instead of distance-banded...
- --item-lod2: ...e 10-triangle proxy box or icon card); `--item-lod2=icon` (restores 2D Factorio icon cards at LOD2 and past `--far-belt-3d-dist` instead of 10-triangle model-ma...
- --item-materials: grey. `--item-materials=old`: as before.
- --item-models-later: - `--item-models-later=off`: an item model (items on belts, the ground, in hands) is read on the main thread the first time it is asked for, as before. On (defa...
- --item-scenes-later: `--item-scenes-later=off`: Zenith's own imported item scenes without PBR (the built-in Placeholders items, `res://`) are read on the main thread when first seen, as before (12-25 ms each on a 4K D3D12 walk, nearly every frame over 33 ms there, walk-4k); by default they are read on Zenith's job pool (`--job-pool`) like a pack's .glb, each its own uncached copy (`CACHE_MODE_IGNORE_DEEP`; a main-thread load of the same file while it runs can still wait for it, at most what the main-thread read cost before), the item drawn without its model (its card) until it is in; `=old`: also as before, and every `res://` item through its scene even where its .glb is there (0.3.1's exported game had none; exports now ship the built-in items' .glb beside their scenes, `ZENITH_EXPORT_ITEM_GLB=0` at export leaves them out, so a PBR item reads its .glb on a thread there too).
- --item-pictures: `--item-pictures=off`: pictures left out, every item model by its colours alone (as before 0.2.2).
- --item-shadow-proxy: ...stance jitter between item LOD bands); `--item-shadow-proxy=off` (casts shadows from full item meshes instead of 12-triangle box proxies); `--item-tangents=off`...
- --item-tangents: ...s instead of 12-triangle box proxies); `--item-tangents=off` (uses screen-space cotangent derivatives instead of precomputed vertex tangents for item normal map...
- --items: `-s res://tests/belt_sim_bench.gd -- --items=80000` times it on a synthetic world.
- --job-every: `tests/belt_bs_replay.gd --every-tick=60 --job-every=30`, `tools/belt_quirks.py`) items jumping over half a
- --job-lead: `tests/belt_bs_replay.gd` sets each job's lead as the client does from `--job-every` (`--job-lead=N` to fix it;
- --job-pool: `--job-pool=off`: model reads (buildings' and, since walk-t7, items' .glb reads, `item_models.gd`; an overtaken item read is cancelled on the pool, waited for on WorkerThreadPool), the model picture cache's trim, remnants and the silo's contact map run on Godot's WorkerThreadPool as before; by default they go to Zenith's own job threads (`job_pool.gd`, native `JobPoolNative`: clamp(logical cores - 4, 1, 6) threads, a near lane before a far one, a done-queue the main thread drains), which the render thread's collaborative wait in Godot 4.7.2 can never pick up, so a 50-300 ms model read no longer holds the draws behind it; `--job-pool=<n>`: n threads; an explicit `--worker-threads=<n>` caps the automatic count (4c/4t: 1, 8 threads: 4, 16 or more: 6). Without the native library: as off. Godot's own tasks and the belt job stay on Godot's pool.
- --join-warm: screen (`--join-warm`) waits only on pipeline_warm.gd's.
- --json: [--json <out>] [--lock <file>] [--keep <dir>] [--replay every-tick|update] [--replay-arg=<arg>] [--tail-wait 30]
- --keep-shots: that frame about half a second, so `join_hitches.py` leaves them out (`--keep-shots` keeps them).
- --kept-replay: - `--kept-replay=inline`: a kept chunk (`same`) is replayed inside that one message, as before. On:
- --lantern-shadow: ...unclipped viewport lines for 3D grass; `--lantern-shadow=cube` uses 6-face cube shadows instead of dual-paraboloid on the character lantern; `--ssil-zoom-fade=o...
- --lattice-model-cap: .../coal/stone variants past `24` tiles); `--lattice-model-cap=off` (legacy binary `< 0` all-or-nothing `Items in 3D` cap on packed lattice lanes instead of smooth...
- --lattice-variants: ...texture fetches on far 3D belt items); `--lattice-variants=close|all|off` (default `close`, switches off extra ore/coal/stone variants past `24` tiles); `--latt...
- --legacy-render: are printed and kept in the JSON's `variants`. `--legacy-render` starts with the shadows and levels
- --lock: [--json <out>] [--lock <file>] [--keep <dir>] [--replay every-tick|update] [--replay-arg=<arg>] [--tail-wait 30]
- --live-inserter-radius: - `--live-inserter-radius=detail|view|64` (detail): how far round the focus the bridge sends live inserter hands (`ih`/`ie`, moving arms; past it arms rest, K12), as the focus's `ir`. `view`: arms within the view move, up to 64 tiles: the camera's visible ground, its farthest corner's square distance from the focus plus 8 tiles, up to a step of 8, within 16..64 (about 48 at the default zoom, 64 zoomed out and in first person; a smaller radius is sent only after it stayed smaller about 1 s, so turning the view doesn't flip it; the bridge raises `f3d-detail-radius` to it, never past the Entity distance); `64`: a fixed 64-tile square (0.3.1 before this, Bug #5); `detail`: `f3d-detail-radius` alone (0.3.0, 24 tiles by default).
- --lod-anchor: ...ng real chunks then backfills with DH. `--lod-anchor=camera` turns off the character-anchored LODs. `--dh-seam-fade=off` disables smooth 0.30s Bayer cross-fade ...
- --lod-cpu-copy: - `--lod-cpu-copy=off`: reads `MultiMesh.buffer` back from the RenderingServer on LOD cross-fades
- --lod-fade-free-later: `--lod-fade-free-later=off`: a level-of-detail cross-fade's copy (the level before, its own MultiMesh) freed in the frame the fade ends, as before. On (default): hidden then and handed to free_later.gd, since every fade a band crossing started ends in the same frame (unload_burst_perf_test, headless: 200 copies of 400 instances, the ending frame 1.2 -> 0.8 ms, the copies then freed 1 ms a frame).
- --lod-fade-moving: - `--lod-fade-moving=off`: keep spawning LOD cross-fade nodes while moving above `12` tiles/s instead of snapping LOD transitions.
- --lod-lines: `--lod-lines=<n>` counts on n lines whatever the setting; `--lod-lines=0` counts every real line,
- --lod-low: off at roughly half the previous Low distances (`--lod-low=old` restores the prior Low values).
- --lod-mesh-touch: - `--lod-mesh-touch=off`: skips re-writing instance 0's transform after a LOD `MultiMesh.mesh`
- --lod-night-glow: ...istant-horizon-detail-lod=off|on`, and `--lod-night-glow=off|on` tune DH directly. The colour table
- --lod-pass: - `--lod-pass=every-frame`: models' levels of detail are looked at in every chunk every frame (past
- --lod-snap-motion: `--lod-snap-motion=flat`: "moving fast, switch levels without a cross-fade" counts sideways speed only and every one of the 16 switches a frame may cross-fade, as before. On (default, cam-spike F3, `world.gd` `lod_motion_speed`): the camera's 3D speed plus how fast the error allowed a tile changes (field-of-view or orthographic zoom) at the camera's height, so climbs, dives and zooms switch without fades as sideways flight does past 12 tiles/s; and at most 4 cross-fades start a frame (`ChunkView.fade_budget`), the rest switch plain. Level pops instead of fades while climbing/zooming fast (the owner's OK).
- --lod-slice: - `--lod-slice=off`: disables per-chunk ring slicing and the per-frame MultiMesh switch cap
- --lods-finish-usec: - `--lods-finish-usec=N` (2000): models' levels of detail finished on worker threads are shown
- --log-file: `--log-file <absolute path>` instead (a relative path is read from the user folder):
- --logistic-status: `--logistic-status=off` disables the live fulfillment tinting on logistic request slots (restores plain slot look).
- --logs: - `tools/check.py`: `art-src/check-logs/<check>.godot.log` in the main checkout (`--all --logs <folder>`: there);
- --lose: --trace=<f3d-ih-trace.jsonl> [--events] [--lose=0.18]` the layer against a real trace, fed samples or

- --inv-hover-highlight: - `--inv-hover-highlight=off`: hovering a machine's fixed slot or a recipe lights nothing in the inventory, as before I2 (default on, Factorio 2.1.8).
- --inv-filter-copy: - `--inv-filter-copy=off`: no copy and paste of inventory filters with Shift+right / Shift+left click on an empty slot, as before I1 (default on).

### Flags M–R

- --main: worktree's mod changed (copied in again); `--stop-server` stops it. `--main <checkout>` runs the same
- --map-auto-swap: `--map-auto-swap=on` restores automatic 2D/3D map swapping on zoom (zooming all the way in drops to 3D, zooming out past `map_zoom_out` returns to 2D); default `off` uses the 2D/3D toggle button in the Remote view title bar (also configurable in Settings > Camera).
- --map-signal-colors: `--map-signal-colors=off` colours the map's rail signals by their plain signal state in the old colours, chain signals included, as before; on (the default) Factorio's chart colours, a chain signal by its chain state (`map_layers.gd`).
- --map-stop-colors: `--map-stop-colors=off` writes every train stop's name on the map in white, as before; on (the default) red while disabled by the circuit network, blue while full (`map_layers.gd`).
- --map-territory: `--map-territory=old` draws Vulcanus' demolisher territories on the map as before: inside the shade layer, every stripe clipped in GDScript and drawn as its own polygon on every open, pan and zoom step (90-116 ms a map open on a Vulcanus base); the default draws them in a layer of their own as one mesh (one quad a territory chunk and a border edge, in tiles) striped by `map_territory.gdshader` with the same colours, periods, widths and limits, kept while the map only pans, and walks the unseen chunks from the charted ones when those are fewer, one rectangle a run (`map_layers.gd`).
- --map-surface: rails are held; `--map-surface=<index>` shows that surface on the map after 6 s and
- --md: tools/join_hitches.py out.json [--windows] [--md]` then gives frame-time percentiles, the frames over 25
- --mem-log: - `--mem-log[=<seconds>]` (off): prints a `MEM` line every 10 s (or `<seconds>`): Godot's static memory, the renderer's video/texture/buffer memory, objects, nodes, resources, orphan nodes and render pipelines compiled by kind (`debug/mem_log.gd`). Headless shows no renderer memory; run it in a window and compare with the process's RSS to see what the GPU driver holds.
- --menu-fps: ...ost (lower if the FPS limit is lower); `--menu-fps=<n>` changes it, `--menu-fps=0` leaves it uncapped as before (`settings.gd` `MENU_FPS`, `in_menu`).
- --message-catchup: - `--message-catchup=on|off` (on): while the oldest message waiting in the bridge's queue (bridge.gd
- --message-catchup-msec: `_drain`) has waited longer than `--message-catchup-msec=N` (250) since its datagram was read, the
- --mm-bounds: - `--mm-bounds=engine`: the robot swarm's, creatures' and working glow's MultiMeshes leave their own box unset, as before (perf-render R6); Godot then works their bounds out over every instance of the capacity at each buffer upload. Default: the MultiMesh gets the same box as its node (`custom_aabb`), which culls them either way.
- --mm-writes: - `--mm-writes=instance`: chunk MultiMeshes as before (perf-render R2): a per-instance write or a `mesh =` swap on one filled from a buffer makes Godot read the buffer back from the graphics card (a stall of the frame so far), and one filled instance by instance keeps the engine's CPU copy, uploaded again with every buffer. Default: changing fill way empties it first, a level-of-detail swap on a buffer-filled one re-sends the kept buffer (`chunk_view.gd`; counters `mm_fill_flips`, `mm_buf_resends`, `mm_buf_mesh_readbacks`, `mm_buf_instance_writes` under the stutter probe).
- --mod-click-probe: - `--mod-click-probe=<name>[,<name>...]`: presses mods' buttons in Zenith's copies of their windows
- --mod-click-probe-quit: and logs the windows before and after (no names: lists the buttons); `--mod-click-probe-quit`
- --mod-owners: `--mod-owners=off`: no "Base mod › Space Age" line in tooltips (E5; Interface → "Show mod owners in tooltips" off does the same).
- --mode: fixture must have none); `tools/belt_sim/sim.py rec.json --mode free` is the reference it agrees with.
- --model-load-mb: count (`load_jobs`). `--model-load-mb=<MB>` changes it, `0` no bound (count only, as before).
- --model-make: `--model-make=whole`: a model whose read is done is made on the main thread in one go in the frame `model_library.gd` poll() reaches it, as before (7-55 ms for a big one: the rocket silo 20-23 ms); by default the make is spread over frames within the `models` share of the frame budget: a step a surface of its mesh (its materials made, its arrays sent), a step a moving part (its mesh and animated material copies), a step to put it together (arm rig, creature tiers), the rocket silo's pit cut and its contact map worked out on the job pool (`--job-pool`), then the rest (belts, looks, the cache). The same models both ways (`model_make_steps_test`, `model_load_test`).
- --model-pictures: and textures come out the same (`tests/model_pictures_test.gd`). `--model-pictures=godot`: as before.
- --model-read-once: to Godot's reader, the pictures and a baked animation (each read it again before). `--model-read-once=off`
- --model-variants: `--model-variants=off`: always the plain model (the window still groups them), items everywhere included.
- --mover-lift: ...ns, pentapods and buildings as before. `--mover-lift=vertex`: every vertex by its own ground, as before.
- --mover-pick-all: ...tead of bulk MultiMesh buffer uploads; `--mover-pick-all` scans every GPU robot record during entity picking instead of node-backed movers; `--alt-flat-batch=of...
- --movers-dress-usec: - `--movers-dress-usec=N` (1500; 0 = all at once, as before): movers whose model has just come
- --movers-dress-new: `--movers-dress-new=all`: a new mover whose model is already loaded is dressed as its `mv` record is read, however many come in one frame (as before). On (default, `movers.gd` `dress_new_budget`): the new movers of a frame are dressed as they come only while the frame's dressing (theirs and `_dress_some`'s together) is under `--movers-dress-usec`; the rest wait in `_to_dress`, their nodes out of the tree, and are dressed over the frames after (at least one a frame). A burst (a join's first `mv` with every robot of the base, a big base coming into view) costs that budget a frame instead of one frame of all of them: `mover_burst_perf_test` (1,500 robots + 20 cars, models loaded, headless) dress-all frame 110-210 ms, budgeted 47-66 ms (what is left is the records read into `Mover`s), the rest dressed over ~40 frames of 1.5-4 ms.
- --movers-build-new: `--movers-build-new=all`: a mover first seen is made (its `Mover`, its node) as its `mv` record is read, however many come in one frame (as before). On (default, `movers.gd` `build_new_budget`): once a frame's budget (`--movers-dress-usec`, shared with the dressing) is spent, the rest of the frame's new movers are kept as their records (`_pending`) and made from them over the frames after (`_build_pending`, at least one a frame), each dressed as a new one is (`--movers-dress-new`). A pending unit counts as seen (`_end_frame` deletes nothing, nothing blinks); a later record replaces it, and it is dropped as a mover is when its frames stop coming; `remove(unit)` drops it. `mover_burst_perf_test` (1,500 robots + 20 cars, headless, under load): the burst's `mv` frame 56-110 ms with the dressing budgeted alone -> 5.6-6.2 ms; the movers are then made over ~85 frames, the longest of them 10-37 ms, which are the growth steps the one big frame used to hide (the robot batches' MultiMesh `instance_count` and the records texture doubling at 128, 256, ... robots: 14 ms for the 35 made in one frame at 250 robots, 9 ms of `_process_movers` at 133), not the budget; the frames between are 1.5-4 ms. Pre-sizing those from the burst's size would move the steps, not remove them.
- --movers-presize: `--movers-presize=on` (off by default): a `mv` message that leaves movers pending (`--movers-build-new`) gives the records store (`mover_records.gd` `reserve`) and the robot batches (`robot_swarm.gd` `reserve`, per robot kind) room for all of them at once, one growth instead of a doubling at a time as they are made (each doubling a frame of its own: a new records texture, every part's MultiMesh `instance_count`). Off because measured not better: `mover_burst_perf_test` (1,500 robots + 20 cars) puts the one growth in the `mv` frame, 9.4 ms against 5.4-5.8, while unloaded the doublings stayed under that frame anyway (the 10-37 ms doubling frames were seen only with the PC under load). The test prints the longest trickle frame with and without.
- --msaa-with-smaa: `--msaa-with-smaa=on` restores stacking SMAA post-processing on top of active MSAA (`settings.gd`).
- --mv-skip-clean: `--mv-skip-clean=off` restores unconditional per-frame `item_cards.gd` motion-vector MultiMesh buffer uploads.
- --mv-skip-idle: `--mv-skip-idle=off` restores per-frame idle `write_xform` and MV buffer uploads in `robot_swarm.gd` and `creatures.gd`.
- --nack: - `--nack=off`: disables sending `{"t": "nack", "r": [...]}` requests (1–64 missing `r` sequence numbers) when the reliable
- --names: ... <names>` and `tools/models/bake_pbr.py --names <names> --fix-imports`.
- --native-bc-compress: `--native-bc-compress=off|on|force` (`on` default): enables clean-room C++ `TextureCompressNative` BC1/BC3 compression in exported builds (`off` leaves exported terrain/decoratives uncompressed; `force` exercises native BC compression in editor builds too).
- --native-chunk-build: ...cript stays when the class is missing. `--native-chunk-build=off` forces the GDScript loops. Test: `tests/chunk_build_native_test.gd`.
- --native-collect: `--native-collect=off`: every record of a chunk build walked in GDScript, as before (on: those the record cache holds walked by `ChunkBuildNative.collect_rows`; [Records resolved once](#chunk-streaming-the-views-direction-the-area-cache)).
- --native-lod-decode: - `--native-lod-decode=off`: Distant Horizon's `lod` chunk runs (`tl`, `el`) are decoded in GDScript on the main thread (lod_data.gd `from_msg_gd`), as before. On (default, with the C++ library): `WireDecodeNative.lod_cells` decodes them on the bridge's parse thread (message_decode.gd, `_lod`), or in from_msg where that thread is off (`--decode-thread=off`, the LOD cache); same cells and refusals, `tests/lod_decode_native_test.gd`.
- --native-inserter-loop: - `--native-inserter-loop=on|off` (on): with `--native-inserter-pose`, the rest of the live arms' per-arm loop runs in `InserterPoseNative` too (`frame_check`, `frame_draw`): whether each arm's record is there, the pincers' easing, the hand's moving state for the animator (L4), the held item's grabs, every arm's geometry by batch (`InserterArmsNative`'s functions) and the live set's changes, one call a frame; the GDScript handles only the arms to bind or decide a model for, hands steered onto a belt item, holding arms, and the changes. Not with `--inserter-arms-trace` or an arm without a native slot (that frame runs the GDScript loop). `off`, or a build without `frame_draw`: the GDScript loop as before (the same drawing: `tests/inserter_loop_native_test.gd`).
- --native-inserter-pose: - `--native-inserter-pose=on|off` (on): the live inserter arms' samples, events, plans and pose are kept and worked out by `InserterPoseNative` (C++, `native/belt_sim/src/inserter_pose_native.cpp`), one call a frame for every arm, the arms' loop reading each pose from its arrays. Belt clock with the pose from the samples only (the default, and `--inserter-events=off|items`); `--inserter-events=on` and `--inserter-arms-clock=wall` stay GDScript. `off`, or a build without the class: the GDScript as before (the same poses: `tests/inserter_pose_native_test.gd`).
- --native-inserter-swing: - `--native-inserter-swing=on|off` (on): the GDScript pose's plans between two hand samples (`_plan_pair`) come from `InserterSwingNative` (C++ twin of `inserter_swing.gd`, `inserter_swing_core.h`). `off`: `inserter_swing.gd` as before (the same plans: `tests/inserter_swing_native_test.gd`). Only used when `--native-inserter-pose` is off or unavailable.
- --native-inserter-ingest: - `--native-inserter-ingest=on|off` (on): the `ih` hands and `ie` events of live inserter arms already known and bound are applied by `InserterIngestNative` (C++, `native/belt_sim/src/inserter_ingest_native.cpp`) straight into `InserterPoseNative`, with `_end_frame`'s missing count and the stale sweep's `last_heard`; unknown or unbound arms, a new record and gone events go through the GDScript as before. Only with `--native-inserter-pose` on, the belt clock and `--ih-apply` (quick). `off`, or a build without the class: the GDScript as before (the same arm state: `tests/inserter_ingest_native_test.gd`).
- --native-inserter-ingest2: - `--native-inserter-ingest2=on|off` (on): with `--native-inserter-ingest`, `inserter_arms.gd`'s `_drop_arm` tells `InserterIngestNative` of every arm it drops (`drop`), so a bound arm's hand checks only its record, not the arms' map too; `_end_frame`'s missing count walks the native's own entries and the few arms it has no entry for (`_unbound`, `end_frame2`) instead of copying every arm's key and value, touching `_missing` only when it must; the once-a-second stale sweep asks the native for its stale entries (`sweep`, `last_heard` synced only for forgotten entries) and walks `_unbound` only. `off`, or a library without `end_frame2`: as before (the same arms: `tests/inserter_ingest_native_test.gd`, with timings at 5,000 arms).
- --arm-bind-layout: - `--arm-bind-layout=on|off` (on): a live inserter arm's bind (`_bind`: base, direction, colour, model name, `ModelLibrary.placed`, chunk) is redone when the packs' version or `ModelLibrary.layout_generation` (bumped by `choices_changed` and the packs' zips coming in) changes, not whenever any model finishes (`ModelLibrary.generation`, up every frame a model is made while a base loads: each bump sent every arm's next hand through the full bind and `InserterIngestNative.unbind_all`). `--stutter-probe` counts `arm_unbind_all`, `ih_back` (hands handed back to the GDScript) and `arm_new`. `off`: as before (the same arms: `tests/inserter_bind_stamp_test.gd`).
- --arm-model-watch: - `--arm-model-watch=on|off` (on): the inserter arms' draw modes (`_decide_mode`, `_push_draw`, the native loop's `clear_modes`) and resting arms (their whole rebuild and per-chunk index stamp) follow a stamp of the arms layer's own (`_model_ver`) instead of `ModelLibrary.generation`: the model names the lookups were told "not ready" (rigs, pack rigs, Wube's arm pieces) are kept and asked again when the generation changes, and the stamp goes up only when one became ready; a safety net takes the raw generation once one has stayed untaken for 2 s (trailing), and the stamp is worked out once a frame. While a base loads, models finishing elsewhere no longer re-decide every arm and rebuild every chunk's resting arms each frame. `--stutter-probe` counts `arm_modes_cleared` and `arm_rest_all`. `off`: `ModelLibrary.generation`, as before (the same drawing: `tests/inserter_model_watch_test.gd`).
- --native-lod-mesher: - `--native-lod-mesher=off`: Distant Horizon's section meshes (lod_mesher.gd) and the far chunks' merged meshes (far_chunks.gd, Merge) are built in GDScript, as...
- --near: (the High distances by default: `--near 160`, `--cap 6000`, `--units` for Smooth belt items),
- --models-dir: `--models-dir=<dir>`: the models folder (its loose models, folders and zips as model packs) is `<dir>` for this run instead of `models/` beside Zenith; `tools/test_profile.py` gives the main checkout's to worktree runs (and isolates `Zenith.zip` into `<main checkout>/art-src/test-profile/models-zenith/` when `models/` also holds extra packs unless `ZENITH_TEST_EXTRA_PACKS=1` is set; explicit `ZENITH_MODELS_DIR` and `art-src/test-profile.json`'s `models_dir` stay untouched). Without it, as before.
- --network-icon: - `--network-icon=off`: no no-network icon over logistic chests out of every logistic network, whatever Interface → "Show missing logistic network icon" says, as before.
- --night-vision-fx: - `--night-vision-fx=off`: no night vision feedback: no sound as it turns on or off (the equipment's own
- --no-addons: `--no-addons`: no add-on is loaded, whatever `--addons=`, the settings file or the user folder says (tools/test_profile.py's bare profile). Without it, as before.
- --no-belt-stand-ins: the main thread instead of a worker, for comparing. `--no-belt-stand-ins` draws every belt whole
- --opaque-blend: contact shading. `--opaque-blend=off` keeps every BLEND material see-through.
- --optimistic-cache: - `--optimistic-cache=off`: wait for server `same` before mounting RAM/disk-cached chunks when re-entering an area.
- --optimistic-slice: - `--optimistic-slice=off`: replay a cached chunk (RAM or disk cache) whole in one call, the clock checked only between chunks, as before. On (default): one ste...
- --ents-slice: - `--ents-slice=off`: a packed `ents` message (a cache replay's step, or a live one while messages drain) applied whole, as before. On (default): `ENTS_SLICE` (64) records a step, the joins flushed after each, the part noted after the last; the chunk replaying isn't built until its replay is done; a live message's later slices go in front of the waiting messages (not for `same`'s replayed ones). Also joins a multi-part cache entry with `append_array` and sorts the optimistic queue by packed keys only when it or the focus changed.
- --oracle-at: `tools/bs_offline.py` from a recording serves too.) Experiments: `--oracle-at=TICK` reads every recorded lane
- --ortho-shadows: `--ortho-shadows=old` puts back the orthographic views' fixed shadow cascades (fractions 0.1 / 0.2 / 0.5) from before 0.3.2's fix. Under an orthographic camera (Factorio's view F6, F7's, the map's remote view) Godot ignores the sun's shadow distance and runs its splits from the camera's near plane to its far plane (2000 tiles, 4,710 with Distant Horizon's 96 chunks), so those fractions spread the nearest split over 200-470 tiles and only trees kept a shadow. By default (sun_shadows.gd `_fit_ortho`) the split fractions are set of the camera's own range so the first three splits (Low: the first) end just past the ground in view, the reach on the shadows' ladder and capped from the nearest ground.
- --ore-density: `--ore-density=classic`: 0.2.2's first scattering, 2, 4 or 6 rocks (under 400, from 400, from 2900; uranium 270
- --ore-look: `--ore-look=old`: a "pbr" pack's ore rocks drawn as any model (Burley diffuse, the file's occlusion picture on ambient)
- --ore-scatter: `--ore-scatter=auto` (default) as said; `--ore-scatter=on` scatters any plain ore model too, and a pack whose
- --out: `python tools/belt_ring.py --out <dir> [--puts 10,17] [--watch 5,12]` makes a moving ring the same way (replayed with
- --pan: `@pan` moves Factorio's view one pixel a frame instead. `python tools/flicker_count.py` (`--pan`)
- --pedia-unresearched: `--pedia-unresearched=off`: Factoriopedia's "Show unresearched" button greyed and pressed, everything listed, as before E5.
- --perf-warning: - `--perf-warning=off`: starts with the performance warning hidden (until Settings > Interface > Performance
- --period: --f --takers 2 --takers-from 10 --period 15 --take-window 100,900 --release 300,700`, replayed as below at
- --persist: `--reads-after=none` then applies no lane reads (the simulation alone), `--persist` says per update
- --pipe-covers: `--pipe-covers=off`: none; `--pipe-covers=own`: extract from each entity's own drawing pack ending instead of following the active pipe pack (`pipe_covers.gd`).
- --covers-batch: `--covers-batch=off`: each machine's pipe covers worked out again as every record of an `ents` message comes (its own, every neighbour's, every machine facing a pipe), as before. On (default): while a message's joins are batched, connections are only noted and the machines whose covers may change are covered once when the joins are flushed (`add_covers` in `--stutter-probe`, inside `add_joins`); connections' turned offsets and `PipeCovers.ports` kept per prototype; `_forget` skips the pipe/wall/belt tables a record's prototype isn't in (with `--world-fast-add`).
- --pipe-fluids: (`--pipe-insides=off` skips that), and the fluid inside is drawn behind the glass (`--pipe-fluids=off` hides it).
- --pipe-insides: (`--pipe-insides=off` skips that), and the fluid inside is drawn behind the glass (`--pipe-fluids=off` hides it).
- --pipe-warm-extra: - `--pipe-warm-extra=off`: the hover marks', Alt-mode's card shader's and the post effects' (SSAO, SSIL, glow, grade, fog, shadowed sun) pipelines are built whe...
- --pack-cache: `--pack-cache=<dir>`: model-pack zips unpack into `<dir>` instead of `user://model-packs`, so runs with fresh user folders share one unpacked copy (tools/test_profile.py). Without it, as before.
- --pipe-windows: `--pipe-windows=off`: none of the window models, insides or pipe fluids.
- --pipeline-warm: first fill or another process on the PC. With main's `--pipeline-warm` (pipeline_warm.gd, below) both
- --ports: --worktree <checkout> --ports <udp>,<game>,<rcon> [--at x,y] [--size 64] [--seconds 10] [--settle 40]
- --power-bar: `--power-bar=middle` (or `old`): restores the old yellow armour battery bar above the middle quickbar and character health beside the bottom-left armour slot; default shows armour battery power beside the bottom-left armour slot while the middle shows only health and energy shield.
- --predict-probe: - `--predict-probe=<out.json>[@builds]`: builds a wooden chest beside the character over and over
- --prio-delta-order: - `--prio-delta-order=off`: a chunk's `add`/`upd`/`del` may take the priority lane while an older delta for the same
- --priority-queue: - `--priority-queue=on|off` (on): movement commands (`walk`, `drive`, `enter`) send directly on input events and
- --probe-ab: ...at much slower, as a dense base's are. `--probe-ab=3` measures each variant three times between two "base" steps, which
- --probe-fly-speed: `--probe-fly-speed=<tiles/s>`: the stutter probe's route `fly` (cam-spike F0) level legs' speed (default 64; the free camera's fastest is 128). Route `fly`: the camera taken as the Cinematic camera's free camera has it (focus ahead, view cone), flown level, climbed to 300 tiles, turned half round, down, back, blended 1,500 tiles, glided back in 1.4 s, cut 400 tiles and handed back; each frame records its leg, the camera's speed and height, cuts, level switches and the main thread's CPU ms. `tools/bench/walk_bench.py --route fly --mock --headless [--fly-speed 128]` runs it against the mock's busy base and prints a table by leg.
- --probe-fine: single-player needs no RCON; `--probe-fine` keeps subtrees over 0.005 ms, not only over 0.1.
- --probe-fly-shot: `--probe-fly-shot=<dir>` (probe only): the stutter probe's route `fly` saves the window at fixed points of its eased blend, 60% through (`blend60.png`), where it ends (`blend_end.png`) and 0.5 s into the hold (`hold05.png`), for a before/after pop-in check (night-perf iteration 11); each read waits for the renderer, so such a run's frames are not for numbers.
- --probe-frame-sleep: `--probe-frame-sleep=<ms>` makes every frame that much slower, as a dense base's are. `--probe-ab=3` measures each variant three times between two "base" steps,...
- --probe-render-reads: `--probe-render-reads=old`: the stutter probe reads its passes and the renderer's steps on the main thread as before (each read waits for the render thread and logs Godot's sync warning on its debug build); default with the render thread on its own: from RenderStats' render-thread copy, plus a render-thread stamp a frame (`rt_lag`; `rt_behind` is a guard that can't trigger on Godot 4.7, whose sync drains the queue every frame) and `flush` kept without the draw (walk-t1). `--render-reads=old` leaves the probe on the copy, so an A/B of that switch doesn't measure the probe.
- --probe-rt-marks: `--probe-rt-marks=on` (default off; they cost the 4K walk ~1 ms of p99 and ~70 more frames over 16.7 ms): with the render thread on its own, the stutter probe queues a mark on the render thread after each subtree (`s:<name>`), each world.gd step (`x:<step>`), each far-merge install step (`fi_*`, with their main-thread times `w_fi_*`), each merged mesh made on a job (`fm_made`), the level switches (`lod_pre`, `lod_sw`), the draw (`draw_q`, `draw`) and the frame's end; a frame's `rtm` gives the render thread's ms on the commands queued before each mark, `rtm_max` the biggest, `rtm_seq` the whole order when one is 20 ms or more, `vmem_mb` its video memory; `rt_jobs` the world scripts' WorkerThreadPool tasks that ran on the render thread, by label (they queue through `RtMarks.add_task`) (rt_marks.gd, night-perf iteration 9). Probe only.
- --probe-render-times: `--probe-render-times` (each read waits for that thread). `--belt-items-sync` handles belt items on
- --probe-shot-after: written to the run's own user folder, then stands 10 s (`--probe-shot-after=<s>`): the shot's frames are
- --probe-shot-camera: `@shot` (L14) takes the camera up (`--probe-shot-camera=<height>,<pitch>[,hand]`, default 250 tiles at 22
- --probe-shots: left to build, `--probe-shots=<dir>` saves a screenshot of each step. Each step's medians (frame,
- --probe-stay: sets the seconds to settle and to measure, `--probe-stay` leaves the client running after the summary
- --probe-timing: cancels the graphics card's drift (compare each with the bases beside it), `--probe-timing=2,4`
- --probe-trace: `--probe-trace`, its walk summary and the bridge's f3dtrace lines read back as the earlier
- --probe-unload: counts (`--probe-unload` adds them to any route: chunks loaded, drawn, drawn past the square, kept past it,
- --probe-unload-walk: behind-cull hidden and queued, far merging's queues, the budget's grants); `--probe-unload-walk` also walks
- --probe-variants: exoskeletons make that 30-40 tiles a second), `@stand` stays put, `@variants` with `--probe-variants` (or `--probe-variants=ssao off,trees
- --probe-lines: - `--probe-lines=<n>`: with `--stutter-probe` headless, the window counted as `<n>` lines (16:9; a headless window is 64) so what goes by the size on screen (levels of detail, `--zoom-lod`'s merges) is as in a real window (tools/bench/zoom_lod_census.py passes 1080).
- --probe-warmup: (a harness that takes screenshots after the route ends it), `--probe-warmup=30` waits longer and until no chunk is
- --profile: and "Entity distance". `python tools/ups_probe.py --port <rcon> --seconds 30 --profile`
- --puts: `python tools/belt_ring.py --out <dir> [--puts 10,17] [--watch 5,12]` makes a moving ring the same way (replayed with
- --python: ...`blender --background --factory-startup --python tools/models/nature/build_nature.py -- <names>`, then `tools/models/part_colors.py <names>` and `tools/models/b...
- --quality-marks-static-cache: ...`, `alt_overlay.gd`, `alt_arrows.gd`): `--quality-marks-static-cache=off` rebuilds all entity quality-mark transforms every refresh instead of caching static en...
- --queue: lane reads: `--belts 40 --queue 36 --take 25 --feed 6 --ticks 2400 --hands-radius 4`, replayed with
- --quit-probe: - `--quit-probe=<seconds>`: quits after that long without the exit guard, so a hang on quitting
- --rail-from: distance (under 40 tiles, up close too); `--rail-from=<x>,<y>` starts the rail planner there once
- --read-probe: (with belt_sim.gd, only lanes whose items go on into recorded lanes alone); `--read-probe` (belt_sim.gd)
- --reads-after: `--reads-after=none` then applies no lane reads (the simulation alone), `--persist` says per update
- --record-bounds: [--record-bounds view|square] [--draw-dump on|off] [--client-arg=<arg>] [--client-setting=<key>=<value>]`. It starts that checkout's server on a copy of its `se...
- --release: --f --takers 2 --takers-from 10 --period 15 --take-window 100,900 --release 300,700`, replayed as below at
- --reliable-reorder: - `--reliable-reorder=off`: reliable messages that arrive after a NACKed gap are handled at once, before the
- --relief-fade: and aren't made past that; off altogether at Level of detail Low. `--relief-fade=off` keeps them at
- --remote-drive: `--remote-drive=off`: disables remote driving of locomotives from their window ("Drive remotely") and remote view (`train_window.gd`, `factorio_ui.gd`, `player_input.gd`, `driving.lua`). On by default (`--remote-drive=on`).
- --remote-surface: `--remote-surface=<index>` its world in the remote view; `--update-rate=<0-3>` asks the bridge
- --render-distance-split: ... `graphics.distant_horizon_manual`, or `--render-distance-split=manual`) `Settings > Graphics` has separate `View distance (full)` (`graphics.view_radius`, `2.....
- --render-reads: - `--render-reads=old` (and the setting Graphics > "Render on a separate thread", on by default, off = the main thread draws as before; needs a restart): with t...
- --render-safe-jobs: `--render-safe-jobs=off`: cliff walls', model LODs', terrain, chunk prep, Distant Horizon section mesh and chunk bake, decoratives and decor sheet, and belt lanes' jobs on Godot's WorkerThreadPool as before; `=<kinds>` (comma list of `cliff`, `lods`, `terrain`, `prep`, `dh`, `decor`, `lanes`) moves only those (`=cliff,lods` = iteration 9's set). Default: on Zenith's job threads (job_pool.gd), which Godot never runs its render pump on: stock Godot 4.7.2's render thread, waiting for commands, runs the pool's next task, and every draw waits until it returns (night-perf iteration 9 caught 41-897 ms render waits right after such a job was queued). Same work and results, only where it runs.
- --research-list: `--research-list=old` puts back the technology screen's list as before 0.3.2 (v032-fo-t): keyed on the whole technology list as JSON (143,000 characters on every refresh), freed and made again whenever it changed, every slot's tooltip worked out as it was made, and nothing built until the screen opens. By default the list's slots are kept by technology and updated in place (one changed is set up again, the order fixed by moving them, one sort per `techs` message, keyed on the model's `techs_rev`), tooltips are worked out as the mouse comes on a slot, the list is built while the screen is closed after the technologies arrive (12 slots a frame) so the first open adds none, and an `rs` while it is open moves only the research's own progress. It looks and acts the same either way.
- --render-thread: `user://engine.cfg`), or start once with `--render-thread safe` before the `--`.
- --replay: [--json <out>] [--lock <file>] [--keep <dir>] [--replay every-tick|update] [--replay-arg=<arg>] [--tail-wait 30]
- --replay-arg: [--json <out>] [--lock <file>] [--keep <dir>] [--replay every-tick|update] [--replay-arg=<arg>] [--tail-wait 30]
- --replay-bre: `--replay-bre` so the client's re-reads are answered, as the bridge answers them live).
- --drain-head-again: - `--drain-head-again=on|off` (on): when a message the messages' slice handles puts entries in front of the waiting messages (`requeue_front`: a live `ents` message's later slices), the slice runs them in the same drain while its time lasts. `off`: the slice stopped at them and they waited for the next frame, as before (`tests/bridge_queue_stress_test`).
- --replay-kinds: - `--replay-kinds=on|off` (on): a kept message the bridge hands again (`Replay`, world.gd's kept chunks via `requeue_front`) carries its message type, so the messages' slice guesses its cost by type (`FrameBudget.item_est` `replay:<t>`: a kept chunk's `ents` costs far more than its `cq`) and `--stutter-probe` names it `replay:<t>`; the probe also times the fast lanes one message at a time (the frame's slowest message) with parts `br_me`, `br_prio`, `br_live`, `br_belt` (`br_fast`'s shares). `off`: one `replay` estimate for all kept messages, as before. The handled order is the same either way (`tests/bridge_queue_stress_test`).
- --rest-arm-basic: - `--rest-arm-basic=live|stick` (live): an inserter with no arm model (a mod's: no rig, no Wube pieces) rests drawn as its live arm is (the placeholder arm: turntable, shoulder post, upper arm, forearm, hand and two fingers in its prototype's colours, `Visuals.instance_material`, casting shadows) in the per-chunk resting MultiMeshes. `stick`: as before 0.3.1, a thin 3-box stick in the rest shader without a shadow (about 7 instances an arm instead of 3, up to 6 MultiMeshes a chunk instead of 1).
- --rest-arm-shadows: - `--rest-arm-shadows=live|tier` (live): a resting 3D inserter arm casts its shadow wherever a live arm would (live arms always cast): in every chunk whose shadows reach the ground in view, at every Level of detail. `tier`: as before 0.3.1, in chunks past the ring round the character (shadow tier FAR) only on High/Ultra (`--inserter-shadows`). Costs on Low/Medium about one shadow-pass draw per far chunk with resting arms per arm mesh (a rig's 4-5, Wube's pieces 2, the placeholder's 6).
- --rest-arms-chunked: ...polling/uploads in `quality_marks.gd`; `--rest-arms-chunked=off` rebuilds one global resting-arms `MultiMesh` buffer instead of updating only dirty per-chunk `M...
- --rest-arms-index: - `--rest-arms-index=on|off` (on): resting inserter arms come from a per-chunk index of its inserters and belts (one walk of the chunk, made again when its entities change), their 3D and picture arms posed by `InserterArmsNative` a model at a time (inputs kept per inserter), a new arm's belt at its pickup looked up in the cells round it, and the resting arms' shadow settings checked 32 chunks a frame. `off`: as before (every entity of the chunk walked, each resting arm posed in GDScript, every chunk's shadow every frame).
- --rest-arms-job: - `--rest-arms-job=on|off` (on): with `--rest-arms-index` and the native library, a chunk's resting-arm index is made in one `InserterArmsNative.rest_index` call (its records walked in C++) and, once every inserter in it has its native row, a rebuild of its resting arms is one `InserterArmsNative.rest_batches` call over the rows kept grouped per model (live arms left out there), no GDScript loop over its inserters; the same buffers. `off`: the index walked and the rows batched in GDScript, one native call a model, as before.
- --rest-arms-region: - `--rest-arms-region=<n>|off` (2): resting 3D inserter arms of n x n chunks (2: 64 x 64 tiles; 4 culls coarsely and drew the most triangles in the bench) are drawn by one `MultiMeshInstance3D` per arm mesh instead of one per chunk (each also one draw in every shadow pass). The per-chunk work is unchanged (worked out when a chunk's entities or live arms change); only the upload joins the region's chunk buffers when any of them changed. Same meshes, layouts, materials, colours and poses; a region casts shadows if any of its chunks would (`--rest-arm-shadows` per chunk as before) and shows if any of its chunks shows; Godot works out its bounds from its instances. `off` (or `1`): one per chunk, as before.
- --resolve-memo: `--resolve-memo=off`: a record's model, readiness and parts asked of ModelLibrary in three calls and its contact rings worked out every build, as before (on: `resolve_entity`, kept per generation, rings kept on the record); the records `--native-collect` walks still append their kept rings, so turn both off for the old path in full.
- --resync-guard: - `--resync-guard=on|off` (on): a slow join can't loop. `off`: as before. Why: on a slow PC (the second PC,
- --reuse-server: updates|tick] [--camera top|free|<yaw,pitch,dist[,ortho]>] [--stand-in] [--reuse-server] [--shots <dir>]
- --review-aim: tools/models/review.py starts) with `--review-box=<w>,<d>,<h>`, `--review-aim=<height>`,
- --review-box: tools/models/review.py starts) with `--review-box=<w>,<d>,<h>`, `--review-aim=<height>`,
- --review-fly: `--review-views=<a,b,...>` and `--review-fly=<path.json>` (a camera flight);
- --review-views: `--review-views=<a,b,...>` and `--review-fly=<path.json>` (a camera flight);
- --rig: Checked by model_textures_test.gd (`-- --rig=<a modeller's inserter.glb>` for theirs) and
- --robot-items: `--robot-items=off` disables carried 3D items on flying `logistic-robot` and `construction-robot` entities (`graphics/robot_items_3d`, on by default) and skips `rci: 1` in `hello`.
- --robot-nodes: `--robot-nodes` draws robots a node each, as before robot_swarm.gd, for comparing.
- --robot-probe: - `--robot-probe=<out.json>[@seconds]`: stands still and records what each frame costs with the
- --robot-sim: - `--robot-sim=on|off` (on): simulate worker robot flight on the client and GPU (`rb`, wire version 4, smoothly crossing Factorio 2.0/2.1's 20-tick position-lim...
- --robots: movers in view (frame, movers' script time, draw calls, GPU); with the mock's `--robots N`.
- --runs: `--groups` to say `bg` too, `--runs` to say `br` (straight runs moved by the client). It warms up for

- --quick-pipette: - `--quick-pipette=window`: a quickbar key on an empty slot pins only an item hovered in a window, as before B1 (default: also the pipette on the world under the mouse, Factorio 2.1.21's quick pipette; Settings → Interface → Quick pipette off turns both off).
- --quickbar-records: - `--quickbar-records=off`: a blueprint-library record held and clicked onto the quickbar pins its item's name and no record slots show, as before I3 (default on).

### Flags S–Z

- --sample: (`tools/belt_sim/record.py --sample updates`: only the ticks the bridge sends an update on, all the
- --scene: item-seconds (`tools/belt_quirks.py`; on the take's lane 13.6 -> 0.3%); `tools/belt_build_mine.py --scene
- --seconds: and "Entity distance". `python tools/ups_probe.py --port <rcon> --seconds 30 --profile`
- --settings: [--settle-max 180] [--first-bs 60] [--settings automatic|unlimited] [--hold60 on|off] [--record
- --settings-layout: - `--settings-layout=old`: Sound, Controls, Interface, Other, Mod settings, Camera and Factorio as their previous single-column pages (headings and rows) instead of the 3-column category cards with per-category `More` buttons on the wide pane (Graphics has its own `--graphics-layout=old`).
- --settings-probe: - `--settings-probe=<folder>[@seconds]`: after 25 s (or the seconds given) changes every row of the
- --settings-probe-restart: put back afterwards. `--settings-probe-restart` then writes a set of non-default values for the next
- --settings-probe-verify: start, which `--settings-probe-verify` reads back in the game (`<folder>/verify.txt`). Use a user
- --settings-scroll-to: - `--settings-scroll-to=<control name>` (with `--menu=settings:<tab>`): that setting scrolled into
- --settle: --worktree <checkout> --ports <udp>,<game>,<rcon> [--at x,y] [--size 64] [--seconds 10] [--settle 40]
- --settle-max: [--settle-max 180] [--first-bs 60] [--settings automatic|unlimited] [--hold60 on|off] [--record
- --shader-refresh: **Shader refresh** (on by default; `-- --shader-refresh=off` skips it, `--shader-refresh=force` refreshes this start, `--shader-refresh=clean` wipes on every new stamp as before 0.3.2): a new engine's first start deletes the caches and starts again, new shaders only warm up...
- --shader-variants: `--shader-variants=all` writes Godot's stock shader versions into `user://engine.cfg` for the next start (`xr/shaders/enabled=true`, `rendering/shader_compiler/disabled_scene_variants=0`): every 3D shader compiled in all 50 versions as before 0.3.2. By default Zenith compiles no VR (two-eye) versions (`--xr-mode on` turns them on for a VR run) and, on Zenith's Godot (patch `0004`), no lightmap/VoxelGI/GI-bake/SDFGI versions (14 of 50 left; Godot's official engine ignores that setting and keeps 28). For add-ons that use LightmapGI, VoxelGI or SDFGI. Start again without it to go back.
- --shadow-filter: `--shadow-filter=old` puts back the soft filters from before the shadows' steps 2-3: Soft Low (4 taps)
- --shadow-fit: `--shadow-fit=old` fits the sun's shadow map as before the shadows' stability work: whether the view
- --shadow-pancake: small and dense (`--shadow-pancake=<tiles>` sets it). Anti-aliasing is unchanged: no screen-space AA
- --shadow-runs: ...date only boundary diffs when panning. `--shadow-runs=off` and `--far-decide-runs=off` rescan all loaded chunks; `--far-prep-guard=off` skips cancelling in-flig...
- --shadow-small: - `--shadow-small=old`: every model in a chunk casts into the sun's shadow map at every shadow tier, as before. On (default): models whose top is under 0.08 til...
- --share-textures: kept apart from its smooth use. `--share-textures=off`: every model its own copies.
- --shift-wheel-hscroll: `--shift-wheel-hscroll=off`: turns off the Shift+wheel leak fix (the `ModelPreview` pass-through inside horizontal `ScrollContainer`s and the end-of-pane swallow in `factorio_ui.gd` / `player_input.gd`), as before.
- --shots: updates|tick] [--camera top|free|<yaw,pitch,dist[,ortho]>] [--stand-in] [--reuse-server] [--shots <dir>]
- --shut: Offline (`tools/belt_bursts.py --mode out --open 99999,99999 --shut 1,1 --feed --feed-loose 0.1 --tier yellow
- --signal-skip-same: `--signal-skip-same=off` refreshes every rail/chain signal glow every 0.5 s as before (`signal_lights.gd`); on, an unchanged refresh keeps its glows.
- --signal-omni-lights: `--signal-omni-lights=on` restores pooled `OmniLight3D` nodes on rail/chain signals (`signal_lights.gd`; off by default).
- --silo-red-lights: `--silo-red-lights=on`: the red blinking beacons round the rocket silo's launch pad during a launch, as before (off by default, owner's call).
- --sim-dump: the bridge offline; `tests/belt_bs_replay.gd --every-tick --ie-wire=0 --sim-dump= --belt-draw-dump=` replays
- --sim-dump-near: `draw.bin.apply.jsonl`) came within a point of the live run's frozen and sliding shares. `--sim-dump-near` (with
- --size: --worktree <checkout> --ports <udp>,<game>,<rcon> [--at x,y] [--size 64] [--seconds 10] [--settle 40]
- --slots-coalesce: - `--slots-coalesce=off`: every `slots` message (the bridge's inventory slot list; one every 6 ticks while F is held on a belt) runs the craftable counts and `inventory_changed` (quickbar, weapons, auto-sort, the inventory window's grids, Factoriopedia prefetch) inside the message, twice, as before. On (default, fix/slots-lag): the message updates the slots, filters, planner icons and item counts at once (`inventory_arrived`, which predicted.gd's L2 spends follow) and queues one flush at the frame's end (`UiModel.flush_inventory`: craftable counts, then `inventory_changed` once), however many arrived that frame. With `--stutter-probe` / the spike log the message is part `sl_msg` and the flush `sl_craft` + one `sl_<method>` part per listener.
- --smooth-bars: - `--smooth-bars=old`: in a machine's window only the craft/mining and fuel bars run on between updates; the purple productivity bonus bar, a lab's research bar with its % and the lab's science pack pies are set from each message, and the window is rebuilt at each 5% bonus, each 1% of research and each `ld` change, as before (default: those run on in place too through `smooth_bar.gd`, a crafter's bonus at its `ps` x `pb`, the rest at the rate learnt from the updates; only bars in an open window move).
- --soak-probe: - `--soak-probe=<out.json>[@minutes]`: a long session (30 minutes): walks a square, opens windows,
- --soft-shadow-atlas: of detail from before sun_shadows.gd, for a whole run. `--soft-shadow-atlas=4096` caps the sun's shadow map at 4096 while the
- --source: missing (0.8%), and the far end of `tools/belt_build_mine.py --source` flapped every 24 ticks.
- --spacing: 99.91%; `--scene mine --source --spacing 64` (K22, a packed moving line): phantoms 2.06 -> 0.16% of what is drawn
- --spike-cam: `--spike-cam=off`: a spike line without its camera part, as before. On (default, cam-spike F0): each spike line ends with `cam <view|first|taken|none> <tiles/s> [cut]`, the pipelines compiled in the frame and `cpu <ms> of <wall ms>` (the main thread's CPU time from `JobPoolNative.thread_cpu_usec`: a long frame with little CPU was the thread stood still, not working); the log's header names the client's process priority and whether the server runs on this PC (again when the priority changes).
- --spike-log: **The spike log** (`-- --spike-log[=ms]`, or the debug menu's Tests → Spike log; off by default;
- --spike-render: `--spike-render=off`: a spike line without its render part (draw calls, the viewport's measured CPU/GPU ms, the renderer's stages with Godot's `--gpu-profile`) and with the draw bucket even with the render thread on, as before (PROFILING-NOTES, the spike log's render part).
- --split-reconcile: 5.92% -> 2.83% off on rec80, 6.18% -> 4.20% on rec80b (belt_sim_replay.gd `--split-reconcile=off`).
- --split-wake: belt_sim_replay.gd `--split-wake=old`, tools/belt_sim/sim.py `--wake-rule r0|r4`). Splitters with a priority
- --ssil-zoom-fade: ...l-paraboloid on the character lantern; `--ssil-zoom-fade=off` leaves SSIL on across all zooms instead of fading out alongside SSAO.
- --st-slice: `-- --st-slice=on|off` (on): a machine states message (`st`) of more than 64 states waits in world.gd and is applied
- --stall-watchdog: **The stall watchdog** (on by default; `-- --stall-watchdog=off`, `--stall-watchdog=<seconds>` for its wait, 5 unless
- --stand-in: updates|tick] [--camera top|free|<yaw,pitch,dist[,ortho]>] [--stand-in] [--reuse-server] [--shots <dir>]
- --stand-in-cap: --bs --capture` instead of Zenith (no Godot, no screenshots: for bridge-only runs; `--stand-in-cap`,
- --stand-in-near: `--stand-in-near` are its `bfar`). `--reuse-server` keeps the server running on its save copy after the
- --status: run.json beside the stream, or `--status`, `--settings-file`) and how the replay ran. The headline
- --stop-labels: `--stop-labels=alt` restores floating 3D train station names over stops while Alt-mode is on (default `map`: station names show only in map view).
- --stop-name-count: `--stop-name-count=off`: no "[n]" after a train stop's name in its window, as before; on (the default) it counts the force's stops on that surface with the name, Factorio's "The number of stops with this name." (`train_window.gd`, the bridge's `stop.named`).
- --stop-server: worktree's mod changed (copied in again); `--stop-server` stops it. `--main <checkout>` runs the same
- --stream-lookahead: - `--stream-lookahead=off`: disable flight-velocity priority biasing along movement direction.
- --stream-window: - `--stream-window=legacy|<N>`: restore fixed `STREAM_MOVING = 12` / `STREAM_STILL = 32` non-sliding subscription throttling (`legacy`), or force a custom in-fl...
- --sub-incremental: ...ows` directly without hashing vectors. `--sub-incremental=off` rebuilds wanted/subscribed lists in full.
- --sun-step: arms, so the filter is made to leave none. `--sun-step=<degrees>` (measuring only; 0, the default, is
- --systems: buildings being drawn. `python tools/moving_summary.py run.json ... --systems` summarises runs: the
- --tail-wait: [--json <out>] [--lock <file>] [--keep <dir>] [--replay every-tick|update] [--replay-arg=<arg>] [--tail-wait 30]
- --take: lane reads: `--belts 40 --queue 36 --take 25 --feed 6 --ticks 2400 --hands-radius 4`, replayed with
- --take-window: --f --takers 2 --takers-from 10 --period 15 --take-window 100,900 --release 300,700`, replayed as below at
- --taker-every: 0.69 / 1.63 / 0.70%, phantoms 7.95 / 8.20 / 7.96%, hops 139 / 22 / 47; with `--taker-every 12 --hands-radius 4`
- --takers: --f --takers 2 --takers-from 10 --period 15 --take-window 100,900 --release 300,700`, replayed as below at
- --takers-from: --f --takers 2 --takers-from 10 --period 15 --take-window 100,900 --release 300,700`, replayed as below at
- --tank-window: - **Storage tank level window**: off by default (owner); `--tank-window=on` draws it again (`fluids_power.gd` `tank_windows`).
- --teleport: --udp-port 34200 --teleport -272,-16 --seconds 40 --json out.json` against a running server (on a
- --terrain-layers: (`--terrain-layers`, below) the array has room: a new kind of ground is written into its own layer on
- --terrain-native: ...4,000 buildings 1.0-1.4 s -> 37-55 ms. `--terrain-native=off` (or the add-on's setting off, or a platform without the library): its GDScript, as before.
- --terrain-opt: sets a parameter on both ground materials. `--terrain-opt=old` brings back one surface and `terrain_old.gdshader`
- --terrain-probe: - `--terrain-probe`: every 5 s prints how long chunks waited for their tiles and their ground, and
- --build-slice-tight: `--build-slice-tight=on`: a chunk build's records' pass checks its deadline every 4 slow records (chunk_view.gd `_walk_records`; one is 100-300 µs) instead of every 16, and `_rebuild_dirty` starts a chunk's first build after the frame's first only while its typical cost fits (FrameBudget.item_est `build:first`). Off (the default): as before. Tried for the 11-22 ms `build` slices against a 6 ms grant in tests/chunk_in_bench.gd; the A/B there was a wash under load (worst `build` frame 35.1/34.4 ms on vs 38.6/29.6 ms off, two interleaved runs each): the long slices are a first build's own records' pass, not the one more build.
- --terrain-finish-predict: `--terrain-finish-predict=on`: world.gd `_finish_terrain_jobs` counts the next finished terrain mesh's typical cost before putting it in (FrameBudget.fits / item_est, as `lod_install` does), at least one a frame. Off (the default): the clock alone between them, as before. Tried for the 3 ms slice that started another chunk's mesh with 100 µs left; the A/B in tests/chunk_in_bench.gd was a wash (worst terrain_finish frames 12-15 ms on, 3-9 ms off, two runs each under load: the worst frames are single meshes of 10-15 ms, which no prediction shortens).
- --terrain-prune-thread: `--terrain-prune-thread=off`: the ground pictures' disk cache (user://tex-cache) is pruned on the main thread in TerrainTextures.poll() after a picture was written, as before (the folder scanned, every file's time read: 2-14 ms a frame in tests/chunk_in_bench.gd). On (the default): on a worker thread, one prune at a time.
- --terrain-upload-thread: - `--terrain-upload-thread=on` (the default; off as before): the terrain Texture2DArray (every layer
- --tex-cache: the oldest going first. `--tex-cache=off` (shared with the ground's textures): no disk cache.
- --textured-lod: - `--textured-lod=legacy`: restores the fixed `[64, 32]` px switch sizes and `[0.3, 0.15]`
- --ticks: lane reads: `--belts 40 --queue 36 --take 25 --feed 6 --ticks 2400 --hands-radius 4`, replayed with
- --tier: `python tools/belt_bursts.py --out <dir> --mode out|take [--tier turbo]` makes the scenes (its header says how
- --tile: [rec.json] [--bench] [--tile=N]` starts from the recording's first tick, steps on by itself given only what
- --toggle-entity: `--toggle-entity=off`: Factorio's "Toggle entity" control does nothing, as before E2.
- --trace: --trace=<f3d-ih-trace.jsonl> [--events] [--lose=0.18]` the layer against a real trace, fed samples or
- --tooltip-keys: - `--tooltip-keys=off`: no "Activate tooltip" key (Shift shows nothing early) and no Shift + wheel scrolling of the entity tooltip, which is as tall as its lines again (QOL-GAPS E3), as before.
- --train-distance: `--train-distance=off`: the train states say "Heading to X" without Factorio's " [N m]" (the tiles left on the train's path, `gui.tr.dist`, `trl`'s and `stop.trs`' distance: TRAIN-GAPS S6) in the trains overview's cards, the train stop's cards and the locomotive's status line, the locomotive's status line shows the entity status ("Working") instead of the train's state, and a train at a signal says "Waiting at a signal" again.
- --train-state-icons: `--train-state-icons=off`: no train state icons over locomotives in the 3D world from `tr` (TRAIN-GAPS O4, FFF-395: "No path" flashing, always; "Destination full" steady, in Alt-mode); the no-path icon comes from the alert list (`al`'s `train_path`) again.
- --train-paths: (O3) the map view and the minimap draw the path of the train whose locomotive window is open, and the map view, hovering a train stop, the paths of the trains heading there (FFF-403), in Factorio's colours (white in a red outline, `utility-constants.lua` chart). The client asks for them (`train_path`, at most once a second) only while shown. `--train-paths=map`: the map view only; `--train-paths=off`: none, as before.
- --trains-overview: (O1, O2) the train overview's Trains tab lists the trains' routes as Factorio's ("Coal Base → Coal Mine [2]", "[Empty]", "Manual mode"; no "All trains" row: none chosen shows every train) and its Stations tab the force's stops by name from the mod's `tsl` ("[n]" stops, "Trains: n / limit", the circuit-limit and circuit-disabled icons, Factorio's limit note). `--trains-overview=old`: All and the stations with their trains, as before (no `stations_list` asked for).
- --tree-impostor: `--tree-impostor=off` disables solid non-discard crown shadow hulls, coarsened wood shadow indices, and the 4th far tree LOD tier in `model_lods.gd`.
- --tree-lod: - `--tree-lod=off`: disables card-level view LODs on trees, keeping full leaf cards at every distance as before.
- --tree-shadow-decimate: ...ps vertex-stage lane distance culling; `--tree-shadow-decimate=off` keeps all non-core leaf cards in tree shadow stand-ins; `--far-coarse=off` disables the oute...
- --tree-sheen: Trees (and rocks with grain): `--tree-sheen=old` (also `--grass-backlight=old`) keeps the 0.2.2 specular 0.5-0.2; default is matte (0.05, roughness 1). `--night...
- --truth: `godot --headless --path client -s res://tests/belt_bs_replay.gd -- --stream=bs.jsonl --truth=rec.json
- --udp-port: --udp-port 34200 --teleport -272,-16 --seconds 40 --json out.json` against a running server (on a
- --units: (the High distances by default: `--near 160`, `--cap 6000`, `--units` for Smooth belt items),
- --unload-fast: - `--unload-fast=off` (P4: "5 seconds after looking away to gain FPS", "running leaves rendered chunks and LODs"): restore the old unloading. On (default): the ...
- --unload-shed: `--unload-shed=off`: an unloaded chunk's node freed whole in one step of the unload slice, its MultiMesh with it, as before. On (default): the chunk is taken apart leaf by leaf and each mesh instance's mesh or MultiMesh goes to free_later.gd first, so the slice's longest step is a node without its buffers (unload_burst_perf_test).
- --update-rate: `--remote-surface=<index>` its world in the remote view; `--update-rate=<0-3>` asks the bridge
- --vehicle-driving-mode: `--vehicle-driving-mode=steering|heading`: overrides Settings → Controls → "Vehicle driving mode" for one run (`steering` forces Steering-only behaviour, `heading` turns and accelerates cars and tanks toward the pressed screen direction; locomotives, remote driving too, and spidertrons stay on steering).
- --view: `--view=-4,4,52,13` and scored by `tools/belt_quirks.py --every 30`, draws stop-and-go lanes standing (E46).
- --view-drift: item is in view; `--view=x,z,w,h` gives the ground view the records are planned for, moved `--view-drift=dx`
- --view-dump: replays the capture through that build's belt_items.gd (`tests/belt_bs_replay.gd --view-dump
- --wait-progress: `--wait-progress=off`: the schedule of a train waiting at a stop shows no progress (TRAIN-GAPS S5: on, the current record's wait conditions fill orange as they come on and go green once fulfilled, as Factorio's train_schedule_(partially_)fullfilled_condition_frame, from the bridge's `gui.tr.wp`, and the station's bar gets a strip of the whole wait by AND / OR).
- --wake-prio: or a filter stay out of it (tools/belt_sim/sim.py `--wake-prio` shows it worse on one recording).
- --wake-rule: belt_sim_replay.gd `--split-wake=old`, tools/belt_sim/sim.py `--wake-rule r0|r4`). Splitters with a priority
- --walk-shape: `--walk-shape=off`: a chunk's first build resolves every record in GDScript (`_walk_rec`), as before (on: records whose shape a build already resolved get their row from the shape's template in `ChunkBuildNative.collect_rows`; [A chunk's first build from shape templates](#chunk-streaming-the-views-direction-the-area-cache)).
- --webp-wire: `--webp-wire=off`: a model whose pictures are WebP (`EXT_texture_webp`, a pack shrunk by `tools/models/compress_pack.py` or `package.py --pack-textures webp`) is read by Godot's glTF reader with its pictures, as before; on (default) its pictures are left out of Godot's reader and decoded by `model_textures.gd` (`Image.load_webp_from_buffer`) as PNG and JPEG pictures are, shared and disk-cached (`tests/model_webp_test.gd`).
- --warm-ahead: - `--warm-ahead=on|off` (on): a cold/`all` staged warm-up (shader_warmup.gd) asks for every shader's threaded load at the start and keeps each item hidden until all have arrived, then shows them a few a frame; `off` = the paced look-ahead as before.
- --warm-rings: ...eps full-detail meshes for far ghosts; `--warm-rings=<n>` sets warm ring retention (`0..12`, default `4`); `--belt-lane-vcull=off` skips vertex-stage lane dista...
- --warm-shaders: - `--warm-shaders=loaded|all|cold|off` (loaded): shader_warmup.gd uses the world's shaders once while the client starts (`all` or cold start compiles all; warm `loaded` touches cached batches; `cold` skips on warm launches; `off` skips).
- --worker-threads: - `--worker-threads=all|<n>` (headroom cap in `user://engine.cfg`): caps `threading/worker_pool/max_threads` so background shader/asset jobs leave CPU cores free for the OS and other apps (`all` or `-1` uses Godot's default `-1`).
- --warmup: `--warmup` seconds (20 by default) and then records the bridge's per-module times, the game's UPS,
- --watch: `python tools/belt_ring.py --out <dir> [--puts 10,17] [--watch 5,12]` makes a moving ring the same way (replayed with
- --windows: tools/join_hitches.py out.json [--windows] [--md]` then gives frame-time percentiles, the frames over 25
- --within: `check truth.json drawn.json [--within x0,y0,x1,y1]` compares where the client drew them with
- --worktree: --worktree <checkout> --ports <udp>,<game>,<rcon> [--at x,y] [--size 64] [--seconds 10] [--settle 40]
- --world-fast-add: ...cargo joins per `"ents"` chunk packet. `--world-fast-add=off` classifies and joins each record individually.
- --worm-state: to step through a loop, as each screenshot takes longer than a frame) and `--worm-state=<0|1|2>`
- --zoom-lod: - `--zoom-lod=on|off` (on): in normal play (the angled view round the character) levels of detail go by the size on screen (zoom_lod.gd): far chunks merge where a tile at the chunk's nearest point is under 18 px (95 tiles from the camera at 1080 lines; the picture's lines up to 1080, so 1440p/4K merge where 1080p does and the render scale doesn't change it; times Level of detail's merge scale), whole again above 22.5 px; the circle round the character never merged shrinks from 40 tiles (its tiles 27 px and up) to 16 (18 px and below: the furthest default zoom, a 4-tile band at its edge); model levels are measured from the camera, the 40 tiles round the character never coarser than before. `off` = the character-anchored distances as before (model levels from above the character, merges at 140/98/70 tiles by zoom tier).
- --zoom-lod-fade: - `--zoom-lod-fade=on|off` (on): with `--zoom-lod` a far chunk's merge and unmerge cross-fade over 0.4 s (the models' 4x4 screen door, timed in the shaders by `f3d_time`; shadows change at the fade's start and again at its end, not dithered; MultiMeshes a rebuild makes under the merged mesh stay hidden until all are in, then fade in together); `off` = switched at once as before.
- --zoom-lod-near: - `--zoom-lod-near=<tiles>` (16): with `--zoom-lod`, the circle round the character kept whole at the furthest zooms (it grows back to 40 tiles as the view zooms in).
- --zoom-lod-px: - `--zoom-lod-px=<n>` (18): with `--zoom-lod`, the pixels a tile below which a far chunk merges (whole again at 1.25 times that): smaller keeps detail further out, larger merges sooner.
- --type-search: - `--type-search=off`: no type to search (a letter over the crafting tab or the recipe chooser starting its search) and Enter keeps a search field focused, as before I4 (default on).

## Menu, Launch, Mock, Relay & Native Switches (from Running Guide)

Flags consolidated from [RUNNING.md](RUNNING.md) so the running guide stays scannable while keeping every `--flag` documented.

### Graphics, Upscaling & Native Fast-Paths

| Switch | Default | Purpose |
|---|---|---|
| `--rendering-driver d3d12\|vulkan` (Godot's own, before `--`) | `d3d12` on Windows | The renderer for this start, over **Settings → Graphics → Renderer** (`graphics.renderer`, written to `user://engine.cfg` as `rendering/rendering_device/driver.windows`; applies after a restart). Direct3D 12 is the Windows default since 0.3.1 (about half Vulkan's memory in the overnight soak); `project.godot` falls back to Vulkan when Direct3D 12 can't start. Linux and macOS unchanged. The shader refresh's restart keeps it, and the staged shader warm-up runs once per driver (`driver=` in `user://build-stamp.txt`). |
| `--upscaler=bilinear\|fsr1\|fsr2\|fsr3\|fsr4\|dlss\|auto` | the setting (`fsr2`) | 3D viewport upscaler for one run, over **Settings → Graphics → Upscaling** (`fsr` aliases `fsr1`; `fsr2.1`/`fsr2.2` alias `fsr2` for AMD FSR 2.2 Temporal; `fsr4` is AMD FSR 4.1, Radeon RX 6000 or newer, `fsr3` AMD FSR 3.1, any GPU; `fsr4.x`/`fsr3.x` alias them). `fsr4`, `fsr3`, `dlss` and `auto` need a build with the engine hook and the vendor runtime (none yet, [RUNNING.md](RUNNING.md#upscaling)): until then `fsr4`/`fsr3`/`dlss` draw with FSR 2.2 (`fsr4` on a PC without a supported Radeon: FSR 3.1 where that can run) and `auto` picks FSR 2.2. An unknown value is `fsr1`, as before. |
| `--fullscreen-resolution=old` | Resolution is the real size | Resolution as before `alt/resolution-fix`: in full screen a size below the monitor's scales the 3D picture down (times Game render scaling, so an upscaler's quality changed with it), the full-screen list offers sizes below the monitor's, a window resized by hand doesn't change the setting, and the one-time drop of a saved full-screen Resolution doesn't run ([RUNNING.md](RUNNING.md#upscaling)). |
| `--fsr2-fixes=old` | current fixes | Restores pre-fix LookPass reactive alpha, sharpening, and orthographic FSR2 fallback behavior. |
| `--temporal-motion-vectors=on\|off` | `on` | Toggles native MultiMesh per-instance motion vectors for moving belt items, robots, and creatures under TAA / FSR 2.2. |
| `--temporal-mv-bands=0\|1\|all` | `0` | Belt item bands writing native motion vectors (`0`: close Band 0 only; `1`: +Band 1; `all`: all; Band 2 stays GPU-record). |
| `--belt-mv-native=off` | native | Forces the GDScript `BeltMv` fallback instead of native C++ motion-vector transforms. |
| `--belt-reactive-mask=on\|off` | auto | Toggles the FSR 2.2 belt-surface reactive mask `next_pass` and `belt_smear` re-enable. |
| `--no-belt-smear` | smear on | Disables one-frame fast-belt smear (compare cleanly without TAA/motion blur). |
| `--native-belt-items=off` | native | Forces ItemCards per-frame MultiMesh hand-over back to GDScript instead of `BeltItemsNative`. |
| `--native-inserters=off` | native | Forces GDScript inserter arm transforms instead of `InserterArmsNative`. |
| `--native-inserter-loop=off` | native | The live inserter arms' per-arm loop (bind checks, pincers, moving state, batches) in GDScript instead of `InserterPoseNative.frame_draw`. |
| `--native-inserter-pose=off` | native | Live inserter arms' samples, events and pose kept and worked out in GDScript instead of `InserterPoseNative`. |
| `--native-inserter-swing=off` | native | The GDScript pose's swing plans from `inserter_swing.gd` instead of `InserterSwingNative`. |
| `--native-inserter-ingest=off` | native | Inserter arms' `ih` hands and `ie` events taken in GDScript instead of `InserterIngestNative`. |
| `--native-inserter-ingest2=off` | native 2 | `InserterIngestNative` checks each hand's arm in the arms' map, and `_end_frame` and the stale sweep walk every arm. |
| `--arm-bind-layout=off` | layout stamp | Inserter arms bind again (base, colour, placement) whenever any model finishes (`ModelLibrary.generation`), and `InserterIngestNative` hands every arm back to the GDScript then. |
| `--arm-model-watch=off` | watched names | Inserter arms' modes are decided again and every chunk's resting arms rebuilt whenever any model finishes (`ModelLibrary.generation`). |
| `--rest-arms-index=off` | indexed + native | Resting inserter arms walk every entity of their chunk and are posed in GDScript; `_belt_at` walks the chunk; every chunk's resting-arm shadow is checked every frame. |
| `--rest-arms-job=off` | one native call | A chunk's resting-arm index is walked in GDScript and its native rows put in batches by a GDScript loop over its inserters, one native call a model. |
| `--native-movers=off` | native | Forces GDScript motion-vector transforms for robots and walking creatures instead of `MoversNative`. |
| `--native-decor=off` | native | Forces GDScript per-chunk decoratives build instead of `DecorNative`. |
| `--weather-rain-zoom=old` | grows | Immersive Weather's rain keeps its 48-tile box round the focus when zoomed out (a dot on screen) instead of growing with the camera's distance. |
| `--enemies-native=off` | native | Immersive Enemies' ragdoll limbs and separation, gore and acid goo step in GDScript instead of `BiterRagdollNative`, `BiterGoreNative`, `AcidGooNative` (add-on setting *Fast native simulation*). |
| `--enemies-burst=old` | spread | Immersive Enemies draws every death of a frame at once (a grenade into a horde: 25-35 ms for 80 deaths), sprays every hit at once, and api.creatures throws its cut legs/parts away whenever any model finishes loading, as before 0.1.2 (add-on setting *Spread death effects over frames*). |
| `--static-mv=old` | `f3d_time` | Standing buildings read Godot `TIME` again, putting static geometry into TAA/FSR2 motion vectors. |
| `--merged-materials` / `--no-merged-materials` | off (auto-on in Recommended) | Draws each model as one surface/material (fewer draw calls, slightly higher GPU cost; takes effect on restart). |
| `--tree-impostor=off` | on | Restores alpha-tested tree leaf shadow cards and 3-tier tree far LODs (`model_lods.gd`). |
| `--fx-opt=off` | on | Restores linear array erasures and uncached/unculled trail updates (`sprite_fx.gd`, `weapon_fx.gd`). |
| `--signal-omni-lights=on` | off | Restores pooled `OmniLight3D`s on rail/chain signals (`signal_lights.gd`). |
| `--budget-floor-cap=off` | on | Restores uncapped stacking of non-`messages` `FrameBudget` floors (`frame_budget.gd`). |
| `--mv-skip-clean=off` | on | Restores unconditional per-frame `item_cards.gd` motion-vector MultiMesh uploads. |
| `--mv-skip-idle=off` | on | Restores per-frame idle `write_xform` and MV buffer uploads in `robot_swarm.gd` and `creatures.gd`. |
| `--msaa-with-smaa=on` | off | Restores stacking SMAA post-processing on top of active MSAA (`settings.gd`). |
| `--hover-highlight-cache=off` | on | Restores rebuilding hover/build highlights every frame even when unchanged (`player_input.gd`). |
| `--belt-mid-lod=off` | on | Disables the 3D mid-detail belt LOD tier (`belt_lods.gd`, `chunk_view.gd`), restoring Full/Flat only. |
| `--native-bc-compress=off\|on\|force` | `on` | Controls C++ `TextureCompressNative` BC1/BC3 compression in exported builds (`force` uses it in editor too). |
| `--belt-mv-change-flag=off` | on | Hashes every emitted belt motion-vector buffer again (`belt_mv.gd`, `item_cards.gd put_mv`) instead of the native evaluator's change flag. |
| `--belt-mv-partial=off` | on | Restores unconditional `BeltMv` MultiMesh buffer syncs even on settled/off-screen frames (`belt_mv.gd`). |
| `--belt-mv-threads=off` | on | Evaluates the belt motion-vector kinds one after another on the main thread (`BeltMvNative.step`) instead of in parallel on the worker pool. |
| `--belt-mv-tight-cap=off` | on | Sizes belt motion-vector buffers to the records' capacity instead of the items (`BeltMvNative`). |
| `--belt-mv-page-dirty=off` | on | A record page update re-evaluates whole belt motion-vector kinds instead of the touched pages' slots (`BeltMvNative`). |
| `--belt-mv-dirty-range=on` | off | In page-dirty mode (`BeltMvNative`), scans only touched page slot ranges (plus pile copies pointing to touched pages and moving slots) instead of scanning `0..nw-1` slots (live in debug menu's Simulation tab, Belt verification). |
| `--belt-mv-native-put=off` | on | Hands every changed belt motion-vector buffer to GDScript's `put_mv` instead of putting steady kinds from `BeltMvNative.step`. |
| `--cloud-ray-opt=off` | on | Disables 2x empty-space stepping and far/opaque detail skip in volumetric clouds (`cinematic_grade.gdshader`). |
| `--ssao=on\|off` | preset / High | Overrides Ambient Occlusion for a single run. |
| `--model-look=palette` | standard | Draws built-in models in their unweathered palette colours for visual comparison. |
| `--item-models=off` | `on` | Draws every belt/ground/hand item as its 2D icon instead of 3D item meshes. |
| `--item-bench` | off | Prints frame times and belt-item timings every 5 s (used with mock `--belt-field`). |
| `--server-first=off` | `on` | Disables lowering client process priority below local localhost Factorio (`127.0.0.1`). |
| `--ups-overlay` | off | Shows the UPS governor diagnostics overlay in-game. |
| `--ups-probe=<out.json[@walk\|@governed=s]>` | off | Steps client distance/LOD knobs during a run to measure per-knob UPS gain. |
| `--update-check=off\|test` | button, no automatic check (Settings > Interface) | `off`: no "Check for updates" button and no request. `test`: the button and popup work with a made-up newer version, no request. |
| `--combat-shadows=off` | budgeted shadows (6) | Disables budgeted dual-paraboloid shadows on combat and turret `OmniLight3D`s (restores unshadowed combat lights). |
| `--fast-edit-coalesce=off` | 35 ms coalescing | Disables burst coalescing on repeated live edits to the same chunk in `world.gd`. |
| `--pipe-drag=line` | follows cursor | Holds dragged pipes (`pipe`, `heat-pipe`) to a straight line instead of following the cursor path round corners. |
| `--cursor-icon-world=old` | icon shown | Hides the held building's icon by the cursor over the world when a build ghost is visible. |
| `--tree-shadow-shape=old` | rounded polygons | Restores 2-triangle quad leaf-card shadows in `ModelLods.Job.crown_arrays`. |
| `--pipeline-joints=old` | hidden | Restores white/tinted joint chevron arrows on pipes and tanks in `PipelineMarks`. |
| `--auto-sort-open=old` | sorts while open | Waits until the character/machine window closes before auto-sorting main inventory. |
| `--belt-take-sync=old` | synced take/read | Restores pre-fix inserter-take vs belt-read/rescue synchronization in `BeltSim` / `BeltSimNative`. |
| `--inv-move-sfx=off` | UI item sounds | Disables inventory/slot/equipment move and pickup UI sounds, and (v032-snd-w4) the items' own drop sounds (a put-down stack plays its move sound as before), armour insert/remove, the armour grid's and blueprint/book/planner windows' open/close, crafting finished, item spawned/deleted, Z's drop_item and the copy/cut tools' pick sound; F pickup goes back to the UI bus. |
| `--inv-slot-flash=off` | orange flash | Disables the 1 s orange highlight on newly added inventory stacks. |
| `--inv-hover-highlight=off` | hover lights stacks | I2: hovering a machine's fixed slot or a recipe no longer lights that item's stacks in the inventory. |
| `--item-picker-tabs=off` | tabbed picker | Restores the flat ungrouped item picker grid instead of Factorio item-group tabs. |
| `--turret-ammo-guard=off` | guarded firing | Disables client guard against waking folded turrets on uncorroborated ammo drops (artillery, which never names a target, is never held back; the bridge's `turret_ammo_check` counts its shells, and vehicles' untargeted shots, only while one of its force's projectiles flies near it). |
| `--alt-pipe-range=old` | full loaded range | Restores the 2-chunk radius cap on Alt-mode pipeline marks. |
| `--alt-robot-items=off` | robot cargo shown | Hides Alt-mode carried-item icons on flying worker robots (`AltOverlay`). |
| `--robot-dock-anim=off` | hover + shrink dock | Disables the personal-roboport robot return hover and shrink-into-back docking animation in `Movers`. |
| `--robot-charge-sparks=off` | charging sparks | Disables electric arc and spark effects on charging worker robots (`RobotSwarm`, `Movers`). |
| `--inserter-lod-scale=old` | scaled untextured | Stops applying `High`/`Ultra` LOD distance scaling to untextured models. |
| `--inserter-far-keep=off` | kept on High/Ultra | Allows `FarChunks` to merge inserter bases into static voxel meshes on `High`/`Ultra`. |
| `--inserter-shadows=old` | kept on High/Ultra | Drops inserter shadows outside `NEAR_SHADOW_RINGS` on `High`/`Ultra`. |
| `--inserter-rest-arms=box\|off` | 3D resting arms | `box` restores 3-`BoxMesh` stick resting arms; `off` hides resting inserter arms. |
| `--rest-arm-shadows=tier` | live | Resting inserter arms in far shadow-tier chunks cast no shadow on Low/Medium again (before 0.3.1); by default they cast as a live arm does. |
| `--rest-arm-basic=stick` | live | An inserter with no arm model rests as the thin 3-box stick without a shadow again (before 0.3.1); by default it rests as its live placeholder arm. |
| `--inserter-hand-stack=off` | stacked held items | Draws a single item per inserter hand instead of stacking up to 4 held items vertically. |
| `--mover-pick-3d=off` | 3D mover pick | Restores 3rd-person floor-entity priority over 3D vehicle/train bounding-box picking. |
| `--anim-sweep=old` | spread cleanup | Forgets the animator's states of entities gone in one frame every 5 s again (`anim.gd`, a 4-6 ms frame on a big base); by default the pass walks about 0.2 ms a frame until done. |
| `--timed-shaders-ahead=off` | timed shader variants made ahead | Makes the TIME variants of the model shaders (`looks.gd` `timed_shader`) where the first idle creature or worm asks for them, on the main thread, as before (a 30-140 ms frame mid-flight); by default they are made on a worker after the join. |
| `--tree-shape=off` | trees' first build in C++ | Resolves every new tree of a chunk's first build in GDScript (`_walk_rec`), as before; by default `ChunkBuildNative.collect_rows` makes their rows and transforms from tree templates (same transforms). |
| `--far-snap-fast=off` | far hand-over lookups found once a call | Looks each handed-over lane's belt up in nine chunks, also for unknown summaries, as before (9-18 ms single frames on a fly); by default the neighbours are found once per chunk a call (same result). |
| `--stream-joint=off` | messages and chunk builds share 3.5 ms a frame | The bridge's budgeted message loop and the chunk builds take the pool's grants alone, as before; by default whichever runs second gets what the first left of 3.5 ms (with floors), and belts and the character's `me` are never held. |
| `--gh-blocks-slice=on` | a new field's changed blocks walked from the next frame (off by default) | Queues the changed blocks and redoes their nodes' boxes 1.5 ms a frame from the next frame (same boxes in the end); off (default) walks them and redoes 3 ms of boxes in the frame the field arrives, as before. |
| `--anim-write-hoist=off` |
 per-part answers kept | Asks again for every instance of an animated group, each write, whether its part always moves, is a splitter roller or starts out of step (`anim.gd`), as before; by default once a group. |
| `--collector-cache=off` | kept arm poses | Works out every part of every asteroid collector arm from scratch each frame again (`collectors.gd`); by default a still arm's parts are kept and extra arms' instances are written only when they change. |
| `--signal-skip-same=off` | kept refresh | Walks every rail/chain signal at every 0.5 s glow refresh again (`signal_lights.gd`); by default a refresh whose inputs (reported states, signals added or gone, focus, darkness, camera, detail distance, hills, caps) are all as last time keeps its glows, with one in five done in full anyway. |
| `--mover-skip-still=off` | settled movers skipped | Works out every node mover (trains, cars) every frame again; by default one that stands still skips its position, rails, wheels, shadow and lift until a new position, rails changed under it (then awake for 121 frames, as world.gd may answer from its old rail grid that long), the headlights' beam or a model change. |
| `--native-rail-height=off` | native | Rolling stock finds the rails' height with world.gd's `rail_height` twice per mover in GDScript again; by default the bogie points of every moving train go to `MoversNative.rail_heights` in one call a frame, over its copy of each chunk's rail index (`--elevated-trains=old` always uses GDScript). It makes its own `MoversNative`, so `--native-movers=off` leaves it on: use this switch. |
| `--native-mover-sweep=off` | native | Simulated robots' grid sweep calls `MoverRecords.position` per robot again and robot batches rebuild their record list every frame; by default `MoversNative.positions` takes the sweep's 128 in one call, each batch keeps its record list, and the motion-vector idle check is one `MoversNative.any_active` call. |
| `--rail-signal-blocks=off` | outlines + blocks | Disables rail signal/train-stop placement tile outlines and signal-block overlays. |
| `--rail-avoid=off` | Ctrl avoids obstacles | B5 / L1: Ctrl does nothing to the rail planner's path again and a Ctrl+click with rails held is the fast transfer. By default, Factorio's build-with-obstacle-avoidance (Ctrl + left mouse, core.cfg: "the same as ghost build mode, but trees, rocks, and cliffs are avoided"): with Ctrl held the anchored planner's path goes round what the client knows stands on the ground (entities other than rails, ore and ghosts, cliffs, water and empty space; `rail_obstacles.gd`, a chunk it doesn't hold counts as free; elevated rails pass over) and every piece is a ghost (`rails` with `ghost`); a Ctrl+click on an anchored planner, or by a rail end with no machine under the mouse, is the planner's (otherwise the fast transfer). With no way round in the search's budget (a weighted A*, 2,500 steps) the plain path shows, red where it is blocked, and isn't built. |
| `--stock-replace=off` | on stock | B7 / R6 (2.1.7): held rolling stock goes onto the nearest rail again and the upgrade planner's box shows world entities only. By default a locomotive or wagon held over one of its type is built where that one stands (the bridge fast-replaces it: another quality, or another prototype of its fast-replace group, `/f3d-perf stock_replace`), drawn there, and the upgrade planner's box brackets the locomotives and wagons its mappings name. |
| `--train-vis=off` | boxes | P1: no train visualization behind a held train stop (`train_vis.gd`: a box where each stock of a train stopping there stands, along the rails, white and the last yellow, as many as Interface → "Train visualization length", `interface/train_vis_length`, 5 by default, read from Factorio's config.ini). Interface → "Show rail block visualization" (`interface/rail_block_vis`, on by default as Factorio's, read from config.ini) turns the block colours of a held signal or stop off (G2). |
| `--stock-keys=off` | on | R1, R2: R over a locomotive or wagon does nothing again, and J / K couple and uncouple only the rolling stock ridden (T1); by default R turns the hovered stock round (`rotate` with its unit: Factorio turns one standing alone, not coupled or in a moving automatic train) and J / K act on the hovered one when not riding rolling stock, K being kill statistics only when neither ridden nor hovered. |
| `--remote-drive=off` | on | R4: restores the disabled `"Drive remotely"` button in the locomotive window and disables remote driving from remote view; by default clicking `"Drive remotely"` (or pressing Enter on a locomotive in remote view) follows the train in remote view and drives it with WASD, J/K couple/uncouple, and Enter/Esc leave remote driving. |
| `--vehicle-driving-mode=steering\|heading` | `steering` (setting) | R5: overrides Settings → Controls → "Vehicle driving mode" for one run (`--vehicle-driving-mode=steering` forces Steering-only behaviour; `heading` turns and accelerates cars and tanks toward the pressed screen direction; locomotives and spidertrons stay on steering). |
| `--live-inserter-radius=view\|64` | detail | `view`: live inserter hands within the camera's view, up to 64 tiles (about 48 at the default zoom); `64`: within a fixed 64-tile square round the focus (0.3.1 before the view radius, Bug #5). The default `detail` is `f3d-detail-radius` alone (0.3.0). |
| `--rblk-anchors=off` | anchors | Rail block queries (`rblk`) without anchors: each query's ids as replied, so one block asked about in two queries can show as two colours. |
| `--near-tree-real-shadows=off` | real near shadows | Uses `ModelLods` stand-in hull shadows on near `SHADOWS_NEAR` tree chunks too. |
| `--pipe-cap-edge=old` | flush edge caps | Restores inset `cap_from` extraction without translating pipe caps flush to `z = -0.505`. |
| `--recipe-made-in=off` | machine icons | Restores crafting-category text (`Made in: ...`) instead of machine icon rows in recipe tooltips. |
| `--recipe-notifications=off` | marks | H2: no recipe notifications. By default the recipes a finished research unlocks (`rdone`, the technology's `unlock-recipe` effects from `techs`) carry Factorio's notification mark (core/graphics/icons/mip/notification.png) on their slot in the crafting panel and on their group's tab until the mouse goes over the recipe, as in Factorio; Settings → Interface → "Enable recipe notifications" (Factorio's, on, read from its config.ini) turns them off too. The client's own for the session: the bridge's character has no player whose `get_recipe_notifications()` could be read |
| `--zoom-to-cursor=off\|on` | remote | M8: the mouse wheel zooms about the mouse only in the remote view (default `remote`: round the character it stays on the character, owner's call), everywhere (`on`, QOL batch 2 as merged), or about the middle of the view everywhere (`off`); see "Mouse wheel" under Client controls |
| `--music-keys=off` | on | H4: Factorio's music controls (Settings → Controls → Miscellaneous, unbound by default) do nothing |
| `--splitter-ui=old` | new | The splitter window as before: a checkbox and a two-way Left/Right switch for each priority. By default, as Factorio 2.1: a label and a three-way switch whose middle is "none" (click a side to pick it, click it again for the middle). |
| `--alt-splitter=old` | new | Alt-mode as before for splitters: no priority arrows, the filter icon in the middle. By default the indication arrow on the input priority's half (back) and the output priority's half (front), pointing along the belt, and the filter icon on the output priority's half (`extra.spr`). |
| `--chat-names=off` | on | H5: Tab in the chat completes only commands' names, not players' |
| `--wet-metal=old` | damped wet metal | Restores the previous rain wetness on metallic models (no metallic dampening, lower wet roughness/pool/drip floors). |
| `--wet-rock=old` | current wet rock | Restores the older cliff and rock wetness appearance instead of matching rough stone. |
| `--organic-surface=old` | current organic surface | Disables procedural micro-bump, roughness breakup, and damp-organic rain wetness on creatures (chitin/flesh). |
| `--weather-timeline=<file>` | off | Replays scripted weather cue events from a JSON timeline file (for add-on testing). |

### Menu, Backdrop, Automation & Channels

| Switch | Default | Purpose |
|---|---|---|
| `--no-menu` | menu enabled | Skips the menu on startup and connects directly on `--factorio-port` (auto-enabled by in-game flags like `--open`, `--ui...`, `--camera`). |
| `--boot-screen=off` | boot screen on | Skips the staged startup boot/shader warmup screen and enters directly. |
| `--boot-skip=off` | Skip button on | Hides the boot screen's **Skip** button (shown beside Cancel while shaders/renderer warm; the first press warns about stutters with Wait (ETA) / Skip, the second starts the game and leaves the rest to compile while you play; the next start warms again). |
| `--boot-auto-skip=<ms>` | off | Testing: presses the boot screen's Skip by itself that many ms into the shader warm-up and prints how long the Skip took (`[boot] auto-skip: the Skip took … ms`), for timed window runs. |
| `--skip-menu=dark\|live` | `dark` | After the boot screen's **Skip**: `dark` opens the menu on a plain dark background (the boot screen's colour) while the rest of the shaders warm in the background (a quiet line at the bottom: "Preparing shaders in the background: 42% (about 1m 40s)"), then fades the live backdrop in; starting or joining a game first stops it (the next visit to the menu resumes it, the next start warms the rest). `live` = as before: the live backdrop at once (its shaders then compile on the main thread, a freeze of ~20 s on a cold cache). |
| `--shader-compile=safe\|fast\|old` | `safe` | Controls boot shader compilation pacing (`safe` caps cold concurrency to 1–2, serializes heavy shaders, keeps VSync + 30/15 FPS cap, and runs cold compile at below-normal process priority; `fast` / `old` restores uncapped aggressive compilation). |
| `--warm-ahead=on\|off` | `on` | A first start (a cold compile, or `--warm-shaders=all`) asks for every shader at once: all their versions compile side by side on the worker pool, each one's test objects are kept hidden as it arrives so the graphics driver builds their pipelines in the background, then they are shown a few a frame and freed (the boot screen counts shaders arrived, then "Building pipelines…"). The whole pool is busy, at lowered process priority under the default `--shader-compile=safe` (`fast` keeps normal priority). `off` = the paced warm-up as before (1-2 shaders ahead under `--shader-compile=safe`); `--shader-compile=old` also keeps the old pacing. |
| `--worker-threads=all\|<n>` | headroom cap | Caps `threading/worker_pool/max_threads` in `user://engine.cfg` (leaving cores free for the OS/DWM and other apps); `all` / `-1` restores Godot's uncapped `-1`. |
| `--shader-refresh=clean\|build\|off\|force` | smart | Shader cache refresh. Default: a new shader stamp (a shader changed, an add-on's shaders on or updated) keeps Godot's caches and runs the warm-up in that start (unchanged shaders read from the cache, only changed ones compile); a fresh profile just records the stamp; the caches are deleted and the game started again only when the Godot engine changed (version, commit, engine exe size/time: official vs our template) or the caches passed 600 MB. `clean` = before 0.3.2: every new stamp (and a fresh profile) deletes the caches and starts again; `build` = the legacy stamp (game version + exe/pck size/time) with that same old way; `off` skips; `force` deletes and starts again this start. |
| `--shader-variants=all` | Zenith's | Writes Godot's stock shader versions (VR versions on, `disabled_scene_variants=0`) into `user://engine.cfg` for the next start; without it the next start writes Zenith's back. |
| `--dev-tools` | off | A public download with the testing tools a dev build has (the performance test, the debug menu; the update check stays off, as in a dev build). |
| `--shader-refresh-parent=wait` | exit | After a new build's shader refresh restart, the first process stays hidden and waits for the restarted one (ending with its exit code) instead of ending at once; for launchers that follow the first process id. The waiting window could stay visible, frozen on Godot's start screen. |
| `--dlc-detect=off` | on | Wube's DLC mods (Space Age, Quality, Elevated Rails, recycler) count as on unless turned off, even when the Factorio install has no such folder (before issue #28: a copy without Space Age couldn't make a new map). |
| `--create-console=off` | on | A failed map creation doesn't run Factorio once more to read the error it prints only to its console; the message shows the log's last lines only. |
| `--menu-backdrop-space=off` | on | A menu backdrop taken on a space platform shows the plain sky colour behind it, not space with the planet below. |
| `--menu-backdrop=default` | saved setting | Uses the built-in Space Age menu backdrop for this launch instead of the saved user snapshot. |
| `--menu-backdrop-camera=drift` | 3 deg sway | Restores the older drifting camera path over the main-menu backdrop. |
| `--menu-backdrop-save=overwrite` | keep list | Overwrites the current custom menu backdrop instead of appending timestamped entries in `user://backdrops/`. |
| `--backdrop-wait=off` | wait for 5x5 chunks | Allows Esc menu backdrop recording immediately instead of waiting for nearby chunks or 20 s. |
| `--menu-launch=<save>` | — | Auto-loads the named save through the menu launcher (equivalent to clicking Load). |
| `--menu-new=<name>[:<preset>[:<seed>]]` | — | Creates and starts a new map via the menu flow. |
| `--menu-host=<save>[:<port>]` | — | Hosts a saved game from the menu flow. |
| `--menu-connect=<host:port>` | — | Connects via the menu flow to a running bridge or relay. |
| `--connect-freeze=<s>` | — | Test: holds the main thread `<s>` seconds as a connect starts, to check the join wait (it counts only time the client ran, each frame's gap capped at 250 ms, so a stuck client no longer runs out the 30 s and stops the launched server). |
| `--menu-preview` | off | Requests Factorio's map preview when paired with `--menu=new`. |
| `--menu-save-after=<s>` / `--menu-save-as=<name>` | — | Automatically saves (or Saves As) after `<s>` seconds in-game (test/screenshot automation). |
| `--menu-exit-after=<s>` / `--menu-quit-after-exit` | — | Exits to the menu after `<s>` seconds, optionally quitting the client afterward. |
| `--factorio-config=<file>` | auto `config.ini` | Reads Factorio defaults from an explicit `config.ini` even when `--settings-file` is set. |
| `--factorio-player=<name>` | `player-data.json` username | Overrides the Factorio username (`pn`) sent in `hello` for player character handoff (`""` for none). |
| `--load-mods=save` | merge Mods list | Loads saves strictly with the save's own mods, ignoring the menu Mods window toggles. |
| `--saves-dir=<dir>` / `--server-data=<dir>` | default dirs | Isolates saves and server write-data into test directories. |
| `--port-base=<port>` | `34500` | Base port for menu-launched headless servers (UDP, game, RCON, client). |
| `--public-build` | channel dependent | Simulates a public release build from source (hides `Settings.dev_tools()` UI such as Debug menu & Perf test). |
| `--perf-test` | off | Launches straight into the main menu Performance test (dev builds / source only). |

### Factorio Server, Relay & Mock Server

- **Factorio flags:** `--enable-lua-udp <port>` (opens Factorio Lua UDP socket, default `34200`), `--create <save>` / `--start-server <save>` (headless create/host), `--generate-map-preview` (menu map preview), `--mp-connect <addr>` (used by `Ctrl+F9` to join Zenith's headless server from Factorio).
- **Client relay / connection flags:** `--factorio-host=<ip>` (`127.0.0.1` default; non-local addresses route through TCP relay), `--client-port=<port>` (live/client UDP port), `--relay` (forces TCP relay framing even against `127.0.0.1`).
- **`server/relay.py` flags:** `--port` (TCP port, default `34200`), `--host` (bind address, e.g. `::` for IPv6), `--bridge-port` (local Factorio UDP port, `34200`), `--allow <cidr|lan|any>` (default LAN/local ranges only; never `--allow any` on public interfaces), `--rcon-port <port>` (`34198` to forward RCON over TCP), `--max-clients` (`8`), `--timeout` (`30` s idle close), `--keep` (`30` s UDP port reservation for reconnects), `--max-buffer` (`8 MB` per-client send queue cap before drop), `--no-mux` (no extra UDP socket for the bridge's one datagram a tick for all Zeniths; see `relay_mux`), `--log <FILE>`, and `-v`; `tools/relay_check.py --reconnect` tests reconnect handoff.
- **`tools/mock_server.py` flags:** `--day-length <ticks>` (e.g. `1200` for a 20 s day), `--start <x,y>`, `--belt-field <WxH>`, `--belts-off <N> --belt-tiers`, `--item-showcase`, `--turrets`, `--planet <vulcanus|fulgora|gleba|aquilo>`, `--platform`, `--auto-launch`; paired with client flags `--plat-board=<id>@<s>`, `--ride=<id>@<s>`, `--land=<s>`.

### Packaging (`tools/release/package.py`)

- `--channel public|dev`: `public` (default) strips dev tools and `<!-- dev -->` doc sections; `dev` injects Godot feature tag `zenith_dev` and builds `Zenith-<version>-dev-<platform>.zip`.
- `--models <folder> --zenith-zip <out.zip>` (legacy alias `--default-zip`): Packages modeller `.glb`/`.gltf` assets into `models/Zenith.zip` (also bundles it when passed alongside normal `package.py` exports).

