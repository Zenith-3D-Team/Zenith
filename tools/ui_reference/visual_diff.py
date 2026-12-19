"""Deterministic visual regression engine for UI, 3D renders, shaders, and animations.

Supports single-pair (--ref / --cand) and batch (--ref-dir / --cand-dir) comparisons
with windowed luminance SSIM, per-channel pixel tolerances, explicit ignore/ROI region
masks, documented threshold overrides, difference heatmaps, and SHA-256 baseline
manifest verification.

Exit codes:
    0  PASS
    1  REGRESSION_FAIL
    2  INVALID / BASELINE_TAMPERED / ERROR
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw

try:
    from scipy.ndimage import gaussian_filter as _scipy_gaussian_filter
except ImportError:  # pragma: no cover
    _scipy_gaussian_filter = None

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent

EXIT_PASS = 0
EXIT_REGRESSION_FAIL = 1
EXIT_INVALID = 2

DEFAULT_MIN_SSIM = 0.995
DEFAULT_MAX_DIFF_PCT = 0.25
DEFAULT_PIXEL_TOL = 2
DEFAULT_MIN_LOCAL_SSIM = 0.95
DEFAULT_MAX_LOCAL_DIFF_PCT = 5.0
LOCAL_WINDOW_SIZE = 32

SSIM_C1 = (0.01 * 255.0) ** 2
SSIM_C2 = (0.03 * 255.0) ** 2
SSIM_SIGMA = 1.5
SSIM_RADIUS = 5

DIFF_SCHEMA = "zenith-visual-diff-v1"
MANIFEST_SCHEMA = "zenith-visual-manifest-v1"

_RESERVED_THRESHOLD_KEYS = {
    "defaults",
    "global",
    "overrides",
    "min_ssim",
    "max_diff_pct",
    "pixel_tol",
}
_RESERVED_MASK_KEYS = {"global", "ignore_rects", "roi_rects"}


@dataclass(frozen=True)
class ThresholdConfig:
    min_ssim: float = DEFAULT_MIN_SSIM
    max_diff_pct: float = DEFAULT_MAX_DIFF_PCT
    pixel_tol: int = DEFAULT_PIXEL_TOL
    reason: str | None = None


@dataclass
class DiffRunReport:
    status: str
    exit_code: int
    defaults: ThresholdConfig
    results: list[dict[str, Any]] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        passed = sum(1 for r in self.results if r["status"] == "PASS")
        failed = sum(1 for r in self.results if r["status"] == "REGRESSION_FAIL")
        invalid = sum(1 for r in self.results if r["status"] == "INVALID")
        tampered = sum(1 for r in self.results if r["status"] == "BASELINE_TAMPERED")
        return {
            "schema": DIFF_SCHEMA,
            "status": self.status,
            "exit_code": self.exit_code,
            "summary": {
                "total": len(self.results),
                "passed": passed,
                "failed": failed,
                "invalid": invalid,
                "tampered": tampered,
            },
            "thresholds": {
                "min_ssim": self.defaults.min_ssim,
                "max_diff_pct": self.defaults.max_diff_pct,
                "pixel_tol": self.defaults.pixel_tol,
            },
            "errors": list(self.errors),
            "results": list(self.results),
        }


def main_checkout() -> Path:
    """Resolve the main checkout even when invoked inside a git worktree."""
    try:
        proc = subprocess.run(
            ["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
            cwd=REPO,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            check=False,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            return Path(proc.stdout.strip()).parent
    except OSError:
        pass
    return REPO


def _temp_roots() -> list[Path]:
    roots = [Path(tempfile.gettempdir()).resolve()]
    for env_key in ("TMPDIR", "TEMP", "TMP"):
        raw = os.environ.get(env_key)
        if raw:
            try:
                roots.append(Path(raw).resolve())
            except OSError:
                pass
    return roots


def check_safe_output_path(path: Path, allow_out_dir: bool = False) -> str | None:
    """Refuse writing outputs inside tracked repo paths outside art-src/ or temp."""
    if allow_out_dir:
        return None
    target = path.resolve()
    for tmp_root in _temp_roots():
        if target == tmp_root or target.is_relative_to(tmp_root):
            return None
    # Check REPO deterministically before main_checkout() so worktrees under
    # <main>/art-src/worktrees/* never inherit main_checkout()/art-src allowance.
    repo_root = REPO.resolve()
    main_root = main_checkout().resolve()
    roots = [repo_root] if main_root == repo_root else [repo_root, main_root]
    for root in roots:
        if target == root or target.is_relative_to(root):
            art_src = root / "art-src"
            if target == art_src or target.is_relative_to(art_src):
                return None
            return (
                f"Refusing to write output inside tracked repo path outside art-src/: "
                f"{path} (pass --allow-out-dir to override)"
            )
    return None


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _load_image_arrays(
    path: Path,
) -> tuple[np.ndarray | None, np.ndarray | None, tuple[int, int] | None, str | None]:
    """Return (rgb_composited_u8, alpha_u8_or_none, (w, h), error)."""
    if not path.is_file():
        return None, None, None, f"Missing image file: {path}"
    try:
        raw = path.read_bytes()
        with Image.open(io.BytesIO(raw)) as im:
            im.load()
            has_alpha = "A" in im.getbands() or (im.mode == "P" and "transparency" in im.info)
            if has_alpha:
                rgba = im.convert("RGBA")
                arr = np.asarray(rgba, dtype=np.uint8)
                alpha = arr[:, :, 3]
                bg = np.array([18.0, 18.0, 18.0], dtype=np.float32)
                a_f = (alpha.astype(np.float32) / 255.0)[:, :, None]
                comp = np.clip(arr[:, :, :3].astype(np.float32) * a_f + bg * (1.0 - a_f), 0.0, 255.0)
                return np.rint(comp).astype(np.uint8), alpha, (rgba.width, rgba.height), None
            rgb = im.convert("RGB")
            arr = np.asarray(rgb, dtype=np.uint8)
            return arr, None, (rgb.width, rgb.height), None
    except Exception as exc:  # noqa: BLE001 - catch corrupt/truncated images cleanly
        return None, None, None, f"Unreadable or corrupt image {path}: {exc}"


def _gaussian_blur_2d(arr: np.ndarray, force_numpy: bool = False) -> np.ndarray:
    if _scipy_gaussian_filter is not None and not force_numpy:
        return _scipy_gaussian_filter(arr, sigma=SSIM_SIGMA, radius=SSIM_RADIUS, mode="reflect")
    ax = np.arange(-SSIM_RADIUS, SSIM_RADIUS + 1, dtype=np.float64)
    kernel = np.exp(-0.5 * (ax / SSIM_SIGMA) ** 2)
    kernel /= kernel.sum()
    p_v = np.pad(arr, ((SSIM_RADIUS, SSIM_RADIUS), (0, 0)), mode="reflect")
    win_v = np.lib.stride_tricks.sliding_window_view(p_v, 2 * SSIM_RADIUS + 1, axis=0)
    tmp = win_v @ kernel
    p_h = np.pad(tmp, ((0, 0), (SSIM_RADIUS, SSIM_RADIUS)), mode="reflect")
    win_h = np.lib.stride_tricks.sliding_window_view(p_h, 2 * SSIM_RADIUS + 1, axis=1)
    return win_h @ kernel


def _compute_masked_ssim_map(
    ref_rgb: np.ndarray,
    cand_rgb: np.ndarray,
    eval_mask: np.ndarray,
    force_numpy: bool = False,
) -> tuple[float, np.ndarray]:
    """Compute per-pixel 11x11 Gaussian luminance SSIM map and global masked mean."""
    r1 = ref_rgb.astype(np.float64)
    r2 = cand_rgb.astype(np.float64)
    y1 = 0.299 * r1[:, :, 0] + 0.587 * r1[:, :, 1] + 0.114 * r1[:, :, 2]
    y2 = 0.299 * r2[:, :, 0] + 0.587 * r2[:, :, 1] + 0.114 * r2[:, :, 2]

    if bool(eval_mask.all()):
        mu1 = _gaussian_blur_2d(y1, force_numpy=force_numpy)
        mu2 = _gaussian_blur_2d(y2, force_numpy=force_numpy)
        mu1_sq = mu1 * mu1
        mu2_sq = mu2 * mu2
        mu1_mu2 = mu1 * mu2
        sigma1_sq = np.maximum(0.0, _gaussian_blur_2d(y1 * y1, force_numpy=force_numpy) - mu1_sq)
        sigma2_sq = np.maximum(0.0, _gaussian_blur_2d(y2 * y2, force_numpy=force_numpy) - mu2_sq)
        sigma12 = _gaussian_blur_2d(y1 * y2, force_numpy=force_numpy) - mu1_mu2
    else:
        m = eval_mask.astype(np.float64)
        w = _gaussian_blur_2d(m, force_numpy=force_numpy)
        safe_w = np.where(eval_mask, np.maximum(w, 1e-12), 1.0)
        mu1 = _gaussian_blur_2d(y1 * m, force_numpy=force_numpy) / safe_w
        mu2 = _gaussian_blur_2d(y2 * m, force_numpy=force_numpy) / safe_w
        mu1_sq = mu1 * mu1
        mu2_sq = mu2 * mu2
        mu1_mu2 = mu1 * mu2
        sigma1_sq = np.maximum(0.0, _gaussian_blur_2d(y1 * y1 * m, force_numpy=force_numpy) / safe_w - mu1_sq)
        sigma2_sq = np.maximum(0.0, _gaussian_blur_2d(y2 * y2 * m, force_numpy=force_numpy) / safe_w - mu2_sq)
        sigma12 = _gaussian_blur_2d(y1 * y2 * m, force_numpy=force_numpy) / safe_w - mu1_mu2

    num = (2.0 * mu1_mu2 + SSIM_C1) * (2.0 * sigma12 + SSIM_C2)
    den = (mu1_sq + mu2_sq + SSIM_C1) * (sigma1_sq + sigma2_sq + SSIM_C2)
    ssim_map = num / den
    return float(np.mean(ssim_map[eval_mask])), ssim_map


def compute_masked_ssim(
    ref_rgb: np.ndarray,
    cand_rgb: np.ndarray,
    eval_mask: np.ndarray,
    force_numpy: bool = False,
) -> float:
    """Compute 11x11 Gaussian luminance SSIM averaged strictly over unmasked pixels."""
    mean_ssim, _ = _compute_masked_ssim_map(ref_rgb, cand_rgb, eval_mask, force_numpy=force_numpy)
    return mean_ssim


def _box_sum_2d(arr: np.ndarray, win_h: int, win_w: int) -> np.ndarray:
    """Fast exact 2D sliding-window sum via integral image."""
    pad = np.pad(arr.astype(np.float64), ((1, 0), (1, 0)), mode="constant", constant_values=0.0)
    cs = pad.cumsum(axis=0).cumsum(axis=1)
    return cs[win_h:, win_w:] - cs[:-win_h, win_w:] - cs[win_h:, :-win_w] + cs[:-win_h, :-win_w]


def compute_local_window_stats(
    diff_mask: np.ndarray,
    eval_mask: np.ndarray,
    ssim_map: np.ndarray,
    window: int = LOCAL_WINDOW_SIZE,
) -> tuple[float, float]:
    """Return (local_max_diff_pct, local_min_ssim) across sliding WxW regions."""
    h, w = eval_mask.shape
    win_h = max(1, min(window, h))
    win_w = max(1, min(window, w))
    eval_sums = _box_sum_2d(eval_mask, win_h, win_w)
    min_eval = max(16.0, min(64.0, 0.25 * float(win_h * win_w)))
    valid = eval_sums >= min_eval
    if not bool(valid.any()):
        total_eval = float(eval_mask.sum())
        if total_eval <= 0:
            return 0.0, 1.0
        return (100.0 * float(diff_mask.sum())) / total_eval, float(np.mean(ssim_map[eval_mask]))
    diff_sums = _box_sum_2d(diff_mask, win_h, win_w)
    ssim_sums = _box_sum_2d(np.where(eval_mask, ssim_map, 0.0), win_h, win_w)
    local_diff_pct = (100.0 * diff_sums[valid]) / eval_sums[valid]
    local_ssim = ssim_sums[valid] / eval_sums[valid]
    return float(local_diff_pct.max()), float(local_ssim.min())


def _validate_rects(raw_rects: Any, label: str) -> tuple[list[list[int]], str | None]:
    if raw_rects is None:
        return [], None
    if not isinstance(raw_rects, list):
        return [], f"{label} must be a list of [x, y, w, h] rects"
    rects: list[list[int]] = []
    for idx, rect in enumerate(raw_rects):
        if not isinstance(rect, (list, tuple)) or len(rect) != 4:
            return [], f"{label}[{idx}] must be [x, y, w, h]"
        try:
            x, y, w, h = (int(rect[0]), int(rect[1]), int(rect[2]), int(rect[3]))
        except (TypeError, ValueError):
            return [], f"{label}[{idx}] contains non-numeric coordinates"
        if w < 0 or h < 0:
            return [], f"{label}[{idx}] must have non-negative width and height"
        rects.append([x, y, w, h])
    return rects, None


def load_masks(path: Path | None) -> tuple[dict[str, Any], str | None]:
    if path is None:
        return {}, None
    if not path.is_file():
        return {}, f"Masks file not found: {path}"
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        return {}, f"Invalid masks JSON {path}: {exc}"
    if not isinstance(data, dict):
        return {}, f"Masks JSON {path} must be a JSON object"

    parsed: dict[str, dict[str, list[list[int]]]] = {
        "global": {"ignore_rects": [], "roi_rects": []},
        "per_name": {},
    }
    if "global" in data:
        g = data["global"]
        if not isinstance(g, dict):
            return {}, "masks['global'] must be an object"
        ig, err = _validate_rects(g.get("ignore_rects"), "global.ignore_rects")
        if err:
            return {}, err
        roi, err = _validate_rects(g.get("roi_rects"), "global.roi_rects")
        if err:
            return {}, err
        parsed["global"]["ignore_rects"].extend(ig)
        parsed["global"]["roi_rects"].extend(roi)

    for top_key, field_name in (("ignore_rects", "ignore_rects"), ("roi_rects", "roi_rects")):
        if top_key in data:
            rects, err = _validate_rects(data[top_key], top_key)
            if err:
                return {}, err
            parsed["global"][field_name].extend(rects)

    for key, val in data.items():
        if key in _RESERVED_MASK_KEYS:
            continue
        if not isinstance(val, dict):
            return {}, f"masks['{key}'] must be an object"
        ig, err = _validate_rects(val.get("ignore_rects"), f"{key}.ignore_rects")
        if err:
            return {}, err
        roi, err = _validate_rects(val.get("roi_rects"), f"{key}.roi_rects")
        if err:
            return {}, err
        parsed["per_name"][key] = {
            "ignore_rects": ig,
            "roi_rects": roi if "roi_rects" in val else None,
        }
    return parsed, None


def _clamp_rect(rect: list[int], width: int, height: int) -> list[int]:
    x, y, w, h = rect
    x0 = max(0, min(width, x))
    y0 = max(0, min(height, y))
    x1 = max(x0, min(width, x + w))
    y1 = max(y0, min(height, y + h))
    return [x0, y0, x1, y1]


def build_eval_mask(
    name: str,
    width: int,
    height: int,
    masks_data: dict[str, Any],
) -> tuple[np.ndarray, list[list[int]], list[list[int]]]:
    """Return (eval_mask, clamped_ignore_boxes, clamped_roi_boxes)."""
    g = masks_data.get("global", {})
    p = masks_data.get("per_name", {}).get(name, {})

    raw_ignores = list(g.get("ignore_rects", [])) + list(p.get("ignore_rects", []))
    raw_rois = p.get("roi_rects") if p.get("roi_rects") is not None else g.get("roi_rects", [])

    roi_boxes = [_clamp_rect(r, width, height) for r in (raw_rois or [])]
    ignore_boxes = [_clamp_rect(r, width, height) for r in raw_ignores]

    if raw_rois:
        mask = np.zeros((height, width), dtype=bool)
        for x0, y0, x1, y1 in roi_boxes:
            if x1 > x0 and y1 > y0:
                mask[y0:y1, x0:x1] = True
    else:
        mask = np.ones((height, width), dtype=bool)

    for x0, y0, x1, y1 in ignore_boxes:
        if x1 > x0 and y1 > y0:
            mask[y0:y1, x0:x1] = False

    return mask, ignore_boxes, roi_boxes


def _parse_threshold_fields(
    obj: dict[str, Any],
    base: ThresholdConfig,
    label: str,
) -> tuple[ThresholdConfig | None, str | None]:
    try:
        min_ssim = float(obj.get("min_ssim", base.min_ssim))
        max_diff_pct = float(obj.get("max_diff_pct", base.max_diff_pct))
        pixel_tol = int(obj.get("pixel_tol", base.pixel_tol))
    except (TypeError, ValueError):
        return None, f"Invalid numeric threshold value in {label}"
    if not (0.0 <= min_ssim <= 1.0):
        return None, f"{label}.min_ssim must be in [0.0, 1.0]"
    if not (0.0 <= max_diff_pct <= 100.0):
        return None, f"{label}.max_diff_pct must be in [0.0, 100.0]"
    if not (0 <= pixel_tol <= 255):
        return None, f"{label}.pixel_tol must be in [0, 255]"
    raw_reason = obj.get("reason")
    reason = raw_reason.strip() if isinstance(raw_reason, str) and raw_reason.strip() else None
    return ThresholdConfig(min_ssim=min_ssim, max_diff_pct=max_diff_pct, pixel_tol=pixel_tol, reason=reason), None


def load_thresholds(
    path: Path | None,
    min_ssim: float | None = None,
    max_diff_pct: float | None = None,
    pixel_tol: int | None = None,
) -> tuple[ThresholdConfig, dict[str, ThresholdConfig], str | None]:
    base = ThresholdConfig()
    overrides: dict[str, ThresholdConfig] = {}

    if path is not None:
        if not path.is_file():
            return base, overrides, f"Thresholds file not found: {path}"
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            return base, overrides, f"Invalid thresholds JSON {path}: {exc}"
        if not isinstance(data, dict):
            return base, overrides, f"Thresholds JSON {path} must be a JSON object"

        defaults_obj: dict[str, Any] = {}
        for k in ("min_ssim", "max_diff_pct", "pixel_tol"):
            if k in data:
                defaults_obj[k] = data[k]
        if isinstance(data.get("defaults"), dict):
            defaults_obj.update(data["defaults"])
        elif "defaults" in data:
            return base, overrides, "thresholds['defaults'] must be an object"
        if isinstance(data.get("global"), dict):
            defaults_obj.update(data["global"])
        elif "global" in data:
            return base, overrides, "thresholds['global'] must be an object"

        parsed_base, err = _parse_threshold_fields(defaults_obj, base, "defaults")
        if err or parsed_base is None:
            return base, overrides, err
        base = parsed_base

        raw_overrides: dict[str, Any] = {}
        if "overrides" in data:
            if not isinstance(data["overrides"], dict):
                return base, overrides, "thresholds['overrides'] must be an object"
            raw_overrides.update(data["overrides"])
        for k, v in data.items():
            if k not in _RESERVED_THRESHOLD_KEYS:
                raw_overrides[k] = v

        for name, ov_obj in raw_overrides.items():
            if not isinstance(ov_obj, dict):
                return base, overrides, f"Threshold override for '{name}' must be an object"
            cfg, err = _parse_threshold_fields(ov_obj, base, f"overrides['{name}']")
            if err or cfg is None:
                return base, overrides, err
            loosened = (
                cfg.min_ssim < base.min_ssim
                or cfg.max_diff_pct > base.max_diff_pct
                or cfg.pixel_tol > base.pixel_tol
            )
            if loosened and not cfg.reason:
                return (
                    base,
                    overrides,
                    f"Threshold override for '{name}' loosens defaults without a non-empty 'reason' string",
                )
            overrides[name] = cfg

    cli_patch: dict[str, Any] = {}
    if min_ssim is not None:
        cli_patch["min_ssim"] = min_ssim
    if max_diff_pct is not None:
        cli_patch["max_diff_pct"] = max_diff_pct
    if pixel_tol is not None:
        cli_patch["pixel_tol"] = pixel_tol
    if cli_patch:
        parsed_cli, err = _parse_threshold_fields(cli_patch, base, "CLI arguments")
        if err or parsed_cli is None:
            return base, overrides, err
        base = parsed_cli

    return base, overrides, None


def write_heatmap(
    ref_rgb: np.ndarray,
    abs_delta: np.ndarray,
    diff_mask: np.ndarray,
    ignore_boxes: list[list[int]],
    roi_boxes: list[list[int]],
    out_path: Path,
) -> None:
    """Write a dimmed grayscale reference + bright magenta/red diff + cyan mask borders PNG."""
    lum = (
        0.299 * ref_rgb[:, :, 0] + 0.587 * ref_rgb[:, :, 1] + 0.114 * ref_rgb[:, :, 2]
    ) * 0.35
    canvas = np.stack([lum, lum, lum], axis=-1).clip(0, 255).astype(np.uint8)

    if bool(diff_mask.any()):
        per_px_max = abs_delta.max(axis=2)
        t = np.clip(per_px_max[diff_mask].astype(np.float64) / 255.0, 0.0, 1.0)
        canvas[diff_mask, 0] = 255
        canvas[diff_mask, 1] = (40.0 * (1.0 - t)).astype(np.uint8)
        canvas[diff_mask, 2] = (210.0 * (1.0 - 0.7 * t)).astype(np.uint8)

    im = Image.fromarray(canvas, mode="RGB")
    draw = ImageDraw.Draw(im)
    for x0, y0, x1, y1 in roi_boxes:
        if x1 > x0 and y1 > y0:
            draw.rectangle([x0, y0, x1 - 1, y1 - 1], outline=(0, 200, 255), width=1)
    for x0, y0, x1, y1 in ignore_boxes:
        if x1 > x0 and y1 > y0:
            draw.rectangle([x0, y0, x1 - 1, y1 - 1], outline=(0, 255, 255), width=1)

    out_path.parent.mkdir(parents=True, exist_ok=True)
    im.save(out_path, format="PNG")


def compare_pair(
    name: str,
    ref_path: Path,
    cand_path: Path,
    thresholds: ThresholdConfig,
    masks_data: dict[str, Any],
    heatmap_path: Path | None = None,
) -> dict[str, Any]:
    """Compare one reference/candidate PNG pair and return deterministic metrics + verdict."""
    base_result: dict[str, Any] = {
        "name": name,
        "ref_path": str(ref_path),
        "cand_path": str(cand_path),
        "status": "INVALID",
        "width": None,
        "height": None,
        "diff_pixels": None,
        "evaluated_pixels": None,
        "diff_pct": None,
        "max_channel_delta": None,
        "rmse": None,
        "ssim": None,
        "diff_bbox": None,
        "thresholds_used": {
            "min_ssim": thresholds.min_ssim,
            "max_diff_pct": thresholds.max_diff_pct,
            "pixel_tol": thresholds.pixel_tol,
            "reason": thresholds.reason,
        },
        "masked_pixels": None,
        "heatmap_path": None,
        "failure_reasons": [],
        "error": None,
    }

    ref_rgb, ref_alpha, ref_size, ref_err = _load_image_arrays(ref_path)
    if ref_err or ref_rgb is None or ref_size is None:
        base_result["error"] = ref_err or "Failed to load reference image"
        return base_result

    cand_rgb, cand_alpha, cand_size, cand_err = _load_image_arrays(cand_path)
    if cand_err or cand_rgb is None or cand_size is None:
        base_result["error"] = cand_err or "Failed to load candidate image"
        return base_result

    if ref_size != cand_size:
        base_result["width"], base_result["height"] = ref_size
        base_result["error"] = f"Size mismatch: ref {ref_size[0]}x{ref_size[1]} vs cand {cand_size[0]}x{cand_size[1]}"
        return base_result

    width, height = ref_size
    eval_mask, ignore_boxes, roi_boxes = build_eval_mask(name, width, height, masks_data)
    evaluated_pixels = int(eval_mask.sum())
    total_pixels = width * height
    if evaluated_pixels == 0:
        base_result["width"] = width
        base_result["height"] = height
        base_result["evaluated_pixels"] = 0
        base_result["masked_pixels"] = total_pixels
        base_result["error"] = "No unmasked pixels remaining to evaluate"
        return base_result

    abs_delta = np.abs(ref_rgb.astype(np.int16) - cand_rgb.astype(np.int16))
    if ref_alpha is not None or cand_alpha is not None:
        ra = ref_alpha if ref_alpha is not None else np.full((height, width), 255, dtype=np.uint8)
        ca = cand_alpha if cand_alpha is not None else np.full((height, width), 255, dtype=np.uint8)
        alpha_delta = np.abs(ra.astype(np.int16) - ca.astype(np.int16))[:, :, None]
        channel_deltas = np.concatenate([abs_delta, alpha_delta], axis=2)
    else:
        channel_deltas = abs_delta
    per_px_max = channel_deltas.max(axis=2)
    diff_mask = eval_mask & (per_px_max > thresholds.pixel_tol)

    diff_pixels = int(diff_mask.sum())
    diff_pct = (100.0 * diff_pixels) / float(evaluated_pixels)
    unmasked_deltas = channel_deltas[eval_mask]
    max_channel_delta = int(unmasked_deltas.max())
    rmse = float(np.sqrt(np.mean(unmasked_deltas.astype(np.float64) ** 2)))
    ssim, ssim_map = _compute_masked_ssim_map(ref_rgb, cand_rgb, eval_mask)
    local_max_diff_pct, local_min_ssim = compute_local_window_stats(diff_mask, eval_mask, ssim_map)

    diff_bbox: list[int] | None = None
    if diff_pixels > 0:
        ys, xs = np.nonzero(diff_mask)
        diff_bbox = [int(xs.min()), int(ys.min()), int(xs.max()) + 1, int(ys.max()) + 1]

    if heatmap_path is not None:
        write_heatmap(ref_rgb, channel_deltas, diff_mask, ignore_boxes, roi_boxes, heatmap_path)
        base_result["heatmap_path"] = str(heatmap_path)

    failures: list[str] = []
    if ssim < thresholds.min_ssim:
        failures.append(f"ssim {ssim:.6f} < min_ssim {thresholds.min_ssim:.6f}")
    if diff_pct > thresholds.max_diff_pct:
        failures.append(f"diff_pct {diff_pct:.4f}% > max_diff_pct {thresholds.max_diff_pct:.4f}%")
    if thresholds.reason is None:
        if local_max_diff_pct > DEFAULT_MAX_LOCAL_DIFF_PCT:
            failures.append(
                f"local_max_diff_pct {local_max_diff_pct:.2f}% > {DEFAULT_MAX_LOCAL_DIFF_PCT:.2f}% "
                f"(localized {LOCAL_WINDOW_SIZE}x{LOCAL_WINDOW_SIZE} regression)"
            )
        elif local_min_ssim < DEFAULT_MIN_LOCAL_SSIM and local_max_diff_pct > 0.0:
            failures.append(
                f"local_min_ssim {local_min_ssim:.4f} < {DEFAULT_MIN_LOCAL_SSIM:.4f} "
                f"(localized {LOCAL_WINDOW_SIZE}x{LOCAL_WINDOW_SIZE} regression)"
            )

    base_result.update(
        {
            "status": "REGRESSION_FAIL" if failures else "PASS",
            "width": width,
            "height": height,
            "diff_pixels": diff_pixels,
            "evaluated_pixels": evaluated_pixels,
            "diff_pct": diff_pct,
            "local_max_diff_pct": local_max_diff_pct,
            "local_min_ssim": local_min_ssim,
            "max_channel_delta": max_channel_delta,
            "rmse": rmse,
            "ssim": ssim,
            "diff_bbox": diff_bbox,
            "masked_pixels": total_pixels - evaluated_pixels,
            "failure_reasons": failures,
        }
    )
    return base_result


def write_manifest(ref_paths: list[Path], manifest_path: Path) -> tuple[dict[str, Any] | None, str | None]:
    if not ref_paths:
        return None, "No reference PNG files found to write manifest"
    entries: dict[str, Any] = {}
    for path in sorted(ref_paths, key=lambda p: p.stem):
        if not path.is_file():
            return None, f"Missing reference PNG: {path}"
        try:
            raw = path.read_bytes()
            with Image.open(io.BytesIO(raw)) as im:
                im.load()
                width, height = im.size
        except Exception as exc:  # noqa: BLE001
            return None, f"Unreadable or corrupt reference PNG {path}: {exc}"
        entries[path.stem] = {
            "filename": path.name,
            "sha256": _sha256_bytes(raw),
            "width": int(width),
            "height": int(height),
        }
    manifest = {"schema": MANIFEST_SCHEMA, "entries": entries}
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    manifest_path.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    return manifest, None


def verify_manifest(
    manifest_path: Path,
    ref_paths: list[Path],
    ref_dir: Path | None = None,
) -> list[str]:
    """Verify baseline SHA-256 digests; return list of tamper errors (empty if valid)."""
    if not manifest_path.is_file():
        return [f"Missing baseline manifest: {manifest_path}"]
    try:
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        return [f"Unreadable or corrupt baseline manifest {manifest_path}: {exc}"]
    entries = data.get("entries") if isinstance(data, dict) else None
    if not isinstance(entries, dict) or not entries:
        return [f"Invalid baseline manifest {manifest_path}: missing 'entries'"]

    errors: list[str] = []
    seen_stems: set[str] = set()
    by_stem = {p.stem: p for p in ref_paths}

    if ref_dir is not None:
        for stem, entry in sorted(entries.items()):
            if not isinstance(entry, dict) or "sha256" not in entry:
                errors.append(f"Manifest entry '{stem}' is malformed")
                continue
            filename = entry.get("filename") or f"{stem}.png"
            expected_path = by_stem.get(stem, ref_dir / filename)
            if not expected_path.is_file():
                errors.append(f"Missing baseline reference '{stem}': {expected_path}")
                continue
            digest = _sha256_bytes(expected_path.read_bytes())
            if digest != entry["sha256"]:
                errors.append(f"Baseline tampered for '{stem}': SHA-256 mismatch")
            seen_stems.add(stem)
        for stem in sorted(by_stem):
            if stem not in seen_stems:
                errors.append(f"Unverified reference image not in baseline manifest: '{stem}'")
    else:
        for path in ref_paths:
            entry = entries.get(path.stem)
            if not isinstance(entry, dict) or "sha256" not in entry:
                errors.append(f"Reference '{path.stem}' missing from baseline manifest")
                continue
            if not path.is_file():
                errors.append(f"Missing baseline reference '{path.stem}': {path}")
                continue
            digest = _sha256_bytes(path.read_bytes())
            if digest != entry["sha256"]:
                errors.append(f"Baseline tampered for '{path.stem}': SHA-256 mismatch")
    return errors


def run_diff(
    pairs: list[tuple[str, Path, Path]],
    *,
    masks_path: Path | None = None,
    thresholds_path: Path | None = None,
    verify_manifest_path: Path | None = None,
    ref_dir_for_manifest: Path | None = None,
    heatmap_out: Path | None = None,
    heatmaps_dir: Path | None = None,
    allow_out_dir: bool = False,
    min_ssim: float | None = None,
    max_diff_pct: float | None = None,
    pixel_tol: int | None = None,
) -> DiffRunReport:
    """Execute visual diff over pairs with manifest verification, masks, and thresholds."""
    default_cfg, overrides, thresh_err = load_thresholds(
        thresholds_path, min_ssim=min_ssim, max_diff_pct=max_diff_pct, pixel_tol=pixel_tol
    )
    if thresh_err:
        return DiffRunReport("INVALID", EXIT_INVALID, default_cfg, errors=[thresh_err])

    masks_data, masks_err = load_masks(masks_path)
    if masks_err:
        return DiffRunReport("INVALID", EXIT_INVALID, default_cfg, errors=[masks_err])

    if heatmap_out is not None:
        err = check_safe_output_path(heatmap_out, allow_out_dir)
        if err:
            return DiffRunReport("INVALID", EXIT_INVALID, default_cfg, errors=[err])
    if heatmaps_dir is not None:
        err = check_safe_output_path(heatmaps_dir, allow_out_dir)
        if err:
            return DiffRunReport("INVALID", EXIT_INVALID, default_cfg, errors=[err])

    if verify_manifest_path is not None:
        manifest_refs = (
            sorted(ref_dir_for_manifest.glob("*.png"), key=lambda p: p.stem)
            if (ref_dir_for_manifest is not None and ref_dir_for_manifest.is_dir())
            else [ref_p for _, ref_p, _ in pairs]
        )
        tamper_errors = verify_manifest(
            verify_manifest_path,
            manifest_refs,
            ref_dir=ref_dir_for_manifest,
        )
        if tamper_errors:
            return DiffRunReport("BASELINE_TAMPERED", EXIT_INVALID, default_cfg, errors=tamper_errors)

    if not pairs:
        return DiffRunReport("INVALID", EXIT_INVALID, default_cfg, errors=["No image pairs provided to compare"])

    results: list[dict[str, Any]] = []
    for name, ref_path, cand_path in sorted(pairs, key=lambda item: item[0]):
        cfg = overrides.get(name, default_cfg)
        hm_path: Path | None = None
        if heatmap_out is not None and len(pairs) == 1:
            hm_path = heatmap_out
        elif heatmaps_dir is not None:
            hm_path = heatmaps_dir / f"{name}_diff.png"
        results.append(compare_pair(name, ref_path, cand_path, cfg, masks_data, heatmap_path=hm_path))

    if any(r["status"] == "BASELINE_TAMPERED" for r in results):
        return DiffRunReport("BASELINE_TAMPERED", EXIT_INVALID, default_cfg, results=results)
    if any(r["status"] == "INVALID" for r in results):
        return DiffRunReport("INVALID", EXIT_INVALID, default_cfg, results=results)
    if any(r["status"] == "REGRESSION_FAIL" for r in results):
        return DiffRunReport("REGRESSION_FAIL", EXIT_REGRESSION_FAIL, default_cfg, results=results)
    return DiffRunReport("PASS", EXIT_PASS, default_cfg, results=results)


def _collect_inputs(args: argparse.Namespace) -> tuple[list[tuple[str, Path, Path]], list[Path], Path | None, str | None]:
    has_single = bool(args.ref or args.cand)
    has_batch = bool(args.ref_dir or args.cand_dir)
    if has_single and has_batch:
        return [], [], None, "Cannot mix --ref/--cand with --ref-dir/--cand-dir"
    if has_single:
        if args.write_manifest and args.ref and not args.cand:
            ref_p = Path(args.ref)
            return [], [ref_p], None, None
        if not (args.ref and args.cand):
            return [], [], None, "Single-pair mode requires both --ref and --cand"
        ref_p, cand_p = Path(args.ref), Path(args.cand)
        return [(ref_p.stem, ref_p, cand_p)], [ref_p], None, None
    if has_batch:
        if args.write_manifest and args.ref_dir and not args.cand_dir:
            ref_dir = Path(args.ref_dir)
            if not ref_dir.is_dir():
                return [], [], None, f"Reference directory not found: {ref_dir}"
            refs = sorted(ref_dir.glob("*.png"), key=lambda p: p.stem)
            return [], refs, ref_dir, None
        if not (args.ref_dir and args.cand_dir):
            return [], [], None, "Batch mode requires both --ref-dir and --cand-dir"
        ref_dir, cand_dir = Path(args.ref_dir), Path(args.cand_dir)
        if not ref_dir.is_dir():
            return [], [], None, f"Reference directory not found: {ref_dir}"
        if not cand_dir.is_dir():
            return [], [], None, f"Candidate directory not found: {cand_dir}"
        refs = sorted(ref_dir.glob("*.png"), key=lambda p: p.stem)
        pairs = [(r.stem, r, cand_dir / r.name) for r in refs]
        return pairs, refs, ref_dir, None
    return [], [], None, "Provide --ref/--cand or --ref-dir/--cand-dir"


def _build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="Deterministic visual regression diff tool")
    p.add_argument("--ref", help="Reference PNG path (single pair)")
    p.add_argument("--cand", help="Candidate PNG path (single pair)")
    p.add_argument("--ref-dir", help="Reference PNG directory (batch mode)")
    p.add_argument("--cand-dir", help="Candidate PNG directory (batch mode)")
    p.add_argument("--masks", help="JSON file with global/per-image ignore_rects and roi_rects")
    p.add_argument("--thresholds", help="JSON file with defaults and documented per-image overrides")
    p.add_argument("--min-ssim", type=float, default=None, help="Override global minimum SSIM")
    p.add_argument("--max-diff-pct", type=float, default=None, help="Override global max diff percentage")
    p.add_argument("--pixel-tol", type=int, default=None, help="Override global per-channel pixel tolerance (0..255)")
    p.add_argument("--heatmap-out", help="Output PNG path for single-pair difference heatmap")
    p.add_argument("--heatmaps-dir", help="Output directory for difference heatmap PNGs")
    p.add_argument("--allow-out-dir", action="store_true", help="Allow writing PNG/HTML inside tracked repo paths")
    p.add_argument("--write-manifest", help="Write SHA-256 baseline manifest JSON for reference PNGs")
    p.add_argument("--verify-manifest", help="Verify reference PNGs against SHA-256 baseline manifest JSON")
    p.add_argument("--json", action="store_true", help="Print machine-readable JSON report to stdout")
    p.add_argument("--json-out", help="Write machine-readable JSON report to file")
    return p


def _emit_report(report: DiffRunReport, as_json: bool, json_out: Path | None) -> None:
    payload = report.to_dict()
    if json_out is not None:
        json_out.parent.mkdir(parents=True, exist_ok=True)
        json_out.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    if as_json:
        print(json.dumps(payload, indent=2))
        return
    s = payload["summary"]
    print(
        f"[{report.status}] total={s['total']} passed={s['passed']} "
        f"failed={s['failed']} invalid={s['invalid']} tampered={s['tampered']}"
    )
    for err in report.errors:
        print(f"  error: {err}", file=sys.stderr)
    for r in report.results:
        if r["status"] == "PASS":
            print(f"  PASS {r['name']}: ssim={r['ssim']:.6f} diff={r['diff_pct']:.4f}%")
        elif r["status"] == "REGRESSION_FAIL":
            print(
                f"  FAIL {r['name']}: ssim={r['ssim']:.6f} diff={r['diff_pct']:.4f}% "
                f"({'; '.join(r['failure_reasons'])})"
            )
        else:
            print(f"  {r['status']} {r['name']}: {r['error']}")


def main(argv: list[str] | None = None) -> int:
    args = _build_parser().parse_args(argv)
    json_out = Path(args.json_out) if args.json_out else None
    if json_out is not None:
        safe_err = check_safe_output_path(json_out, allow_out_dir=args.allow_out_dir)
        if safe_err:
            report = DiffRunReport("INVALID", EXIT_INVALID, ThresholdConfig(), errors=[safe_err])
            _emit_report(report, args.json, None)
            return EXIT_INVALID

    pairs, ref_paths, ref_dir, input_err = _collect_inputs(args)

    if input_err:
        report = DiffRunReport("INVALID", EXIT_INVALID, ThresholdConfig(), errors=[input_err])
        _emit_report(report, args.json, json_out)
        return EXIT_INVALID

    if args.write_manifest:
        man_path = Path(args.write_manifest)
        safe_err = check_safe_output_path(man_path, allow_out_dir=args.allow_out_dir)
        if safe_err:
            report = DiffRunReport("INVALID", EXIT_INVALID, ThresholdConfig(), errors=[safe_err])
            _emit_report(report, args.json, json_out)
            return EXIT_INVALID
        manifest_obj, man_err = write_manifest(ref_paths, man_path)
        if man_err:
            report = DiffRunReport("INVALID", EXIT_INVALID, ThresholdConfig(), errors=[man_err])
            _emit_report(report, args.json, json_out)
            return EXIT_INVALID
        if not pairs:
            if args.json:
                print(json.dumps({"schema": MANIFEST_SCHEMA, "status": "PASS", "entries": len(manifest_obj["entries"])}))
            else:
                print(f"Wrote baseline manifest: {args.write_manifest} ({len(manifest_obj['entries'])} entries)")
            return EXIT_PASS

    report = run_diff(
        pairs,
        masks_path=Path(args.masks) if args.masks else None,
        thresholds_path=Path(args.thresholds) if args.thresholds else None,
        verify_manifest_path=Path(args.verify_manifest) if args.verify_manifest else None,
        ref_dir_for_manifest=ref_dir,
        heatmap_out=Path(args.heatmap_out) if args.heatmap_out else None,
        heatmaps_dir=Path(args.heatmaps_dir) if args.heatmaps_dir else None,
        allow_out_dir=args.allow_out_dir,
        min_ssim=args.min_ssim,
        max_diff_pct=args.max_diff_pct,
        pixel_tol=args.pixel_tol,
    )
    _emit_report(report, args.json, json_out)
    return report.exit_code


if __name__ == "__main__":
    sys.exit(main())
