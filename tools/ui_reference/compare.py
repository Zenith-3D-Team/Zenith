"""Builds art-src/ui_reference/index.html: Factorio's window and ours side by side, with the
differences listed in docs/UI-DIFFERENCES.md under each pair. Self-contained (the pictures are
embedded as JPEG/PNG), so it opens anywhere; it shows Factorio's art, so it stays out of git.

    python tools/ui_reference/compare.py
    python tools/ui_reference/compare.py --diff --strict-exit

docs/UI-DIFFERENCES.md sections look like:

    ## Character window
    Pictures: `character`, `character_tab`
    - **unowned** Something that differs.
    - **fixed** Something that was fixed.

Needs Pillow (`pip install pillow`) and, for `--diff`, NumPy.
"""

from __future__ import annotations

import argparse
import base64
import html
import io
import json
import re
import sys
from pathlib import Path
from typing import Any

from PIL import Image

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
sys.path.insert(0, str(HERE))
from capture import main_checkout  # noqa: E402
import visual_diff  # noqa: E402

WIDTH = 1280


def embed(path: Path) -> str:
    im = Image.open(path).convert("RGB")
    if im.width > WIDTH:
        im = im.resize((WIDTH, round(im.height * WIDTH / im.width)), Image.LANCZOS)
    buf = io.BytesIO()
    im.save(buf, "JPEG", quality=76)
    return "data:image/jpeg;base64," + base64.b64encode(buf.getvalue()).decode()


def embed_png(path: Path) -> str:
    im = Image.open(path).convert("RGB")
    if im.width > WIDTH:
        im = im.resize((WIDTH, round(im.height * WIDTH / im.width)), Image.NEAREST)
    buf = io.BytesIO()
    im.save(buf, "PNG")
    return "data:image/png;base64," + base64.b64encode(buf.getvalue()).decode()


def parse_differences(md: str) -> list[dict[str, Any]]:
    sections: list[dict[str, Any]] = []
    cur = None
    for line in md.splitlines():
        if line.startswith("## "):
            cur = {"title": line[3:].strip(), "pictures": [], "items": [], "text": []}
            sections.append(cur)
        elif cur is None:
            continue
        elif line.startswith("Pictures:"):
            cur["pictures"] = re.findall(r"`([^`]+)`", line)
        elif line.startswith("- "):
            cur["items"].append(line[2:].strip())
        elif line.startswith("  ") and cur["items"]:
            cur["items"][-1] += " " + line.strip()
        elif line.strip():
            cur["text"].append(line.strip())
    return sections


def inline(md: str) -> str:
    s = html.escape(md)
    s = re.sub(r"\*\*([^*]+)\*\*", lambda m: f'<b class="tag {m.group(1).split()[0].lower()}">{m.group(1)}</b>', s)
    s = re.sub(r"`([^`]+)`", r"<code>\1</code>", s)
    return s


def _badge_html(status: str) -> str:
    if status == "PASS":
        return '<span class="badge pass">PASS</span>'
    if status == "REGRESSION_FAIL":
        return '<span class="badge fail">FAIL</span>'
    if status == "SKIP":
        return '<span class="badge skip">SKIP</span>'
    return f'<span class="badge invalid">{html.escape(status)}</span>'


def _diff_column_html(diff_res: dict[str, Any] | None) -> str:
    if diff_res is None:
        return '<div><h4>Diff ' + _badge_html("SKIP") + '</h4><div class="none">not compared</div></div>'
    badge = _badge_html(str(diff_res["status"]))
    if diff_res.get("ssim") is not None:
        metrics = (
            f'SSIM {diff_res["ssim"]:.4f} &middot; '
            f'diff {diff_res["diff_pct"]:.2f}% &middot; '
            f'max &Delta; {diff_res["max_channel_delta"]}'
        )
    else:
        metrics = html.escape(str(diff_res.get("error") or "error"))
    hm = diff_res.get("heatmap_path")
    if hm and Path(hm).is_file():
        body = f'<img loading="lazy" src="{embed_png(Path(hm))}">'
    else:
        body = f'<div class="none">{html.escape(str(diff_res.get("error") or "no heatmap"))}</div>'
    return f'<div><h4>Diff {badge}</h4><div class="metrics">{metrics}</div>{body}</div>'


def _render_pair(
    name: str,
    ref_dir: Path,
    ours_dir: Path,
    ours: set[str],
    manifest: dict[str, Any],
    diff_mode: bool,
    diff_by_name: dict[str, dict[str, Any]],
) -> str:
    info = manifest.get(name, {}).get("info") or {}
    src = (
        f' <span class="src">({html.escape(str(info.get("source")))})</span>'
        if isinstance(info, dict) and info.get("source")
        else ""
    )
    ref_file = ref_dir / f"{name}.png"
    ours_file = ours_dir / f"{name}.png"
    left = (
        f'<img loading="lazy" src="{embed(ref_file)}">'
        if ref_file.exists()
        else '<div class="none">no Factorio picture</div>'
    )
    right = (
        f'<img loading="lazy" src="{embed(ours_file)}">'
        if name in ours and ours_file.exists()
        else '<div class="none">no picture of ours (no equivalent window, or the mock lacks the entity)</div>'
    )
    cls = "pair has-diff" if diff_mode else "pair"
    diff_col = _diff_column_html(diff_by_name.get(name)) if diff_mode else ""
    return (
        f'<div class="{cls}">'
        f"<div><h4>Factorio: <code>{html.escape(name)}</code>{src}</h4>{left}</div>"
        f"<div><h4>Ours</h4>{right}</div>"
        f"{diff_col}</div>"
    )


def _diff_banner_html(report: visual_diff.DiffRunReport) -> str:
    payload = report.to_dict()
    s = payload["summary"]
    t = payload["thresholds"]
    err_html = ""
    if report.errors:
        err_items = "".join(f"<li>{html.escape(e)}</li>" for e in report.errors)
        err_html = f'<ul class="diff-errors">{err_items}</ul>'
    return (
        f'<div class="diff-summary">{_badge_html(report.status)} '
        f'<strong>{s["passed"]}/{s["total"]} passed</strong> '
        f'({s["failed"]} failed, {s["invalid"]} invalid, {s["tampered"]} tampered) &middot; '
        f'thresholds: SSIM &ge; {t["min_ssim"]}, diff &le; {t["max_diff_pct"]}%, tol &plusmn;{t["pixel_tol"]}'
        f"{err_html}</div>"
    )


def _build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="Build side-by-side UI reference HTML and optional visual diff report")
    p.add_argument("--diff", action="store_true", help="Run visual_diff across matched pairs and embed badges/heatmaps")
    p.add_argument("--ref-dir", help="Reference PNG directory (default: art-src/ui_reference)")
    p.add_argument("--ours-dir", help="Candidate PNG directory (default: <ref-dir>/ours)")
    p.add_argument("--out-html", help="Output HTML path (default: <ref-dir>/index.html)")
    p.add_argument("--masks", help="Optional masks JSON path for visual_diff")
    p.add_argument("--thresholds", help="Optional thresholds JSON path for visual_diff")
    p.add_argument("--baseline-manifest", help="Optional SHA-256 baseline manifest JSON to verify")
    p.add_argument("--json-out", help="Optional path to write machine-readable diff JSON")
    p.add_argument("--heatmaps-dir", help="Output directory for diff heatmaps (default: art-src/ui_reference/diffs)")
    p.add_argument("--allow-out-dir", action="store_true", help="Allow writing PNG/HTML inside tracked repo paths")
    p.add_argument("--strict-exit", action="store_true", help="Exit 1 on regression fail or 2 on invalid/tamper")
    return p


def main(argv: list[str] | None = None) -> int:
    args = _build_parser().parse_args(argv)
    default_root = main_checkout() / "art-src" / "ui_reference"
    ref_dir = Path(args.ref_dir) if args.ref_dir else default_root
    ours_dir = Path(args.ours_dir) if args.ours_dir else (ref_dir / "ours")
    out_html = Path(args.out_html) if args.out_html else (ref_dir / "index.html")
    heatmaps_dir = Path(args.heatmaps_dir) if args.heatmaps_dir else (default_root / "diffs")

    html_guard_err = visual_diff.check_safe_output_path(out_html, args.allow_out_dir)
    if html_guard_err:
        print(html_guard_err, file=sys.stderr)
        return visual_diff.EXIT_INVALID

    refs = sorted(p.stem for p in ref_dir.glob("*.png")) if ref_dir.is_dir() else []
    ours = {p.stem for p in ours_dir.glob("*.png")} if ours_dir.is_dir() else set()

    use_ui_differences = ref_dir.resolve() == default_root.resolve()
    manifest: dict[str, Any] = {}
    if use_ui_differences and (ref_dir / "manifest.json").exists():
        raw_manifest = json.loads((ref_dir / "manifest.json").read_text(encoding="utf-8"))
        if isinstance(raw_manifest, list):
            for r in raw_manifest:
                if isinstance(r, dict) and r.get("name"):
                    manifest[r["name"]] = r

    md_path = REPO / "docs" / "UI-DIFFERENCES.md"
    sections = parse_differences(md_path.read_text(encoding="utf-8")) if (use_ui_differences and md_path.exists()) else []
    covered: set[str] = set()
    for s in sections:
        covered.update(s["pictures"])

    diff_report: visual_diff.DiffRunReport | None = None
    diff_by_name: dict[str, dict[str, Any]] = {}
    if args.diff:
        matched_pairs = [(n, ref_dir / f"{n}.png", ours_dir / f"{n}.png") for n in refs if n in ours]
        diff_report = visual_diff.run_diff(
            matched_pairs,
            masks_path=Path(args.masks) if args.masks else None,
            thresholds_path=Path(args.thresholds) if args.thresholds else None,
            verify_manifest_path=Path(args.baseline_manifest) if args.baseline_manifest else None,
            ref_dir_for_manifest=ref_dir if args.baseline_manifest else None,
            heatmaps_dir=heatmaps_dir,
            allow_out_dir=args.allow_out_dir,
        )
        diff_by_name = {r["name"]: r for r in diff_report.results}
        if args.json_out:
            json_path = Path(args.json_out)
            safe_err = visual_diff.check_safe_output_path(json_path, allow_out_dir=args.allow_out_dir)
            if safe_err:
                print(safe_err, file=sys.stderr)
                return visual_diff.EXIT_INVALID
            json_path.parent.mkdir(parents=True, exist_ok=True)
            json_path.write_text(json.dumps(diff_report.to_dict(), indent=2) + "\n", encoding="utf-8")

    diff_css = (
        ".pair.has-diff{grid-template-columns:1fr 1fr 1fr}"
        ".badge{display:inline-block;padding:1px 7px;border-radius:3px;font-size:12px;font-weight:700;color:#fff}"
        ".badge.pass{background:#2f6b33}.badge.fail{background:#a62b2b}.badge.invalid{background:#8a5314}.badge.skip{background:#555}"
        ".metrics{font-size:12px;color:#aaa;margin-bottom:4px}"
        ".diff-summary{background:#262626;border:1px solid #444;padding:10px 12px;margin:10px 0;border-radius:4px}"
        ".diff-errors{color:#ff9e9e}"
        if args.diff
        else ""
    )
    out = [
        "<!doctype html><html><head><meta charset='utf-8'><title>UI reference</title><style>",
        "body{background:#1e1e1e;color:#ddd;font:14px/1.45 system-ui,sans-serif;margin:0 16px 40px}",
        "h1{color:#ffe6c0}h2{color:#ffe6c0;border-top:2px solid #444;padding-top:16px;margin-top:32px}",
        "h4{margin:6px 0;color:#bbb;font-weight:600}.pair{display:grid;grid-template-columns:1fr 1fr;gap:12px;margin:8px 0}",
        "img{width:100%;border:1px solid #444;cursor:zoom-in}img.big{position:fixed;inset:0;width:auto;max-width:100vw;max-height:100vh;margin:auto;z-index:9;cursor:zoom-out;border:0;box-shadow:0 0 0 100vmax #000c}",
        ".none{border:1px dashed #555;padding:40px;text-align:center;color:#888}code{color:#ffcf7a}",
        "ul{margin:6px 0 0 0}.tag{padding:0 5px;border-radius:3px;font-size:12px}.tag.fixed{background:#2f6b33}",
        ".tag.unowned{background:#6b4a1f}.tag.circuits,.tag.planners,.tag.tiles,.tag.info,.tag.space{background:#2b4a6b}",
        diff_css,
        ".src{color:#888;font-weight:400}nav a{color:#9cf;margin-right:10px}</style></head><body>",
        "<h1>Factorio's UI and ours, side by side</h1>",
        f"<p>{len(refs)} Factorio pictures (tools/ui_reference/capture.py), {len(ours)} of ours (ours.py), both 1920x1080 at UI scale 100%. "
        "Differences come from docs/UI-DIFFERENCES.md; click a picture to enlarge.</p>",
    ]
    if diff_report is not None:
        out.append(_diff_banner_html(diff_report))
    if sections:
        out.append("<nav>")
        for i, s in enumerate(sections):
            out.append(f'<a href="#s{i}">{html.escape(s["title"])}</a>')
        out.append('<a href="#rest">Other pictures</a></nav>')
        for i, s in enumerate(sections):
            out.append(f'<h2 id="s{i}">{html.escape(s["title"])}</h2>')
            for t in s["text"]:
                out.append(f"<p>{inline(t)}</p>")
            if s["items"]:
                out.append("<ul>" + "".join(f"<li>{inline(it)}</li>" for it in s["items"]) + "</ul>")
            for name in s["pictures"]:
                out.append(_render_pair(name, ref_dir, ours_dir, ours, manifest, args.diff, diff_by_name))
        rest = [n for n in refs if n not in covered and not n.startswith("fresh_")]
        out.append('<h2 id="rest">Other pictures</h2><p>Captured, not yet reviewed in UI-DIFFERENCES.md.</p>')
        for name in rest:
            out.append(f"<h3>{html.escape(name)}</h3>" + _render_pair(name, ref_dir, ours_dir, ours, manifest, args.diff, diff_by_name))
    else:
        out.append('<h2 id="rest">Captured pairs</h2>')
        for name in refs:
            out.append(f"<h3>{html.escape(name)}</h3>" + _render_pair(name, ref_dir, ours_dir, ours, manifest, args.diff, diff_by_name))

    out.append("<script>document.addEventListener('click',e=>{if(e.target.tagName==='IMG')e.target.classList.toggle('big')})</script></body></html>")
    out_html.parent.mkdir(parents=True, exist_ok=True)
    out_html.write_text("\n".join(out), encoding="utf-8")
    print(f"{out_html}: {len(sections)} sections, {len(refs)} references, {len(ours)} of ours")

    if args.diff and args.strict_exit and diff_report is not None:
        return diff_report.exit_code
    return 0


if __name__ == "__main__":
    sys.exit(main())
