#!/usr/bin/env python3
"""边界/负例/回归补充测试（在 verify_acceptance / verify_realworld 之外）。

覆盖：
  * 所有 15 条命令的 --help / -h / help、version、未知命令/选项、缺参、多余参数；
  * 全部 `testdata/wav/*.wav` 的 CLI `info` 对照独立 `wav_oracle.py --dump`（16 个）；
  * `tag` 的保序改写、大小写不敏感匹配、值含 `=`、重复键、删除、无改动、多流拒绝；
  * `cat` / `split` / `extract` 的多流、链式、整文件字节一致、越界、已存在目录；
  * `seek` / `chop` 的边界（0、末尾、越界、反向、多流/链式拒绝、全范围、尾页）；
  * 截断/坏 CRC/随机字节/空文件对全部读/写命令的 fail-closed 行为（8 类输入）；
  * `mux` 的坏 manifest / 缺失目录。

与 `verify_acceptance.py` 一样是真实 CLI 进程测试；要求 exe 已构建。
用法：D:\\Miniconda\\python.exe tools/verify_edgecases.py [--exe PATH]

V7: 只读命令在 rc=0 时必须给出可用的 stdout（info/dump 为合法 JSON；
seek 为带 offset/time_ms 的结果行；tags 为 stream 块），rc=1/2 时必须给出
非空 stderr（或结构合理的 JSON 错误）。写/变换命令失败时必须 rc=1/2、
不产生输出且 stderr 有错误说明。Ogg 有合法前缀时只读 info/dump/seek
仍可 rc=0（旧版宽松行为），不算失败，但输出必须有效。

V9: 结束前校验实际命令/断言数等于 EXPECTED_COMMANDS / EXPECTED_CHECKS。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import verify_acceptance as va  # noqa: E402

MEDIA = ROOT / "testdata" / "media"
WORK = ROOT / "_build" / "scratch" / "edgecases"
LOG = ROOT / "verification" / "logs" / "edgecases.txt"

# V9: exact executed command / assertion counts for this file.
EXPECTED_COMMANDS = 304
EXPECTED_CHECKS = 628

lines: list[str] = []


def emit(msg: str = "") -> None:
    lines.append(msg)
    print(msg)


def run(args: list[str], timeout: int = 300) -> subprocess.CompletedProcess:
    return va.run(args, timeout=timeout)


def slice_bytes(p: Path, start: int = 0, end: int | None = None) -> bytes:
    b = p.read_bytes()
    return b[start:end] if end is not None else b[start:]


def write_file(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def parse_json_object(text: str) -> dict | None:
    """Return the parsed JSON object, or None if stdout is not valid JSON."""
    s = text.strip()
    if not s:
        return None
    try:
        j = json.loads(s)
    except Exception:
        return None
    return j if isinstance(j, dict) else None


def tag_comments(exe: str, path: Path) -> list[str]:
    p = run([exe, "tags", str(path)])
    out = []
    for line in p.stdout.splitlines():
        s = line.strip()
        if s.startswith("comment: "):
            out.append(s[len("comment: "):])
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=None)
    args = ap.parse_args()
    exe = args.exe or next((str(p) for p in va.EXE_CANDIDATES if p.exists()), None)
    ffmpeg = va.find_tool("FFMPEG_PATH", "ffmpeg", va.FFMPEG_CANDIDATES)
    ffprobe = va.find_tool("FFPROBE_PATH", "ffprobe", va.FFPROBE_CANDIDATES)
    if not exe or not ffmpeg or not ffprobe:
        print("missing exe/ffmpeg/ffprobe", file=sys.stderr)
        return 2
    if WORK.exists():
        shutil.rmtree(WORK)
    WORK.mkdir(parents=True)
    started = time.time()
    emit("边界/负例/回归补充测试（verify_edgecases.py）")
    emit(f"exe: {va.shown(exe)}")
    emit("")

    f60 = MEDIA / "opus_60ms_celt_mono.ogg"
    f500 = MEDIA / "opus_500ms_celt_mono.ogg"
    f3s = MEDIA / "opus_3s_celt_mono.ogg"
    fv = MEDIA / "vorbis_2500ms_stereo.ogg"
    ffmpeg_m4a = MEDIA / "opus_60ms_ffmpeg.m4a"
    multi = ROOT / "testdata" / "ogg" / "multi_stream.ogg"
    chained = ROOT / "testdata" / "ogg" / "chained.ogg"
    pop = ROOT / "testdata" / "wav" / "pop.wav"
    wav_dir = ROOT / "testdata" / "wav"

    # ------------------------------------------------------------- 1: help/usage
    emit("== 1. version / help / 用法错误 ==")
    all_cmds = ["info", "verify", "dump", "tags", "demux", "mux", "remux", "to-ogg", "to-wav",
                "cat", "split", "extract", "tag", "seek", "chop"]
    for args, want in [(["--version"], 0), (["version"], 0), (["help"], 0), (["--help"], 0)]:
        p = run([exe, *args])
        va.check(p.returncode == want and "moonmux" in p.stdout, f"help/version {args}")
    for cmd in all_cmds:
        for args in ([cmd, "--help"], [cmd, "-h"], ["help", cmd]):
            p = run([exe, *args])
            va.check(p.returncode == 0 and "Usage: moonmux" in p.stdout, f"help {args}")
    for args, want in [
        (["frobnicate"], 2),
        (["--bogus"], 2),
        (["info"], 2),
        (["verify"], 2),
        (["remux", "a.ogg"], 2),
        (["to-wav", "a.ogg", "b.wav", "32"], 2),
        (["to-wav", "a.ogg", "b.wav", "16", "extra"], 2),
        (["cat", "only.ogg"], 2),
        (["seek", "a.ogg", "-1"], 2),
        (["seek", "a.ogg", "1", "0"], 2),
        (["chop", "a.ogg", "b.ogg", "10", "10"], 2),
        (["chop", "a.ogg", "b.ogg", "20", "10"], 2),
        (["extract", "a.ogg", "0", "b.ogg"], 2),
        (["extract", "a.ogg", "x", "b.ogg"], 2),
        (["tag", "a.ogg", "b.ogg", "NOEQUALS"], 2),
        (["info", "a.ogg", "--bogus"], 2),
        (["tags", "a.ogg", "--json"], 2),
    ]:
        p = run([exe, *args])
        va.check(p.returncode == want, f"usage error {args} -> {p.returncode} (want {want})")
    emit("  - 15 命令 × (--help/-h/help)、version、18 组用法错误：通过")
    emit("")

    # -------------------------------------------------------- 2: WAV info matrix
    emit("== 2. 全部 16 个 WAV fixture：CLI info --json 对照独立 wav_oracle ==")
    wav_files = sorted(p for p in wav_dir.glob("*.wav"))
    va.check(len(wav_files) == 16, f"expected 16 WAV fixtures, got {len(wav_files)}")
    for w in wav_files:
        o = run([sys.executable, str(ROOT / "tools" / "oracle" / "wav_oracle.py"), "--dump", str(w)])
        va.check(o.returncode == 0, f"wav_oracle dump failed for {w.name}")
        oj = json.loads(o.stdout)
        rc, ij, p = va.jrun(exe, ["info", str(w), "--json"])
        va.check(rc == 0 and ij and ij.get("container") == "wav", f"{w.name}: info failed rc={rc}")
        if rc == 0 and ij:
            for k in ("channels", "sample_rate", "bits_per_sample", "frames", "size"):
                va.check(ij.get(k) == oj.get(k), f"{w.name}: {k} ours={ij.get(k)} oracle={oj.get(k)}")
            sf = str(oj.get("sample_format", ""))
            expected_fmt = "ieee_float" if sf in ("float", "ieee_float") else "pcm"
            va.check(ij.get("format") == expected_fmt, f"{w.name}: format {ij.get('format')} vs {expected_fmt}")
            # `container_bits` in info means storage width (24-in-4 -> 32),
            # which equals bytes_per_sample*8; the oracle's field of that name
            # is valid bits for 24-in-4, so compare against bytes_per_sample.
            if oj.get("bytes_per_sample") is not None:
                va.check(ij.get("container_bits") == oj["bytes_per_sample"] * 8,
                         f"{w.name}: container_bits {ij.get('container_bits')} vs bytes_per_sample*8={oj['bytes_per_sample']*8}")
            if oj.get("channel_mask") is not None:
                va.check(ij.get("channel_mask") == oj.get("channel_mask"), f"{w.name}: channel_mask")
    # info on non-WAV / empty / missing.
    empty_txt = WORK / "empty.txt"
    empty_txt.write_bytes(b"")
    rc, _, _ = va.jrun(exe, ["info", str(empty_txt)])
    va.check(rc == 1, "info on empty file should exit 1")
    rc, _, _ = va.jrun(exe, ["info", str(WORK / "no_such.bin")])
    va.check(rc == 2, "info on missing file should exit 2")
    emit(f"  - {len(wav_files)} 个 WAV fixture 的 frames/channels/rate/bits/format/container_bits/channel_mask 全部与 oracle 一致")
    emit("")

    # ------------------------------------------------- 3: tag order / edge cases
    emit("== 3. tag：保序改写、大小写不敏感、值含 '='、重复键、删除、无改动、多流拒绝 ==")
    orig_comments = tag_comments(exe, f60)
    va.check(len(orig_comments) == 1 and orig_comments[0].startswith("encoder="), f"60ms comments unexpected: {orig_comments}")
    enc = orig_comments[0]
    t1 = WORK / "tag1.ogg"
    p = run([exe, "tag", str(f60), str(t1), "TAG_A=1", "TAG_B=two"])
    va.check(p.returncode == 0 and t1.exists(), "tag add TAG_A/TAG_B")
    c1 = tag_comments(exe, t1)
    va.check(c1 == [enc, "TAG_A=1", "TAG_B=two"], f"tag add order mismatch: {c1}")
    va.check(va.oracle_report(t1) and va.run([sys.executable, str(va.ORACLE), "--check", str(t1)]).returncode == 0, "tag1 oracle")
    # Replace existing encoder (case-insensitive) at its original (first) position.
    t2 = WORK / "tag2.ogg"
    p = run([exe, "tag", str(t1), str(t2), "ENCODER=myenc"])
    va.check(p.returncode == 0, "tag replace encoder")
    c2 = tag_comments(exe, t2)
    va.check(c2 == ["ENCODER=myenc", "TAG_A=1", "TAG_B=two"], f"tag replace order mismatch: {c2}")
    # Replace another key in place (case-insensitive TAG_A -> tag_a), value keeps '='.
    t3 = WORK / "tag3.ogg"
    p = run([exe, "tag", str(t2), str(t3), "tag_a=a=b"])
    va.check(p.returncode == 0, "tag replace tag_a")
    c3 = tag_comments(exe, t3)
    va.check(c3 == ["ENCODER=myenc", "tag_a=a=b", "TAG_B=two"], f"tag value with '=' mismatch: {c3}")
    # Delete a key; delete non-existent key keeps list.
    t4 = WORK / "tag4.ogg"
    p = run([exe, "tag", str(t3), str(t4), "TAG_B=", "NOPE="])
    va.check(p.returncode == 0, "tag delete TAG_B/NOPE")
    c4 = tag_comments(exe, t4)
    va.check(c4 == ["ENCODER=myenc", "tag_a=a=b"], f"tag delete mismatch: {c4}")
    # Duplicate edit in one invocation: only last value, one entry.
    t5 = WORK / "tag5.ogg"
    p = run([exe, "tag", str(f60), str(t5), "TITLE=One", "TITLE=Two"])
    va.check(p.returncode == 0, "tag duplicate TITLE")
    c5 = tag_comments(exe, t5)
    va.check(c5 == [enc, "TITLE=Two"], f"tag duplicate mismatch: {c5}")
    # No edits: byte-identical copy.
    t6 = WORK / "tag6.ogg"
    p = run([exe, "tag", str(f60), str(t6)])
    va.check(p.returncode == 0 and t6.exists() and t6.read_bytes() == f60.read_bytes(), "tag no-edits must be byte-identical")
    # Vorbis order preservation.
    venc = tag_comments(exe, fv)[0]
    t7 = WORK / "tagv.ogg"
    p = run([exe, "tag", str(fv), str(t7), "TITLE=标题", "ARTIST=作者"])
    va.check(p.returncode == 0, "tag vorbis add")
    va.check(tag_comments(exe, t7) == [venc, "TITLE=标题", "ARTIST=作者"], f"vorbis tag order: {tag_comments(exe, t7)}")
    t8 = WORK / "tagv2.ogg"
    p = run([exe, "tag", str(t7), str(t8), "ENCODER=myvorbis", "ARTIST="])
    va.check(p.returncode == 0 and tag_comments(exe, t8) == ["ENCODER=myvorbis", "TITLE=标题"], f"vorbis replace order: {tag_comments(exe, t8)}")
    va.check(va.run([sys.executable, str(va.ORACLE), "--check", str(t8)]).returncode == 0, "vorbis tag oracle")
    # Audio packets unchanged by tag.
    orig = va.packet_shas(va.oracle_report(fv))
    tagged = va.packet_shas(va.oracle_report(t8))
    va.check(orig[0] == tagged[0] and orig[2:] == tagged[2:], "tag changed Vorbis audio packets")
    # Rejections.
    for label, args, out in [
        ("tag invalid edit", ["tag", str(f60), str(WORK / "bad1.ogg"), "NOEQUALS"], WORK / "bad1.ogg"),
        ("tag empty key", ["tag", str(f60), str(WORK / "bad2.ogg"), "=x"], WORK / "bad2.ogg"),
        ("tag multi-stream", ["tag", str(multi), str(WORK / "bad3.ogg"), "A=B"], WORK / "bad3.ogg"),
        ("tag on WAV", ["tag", str(pop), str(WORK / "bad4.ogg"), "A=B"], WORK / "bad4.ogg"),
    ]:
        p = run([exe, *args])
        want = 2 if label == "tag invalid edit" else 1
        va.check(p.returncode == want and not out.exists(), f"{label}: rc={p.returncode}")
    emit("  - tag 顺序/大小写/含 '=' 值/重复键/删除/无改动/Vorbis 全部通过；非法输入拒绝且无输出")
    emit("")

    # ------------------------------------------- 4: cat / split / extract edges
    emit("== 4. cat / split / extract 边界（多流、链式、字节一致、越界、目录已存在） ==")
    c_multi = WORK / "cat_multi.ogg"
    p = run([exe, "cat", str(multi), str(c_multi)])
    va.check(p.returncode == 0 and c_multi.exists(), "cat multi_stream")
    if c_multi.exists():
        va.check(va.run([sys.executable, str(va.ORACLE), "--check", str(c_multi)]).returncode == 0, "cat multi oracle")
        va.check(len(va.oracle_report(c_multi)["streams"]) == len(va.oracle_report(multi)["streams"]), "cat multi stream count")
    c_chain = WORK / "cat_chain.ogg"
    p = run([exe, "cat", str(chained), str(c_chain)])
    va.check(p.returncode == 0 and c_chain.exists() and c_chain.read_bytes() == chained.read_bytes(), "cat single chained should pass pages byte-identically")
    c_both = WORK / "cat_both.ogg"
    p = run([exe, "cat", str(multi), str(chained), str(c_both)])
    va.check(p.returncode == 0 and c_both.exists(), "cat multi + chained")
    if c_both.exists():
        va.check(va.run([sys.executable, str(va.ORACLE), "--check", str(c_both)]).returncode == 0, "cat multi+chained oracle")
        va.check(len(va.oracle_report(c_both)["streams"]) == 4, "cat multi+chained stream count")
    for label, args, out, want in [
        ("cat missing input", ["cat", str(WORK / "nope.ogg"), str(WORK / "cat_missing.ogg")], WORK / "cat_missing.ogg", 2),
        ("cat invalid input", ["cat", str(WORK / "empty.txt"), str(WORK / "cat_bad.ogg")], WORK / "cat_bad.ogg", 1),
    ]:
        p = run([exe, *args])
        va.check(p.returncode == want, f"{label}: rc={p.returncode} (want {want})")
        va.check(not out.exists(), f"{label}: output was created despite failure ({out.name})")
        va.check(bool(p.stderr.strip()), f"{label}: failed without an error message on stderr")
    sp_multi = WORK / "split_multi"
    p = run([exe, "split", str(multi), str(sp_multi)])
    va.check(p.returncode == 0 and (sp_multi / "part1.ogg").exists() and (sp_multi / "part1.ogg").read_bytes() == multi.read_bytes(), "split multi-stream should be one byte-identical part")
    p = run([exe, "split", str(f60), str(WORK)])  # exists already
    va.check(p.returncode == 2, "split existing outdir should exit 2")
    p = run([exe, "split", str(WORK / "nope.ogg"), str(WORK / "split_nope")])
    va.check(p.returncode == 2 and not (WORK / "split_nope").exists(), "split missing input should exit 2")
    # extract chained segments and out-of-range.
    for n in (1, 2):
        ex = WORK / f"extract_chain_{n}.ogg"
        p = run([exe, "extract", str(chained), str(n), str(ex)])
        va.check(p.returncode == 0 and ex.exists(), f"extract chained stream {n}")
        if ex.exists():
            va.check(va.run([sys.executable, str(va.ORACLE), "--check", str(ex)]).returncode == 0, f"extract chained {n} oracle")
    p = run([exe, "extract", str(multi), "3", str(WORK / "ex3.ogg")])
    va.check(p.returncode == 1 and not (WORK / "ex3.ogg").exists(), "extract out-of-range should exit 1 without output")
    p = run([exe, "extract", str(pop), "1", str(WORK / "ex_wav.ogg")])
    va.check(p.returncode == 1 and not (WORK / "ex_wav.ogg").exists(), "extract non-Ogg should exit 1")
    emit("  - cat 多流/链式/组合、split 多流与已有目录、extract 链式/越界/非 Ogg：通过")
    emit("")

    # ---------------------------------------------------- 5: seek / chop edges
    emit("== 5. seek / chop 边界 ==")
    for src, target in [(f60, "0"), (f60, "59"), (f60, "999"), (f3s, "0"), (chained, "500")]:
        p = run([exe, "seek", str(src), target])
        va.check(p.returncode == 0 and "time_ms=" in p.stdout and "offset=" in p.stdout, f"seek {src.name} {target}")
        m = re.search(r"page=(\d+) offset=(\d+) time_ms=(\d+)", p.stdout)
        if m:
            page, off, tm = int(m.group(1)), int(m.group(2)), int(m.group(3))
            va.check(off < src.stat().st_size and tm <= int(target), f"seek result invalid: {p.stdout.strip()}")
            if src == f60 and target == "0":
                va.check(page == 2 and tm == 0, f"seek 60ms @0: page={page} time={tm} (page 2 starts at 0)")
    p = run([exe, "seek", str(chained), "500", "2"])
    va.check(p.returncode == 0, "seek chained segment 2")
    p = run([exe, "seek", str(chained), "500", "3"])
    va.check(p.returncode == 1, "seek chained segment 3 out of range")
    p = run([exe, "seek", str(chained), "500", "0"])
    va.check(p.returncode == 2, "seek segment 0 is a usage error")
    p = run([exe, "seek", str(pop), "100"])
    va.check(p.returncode == 1, "seek on WAV should fail cleanly")
    p = run([exe, "seek", str(WORK / "nope.ogg"), "1"])
    va.check(p.returncode == 2, "seek on missing file should exit 2")
    emit("  - seek 0/末尾/越界/段号/非 Ogg/缺失文件：通过")

    chop_cases = [
        (f60, "0", "60", "chop60_full", 0.060),
        (f60, "30", "60", "chop60_tail", 0.060),
        (f500, "0", "500", "chop500_full", 0.500),
        (f500, "100", "200", "chop500_mid", 0.500),  # one audio page -> whole 500ms page retained
        (f3s, "2000", "4000", "chop3s_late", 1.986),
        (fv, "0", "2500", "chopvorbis_full", 2.500),
    ]
    for src, start, end, tag, approx in chop_cases:
        out = WORK / f"{tag}.ogg"
        p = run([exe, "chop", str(src), str(out), start, end])
        va.check(p.returncode == 0 and out.exists(), f"{tag}: rc={p.returncode} {p.stderr[:120]}")
        if not out.exists():
            continue
        va.check(va.run([sys.executable, str(va.ORACLE), "--check", str(out)]).returncode == 0, f"{tag}: oracle rejects")
        va.check(va.ffmpeg_decode(ffmpeg, out, WORK / f"{tag}.wav"), f"{tag}: ffmpeg decode")
        pj = va.ffprobe_json(ffprobe, out, ["-show_entries", "format=duration"])
        va.check(pj is not None, f"{tag}: ffprobe rejects")
        if pj:
            d = float(pj["format"]["duration"])
            va.check(abs(d - approx) <= 0.06, f"{tag}: duration {d} vs expected ~{approx}")
        if tag in ("chop60_full", "chop60_tail"):
            w = WORK / f"{tag}_dec.wav"
            if w.exists():
                n = va.read_wav(w)[0]
                va.check(n == 2880, f"{tag}: decoded frames {n} != 2880")
            else:
                # ffmpeg_decode wrote <tag>.wav
                n = va.read_wav(WORK / f"{tag}.wav")[0]
                va.check(n == 2880, f"{tag}: decoded frames {n} != 2880")
    for label, args, out in [
        ("chop beyond end", ["chop", str(f60), str(WORK / "c_beyond.ogg"), "100", "200"], WORK / "c_beyond.ogg"),
        ("chop multi-stream", ["chop", str(multi), str(WORK / "c_multi.ogg"), "0", "10"], WORK / "c_multi.ogg"),
        ("chop chained", ["chop", str(chained), str(WORK / "c_chain.ogg"), "0", "10"], WORK / "c_chain.ogg"),
        ("chop on WAV", ["chop", str(pop), str(WORK / "c_wav.ogg"), "0", "10"], WORK / "c_wav.ogg"),
        ("chop missing", ["chop", str(WORK / "nope.ogg"), str(WORK / "c_nope.ogg"), "0", "10"], WORK / "c_nope.ogg"),
        ("chop bad start", ["chop", str(f60), str(WORK / "c_bad.ogg"), "x", "10"], WORK / "c_bad.ogg"),
    ]:
        p = run([exe, *args])
        want = 2 if label in ("chop missing", "chop bad start") else 1
        va.check(p.returncode == want and not out.exists(), f"{label}: rc={p.returncode} (want {want})")
    emit("  - chop 全范围/尾页/500ms 单页/晚起点/越界/多流/链式/非 Ogg/缺失/非法数字：通过")
    emit("")

    # ------------------------------------------------- 6: malformed fail-closed
    emit("== 6. 截断 / 坏 CRC / 随机字节 / 空文件：全部命令 fail-closed（不崩溃、不产出半成品） ==")
    m4a = WORK / "valid.m4a"
    p = run([exe, "remux", str(f60), str(m4a)])
    va.check(p.returncode == 0 and m4a.exists(), "setup remux failed")
    f60b = f60.read_bytes()
    bad_files: list[tuple[str, Path]] = []
    for name, data in [
        ("empty.bin", b""),
        ("text.bin", b"this is not a media file at all\n" * 3),
        ("trunc50.ogg", f60b[:50]),
        ("trunc500.ogg", f60b[: max(1, len(f60b) // 2)]),
        ("flip_crc.ogg", bytes([f60b[0]]) + bytes([f60b[1] ^ 0xFF]) + f60b[2:]),
        ("trunc.wav", pop.read_bytes()[:20]),
        ("trunc40.m4a", m4a.read_bytes()[:40]),
        ("flip_ftyp.m4a", bytes([m4a.read_bytes()[0] ^ 0xFF]) + m4a.read_bytes()[1:]),
    ]:
        bp = WORK / name
        bp.write_bytes(data)
        bad_files.append((name, bp))
    read_cmds: list[tuple[str, list[str], Path]] = [
        ("info", ["info", "{in}", "--json"], WORK / "o_info"),
        ("verify", ["verify", "{in}", "--json"], WORK / "o_verify"),
        ("dump", ["dump", "{in}", "--json"], WORK / "o_dump"),
        ("tags", ["tags", "{in}"], WORK / "o_tags"),
        ("to-wav", ["to-wav", "{in}", "{out}"], WORK / "bad.wav"),
        ("remux", ["remux", "{in}", "{out}"], WORK / "bad.m4a"),
        ("to-ogg", ["to-ogg", "{in}", "{out}"], WORK / "bad.ogg"),
        ("split", ["split", "{in}", "{out}"], WORK / "bad_split"),
        ("extract", ["extract", "{in}", "1", "{out}"], WORK / "bad_extract.ogg"),
        ("tag", ["tag", "{in}", "{out}", "K=V"], WORK / "bad_tag.ogg"),
        ("seek", ["seek", "{in}", "0"], WORK / "o_seek"),
        ("chop", ["chop", "{in}", "{out}", "0", "10"], WORK / "bad_chop.ogg"),
        ("demux", ["demux", "{in}", "{out}"], WORK / "bad_demux"),
        ("cat", ["cat", "{in}", "{out}"], WORK / "bad_cat.ogg"),
    ]
    for name, bp in bad_files:
        for label, template, out in read_cmds:
            if out.exists():
                if out.is_dir():
                    shutil.rmtree(out)
                else:
                    out.unlink()
            args = [a.replace("{in}", str(bp)).replace("{out}", str(out)) for a in template]
            p = run([exe, *args], timeout=60)
            if label in ("info", "dump", "seek", "tags"):
                # Read-only views other than `verify` may be lenient: old and new
                # `info`/`dump` both exited 0 on a truncated Ogg with a valid
                # prefix (and printed a warning in the legacy tool). They must
                # never crash or use a non-0/1/2 exit code.  When they do exit 0
                # the output must be usable; when they exit 1/2 they must
                # explain the failure on stderr (or as a JSON error object).
                va.check(p.returncode in (0, 1, 2), f"{label} on {name}: exit={p.returncode}")
                if p.returncode == 0:
                    if label in ("info", "dump"):
                        j = parse_json_object(p.stdout)
                        ok = j is not None and (
                            isinstance(j.get("container"), str) if label == "info"
                            else isinstance(j.get("pages"), list)
                        )
                        va.check(ok, f"{label} on {name}: exit 0 but stdout is not valid {label} --json output")
                    elif label == "seek":
                        ok = bool(re.search(r"(?m)^seek: .*offset=\d+ .*time_ms=\d+.*$", p.stdout))
                        va.check(ok, f"{label} on {name}: exit 0 but stdout is not a seek result line")
                    else:
                        ok = "stream " in p.stdout
                        va.check(ok, f"{label} on {name}: exit 0 but stdout has no stream block")
                else:
                    j = parse_json_object(p.stdout)
                    explained = bool(p.stderr.strip()) or (
                        j is not None and (j.get("ok") is False or "error" in j or "errors" in j)
                    )
                    json_ok = label not in ("info", "dump") or not p.stdout.strip() or j is not None
                    va.check(explained and json_ok,
                             f"{label} on {name}: exit {p.returncode} without stderr error / valid JSON")
            elif label == "verify":
                # Strict validator: every malformed input must be rejected.
                va.check(p.returncode == 1, f"verify on {name}: exit={p.returncode} (expected 1)")
                j = parse_json_object(p.stdout)
                va.check(j is not None and j.get("ok") is False and isinstance(j.get("errors"), int) and j["errors"] > 0,
                         f"verify on {name}: --json does not report ok=false with errors>0")
            else:
                # Transform/write commands must fail closed and leave no output.
                va.check(p.returncode in (1, 2), f"{label} on {name}: exit={p.returncode} (expected 1/2)")
                va.check(not out.exists(), f"{label} on {name}: wrote output despite failure ({out})")
                va.check(bool(p.stderr.strip()), f"{label} on {name}: failed without an error message on stderr")
    # mux with bad/missing manifest.
    for label, mdir in [("mux missing dir", WORK / "no_dir"), ("mux missing manifest", WORK / "empty_dir")]:
        if mdir.name == "empty_dir":
            mdir.mkdir()
        p = run([exe, "mux", str(mdir), str(WORK / "mux_out.ogg")])
        va.check(p.returncode in (1, 2) and not (WORK / "mux_out.ogg").exists(), f"{label}: rc={p.returncode}")
    baddir = WORK / "bad_manifest_dir"
    baddir.mkdir()
    (baddir / "manifest.txt").write_text("not a manifest\n", encoding="utf-8")
    p = run([exe, "mux", str(baddir), str(WORK / "mux_out2.ogg")])
    va.check(p.returncode in (1, 2) and not (WORK / "mux_out2.ogg").exists(), f"mux bad manifest: rc={p.returncode}")
    # demux into existing dir -> exit 2 (no partial writes).
    p = run([exe, "demux", str(f60), str(WORK)])
    va.check(p.returncode == 2, "demux existing dir should exit 2")
    emit(f"  - {len(bad_files)} 类坏输入 × {len(read_cmds)} 条命令 = {len(bad_files)*len(read_cmds)} 次：verify 全部 exit 1 且 JSON 报 ok=false/errors>0；写/变换命令全部 exit 1/2、无输出且 stderr 有错误说明；只读 info/dump/seek/tags 不崩溃（Ogg 截断/坏首页与旧工具一样可读合法前缀时 rc=0 但 stdout 必须是有效 JSON/结果行，rc=1/2 时 stderr 非空，由 verify 给出严格失败）")
    emit("  - mux 缺失目录/缺失 manifest/坏 manifest、demux 已有目录：通过")
    emit("")

    elapsed = time.time() - started
    emit(f"边界/负例验证结束：断言 {va.checks} 条，命令调用 {va.commands} 次，耗时 {elapsed:.1f}s")
    emit(f"COUNTS: commands={va.commands} assertions={va.checks} "
         f"expected_commands={EXPECTED_COMMANDS} expected_assertions={EXPECTED_CHECKS}")
    if va.commands != EXPECTED_COMMANDS:
        va.failures.append(f"command count {va.commands} != expected {EXPECTED_COMMANDS}")
    if va.checks != EXPECTED_CHECKS:
        va.failures.append(f"assertion count {va.checks} != expected {EXPECTED_CHECKS}")
    if va.failures:
        emit(f"FAILURES ({len(va.failures)}):")
        for f in va.failures:
            emit("  - " + f)
        rc = 1
    else:
        emit("RESULT: PASS（边界/负例/回归补充测试）")
        rc = 0
    LOG.write_text(va.scrub("\n".join(lines)) + "\n", encoding="utf-8", newline="\n")
    print(f"log: {va.shown(LOG)}")
    return rc


if __name__ == "__main__":
    raise SystemExit(main())
