"""Central formal verification registry, drift detector, and CLI runner."""

from __future__ import annotations

import argparse
import importlib
import json
from pathlib import Path
import subprocess
import sys
import time
from typing import Any

_THIS_DIR = Path(__file__).resolve().parent
_DEFAULT_REPO_ROOT = _THIS_DIR.parent.parent
if str(_DEFAULT_REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(_DEFAULT_REPO_ROOT))

from tools.formal.engine import format_counterexample, format_verify_result  # noqa: E402

DEFAULT_MANIFEST = _THIS_DIR / "manifest.json"


class ManifestError(ValueError):
    """Raised when manifest.json is unreadable or malformed."""


def load_manifest(path: Path) -> dict[str, Any]:
    """Load and validate formal verification manifest."""
    if not path.exists():
        raise ManifestError(f"Manifest not found: {path}")
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ManifestError(f"Invalid manifest JSON ({path}): {exc}") from exc

    if not isinstance(data, dict):
        raise ManifestError("Manifest root must be a JSON object")
    sync_commit = data.get("sync_commit")
    verifiers = data.get("verifiers")
    if not isinstance(sync_commit, str) or not sync_commit.strip():
        raise ManifestError("Manifest missing non-empty 'sync_commit'")
    if not isinstance(verifiers, dict) or not verifiers:
        raise ManifestError("Manifest missing non-empty 'verifiers' mapping")

    for name, entry in verifiers.items():
        if not isinstance(entry, dict):
            raise ManifestError(f"Verifier '{name}' entry must be an object")
        for req_key in ("module", "covered_files", "properties", "bounds", "layers"):
            if req_key not in entry:
                raise ManifestError(f"Verifier '{name}' missing required key '{req_key}'")
        if not isinstance(entry["module"], str) or not entry["module"].strip():
            raise ManifestError(f"Verifier '{name}' has invalid 'module'")
        if not isinstance(entry["covered_files"], list) or not all(isinstance(f, str) for f in entry["covered_files"]):
            raise ManifestError(f"Verifier '{name}' has invalid 'covered_files'")
        if not isinstance(entry["properties"], list):
            raise ManifestError(f"Verifier '{name}' has invalid 'properties'")
        if not isinstance(entry["bounds"], dict):
            raise ManifestError(f"Verifier '{name}' has invalid 'bounds'")
        if not isinstance(entry["layers"], list):
            raise ManifestError(f"Verifier '{name}' has invalid 'layers'")
    return data


import posixpath

def _norm_rel(path_str: str) -> str:
    norm = posixpath.normpath(path_str.replace("\\", "/"))
    while norm.startswith("./"):
        norm = norm[2:]
    return "" if norm == "." else norm


def _git_changed_files(repo_root: Path, sync_commit: str) -> tuple[list[str], str | None]:
    """Return changed files relative to sync_commit plus working tree modifications on tracked files."""
    changed: set[str] = set()
    if not (repo_root / ".git").exists():
        return [], "No .git directory at repo root; skipping git diff"

    diff_proc = subprocess.run(
        ["git", "-C", str(repo_root), "diff", "--name-only", sync_commit, "HEAD"],
        capture_output=True,
        text=True,
        check=False,
    )
    if diff_proc.returncode != 0:
        err = diff_proc.stderr.strip() or f"git diff exited {diff_proc.returncode}"
        return [], f"Unable to diff against sync_commit '{sync_commit}': {err}"
    for line in diff_proc.stdout.splitlines():
        if line.strip():
            changed.add(_norm_rel(line.strip()))

    status_proc = subprocess.run(
        ["git", "-C", str(repo_root), "status", "--porcelain", "--untracked-files=no"],
        capture_output=True,
        text=True,
        check=False,
    )
    if status_proc.returncode == 0:
        for line in status_proc.stdout.splitlines():
            if len(line) > 3:
                raw = line[3:].strip()
                if " -> " in raw:
                    raw = raw.split(" -> ", 1)[1].strip()
                if raw:
                    changed.add(_norm_rel(raw))
    return sorted(changed), None


def detect_drift(
    manifest: dict[str, Any],
    repo_root: Path,
    simulated_files: list[str] | None = None,
) -> dict[str, Any]:
    """Compare covered_files in manifest against git diff + simulated drift paths."""
    sync_commit = manifest["sync_commit"]
    git_changed, git_note = _git_changed_files(repo_root, sync_commit)
    sim_norm = [_norm_rel(p) for p in (simulated_files or []) if p.strip()]
    all_changed = sorted(set(git_changed) | set(sim_norm))

    affected_by_file: dict[str, list[str]] = {}
    verifiers = manifest["verifiers"]
    for v_name, entry in verifiers.items():
        covered = {_norm_rel(p) for p in entry["covered_files"]}
        for cf in all_changed:
            if cf in covered:
                affected_by_file.setdefault(cf, []).append(v_name)

    changed_covered = sorted(affected_by_file.keys())
    status = "DRIFT_DETECTED" if changed_covered else "IN_SYNC"
    if git_note and not sim_norm:
        # Git diff failed cleanly; keep note visible.
        pass
    return {
        "status": status,
        "sync_commit": sync_commit,
        "git_changed_count": len(git_changed),
        "simulated_files": sim_norm,
        "changed_covered_files": changed_covered,
        "affected_verifiers": affected_by_file,
        "git_note": git_note,
    }


def _serialize_verifier_report(rep: dict[str, Any]) -> dict[str, Any]:
    out = {
        "name": rep["name"],
        "ok": rep["ok"],
        "abstract_results": [r.to_dict() for r in rep.get("abstract_results", [])],
        "structural_checks": [r.to_dict() for r in rep.get("structural_checks", [])],
        "production_differential": [r.to_dict() for r in rep.get("production_differential", [])],
        "production_probes": [r.to_dict() for r in rep.get("production_probes", [])],
        "historical_reproductions": [r.to_dict() for r in rep.get("historical_reproductions", [])],
        "mutations": [m.to_dict() for m in rep.get("mutations", [])],
    }
    return out


def run_registry(
    *,
    manifest_path: Path = DEFAULT_MANIFEST,
    repo_root: Path = _DEFAULT_REPO_ROOT,
    run_all: bool = False,
    mode: str = "quick",
    mutate: bool = False,
    check_drift: bool = False,
    fail_on_drift: bool = False,
    simulate_drift: list[str] | None = None,
) -> tuple[int, dict[str, Any]]:
    """Execute requested verifiers, mutation checks, and drift detection."""
    t0 = time.perf_counter()
    manifest = load_manifest(manifest_path)

    drift_report: dict[str, Any] | None = None
    if check_drift or simulate_drift:
        drift_report = detect_drift(manifest, repo_root, simulate_drift)

    verifier_reports: list[dict[str, Any]] = []
    all_ok = True
    total_mutations = 0
    escaped_mutations = 0

    if run_all:
        ordered = sorted(
            manifest["verifiers"].items(),
            key=lambda kv: (int(kv[1].get("priority", 99)), kv[0]),
        )
        for v_name, entry in ordered:
            mod = importlib.import_module(entry["module"])
            bounds = entry.get("bounds", {}).get(mode)
            rep = mod.run_all(mode=mode, include_mutations=mutate, bounds=bounds)
            verifier_reports.append(rep)
            if not rep["ok"]:
                all_ok = False
            for m in rep.get("mutations", []):
                total_mutations += 1
                if m.status != "MUTATION_CAUGHT":
                    escaped_mutations += 1

    if drift_report and drift_report["status"] == "DRIFT_DETECTED" and fail_on_drift:
        all_ok = False
    if escaped_mutations > 0:
        all_ok = False

    elapsed_s = time.perf_counter() - t0
    payload = {
        "ok": all_ok,
        "mode": mode,
        "mutate": mutate,
        "elapsed_s": round(elapsed_s, 4),
        "sync_commit": manifest["sync_commit"],
        "total_mutations": total_mutations,
        "escaped_mutations": escaped_mutations,
        "drift": drift_report,
        "verifiers": [_serialize_verifier_report(r) for r in verifier_reports],
        "_raw_verifiers": verifier_reports,
    }
    return (0 if all_ok else 1), payload


def _print_human_report(payload: dict[str, Any]) -> None:
    for rep in payload.get("_raw_verifiers", []):
        print(f"=== {rep['name']} ({'PASS' if rep['ok'] else 'FAIL'}) ===")
        for res in rep.get("abstract_results", []):
            print(format_verify_result(res))
        for res in rep.get("production_probes", []):
            print(format_verify_result(res))
        for res in rep.get("historical_reproductions", []):
            print(f"VERIFICATION_LAYER: {res.layer} [HISTORICAL_REPRO] {res.name}: {res.status}")
            for v in res.violations:
                for line in format_counterexample(v).splitlines():
                    print("  " + line)
        for m in rep.get("mutations", []):
            print(f"  [{m.status}] {m.mutant_name} -> {m.target_invariant}: {m.detail}")

    drift = payload.get("drift")
    if drift is not None:
        print(f"=== Drift Check (sync_commit={drift['sync_commit']}) ===")
        print(f"DRIFT_STATUS: {drift['status']}")
        if drift.get("git_note"):
            print(f"  note: {drift['git_note']}")
        if drift["changed_covered_files"]:
            for f in drift["changed_covered_files"]:
                vlist = ", ".join(drift["affected_verifiers"].get(f, []))
                print(f"  changed covered file: {f} -> verifiers: {vlist}")
        else:
            print("  changed covered files: none")

    print(
        f"SUMMARY: ok={payload['ok']}, mode={payload['mode']}, "
        f"mutations={payload['total_mutations']} (escaped={payload['escaped_mutations']}), "
        f"elapsed={payload['elapsed_s']:.3f}s"
    )


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Zenith formal & stateful verification registry")
    ap.add_argument("--run-all", action="store_true", help="Run all registered verifiers")
    ap.add_argument("--mode", choices=("quick", "deep"), default="quick", help="Exploration bound mode")
    ap.add_argument("--mutate", action="store_true", help="Run intentional mutation suite")
    ap.add_argument("--check-drift", action="store_true", help="Check covered files against sync_commit")
    ap.add_argument("--fail-on-drift", action="store_true", help="Exit non-zero when drift is detected")
    ap.add_argument("--simulate-drift", action="append", default=[], help="Simulate a changed file path")
    ap.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST, help="Path to manifest.json")
    ap.add_argument("--repo-root", type=Path, default=_DEFAULT_REPO_ROOT, help="Repository root path")
    ap.add_argument("--json", action="store_true", help="Emit JSON output")
    args = ap.parse_args(argv)

    if not args.run_all and not args.check_drift and not args.simulate_drift:
        ap.error("Specify at least one of --run-all, --check-drift, or --simulate-drift")
    if args.run_all:
        from tools import test_telemetry
        test_telemetry.refuse_if_locked()

    try:
        rc, payload = run_registry(
            manifest_path=args.manifest,
            repo_root=args.repo_root,
            run_all=args.run_all,
            mode=args.mode,
            mutate=args.mutate,
            check_drift=args.check_drift,
            fail_on_drift=args.fail_on_drift,
            simulate_drift=args.simulate_drift,
        )
    except ManifestError as exc:
        if args.json:
            print(json.dumps({"ok": False, "error": str(exc)}, indent=2))
        else:
            print(f"MANIFEST_ERROR: {exc}", file=sys.stderr)
        return 2

    if args.json:
        json_payload = {k: v for k, v in payload.items() if k != "_raw_verifiers"}
        print(json.dumps(json_payload, indent=2))
    else:
        _print_human_report(payload)
    return rc


if __name__ == "__main__":
    raise SystemExit(main())
