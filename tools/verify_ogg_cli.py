#!/usr/bin/env python3
"""Differential verification of the MoonBit Ogg implementation against the
independent oracle corpus in testdata/ogg/.

For every fixture in testdata/ogg/fixtures.json:
  * run `main.exe verify <file> --json` and require ok == expected_valid and
    exit 0/1 accordingly;
  * compare the verify findings' machine-readable codes with the oracle:
      - invalid fixtures: exact expected_error_codes (and warnings);
      - valid/warning-only fixtures: no errors and exact expected_warning_codes;
  * for valid/warning-only fixtures run `main.exe dump <file> --json` and
    compare every admissible page (offset, total_len, serial, sequence,
    granule, flags, segments, payload_len) with the oracle expected JSON;
  * compare reassembled packets per stream (length, flags, granule,
    data_hex for packets <= 64 bytes, sha256 for larger packets) and counts;
  * for valid fixtures (no junk), also require dump's page list to be
    complete (all oracle pages admissible).

Built-in negative/regression checks (not fixture files):
  * a grouped physical stream with a late BOS page (new stream's BOS after a
    data page while an earlier stream is still open) must be rejected by both
    the independent oracle and the CLI with error code `late_bos`;
  * the same file's `dump --json` must fail with exit 1 and an error object
    (not `packets: []` with exit 0);
  * legal all-BOS-first grouped and chained streams must remain accepted by
    both implementations.

Usage:  D:\\Miniconda\\python.exe tools/verify_ogg_cli.py [--exe PATH]
Exit 0 iff all checks pass. The last two lines are `RESULT: ...` and
`COUNTS: asserts=<N> commands=<N>` so the full-regression driver can assert
coverage did not shrink.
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
TMP_DIR = ROOT / "_build" / "tmp_verify_ogg_cli"
# V9: exact executed command / assertion counts for this script. Update both
# numbers if checks are added/removed; the script itself compares them and
# verify_all.py parses the trailing COUNTS line.
EXPECTED_COMMANDS = 46
EXPECTED_ASSERTIONS = 5383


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
    stats = {"asserts": 0, "commands": 0}

    def check(cond: bool, message: str) -> bool:
        stats["asserts"] += 1
        if not cond:
            failures.append(message)
        return bool(cond)

    def run_json(cli_args: list[str]) -> tuple[int, dict | None, str]:
        stats["commands"] += 1
        p = subprocess.run(
            [str(exe), *cli_args], capture_output=True, text=True, encoding="utf-8", errors="replace"
        )
        try:
            j = json.loads(p.stdout) if p.stdout.strip() else None
        except json.JSONDecodeError:
            j = None
        return p.returncode, j, p.stderr.strip()

    def codes_of(findings: list[dict], severity: str) -> list[str]:
        out: list[str] = []
        for f in findings:
            if f.get("severity") != severity:
                continue
            code = f.get("code")
            if not code:
                out.append("<missing-code>")
            elif code not in out:
                out.append(code)
        return out

    for fx in fixtures:
        name = fx["name"]
        expected_valid = fx["expected_valid"]
        exp = json.loads((ROOT / fx["expected_json"]).read_text(encoding="utf-8"))
        path = fx["path"]
        exp_error_codes = list(fx.get("expected_error_codes", exp.get("error_codes", [])))
        exp_warning_codes = list(fx.get("expected_warning_codes", exp.get("warning_codes", [])))
        # The manifest and the expected oracle JSON must agree with each other;
        # otherwise the corpus itself is inconsistent.
        check(
            sorted(exp_error_codes) == sorted(exp.get("error_codes", [])),
            f"{name}: manifest expected_error_codes {exp_error_codes} disagree with expected JSON {exp.get('error_codes')}",
        )
        check(
            sorted(exp_warning_codes) == sorted(exp.get("warning_codes", [])),
            f"{name}: manifest expected_warning_codes {exp_warning_codes} disagree with expected JSON {exp.get('warning_codes')}",
        )

        # --- verify classification + exact finding codes ------------------
        rc, vj, err = run_json(["verify", path, "--json"])
        if vj is None:
            check(False, f"{name}: verify --json did not return JSON (rc={rc}, stderr={err[:120]})")
            continue
        findings = vj.get("findings", [])
        got_error_codes = codes_of(findings, "error")
        got_warning_codes = codes_of(findings, "warning")
        ok = bool(vj.get("ok"))
        check(ok == expected_valid, f"{name}: verify ok={ok}, expected_valid={expected_valid}; findings={findings}")
        check(
            sorted(got_error_codes) == sorted(exp_error_codes),
            f"{name}: verify error_codes={got_error_codes} != expected {sorted(exp_error_codes)}",
        )
        check(
            sorted(got_warning_codes) == sorted(exp_warning_codes),
            f"{name}: verify warning_codes={got_warning_codes} != expected {sorted(exp_warning_codes)}",
        )
        if expected_valid:
            check(rc == 0, f"{name}: verify exit={rc}, expected 0")
            check(vj.get("errors", 0) == 0, f"{name}: valid fixture reported errors={vj.get('errors')}")
            check(
                vj.get("warnings", 0) == len(exp_warning_codes),
                f"{name}: verify warnings={vj.get('warnings')} != expected {len(exp_warning_codes)}",
            )
        else:
            check(rc == 1, f"{name}: verify exit={rc}, expected 1")
            check(vj.get("errors", 0) > 0, f"{name}: invalid fixture but errors=0")
            check(
                sorted(got_error_codes) == sorted(set(exp_error_codes)),
                f"{name}: invalid fixture error codes not exact: {got_error_codes}",
            )

        # --- page / packet differential for valid fixtures ----------------
        if expected_valid:
            rc2, dj, err2 = run_json(["dump", path, "--json"])
            if dj is None:
                check(False, f"{name}: dump --json failed (rc={rc2}, {err2[:120]})")
                continue
            exp_pages = exp["pages"]
            got_pages = dj.get("pages", [])
            check(len(got_pages) == len(exp_pages), f"{name}: page count {len(got_pages)} != oracle {len(exp_pages)}")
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
                    check(g.get(gk) == e.get(ek), f"{name}: page {i} {gk}={g.get(gk)!r} != oracle {e.get(ek)!r}")
            # Packets: compare per stream in stream order.
            got_pkts = dj.get("packets", [])
            got_by_serial: dict[int, list[dict]] = {}
            for p in got_pkts:
                got_by_serial.setdefault(p["serial"], []).append(p)
            for s in exp["streams"]:
                serial = s["serial"]
                gp = got_by_serial.get(serial, [])
                ep = s["packets"]
                if not check(len(gp) == len(ep), f"{name}: stream {serial} packet count {len(gp)} != oracle {len(ep)}"):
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
                        check(
                            g.get(gk) == e.get(ek),
                            f"{name}: stream {serial} packet {i} {gk}={g.get(gk)!r} != oracle {e.get(ek)!r}",
                        )
                    if "data_hex" in e:
                        check(
                            g.get("data_hex") == e["data_hex"],
                            f"{name}: stream {serial} packet {i} data_hex mismatch",
                        )
                    else:
                        # V6: packets longer than 64 bytes are compared by SHA-256.
                        check(
                            g.get("sha256") == e.get("sha256"),
                            f"{name}: stream {serial} packet {i} sha256 mismatch (got {g.get('sha256')!r}, oracle {e.get('sha256')!r})",
                        )
                        check("data_hex" not in g, f"{name}: stream {serial} packet {i} >64B should not inline data_hex")
            rows.append(
                f"PASS {name:<28} verify=ok codes=[] warnings={len(got_warning_codes)} pages={len(got_pages)} streams={len(exp['streams'])} packets={len(got_pkts)}"
            )
        else:
            rows.append(
                f"PASS {name:<28} verify=rejected errors={got_error_codes} warnings={got_warning_codes}"
            )

    # --- Built-in late-BOS / dump negative regression (B13, B8) ----------
    try:
        sys.path.insert(0, str(ROOT / "tools" / "oracle"))
        import ogg_oracle  # type: ignore

        TMP_DIR.mkdir(parents=True, exist_ok=True)
        A, B = 0x000A0A0A, 0x000B0B0B

        def page(serial, seq, payload, granule, flags=0):
            return ogg_oracle.encode_packets_page(serial, seq, [payload], granule, flags=flags)

        bos, eos = ogg_oracle.FLAG_BOS, ogg_oracle.FLAG_EOS
        late = b"".join([
            page(A, 0, b"a0", 1, bos),
            page(A, 1, b"a1", 2),
            page(B, 0, b"b0", 3, bos),
            page(B, 1, b"b1", 4, eos),
            page(A, 2, b"a2", 5, eos),
        ])
        grouped_ok = b"".join([
            page(A, 0, b"a0", 1, bos),
            page(B, 0, b"b0", 1, bos),
            page(A, 1, b"a1", 2, eos),
            page(B, 1, b"b1", 2, eos),
        ])
        chained_ok = b"".join([
            page(A, 0, b"a0", 1, bos),
            page(A, 1, b"a1", 2, eos),
            page(B, 0, b"b0", 1, bos),
            page(B, 1, b"b1", 2, eos),
        ])
        cases = [
            ("late_bos.ogg", late, False, ["late_bos"]),
            ("grouped_bos_first.ogg", grouped_ok, True, []),
            ("chained_bos_after_eos.ogg", chained_ok, True, []),
        ]
        for fname, blob, want_valid, want_codes in cases:
            p = TMP_DIR / fname
            p.write_bytes(blob)
            orep = ogg_oracle.analyze(blob, fname)
            check(orep["valid"] == want_valid, f"oracle {fname}: valid={orep['valid']} != {want_valid}; codes={orep['error_codes']}")
            check(
                sorted(orep["error_codes"]) == sorted(want_codes),
                f"oracle {fname}: error_codes={orep['error_codes']} != {want_codes}",
            )
            rc, vj, err = run_json(["verify", str(p), "--json"])
            if check(vj is not None, f"{fname}: verify --json not JSON (rc={rc}, stderr={err[:120]})"):
                assert vj is not None
                got_codes = codes_of(vj.get("findings", []), "error")
                check(bool(vj.get("ok")) == want_valid, f"{fname}: verify ok={vj.get('ok')} != {want_valid}")
                check(rc == (0 if want_valid else 1), f"{fname}: verify rc={rc} != {0 if want_valid else 1}")
                check(sorted(got_codes) == sorted(want_codes), f"{fname}: verify error_codes={got_codes} != {want_codes}")
            if fname == "late_bos.ogg":
                # B8: dump must not silently emit packets:[] + exit 0 when
                # structural verification / packet assembly fails.
                rc, dj, err = run_json(["dump", str(p), "--json"])
                if check(dj is not None, f"late_bos dump --json not JSON (rc={rc}, stderr={err[:120]})"):
                    assert dj is not None
                    check(rc == 1, f"late_bos dump exit={rc}, expected 1")
                    check(bool(dj.get("error")), f"late_bos dump --json missing error field: {sorted(dj.keys())}")
                    check("packets" not in dj, "late_bos dump --json must not emit packets on failure")
                    check(
                        "late_bos" in codes_of(dj.get("findings", []), "error"),
                        f"late_bos dump findings missing late_bos: {dj.get('findings')}",
                    )
            p.unlink(missing_ok=True)
        rows.append("PASS late_bos_negative              oracle+verify reject late BOS; grouped/chained legal; dump fails closed")
    except Exception as exc:  # noqa: BLE001 - report a broken negative regression as a failure
        check(False, f"late-BOS/dump negative regression crashed: {type(exc).__name__}: {exc}")

    # V9: coverage must not silently shrink: compare executed counts with the
    # constants at the top of this file (the COUNTS line reports both). This
    # meta-check is not itself counted as an assertion.
    if stats["commands"] != EXPECTED_COMMANDS or stats["asserts"] != EXPECTED_ASSERTIONS:
        failures.append(
            f"count mismatch: commands={stats['commands']} assertions={stats['asserts']} "
            f"!= expected {EXPECTED_COMMANDS}/{EXPECTED_ASSERTIONS}"
        )
    if not args.quiet:
        for r in rows:
            print(r)
    if failures:
        print("\nFAILURES:")
        for f in failures:
            print("  -", f)
        print(f"\nRESULT: FAIL ({len(failures)} problem(s))")
    else:
        print(f"\nRESULT: PASS ({len(fixtures)} fixtures: verify codes + page/packet differential + late-BOS/dump negative checks)")
    print(
        f"COUNTS: commands={stats['commands']} assertions={stats['asserts']} "
        f"expected_commands={EXPECTED_COMMANDS} expected_assertions={EXPECTED_ASSERTIONS}"
    )
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
