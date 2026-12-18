#!/usr/bin/env python3
"""Differential verification of the MoonBit Ogg implementation against the
independent oracle corpus in testdata/ogg/.

For every fixture in testdata/ogg/fixtures.json:
  * run `main.exe verify <file> --json` and require ok == expected_valid;
    warning-only fixtures must produce warnings, valid fixtures none, and
    invalid fixtures at least one error;
  * for valid/warning-only fixtures run `main.exe dump <file> --json` and
    compare every admissible page (offset, total_len, serial, sequence,
    granule, flags, segments, payload_len) with the oracle expected JSON;
  * compare reassembled packets per stream (length, flags, granule,
    data_hex when the oracle prints it) and packet counts;
  * for valid fixtures (no junk), also require dump's page list to be
    complete (all oracle pages admissible).

Usage:  D:\\Miniconda\\python.exe tools/verify_ogg_cli.py [--exe PATH]
Exit 0 iff all checks pass.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "testdata" / "ogg" / "fixtures.json"
EXPECTED_DIR = ROOT / "testdata" / "ogg" / "expected"
DEFAULT_EXE = ROOT / "_build" / "native" / "debug" / "build" / "WangYF0829" / "moonmux" / "cmd" / "main" / "main.exe"


def run_json(exe: Path, args: list[str]) -> tuple[int, dict | None, str]:
    p = subprocess.run([str(exe), *args], capture_output=True, text=True, encoding="utf-8", errors="replace")
    try:
        j = json.loads(p.stdout) if p.stdout.strip() else None
    except json.JSONDecodeError:
        j = None
    return p.returncode, j, p.stderr.strip()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=str(DEFAULT_EXE))
    ap.add_argument("--quiet", action="store_true")
    args = ap.parse_args()
    exe = Path(args.exe)
    if not exe.exists():
        print(f"missing exe: {exe}", file=sys.stderr)
        return 2
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    fixtures = manifest["fixtures"]
    failures: list[str] = []
    rows: list[str] = []
    for fx in fixtures:
        name = fx["name"]
        expected_valid = fx["expected_valid"]
        exp = json.loads((ROOT / fx["expected_json"]).read_text(encoding="utf-8"))
        path = fx["path"]

        # --- verify classification ---
        rc, vj, err = run_json(exe, ["verify", path, "--json"])
        if vj is None:
            failures.append(f"{name}: verify --json did not return JSON (rc={rc}, stderr={err[:120]})")
            continue
        ok = bool(vj.get("ok"))
        if ok != expected_valid:
            failures.append(f"{name}: verify ok={ok}, expected_valid={expected_valid}; findings={vj.get('findings')}")
        if expected_valid:
            if rc != 0:
                failures.append(f"{name}: verify exit={rc}, expected 0")
            if fx["expected_warning_codes"] and not (vj.get("warnings", 0) > 0):
                failures.append(f"{name}: expected warnings, got {vj.get('warnings')}")
            if not fx["expected_warning_codes"] and vj.get("warnings", 0) != 0:
                failures.append(f"{name}: unexpected warnings {vj.get('warnings')}: {vj.get('findings')}")
        else:
            if rc != 1:
                failures.append(f"{name}: verify exit={rc}, expected 1")
            if vj.get("errors", 0) == 0:
                failures.append(f"{name}: invalid fixture but errors=0")

        # --- page / packet differential for valid fixtures ---
        if expected_valid:
            rc2, dj, err2 = run_json(exe, ["dump", path, "--json"])
            if dj is None:
                failures.append(f"{name}: dump --json failed (rc={rc2}, {err2[:120]})")
                continue
            exp_pages = exp["pages"]
            got_pages = dj["pages"]
            if len(got_pages) != len(exp_pages):
                failures.append(f"{name}: page count {len(got_pages)} != oracle {len(exp_pages)}")
            for i, (g, e) in enumerate(zip(got_pages, exp_pages)):
                for gk, ek in [
                    ("offset", "offset"),
                    ("total_len", "total_len"),
                    ("serial", "serial"),
                    ("sequence", "sequence"),
                    ("granule", "granule"),
                    ("flags", "flags"),
                    ("segments", "segments"),
                    ("payload_len", "payload_len"),
                ]:
                    if g[gk] != e[ek]:
                        failures.append(f"{name}: page {i} {gk}={g[gk]!r} != oracle {e[ek]!r}")
            # Packets: compare per stream in stream order.
            got_pkts = dj.get("packets", [])
            got_by_serial: dict[int, list[dict]] = {}
            for p in got_pkts:
                got_by_serial.setdefault(p["serial"], []).append(p)
            for s in exp["streams"]:
                serial = s["serial"]
                gp = got_by_serial.get(serial, [])
                ep = s["packets"]
                if len(gp) != len(ep):
                    failures.append(f"{name}: stream {serial} packet count {len(gp)} != oracle {len(ep)}")
                    continue
                for i, (g, e) in enumerate(zip(gp, ep)):
                    for gk, ek in [
                        ("length", "length"),
                        ("first_in_page", "first_in_page"),
                        ("last_in_page", "last_in_page"),
                        ("first_in_stream", "first_in_stream"),
                        ("last_in_stream", "last_in_stream"),
                        ("granule", "granule"),
                    ]:
                        if g[gk] != e[ek]:
                            failures.append(
                                f"{name}: stream {serial} packet {i} {gk}={g[gk]!r} != oracle {e[ek]!r}"
                            )
                    if "data_hex" in e and g.get("data_hex") != e["data_hex"]:
                        failures.append(f"{name}: stream {serial} packet {i} data_hex mismatch")
            rows.append(
                f"PASS {name:<28} verify=ok pages={len(got_pages)} streams={len(exp['streams'])} packets={len(got_pkts)}"
            )
        else:
            rows.append(
                f"PASS {name:<28} verify=rejected errors={vj.get('errors')} warnings={vj.get('warnings')}"
            )

    if not args.quiet:
        for r in rows:
            print(r)
    if failures:
        print("\nFAILURES:")
        for f in failures:
            print("  -", f)
        print(f"\nRESULT: FAIL ({len(failures)} problem(s))")
        return 1
    print(f"\nRESULT: PASS ({len(fixtures)} fixtures: verify classification + page/packet differential)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
