# Belt playback near the camera, and splitters that move further out

Status: A1 is passed. A2 is built and measured on `feat/belt-playback-bridge`, off by default and not merged. B1's look
trial is built on `feat/far-splitters-trial`, also off. Nothing else is built except the recording test
(`--belt-v2-playback=<file>`).
Route: `full`. Every step stays behind a switch, off by default, until the owner turns it on.

## What the player gets

| Ring | Distance | Belts show | Bridge time |
| --- | --- | --- | --- |
| Close | The view round the camera, growing when there is spare time | The game's own item positions, read 10 times a second (playback) | 1.3 ms a tick at the smallest size |
| Middle | From there to the Belt item distance (64-320 tiles by preset, 128 on High) | Belt v2, as today | As today |
| Far | Past the middle ring | Pictures of the items, as today, but splitters keep turning and passing items | Almost none |

## Why

Ten seconds of the bus, drawn in a window from the same recording:

| | Belt v2 | Playback |
| --- | --- | --- |
| Moving items drawn standing still | 40% | 0.3% |
| Moving items within 0.1 tile of the right place | 85.5% | 99.2% |
| Items missing from the clip's view | 0.49% | 0.003% |
| Standing items drawn moving | 8.7% | 16.6% |

Cost in a real headless game with every lane read every 6 ticks, Lua's memory cleanup included. Today's bridge takes
4.9 ms a tick, 2.0 of it for belts:

| Area | Lanes | Added a tick | Data |
| --- | --- | --- | --- |
| 34x20 tiles (the clip's view) | 896 | 1.3 ms | 57-66 KB/s |
| 66x52 tiles | 2,636 | 3.3 ms | 124-133 KB/s |
| 131x116 tiles | 8,538 | at least 7.5 ms (cleanup not included) | about 400 KB/s |

## Part A: playback close to the camera

**A1. Prove it offline under real conditions.** The clip had perfect readings. Replay the recordings with readings
spread over the 6 ticks, some late, some lost, and lanes joined by Belt v2's own map of lines.
- Read whole connected lines in the same tick, so an item crossing between two lanes is never seen twice or not at all.
- Pass on both bus recordings: at most 1% of moving items drawn standing, at least 98% within 0.1 tile, at most 0.01%
  missing.
- **Stop here if it fails.** No bridge code is written before this passes.

*Result: passed, with the owner accepting 0.25 tile for the third mark, which as first written was missed.* Offline model, four recordings, 10 seconds of each, every item
followed by its own id. Two recordings (`bus-stand-v2`, `bus-up`) were not used to choose anything.

| Readings spread over 6 ticks | Moving, drawn standing | Moving, within 0.1 tile | Nothing drawn within 0.15 tile | Nothing drawn within 0.25 tile |
| --- | --- | --- | --- | --- |
| Mark | at most 1% | at least 98% | at most 0.01% | (no mark set) |
| All arrive | 0.00% | 99.2-99.6% | 0.012-0.043% | 0-0.003% |
| 10% come 1-6 ticks late | 0-0.02% | 99.2-99.6% | 0.012-0.043% | 0-0.003% |
| 1% lost | 0.00% | 99.1-99.5% | 0.012-0.044% | 0-0.003% |
| 5% lost | 0-0.05% | 98.5-99.0% | 0.015-0.049% | 0-0.003% |
| Half a second lost every 10 seconds | 2.6-4.6% | 97.7-98.4% | 0.07-0.15% | 0-0.015% |
| All arrive, read every 4 ticks | 0.00% | 99.9% | 0.006-0.018% | 0-0.003% |

- The third mark counts items drawn more than 0.15 tile off as missing. Those looked at were still drawn, 0.15-0.2 tile
  off. The mark is now "nothing drawn within 0.25 tile, at most 0.01%".
- Reading each belt on a tick set by its own number, with no joined lines worked out, is simpler but worse: 98.5-99.1%
  within 0.1 tile, and neighbours drift against each other. A joined line keeps one tick.
- Belt v2's own map of lines explained all 204,336 lane changes checked in two recordings, so joins need no learning.
- Drawing 8 ticks behind the game scored the same as today's delay, so there is room for late readings.
- A gap of half a second needs the return to Belt v2 (A3).
- Each reading has to make sense on its own. If it only says what changed since the last one, one lost reading spoils
  the next.
- Not covered: the edge to Belt v2, walking, building, and the real drawing code.

**A2. The bridge reads and sends.** A new `scripts/belt_playback.lua`, switched by `/f3d-bs playback`, for clients that
ask for it in `hello`. It sends only the lanes that changed. It shares each tick's lane reads with Belt v2
(`belt_sim_read.lua` already keeps them for the tick), so no lane is read twice.
- The new message goes in all five protocol places in one change.
- Another team's belts that the player's own team can't see are neither read nor sent. The test for "in sight" is the
  shared one (`scripts/map_teams.lua`, see `docs/decisions/VIEW-OTHER-FORCES.md` on its own branch). Until both are
  together, playback takes only belts of the player's own force or of no force, and leaves the rest to Belt v2.
- Pass: at most 1.5 ms a tick for the clip's view, and 60 UPS held.

*Result: passed.* Real headless Factorio, the standard save, up to 900 lanes, one simulated player, on the desktop while
its owner used it (no game open). Message `pb`; the client asks with `--belt-playback=live`, the bridge needs
`/f3d-bs playback on`.

| Version | Walking, added a tick (cleanup included) | Ticks over 16.7 ms, off -> on |
| --- | --- | --- |
| Before the review's fixes (`5edbce73d`) | 0.70 and 1.31 ms (an earlier run 1.05) | 0.9 -> 1.9%, 0.2 -> 1.1% |
| All fixes, the one kept (`643fe42bc`) | 1.01 and 0.83 ms (an earlier run 1.51) | 0.5 -> 1.2%, 0.2 -> 1.0% |
| Set moved along tile by tile (`96b4ffe87`, undone) | 1.00 and 1.34 ms | 0.5 -> 1.4%, 0.2 -> 1.6% |

- Each figure is 16 windows, playback off and on in turns, 59-60 UPS in every one. Single runs of one version differ by up
  to 0.7 ms, so the versions can't be told apart. Standing still added about 1.1 ms (measured on `5edbce73d`).
- Items: 77,172 checked against the game on `643fe42bc`, none wrong. With 1% of messages lost every stale belt was right
  again after 6 ticks, with 5% nearly all within 12.
- A camera jump or switching playback on costs at most 2.3 ms on one tick (measured on `cde5fa529`).
- **Slow ticks:** in the runs above, about one tick in a hundred more goes over 16.7 ms with playback on. The cause is the
  bridge's memory clean-up, not the reading: its emergency brake (`gc_pace.lua`) got stuck in every run, with playback off
  too, and stalls of about 11 ms then land in any part. With the fix (`fix/gc-pace-stuck`), two runs with playback on had
  0.23 and 0.08% of ticks over 16.7 ms, and playback added 1.23 and 0.67 ms a tick. Playback makes more garbage, so it
  still brings a few more of the stalls that can't be split.
- Not covered: Zenith receiving `pb` live, several real players, other teams' belts, the Linux and macOS libraries.
- When the shared "in sight" test is on `main`: `may_play` in `belt_playback.lua` is the only place that asks. Own force
  or neutral stays yes; any other belt becomes `teams.on() and not teams.hides(entity)`. Then run the item check again.

**A3. Zenith draws it live.** The test's C++ (`belt_playback.cpp`) takes readings from the connection instead of a file.
Belt v2 already draws about 12 ticks behind the game, so a 6-tick gap between readings fits without more delay. A line
whose reading is late goes back to Belt v2 until readings return.

**A4. The edge between playback and Belt v2.** This is the hardest part.
- A line is wholly one or the other, never split down the middle.
- When a line changes over, any difference in place slides out over a few ticks instead of jumping.
- Readings at the edge also go to Belt v2's engine, so belts just past the edge start from the truth.
- Pass: no item vanishes, doubles or jumps more than 0.25 tile at the edge.

**A5. First live look. The owner decides here.** A live side-by-side clip on the bus, standing still. If it doesn't
clearly beat Belt v2 while holding 60 UPS, stop.

**A6. Use spare bridge time.** The close ring starts at the clip's view and grows while the game holds 60 UPS.
- UPS never goes over 60, so nothing shows how much room is left. The ring therefore grows a small step at a time
  (about 0.4 ms), waits, and shrinks at once if UPS drops.
- The first spare time goes to reading the clip's view every 4 ticks instead of 6. Items within 0.05 tile rise from
  77-85% to 97-98%. That should cost about 2.0 ms a tick instead of 1.3 (worked out, not measured). Then the ring grows.
- It stops at about 3.3 ms a tick (66x52 tiles) unless the owner sets another limit.
- When the game slows down, the ring's extra size is the first thing to go. Belt v2 is still underneath, so belts are
  still cut last.
- Lanes in view come first, and the setting also offers fixed sizes and Off.

**A7. Everything else a player does.** Walking, building and mining on belts, inserters, undergrounds, stacks, and the
graphics-card drawing path (the test only used the processor path).
- Pass: the walk bench's slowest 1% of frames stay within 16.67 ms, and items taken or placed show no later than today.

**A8. Other machines and players.** The laptop, the Second PC, and two players. Players share one bridge allowance, and a
lane two players see is read once.

**A9. On or off by default.** The owner decides, from A5 to A8.

## Part B: splitters further out

**Today:** three separate things stop a distant splitter.
1. The bridge reports whether a splitter is working only within the entity radius (96-256 tiles by preset, 128 on High).
   Past that its gears stand still.
2. Past the Belt item distance, items are still pictures.
3. When a tile is under 20 pixels on screen, the splitter becomes a flat stand-in made of a coarse grid.

**The cheat:** assemblers already work this way. The game says "working", and Zenith runs the animation on its own clock.
Distant splitters would do the same.

**B1. Look trial, Zenith only.** Past the live range, a splitter with items on both an input and an output counts as
running. Its gears turn, and its items slide through at belt speed, using the kinds already in the far pictures. This
costs no bridge time. The owner compares a clip at 100, 150 and 200 tiles.

**B2. Don't show a stopped splitter as running.** From the far pictures alone, a backed-up splitter looks like a flowing
one. The bridge checks distant splitters in turn with the check it already has, 16 every half second, and sends one
yes or no each. Until the first answer, B1's guess stands. 500 distant splitters take about 16 seconds a round, and
faster when there is spare time.

**B3. Keep the better model for longer.** Splitters are few next to belts, so they can keep their full model further out
than belts do. Check first whether the middle-distance model keeps its gears. Measure the graphics cost on the GTX 1070.

**B4. A "Splitter animation distance" setting,** with Off for today's behaviour. Matching Factorio is a project rule, so
the guide says that distant splitters are an approximation.

## Order

A1 and B1 touch different files and can run at the same time. After that: A2, A3, A4, then the owner's look at A5. B2 to
B4 follow the owner's look at B1.

## Tried and dropped

- **Reading only the belts near splitters** to save time. Belt v2 freezes 49% of moving items within a tile of a splitter
  and about 40% elsewhere, so most of the error would stay.
- **Moving items only at true belt speed between two readings** to stop standing items from creeping. Creeping fell from
  14.3% to between 2.4% and 4.5%, but 20-36% of moving items were then drawn standing. A1 uses a mix instead: 70% even
  glide and 30% true speed, and only the even glide over splitters. Nothing extra is sent.
- **Exact start and stop times of each line's front from the bridge** (`ef`). In the best case this puts 94% of moving
  items within 0.05 tile and cuts creeping to about 3%. It needs a read of every line's front on every tick. Reading
  every 4 ticks does better on place (97-98%) with nothing new to build, but creeping stays at 6-11%.
- **Moving the set of lanes along with the camera tile by tile** instead of choosing it anew every 15 ticks. It did less
  counting work, but the measured cost was the same, and covering the view after a jump took up to a second longer.
- **A quick check of a lane's count and end items** instead of a full read. A full lane that moves on by one place looks
  the same before and after.

## Risks

- **Two systems to keep.** Belt v2 stays for the middle ring, so playback adds upkeep.
- **The direction changes.** The rule so far is that Zenith runs the belt logic itself. This makes an exception close to
  the camera.
- **Not known yet:** the cost on slower PCs and with several players, and how much of Belt v2's own 2.0 ms
  goes away where playback has taken over.
- **The figures above** come from one bus, on a PC that was running other tests. The recording ran at 59.7 UPS with 4%
  slow frames. The ten seconds used have no long hitch.
