"""Formal and stateful property verification suite for Zenith."""

from pathlib import Path

FORMAL_DIR = Path(__file__).resolve().parent
REPO_ROOT = FORMAL_DIR.parent.parent

__all__ = ["FORMAL_DIR", "REPO_ROOT"]
