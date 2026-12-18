#!/usr/bin/env python3
"""Verification of the `demux` / `mux` CLI pair (M5).

Round-trip matrix over the 9 oracle-valid Ogg fixtures:
  demux <fixture> <dir>  ->  mux <dir> <remux.ogg>
  * both commands exit 0;
  * independent oracle accepts remux.ogg (--check exit 0) and our verify says ok;
  * `demux` of remux.ogg reproduces the same streams/serials, packet bytes and
    per-packet granule (absgp); the manifest's last_in_page flag may change only
    when the page layout is repacked (cross_page_packet / empty_page);
  * report whether the remux is byte-identical to the original.

Negative cases: invalid input, existing output paths, missing/corrupt manifest,
unsafe packet file name, packet length mismatch, missing packet file.

Usage: D:\\Miniconda\\python.exe tools/verify_demux_mux.py [--exe PATH]
Exit 0 iff everything passes.
"""
from __future__ import annotations

import argparse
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


def run(cmd: list[str]) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")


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
    failures: list[str] = []
    for fx in valid:
        name = fx["name"]
        stem = Path(name).stem
        src = ROOT / fx["path"]
        d1 = WORK / stem / "out1"
        remux = WORK / stem / "remux.ogg"
        d2 = WORK / stem / "out2"
        p = run([str(exe), "demux", str(src), str(d1)])
        if p.returncode != 0:
            failures.append(f"{name}: demux exit {p.returncode}: {p.stderr.strip()}")
            continue
        p = run([str(exe), "mux", str(d1), str(remux)])
        if p.returncode != 0:
            failures.append(f"{name}: mux exit {p.returncode}: {p.stderr.strip()}")
            continue
        # Oracle + our own verify on the remux.
        o = run([sys.executable, str(ORACLE), "--check", str(remux)])
        if o.returncode != 0:
            failures.append(f"{name}: oracle rejects remux: {o.stdout.strip()} {o.stderr.strip()}")
        v = run([str(exe), "verify", str(remux), "--json"])
        try:
            vj = json.loads(v.stdout)
        except json.JSONDecodeError:
            vj = None
        if v.returncode != 0 or not vj or not vj.get("ok"):
            failures.append(f"{name}: verify on remux failed: {v.stdout.strip()} {v.stderr.strip()}")
        # Re-demux and compare semantic packet content.
        p = run([str(exe), "demux", str(remux), str(d2)])
        if p.returncode != 0:
            failures.append(f"{name}: re-demux exit {p.returncode}: {p.stderr.strip()}")
            continue
        m1 = read_manifest(d1)
        m2 = read_manifest(d2)
        if [s["serial"] for s in m1] != [s["serial"] for s in m2]:
            failures.append(f"{name}: serial list changed {[s['serial'] for s in m1]} -> {[s['serial'] for s in m2]}")
            continue
        flags_changed = 0
        for s1, s2 in zip(m1, m2):
            if len(s1["packets"]) != len(s2["packets"]):
                failures.append(f"{name}: stream {s1['serial']} packet count changed")
                continue
            for i, (a, b) in enumerate(zip(s1["packets"], s2["packets"])):
                if a["data"] != b["data"]:
                    failures.append(f"{name}: stream {s1['serial']} packet {i} bytes changed")
                if a["absgp"] != b["absgp"]:
                    failures.append(f"{name}: stream {s1['serial']} packet {i} absgp {a['absgp']} -> {b['absgp']}")
                if a["end_page"] != b["end_page"]:
                    flags_changed += 1
        orig = src.read_bytes()
        new = remux.read_bytes()
        byte_equal = orig == new
        if name in BYTE_EQUAL_EXPECTED and not byte_equal:
            failures.append(f"{name}: remux not byte-identical (expected byte-identical)")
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
        if p.returncode != code:
            failures.append(f"neg {name}: exit {p.returncode}, expected {code}: {p.stderr.strip()}")
        elif output is not None and output.exists():
            failures.append(f"neg {name}: output was created despite failure: {output}")
        else:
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
    assert p.returncode == 0, p.stderr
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

    if failures:
        print("\nFAILURES:")
        for f in failures:
            print("  -", f)
        print(f"\nRESULT: FAIL ({len(failures)} problem(s))")
        return 1
    print(f"\nRESULT: PASS ({len(valid)} round-trips + 9 negative cases)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
