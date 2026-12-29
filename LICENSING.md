# Licensing

Zenith is free software: you can redistribute it and/or modify it under the terms of the GNU
General Public License, version 3 ([LICENSE](LICENSE)). It comes with no warranty.

Copyright (c) 2026 Zenith contributors

Zenith 0.1.0 was released under the MIT licence, and that release stays MIT. From 0.1.1 on,
Zenith is GPL-3.0.

## What the GPL covers

Zenith's own code, scripts, shaders, docs and the models its tools generate: the bridge mod, the
client, the server scripts and the tools. If you share a modified version of Zenith, you share
its source under the GPL too.

The starter pack for modellers, `model-packs/starter/`, is CC0 1.0: copy its models into your own pack
under any terms you like.

## Add-on exception

Additional permission under GNU GPL version 3 section 7:

As a special exception, the copyright holders of Zenith give you permission to write, use and
distribute add-ons for Zenith under terms of your choice. An add-on here is a folder or zip with
an `addon.json` that Zenith's add-on loader loads, and that works with Zenith only through the
add-on API (`client/scripts/addons/`, described in [docs/ADDONS.md](docs/ADDONS.md)). This
permission doesn't cover add-ons that contain code copied from Zenith, or modified versions of
Zenith itself, which stay under the GPL.

## Vendor upscaler exception

Additional permission under GNU GPL version 3 section 7:

As a special exception, the copyright holders of Zenith give you permission to combine Zenith with
the vendor runtime libraries listed below, by loading them at run time through the programming
interfaces their vendors publish, and to convey the result with those libraries in the unmodified
binary form their vendors publish. Those libraries are not covered by the GPL, their source code is
not part of Zenith's Corresponding Source, and they keep their own licences, which are shipped
beside them:

- AMD FSR SDK signed runtime libraries (`amd_fidelityfx_*.dll`), under AMD's FSR SDK licence
  (its `license.md` is shipped beside them in `vendor/amd/`);
- NVIDIA DLSS runtime libraries (`nvngx_*.dll`) and the two parts of NVIDIA Streamline that hold
  NVIDIA's closed-source code (`sl.common.dll`, `sl.dlss.dll`), under NVIDIA's licences. Zenith does
  not ship any of these: you get them from NVIDIA and put them in `vendor/nvidia/` yourself, and this
  permission covers Zenith loading them there.

The one NVIDIA Streamline file the Windows download does ship, `sl.interposer.dll` in
`vendor/nvidia/`, needs no permission: it is Zenith's own build of Streamline's open part, compiled
from NVIDIA's MIT-licensed source (v2.14.16) with Zenith's patches that take out its updater and its
use of NVIDIA's driver library (`tools/dlss/`). None of NVIDIA's closed-source code is linked into it.
Its licence texts are beside it (`license.txt`, `THIRD-PARTY-NOTICES.txt`).

This permission covers those libraries only. Zenith's own code that calls them stays under the GPL,
with its full source. Zenith works without them: delete the `vendor` folder and the matching
Upscaling choices switch off. If you change Zenith you may keep this exception for your version or
remove it.

## Not covered by the GPL

These keep their own terms. They are separate works shipped alongside Zenith:

- **A Windows download's `vendor/` folder:** `vendor/amd/` holds AMD's FSR runtime libraries,
  © Advanced Micro Devices, Inc., closed-source under AMD's licence (its `license.md` is in the
  folder); you may not reverse engineer them or pass them on apart from Zenith. `vendor/nvidia/`
  holds Zenith's build of the open part of NVIDIA Streamline, © NVIDIA Corporation, under the MIT
  licence in its `license.txt`. NVIDIA's own files (`sl.common.dll`, `sl.dlss.dll`, `nvngx_dlss.dll`)
  are there only if you put them there yourself; they are under NVIDIA's licences and never shipped
  by Zenith.
- **`client/assets/branding/`** (Zenith's logo and icon, `client/icon.png`, `client/icon.ico`), and in the launcher
  `launcher/app/assets/branding/`, `logo.png`, `icon.png`, `icon.ico` and `pages/settings.svg`, and the bridge mod's
  `graphics/zenith-gear.png` (also in the mod's own zip):
  © David (Vasillo). Used in Zenith with his permission; see the folder's README.
- **A download's `models/Zenith.zip`**, the Zenith model pack (what is in it:
  [CREDITS.md](CREDITS.md)):
  © David (Vasillo). Used in Zenith with his permission; its `pack.json` and README.txt say so.
- **`client/assets/models/packs/fue5/`**, the FUE5 model pack: models by Hurricane and Nuke
  (FUE5), CC BY-NC-SA 3.0; see its README.
- **`client/assets/models/packs/wube3dp/`**, the Wube3DP model pack: models converted from Wube's
  printable release (listed in
  [client/assets/models/packs/wube3dp/CREDITS.md](client/assets/models/packs/wube3dp/CREDITS.md)),
  under Wube's CC BY-NC 4.0 licence (https://creativecommons.org/licenses/by-nc/4.0/).
- **The Immersive Weather add-on's `sounds/`** (wind, rain and thunder audio clips; the add-on is its own
  repo, [Zenith-Immersive-Weather](https://github.com/Zenith-3D-Team/Zenith-Immersive-Weather), and in the downloads as `addons/immersive-weather_<version>.zip`):
  from *Weather Elements* by Helton Yan (https://heltonyan.itch.io/weatherelements), CC BY 4.0;
  see that repo's [CREDITS.md](https://github.com/Zenith-3D-Team/Zenith-Immersive-Weather/blob/main/CREDITS.md).
- **Factorio** itself and its graphics, sounds and fonts are © Wube Software and aren't part of
  Zenith: the client reads them from your own Factorio install.

[CREDITS.md](CREDITS.md) has the details and everyone credited.
