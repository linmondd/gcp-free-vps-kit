#!/usr/bin/env python3
"""Run all gcp-free-vps-kit regression test suites with PYTHONDONTWRITEBYTECODE=1."""
from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

TESTS_DIR = Path(__file__).resolve().parent
SUITES = [
    "run_guard_tests.py",
    "run_collector_tests.py",
    "run_script_tests.py",
    "run_deploy_install_tests.py",
]


def main() -> int:
    env = os.environ.copy()
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    failed_suites = []
    for name in SUITES:
        script = TESTS_DIR / name
        print(f"=== Running {name} ===", flush=True)
        proc = subprocess.run([sys.executable, str(script)], env=env, cwd=str(TESTS_DIR.parent))
        if proc.returncode != 0:
            failed_suites.append(name)
    print(f"\nALL_SUITES total={len(SUITES)} failed={len(failed_suites)}")
    if failed_suites:
        print("FAILED:", ", ".join(failed_suites), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
