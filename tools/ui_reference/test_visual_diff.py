"""Unit and integration tests for visual_diff.py and compare.py --diff."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import compare  # noqa: E402
import visual_diff  # noqa: E402


def _make_ui_panel(width: int = 128, height: int = 128, panel_x: int = 30, panel_y: int = 40) -> Image.Image:
    """Create a crisp synthetic UI panel/button canvas."""
    im = Image.new("RGB", (width, height), (30, 30, 34))
    draw = ImageDraw.Draw(im)
    # Outer background grid lines for non-trivial luminance structure
    for gx in range(0, width, 16):
        draw.line([(gx, 0), (gx, height - 1)], fill=(40, 40, 46), width=1)
    for gy in range(0, height, 16):
        draw.line([(0, gy), (width - 1, gy)], fill=(40, 40, 46), width=1)
    # Crisp UI panel + button
    x0, y0, x1, y1 = panel_x, panel_y, panel_x + 48 - 1, panel_y + 24 - 1
    draw.rectangle([x0, y0, x1, y1], fill=(86, 88, 96), outline=(225, 175, 95), width=2)
    draw.rectangle([x0 + 6, y0 + 6, x1 - 6, y1 - 6], fill=(210, 130, 45), outline=(255, 220, 140), width=1)
    return im


def _run_cli(script: Path, args: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(script), *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )


class TestVisualDiff(unittest.TestCase):
    def test_identical_images_pass(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            ref = tmp_dir / "panel.png"
            cand = tmp_dir / "panel_cand.png"
            hm = tmp_dir / "panel_diff.png"
            json_out = tmp_dir / "report.json"

            _make_ui_panel().save(ref)
            _make_ui_panel().save(cand)

            proc = _run_cli(
                HERE / "visual_diff.py",
                ["--ref", str(ref), "--cand", str(cand), "--heatmap-out", str(hm), "--json-out", str(json_out), "--json"],
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            payload = json.loads(proc.stdout)
            self.assertEqual(payload["status"], "PASS")
            res = payload["results"][0]
            self.assertAlmostEqual(res["ssim"], 1.0, places=12)
            self.assertEqual(res["diff_pixels"], 0)
            self.assertEqual(res["diff_pct"], 0.0)
            self.assertEqual(res["max_channel_delta"], 0)
            self.assertEqual(res["rmse"], 0.0)
            self.assertIsNone(res["diff_bbox"])
            self.assertTrue(hm.is_file())
            self.assertTrue(json_out.is_file())

    def test_10px_alignment_defect_fails_with_bbox_and_heatmap(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            ref = tmp_dir / "button.png"
            cand = tmp_dir / "button_cand.png"
            hm = tmp_dir / "button_diff.png"

            _make_ui_panel(panel_x=30, panel_y=40).save(ref)
            _make_ui_panel(panel_x=40, panel_y=40).save(cand)

            proc = _run_cli(
                HERE / "visual_diff.py",
                ["--ref", str(ref), "--cand", str(cand), "--heatmap-out", str(hm), "--json"],
            )
            self.assertEqual(proc.returncode, 1, proc.stderr)
            payload = json.loads(proc.stdout)
            self.assertEqual(payload["status"], "REGRESSION_FAIL")
            res = payload["results"][0]
            self.assertEqual(res["status"], "REGRESSION_FAIL")
            self.assertLess(res["ssim"], 0.995)
            self.assertGreater(res["diff_pixels"], 0)
            self.assertEqual(res["diff_bbox"], [30, 40, 88, 64])

            self.assertTrue(hm.is_file())
            self.assertGreater(hm.stat().st_size, 0)
            with Image.open(hm) as hm_im:
                self.assertEqual(hm_im.size, (128, 128))
                hm_arr = np.asarray(hm_im.convert("RGB"))
                # Differing pixels are highlighted in bright magenta/red (R=255)
                self.assertTrue(bool((hm_arr[:, :, 0] == 255).any()))

    def test_masked_regions_ignore_inside_fail_outside(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            ref = tmp_dir / "hud.png"
            cand_inside = tmp_dir / "hud_inside.png"
            cand_outside = tmp_dir / "hud_outside.png"
            masks_file = tmp_dir / "masks.json"
            hm_inside = tmp_dir / "hm_inside.png"

            base_im = _make_ui_panel()
            base_im.save(ref)

            inside_im = base_im.copy()
            ImageDraw.Draw(inside_im).rectangle([80, 16, 112, 48], fill=(255, 0, 0))
            inside_im.save(cand_inside)

            outside_im = base_im.copy()
            ImageDraw.Draw(outside_im).rectangle([8, 80, 28, 100], fill=(0, 255, 0))
            outside_im.save(cand_outside)

            masks_file.write_text(
                json.dumps(
                    {
                        "global": {"ignore_rects": [[0, 0, 8, 8]]},
                        "hud": {"ignore_rects": [[80, 16, 33, 33]]},
                    }
                ),
                encoding="utf-8",
            )

            pass_proc = _run_cli(
                HERE / "visual_diff.py",
                [
                    "--ref",
                    str(ref),
                    "--cand",
                    str(cand_inside),
                    "--masks",
                    str(masks_file),
                    "--heatmap-out",
                    str(hm_inside),
                    "--json",
                ],
            )
            self.assertEqual(pass_proc.returncode, 0, pass_proc.stderr)
            pass_payload = json.loads(pass_proc.stdout)
            self.assertEqual(pass_payload["status"], "PASS")
            pass_res = pass_payload["results"][0]
            self.assertEqual(pass_res["diff_pixels"], 0)
            self.assertAlmostEqual(pass_res["ssim"], 1.0, places=12)
            self.assertGreater(pass_res["masked_pixels"], 0)

            # Verify cyan border drawn around ignored region on heatmap
            with Image.open(hm_inside) as hm_im:
                hm_arr = np.asarray(hm_im.convert("RGB"))
                cyan_px = (hm_arr[:, :, 0] == 0) & (hm_arr[:, :, 1] == 255) & (hm_arr[:, :, 2] == 255)
                self.assertTrue(bool(cyan_px.any()))

            fail_proc = _run_cli(
                HERE / "visual_diff.py",
                ["--ref", str(ref), "--cand", str(cand_outside), "--masks", str(masks_file), "--json"],
            )
            self.assertEqual(fail_proc.returncode, 1, fail_proc.stderr)
            fail_payload = json.loads(fail_proc.stdout)
            self.assertEqual(fail_payload["status"], "REGRESSION_FAIL")
            self.assertGreater(fail_payload["results"][0]["diff_pixels"], 0)

    def test_roi_rects_restrict_evaluation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            ref = tmp_dir / "viewport.png"
            cand = tmp_dir / "viewport_cand.png"
            masks_file = tmp_dir / "masks.json"

            base_im = _make_ui_panel(panel_x=16, panel_y=16)
            base_im.save(ref)
            cand_im = base_im.copy()
            # Defect outside ROI [0, 0, 64, 64]
            ImageDraw.Draw(cand_im).rectangle([80, 80, 110, 110], fill=(255, 255, 255))
            cand_im.save(cand)

            masks_file.write_text(
                json.dumps({"viewport": {"roi_rects": [[0, 0, 64, 64]]}}),
                encoding="utf-8",
            )
            proc = _run_cli(
                HERE / "visual_diff.py",
                ["--ref", str(ref), "--cand", str(cand), "--masks", str(masks_file), "--json"],
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            res = json.loads(proc.stdout)["results"][0]
            self.assertEqual(res["evaluated_pixels"], 64 * 64)
            self.assertEqual(res["diff_pixels"], 0)

    def test_documented_threshold_override_requires_reason(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            ref = tmp_dir / "shader.png"
            cand = tmp_dir / "shader_cand.png"
            with_reason = tmp_dir / "thresh_ok.json"
            no_reason = tmp_dir / "thresh_bad.json"
            blank_reason = tmp_dir / "thresh_blank.json"

            base_im = _make_ui_panel()
            base_im.save(ref)
            cand_im = base_im.copy()
            ImageDraw.Draw(cand_im).rectangle([10, 10, 18, 18], fill=(180, 180, 200))
            cand_im.save(cand)

            # Default fails
            default_proc = _run_cli(
                HERE / "visual_diff.py",
                ["--ref", str(ref), "--cand", str(cand), "--json"],
            )
            self.assertEqual(default_proc.returncode, 1)

            # Loosened override WITH reason -> PASS
            with_reason.write_text(
                json.dumps(
                    {
                        "defaults": {"min_ssim": 0.995, "max_diff_pct": 0.25, "pixel_tol": 2},
                        "overrides": {
                            "shader": {
                                "min_ssim": 0.95,
                                "max_diff_pct": 1.0,
                                "reason": "Expected TAA shimmer on test patch",
                            }
                        },
                    }
                ),
                encoding="utf-8",
            )
            ok_proc = _run_cli(
                HERE / "visual_diff.py",
                ["--ref", str(ref), "--cand", str(cand), "--thresholds", str(with_reason), "--json"],
            )
            self.assertEqual(ok_proc.returncode, 0, ok_proc.stderr)
            ok_payload = json.loads(ok_proc.stdout)
            self.assertEqual(ok_payload["status"], "PASS")
            self.assertEqual(
                ok_payload["results"][0]["thresholds_used"]["reason"],
                "Expected TAA shimmer on test patch",
            )

            # Loosened override WITHOUT reason -> exit 2 INVALID
            no_reason.write_text(
                json.dumps({"overrides": {"shader": {"min_ssim": 0.95, "max_diff_pct": 1.0}}}),
                encoding="utf-8",
            )
            bad_proc = _run_cli(
                HERE / "visual_diff.py",
                ["--ref", str(ref), "--cand", str(cand), "--thresholds", str(no_reason), "--json"],
            )
            self.assertEqual(bad_proc.returncode, 2)
            bad_payload = json.loads(bad_proc.stdout)
            self.assertEqual(bad_payload["status"], "INVALID")
            self.assertIn("reason", bad_payload["errors"][0])

            # Whitespace-only reason -> exit 2 INVALID
            blank_reason.write_text(
                json.dumps({"overrides": {"shader": {"pixel_tol": 5, "reason": "   "}}}),
                encoding="utf-8",
            )
            blank_proc = _run_cli(
                HERE / "visual_diff.py",
                ["--ref", str(ref), "--cand", str(cand), "--thresholds", str(blank_reason), "--json"],
            )
            self.assertEqual(blank_proc.returncode, 2)

    def test_immutable_manifest_detects_1px_tamper_and_missing(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            ref_dir = tmp_dir / "ref"
            cand_dir = tmp_dir / "cand"
            ref_dir.mkdir()
            cand_dir.mkdir()
            manifest = tmp_dir / "manifest.json"

            im = _make_ui_panel()
            im.save(ref_dir / "panel.png")
            im.save(cand_dir / "panel.png")

            write_proc = _run_cli(
                HERE / "visual_diff.py",
                ["--ref-dir", str(ref_dir), "--write-manifest", str(manifest)],
            )
            self.assertEqual(write_proc.returncode, 0, write_proc.stderr)
            self.assertTrue(manifest.is_file())

            clean_proc = _run_cli(
                HERE / "visual_diff.py",
                [
                    "--ref-dir",
                    str(ref_dir),
                    "--cand-dir",
                    str(cand_dir),
                    "--verify-manifest",
                    str(manifest),
                    "--json",
                ],
            )
            self.assertEqual(clean_proc.returncode, 0, clean_proc.stderr)
            self.assertEqual(json.loads(clean_proc.stdout)["status"], "PASS")

            # Tamper 1 pixel by +1 in reference PNG
            arr = np.asarray(im, dtype=np.uint8).copy()
            arr[0, 0, 0] = (int(arr[0, 0, 0]) + 1) % 256
            Image.fromarray(arr, mode="RGB").save(ref_dir / "panel.png")

            tamper_proc = _run_cli(
                HERE / "visual_diff.py",
                [
                    "--ref-dir",
                    str(ref_dir),
                    "--cand-dir",
                    str(cand_dir),
                    "--verify-manifest",
                    str(manifest),
                    "--json",
                ],
            )
            self.assertEqual(tamper_proc.returncode, 2, tamper_proc.stderr)
            tamper_payload = json.loads(tamper_proc.stdout)
            self.assertEqual(tamper_payload["status"], "BASELINE_TAMPERED")

            # Missing reference PNG
            (ref_dir / "panel.png").unlink()
            missing_proc = _run_cli(
                HERE / "visual_diff.py",
                [
                    "--ref-dir",
                    str(ref_dir),
                    "--cand-dir",
                    str(cand_dir),
                    "--verify-manifest",
                    str(manifest),
                    "--json",
                ],
            )
            self.assertEqual(missing_proc.returncode, 2)
            self.assertEqual(json.loads(missing_proc.stdout)["status"], "BASELINE_TAMPERED")

    def test_invalid_inputs_and_safety_guard(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            ref = tmp_dir / "ref.png"
            small = tmp_dir / "small.png"
            corrupt = tmp_dir / "corrupt.png"
            missing = tmp_dir / "missing.png"

            _make_ui_panel(128, 128).save(ref)
            _make_ui_panel(128, 100).save(small)
            corrupt.write_bytes(b"not-a-valid-png")

            for bad_cand in (small, corrupt, missing):
                proc = _run_cli(
                    HERE / "visual_diff.py",
                    ["--ref", str(ref), "--cand", str(bad_cand), "--json"],
                )
                self.assertEqual(proc.returncode, 2, f"Expected exit 2 for {bad_cand.name}")
                payload = json.loads(proc.stdout)
                self.assertEqual(payload["status"], "INVALID")
                self.assertNotIn("Traceback", proc.stderr)

            # Safety guard: refuse writing heatmap or json-out inside tracked repo outside art-src/
            # Test across PYTHONHASHSEED values to prevent set-order nondeterminism in worktrees.
            unsafe_out = HERE / "_unsafe_should_not_exist.png"
            unsafe_json = HERE / "_unsafe_should_not_exist.json"
            for f in (unsafe_out, unsafe_json):
                if f.exists():
                    f.unlink()
            for seed in ("0", "8", "9"):
                env = dict(os.environ, PYTHONHASHSEED=seed)
                guard_proc = subprocess.run(
                    [sys.executable, str(HERE / "visual_diff.py"),
                     "--ref", str(ref), "--cand", str(ref),
                     "--heatmap-out", str(unsafe_out), "--json"],
                    capture_output=True, text=True, check=False, env=env,
                )
                self.assertEqual(guard_proc.returncode, 2, f"seed={seed}: {guard_proc.stdout}")
                self.assertEqual(json.loads(guard_proc.stdout)["status"], "INVALID")
                self.assertFalse(unsafe_out.exists())

            json_guard = _run_cli(
                HERE / "visual_diff.py",
                ["--ref", str(ref), "--cand", str(ref), "--json-out", str(unsafe_json), "--json"],
            )
            self.assertEqual(json_guard.returncode, 2)
            self.assertEqual(json.loads(json_guard.stdout)["status"], "INVALID")
            self.assertFalse(unsafe_json.exists())

    def test_rgba_alpha_difference_is_detected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            ref = tmp_dir / "opaque.png"
            cand = tmp_dir / "transparent.png"
            Image.new("RGBA", (32, 32), (100, 150, 200, 255)).save(ref)
            Image.new("RGBA", (32, 32), (100, 150, 200, 0)).save(cand)
            proc = _run_cli(HERE / "visual_diff.py", ["--ref", str(ref), "--cand", str(cand), "--json"])
            self.assertEqual(proc.returncode, 1)
            payload = json.loads(proc.stdout)
            self.assertEqual(payload["status"], "REGRESSION_FAIL")
            self.assertEqual(payload["results"][0]["max_channel_delta"], 255)
            self.assertEqual(payload["results"][0]["diff_pixels"], 32 * 32)

    def test_deterministic_repeatability_and_numpy_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            ref = tmp_dir / "det.png"
            cand = tmp_dir / "det_cand.png"
            _make_ui_panel(panel_x=30, panel_y=40).save(ref)
            _make_ui_panel(panel_x=34, panel_y=42).save(cand)

            p1 = _run_cli(HERE / "visual_diff.py", ["--ref", str(ref), "--cand", str(cand), "--json"])
            p2 = _run_cli(HERE / "visual_diff.py", ["--ref", str(ref), "--cand", str(cand), "--json"])
            self.assertEqual(p1.returncode, p2.returncode)
            self.assertEqual(json.loads(p1.stdout), json.loads(p2.stdout))

            # Verify NumPy separable fallback matches SciPy Gaussian SSIM closely
            r_arr = np.asarray(Image.open(ref).convert("RGB"))
            c_arr = np.asarray(Image.open(cand).convert("RGB"))
            mask = np.ones((128, 128), dtype=bool)
            ssim_scipy = visual_diff.compute_masked_ssim(r_arr, c_arr, mask, force_numpy=False)
            ssim_numpy = visual_diff.compute_masked_ssim(r_arr, c_arr, mask, force_numpy=True)
            self.assertAlmostEqual(ssim_scipy, ssim_numpy, places=11)

    def test_compare_py_diff_end_to_end(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            ref_dir = tmp_dir / "ref"
            ours_dir = tmp_dir / "ours"
            hm_dir = tmp_dir / "diffs"
            out_html = tmp_dir / "index.html"
            json_out = tmp_dir / "diff.json"
            manifest = tmp_dir / "baseline.json"
            ref_dir.mkdir()
            ours_dir.mkdir()

            _make_ui_panel(panel_x=30, panel_y=40).save(ref_dir / "clean.png")
            _make_ui_panel(panel_x=30, panel_y=40).save(ours_dir / "clean.png")

            # Clean run -> exit 0
            clean_proc = _run_cli(
                HERE / "compare.py",
                [
                    "--diff",
                    "--ref-dir",
                    str(ref_dir),
                    "--ours-dir",
                    str(ours_dir),
                    "--out-html",
                    str(out_html),
                    "--heatmaps-dir",
                    str(hm_dir),
                    "--json-out",
                    str(json_out),
                    "--strict-exit",
                ],
            )
            self.assertEqual(clean_proc.returncode, 0, clean_proc.stderr)
            self.assertTrue(out_html.is_file())
            self.assertTrue(json_out.is_file())
            clean_json = json.loads(json_out.read_text(encoding="utf-8"))
            self.assertEqual(clean_json["status"], "PASS")
            clean_html = out_html.read_text(encoding="utf-8")
            self.assertIn("badge pass", clean_html)
            self.assertIn("SSIM 1.0000", clean_html)
            self.assertIn("data:image/png;base64,", clean_html)

            # Add shifted defect pair -> exit 1 + both PASS and FAIL badges in HTML
            _make_ui_panel(panel_x=30, panel_y=40).save(ref_dir / "shifted.png")
            _make_ui_panel(panel_x=40, panel_y=40).save(ours_dir / "shifted.png")

            # Write manifest for clean baseline check, then test defect exit 1
            man_proc = _run_cli(
                HERE / "visual_diff.py",
                ["--ref-dir", str(ref_dir), "--write-manifest", str(manifest)],
            )
            self.assertEqual(man_proc.returncode, 0, man_proc.stderr)

            fail_proc = _run_cli(
                HERE / "compare.py",
                [
                    "--diff",
                    "--ref-dir",
                    str(ref_dir),
                    "--ours-dir",
                    str(ours_dir),
                    "--out-html",
                    str(out_html),
                    "--heatmaps-dir",
                    str(hm_dir),
                    "--baseline-manifest",
                    str(manifest),
                    "--json-out",
                    str(json_out),
                    "--strict-exit",
                ],
            )
            self.assertEqual(fail_proc.returncode, 1, fail_proc.stderr)
            fail_json = json.loads(json_out.read_text(encoding="utf-8"))
            self.assertEqual(fail_json["status"], "REGRESSION_FAIL")
            fail_html = out_html.read_text(encoding="utf-8")
            self.assertIn("badge pass", fail_html)
            self.assertIn("badge fail", fail_html)
            self.assertIn("shifted_diff.png", str(list(hm_dir.glob("*.png"))))

            # Tamper reference -> compare.py --strict-exit exits 2
            arr = np.asarray(Image.open(ref_dir / "clean.png").convert("RGB"), dtype=np.uint8).copy()
            arr[5, 5, 1] = (int(arr[5, 5, 1]) + 3) % 256
            Image.fromarray(arr, mode="RGB").save(ref_dir / "clean.png")

            tamper_proc = _run_cli(
                HERE / "compare.py",
                [
                    "--diff",
                    "--ref-dir",
                    str(ref_dir),
                    "--ours-dir",
                    str(ours_dir),
                    "--out-html",
                    str(out_html),
                    "--heatmaps-dir",
                    str(hm_dir),
                    "--baseline-manifest",
                    str(manifest),
                    "--json-out",
                    str(json_out),
                    "--strict-exit",
                ],
            )
            self.assertEqual(tamper_proc.returncode, 2, tamper_proc.stderr)
            self.assertEqual(json.loads(json_out.read_text(encoding="utf-8"))["status"], "BASELINE_TAMPERED")

            # Verify compare.py without --diff stays 2-column (backward-compatible)
            no_diff_html = tmp_dir / "plain.html"
            plain_proc = _run_cli(
                HERE / "compare.py",
                [
                    "--ref-dir",
                    str(ref_dir),
                    "--ours-dir",
                    str(ours_dir),
                    "--out-html",
                    str(no_diff_html),
                ],
            )
            self.assertEqual(plain_proc.returncode, 0, plain_proc.stderr)
            plain_text = no_diff_html.read_text(encoding="utf-8")
            self.assertNotIn("has-diff", plain_text)
            self.assertNotIn("diff-summary", plain_text)

    def test_localized_regression_hidden_by_global_averaging_and_alpha_heatmap(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            td = Path(tmp)
            # 1024x1024 image where a 16x16 defect is 0.024% globally (global SSIM ~0.9997)
            ref = Image.new("RGB", (1024, 1024), (30, 30, 34))
            cand_local = ref.copy()
            ImageDraw.Draw(cand_local).rectangle([500, 500, 515, 515], fill=(255, 0, 0))
            rp, cp = td / "big_ref.png", td / "big_cand.png"
            ref.save(rp)
            cand_local.save(cp)
            r_local = visual_diff.compare_pair("local_1024", rp, cp, visual_diff.ThresholdConfig(), {})
            self.assertEqual(r_local["status"], "REGRESSION_FAIL")
            self.assertGreater(r_local["ssim"], 0.999)
            self.assertLess(r_local["diff_pct"], 0.05)
            self.assertGreaterEqual(r_local["local_max_diff_pct"], 20.0)
            self.assertTrue(any("localized" in m for m in r_local["failure_reasons"]))

            # 1024x1024 RGBA image with 16x16 pure-alpha hole (identical RGB matching bg=(18,18,18))
            ref_a = Image.new("RGBA", (1024, 1024), (18, 18, 18, 255))
            cand_a = ref_a.copy()
            ImageDraw.Draw(cand_a).rectangle([200, 200, 215, 215], fill=(18, 18, 18, 0))
            rap, cap, hm_a = td / "big_ra.png", td / "big_ca.png", td / "big_a_hm.png"
            ref_a.save(rap)
            cand_a.save(cap)
            r_alpha = visual_diff.compare_pair("alpha_local", rap, cap, visual_diff.ThresholdConfig(), {}, heatmap_path=hm_a)
            self.assertEqual(r_alpha["status"], "REGRESSION_FAIL")
            self.assertEqual(r_alpha["max_channel_delta"], 255)
            self.assertGreaterEqual(r_alpha["local_max_diff_pct"], 20.0)
            # Heatmap must highlight pure-alpha differences with full-intensity red/magenta (G=0)
            with Image.open(hm_a) as hm_im:
                hm_arr = np.asarray(hm_im.convert("RGB"))
                self.assertEqual(int(hm_arr[205, 205, 0]), 255)
                self.assertEqual(int(hm_arr[205, 205, 1]), 0)

            # Large difference -> REGRESSION_FAIL; Dimension mismatch -> INVALID; Missing -> INVALID
            cand_big = Image.new("RGB", (1024, 1024), (240, 240, 240))
            cbp = td / "big_diff.png"
            cand_big.save(cbp)
            self.assertEqual(visual_diff.compare_pair("large_diff", rp, cbp, visual_diff.ThresholdConfig(), {})["status"], "REGRESSION_FAIL")

            cand_dim = Image.new("RGB", (512, 512), (30, 30, 34))
            cdp = td / "dim.png"
            cand_dim.save(cdp)
            self.assertEqual(visual_diff.compare_pair("dim_mismatch", rp, cdp, visual_diff.ThresholdConfig(), {})["status"], "INVALID")
            self.assertEqual(visual_diff.compare_pair("missing", rp, td / "nope.png", visual_diff.ThresholdConfig(), {})["status"], "INVALID")

            # Threshold boundary: pixel delta <= pixel_tol passes, pixel_tol + 1 fails globally when whole image shifted
            ref_small = Image.new("RGB", (64, 64), (100, 100, 100))
            cand_tol_ok = Image.new("RGB", (64, 64), (102, 100, 100))  # delta == 2 == pixel_tol
            cand_tol_bad = Image.new("RGB", (64, 64), (103, 100, 100))  # delta == 3 > pixel_tol
            r_s, c_ok, c_bad = td / "s.png", td / "s_ok.png", td / "s_bad.png"
            ref_small.save(r_s); cand_tol_ok.save(c_ok); cand_tol_bad.save(c_bad)
            self.assertEqual(visual_diff.compare_pair("tol_ok", r_s, c_ok, visual_diff.ThresholdConfig(), {})["status"], "PASS")
            self.assertEqual(visual_diff.compare_pair("tol_bad", r_s, c_bad, visual_diff.ThresholdConfig(), {})["status"], "REGRESSION_FAIL")


if __name__ == "__main__":
    unittest.main(verbosity=2)
