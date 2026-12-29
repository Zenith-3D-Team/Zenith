# Belt determinism: can a splitter's and a side-load's choices be learnt once and predicted?

The owner's idea: Factorio's splitter and side-load choices depend on state inside the game, but the game is
deterministic, so after seeing a splitter or a junction once at an exact tick Zenith could keep that state and
predict what it does next, checking only now and then. This is the measurement of whether that holds, on real
Factorio 2.1.24 (Space Age on), headless, with the published Lua API only. Nothing was decompiled.

**Short answer.** Yes for almost all of it, with two holes.

- **A plain splitter is fully predictable from two bits a lane side** (which output is next, which input crossed
  last). From one observation the model below predicted every crossing, output and tick, and every item's
  place on every tick, on 11 single-splitter layouts (all four belt tiers, dense, sparse, one input, stacks, mixed
  kinds, a filter, an input priority): 0 item-ticks wrong.
- **A side-load needs no stored state at all**: one rule on the items' places decides it.
- **Hole 1, the update order.** Now and then an item that is put onto another line moves two steps in that tick
  instead of one (the line it was put on was stepped after the line that put it there). That depends on the
  game's own order of stepping lines, which follows their sleeping and waking and which I did not reduce to a
  rule. It shifts one item by one step (1/32 tile on a yellow belt) and never by itself changes an output. It is
  rare on a single splitter (never seen) and on a side-load onto a busy belt, and common enough to matter in a
  network of splitters (about 1 crossing in 150 a tick early) and where two side lanes fight for one gap on fast
  belts.
- **Hole 2, output priority.** When the priority output has no room, whether an item takes the other output at
  once or waits is not explained: the best simple rule gets about 9 decisions in 10.
- **What loses the two bits:** only building, removing or upgrading the splitter. Not saving and loading, not
  other building, not rotating it back, not setting and clearing priorities, not lines sleeping.

So the design the owner describes works: learn once, predict, re-observe on a short list of events, verify with a
back-off. What has to stay verified is listed under "Recommended design".

Everything here is from `tools/belt_live/` (measurement only, on branch `test/belt-determinism`): `det.py` (the
scratch server and recorder), `mod/belt-det` (the logging mod), `model.py` (the model), `predict.py` (one
recording predicted from one observation), `suite.py` + `suite.json` (the layouts), `events.py` (what keeps and
loses a splitter's turns), `saveload.py`, `scenes/`.

## How it was measured

- A scratch headless server of its own (own config, mods folder and save, ports 36607/36608 on 127.0.0.1; never
  the owner's saves), a surface of lab tiles, each layout built by Lua.
- Every tick, every lane of every belt piece: each item's unique id (`get_detailed_contents`), place along the
  lane in 1/256 tile, stack size and kind.
- Feeds are script inserts at a line's back with seeded random gaps and bursts (so arrivals have every phase);
  outputs end in loaders and chests (a void chest, or a one-slot chest a script empties at random so the belt
  backs up to the splitter and frees again).
- **Given to the model, never predicted:** items appearing at a line's back, and whether a chest took a
  loader's front item. **Predicted:** everything else: every item's place every tick, every crossing (which
  output, which tick), every join.
- "From one observation" means: the game's state on one tick, plus each splitter side's two turns, which cannot
  be read and are taken from the first lone crossing the game shows on that side.

## 1. What a line is, and how it moves (proven)

**A line is a whole run.** `LuaTransportLine.total_segment_length` shows what the game merges into one line: belts
of any tier, curves, undergrounds, a loader, and a splitter's input piece at its front or output piece at its
back. A line ends only at a splitter (between its inputs and outputs) or where it side-loads onto another belt.
(`line_equals` between two belts of one run answered false on 2.1.24: it does not show this.)

**A line moves by a walk from its front, not as a block.** Each tick, with `step` the belt's speed (8, 16, 24, 32):

1. The front item moves `step`, or as far as its line's end lets it. `rem` = the part of the step it could not
   move.
2. Going back along the line, for each next item with `gap` to the one in front (before the move):
   - `gap > 64`: it closes up: `rem` shrinks by `min(gap - 64, rem)`.
   - `gap < 64` (an item put in closer by a side-load, a priority input or a hand): the gap opens: `rem` grows by
     `min(64 - gap, what is left of one step of opening for the whole line this tick)`.
   - the item moves `step - rem`.

So an item squeezed in front of another makes that one stand (or even move back, by up to a step a tick, when the
line in front is blocked) until they are 64 apart; only one step of opening is shared out along a line each tick,
front first; and the items behind catch up from the wider gaps further back. This one rule replaced three special
cases I started with and fits every tick recorded.

## 2. Splitters

A splitter has two belts (halves: lines 1-2 in and 5-6 out on the left looking the way items go; 3-4 and 7-8 on
the right) and two lane sides (lines 1, 3, 5, 7 and 2, 4, 6, 8). Items never change side and the sides are
independent.

**The rule (proven on the layouts below).**

- **State, per lane side: two bits.** `next output` (the half whose output the next item is meant for) and
  `last input` (the half an item last crossed from).
- **Crossing.** An input line's front item at `f < step` from its end leaves it this tick. It lands in the output
  at `77 - (step - f)` of the output's 128 (the input ends 51 into the outputs), or 64 behind that output's
  hindmost item (where that item is after its own move this tick) if that is further back. Never on the output's
  back edge or past it: then that output has no room.
- **Which output.** The `next output` first, the other if that has no room, else it waits at its line's end.
  Whichever it goes into, `next output` becomes the other half.
- **Which input first.** The outputs' lines are stepped first, then the two inputs of a side, the one that is not
  `last input` first.
- **Filter.** Matching items go to the output priority's side only, the rest to the other only; a full output
  makes them wait. Exact.
- **Input priority.** That input goes first every tick, and its item goes into its output even with no room: at
  the output's very back (127), where the walk of section 1 holds it until it is 64 behind. Exact.
- **Output priority.** The priority output whenever it has room. With no room: sometimes the other output at
  once, sometimes it waits. **Not settled** (see below).
- **All four tiers, stacks of 4, three kinds mixed:** the same rule; nothing depends on kind or stack size.

**Accuracy, predicted from one observation** (`python tools/belt_live/suite.py`; 12,000 to 44,000 ticks each):

| Layout | Crossings | Output and tick right | Output right | Item-ticks wrong |
|---|---|---|---|---|
| One yellow splitter, sparse feeds, each output backing up at random | 2,793 | 100% | 100% | 0 |
| The same, dense feeds | 2,594 | 100% | 100% | 0 |
| The same, very sparse input, outputs free | 2,452 | 100% | 100% | 0 |
| One input belt fed | 2,508 | 100% | 100% | 0 |
| Fast splitter and belts | 2,319 | 100% | 100% | 0 |
| Express | 3,026 | 100% | 100% | 0 |
| Turbo | 3,070 | 100% | 100% | 0 |
| Stacks of 4 | 821 | 100% | 100% | 0 |
| Three kinds mixed on every lane | 3,020 | 100% | 100% | 0 |
| Filter, two kinds mixed | 3,021 | 100% | 100% | 0 |
| Input priority | 3,018 | 100% | 100% | 0 |
| Output priority (rule not settled) | 3,020 | 74.0% | 93.5% | 10.7% |
| Four belts through six splitters, backed up | 16,512 | 99.38% | 99.95% | 1.24% |
| The same, sparse, outputs free | 6,751 | 97.79% | 99.97% | 2.13% |
| The same, three kinds mixed, backed up | 8,279 | 99.92% | 100% | 0.04% |

(An earlier 20,000-tick recording of the first layout, with all four lanes fed in step: 2,796 crossings, all
right.) The six-splitter network is not a perfect 4-to-4 balancer but the same thing to the rules: splitters on
rows 0-1 and 2-3, then 1-2, twice over, two belts between stages.

**Every misprediction in the networks has one cause: the extra step** (section 4). In the game an item crossing
into an *empty* output line that leads on into another splitter landed one step further on than the rule says in
54 of 124 such crossings (backed up), 94 of 282 (sparse) and 11 of 18 (mixed). Into a line that held items it
happened 12 times in 31,518 crossings (all in the mixed network), and never into an empty line that ends in a
loader (121 of 121 as the rule, single-splitter layouts). The item is
then one tick early at the next splitter, which is the "tick wrong" column; in 9 of 16,512 and 2 of 6,751
crossings that shift went on to change who went first at a later splitter and so an output. Stepped one tick at a
time from the game's own state, the model has every crossing of all three networks right (31,943 of 31,943) and
172 of 9.8 million item-ticks wrong, all of them these extra steps.

**Output priority, what is and isn't known.** With no room in the priority output and room in the other, on 4,248
recorded decisions: an item standing at its line's end takes the other output when the item behind it has closed
up to 64 (or nothing follows), and waits otherwise: right for 3,491 of 3,677 such decisions. An item arriving at
the end in that same tick mostly waits (436 of 571), but which do is not explained by anything I tabulated (the
priority output's hindmost item's place or movement, the follower's distance, which input, the last crossing).
Two items in the same places went different ways within a few ticks, so it is hidden state, most likely the
update order again. The model uses the simple rule above and is wrong about 1 crossing in 4 on tick and 1 in 15
on output on a splitter whose priority output keeps filling.

## 3. Side-loads

**The rule (proven).** A side belt's two lanes are two lines; both feed the near lane of the belt they meet. With
`N` the point on the main line level with the side lane (one less for the lane further along the main belt):

- The main line is stepped first, then the side lines.
- The side line's front item at `f < step` from its end lands at `N - (step - f)`, pushed back to 64 behind every
  main item that is ahead of `N` or that it would land on or in front of.
- An item of the main lane *behind* where it lands is no obstacle, however close (5 behind was seen): the side
  item cuts in and the walk of section 1 holds the one behind until they are 64 apart.
- If that puts it further back than `N + 63`, it waits at its line's end.

No stored state. **Accuracy, predicted from one observation:**

| Layout | Joins | Item-ticks wrong, running freely | Stepped a tick at a time |
|---|---|---|---|
| Side belt (both lanes, bursts) onto a main belt with random gaps | 1,961 | 10 of 2.2 million | 2 of 2.2 million |
| A side belt on each side of the main belt | 1,833 | 1 of 1.56 million | 1 of 1.56 million |
| Side belt onto a main belt that backs up at random | 65 | 0 of 1.53 million | 0 |
| Fast belts | 1,804 | 16 of 830,000 | 16 of 830,000 |
| Turbo belts | 3,134 | 8.8% | 104 of 617,000 |
| The side belt comes round a curve (odd phases) | 1,999 | 23% (from one event at tick 609) | 4 of 2.59 million |
| Two side belts onto a belt with nothing behind it | 2,228 | 2.8% | 20 of 982,000 |

(Earlier recordings of the first and third layout, 30,000 and 8,000 ticks: 23 of 1.96 million and 0 of 572,000
item-ticks wrong; an earlier 12,000 ticks of the curve: 4 wrong.) The backing-up layout has few joins because the
side belt mostly waits; its 12,000 ticks of waiting and letting go are all right.

**What is left over.**

- **The two lanes of one side belt, when both want the same gap.** Which is stepped first decides who gets it.
  The order shows on 3 ticks of 30,000 on yellow belts and on 140 of 3,134 joins on turbo belts, and there it
  flips within tens of ticks with neither line running empty. Where my rough stand-in for "woke later" could
  tell, the line that woke later went first (30 of 30), but half the cases it could not tell. Treat it as not
  predictable: on a tick where both lanes stand at their ends and the two orders give different places, read the
  lane.
- **The extra step** (section 4): 9 to 11 of about 2,200 joins where the main belt is fed only by its side belts.
- **One rare wait not explained:** twice in about 70,000 ticks the second lane waited one tick though the rule
  had room, both times right after the first lane's item landed at its very limit.

The large free-running percentages (turbo belts, the curve, the two-sided layout) are a handful of such events
each: once one item is a step off, everything that packs behind it on that lane stays off until the lane is read
again. The curve shows it best: three events in 1,999 joins, the first at tick 609, and the lane is a few 1/256
out for the remaining 25,000 ticks. That is what the verification in "Recommended design" is for.

## 4. The update order: what was found, and what was not

- **Found, and enough for single splitters and busy side-loads:** a fixed order (a line after the lines its items
  go on into; a splitter side's inputs by the input turn) reproduces the game exactly, including outputs that
  fill, stand for seconds, and free again thousands of times. The stops and starts need no order state: the walk
  of section 1 gives them.
- **The exception is always the same event:** an item put onto another line moves a second step in that tick.
  Seen in three places: crossing into an empty line that leads to another splitter (about 4 in 10 of those);
  entering a splitter's input piece in the first few hundred ticks after the layout was built (8 times, then
  never again once the lines had run empty and started again); joining a main belt that only its side belts
  feed. It is what a list of awake lines stepped in the order they woke would do when the receiving line is later
  in the list than the giver.
- **It is deterministic.** The same scene built twice ran identically, extra steps and all (4,500 ticks), and
  saving and loading changed nothing. So a rule exists. It needs the game's rules for when a line sleeps and
  wakes, which is the next experiment, not something this one settles.
- **Not found:** an API field that shows a line's or a splitter's place in that order, or whether it is asleep.
  `LuaTransportLine` has contents, lengths and neighbours only.

## 5. What keeps and what loses a splitter's turns (proven, `python tools/belt_live/events.py`)

One splitter recorded in 14 phases with something done between them; the turns the last crossings left compared
with what the first crossings after show.

| Between phases | Turns |
|---|---|
| Nothing (control) | kept |
| A belt built far away | kept |
| A belt built and removed behind an input belt | kept |
| An input belt extended at its back | kept |
| An output belt's tile replaced by a faster belt | kept |
| Output priority set and cleared | kept |
| Input priority set and cleared | kept |
| Filter set and cleared | kept |
| The splitter rotated four times (back as it was) | kept |
| All feeds stopped for 1,500 ticks (lines empty) | kept |
| Saved; and loaded from that save | kept (see below) |
| The splitter upgraded to a fast splitter | **lost** |
| The splitter removed and built again (three times) | **lost** |

- **A new splitter starts the same way each time seen.** After a rebuild or an upgrade the first lone item took
  the right-hand output (6 of 6 sides), and where two crossed at once first, the left input's item took it (2 of
  2). So "lost" means reset to: next output right, left input first. One east-facing splitter, eight sides: enough
  to use as a starting guess that the first verification confirms, not enough to skip verifying. A splitter
  already running when the client joins has to be observed.
- **Saving and loading** (`saveload.py`, the backed-up six-splitter network): the game saved in the middle and run
  on, the same scene built again and never saved, and the server restarted from the save, compared tick by tick
  for 3,000 ticks: identical all three ways, unique ids too. Saving changes nothing and a load carries the turns
  and the update order.
- **Sleeping and waking never lost a turn.** The turns are the splitter's own; what sleep changes is the update
  order of section 4.

## 6. The cheapest observation and verification

Measured on this laptop with the game's own profiler, 20,000 calls each. Its CPU runs at about 40% of its speed
(see `docs/bench/laptop-fps-since-0.3.0.md`), so read these as ratios; the desktop's `get_detailed_contents` of
a four-item lane was 3.6 to 4.7 µs against 5.7 here.

| Read | µs a call |
|---|---|
| `#line` (items on a lane) | 0.13 |
| `total_segment_length` | 0.21 |
| `can_insert_at_back()` / `can_insert_at(pos)` | 0.31 / 0.34 |
| `get_item_count()` | 0.33 |
| `entity.get_transport_line(i)` | 0.66 |
| `line[1]` | 0.67 |
| `get_contents()` (4 items) | 1.1 |
| `get_detailed_contents()`: 1 item / 2 / 4 | 1.7 / 4.0 / 5.7 |
| A splitter's four outputs fetched and read with ids | 16.5 |

- **To pin a splitter side's two bits:** one lone crossing seen with ids: the side's two inputs' fronts on one
  tick and its two outputs on the next (4 `get_detailed_contents` of short lanes, about 10 µs, the lines kept in
  a table). Which output the newest item is on gives `next output`; which input it left gives `last input`. A
  tick on which both inputs cross shows neither by itself. The bridge's crossing hints already carry this.
- **To verify later, without ids:** `#line` on the side's two output pieces the tick after a predicted crossing
  (0.26 µs for both): the predicted output's count went up, the other's did not. Twenty times cheaper than
  reading ids, and exact for the turn, because the two outputs are told apart.
- **To verify a place** (an extra step, a contested join): `can_insert_at(pos)` at the predicted place (0.34 µs)
  says whether an item is there; one `get_detailed_contents` of that lane only on a miss.

## 7. Against the client's rules (`client/scripts/world/belt_sim.gd`)

- **Same as the game:** the two turns per side (`out_turn`, `in_turn`, set as above), the 51 into the outputs, 64
  behind the output's hindmost item, filter and priorities' sides.
- **Different, and the largest gap: a line moves as one block.** The client keeps a short gap while the line
  flows, with `drop_hold` (a hand's put) and `side_cut` (a side-load) as special cases that hold the item behind.
  The game always opens a short gap, by the walk of section 1, wherever it came from. `tools/belt_sim/sim.py`,
  which moves lines the client's way, ran my plain side-load recordings 30% of item-ticks off; the walk has them
  right.
- **`side_cut` is the right effect for the wrong reason.** It is documented as the side line being stepped before
  the main line. In every one of about 64,000 ticks I checked the main line stepped first; the cutting in is the
  joining rule (an item behind the landing place is no obstacle) plus the walk. `side_cut_margin` and the "61
  behind the point" test should give way to "ahead of N, or in the way".
- **The side-load limit:** the client (and BELT-RULES.md) has 60 past the point; the game allows `N + 63`, with `N`
  one less for the far lane.
- **`split_wake`, its R4 rule and the held inputs** model an awake splitter going before belts that start moving.
  With the walk in place I needed none of that on any single splitter, however often its outputs stopped and
  started. What is really left of the order is the extra step, which goes the other way (the game a tick
  *earlier*, not later). Worth re-testing `split_wake` on top of the walk before keeping it.
- **Output priority:** neither the client's fallback rule nor mine is the game's.

## 8. Recommended design

1. **Move lines by the walk of section 1.** It removes the errors the other rules were added to hide, and is the
   only change here that is a plain correction.
2. **Per splitter lane side keep `next output` and `last input`.** Learn them from one lone crossing (a crossing
   hint, or the four short reads above). Predict every later crossing by section 2.
3. **Reset (next output right, left input first) and verify at once when** the splitter is built, upgraded or
   fast-replaced; learn from a crossing when the client joins a running game. **Keep through**
   everything else in the table of section 5, save and load included. Changing a priority or a filter changes the
   rule in force, not the turns.
4. **Verify with a back-off:** `#line` on the side's two outputs after the 1st, 2nd, 4th, 8th ... predicted
   crossing; on a miss read the side with ids and start again.
5. **Verify the place, once, where the model itself knows the order matters:** an item put onto an empty line
   that leads into another splitter (it may be a step ahead); a splitter or belts built in the last few hundred
   ticks; both lanes of a side belt standing at their ends where the two orders give different places; a join
   onto an empty main line. One `can_insert_at` each.
6. **Do not predict a splitter with an output priority whose priority output is full.** Keep reading it as now.
7. **A side-load needs nothing stored:** the rule, plus the checks of 5.

## 9. Proven, inferred, not done

- **Proven by experiment** (the game recorded, a model compared item by item): the line walk; the splitter rule
  with its two bits, filter and input priority, on all four tiers; the side-load rule; what keeps and loses the
  turns; save and load; that the same build runs the same.
- **Inferred, not proven:** that the extra step is the order awake lines are stepped in (it fits; I have no rule
  that predicts it); that the two side lanes' order follows which woke later.
- **Not explained:** output priority's wait-or-go; the one-tick wait seen twice at a side-load.
- **Not measured:** lane splitters; a side-load onto an underground's entrance (the layout is in `side.lua`, the
  model's wiring is not); belts of two speeds in one line; loops; inserters and machines putting on and taking off
  (the client's existing work covers those); stacks other than 4; Factorio versions other than 2.1.24.
- **A single splitter's "0 wrong" is over the layouts recorded**, each at least 12,000 ticks. It is strong
  evidence, not a proof for every layout: the network shows how a second splitter downstream brings the order in.

## 10. Machine chains (belt-predict P5, `belt/p5-mach`)

Measured on a scratch headless Factorio 2.1 server with Space Age and quality (`python tools/belt_live/mach.py run
--cost`, `scenes/mach.lua`; ports 37630-37631): 19 rows, every tick each machine's crafting progress, products finished,
status and input/output counts, each inserter's hand (count, position, status), every lane with its item ids; 3,600
ticks recorded (run twice, the same numbers). The recording runs fast-forward (its ticks are the game's own); at speed 1
with the scene's per-tick writes the game held 60.0 UPS on average, 59.3 lowest over 2 s. Published API only.

1. **Output inserter (machine -> belt).** Crafting progress goes up by its speed / energy a tick (0.025 for copper cable
   in an assembling machine 2) and wraps past 1 carrying the rest (83 of 86 wraps exactly; the 3 others in a
   brownout); `products_finished` goes up by one a craft on the read of the wrap, the products in the output then.
   Where the rate is a whole fraction, float noise in the game's own sums decides the tick (copper cable reads
   1.0000000000000099 and wraps at 40 ticks; a furnace's 1/96 stands at 0.99999999999999645 a tick and wraps at 96).
   A hand waiting at the output picks on the read after the finish (furnace 36/36, gears 77/77, a furnace chain 35/35)
   and puts one leg later; the hand empties and the item is on the belt on the same read (every drop, 0 ticks). So a
   machine-paced put is the finish + 1 + the leg (fast inserter 13, basic 36), to the tick. A hand back while the
   output has items picks at once: a put every two legs (24 fast, 70 basic; 137 of 148, the rest in the brownout).
   A bulk inserter without capacity research does the same as a fast one (hand 1). A stack inserter (belt stack bonus
   3) waits for its stack (`waiting_for_more_items`): two picks of 2 cables, each the read after a finish, and a stack
   of 4 on the belt every 80 ticks. **Where:** always the belt's far lane at one place: an east belt south of the hand
   line 2 at 120/256, a west belt line 1 at 120 (both the far lane), a belt running away from the hand line 2 at 69,
   a curve line 2 at 45. **Item in the way:** a far lane kept packed by a loader: the hand never put in 3,600 ticks,
   holding its item above the belt (`waiting_for_space_in_destination`), never the other lane; a backed-up lane: it
   waits and puts on the read room comes, at the same place (53 of 54; once 8/256 on).
2. **Input inserter (belt -> machine).** A furnace fed from a packed lane: the hand waits at the belt
   (`waiting_for_space_in_destination`) and takes on the read after the machine's finish (40 of 44; it holds one craft
   ahead: input count 1 before every take), drops into the machine 10 ticks on and is back 12 after. From a sparse
   lane: the read after or the one after that (30 of 36), else when an item comes into reach. A basic inserter too
   slow for its assembler (input 0 at every take): a take every 64 ticks, 33 after its drop (it picks before it is
   back). A bulk inserter feeding gears (2 plates a craft): takes 21-22 ticks apart, no fixed link to the finishes.
   **Which item:** the hindmost item on the hand's lane of that belt, as the lane stood the tick before (see "Which
   item an inserter takes" below: 2,101 of 2,101; the first reading here, "the 4th from the front on a packed lane,
   the first in reach on a sparse one", held only where the hindmost happened to be those). The items behind a taken
   one kept their step (no jump seen; 6 of 55 reads in one row one step back, not looked into).
3. **Legs.** From the prototype's `get_inserter_rotation_speed` / `get_inserter_extension_speed` (inserters.lua's sums,
   now `leg_ticks`): fast 0.04 / 0.1 -> 12 ticks a half turn, basic 0.014 / 0.035 -> 35; measured pick -> drop and drop
   -> back 12 (137 of 148) and 35 (46-48 of 50), 14 and 41 in the brownout. Constant enough to schedule.
4. **Costs** (the game's profiler, 20,000 calls, desktop): `crafting_progress` 0.18 us, `products_finished` 0.12,
   `status` 0.16, `is_crafting()` 0.26, `crafting_speed` 0.19; a hand's `held_stack` (+ `valid_for_read`, `count`)
   0.35, `held_stack_position` 0.27, `pickup_target` 0.31, `drop_target` 0.36, `status` 0.21; a drop lane's
   `get_detailed_contents` 1.14. A put check (progress + finished + the drop lane) 2.2 us with the hand's count, 0.35
   without the lane; a take check (hand + progress + input count) 0.94 us, plus the pickup lane's ids twice.
5. **What breaks a chain's timing.** Low power: progress at about 0.45 of its rate, different every tick (0.0110-0.0116
   for 0.025), legs 12 -> 14 (35 -> 41). Output full: the machine stops, the hand goes on from its output. Missing
   ingredients: `item_ingredient_shortage` (20 ticks after a recipe change; a basic inserter too slow keeps its
   assembler short 1,343 ticks of 3,600). A speed module: the rate changes at once (0.025 -> 0.035, finishes 40 ->
   28/29 ticks apart). A recipe change: the new recipe's rate from its first craft. Quality: a rare machine crafts
   1.6x (0.04, 25 ticks); two quality modules (-5% speed) make gears 44.44 ticks apart (44 and 45 by turns). Each shows
   as a miss at the predicted tick; the rate is read again at every check, never taken from prototypes.

**The bridge (`/f3d-bs sched_mach`, belt_sim_sched.lua; SWITCHES.md).** Live at station M of the belt truth track
(`python tools/belt_sched_live.py --station M --order off,mach`, headless, real Factorio, a stand-in client, 60 s after
30 s; counters only, nothing drawn): UPS 60.0 average both phases, lowest over 5 s 59.2 (off) and 59.6 (on), both valid.
72 chains (18 assemblers and 18 furnaces, an input and an output inserter each):

| | off (all polled) | `sched` + `sched_mach` |
|---|---|---|
| hits to the tick | - | 3,225 of 3,501 (92.1%), 94.4% with 81 held puts |
| misses by cause | - | early 71, lost 74, late 44, slow 6 |
| jitter | - | mean 0.01, worst 2 ticks |
| hand polls an update (6 ticks) | 50.8 | 9.2 (42 skipped) |
| chain checks an update | - | 32.3 (24.3 of them seek reads: blocked chains tried again) |
| bridge ms a tick (`bridge` total) | 1.78 | 1.71 (bs.sched 0.18, bs.watch 0.88 -> 0.68) |
| lane reads a second | 2,888 | 2,441 |
| `bs` KB/s | 143.5 | 119.6 (all messages 162 -> 135) |

The "on" phase has the drills' schedule (station D's 54 drills are in the square) on too; an earlier run with the drills'
alone (valid, 60.0 / 59.6) gave 1.66 ms, 2,355 reads/s and 117 KB/s, so the chains' own saving in bridge time, reads
and bytes is within noise here; what they retire is the hands' polls (28.6 -> 9.2 an update). The 36 chains left to
polling at the end are the copper-cable assemblers': 18 output inserters put onto one fast lane that carries less than
they make, so most stand above a packed lane and their machines stop with their output full (72 back-offs as blocked,
33 after 4 misses running, 1 starved). Furnaces' chains ran to the tick (18 takes at 96 ticks, 15 puts at 96).

## 11. Loaders (belt-predict P4, `belt/p4-loader`)

Measured on a scratch headless Factorio 2.1 server with Space Age and quality (`python tools/belt_live/loaders.py run
--cost`, `scenes/loaders.lua`; ports 37650-37651; run twice, the same numbers): 21 rows, every tick each chest's item
count and every lane with its item ids (the loaders' own lanes too); 2,400 ticks recorded fast-forward; at speed 1 with
the scene's per-tick writes the game held 60.0 UPS on average, 59.5 lowest over 2 s. Every loader prototype the game has
was built: `loader`, `fast-loader`, `express-loader`, `turbo-loader` and `loader-1x1` (all `hidden`; there is no other
1x1 loader in 2.1's data). Published API only.

1. **Filling (output).** A loader puts on **both lanes on the same tick** (900 of 900, every row), one item a lane,
   stack 1. Its lane is 0.5 tiles (128/256) for both kinds; the items move at the line's speed v and the loader keeps
   them packed 64/256 apart: it puts the tick the newest item on the lane is at 56 or less, at that one + 64 (so at
   most 120). The same as a progress A going up by v a tick and wrapping at 64, the item at 120 - A: yellow every 8
   ticks at 120, red every 4 at 112, blue 3, 3, 2 at 112, 104, 120 (900 puts in 2,400 ticks a lane, 3/8 a tick). A
   turbo loader onto turbo belts ending in a blue loader went at blue's pace (3, 3, 2) and its items moved 24 a tick on
   the loader and on the turbo belts: the line moved at its slowest piece's speed (noted, not looked into further; a
   turbo line ending in a turbo loader drained at 32). **Item in the way:** a backed-up lane gets no put; one whose
   front is taken now and then (a fast inserter at the far end) gets one put each time the gap reaches the loader, at
   the first spot (104, every 22 ticks there), never on the other lane. **Chest empty:** puts stop; 40 items put back
   on tick T: the first puts on T + 1, then at the lane's pace (20 a lane). **Mixed items:** with iron and copper in
   the chest the loader put copper only (both lanes); a filter (`set_filter`, `loader_filter_mode` whitelist) is kept
   and its change applies from the next put (iron 327 then copper 573 a lane, the change on its tick). **Stacking:** no
   stack above 1, also after `belt_stack_size_bonus = 3`; `loader_belt_stack_size_override` and the prototype's
   `max_belt_stack_size` aren't there to read. **Quality:** rare iron plates put the same way. The chest's count goes
   down by 2 on the put's tick (900 of 900).
2. **Draining (input).** A loader takes an item the tick after it is seen at 40/256 or less from its lane's end (last
   seen at 24, 32 or 40 with blue, 16 red, 8 yellow, 32 turbo): every item that reaches it, at the lane's rate when the
   lane comes packed (blue 3, 3, 2; red 4; yellow 8; turbo 2 ticks) or as they come (a sparse feed every 7 / 11 ticks:
   every 7 / 11). Both lanes alike. **Chest full** (a bar of 2 slots, 200 plates): the last take, then the items stand
   on the loader's lane at 0 and 64 (both lanes) and close up behind; emptied on tick T: the first take on T + 1, 200
   more after. A **filter** that doesn't pass the item stops the lane the same way (0 takes in 2,400 ticks). The
   chest's count goes up on the take's tick.
3. **Line.** A loader's lanes are pieces of their belt's line: `total_segment_length` reads 11 on the source loader,
   every belt and the sink loader of a row of 10 belts (0.5 + 10 + 0.5), 6.5 for a loader and 6 belts with nothing at
   the end, 10.5 for 10 belts and a sink. The line ends at the draining loader's chest end (or the last belt). Items
   keep their unique ids from the loader's lane onto the belt (1,800 of 1,800 ids seen on both).
4. **Costs** (the game's profiler, 20,000 calls, desktop in use): the chest's `get_item_count()` 0.26 us (with a name
   0.27), `get_inventory(chest)` 0.57 then a kept inventory's `get_item_count()` 0.18, `is_empty()` 0.11; an infinity
   chest's count 0.12; `loader_type` 0.10, `loader_container` 0.20, `get_filter(1)` 0.18, `valid` 0.15; a kept lane's
   `#line` 0.13, `get_item_count()` 0.16, `get_detailed_contents` 2.2 (2 items), both lanes 4.1, the next belt's lane
   (4 items) 3.6, `get_transport_line` 0.41; the four lanes a fill check reads 10.8. The cheapest read, the chest's
   count against the puts predicted, is **no valid check**: an infinity chest's never changes (0 of 148 windows), and a
   second taker (a fast inserter on the same chest: 20 of 30 windows of 16 ticks off) or anything filling the chest
   (inserters, trains, the script's top-ups here) makes its drop differ from the puts. The check counts the puts
   themselves: the item ids above the last check's on the loader's lane and the next belt's (both lanes), every
   N = (56 + the next belt's lane length) / v - 1 ticks, so every put since the last check is still there (an item is
   on those two pieces at least that long from its put at 57-120): 12 ticks blue, 18 red, 38 yellow; 10.8 us every 12
   ticks, about 0.9 us a tick a blue loader, and no read in between.
5. **What breaks the timing.** An empty chest (no put), a backed-up belt (no put, then one each time room comes), a
   full chest or a filter that stops the item (a drain: items stand), a different item (filter change, what the chest
   holds). A second taker on the chest (an inserter here) doesn't change the loader's pace while the chest has items;
   it only empties it sooner. Quality and the force's stack bonus change nothing.

**The bridge (`/f3d-bs sched_loader`, belt_sim_sched.lua; SWITCHES.md).** Live at station U of the belt truth track (`python tools/belt_sched_live.py --station U --order off,on,loader`,
headless, real Factorio, a stand-in client, 60 s after 30 s; counters only, nothing drawn; the square, 64 tiles round
the station, holds 25 of the track's loaders the schedule can take and station D's drills): UPS 60.0 average every
phase, lowest over 5 s 59.8, all valid. "on" is the drills' schedule alone, "loader" the drills' and the loaders'.

| | off (watched) | `sched` (drills) | `sched` + `sched_loader` |
|---|---|---|---|
| loader checks hit | - | - | 11,227 of 11,255 (99.8%) |
| misses by cause | - | - | late 24, full 4 (none early, item, empty, blocked, filter or lost) |
| loader checks a tick | - | - | 2.1 (each 2-4 lanes read; 207 seek reads in all) |
| belt watches skipped a tick for loaders | - | - | 7.0 (41.8 an update of 6 ticks) |
| bridge ms a tick (`bridge` total) | 1.41 | 1.25 | 1.33 (bs.watch 0.73 -> 0.57 -> 0.45, bs.sched 0.21) |
| lane reads a second | 3,102 | 2,606 | 2,568 (of them `loader` 495) |
| `bs` KB/s | 147.9 | 124.2 | 122.7 |

What the loaders retire is the watch (0.57 -> 0.45 ms); their checks and full reads at each check cost most of it back,
so their net is within noise here (1.25 -> 1.33 ms, 2,606 -> 2,568 reads/s, 124 -> 123 KB/s). An earlier run before
the next belt's speed was in the interval (a yellow loader onto turbo belts: its items left the next belt before the
check) had 99.4% (10,067 of 10,131; late 60, full 4; 1.83 -> 1.29 ms against off, the drills' schedule on too). Left to
the watch at the end: two red loaders side-loading onto the express bus row (their belts stop and go with the join:
misses late, then back-offs), the stop-go row's loader and its drain (the script stops that belt), as they should be.
Two runs, both valid; sources by row in `art-src/bench/belt-sched-live-U2` (git-ignored).

**What the client's predictor (P4 client half) will need.** A fill running: on both lanes, put when the newest item of
the loader's lane is at 56 or less, at it + 64 (the `ss` formula gives the ticks; the items 64 apart, stack 1, `ss`'s
item); nothing when the lane has no room (it waits for the `sv`/state). A drain running: every item that reaches the
lane's end taken (the tick after it is within 40/256 of it), nothing standing; state 1 (full or filtered) means items
stand at 0 and 64. On the one run with mixed speeds (item 1) the whole line moved at its slowest piece's speed; that needs
looking into before the client's kind 7 lane relies on it. The ids it makes are its own until the next `sl` of the loader's lanes (every check) names the game's.
**The client's half (`belt/p5-mach-client`, `--belt-verify-mach`, hello `spm`; `sched_noread` for the chains).** Live at
station M again (`python tools/belt_sched_live.py --station M --order machsend,machnoread`, headless, real Factorio, a
stand-in client saying `sp` and `spm` in the second phase; counters only, nothing drawn): UPS 60.0 average, 59.8 lowest
both phases (valid). Furnace rows (18 takes at 96 ticks, 16 of 18 output chains running): takes 630 hits of 630, all
630 unread; puts 525 hits, 14 misses, 525 unread and 48 read. Copper-cable row: its 18 output chains put on a lane that
can't carry their output, 12 of 18 on polling (840 hits from the 6 running, all unread); its 18 input chains mostly
polled (58 hits, 98 misses, 62 read). All clients: `bs` 119.6 -> 86.2 KB/s, lane reads 2,394 -> 1,519 a second, the
inserter-event reads (`ins_takes` + `ins_puts`) 4.0 -> 0.5 an update, `bridge` 1.25 -> 0.95 ms a tick; the second phase
has the drills' noread too (station D's drills are in the square: 1,986 drill puts unread), so those totals are both
halves'. The bridge's check of the client's take rule against the game's take: 1,362 the same, 687 another item (about a
third of takes would be swapped by the client's ring, about 460 a minute here).

**Which item an inserter takes (fix round, `python tools/belt_live/takes.py run`, scenes/takes.lua).** On a scratch
headless Factorio 2.1 server, 15 rows of an inserter feeding a machine from a belt, 7,200 ticks after 900: station M's
two rows (fast belts flowing east across fast inserters: copper plate into assembling machines 2, iron ore into electric
furnaces), yellow and express belts, a basic and a bulk inserter, a standing packed lane (no sink), a sparse lane (an
item a lane every 30 ticks), the belt running west, a curve at the pickup, long-handed inserters across, towards (a belt
coming straight at the hand) and away; on every take the pickup belt's items on both lanes the 3 ticks up to it and the
hand's last 16 positions. Of 2,107 takes, 2,101 have their item on the belt the tick before (6, all in the sparse row,
not: an item fed and taken on one tick, not looked into):
- **Lane:** always the hand's near lane (the lane on the inserter's side: line 2 of an east belt with the hand south of
  it, line 1 of a west one; the long-handed hands' too), never the other: 2,101 of 2,101.
- **Which lane, on every piece (`python tools/belt_live/hand_lanes.py run`; headless 2.1, a fast inserter, 24 pieces in 4 directions,
  up to 20 takes or puts each, every direction alike):** the lane whose middle is nearest the inserter; a belt running straight
  towards or away from the hand ties: line 1. On a splitter only the output lines (5-8) count. 96 of 96 cases. With nothing the
  hand wants on that lane of the belt (empty, or another item with a filter or a machine that has no use for it): the other lane
  of the pair, every take. Both lanes mixed: either, by what is there. **Puts** go on the other lane of that pair, on a splitter's
  input lines (1-4), 96 of 96 onto an empty piece; on a turn at the lane's middle less a step.
- **Item:** the hindmost item of that lane on that belt (the highest line position, the one that came onto the belt
  last) as the lane stood the tick before the take: **2,101 of 2,101 (100%)**, every row: flowing, standing, sparse,
  packed, yellow / fast / express, basic / fast / bulk / long-handed, across / towards / away, a curve. Not by distance
  to the pickup point (0% in most rows) nor to the hand (0-100% by row). The first rule (4th from the front on a packed
  lane, else the front one) was right in 669 (32%): only where the hindmost was the 4th of 4 or the only one.
- **Moving or standing, belt speed:** no difference (the hand doesn't chase another item: it takes the lane's hindmost
  whatever moves).
- **Unsure on the client:** the client applies the rule on the take's tick, after its own step, so an item within a step
  of the lane's end may have come onto the lane on that tick: on a flowing line (every item moved) it did and the one
  ahead of it is the rule's, on a line standing asleep it didn't; only a line partly moving (its front standing, its back
  coming) can't be told, and then the client takes nothing till the check names the item. In the scene: 0 of 2,101.
- **Live, station M** (`tools/belt_sched_live.py --station M --order machsend,machnoread`, headless, slot 3, UPS 60.0 /
  59.8 both phases, valid; the bridge's check of the rule against the game's take, `sm_rule_*`): the rule 2,042 of 2,042
  takes, 0 other, 0 unsure; the first rule 689 other. A minute (the noread phase's 60 s): furnace row takes 632 (fast
  inserters) wrong 211 -> 0, cable row takes 45 (fast inserters, most chains on polling) wrong 25 -> 0; all station M's
  take hands are fast inserters (the basic ones only put).

## 12. Inserters by the hand (`belt/hand-puts`, `/f3d-bs hand_puts`)

The question: an inserter's hand says what it holds and when it gets there, so can the bridge tell the client the swing
and leave the belt unread? Measured on a scratch headless Factorio 2.1 server with Space Age and quality (`python
tools/belt_live/hand.py run --cost`, `scenes/hand.lua` and `scenes/hand_rec.lua`; ports 37640-37641): 30 rows of one
inserter each (33 with three more facings, for the run through the bridge), every hand read every tick (count, drawn position, status), the drop belt's lanes compared tick by tick
for new items; 4,800 ticks, a 400-tick partial brownout, the capacity bonuses changed mid-run; then a copy of the Ep16
save for 36,000 ticks (`hand.py real`, 1,893 inserters at belts), and the bridge's own records against the game
(`hand.py stream`). All headless; laptop numbers are ratios. Published API only.

**The table that decides the design: "assume it landed" on a real base** (the Ep16 copy, 36,013 ticks; a forecast is
the pickup read's tick + the leg left; a place is right within 0.25 tile of that hand's usual spot). Of the 1,893
inserters at belts, 57 put on a belt in that time and 92 took from one (the rest stood, 515 of them holding an item the
whole time: their belts were full). 5,073 takes, 1,991 puts:

| What a put did | Puts | Share |
|---|---|---|
| Landed on the forecast tick, at its place | 974 | 48.9% |
| Landed on the forecast tick, further along its lane | 42 | 2.1% |
| Landed late (the lane had no room): by 1-3 ticks 11, 4-10 179, 11-60 330, 61-600 209, more 121 | 850 | 42.7% |
| The hand emptied with no new item seen on its drop belt (bulk and fast hands from chests; not looked into) | 101 | 5.1% |
| Never landed in the recording | 24 | 1.2% |

Every late landing was on the hand's own lane (850 of 850; 692 at its usual spot, 157 one item gap behind it). So
assuming alone would be wrong for half the puts of a busy base, but every one of those is a hand **still holding at
its landing tick**, which the hand's own check shows at no extra read. The design follows from that: forecast each
swing, say so once, and send a follow-up only when the hand contradicts it.

1. **Put: the landing tick.** On a free lane the first item is on the belt exactly `pickup read + leg` ticks on, for
   every inserter, quality and belt shape tried (2,986 puts on the forecast tick; the rest were held up by traffic,
   the brownout or the capacity change, bar 12 off a belt that came a tick early): burner 38 ticks, basic 35,
   long-handed 24, fast, bulk and stack 12, rare fast 7, legendary fast 4, from a chest, a machine, the ground or a
   belt. The leg is `max(ceil(turn / rotation speed - 1), ceil(reach / extension speed - 1))`, at least 1
   (inserters.lua's sum). Off a belt or the ground the hand starts where the item was, so the leg is shorter by what
   the read shows (10-11 for a fast hand).
2. **Where the hand is mid-swing.** `held_stack_position` is the drawn place: its x is the hand's true x, its y is
   drawn up to 0.58 tile higher on the screen mid-swing (about 0.58 x the sine of the turn left), whichever way the
   inserter faces. A hand facing north swings round by the west, one facing east by the south. The plain sum on the
   drawn place is up to 6 ticks out for a basic inserter (2 fast, 3 long-handed). The swing's own model gives it
   back (belt_sim_hand.lua `left`): after k ticks the hand has the whole turn less k steps left and the arm has
   reached k steps from the pickup distance towards the drop distance; the k whose drawn place is nearest the one
   read is taken. Run on every recorded tick of every free-lane swing (38,872 reads, 24 rows): the ticks left
   **exact on 38,220**, one out on 652 (a pickup off a belt, where the hand starts at the item, not the pickup point:
   475; a basic hand facing west: 174). So a hand first seen some ticks into its swing is forecast as well as one
   seen at its pickup.
3. **Where it lands.** Always the lane on the far side of the belt from the hand, never the other (the earlier "other
   lane" cases were traffic items coming on the same tick). A free lane: one spot a hand and belt shape (line,
   1/256 from the line's end): a belt running across 120 (the drop point less one step), away from the hand 69, a
   curve 45, an underground entrance 0, exit 119, a splitter 43, a fast belt 112. A lane with traffic: the tick is
   kept when there is room at the spot, else the hand waits (100-700 ticks on a nearly packed lane) and the item goes
   in at the spot or one gap (64) behind. Too many shapes for a table, so the bridge learns each hand's spot from
   its first read.
4. **More than one item.** The second item lands the tick after the first, then one each time the gap has moved on
   (8 ticks a yellow belt, 4 a red one: a bulk hand of 8 at +1, +8, +16 ... +48).
5. **Low power.** In a partial brownout the swing slows: landings 11-39 ticks after the forecast, and the ticks left
   read from the position run 1-8 short. The hand is then still holding at its landing tick: the follow-up says so.
6. **Take.** Nothing shows a take before it happens: the hand does not stand at the belt first (it chases the item),
   its count is 1 at every take read, and no status or event marks the commitment (the published API has no event
   for a hand's pick or drop). On a packed lane the take comes a whole leg less a tick after the drop before it (fast
   11 ticks: 189 of 199; bulk 173 of 179; stack 118 of 125; basic 33: 44 of 65). Which item: not always the one
   nearest the pickup point (98 of 199 for a fast hand on a packed lane), and the hand's place at the take read is up
   to 0.4 tile from any item's, so no rule from the hand names it: only a read of the lane does, by the id that is
   gone. A take read on the check that sees it is early enough: the client draws 35-49 ticks behind.
7. **Costs** (game profiler, 20,000 calls, laptop): `held_stack.valid_for_read` 1.38 us, with name, count and quality
   3.37; `held_stack_position` 0.78; `status` 0.28; today's poll (held stack, position, status) 2.17; a lane's
   `get_detailed_contents` 4.66 (a belt has two, an underground four, a splitter eight); `#line` 0.245. A swing's record
   costs one read of the hand's item and position (about 4.2 us) once; the belt read it stands for is two lanes and
   their tails. No event removes the poll.
8. **A swing between two checks.** A hand checked every 6 ticks (12 when it has backed off) whose whole leg is
   shorter is never seen holding: no record, and no read either, with the switch on or off (the mod test's fake
   scene: the same puts unread both ways). The drift checks find those items.

**What was built** (bridge side; `/f3d-bs hand_puts`, off by default; a client says `hp` in its hello; docs/PROTOCOL.md
`hsw`). For an inserter of such a client outside the `ie` square, each check that sees its hand holding more sends one
record: a **swing** (item, count, quality, the landing tick, the drop belt, and the line and place this hand's items
landed at before once learned) and, off a belt, a **take** (item, count, the window it happened in, the pickup belt).
The reads of the pickup belt at the take and of the drop belt at the put (today's `event_belt`, or the belt's wake)
are left out. A follow-up goes only when the forecast fails: **blocked** (still holding at the landing tick),
**landed** (the put came outside its forecast; the belt is read then as before), **gone**. A read is still made for
each hand's first put (its spot is learned from it) and then every `hand_verify` ticks an inserter (600; stretched by
the governor's pressure, only while the update has room for accuracy reads), and none at all while the pressure is at
`hand_p` (6 of 16) or more; `sched_shed` does not change that (it only parks the schedule's sources). A verified put is
judged against the learned spot: right within 16/256, near within 64/256, else wrong (`/f3d-bs counts`: `hand_v_*`).
A plain client, the switch off, drills, and inserters the client is told put by put already: unchanged.

**Checked through the bridge** (`hand.py stream`: the scene on Factorio 2.1 with the bridge, `hand_puts` on and a
stand-in client saying `hp`; its `hsw` records against the recorder's own truth; 4,500 ticks): 3,279 swings told, 171
unseen (all the legendary hand's: a 4-tick leg between checks 6 ticks apart). On a free lane, 3,042 swings: the
landing tick **exact for 96.4%, one tick out for 3.6%** (the belt pickup row and the west-facing basic hand), none
further. Held up by traffic (108) or in the brownout (129) the first forecast is wrong, as expected: 89 blocked and 87
landed records and 428 forecasts made again followed. 1,135 of 1,138 takes were inside a take record's window. A
record is on the wire from 133 ticks before its landing (a basic hand at a packed lane) to 5 ticks after it (the
shortest legs: the records wait for the update's datagram, 6 ticks at most); 37.9 bytes a record as JSON.

**Live runs, off against on** (`python tools/bench/hand_load.py`, headless Factorio 2.1.24, the laptop with its CPU held
at 2.0 GHz: ratios, not absolutes; `bridge_load.py`'s players of the `average-nobuild` profile, binary frames, a
simulated square of 64 tiles, every hello saying `hp`; 60 s a step; A = `hand_puts` off, H = on). The belt module's
time is `belt_items`; the whole tick is not compared, because the other modules (world, map) moved more between two
runs than the belt module's whole share (track, 8 players: 21.1 ms A and 25.3 ms H in one pair, 22.6 and 20.5 in the
pair before).

| World | Players | UPS mean / lowest 5 s, A -> H | Belt module ms a tick | Lane reads /s a client (inserter reads, tails) | `bs` KB/s a client | `hsw` KB/s a client |
|---|---|---|---|---|---|---|
| Track, station M | 1 | 60.0 / 60.0 -> 60.0 / 59.9 | 2.06 -> 2.06 | 3,108 (108, 905) -> 2,722 (22, 662) | 121.2 -> 105.7 | 2.0 |
| | 4 | 59.6 / 58.6 -> 59.4 / 56.8 | 5.21 -> 4.41 | 1,684 (76, 681) -> 1,463 (11, 522) | 85.2 -> 72.5 | 1.9 |
| | 8 | 38.2 / 27.4 -> 36.8 / 27.9 | 5.04 -> 5.32 | 1,067 (62, 401) -> 740 (4, 275) | 54.3 -> 40.0 | 1.7 |
| Ep16 copy, round (32, 32) | 1 | 60.0 / 59.7 -> 60.0 / 59.8 | 0.22 -> 0.18 | 489 (33, 16) -> 436 (1.4, 2.7) | 2.27 -> 0.77 | 0.49 |
| | 4 | 51.4 / 45.1 -> 50.2 / 44.9 | 2.66 -> 2.43 | 479 (2.3, 6.9) -> 462 (0.9, 5.2) | 11.25 -> 10.27 | 0.46 |
| | 8 | 30.7 / 28.6 -> 29.8 / 27.6 | 5.92 -> 5.59 | 499 (3.6, 19.9) -> 499 (0.1, 2.5) | 21.89 -> 21.11 | 0.28 |

What that says. The inserter reads go (track 80-94% fewer, Ep16 96% fewer at one player) and with them a quarter of
the tails; a client's lane reads fall 12-31% on the track and its belt traffic 13-26% (Ep16, one player: 66% less
`bs`, 44% less with the `hsw` added). The bridge's time does not follow: the belt module is the same at one player
(the hand's own read of item and place costs about what the lane reads saved), 15% less at four on the track, and
within the noise at eight and on the base, where the governor has already shed the reads (pressure 11-16) and the
inserter reads are a small part of the work (33 of 489 lane reads a second). UPS is unchanged in every pair. So this
is a traffic and correctness-of-timing gain, not a tick-time gain, on these two worlds; a base where inserter reads
are a large share of the lane reads (the owner's bus: 666 of about 7,100 a second) should gain about that share of
its belt reads. A record is 37-41 bytes on the track and 72-82 on the base (JSON, bigger unit numbers); the belt read
it stands for was about 480 bytes on the track and 170 on the base (the `bs` saved by the reads left out).

Under pressure: at eight players (pressure 14-16) and at four on the base (11) no hand read was made (`hand_skip_pressure`
664-9,767 a step) and every swing was still told.

**The forecasts judged by the bridge itself** (`hand_v_*`: the newest item of the hand's kind on its drop belt, moved
back to the landing tick, against that hand's learned spot). Track, `hand_verify` 600: 90 right, 0 near, 0 wrong at
one player; 69 right, 41 unseen at four. Ep16 with every put read (`--verify 0`, one player, 180 s): 333 on-time
puts: 91 right (within 16/256), 57 near (within 64/256), **0 wrong**, 118 not found and 66 at hands whose spot could
not be learned: on a blue belt the item has left the drop tile by the check, 6 ticks later (24/256 a tick from the
spot at 120). So the check cannot verify hands on fast belts; there `hand_verify`'s read only gives the client the
lane again. `hand_verify` 600 is from the table at the top: a late landing is always said by the hand, so the read is
a guard against the rare cases (a belt changed under the hand, a swing between two checks), not the mechanism.

**`sched_mach` beside it.** Not made redundant. `sched_mach` takes a machine chain's inserter off the polls (it is
checked at its forecast puts and takes instead); `hand_puts` leaves the polls as they are and takes away the belt
reads behind them. A chain on the schedule still calls the same hook, so its swings are told by the hand too.

**Rules for the client** (its half is not built here; `tools/belt_live/fixtures/hand_stream.json` is a recorded stream
with what the game did):

1. A swing record `[1, unit, tick, item, count, quality, ticks, belt, line, place, since]`: at tick `tick + ticks`
   put one `item` on `belt`, on `line` at `place` when they are given (else the lane on the far side of the belt from
   the inserter, at the drop point less one belt step); the hand's other items follow, the second a tick later, then
   one each time the last has moved 64/256 on. A later swing record of the same inserter replaces an earlier one not
   yet landed. The ids are the client's own until a read of the lane names the game's.
2. No room at that place on that tick in the client's own lane: hold the item and try each tick, the place or one gap
   behind it; a blocked record is expected.
3. A blocked record: the forecast is void; nothing is put until a landed record or a read of the belt.
4. A landed record: the put happened in `(tick - ticks, tick]`; the read of the belt that comes in the same update is
   the truth (place the items by it).
5. A take record (`count`: what the hand holds more than at its last look, also for one that fills a machine): take `count` of `item` off `belt` at a tick in `(tick - ticks, tick]`: the bridge cannot name
   which (rule 6 above), so take the one nearest the inserter's pickup point on either lane and let the next read of
   the lane put the ids right.
6. An `ie` record of the same inserter (it came inside the square) takes over: drop what the hand records left
   pending.
7. A record goes out with the update after the check that saw the hand: long before the landing for a slow hand, up
   to 5 ticks after it for the shortest legs. A client drawing 35-49 ticks behind has every record before its
   landing tick is drawn.

## 13. Splitters without reads (`belt/split-quiet`, `/f3d-bs split_quiet`)

The question: a splitter side follows a rule with two bits (section 2), so once the client has them, does it need the
bridge's step reads and crossing hints at all? All headless; laptop numbers are ratios.

**After one teaching crossing a side, how long does it stay right with no reads?** (`python
tools/belt_live/split_quiet.py`: section 2's recordings, every item's place every tick; `predict.py`'s model starts
from ONE observation at each of seven start ticks, each side's two bits learned from its first lone crossing, and is
never corrected again; a side x start is one trial. The whole network runs unread, the belts between the splitters
too: the worst case.)

| Layout | Trials | Never wrong (median run) | Else: crossings right before the first wrong, min / median / max | Ticks to it, median | What was wrong | Crossings wrong of all |
|---|---|---|---|---|---|---|
| One yellow splitter, sparse feeds, outputs backing up at random | 14 | 14 (1,147 crossings, 15,491 ticks) | - | - | - | 0 of 16,034 |
| The same, dense feeds | 14 | 14 (856, 7,489) | - | - | - | 0 of 11,962 |
| The same, very sparse | 14 | 14 (1,143, 39,274) | - | - | - | 0 of 15,858 |
| One input belt fed | 14 | 14 (1,057, 21,245) | - | - | - | 0 of 14,726 |
| Fast / express / turbo | 14 each | 14 each (774 / 961 / 953, about 7,400) | - | - | - | 0 of 10,735 / 13,639 / 13,647 |
| Stacks of 4 | 14 | 14 (233, 7,319) | - | - | - | 0 of 3,467 |
| Three kinds mixed | 14 | 14 (1,240, 15,477) | - | - | - | 0 of 17,351 |
| Filter, two kinds | 14 | 14 (1,239, 15,474) | - | - | - | 0 of 17,346 |
| Input priority | 14 | 14 (1,238, 15,388) | - | - | - | 0 of 17,299 |
| **Output priority** | 14 | 0 | 0 / 34 / 123 | 556 | tick 11, output 3 | 4,887 of 17,348 (28%) |
| Six splitters, backed up | 84 | 28 (800, 7,326) | 4 / 78 / 939 | 686 | tick 53, output 1, not crossed 2 | 460 of 70,697 (0.65%) |
| Six splitters, sparse | 84 | 28 (342, 7,276) | 1 / 32 / 145 | 608 | tick 56 | 604 of 29,292 (2.06%) |
| Six splitters, three kinds mixed, backed up | 84 | 75 (384, 7,284) | 4 / 162 / 625 | 2,348 | tick 9 | 13 of 35,346 (0.04%) |

So: **a splitter fed by belts stays right for as long as it was recorded** (every tier, stacks, mixed kinds, a
filter, an input priority; and the two first-stage splitters of each network: 14 of 14 trials each, in all three). The
exceptions are two. **An output priority**: wrong within about 34 crossings, 28% of all (its rule is not settled,
section 2): never left unread. **A splitter fed by another splitter**: its first wrong crossing comes after a median
of 29 to 140 crossings (600 to 2,300 ticks), and it is the tick, not the output (118 of 121 failing trials): the
"extra step" of section 2, an item that crossed into an empty output line leading into the next splitter and so
arrives there a tick early. One item's one tick, which the belts' own reads between the two splitters put right in
the bridge (here they were unread too); the output itself was wrong in one of those 121.

**What was built** (bridge side; `/f3d-bs split_quiet`, off by default; a client says `sq` in its hello). A side is
**settled** once the client has been sent `split_teach` (2) crossing hints of it since it was loaded or set, and it
has no output priority: from then its four lanes get no step check, no drift check, no `sx` hints and no packed rows.
A side packed end to end with one kind (which gets packed rows, not hints) is hinted until taught too
(`split_quiet_packed`, on). **Verification with back-off:** after `split_verify` ticks (300), then twice as long each
time up to `split_verify_max` (3,600), a window opens: for up to 48 ticks (or two crossings) the side's four lanes are
read every tick, each crossing is found by its ids on the tick it happens and sent as a hint (so the client is taught
again with the crossing's own tick), and each is held against the rule: two crossings running go to different outputs
unless the other clearly had no room (a filter's side is only told, not judged). **A miss** puts the side back on
hints and holds it `split_hold` ticks (1,800); so does the client's `bre` for one of its lanes (the client is the one
who can see its own bits are off; the bridge cannot, it does not follow the crossings in between), and the splitter
being set again (filter, priorities: taught again at once). No window is opened while the governor's pressure is at
`split_p` (6) or more: the side stays unread. A plain client, the switch off: unchanged.

A note on what the bridge's check can and cannot say: the two bits are not readable from the game, only from watching
crossings, so the bridge's window tests that the side follows the rule here (it would catch an output priority, or a
mechanic nobody measured); whether the client's own bits have drifted only the client can tell, when a window's hints
or a belt's read contradict its simulation, and it says so with `bre`.

**A standing full input lane keeps the side on its reads** (asked for by the desktop session: on the owner's bus the
client's simulation loses items on backed-up lanes at splitters, so those reads must stay until it holds them right).
A side with an input lane holding its two items unchanged is not settled, and a settled one whose verification window
sees no crossing while an input stood full all through goes back on its reads (`sq_backed`).

**Live runs, off against on** (`python tools/bench/split_load.py`, headless Factorio 2.1.24, the laptop's CPU held at
2.0 GHz: ratios, not absolutes; `bridge_load.py`'s players, `average-nobuild`, binary frames, a simulated square of 64
tiles, every hello saying `sq`; 60 s a step; A = `split_quiet` off, Q = on).

| World | Players | UPS mean / lowest 5 s, A -> Q | Belt module ms a tick | Lane reads /s a client | `bs` KB/s a client | Sides crossed and seen /s | Sides settled (Q) | Windows: right / idle / miss |
|---|---|---|---|---|---|---|---|---|
| Field of 144 splitters (`scenes/splitq.lua`: pairs in a row, sparse and dense, one and two kinds, yellow and fast, nothing backing up) | 1 | 55.0 / 50.2 -> 60.0 / 59.6 | 10.81 -> 4.75 | 13,019 -> 4,903 | 596 -> 245 | 2,195 -> 25 | 288 of 288 | 613 / 0 / 0 |
| | 4 | 24.2 / 16.4 -> 40.8 / 23.6 | 23.0 -> 10.4 | 8,354 -> 2,718 | 396 -> 151 | 1,211 -> 14 | 398 of 400 | 66 / 0 / 0 |
| | 8 | 18.7 / 16.3 -> 29.5 / 26.1 | 28.7 -> 12.6 | 3,907 -> 1,592 | 185 -> 88 | 516 -> 12 | 791 of 824 | none started (pressure 16) |
| Ep16 copy, round its densest splitters (54 in 128 x 128 tiles) | 1 | 60.0 / 59.7 -> 60.0 / 59.7 | 0.52 -> 0.42 | 847 -> 725 | 9.2 -> 6.9 | 0 -> 0 | 0 of 2 | - |
| | 4 | 46.4 / 39.1 -> 50.2 / 40.6 | 3.62 -> 2.52 | 679 -> 554 | 19.2 -> 14.1 | 5.8 -> 0.6 | 2 of 38 (15 of 36 in a second run) | 2 / 3 / 0 |
| | 8 | 30.9 / 27.6 -> 31.4 / 28.8 | 4.91 -> 4.71 | 380 -> 346 | 13.3 -> 11.7 | 2.5 -> 0.3 | 26 of 90 | none started |

What that says. Where splitters carry a flow, the switch takes most of the belt work away: every side of the field
settles within the warm-up, the belt module's time falls 55-56%, a client's lane reads 59-67% and its belt traffic
53-62%, and the server, which could not hold 60 UPS with one player on this field before, does. The share of
crossings at settled sides is 99% (sides seen crossing 2,195 -> 25 a second). 679 verification windows saw 1,366
crossings and found none against the rule. On the base's copy the gain is small because little crosses: its
splitters in view are few and mostly stand (0 to 6 sides seen crossing a second), a side that never crosses is never
taught, and the governor is already shedding (pressure 11-16) with four players and more; no side was refused for a
standing full input in that view (`backed` 0). The whole tick is not compared (the other modules moved more between
runs than the belt module's share on the base). At eight players no window was opened (pressure), the sides stayed
unread, as asked.

**Not shown:** anything a player sees (the client does not say `sq` yet and nothing was drawn); the owner's bus (not on
the laptop), which is exactly the backed-up case the desktop's finding is about; a real second peer.
