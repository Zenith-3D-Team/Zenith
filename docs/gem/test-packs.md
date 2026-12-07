# Test Profile Zenith-Only Isolation (`gem/test-packs`)

Branch: `gem/test-packs` (cut from `main` at `b8ee944cc`).

## What changed

- **`tools/test_profile.py`**:
  - Added `ENV_EXTRA_PACKS = "ZENITH_TEST_EXTRA_PACKS"` and `ZENITH_ONLY_REL = ("art-src", "test-profile", "models-zenith")`.
  - Added `_ensure_zenith_only_dir(src_zip, dst_dir)` to create `<main checkout>/art-src/test-profile/models-zenith/` and ensure `Zenith.zip` is hard-linked (`os.link`) from the source `Zenith.zip` (falling back to `shutil.copy2` if `os.link` raises `OSError`). Refreshes (unlinks first, then links/copies) when `Zenith.zip` is missing or differs in `st_size` or `st_mtime_ns` (with an `os.path.samefile` fast-path for valid hard links).
  - Updated `resolve()`: when `models_dir()` resolves from `"checkout"` or `"main checkout"` (never `"env"` or `"config"`), `Zenith.zip` exists, additional entries exist in that folder (directories or extra zips/files), and `ZENITH_TEST_EXTRA_PACKS` is not `"1"`, `--models-dir=` points to the isolated `models-zenith/` folder while `--pack-cache=` continues pointing to the shared pack cache (`art-src/test-profile/model-packs` unless overridden). Sorted excluded entry names are stored in `out["models_excluded"]`.
  - Updated `describe(p)` so `p["line"]` explicitly lists excluded packs (`excluded packs: ...`), and updated `record(p)` to include `models_excluded` when present (no folder paths).
  - Kept folders with extra files and no `Zenith.zip` reporting `no Zenith.zip in the models folder` cleanly without creating `models-zenith/`.
  - Kept folders holding only `Zenith.zip` used directly without creating `models-zenith/`.
- **Client `[profile]` line inspection (`client/scripts/debug/run_profile.gd`)**:
  - `run_profile.gd` builds `[profile] packs: ...` directly from `ModelPacks.packs` (the packs discovered in `--models-dir` plus built-in packs). Because `test_profile.py` now passes `--models-dir=<main>/art-src/test-profile/models-zenith` when isolating extra packs, `run_profile.gd` automatically reports only `Zenith` (and built-ins) and excludes the other packs, while `zenith_in_client_log()` and `require_zenith_in_log()` continue parsing `[profile] packs: ...` unchanged. Launcher tools (`check.py`, `render_sync_check.py`, `soak.py`, `walk_bench.py`, etc.) print/record `p["line"]` from `test_profile.py`, which explicitly names `excluded packs: ...`. No change to `run_profile.gd` was needed.
- **Tests**:
  - `tools/test_test_profile.py`: added fake-zip/directory tests in `TemporaryDirectory` covering extra packs in `main/models` and `checkout/models`, `models-zenith/` creation and hard linking, `models_excluded` + `p["line"]` naming, re-linking on source size or mtime change, `os.link` `OSError` fallback to `shutil.copy2` (plus no-op skip when size/mtime match and refresh on size/mtime drift), `ZENITH_TEST_EXTRA_PACKS=1` restoring full folder behaviour, `ZENITH_MODELS_DIR` and `config["models_dir"]` winning unchanged, `Zenith.zip`-only folders skipping `models-zenith/`, and extra-files-without-`Zenith.zip` failing cleanly.
  - `tools/test_tool_profiles.py`: popped `ZENITH_TEST_EXTRA_PACKS` in test setup and added fake-repo checks for `for_tool()` and `record()` with extra packs vs `ZENITH_TEST_EXTRA_PACKS=1`.
- **Docs**:
  - Documented `ZENITH_TEST_EXTRA_PACKS=1` and the `models-zenith/` isolation behaviour in `docs/RUNNING.md` and `docs/SWITCHES.md` (alongside `--models-dir`).

## Switch / Environment Variable

- `ZENITH_TEST_EXTRA_PACKS=1`: keeps today's behaviour (passes the checkout's or main checkout's full `models/` directory with all packs to `--models-dir=`, without creating `art-src/test-profile/models-zenith/`). Explicit `ZENITH_MODELS_DIR` and `art-src/test-profile.json`'s `models_dir` always use their configured folder unchanged.

## Tests Run & Results (headless)

All checks ran headless in the isolated worktree (all `test_test_profile.py` and `test_tool_profiles.py` extra-pack cases used fake files in `tempfile.TemporaryDirectory`, never the real `Zenith.zip` or real `art-src/test-profile/`):

- `python tools/test_test_profile.py` — passed (`all passed`, headless).
- `python tools/test_tool_profiles.py` — passed (`all passed`, headless).
- `python tools/check.py` — 4 of 4 passed (`test_test_profile`, `test_tool_profiles`, `test_check`, `render_sync_check --run`; headless).
- `python tools/check.py --done` — run after final edits (results recorded in the final task report).

## What is left or unsure

- Not verified in a windowed client or with real multi-pack folders in `models/` (all extra-pack isolation tests ran headless against fake files in temporary directories, and `render_sync_check --run` ran headless against the environment's existing `Zenith.zip`).
