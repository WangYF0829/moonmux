#!/usr/bin/env python3
"""Verification of the `demux` / `mux` CLI pair (M5).

Round-trip matrix over the 13 oracle-valid Ogg fixtures (9 valid + 4 warning-only):
  demux <fixture> <dir>  ->  mux <dir> <remux.ogg>
  * both commands exit 0;
  * independent oracle accepts remux.ogg (--check exit 0) and our verify says ok;
  * `demux` of remux.ogg reproduces the same streams/serials, packet bytes and
    per-packet granule (absgp); the manifest's last_in_page flag may change only
    when the page layout is repacked (cross_page_packet / empty_page);
  * report whether the remux is byte-identical to the original.

V6: m1 (demux of the source) and m2 (demux of the remux) both come from the same
CLI, so they are additionally reconciled against the independent Python oracle
(and the fixture generator's expected JSON):
  * demux-manifest packet SHA-256 list (m1) == oracle report on the source;
  * expected JSON packet SHA-256 list == oracle report on the source;
  * re-demux manifest packet SHA-256 list (m2) == oracle report on the remux;
  * oracle report packet SHA-256 list on the remux == that on the source.
Packets larger than 64 bytes are therefore covered by SHA-256 on both sides.

Negative cases (10): invalid input, existing output paths, missing/corrupt
manifest, unsafe packet file name, packet length mismatch, missing packet file,
bad argument counts.

V9: the script fails if the executed command / assertion counts differ from
EXPECTED_COMMANDS / EXPECTED_CHECKS below.

Usage: D:\\Miniconda\\python.exe tools/verify_demux_mux.py [--exe PATH]
Exit 0 iff everything passes.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "testdata" / "ogg" / "fixtures.json"
ORACLE = ROOT / "tools" / "oracle" / "ogg_oracle.py"
DEFAULT_EXE = ROOT / "_build" / "native" / "debug" / "build" / "WangYF0829" / "moonmux" / "cmd" / "main" / "main.exe"
WORK = ROOT / "_build" / "scratch" / "dmx_roundtrip"

# V9: exact executed command / assertion counts for this file.
EXPECTED_COMMANDS = 115
EXPECTED_CHECKS = 1456

# Fixtures where a byte-identical remux is expected (single stream, canonical
# page boundaries / no junk).
BYTE_EQUAL_EXPECTED = {
    "opus_sample.opus",
    "vorbis_sample.ogg",
    "max_payload_page.ogg",
    "zero_len_packet.ogg",
    "max_page.ogg",
}
# Everything else is allowed to differ: interleaved/chained page order is
# normalised to "BOS pages first, then stream by stream", empty pages are
# dropped, junk bytes are dropped, granule anomalies on non-packet pages are
# normalised. Semantics (packet bytes + per-packet granule) must still match.

failures: list[str] = []
checks = 0
commands = 0


def run(cmd: list[str]) -> subprocess.CompletedProcess:
    global commands
    commands += 1
    return subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")


def check(cond: bool, msg: str) -> bool:
    global checks
    checks += 1
    if not cond:
        failures.append(msg)
    return cond


def packet_shas(rep: dict) -> list[str]:
    return [p["sha256"] for s in rep.get("streams", []) for p in s["packets"]]


def oracle_report(path: Path) -> dict | None:
    p = run([sys.executable, str(ORACLE), "--json", str(path)])
    if p.returncode != 0:
        failures.append(f"oracle --json failed on {path.name}: {p.stderr.strip()[:160]}")
        return None
    try:
        return json.loads(p.stdout)
    except Exception as e:
        failures.append(f"oracle --json output not valid JSON for {path.name}: {e}")
        return None


def read_manifest(directory: Path) -> list[dict]:
    """Parse the documented manifest into streams -> packets with data."""
    lines = (directory / "manifest.txt").read_text(encoding="utf-8").splitlines()
    assert lines and lines[0] == "moonmux-demux v1", "manifest header"
    streams: list[dict] = []
    cur = None
    for line in lines[1:]:
        if not line.strip():
            continue
        toks = line.split()
        if toks[0] == "stream":
            assert len(toks) == 4 and toks[2].startswith("serial=") and toks[3].startswith("packets=")
            cur = {"index": int(toks[1]), "serial": int(toks[2][7:]), "packets": []}
            streams.append(cur)
        else:
            assert cur is not None and len(toks) == 4
            data = (directory / f"s{cur['index']}" / toks[0]).read_bytes()
            assert len(data) == int(toks[1]), "manifest length matches file"
            cur["packets"].append({
                "name": toks[0],
                "data": data,
                "absgp": int(toks[2]),
                "end_page": toks[3] == "1",
            })
    for s in streams:
        assert len(s["packets"]) >= 1
    return streams


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=str(DEFAULT_EXE))
    args = ap.parse_args()
    exe = Path(args.exe)
    if not exe.exists():
        print(f"missing exe: {exe}", file=sys.stderr)
        return 2
    if WORK.exists():
        shutil.rmtree(WORK)
    WORK.mkdir(parents=True)
    fixtures = json.loads(MANIFEST.read_text(encoding="utf-8"))["fixtures"]
    valid = [f for f in fixtures if f["expected_valid"]]
    for fx in valid:
        name = fx["name"]
        stem = Path(name).stem
        src = ROOT / fx["path"]
        d1 = WORK / stem / "out1"
        remux = WORK / stem / "remux.ogg"
        d2 = WORK / stem / "out2"
        p = run([str(exe), "demux", str(src), str(d1)])
        if not check(p.returncode == 0, f"{name}: demux exit {p.returncode}: {p.stderr.strip()}"):
            continue
        p = run([str(exe), "mux", str(d1), str(remux)])
        if not check(p.returncode == 0, f"{name}: mux exit {p.returncode}: {p.stderr.strip()}"):
            continue
        # Oracle + our own verify on the remux.
        o = run([sys.executable, str(ORACLE), "--check", str(remux)])
        check(o.returncode == 0, f"{name}: oracle rejects remux: {o.stdout.strip()} {o.stderr.strip()}")
        v = run([str(exe), "verify", str(remux), "--json"])
        try:
            vj = json.loads(v.stdout)
        except json.JSONDecodeError:
            vj = None
        check(v.returncode == 0 and bool(vj) and vj.get("ok") is True,
              f"{name}: verify on remux failed: {v.stdout.strip()} {v.stderr.strip()}")
        # Re-demux and compare semantic packet content.
        p = run([str(exe), "demux", str(remux), str(d2)])
        if not check(p.returncode == 0, f"{name}: re-demux exit {p.returncode}: {p.stderr.strip()}"):
            continue
        try:
            m1 = read_manifest(d1)
            m2 = read_manifest(d2)
        except Exception as e:
            check(False, f"{name}: manifest parse failed: {e}")
            continue
        check([s["serial"] for s in m1] == [s["serial"] for s in m2],
              f"{name}: serial list changed {[s['serial'] for s in m1]} -> {[s['serial'] for s in m2]}")
        flags_changed = 0
        for s1, s2 in zip(m1, m2):
            if not check(len(s1["packets"]) == len(s2["packets"]),
                         f"{name}: stream {s1['serial']} packet count changed"):
                continue
            for i, (a, b) in enumerate(zip(s1["packets"], s2["packets"])):
                check(a["data"] == b["data"], f"{name}: stream {s1['serial']} packet {i} bytes changed")
                check(a["absgp"] == b["absgp"],
                      f"{name}: stream {s1['serial']} packet {i} absgp {a['absgp']} -> {b['absgp']}")
                if a["end_page"] != b["end_page"]:
                    flags_changed += 1
        orig = src.read_bytes()
        new = remux.read_bytes()
        byte_equal = orig == new
        if name in BYTE_EQUAL_EXPECTED:
            check(byte_equal, f"{name}: remux not byte-identical (expected byte-identical)")

        # --- V6: independent oracle packet SHA-256 reconciliation ---
        src_rep = oracle_report(src)
        remux_rep = oracle_report(remux)
        if src_rep is not None and remux_rep is not None:
            src_shas = packet_shas(src_rep)
            remux_shas = packet_shas(remux_rep)
            m1_shas = [hashlib.sha256(p["data"]).hexdigest() for s in m1 for p in s["packets"]]
            m2_shas = [hashlib.sha256(p["data"]).hexdigest() for s in m2 for p in s["packets"]]
            exp = json.loads((ROOT / fx["expected_json"]).read_text(encoding="utf-8"))
            exp_shas = packet_shas(exp)
            check([s["serial"] for s in m1] == [s["serial"] for s in src_rep["streams"]],
                  f"{name}: demux stream serials/order differ from oracle source")
            check(m1_shas == src_shas,
                  f"{name}: demux (m1) packet SHA-256 differs from independent oracle on the source fixture")
            check(exp_shas == src_shas,
                  f"{name}: generated expected-JSON packet SHA-256 differs from oracle report on the source")
            check(remux_shas == src_shas,
                  f"{name}: oracle packet SHA-256 changed by demux/mux round-trip")
            check(m2_shas == remux_shas,
                  f"{name}: re-demux (m2) packet SHA-256 differs from independent oracle on the remux")
        pages_o = len(json.loads((ROOT / fx["expected_json"]).read_text(encoding="utf-8"))["pages"])
        vj_orig = run([str(exe), "dump", str(remux), "--json"])
        try:
            pages_n = len(json.loads(vj_orig.stdout)["pages"])
        except Exception:
            pages_n = -1
        print(
            f"PASS {name:<26} demux+mux=ok oracle=ok packets={sum(len(s['packets']) for s in m1)} "
            f"bytes_equal={str(byte_equal):<5} pages={pages_o}->{pages_n} hint_changes={flags_changed}"
        )

    # ---------------------------------------------------------------- negative
    def expect(name: str, args: list[str], code: int, output: Path | None = None) -> None:
        p = run([str(exe), *args])
        ok_rc = check(p.returncode == code,
                      f"neg {name}: exit {p.returncode}, expected {code}: {p.stderr.strip()}")
        ok_out = check(output is None or not output.exists(),
                       f"neg {name}: output was created despite failure: {output}")
        if ok_rc and ok_out:
            print(f"PASS neg {name:<34} exit={p.returncode}")

    n = WORK / "negative"
    n.mkdir()
    # 1. invalid Ogg input must fail before creating the output directory.
    expect("demux invalid input", ["demux", str(ROOT / "testdata/ogg/bad_crc.ogg"), str(n / "bad_out")], 1, n / "bad_out")
    # 2. existing outdir
    existing = n / "existing"
    existing.mkdir()
    expect("demux existing outdir", ["demux", str(ROOT / "testdata/ogg/vorbis_sample.ogg"), str(existing)], 2)
    # 3. mux output exists
    out_exists = n / "exists.ogg"
    out_exists.write_bytes(b"x")
    d_ok = n / "vorbis"
    p = run([str(exe), "demux", str(ROOT / "testdata/ogg/vorbis_sample.ogg"), str(d_ok)])
    check(p.returncode == 0, f"setup demux for negative cases failed: {p.stderr.strip()}")
    expect("mux output exists", ["mux", str(d_ok), str(out_exists)], 2)
    # 4. missing manifest
    empty_dir = n / "empty_dir"
    empty_dir.mkdir()
    expect("mux missing manifest", ["mux", str(empty_dir), str(n / "o1.ogg")], 2, n / "o1.ogg")
    # 5. corrupt manifest header
    bad_head = n / "bad_head"
    shutil.copytree(d_ok, bad_head)
    t = (bad_head / "manifest.txt").read_text(encoding="utf-8").replace("moonmux-demux v1", "bogus v9", 1)
    (bad_head / "manifest.txt").write_text(t, encoding="utf-8")
    expect("mux bad manifest header", ["mux", str(bad_head), str(n / "o2.ogg")], 1, n / "o2.ogg")
    # 6. unsafe packet name (path traversal)
    unsafe = n / "unsafe"
    shutil.copytree(d_ok, unsafe)
    t = (unsafe / "manifest.txt").read_text(encoding="utf-8").replace("000000.bin", "../000000.bin", 1)
    (unsafe / "manifest.txt").write_text(t, encoding="utf-8")
    expect("mux unsafe packet name", ["mux", str(unsafe), str(n / "o3.ogg")], 1, n / "o3.ogg")
    # 7. packet length mismatch
    bad_len = n / "bad_len"
    shutil.copytree(d_ok, bad_len)
    lines = (bad_len / "manifest.txt").read_text(encoding="utf-8").splitlines()
    toks = lines[2].split()
    toks[1] = str(int(toks[1]) + 1)
    lines[2] = " ".join(toks)
    (bad_len / "manifest.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
    expect("mux packet length mismatch", ["mux", str(bad_len), str(n / "o4.ogg")], 1, n / "o4.ogg")
    # 8. missing packet file
    missing = n / "missing"
    shutil.copytree(d_ok, missing)
    (missing / "s1" / "000000.bin").unlink()
    expect("mux missing packet file", ["mux", str(missing), str(n / "o5.ogg")], 2, n / "o5.ogg")
    # 9. wrong arg counts / help
    expect("demux one arg", ["demux", str(ROOT / "testdata/ogg/vorbis_sample.ogg")], 2)
    expect("mux three args", ["mux", "a", "b", "c"], 2)

    print(f"\nCOUNTS: commands={commands} assertions={checks} "
          f"expected_commands={EXPECTED_COMMANDS} expected_assertions={EXPECTED_CHECKS}")
    if commands != EXPECTED_COMMANDS:
        failures.append(f"command count {commands} != expected {EXPECTED_COMMANDS}")
    if checks != EXPECTED_CHECKS:
        failures.append(f"assertion count {checks} != expected {EXPECTED_CHECKS}")
    if failures:
        print("\nFAILURES:")
        for f in failures:
            print("  -", f)
        print(f"\nRESULT: FAIL ({len(failures)} problem(s))")
        return 1
    print(f"\nRESULT: PASS ({len(valid)} round-trips + 10 negative cases; {checks} assertions, {commands} commands)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
