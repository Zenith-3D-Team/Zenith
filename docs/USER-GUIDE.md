# Zenith: Player's Guide

Zenith lets you play your own Factorio saves in 3D. The real Factorio still runs the game in the background; Zenith draws it and sends your moves back.

This guide covers the basics. There are links to more detail at the end.

## What you need

- **Factorio 2.1**, installed on the same PC. Space Age is optional.
- **Zenith** for Windows or Linux, from the [Releases page](https://github.com/Zenith-3D-Team/Zenith/releases/latest). Linux has had less testing. The downloads marked *unsupported* (macOS and ARM) have not been tested at all. You don't need the *Source code* files.
- **About 1 GB** for the download, and more once it is unzipped.

## Start your first game

The easiest way on Windows and Linux is the **launcher**: download `Zenith-Launcher-<version>` for your system from the [Releases page](https://github.com/Zenith-3D-Team/Zenith/releases/latest), unzip it, start it and press **Install**, then **Play**. It keeps Zenith up to date, and has your worlds, add-ons and model packs in one window. [The launcher's guide](https://github.com/Zenith-3D-Team/Zenith-Launcher/blob/main/launcher/docs/USER-GUIDE.md) tells the rest.

Without the launcher:

1. Unzip Zenith into a normal folder, such as Documents.
2. Run `Zenith.exe` (Windows) or `Zenith.x86_64` (Linux).
3. Wait for the loading screen. The first start, and the first after an update, can take several minutes on an older graphics card while Zenith prepares its graphics, and the loading screen may stand still meanwhile; later starts are quick. You can skip this, but expect short stutters while you play.
4. Choose **Single player**, then:
   - **New game** to make a new map, or
   - **Load game** to play one of your Factorio saves, or a world you made in Zenith. They are in one list, with the tabs **All**, **Zenith** and **Factorio**.

Zenith starts Factorio for you and connects by itself. Next time, **Continue** on the main menu loads your last game. Windows may ask about its firewall the first time: playing alone works whatever you answer; to host friends, allow Factorio.

Ground you haven't explored lies under mist. **Settings → Graphics → Explored around you** sets how far around you it clears as you walk.

**Saving goes back into the same save.** What you do in Zenith is there when you open the save in Factorio, and the other way round. Zenith is still early in development, so it asks before it first overwrites a save:

- **Back up and save** keeps the save as it was, then saves. This is the safe choice. Zenith keeps the newest 10 backups of each world, and the very first one. Older ones go to the recycle bin.
- **Save without a backup** just saves. (These buttons are there with **Settings → Factorio install → Back up before saving: Every time**. By default Zenith asks only the first time it writes to a save it didn't make, keeps that copy under Backups, and after that Save just saves. Worlds from an older Zenith get that copy too, without a question. It still asks when the save was changed elsewhere, and before an older autosave or another world is written over a save.)
- **Save as a new world** leaves the save alone and makes another one.

**Leaving** (closing the window, Quit, Exit to menu, loading another world) after playing on since your last save asks one question: **Save**, **Don't save** or **Cancel**. Right after a save it asks nothing.

With **Every time**, tick **Don't ask again for this world** and Zenith does the same each time, for that world only. **Settings → Factorio install → Ask again for all worlds** undoes it. To put a backup back, choose **Load game → Backups**. If you played the same save in Factorio while it was open in Zenith, Zenith tells you before it overwrites that.

If you'd rather keep your Factorio saves out of it, set **Settings → Factorio install → Factorio's saves** to **Always play a copy**. Your Zenith worlds, also those in the folder `Zenith` there, are still played themselves.

**If your last minutes couldn't be saved** when you left, for example because the disk was full, Zenith tells you at the next start, with the reason. Your save is as it was before. A big world can take a while to save: Zenith waits for Factorio as long as the save is still growing, for up to 5 minutes, and says so.

**Achievements:** time you play in Zenith counts as time away, and Factorio gives some achievements only if you were there for more than half of the world's time.

**If Zenith can't find Factorio,** set its folder in **Settings → Factorio install**.

**If a save isn't in the list,** copy it into Zenith's `saves` folder (see below). Zenith looks there and in Factorio's usual saves folder, which the zip version of Factorio doesn't use.

**To update,** press **Update** in the launcher, or unzip the new version and run it. Your settings and Zenith saves are kept separately in your user folder. The launcher also brings your own model packs and add-ons along. If you unzip by hand, copy the model packs (`models`) and add-ons (`addons`) you added yourself from the old folder to the new one. The **Cozy**, **Grim Industrial** and **Cell Shaded** looks no longer come with the download. If you use one of them, get its zip again ([Mods, model packs and add-ons](#mods-model-packs-and-add-ons) says where) and put it in place **before you first start the new version**: its look stays on. Added later, switch it on in Add-ons. On macOS, choosing **Replace** in Finder for the Zenith folder deletes its `addons` folder and the model packs you added: copy those somewhere else first.

**Zenith's user folder** is `%APPDATA%\Godot\app_userdata\Zenith` on Windows and `~/.local/share/godot/app_userdata/Zenith` on Linux. New worlds are in the folder `Zenith` inside Factorio's saves folder, so Factorio lists them too (directly in Factorio's saves folder while there are worlds you haven't combined). Worlds made with Zenith 0.3.3 or older are in the user folder's `saves` folder, until you combine them. Backups are in `save-backups`.

**Combining your worlds.** If you have worlds in Zenith's own folder, Zenith asks once whether to combine them with Factorio's. **Combine** moves them into a folder `Zenith` inside Factorio's saves folder, so Factorio lists them too. Close Factorio first. **I'll do it myself** leaves everything as it is and shows both folders. You can play your worlds either way, and combine later in **Settings → Factorio → Zenith's own worlds**.

- Nothing is overwritten or deleted. A world that can't be moved stays where it is, still in the list, and Zenith says why: its name is taken there, for example.
- If Factorio's saves are on another drive, the worlds are copied and compared. The old files stay in Zenith's folder under `Zenith moved these to Factorio`; Zenith doesn't use them any more, and you can delete them.
- If Zenith or the PC stops in the middle, start Zenith again: it looks where each world is and finishes it.
- To move them back, close Zenith and Factorio and move the .zip files back to Zenith's `saves` folder.
- Going back to Zenith 0.3.3: your worlds are under Factorio's saves there, in the folder `Zenith`. It plays copies of them.

**To remove Zenith,** delete the folder you unzipped. Delete the user folder too if you don't want your settings and Zenith saves any more.

## Controls

Zenith uses Factorio's normal keys, including any you changed in Factorio. See and change every key in **Settings → Controls**, or show the full list in game with **Settings → Interface → Show mouse and keyboard control hints**. F1, F2 and F3 open your logistics, character and crafting, as in Factorio; you can bind keys for Zenith's help and Factoriopedia.

| Key | What it does |
|---|---|
| **W A S D** | Move |
| **Left click** | Build, or open a machine |
| **Right click** (hold) | Mine |
| **E** | Inventory and crafting |
| **R** | Rotate |
| **H** / **V** | Flip what you are about to build or paste |
| **Q** | Pick what is under the mouse (buildings, tiles, ore, items on the ground), or empty your hand |
| **F** | Pick up items |
| **Space** | Shoot |
| **Enter** | Get in or out of a vehicle |
| **T** | Research |
| **M** or **Tab** | Map |
| **`** or **/** | Chat and console |
| **Esc** | Menu; a game you play alone pauses |
| **Alt** | Show recipes and other details on buildings |

### Camera

| Key | What it does |
|---|---|
| **Mouse wheel** | Zoom. Keep scrolling out to open the map |
| **Middle mouse** (drag) | Turn and tilt the camera |
| **,** and **.** | Turn the camera 90° |
| **F5** | First person |
| **F6** | Orthographic view from Factorio's own 2D angle; stays on until F6 again |
| **Ctrl+F9** | Switch to the same game in Factorio's window, and back |

## Settings worth knowing

- **Graphics → Recommended:** tests your PC for a few seconds in game and picks a preset. Start here.
- **Graphics → Look:** changes the overall style. **Zenith** adds richer lighting and effects. **Factorio** stays closer to the original game.
- **Graphics → View distance** and **Distant horizon:** how far you can see. Lower these first if the game runs slowly.
- **Graphics → Hold the game at 60 UPS:** keeps big factories running at full speed. Leave it on.
- **Factorio install → Facts about your worlds:** Zenith notes how long each world was played, its planets, research and mods in a small file on your PC, for a launcher to show. Nothing is sent anywhere. You can switch it off.
- **Interface → Pause the game while the menu is open:** as in Factorio, a game you play alone stands still while the Esc menu is open. Untick it and the factory runs on behind the menu.

## Your own factory behind the main menu

1. In a game, frame the view you like, then choose **Esc → Use this view as the menu backdrop**. Zenith records about 8 seconds of it: belts, robots, trains, shots, asteroids and the rest. Your character is left out.
2. **Menu backdrop**, on the main menu and in the Esc menu, lists your recordings and the two built-in ones.
3. The camera goes slowly round the view. Untick **Turn the camera slowly round the view** there and it only sways a little.
4. You hear what the backdrop shows, more quietly than in a game and without music. Untick **Play the backdrop's sounds** for a silent menu; **Settings → Sound** sets the volumes. The sounds come from your own Factorio, so without it the menu is silent.

Items in the backdrop look as they do next to you in a game, however high the camera stands: their models, or their pictures where they have none. With **Settings → Graphics → Geometry detail** on **Balanced** or **Light**, items towards the edges of the picture show their pictures.

Recordings from older versions still play. Record the view again to get its weapons and passing asteroids.

## Facts about your worlds

- **Save from Zenith before opening a world without it, or with an older Zenith:** that gives your character and what it carries back to you. A world saved another way (an autosave, say) opens in plain Factorio with you empty-handed, and your things on a character that belongs to nobody.
- **Going back to Zenith 0.3.3** drops what 0.3.4 had noted about the world: queued plans, a second player's quickbar and clipboard and who played which character, and a name label can stay stuck over a character.
- **Removing the Zenith Bridge mod** deletes all it kept, clipboard history included, and leaves any character that was waiting for its player standing in the world.

## Play with friends

1. Choose **Multiplayer → Host new game** or **Host saved game**.
2. Friends join from normal Factorio with **Multiplayer → Connect to address**, using your PC's address and the port shown (normally `34197`).
3. Friends need the same mods as you, including **Zenith Bridge**. Factorio offers to download missing mods when they join. Zenith Bridge is on [Factorio's mod portal](https://mods.factorio.com/mod/factorio-3d-bridge). If they can't get your version there, give them the `mod/factorio-3d-bridge` folder from your Zenith folder to put in their Factorio `mods` folder.
4. If they can't connect, allow Factorio (or the port) through your firewall.
5. For friends outside your home, **set a password** when you host, then forward that one port (UDP) on your router. Without a password anybody who finds the port can join, under any name. If you run a Factorio server yourself, also turn on its account check (`require_user_verification` in `server-settings.json`); a world hosted from Zenith doesn't check accounts yet. Or use a VPN such as Tailscale, then no port has to be opened. Never forward any other Zenith port.

**Connect to address** in Zenith is something else: it joins a Factorio server that runs [Zenith's relay](https://github.com/Zenith-3D-Team/Zenith/blob/main/docs/RUNNING.md#server-on-another-pc). It works on the same computer, in your home network and over a VPN. For another PC, start the relay with `--lan` (over a VPN such as Tailscale, `--lan --allow lan,100.64.0.0/10`): it then asks for a password, which it makes on its first start (`server/data/relay-password.txt` beside the relay), and Zenith asks you for it. It isn't encrypted, so don't use it over the internet; Zenith warns you when an address is on the internet.

## Mods, model packs and add-ons

All three are on the main menu.

- **Mods** are normal Factorio mods. Turn them on in **Mods**, or tick **Sync mods with save** when you load a game. If a mod has its own window, press **Ctrl+F9** to use it in Factorio.
- **Model packs** change how buildings and items look. To add one, open **Model packs → Open folder** and put the `.zip` there.
- **Add-ons** add extras such as weather and camera tools. The download has Cinematic shaders, Immersive Enemies, Immersive Weather, the Cinematic camera and Terrain Elevation switched on, and Tooltips switched off. Ones you add yourself stay off until you turn them on. Add-ons are programs that run with your permissions, so only use ones you trust.
- **Cozy Look**, **Grim Industrial** and **Cell Shaded** are looks that aren't in the download. Get them in the launcher (**Add-ons → Official**), or download their zips from [Cozy Look](https://github.com/Zenith-3D-Team/Zenith-Cozy-Shaders/releases/latest), [Grim Industrial](https://github.com/Zenith-3D-Team/Zenith-Grim-Industrial/releases/latest) and [Cell Shaded shaders](https://github.com/Zenith-3D-Team/Zenith-Cell-Shaded-Shaders/releases/latest) and put them, still zipped, in the `addons` folder in Zenith's user folder. Restart Zenith and switch the add-on on in **Add-ons**: its look shows at once, and switching it off brings back the look you had. If the look doesn't show after an update from 0.3.3, switch the add-on off and on once. Coming from 0.3.3, the one of these three whose look you picked in **Settings → Graphics → Look** comes along and stays on; if you had another without using its look, get it again as above.

## If something goes wrong

| Problem | What to try |
|---|---|
| Flat ground, missing icons or no sound | Set your Factorio folder in **Settings → Factorio install**. |
| Slow or stuttering | Use **Settings → Graphics → Recommended**, then lower **View distance** and **Distant horizon**. |
| The game won't start | Read the message on screen, and close any other copies of Zenith. |
| Black screen or crash at start (Windows) | Make a shortcut to `Zenith.exe`, add ` --rendering-driver vulkan` to the end of its **Target**, and start it from there. If that helps, set **Settings → Graphics → Renderer** to **Vulkan** and restart. |
| Belts look wrong | Close Zenith and start it with **Zenith (belt v1)**, next to the program. |

Still stuck? See [Troubleshooting](https://github.com/Zenith-3D-Team/Zenith/blob/main/docs/TROUBLESHOOTING.md), or choose **Report a bug** on the main menu. It packs copies of your recent logs into a zip and opens the bug report page. Passwords, your user name, your computer's name and public internet addresses are taken out of the copies; players' names stay. Anything that can't be cleaned is left out, and Zenith says so.

## Optional: NVIDIA DLSS

DLSS can raise the frame rate on NVIDIA RTX cards on Windows. It needs three files from NVIDIA. They are not included, so you add them yourself.

**With the launcher:** in the launcher's **Settings**, press **Get DLSS** and let your browser download NVIDIA's zip (276 MB). Then press **Find** and choose it. The launcher puts the files in place and asks whether to use DLSS. Press **Turn on DLSS**, and it is on from the next start. The same place turns it off again.

**By hand:**

1. Download `streamline-sdk-v2.14.16.zip` (276 MB) from [NVIDIA's Streamline page](https://github.com/NVIDIA-RTX/Streamline/releases/tag/v2.14.16), under **Assets**.
2. From the folder `bin\x64` in that zip, copy `sl.common.dll`, `sl.dlss.dll` and `nvngx_dlss.dll` into the `vendor\nvidia` folder next to `Zenith.exe`. If the launcher installed Zenith, **Versions → Open folder** opens the folder with `Zenith.exe`.
3. Start Zenith and choose **Settings → Graphics → Upscaling → NVIDIA DLSS**. The **Renderer** must be **Direct3D 12**, which is the default.

Zenith and the launcher ask before they turn DLSS on, because NVIDIA's driver then runs its own updater, which may connect to NVIDIA. To undo this, press **Withdraw** under **Upscaling**, or **Turn off DLSS** in the launcher.

The first time DLSS starts, the picture can stand still for up to a minute while NVIDIA's driver gets it ready.

If you added `nvngx_dlss.dll` for Zenith 0.3.3, add the other two files as well. If the entry stays grey, hold the mouse over it: it names the file that is missing or doesn't fit.

## More detail

- [Running Zenith](https://github.com/Zenith-3D-Team/Zenith/blob/main/docs/RUNNING.md): every option, [playing alongside your own Factorio window](https://github.com/Zenith-3D-Team/Zenith/blob/main/docs/RUNNING.md#single-player-hybrid-mode), and [a server on another PC](https://github.com/Zenith-3D-Team/Zenith/blob/main/docs/RUNNING.md#server-on-another-pc)
- [Making add-ons](ADDONS.md)
- [Making models](MODELLERS.md), and the full [model pack standard](MODEL-PACK-STANDARD.md)

Zenith is an unofficial fan project, not made, endorsed or supported by Wube Software. Factorio is theirs. Zenith is not sponsored or endorsed by NVIDIA; NVIDIA and DLSS are NVIDIA's trademarks.
