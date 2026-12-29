"""The mod zip carries the licences of what is in it. python3 tools/release/test_build_mod_zip.py"""

import json
import zipfile

import build_mod_zip as b

if __name__ == "__main__":
    b.main()
    info = json.loads((b.MOD / "info.json").read_text())
    folder = f"{info['name']}_{info['version']}"
    with zipfile.ZipFile(b.ROOT / "dist" / f"{folder}.zip") as z:
        names = z.namelist()
    assert f"{folder}/LICENSE" in names and f"{folder}/LOGO-LICENCE.md" in names, names
    print("ok")
