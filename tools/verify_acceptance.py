#!/usr/bin/env python3
"""Full acceptance / regression matrix for the rewritten moonmux (M7/M8).

Covers the rejection scenario and every implemented CLI command with REAL
media of different lengths and formats (60 ms .. 6 s Ogg Opus, 2.5 s Vorbis,
WAV, ffmpeg-produced Opus MP4):

  info / verify / dump / tags / demux / mux / remux / to-ogg / to-wav /
  cat / split / extract / tag / seek / chop

External checks: ffprobe / ffmpeg (portable install next to the workspace,
or FFMPEG_PATH / FFPROBE_PATH), the independent Ogg oracle, and our own
wav reader. Results are deterministic text; exit 0 iff everything passes.

V8: remuxed MP4s are decoded with ffmpeg and checked against ffmpeg's own
`-c:a copy -f mp4` reference for the same source.  This matters for Opus-in-MP4:
ffmpeg leaves the container padding in the decoded PCM (60 ms -> 5448 frames,
not the 2880 Ogg content frames; ffmpeg's own m4a decodes to 5448 too, see M7),
so the assertion is decoder-for-decoder (same frame count + PCM), never
"decoded frames == Ogg content frames".

V9: the suite fails if the executed command / assertion counts differ from
EXPECTED_COMMANDS / EXPECTED_CHECKS below, so coverage shrinkage is not silent.

V10 note: `wav_oracle.py --check`'s fuzz 6/6 runs on the Python oracle parser;
the MoonBit WAV parser has separate no-panic tests (64 deterministic random
buffers + all-byte mutations in wav/wav_errors_test.mbt).

Usage: D:\\Miniconda\\python.exe tools/verify_acceptance.py [--exe PATH]
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MEDIA = ROOT / "testdata" / "media"


def shown(p) -> str:
    """Path without personal/local prefixes for logs."""
    try:
        return os.path.relpath(str(p), str(ROOT))
    except Exception:
        return Path(p).name


def scrub(s: str) -> str:
    """Remove local username/home paths from captured text."""
    s = s.replace(str(ROOT), "<repo>").replace(str(ROOT.parent), "<workspace>")
    return re.sub(r"C:\\Users\\[^\\\s'\"]+", "<user>", s)
ORACLE = ROOT / "tools" / "oracle" / "ogg_oracle.py"
FFMPEG_CANDIDATES = [
    ROOT.parent / "ffmpeg" / "bin" / "ffmpeg.exe",
    Path(r"D:\ffmpeg\bin\ffmpeg.exe"),
]
FFPROBE_CANDIDATES = [
    ROOT.parent / "ffmpeg" / "bin" / "ffprobe.exe",
    Path(r"D:\ffmpeg\bin\ffprobe.exe"),
]
EXE_CANDIDATES = [
    ROOT / "_build" / "native" / "debug" / "build" / "WangYF0829" / "moonmux" / "cmd" / "main" / "main.exe",
    ROOT / "_build" / "native" / "debug" / "build" / "cmd" / "main" / "main.exe",
]
WORK = ROOT / "_build" / "scratch" / "acceptance_matrix"

# V9: exact executed command / assertion counts for this file.  Update these
# together with any assertion that is added/removed; `main` fails otherwise.
EXPECTED_COMMANDS = 205
EXPECTED_CHECKS = 479

failures: list[str] = []
checks = 0
commands = 0


def find_tool(env_name: str, name: str, candidates: list[Path]) -> str | None:
    import os
    v = os.environ.get(env_name)
    if v and Path(v).exists():
        return str(v)
    w = shutil.which(name)
    if w:
        return w
    for c in candidates:
        if c.exists():
            return str(c)
    return None


def run(args: list[str], timeout: int = 600) -> subprocess.CompletedProcess:
    global commands
    commands += 1
    try:
        p = subprocess.run([str(a) for a in args], capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=timeout)
    except subprocess.TimeoutExpired:
        # Pure-MoonBit Vorbis decoding can be very slow on a loaded machine.
        # Report a normal failing CompletedProcess instead of crashing the suite.
        return subprocess.CompletedProcess([str(a) for a in args], 124, "", f"TIMEOUT after {timeout}s")
    if p.returncode not in (0, 1, 2):
        failures.append(f"exit code {p.returncode} (expected 0/1/2): {' '.join(str(a) for a in args)[:160]}")
    return p


def check(cond: bool, msg: str) -> bool:
    global checks
    checks += 1
    if not cond:
        failures.append(msg)
    return cond


def jrun(exe: str, args: list[str]) -> tuple[int, dict | None, subprocess.CompletedProcess]:
    p = run([exe, *args])
    try:
        j = json.loads(p.stdout)
    except Exception:
        j = None
    return p.returncode, j, p


def oracle_report(path: Path) -> dict:
    p = run([sys.executable, str(ORACLE), "--json", str(path)])
    if p.returncode != 0:
        failures.append(f"oracle failed on {path.name}: {p.stderr[:120]}")
        return {}
    return json.loads(p.stdout)


def oracle_check(path: Path) -> bool:
    p = run([sys.executable, str(ORACLE), "--check", str(path)])
    return p.returncode == 0


def packet_shas(rep: dict) -> list[str]:
    return [p["sha256"] for s in rep.get("streams", []) for p in s["packets"]]


def read_wav(path: Path):
    w = wave.open(str(path), "rb")
    n, c, sw, rate = w.getnframes(), w.getnchannels(), w.getsampwidth(), w.getframerate()
    d = w.readframes(n)
    w.close()
    return n, c, sw, rate, d


def wav_ints(data: bytes, sw: int) -> list[int]:
    if sw == 2:
        return list(struct.unpack("<%dh" % (len(data) // 2), data))
    if sw == 3:
        out = []
        for i in range(0, len(data), 3):
            v = data[i] | (data[i + 1] << 8) | (data[i + 2] << 16)
            if v & 0x800000:
                v -= 0x1000000
            out.append(v)
        return out
    raise ValueError(f"unexpected sample width {sw}")


def ffmpeg_decode(ffmpeg: str, src: Path, dst: Path) -> bool:
    p = run([ffmpeg, "-v", "error", "-nostdin", "-y", "-i", str(src), str(dst)])
    return p.returncode == 0


def ffprobe_json(ffprobe: str, path: Path, extra: list[str] | None = None) -> dict | None:
    args = [ffprobe, "-v", "error", "-of", "json"]
    args += extra or []
    args += [str(path)]
    p = run(args)
    if p.returncode != 0:
        return None
    try:
        return json.loads(p.stdout)
    except Exception:
        return None


def wav_compare_with_ffmpeg(ffmpeg: str, src: Path, ours: Path, max_diff: int, mean_limit: float, tag: str,
                            allow_frame_mismatch: bool = False) -> None:
    ref = WORK / "ref.wav"
    if not check(ffmpeg_decode(ffmpeg, src, ref), f"{tag}: ffmpeg reference decode failed"):
        return
    n1, c1, sw1, r1, d1 = read_wav(ours)
    n2, c2, sw2, r2, d2 = read_wav(ref)
    if allow_frame_mismatch:
        check(c1 == c2 and sw1 == sw2 and r1 == r2,
              f"{tag}: WAV channel/rate/width mismatch ours=({n1},{c1},{sw1},{r1}) ffmpeg=({n2},{c2},{sw2},{r2})")
    else:
        check(n1 == n2 and c1 == c2 and sw1 == sw2 and r1 == r2,
              f"{tag}: WAV header mismatch ours=({n1},{c1},{sw1},{r1}) ffmpeg=({n2},{c2},{sw2},{r2})")
    if c1 == c2 and sw1 == sw2 == 2:
        m = min(n1, n2)
        a = struct.unpack("<%dh" % (m * c1), d1[: m * c1 * 2])
        b = struct.unpack("<%dh" % (m * c2), d2[: m * c2 * 2])
        diffs = [abs(x - y) for x, y in zip(a, b)]
        mx, mean = max(diffs), sum(diffs) / len(diffs)
        check(mx <= max_diff and mean <= mean_limit,
              f"{tag}: PCM differs from ffmpeg decode: max={mx} mean={mean:.3f} (limits {max_diff}/{mean_limit})")
        print(f"      PCM vs ffmpeg: frames={n1} ch={c1} max_diff={mx} mean_diff={mean:.3f}"
              + (f" (ffmpeg emits {n2} frames)" if n1 != n2 else ""))


def ffmpeg_m4a_reference(ffmpeg: str, src: Path, dst: Path) -> bool:
    """Make an independent MP4 reference with ffmpeg's own muxer (packet copy)."""
    p = run([ffmpeg, "-v", "error", "-nostdin", "-y", "-i", str(src),
             "-map", "0:a:0", "-c:a", "copy", "-f", "mp4", str(dst)])
    return p.returncode == 0 and dst.exists()


def pcm_compare(ours: Path, ref: Path, max_diff: int, mean_limit: float, tag: str) -> tuple[int, int, float, float]:
    """Compare two decoded 16-bit WAVs and assert same header, frame count, PCM."""
    n1, c1, sw1, r1, d1 = read_wav(ours)
    n2, c2, sw2, r2, d2 = read_wav(ref)
    check(n1 == n2, f"{tag}: frame count {n1} != reference {n2}")
    check(c1 == c2 and sw1 == sw2 == 2 and r1 == r2,
          f"{tag}: WAV header mismatch ours=({n1},{c1},{sw1},{r1}) ref=({n2},{c2},{sw2},{r2})")
    if c1 != c2 or sw1 != sw2 or sw1 != 2 or r1 != r2:
        return n1, n2, -1.0, -1.0
    m = min(n1, n2)
    a = struct.unpack("<%dh" % (m * c1), d1[: m * c1 * 2])
    b = struct.unpack("<%dh" % (m * c2), d2[: m * c2 * 2])
    diffs = [abs(x - y) for x, y in zip(a, b)]
    mx = float(max(diffs)) if diffs else 0.0
    mean = (sum(diffs) / len(diffs)) if diffs else 0.0
    check(mx <= max_diff and mean <= mean_limit,
          f"{tag}: PCM differs from reference: max={mx:g} mean={mean:.3f} (limits {max_diff}/{mean_limit})")
    print(f"      PCM vs MP4 reference: frames={n1}/{n2} ch={c1} max_diff={mx:g} mean_diff={mean:.3f}")
    return n1, n2, mx, mean


def main() -> int:
    global checks
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=None)
    args = ap.parse_args()
    exe = args.exe or next((str(p) for p in EXE_CANDIDATES if p.exists()), None)
    ffmpeg = find_tool("FFMPEG_PATH", "ffmpeg", FFMPEG_CANDIDATES)
    ffprobe = find_tool("FFPROBE_PATH", "ffprobe", FFPROBE_CANDIDATES)
    if not exe:
        print("missing main.exe; build with: moon build --deny-warn --target native cmd/main", file=sys.stderr)
        return 2
    if not ffmpeg or not ffprobe:
        print("missing ffmpeg/ffprobe (place portable build in ../ffmpeg/bin or set FFMPEG_PATH/FFPROBE_PATH)", file=sys.stderr)
        return 2
    if WORK.exists():
        shutil.rmtree(WORK)
    WORK.mkdir(parents=True)
    print(f"exe: {shown(exe)}")
    print(f"ffmpeg: {shown(ffmpeg)}")
    print(f"ffprobe: {shown(ffprobe)}\n")

    # ------------------------------------------------------------------ A: Opus
    opus_cases = [
        ("opus_60ms_celt_mono.ogg", 60, 2880, 2),
        ("opus_500ms_celt_mono.ogg", 500, 24000, 9),
        ("opus_1s_20ms_mono.ogg", 1000, 48000, 51),
        ("opus_3s_celt_mono.ogg", 3000, 144000, 51),
        ("../../testdata/ogg/opus_sample.opus", 6000, 288000, 301),
    ]
    print("== A. Ogg Opus (60 ms, 500 ms, 1 s, 3 s, 6 s): all read/remux/decode commands ==")
    for name, ms, frames, audio_packets in opus_cases:
        src = (MEDIA / name).resolve()
        tag = src.name
        case = WORK / (tag + ".d")
        case.mkdir()
        expected = oracle_report(src)
        print(f"  - {tag}: expected {ms} ms / {frames} frames / {audio_packets} audio packets; oracle pages={expected.get('pages_total')} packets={expected.get('packets_total')}")
        check(expected.get("valid") is True, f"{tag}: oracle says source is not valid")

        # info / verify / dump / tags
        rc, info, p = jrun(exe, ["info", str(src), "--json"])
        check(rc == 0 and info is not None, f"{tag}: info --json failed (rc={rc}) {p.stderr[:120]}")
        if info:
            st = info["streams"][0]
            check(info["container"] == "ogg" and info["pages"] == expected["pages_total"], f"{tag}: info container/pages mismatch")
            check(st["duration_ms"] == ms, f"{tag}: info duration_ms={st.get('duration_ms')} != {ms}")
            check(st["packets"] == expected["packets_total"], f"{tag}: info packets mismatch")
        rc, vj, p = jrun(exe, ["verify", str(src), "--json"])
        check(rc == 0 and vj and vj.get("ok") is True, f"{tag}: verify failed")
        rc, dj, p = jrun(exe, ["dump", str(src), "--json"])
        check(rc == 0 and dj is not None and len(dj.get("pages", [])) == expected["pages_total"], f"{tag}: dump page count")
        if dj:
            for gp, ep in zip(dj["pages"], expected["pages"]):
                for k in ("serial", "sequence", "granule", "flags", "segments", "payload_len"):
                    check(gp[k] == ep[k], f"{tag}: page {gp.get('index')} {k} mismatch")
        p = run([exe, "tags", str(src)])
        check(p.returncode == 0 and "vendor:" in p.stdout, f"{tag}: tags failed")

        # demux -> mux
        d1 = case / "demux"
        p = run([exe, "demux", str(src), str(d1)])
        check(p.returncode == 0, f"{tag}: demux failed: {p.stderr[:120]}")
        muxed = case / "muxed.ogg"
        p = run([exe, "mux", str(d1), str(muxed)])
        check(p.returncode == 0, f"{tag}: mux failed: {p.stderr[:120]}")
        if muxed.exists():
            check(oracle_check(muxed), f"{tag}: oracle rejects muxed Ogg")
            check(packet_shas(oracle_report(muxed)) == packet_shas(expected), f"{tag}: demux/mux changed packets")

        # remux -> MP4 -> to-ogg
        m4a = case / "out.m4a"
        p = run([exe, "remux", str(src), str(m4a)])
        check(p.returncode == 0, f"{tag}: remux failed: {p.stderr[:160]}")
        if m4a.exists():
            rc, mj, _ = jrun(exe, ["info", str(m4a), "--json"])
            check(rc == 0 and mj and mj.get("container") == "mp4", f"{tag}: info mp4 failed")
            if mj and mj.get("tracks"):
                t = mj["tracks"][0]
                check(t["codec"] == "Opus" and t["channels"] == 1, f"{tag}: mp4 track not Opus mono")
                check(t["samples"] == audio_packets, f"{tag}: mp4 samples={t['samples']} != {audio_packets}")
                check(t["content_samples"] == frames and t["duration_ms"] == ms, f"{tag}: mp4 content_samples/duration mismatch {t['content_samples']}/{t['duration_ms']}")
                check(t["total_samples"] == frames + t["pre_skip"], f"{tag}: mp4 total_samples != frames+pre_skip")
            pj = ffprobe_json(ffprobe, m4a, ["-show_entries", "format=format_name,duration:stream=codec_name,channels,sample_rate,nb_frames,duration"])
            check(pj is not None, f"{tag}: ffprobe rejects remuxed MP4")
            if pj:
                check("mp4" in pj["format"]["format_name"], f"{tag}: ffprobe format not mp4")
                check(abs(float(pj["format"]["duration"]) * 1000 - ms) < 2, f"{tag}: ffprobe duration {pj['format']['duration']} != {ms} ms")
                st = pj["streams"][0]
                check(st["codec_name"] == "opus" and int(st["channels"]) == 1 and int(st["sample_rate"]) == 48000, f"{tag}: ffprobe stream mismatch")
                check(st.get("nb_frames") == str(audio_packets), f"{tag}: ffprobe nb_frames={st.get('nb_frames')} != {audio_packets}")
            m4a_dec = case / "m4a_dec.wav"
            if ffmpeg_decode(ffmpeg, m4a, m4a_dec):
                n, c, sw, rate, _ = read_wav(m4a_dec)
                check(n > 0, f"{tag}: ffmpeg decode of MP4 produced zero frames")
                check(c == 1 and sw == 2 and rate == 48000,
                      f"{tag}: ffmpeg MP4 decode header {c}ch/{sw * 8}bit/{rate}Hz")
                # V8 / M7: compare with ffmpeg's own copy-remuxed MP4, not with
                # the Ogg content frame count (padding is left in by ffmpeg:
                # 60 ms -> 5448 decoded frames for both muxers).
                ref_m4a = case / "ffref.m4a"
                ref_dec = case / "ffref_dec.wav"
                if check(ffmpeg_m4a_reference(ffmpeg, src, ref_m4a)
                         and ffmpeg_decode(ffmpeg, ref_m4a, ref_dec),
                         f"{tag}: ffmpeg MP4 reference (copy remux + decode) failed"):
                    rn, rc_, rsw, rrate, _ = read_wav(ref_dec)
                    check(n == rn,
                          f"{tag}: ffmpeg decoded our MP4 to {n} frames vs its own MP4 reference {rn} "
                          f"(M7 Opus-in-MP4 padding; Ogg content={frames})")
                    check(n >= frames and rn >= frames,
                          f"{tag}: ffmpeg MP4 decode {n}/{rn} frames truncated below content {frames}")
                    pcm_compare(m4a_dec, ref_dec, 4, 1.0, f"{tag} MP4 vs ffmpeg MP4 reference")
            else:
                check(False, f"{tag}: ffmpeg cannot decode remuxed MP4")
            back = case / "back.ogg"
            p = run([exe, "to-ogg", str(m4a), str(back)])
            check(p.returncode == 0, f"{tag}: to-ogg failed: {p.stderr[:160]}")
            if back.exists():
                check(oracle_check(back), f"{tag}: oracle rejects to-ogg output")
                brep = oracle_report(back)
                orig = packet_shas(expected)
                got = packet_shas(brep)
                check(len(got) == len(orig), f"{tag}: to-ogg packet count {len(got)} != {len(orig)}")
                check(got[0] == orig[0], f"{tag}: OpusHead changed in remux roundtrip")
                check(got[2:] == orig[2:], f"{tag}: audio packets changed in remux/to-ogg roundtrip")

        # to-wav 16 / 24
        for bits, sw in ((16, 2), (24, 3)):
            w = case / f"out{bits}.wav"
            p = run([exe, "to-wav", str(src), str(w), str(bits)])
            check(p.returncode == 0 and w.exists(), f"{tag}: to-wav {bits} failed: {p.stderr[:160]}")
            if w.exists():
                n, c, s, rate, _ = read_wav(w)
                check(n == frames and c == 1 and s == sw and rate == 48000,
                      f"{tag}: to-wav {bits} header frames={n} ch={c} sw={s} rate={rate}")
                check(n * 1000 // 48000 == ms, f"{tag}: to-wav {bits} duration {n} frames != {ms} ms")
                if bits == 16:
                    wav_compare_with_ffmpeg(ffmpeg, src, w, max_diff=4, mean_limit=1.0, tag=f"{tag} to-wav")
        print("    PASS")

    # -------------------------------------------------------------- B: Vorbis
    print("\n== B. Ogg Vorbis (1 s real, 2.5 s stereo): info/verify/dump/tags/demux/mux/to-wav ==")
    vorbis_cases = [
        ("../../testdata/ogg/vorbis_sample.ogg", 1000, 44100, 2, 44100),
        ("vorbis_2500ms_stereo.ogg", 2500, 44100, 2, 110250),
    ]
    for name, ms, rate, ch, frames in vorbis_cases:
        src = (MEDIA / name).resolve()
        tag = src.name
        case = WORK / (tag + ".d")
        case.mkdir()
        expected = oracle_report(src)
        print(f"  - {tag}: {ms} ms / {frames} frames / {ch}ch/{rate}")
        rc, info, _ = jrun(exe, ["info", str(src), "--json"])
        check(rc == 0 and info and info["streams"][0]["duration_ms"] == ms, f"{tag}: info duration")
        rc, vj, _ = jrun(exe, ["verify", str(src), "--json"])
        check(rc == 0 and vj and vj.get("ok") is True, f"{tag}: verify")
        rc, dj, _ = jrun(exe, ["dump", str(src), "--json"])
        check(rc == 0 and dj and len(dj["pages"]) == expected["pages_total"], f"{tag}: dump")
        p = run([exe, "tags", str(src)])
        check(p.returncode == 0 and "vendor:" in p.stdout, f"{tag}: tags")
        d1 = case / "demux"
        p = run([exe, "demux", str(src), str(d1)])
        check(p.returncode == 0, f"{tag}: demux")
        muxed = case / "muxed.ogg"
        p = run([exe, "mux", str(d1), str(muxed)])
        check(p.returncode == 0, f"{tag}: mux")
        if muxed.exists():
            check(oracle_check(muxed), f"{tag}: oracle rejects muxed")
            check(packet_shas(oracle_report(muxed)) == packet_shas(expected), f"{tag}: demux/mux changed packets")
        # remux must reject Vorbis cleanly (no mp4 container for Vorbis here).
        p = run([exe, "remux", str(src), str(case / "no.m4a")])
        check(p.returncode == 1 and not (case / "no.m4a").exists(), f"{tag}: remux should reject Vorbis without output")
        for bits, sw in ((16, 2), (24, 3)):
            w = case / f"out{bits}.wav"
            p = run([exe, "to-wav", str(src), str(w), str(bits)])
            check(p.returncode == 0 and w.exists(), f"{tag}: to-wav {bits} failed: {p.stderr[:160]}")
            if w.exists():
                n, c, s, r, _ = read_wav(w)
                check(n == frames and c == ch and s == sw and r == rate,
                      f"{tag}: to-wav {bits} header frames={n} ch={c} sw={s} rate={r}")
                if bits == 16:
                    # Independent Vorbis decoder (moonvorbis vs ffmpeg's).
                    # Our output follows the Ogg granule (44100) and matches
                    # ffmpeg for the ffmpeg-encoded 2.5 s fixture. For the
                    # legacy vorbis_sample.ogg, ffmpeg drops 128 trailing
                    # frames (43972) and the first/last blocks differ between
                    # the two decoders; mid-stream they agree (~3.6 LSB mean).
                    if tag == "vorbis_sample.ogg":
                        wav_compare_with_ffmpeg(ffmpeg, src, w, max_diff=1500, mean_limit=60.0,
                                                tag=f"{tag} to-wav", allow_frame_mismatch=True)
                    else:
                        wav_compare_with_ffmpeg(ffmpeg, src, w, max_diff=400, mean_limit=6.0, tag=f"{tag} to-wav")
        print("    PASS")

    # ------------------------------------------------------ C: WAV / MP4 info
    print("\n== C. WAV and MP4 info ==")
    for name, exp_ch, exp_frames, exp_rate in [
        ("sine_500ms_stereo.wav", 2, 22050, 44100),
        ("../../testdata/wav/pop.wav", 1, 100, 44100),
    ]:
        src = (MEDIA / name).resolve()
        rc, ij, p = jrun(exe, ["info", str(src), "--json"])
        check(rc == 0 and ij and ij.get("container") == "wav", f"{src.name}: info --json not wav")
        if ij:
            check(ij["channels"] == exp_ch and ij["frames"] == exp_frames and ij["sample_rate"] == exp_rate,
                  f"{src.name}: wav info channels/frames/rate mismatch: {ij}")
        print(f"  - {src.name}: wav frames={ij.get('frames') if ij else '?'}")
    m4a = MEDIA / "opus_60ms_ffmpeg.m4a"
    rc, mj, p = jrun(exe, ["info", str(m4a), "--json"])
    check(rc == 0 and mj and mj.get("container") == "mp4", "ffmpeg m4a: info not mp4")
    if mj and mj.get("tracks"):
        t = mj["tracks"][0]
        check(t["codec"] == "Opus" and t["samples"] == 2 and t["content_samples"] == 2880 and t["duration_ms"] == 60,
              f"ffmpeg m4a: info track mismatch {t}")
    back = WORK / "ffmpeg_m4a_back.ogg"
    p = run([exe, "to-ogg", str(m4a), str(back)])
    check(p.returncode == 0 and back.exists() and oracle_check(back), "ffmpeg m4a: to-ogg failed")
    if back.exists():
        orig = packet_shas(oracle_report(MEDIA / "opus_60ms_celt_mono.ogg"))
        got = packet_shas(oracle_report(back))
        check(got[:1] == orig[:1] and got[2:] == orig[2:], "ffmpeg m4a: to-ogg audio/OpusHead mismatch")
    print("  - ffmpeg-produced Opus MP4: info + to-ogg OK")

    # ------------------------------------------------------- D: editing commands
    print("\n== D. cat / split / extract / tag / seek / chop ==")
    f60 = MEDIA / "opus_60ms_celt_mono.ogg"
    f500 = MEDIA / "opus_500ms_celt_mono.ogg"
    f3s = MEDIA / "opus_3s_celt_mono.ogg"
    # cat with distinct serials
    cat1 = WORK / "cat1.ogg"
    p = run([exe, "cat", str(f60), str(f500), str(f3s), str(cat1)])
    check(p.returncode == 0, f"cat distinct: {p.stderr[:120]}")
    if cat1.exists():
        check(oracle_check(cat1), "cat distinct: oracle rejects output")
        rep = oracle_report(cat1)
        expected_shas = []
        for f in (f60, f500, f3s):
            expected_shas += packet_shas(oracle_report(f))
        check(packet_shas(rep) == expected_shas, "cat distinct: packet sequence changed")
        check(ffmpeg_decode(ffmpeg, cat1, WORK / "cat1_dec.wav"), "cat distinct: ffmpeg decode failed")
    # cat with colliding serials (same file twice)
    cat2 = WORK / "cat2.ogg"
    p = run([exe, "cat", str(f60), str(f60), str(cat2)])
    check(p.returncode == 0, f"cat collision: {p.stderr[:120]}")
    if cat2.exists():
        check(oracle_check(cat2), "cat collision: oracle rejects output")
        rep = oracle_report(cat2)
        check(rep["streams_total"] == 2, f"cat collision: expected 2 streams, got {rep.get('streams_total')}")
        exp = packet_shas(oracle_report(f60)) * 2
        check(packet_shas(rep) == exp, "cat collision: packet sequence changed")
    # split chained, split single
    chained = ROOT / "testdata" / "ogg" / "chained.ogg"
    spdir = WORK / "split_chained"
    p = run([exe, "split", str(chained), str(spdir)])
    check(p.returncode == 0, f"split chained: {p.stderr[:120]}")
    if spdir.exists():
        parts = sorted(spdir.glob("part*.ogg"))
        check(len(parts) == 2, f"split chained: expected 2 parts, got {len(parts)}")
        check(b"".join(x.read_bytes() for x in parts) == chained.read_bytes(), "split chained: parts are not byte-exact")
        check(all(oracle_check(x) for x in parts), "split chained: oracle rejects a part")
    sp1 = WORK / "split_single"
    p = run([exe, "split", str(f60), str(sp1)])
    check(p.returncode == 0 and (sp1 / "part1.ogg").exists() and (sp1 / "part1.ogg").read_bytes() == f60.read_bytes(),
          "split single: part1 is not byte-identical to input")
    # extract streams from multi_stream + single
    multi = ROOT / "testdata" / "ogg" / "multi_stream.ogg"
    mrep = oracle_report(multi)
    for n, s in enumerate(mrep["streams"], 1):
        out = WORK / f"extract_{n}.ogg"
        p = run([exe, "extract", str(multi), str(n), str(out)])
        check(p.returncode == 0 and out.exists(), f"extract {n}: failed")
        if out.exists():
            check(oracle_check(out), f"extract {n}: oracle rejects")
            erep = oracle_report(out)
            check(packet_shas(erep) == [q["sha256"] for q in s["packets"]], f"extract {n}: packets differ")
    ex1 = WORK / "extract_single.ogg"
    p = run([exe, "extract", str(f60), "1", str(ex1)])
    check(p.returncode == 0 and ex1.exists() and ex1.read_bytes() == f60.read_bytes(), "extract single: not byte-identical")
    # tag add / delete on Opus and Vorbis
    for src, tagname in ((f60, "opus"), (MEDIA / "vorbis_2500ms_stereo.ogg", "vorbis")):
        tagged = WORK / f"tagged_{tagname}.ogg"
        p = run([exe, "tag", str(src), str(tagged), "TITLE=月光", "ARTIST=示例作者"])
        check(p.returncode == 0 and tagged.exists(), f"tag {tagname}: failed: {p.stderr[:120]}")
        if tagged.exists():
            check(oracle_check(tagged), f"tag {tagname}: oracle rejects")
            p = run([exe, "tags", str(tagged)])
            check("TITLE=月光" in p.stdout and "ARTIST=示例作者" in p.stdout, f"tag {tagname}: comments missing")
            o = packet_shas(oracle_report(src))
            t = packet_shas(oracle_report(tagged))
            check(o[0] == t[0] and o[2:] == t[2:], f"tag {tagname}: header/audio packets changed")
            check(o[1] != t[1], f"tag {tagname}: comment packet unchanged")
            deleted = WORK / f"tagged_{tagname}_del.ogg"
            p = run([exe, "tag", str(tagged), str(deleted), "TITLE="])
            check(p.returncode == 0 and deleted.exists(), f"tag {tagname} delete: failed")
            if deleted.exists():
                check(oracle_check(deleted), f"tag {tagname} delete: oracle rejects")
                p = run([exe, "tags", str(deleted)])
                check("TITLE=" not in p.stdout and "ARTIST=示例作者" in p.stdout, f"tag {tagname} delete: TITLE still present")
    # seek
    for src, target, seg, expect_ok in [
        (f3s, "1500", None, True),
        (f60, "30", None, True),
        (chained, "500", "2", True),
        (chained, "500", "9", False),
    ]:
        args = [exe, "seek", str(src), target] + ([seg] if seg else [])
        p = run(args)
        if expect_ok:
            check(p.returncode == 0 and "time_ms=" in p.stdout and "offset=" in p.stdout, f"seek {' '.join(args[2:])}: failed")
        else:
            check(p.returncode == 1, "seek out-of-range segment should exit 1")
    # chop 60ms (exact), 3s (page precision), Vorbis 2.5s
    for src, start, end, tag in [
        (f60, "0", "60", "chop60"),
        (f3s, "1000", "2000", "chop3s"),
        (f3s, "2000", "4000", "chop3s_late"),  # drops audio pages before `a` -> exercises sequence renumbering
        (MEDIA / "vorbis_2500ms_stereo.ogg", "500", "1500", "chopvorbis"),
    ]:
        out = WORK / f"{tag}.ogg"
        p = run([exe, "chop", str(src), str(out), start, end])
        check(p.returncode == 0 and out.exists(), f"{tag}: failed: {p.stderr[:160]}")
        if out.exists():
            check(oracle_check(out), f"{tag}: oracle rejects")
            pj = ffprobe_json(ffprobe, out, ["-show_entries", "format=duration"])
            check(pj is not None, f"{tag}: ffprobe rejects")
            check(ffmpeg_decode(ffmpeg, out, WORK / f"{tag}_dec.wav"), f"{tag}: ffmpeg decode failed")
            if pj:
                d = float(pj["format"]["duration"])
                print(f"  - {tag}: output {out.stat().st_size} B, ffprobe duration {d:.3f} s (requested {int(start)}..{int(end)} ms, page precision)")
                check(d > 0.0, f"{tag}: zero duration")
                if tag == "chop60":
                    check(abs(d - 0.06) < 0.002, f"chop60: duration {d} != 0.060")
    # to-wav after chop60 must still decode to 2880 frames.
    c60wav = WORK / "chop60.wav"
    p = run([exe, "to-wav", str(WORK / "chop60.ogg"), str(c60wav)])
    check(p.returncode == 0 and c60wav.exists(), "chop60 -> to-wav failed")
    if c60wav.exists():
        n, c, sw, rate, _ = read_wav(c60wav)
        check(n == 2880 and c == 1 and rate == 48000, f"chop60 -> to-wav: frames {n} != 2880")

    # ---------------------------------------------------- E: negative / limits
    print("\n== E. negative cases and honest decoder limits ==")
    for name, needle in [("opus_60ms_hybrid_mono.ogg", "CELT-only"), ("opus_1s_stereo.ogg", "mono")]:
        out = WORK / ("rej_" + name + ".wav")
        p = run([exe, "to-wav", str(MEDIA / name), str(out)])
        check(p.returncode == 1 and not out.exists() and needle in p.stderr,
              f"to-wav {name}: expected clean exit 1 mentioning {needle}; got rc={p.returncode} {p.stderr[:120]}")
    for bad in (ROOT / "testdata" / "ogg" / "multi_stream.ogg", chained):
        out = WORK / ("rej_" + bad.stem + ".m4a")
        p = run([exe, "remux", str(bad), str(out)])
        check(p.returncode == 1 and not out.exists(), f"remux {bad.name}: expected rejection without output")
    p = run([exe, "to-ogg", str(f60), str(WORK / "rej.m4a")])
    check(p.returncode == 1, "to-ogg on Ogg input should exit 1")
    p = run([exe, "cat", str(f60)])
    check(p.returncode == 2, "cat with only one positional should exit 2")
    p = run([exe, "chop", str(f60), str(WORK / "rej_chop.ogg"), "60", "10"])
    check(p.returncode == 2 and not (WORK / "rej_chop.ogg").exists(), "chop reversed range should exit 2 without output")
    print("  - unsupported Opus modes/stereo rejected with explicit messages; invalid edits rejected")

    # ---------------------------------------------------------------- summary
    print(f"\nCommands executed: {commands}; assertions: {checks}")
    print(f"COUNTS: commands={commands} assertions={checks} "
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
    print("\nRESULT: PASS (acceptance scenario + all implemented CLI commands, real multi-length media)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
