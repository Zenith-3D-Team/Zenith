# Playing Factorio saves in place

One list of worlds, Zenith's and Factorio's together, newest first. A Factorio save is played as that world, and saving in Zenith goes back into the same save. Before Zenith overwrites a save it asks and offers a backup. The owner's decisions: new worlds are kept with Factorio's saves; worlds made in Zenith are asked about too; one untouched copy is kept before Zenith first writes to a Factorio save, whatever the player picks.

Code: `client/scripts/menu/save_files.gd` (the files), `world_save.gd` (saving and the questions), `server_launcher.gd` (`save_working`), `front_end.gd` (list, Save, Exit, Quit, closing), `mod/factorio-3d-bridge/scripts/save_back.lua` (the character), `MenuCoreNative.file_replace` and `file_flush` (the swap).

## How it works

1. **The copy that is played.** Loading copies the save to `<server data>/playing/<world>.zip` and the server runs on that. The save's size, time and checksum are remembered in `playing/world.json`. Autosaves stay beside the copy and are listed as Zenith's.
2. **Saving.** `/f3d-save` calls the character's robots home, moves the away player to the character's surface, gives the character back to that player (`LuaPlayer::set_controller`), puts back the speed and the day the debug menu changed, ends every client's remote drive (its hidden driver would stay in the locomotive's seat; a message still on its way doesn't start it again), and has Factorio save over the copy. Five ticks later the bridge stands in again, with the health, the weapon, the personal roboport's switch, the vehicle or platform hub, and the combat robots and spidertrons that followed. In a rocket or a cargo pod it refuses: the player saves once they have arrived. In a world without a player the character stays in its vehicle's seat, where the first player's lines (below) find it; out of a platform's hub it is put beside it for the save, because nothing finds a character in there, and the lines put the first player into the hub. If it can't be taken out, nothing is saved and the player is told. Back into the hub it is tried for 10 seconds, as a hub with every hatch taken makes no pod. The client isn't greeted anew: `me` says the character's new number. If Factorio refuses the character, nothing is saved and the player is told.
3. **Check.** What Factorio wrote has to be a whole zip with a map in it.
4. **Backup**, when asked for and always before the first write to a save of Factorio's: copied, compared, and only then goes on. No backup, no overwriting. The newest 10 of each world are kept (`KEEP_BACKUPS` in `save_files.gd`), and the first one, from before Zenith wrote to that save; older ones go to the recycle bin once the new save is written, and stay where they are when that fails. Only backups that `save-backups/zenith-backups.json` says Zenith made and that are still as it made them.
5. **Swap.** The new file is written beside the save as `<world>.zip.zenith-part`, flushed to the disk and compared; the save is looked at once more (changed, or there although the name was free: asked about); then the new file takes its name in one step (`MoveFileExW` with replace and write-through on Windows, `rename` elsewhere). Godot's own rename deletes the old file first on Windows. Without the native library two renames do it, and `mend()` puts the old file back after a crash between them.
6. **When something fails** (full disk, locked, read-only, folder gone, Factorio stopped) the save is as it was. What was played stays in the copy (`pending` in `world.json`) and goes to `playing/kept`, listed on the load screen as *Kept*; loading it goes on with the same save. Once that is saved it goes to the recycle bin, and the game says so, unless the player saves on the way back to that very state (*Load game* in the game). When it can't be put there, nothing is played over it. **Continue**, and a start with the save's path, go on with it (below).
7. **After a crash** (Zenith, Factorio, the power) what was played since the last save is only in Zenith's autosaves, and the next session writes to the same places. So before anything is played, whatever it is and however it is started, every autosave in `playing` that is newer than what Zenith last wrote into its save moves to `playing/kept`, with a note of the save it is of. Autosaves that are in their save stay and are used again. Nothing starts when one can't be moved. Without a readable `world.json` (gone, empty, damaged) everything that lies in `playing` is kept, a copy under its name and time without a save of its own, also when that name ends in `.bak` or `.tmp` (a whole file Factorio left beside its copy is then kept too); and nothing is played when that note can't be written.

**Which one is gone on with.** *Continue*, `--menu-launch=`, `--play-in-place=` and the save picked on the load screen ask after a crash: "Zenith ended unexpectedly while you played "X". Go on from Today 22:35 (an autosave), or from the save of Today 21:50?" (or "Factorio ended unexpectedly"). The newer one is the green button; the other one stays. When the save was chosen, it isn't asked again. What was kept without a crash (saved into the copy, the window closed twice) is gone on with unasked, except when the save was changed outside Zenith since: then the same question comes. Once Zenith has saved the world, everything older is no longer offered. It is about that one save, also when its path is written in another way (case, slashes, a junction), never about another save of the same world. Without a window (tests, scripts) the newer one is played and the log says so. Left with *Don't save*: `discarded` in `world.json`; the autosaves are kept too, and not offered. A world that never had a save of its own is only listed under *Kept*.

**How many are kept:** the newest 10 of each world (`KEEP_KEPT`); older ones go to the recycle bin when a world is opened. Never the newest, nor the one that is opened, nor one nobody knows the world of.

**Names.** No name costs another file anything. A new world (*New game*, `--menu-new=`), *Save as* and a restored backup take only a name no save has, also not one that a crash left as `<world>.zip.zenith-old`: such a save has its name again as soon as the load screen or the main menu is shown. What else lies beside a save as `.zenith-old`, or whole as `.zenith-part`, goes to the backups before that save is written, never away. Names that begin with `_autosave`, end in `.tmp` or `.bak`, or that Windows keeps for itself (`nul`, `com1`) are refused. A whole save that already ends in `.tmp` or `.bak` is listed; only what isn't a whole save, and Factorio's autosaves of such names, are left out. Free is asked twice: before the work, and by the system as the file gets its name (`file_move` in the native library, `place()` in `safe_file.gd`). What another program saved under it meanwhile stays; a backup, a restored one and what is put aside then take the next free name, a new world and *Save as* say so. Factorio makes a new world in `new-world` in the server data folder, since it would itself write over what has the name; from there it is moved into the saves folder. A new world that is cancelled leaves no file; one that another program holds for longer than two seconds goes when the next is made. A finished one that can't get its place stays in `new-world`, and Zenith says where.

**What couldn't be saved on the way out** (closing the window a second time, or *Always play a copy*, where the server itself saves as it stops) is noted in `save-unsaved.json` in Zenith's user folder: the world, why, and the time of its save. The next main menu says it once, or a line in the game when one is started right away. A disk too full for that note leaves only the line in the log. With *Always play a copy*, `/quit` is waited for as long as the save or Factorio's `<world>.tmp.zip` beside it changes: 30 seconds without a change or 5 minutes in all end it.

**Two Zeniths with one server folder:** from before the save is copied until its Factorio has the folder, a Zenith holds `playing/starting.lock` (on Windows the open file; elsewhere the program's number in it). Meanwhile another one's load screen puts nothing aside, and it can't start a world there. A crash lets go of it.

**Leaving** (Exit, Quit, closing the window, Load game) asks once. Where Save game would show a window (the first time, or something would be lost) it is that window, with *Don't save* too; else one plain question, *Save and exit* / *Don't save* / *Cancel*, also for a ticked world: nothing is written without a word. Nothing played since the last save (`nothing_unsaved`: the game's tick has not gone on by more than 2 s) asks and writes nothing.

**Settings → Factorio → Back up before saving** (`backup_when`). *The first time* (default): one question (*Save as a new world*, *Save*) with a backup before Zenith's first write to a save it didn't make; after that Save just saves. A world in Zenith's own saves folder, or one that Combine moved out of it (`own` in `save-choices.json`), is Zenith's though 0.3.3 left no record of it: nothing is asked, and one backup is kept before the first write. A changed save, an autosave and Save as over another world still ask and back up. *Every time*: as below.

**The question** (every time) comes before every way of overwriting: Save game, save and exit, quit, closing the window, switching worlds, Save as over a save there is. *Back up and save*, *Save without a backup*, *Save as a new world*, *Cancel*. "Don't ask again for this world" remembers the button pressed; with *Back up and save* that is one backup per session. The tick is for that world's own progress: Save as over it asks all the same, and what was ticked for the world that was there is forgotten. Closing the window a second time while it asks ends Zenith and keeps what was played.

**Changed save:** a save that isn't as Zenith last saw it is always asked about, ticked or not (for a state under *Kept*: that the save has gone on since that state): *Save as a new world*, *Overwrite it* (the changed save is backed up first), *Cancel*.

**Autosaves:** one of Zenith's goes back into the world it is of and always asks; it says so when the save has gone on since that autosave. One of Factorio's own is never written to: saving asks for a name.

**The tick's world** is its file and the checksum of `level-init.dat`, which stays the same over a world's saves: a world renamed since Zenith last wrote it keeps its tick. A copy asks again, and so does the next of a player's numbered saves, or a world played in Factorio and then renamed. Old saves without that file are known by their place only. Settings → Factorio has a button that makes Zenith ask again for all worlds.

**A world made in Zenith** has a character and no player. Its save gets a few lines in its own `control.lua` (`client/data/first_player.lua`) that give that character to the first player Factorio makes. Only in free play worlds; written anew at each save and taken out once the world has a player.

**Played in Factorio with the bridge on, then in Zenith again:** the bridge notes who plays the world in single-player (`puppet.lua` `played_alone`) and stands in for that player from then on. If its own character is still in the world beside theirs, what it carries goes to theirs, and what doesn't fit lies on the ground there. The quickbar comes along. Somebody who only joined the world while it was hosted isn't taken for its player; the one noted is whoever Factorio lets play it in single-player.

**Two characters that belong together:** the bridge can't tell a player it missed from a friend who joined once and left, so it never joins them by itself. It misses the player when an older bridge was on in Factorio, and when the world was hosted from Factorio (*Multiplayer*, *Host saved game*) instead of played in single-player. The player is then away with what they had in Factorio, and Zenith goes on with a character of its own. If that player has the name of the PC's Factorio account (`pn` in the hello), Zenith says so once. **Player to play as** or `/f3d-player <name>` puts the two together, with the things of both (a visitor's character isn't put into anybody's: it waits for that visitor). Playing the world once in single-player with this bridge on does it too.

**Switched off** (Settings → Factorio → *Factorio's saves*: Always play a copy, or `--save-mode=copy`): Factorio's saves are copied and never written to, as before. The worlds in the folder `Zenith` among them are Zenith's own and are played themselves, as those in Zenith's own folder are. One in either folder that nothing says this Zenith made or wrote (a world of 0.3.3 or older, or one put there by hand) is backed up once without a question, before Factorio first writes it; when that can't be done it isn't started.

**Achievements:** the bridge and its `/f3d-` commands don't cost them; a Lua command does, for good. Zenith's own two uses of `/sc` are bridge commands now (`/f3d-pause`, `/f3d-setting`), with the old way only for a bridge that hasn't got them. The console warns before a player's own first `/c`, and Settings → Mod settings before the first change of another mod's setting, which only a Lua command can make. Time played in Zenith counts as time away, and Factorio wants the player there for more than half of the world's time.

**Hosting:** the host's save works the same. Friends playing with Zenith have characters of their own; in Factorio alone these stand in the world with their things. Players who joined with Factorio are normal players. Joining someone else's game saves nothing here.

## What is written down about a world

For the launcher's Worlds page Zenith keeps one small file per world, `world-facts/<id>.json` in its user folder, and sends it nowhere. `<id>` is the checksum of `level-init.dat` in the save's zip (eight hex digits): the same in all saves and copies of one world, which so share one file; `save` says which was played last. A save without that file has none. **A world has no file until it is played once in a Zenith that writes them.** Code: `client/scripts/menu/world_facts.gd`, the bridge's `scripts/world_facts.lua` (`wfacts` in [PROTOCOL.md](PROTOCOL.md)).

```json
{
  "format": 1, "id": "5d3c01af", "name": "My Factory", "save": "My Factory.zip", "written": 1766577600,
  "zenith": "0.3.4", "factorio": "2.1.28", "ticks": 5184000, "zenith_seconds": 7260,
  "mods": [{"name": "base", "version": "2.1.28"}, {"name": "space-age", "version": "2.1.28"}],
  "planets": ["nauvis", "vulcanus"], "unlocked": ["fulgora", "nauvis", "vulcanus"], "platforms": 2, "rockets": 14,
  "research": {"done": 87, "total": 254}, "science": {"done": ["automation-science-pack"], "all": ["automation-science-pack", "logistic-science-pack"]}, "current": "rocket-silo", "won": false,
  "seen": {"nauvis": 18, "vulcanus": 3100000}
}
```

Every field may be missing, unknown ones are ignored, and another `format` isn't read. Names are Factorio's internal ones.

| | |
| --- | --- |
| `ticks` | `game.ticks_played`, 60 a second. It counts paused time too. |
| `zenith_seconds` | Time played with Zenith, all sessions together, also what wasn't saved. |
| `mods` | All that are on, the game's own parts too, without Zenith's bridge; 500 at most. |
| `planets` | Where Zenith saw the character, and where Factorio's build statistics have something. A planet visited before Zenith on which nothing was built is missing: Factorio doesn't say who was where, and a planet's surface is also made by a platform over it. |
| `seen` | Zenith's own note: the tick a planet was first noted at. A planet noted later than the save's `ticks` is dropped, so an older save doesn't show it. |
| `unlocked`, `platforms`, `rockets`, `research`, `current` | Of the character's force. `platforms` without those being deleted; `research` without hidden technologies and those without an end, which could never be done. |
| `science` | The science packs there are, in Factorio's order (40 at most), and those something was researched with. A pack that was only made isn't among them. |
| `won` | In free play. In another scenario a finished game has none: Factorio doesn't say whether it was won or lost. |
| Achievements | Not there. Factorio's API has no way to read them, only an event when a player gains one, and Zenith's character has no player. |

**When:** the bridge is asked at the join, every 3 minutes, on another surface and when a save starts. In the file is what the save holds, as loaded or as last saved, so nothing that was left without saving is in it. Played always as a copy (`--save-mode=copy`), it is as last seen. Saving knows nothing of all this and waits for nothing. Nothing is asked or written in somebody else's game. A bridge from before this doesn't answer, and then there is no file.

**The file** is written beside itself, read back, compared, and only then takes its name; when that fails the old one stays and the log has a line. One of a newer Zenith is left alone; one that can't be made sense of is put aside as `<id>.json.broken`.

**Off:** Settings → Factorio → *Facts about your worlds*, or `--world-facts=off`. Files that are there stay until the player presses *Delete them* beside it. Deleting a world's last save in Zenith's list puts its file in the recycle bin too.

## The mods of a world

A save runs with its own mods (Factorio's `--sync-mods`), those turned on in Zenith's *Mods* window are added, and the bridge is always on. In the launcher the player can say more about one world: `world-mods/<id>.json` in the user folder, `id` as for the facts above. The checksum stays the same when the mods change.

```json
{"format": 1, "id": "e4abd1da", "own": true,
 "change": {"saves": [{"path": "C:/.../saves/Base.zip", "size": 662215, "modified": 1700000000}], "mods": {"aai-containers": false, "bobmining": true}}}
```

| | |
| --- | --- |
| `own` | The world runs with its own mods: the *Mods* window's aren't added. Zenith writes it for a world made with `--new-world-file=`. |
| `change` | At the next start of that very file (`saves`: it, and the copy that is played with *Always play a copy*) these mods are turned on or off, after `--sync-mods`. Once Zenith has saved, the save itself has them. Another save of the world, a restored backup and a file that Factorio has written since aren't touched: when in doubt nothing is turned off. |
| Written by | The launcher, only while no Zenith runs, after a backup of the save. |
| Which start | Every one: Load game, Continue and Host in Zenith's menu as well as the launcher's. *Sync mods with save* means the save as it is, and `--world-mods=off` ignores the notes. |

`--new-world-file=<json>` goes with `--menu-new=`: `{"settings": {"gen": {...}, "map": {...}}, "exchange": "", "mods": {"name": true}}`, the first two as Factorio's `map-gen-settings` and `map-settings` files. The new world gets exactly those mods and the startup settings of the player's own Factorio, which are in the save from then on.

## Combining the worlds

Zenith before 0.3.4 kept its worlds in a folder of its own. The first main menu asks once, when there are worlds in it, whether they are to go into the folder `Zenith` inside Factorio's saves folder (`combine_window.gd`; the files: `combine_saves.gd`). Never without the button, never while a world is loaded, and not by itself in a source checkout, with another `--saves-dir=`, or in a run for a tool. The launcher starts Zenith for one world: then it is asked on the way back to the main menu.

**The rule:** at every moment each world is whole in a place the list shows. Zenith deletes none.

1. **Alone.** `saves-moving.json` is claimed in the user folder by a rename that never replaces, so of two Zeniths one gets it. Then Factorio and Zenith's own server are looked for, again every few seconds between two worlds. While it is held no Zenith starts a world. One whose program is gone doesn't count.
2. **Looked at.** A world has to be a whole zip with a map in it, readable, not marked read-only, really on this PC (not only in the cloud), and its name free in the new folder, whatever the letters' case. Otherwise it stays, and the window says why.
3. **Written down** in `saves-moved.json` as `moving`, before anything happens to the file.
4. **One drive:** renamed in one step (`file_move` in the native library: `MoveFileExW` without replace and without copy, `renamex_np`/`renameat2` elsewhere). Godot's own rename deletes a file that has the name, and copies between drives without a word; so without the library nothing is moved. A file system that has no such rename (exFAT on a Mac, some network and shared folders): looked, then renamed. Whether files can get a name there at all is tried with a small one first. **Two drives:** copied to `<name>.zenith-part`, flushed, read again and compared, given its time, then renamed. Then the original is renamed into `<Zenith's saves>/Zenith moved these to Factorio`, with its folders, over nothing. One that was saved again meanwhile stays where it is.
5. **What belongs to it follows:** the tick, the first backup and the other backups, the last world played, the mods chosen for its next start, what was kept after a crash, the autosaves' links. Then `done`.

**A break at any moment:** the next start finishes it before the first main menu (`resume()`), from what is on the disk and not from what was to happen: a world that arrived gets its notes, half a copy goes only while its original is whole, an original without a copy comes back into the list. What can't be told is left, and said.

**The old name again:** an older Zenith can have made a new world under a moved one's old name, also between the break and that start. It is told by its mark (`level-init.dat`): both stay in the list, and answers, kept states, autosaves and *Continue* stay with the world they are of.

**The notes** (`saves-moved.json`, `save-choices.json`, `zenith-backups.json`, `autosave-origins.json`, `save-unsaved.json`): replaced in one step, so a whole one is there at every moment. One that another program holds, or with a `format` above 1 (a newer Zenith's), is never taken for an empty one and stays as it is; the change is left out. A damaged one is kept beside as `.zenith-broken` first; when that isn't possible it isn't written over.

**Afterwards:** worlds in that folder are Zenith's in the list, and are the save itself for playing. New worlds go there too, once combined or when there was nothing to combine. `saves_combined` in the section `[factorio]` of `settings.cfg` is `"combined"`, `"myself"` or `""`. When worlds appear in the old folder again (an older Zenith was played), it is asked once more. With *Always play a copy* they are played themselves too; only Factorio's own saves are copied, into Zenith's own folder. A copy that wasn't played on doesn't count as a world to combine, and none of them brings the question back. An older Zenith lists them under Factorio's saves, in the folder Zenith, and plays copies.

## What the launcher needs

| | |
| --- | --- |
| Which Zenith can do it | One whose folder has `mod/factorio-3d-bridge/scripts/save_back.lua`: the bridge's part of saving in place, in every download that can and in none that can't. No version number is compared. `client/data/launcher.json` in `Zenith.pck` (`{"options": ["play-in-place"]}`) names the options below that this Zenith knows. With such a Zenith the launcher plays Factorio's saves in place, in the one saves folder Zenith knows itself. For a Factorio from a zip, or Steam's from Flatpak or Snap, whose saves are elsewhere, it goes on playing copies. A version without it, 0.3.3 and older, must keep getting a copy. |
| Playing a save | `--play-in-place=<the save's own path>`, without copying it first: the same as `--menu-launch=<path> --save-mode=in-place`. Zenith plays a copy and writes back to that path. An older Zenith doesn't know the option, opens its menu and touches nothing. |
| After a crash | Nothing: Zenith alone keeps the autosaves and asks, however it was started. The launcher never writes in `playing`. A Zenith before 0.3.4 has no such folder, so starting one after a crash loses nothing: the next start of 0.3.4 finds the progress and asks. |
| A new world | `--menu-new=<name>:<preset>:<seed>` with `--new-worlds=factorio`: made in the folder `Zenith` in Factorio's saves folder once the worlds are combined, or when there are none in Zenith's own folder; until then in Factorio's saves folder itself. Zenith makes nothing when that name is taken, and says so. Without that option it is made in Zenith's (`--saves-dir=`). |
| Its settings and mods | `--new-world-file=<json>`, and `world-mods` for a world that is there: [above](#the-mods-of-a-world). `new-world-file` and `world-mods` among the options in `launcher.json`. |
| Always play a copy | The player's setting is `save_mode` in the section `[factorio]` of Zenith's `settings.cfg`: `"in_place"` (also when it isn't there) or `"copy"`. With `"copy"` the launcher goes on copying; Zenith then plays the path it is given and writes to it. |
| Backups | `save-backups` in Zenith's user folder, names as the launcher's own: `<world> YYYY-MM-DD HH-MM.zip`, and ` (2)` after it when taken. Both show one list. Zenith puts only its own older ones in the recycle bin, listed in `zenith-backups.json` there; the launcher's are never in it. |
| Ticks | `save-choices.json` in Zenith's user folder, only read by the launcher: `worlds` → each with `path`, `name`, `choice` (`backup`, `plain` or absent), `kept` (its first backup), `made` (made in Zenith), `own` (Combine moved it out of Zenith's own saves folder), `own_is` (what was in it then, for a save without a level-init.dat); `last`: the save played last. |
| What Zenith holds now | `playing/world.json` in the server data folder: `path` is the save being played, `pending` true while the copy may hold something that save doesn't. `began`: when that session began (unix). `ended`: it came to an end of its own, so without it and without a running Zenith it crashed. `discarded`: left without saving. |
| Facts about a world | `world-facts/<id>.json` in Zenith's user folder, only read ([above](#what-is-written-down-about-a-world)). |
| Zenith's worlds among Factorio's | The folder `Zenith` in Factorio's saves folder, with its folders: every save in it is Zenith's own, also without `made` or a list. `saves-moved.json` in the user folder: `moves`, each `from`, `to`, `size`, `is`, `mark`, `state`, `kept`, `at`; the last entry of a `from` counts, and with `done` the world is at `to`. A save at `from` with another mark than `mark` is another world. A `format` above 1: not to be read or written, as for `save-choices.json`. When the launcher renames such a world it changes `to` there, and `path`, `name`, the key and `last` in `save-choices.json`. |
| While worlds are moved | `saves-moving.json` in the user folder with a `pid` that runs: start no world and touch no save. With a dead one, or an entry `moving`: leave those worlds alone (`from`, `to`, `<to>.zenith-part`) and say "Open Zenith once to finish". The launcher never moves them itself: `--combine-saves=ask` opens Zenith's window (`combine-saves` among the options in `launcher.json`). |
| The originals of copied worlds | `Zenith moved these to Factorio` in Zenith's saves folder: not listed, not touched. |
| Never | Write to, move or delete the save at that `path` while Zenith runs; touch `playing`; list files ending in `.zenith-part` or `.zenith-old`. |

## What was found out

Real Factorio 2.1.28 (server, and single player with a real local player), without a window, on made-up saves with their own data folders. "Alone" means opened by Factorio with the bridge mod off.

| Question | Result |
| --- | --- |
| A save played in Zenith before 0.3.4, opened alone | **Broken.** The player stands at the old place with empty inventory, no armour, weapons or ammo. The things are on a second, loose character at the last Zenith position. True for anyone who copies such a save into Factorio by hand. |
| Saving while dead | Factorio's player stands at the old place with nothing; the corpse keeps the things. |
| The main inventory | Its slots get sorted on the way; filters stay. |
| Startup settings of mods | `--sync-mods` brings them along (a chest sized by a setting kept its 70 slots). |
| Same save open in Factorio too | Nothing is locked. Whoever saves last wins, without a word. |
| Save file held by another program | Factorio's server says "Saving the map" and leaves the old file. Zenith looks at the result itself. |
| Read-only save | Factorio overwrites it all the same. Zenith respects the mark. |
| Newer save in an older Factorio | Refused by Factorio's own text ("Map version … cannot be loaded because it is higher than the game version"). Not tried: no older Factorio here. |
| Steam Cloud | Factorio's saves folder is synced when Factorio starts and exits. What Steam does with a conflict was not tried. |

Not tried: the question Factorio shows in its window when a mod is gone, a real player's save, extra Zenith players' characters in Factorio alone.

## Checks

| | |
| --- | --- |
| `client/tests/save_files_test.gd` | Files only: cut-off saves, changed originals, a full disk, read-only, held by another program, killed half way, accents and other scripts, folders, backups, autosaves, ticks. |
| `client/tests/combine_saves_test.gd` | Combining, on files: names, links, another drive (a real one with `--second-drive=<an empty folder on it>`), no room, no rights, held files, saved or deleted meanwhile, two Zeniths at once, killed after each step and at any moment. |
| `client/tests/world_save_test.gd` | The real menu with a stand-in server: every way of saving, leaving and closing, cancelled, refused, ticked, the setting off, what is asked after a crash, a load cancelled while its save is copied, and a new game cancelled, or Zenith closed, while its map is made. |
| `tools/mod_tests/bridge_world/84_save_back.py` | The bridge's side in the stand-in Factorio. |
| `client/tests/world_facts_test.gd` | The facts file: what is written when, broken and newer files, a failed write, the switch, deleting. |
| `tools/mod_tests/bridge_world/91_world_facts.py` | The bridge's answer in the stand-in Factorio. |
| `tools/world_facts_check.py` | The facts with the real Zenith and the real Factorio, no window: every number against Factorio's own, and the launcher's reader on the file. |
| `tools/saves_in_place_check.py` | The real Zenith and the real Factorio, no window: round trips read by Factorio alone, driving, a world made in Zenith, that world played in Factorio with the bridge on and in Zenith again (`alone`), both programs killed while saving and between two saves (`crash`), Zenith's worlds combined with Factorio's (`combine`), a new game cancelled (`given_up`), the setting off, the pause under the Esc menu. |
