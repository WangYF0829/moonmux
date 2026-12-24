#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Deterministic generator for the Ogg oracle corpus in ``testdata/ogg``.

Run with the Miniconda Python (standard library only):

    D:\\Miniconda\\python.exe tools\\oracle\\make_fixtures.py            # write everything
    D:\\Miniconda\\python.exe tools\\oracle\\make_fixtures.py --check    # verify on-disk state
    D:\\Miniconda\\python.exe tools\\oracle\\make_fixtures.py --external # also run ffmpeg/ffprobe checks

Outputs (all regenerated deterministically, no timestamps):
    testdata/ogg/<name>                      fixtures (synthetic + 2 real samples)
    testdata/ogg/expected/<name>.json        oracle report for each fixture
    testdata/ogg/fixtures.json               manifest: sizes, sha256, expectations, methods
    testdata/ogg/README.md                   fixture list, construction, expectations
    testdata/ogg/external_reconciliation.json  written by ogg_ffmpeg_check.py (--external)

Synthetic fixtures are built with the independent writer in ``ogg_oracle.py``
(``encode_page`` / ``encode_packets_page`` / ``lace_packet``); their expected
results are produced by the same module's independent parser.  The two real
samples are read from the repository's tracked ``testdata/ogg`` files (originally
copied byte-for-byte from the legacy backup, unchanged), so generation and
``--check`` are self-contained without a sibling ``moonmux_backup`` checkout.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]  # <repo>/moonmux
sys.dont_write_bytecode = True  # keep tools/oracle free of __pycache__ artifacts
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))
import ogg_oracle as ogg  # noqa: E402

OUT = ROOT / "testdata" / "ogg"
EXPECTED = OUT / "expected"
EXTERNAL = OUT / "external_reconciliation.json"
REAL_SAMPLES = ("opus_sample.opus", "vorbis_sample.ogg")
GENERATED_ROOT_FILES = {"fixtures.json", "README.md", "external_reconciliation.json"}

BOS, EOS, CONT = ogg.FLAG_BOS, ogg.FLAG_EOS, ogg.FLAG_CONTINUED


# ---------------------------------------------------------------------------
# Synthetic fixture builders (all deterministic, stdlib + ogg_oracle writer)
# ---------------------------------------------------------------------------

def _multi_stream() -> bytes:
    a, b = 0x11111111, 0x22222222
    return b"".join([
        ogg.encode_packets_page(a, 0, [b"alpha-0", b"alpha-1"], 0, flags=BOS),
        ogg.encode_packets_page(b, 0, [b"beta-0"], 10, flags=BOS),
        ogg.encode_packets_page(a, 1, [b"alpha-2"], 20),
        ogg.encode_packets_page(b, 1, [b"beta-1", b"beta-2"], 30, flags=EOS),
        ogg.encode_packets_page(a, 2, [b"alpha-3"], 40, flags=EOS),
    ])


def _chained() -> bytes:
    s1, s2 = 0x0000AAAA, 0x0000BBBB
    return b"".join([
        ogg.encode_packets_page(s1, 0, [b"c1-a", b"c1-b"], 1, flags=BOS),
        ogg.encode_packets_page(s1, 1, [b"c1-c"], 2, flags=EOS),
        ogg.encode_packets_page(s2, 0, [b"c2-a"], 1, flags=BOS),
        ogg.encode_packets_page(s2, 1, [b"c2-b"], 2, flags=EOS),
    ])


def _zero_len_packet() -> bytes:
    packets = [b"", b"A" * 255, b"B" * 510, b"", b"C", b""]
    return ogg.encode_packets_page(0x00000007, 0, packets, 42, flags=BOS | EOS)


def _max_page() -> bytes:
    packets = [bytes([i]) for i in range(255)]
    return ogg.encode_packets_page(0x0000CCCC, 0, packets, 255, flags=BOS | EOS)


def _pattern(n: int) -> bytes:
    return bytes(((i * 31 + 7) & 0xFF) for i in range(n))


def _max_payload_page() -> bytes:
    blob = _pattern(65030)
    p0 = ogg.encode_page(0x0000DDDD, 0, -1, [255] * 255, blob[:65025], flags=BOS)
    p1 = ogg.encode_page(0x0000DDDD, 1, 77, [5], blob[65025:], flags=CONT | EOS)
    return p0 + p1


def _cross_page_packet() -> bytes:
    b = bytes(((i * 7 + 3) & 0xFF) for i in range(775))
    p0 = ogg.encode_page(0x0000EEEE, 0, 1, [4, 255], b"head" + b[:255], flags=BOS)
    p1 = ogg.encode_page(0x0000EEEE, 1, -1, [255], b[255:510], flags=CONT)
    p2 = ogg.encode_page(0x0000EEEE, 2, 42, [255, 10, 2], b[510:775] + b"ok", flags=CONT | EOS)
    return p0 + p1 + p2


def _bad_crc() -> bytes:
    good = ogg.encode_packets_page(0x0000BAD0, 0, [b"hello world"], 0, flags=BOS | EOS)
    calc = int.from_bytes(good[22:26], "little")
    bad = ogg.encode_packets_page(0x0000BAD0, 0, [b"hello world"], 0, flags=BOS | EOS, checksum_override=calc ^ 0xFFFFFFFF)
    assert bad[:22] == good[:22] and bad[26:] == good[26:]
    assert int.from_bytes(bad[22:26], "little") == calc ^ 0xFFFFFFFF
    return bad


def _truncated() -> bytes:
    p0 = ogg.encode_packets_page(0x0000C0DE, 0, [b"abc", b"hello"], 1, flags=BOS)
    p1 = ogg.encode_packets_page(0x0000C0DE, 1, [b"world!", b"tail"], 2, flags=EOS)
    return (p0 + p1)[:-5]


def _trailing_junk() -> bytes:
    good = ogg.encode_packets_page(0x00000042, 0, [b"ok"], 1, flags=BOS | EOS)
    junk = b"\xde\xad\xbe\xef" * 3 + b"junk after eos" + b"\x00" * 5
    assert b"OggS" not in junk
    return good + junk


def _bad_version() -> bytes:
    return ogg.encode_packets_page(0x00000BAD, 0, [b"version"], 0, flags=BOS | EOS, version=1)


def _empty() -> bytes:
    return b""


def _junk_only() -> bytes:
    data = b"this is definitely not an ogg bitstream\n" * 2
    assert b"OggS" not in data
    return data


def _leading_junk() -> bytes:
    prefix = b"ID3-ish-prefix-bytes"
    assert b"OggS" not in prefix
    return prefix + ogg.encode_packets_page(0x00000042, 0, [b"ok"], 1, flags=BOS | EOS)


def _junk_between_pages() -> bytes:
    mid = b"--resync-junk--"
    assert b"OggS" not in mid
    g0 = ogg.encode_packets_page(0x00000043, 0, [b"a"], 1, flags=BOS)
    g1 = ogg.encode_packets_page(0x00000043, 1, [b"b"], 2, flags=EOS)
    return g0 + mid + g1


def _empty_page() -> bytes:
    e0 = ogg.encode_packets_page(0x0000E0E0, 0, [b"one"], 5, flags=BOS)
    e1 = ogg.encode_page(0x0000E0E0, 1, -1, [], b"")
    e2 = ogg.encode_packets_page(0x0000E0E0, 2, [b"two", b"end"], 9, flags=EOS)
    return e0 + e1 + e2


def _seq_gap() -> bytes:
    s = 0x0000A1A1
    return b"".join([
        ogg.encode_packets_page(s, 0, [b"zero"], 1, flags=BOS),
        ogg.encode_packets_page(s, 2, [b"two"], 2),
        ogg.encode_packets_page(s, 3, [b"three"], 3, flags=EOS),
    ])


def _missing_bos() -> bytes:
    s = 0x0000B0B0
    return b"".join([
        ogg.encode_packets_page(s, 0, [b"first"], 1),
        ogg.encode_packets_page(s, 1, [b"last"], 2, flags=EOS),
    ])


def _missing_eos() -> bytes:
    s = 0x0000E0E1
    return b"".join([
        ogg.encode_packets_page(s, 0, [b"one"], 1, flags=BOS),
        ogg.encode_packets_page(s, 1, [b"two"], 2),
    ])


def _continuation_missing() -> bytes:
    m0 = ogg.encode_page(0x0000C0C0, 0, 1, [4, 255], b"done" + b"X" * 255, flags=BOS)
    m1 = ogg.encode_packets_page(0x0000C0C0, 1, [b"end"], 2, flags=EOS)
    return m0 + m1


def _continuation_unexpected() -> bytes:
    u0 = ogg.encode_packets_page(0x0000C1C1, 0, [b"abc"], 1, flags=BOS)
    u1 = ogg.encode_page(0x0000C1C1, 1, 9, [2, 3], b"de" + b"fgh", flags=CONT | EOS)
    return u0 + u1


def _reserved_flags() -> bytes:
    return ogg.encode_packets_page(0x0000F00D, 0, [b"data"], 3, flags=BOS | EOS | 0x08)


def _duplicate_bos() -> bytes:
    s = 0x0000D0D0
    return b"".join([
        ogg.encode_packets_page(s, 0, [b"a"], 1, flags=BOS),
        ogg.encode_packets_page(s, 1, [b"b"], 2, flags=BOS),
        ogg.encode_packets_page(s, 2, [b"c"], 3, flags=EOS),
    ])


def _page_after_eos() -> bytes:
    s = 0x0000EAEA
    return b"".join([
        ogg.encode_packets_page(s, 0, [b"a"], 1, flags=BOS | EOS),
        ogg.encode_packets_page(s, 1, [b"b"], 2),
    ])


def _warn_granule() -> bytes:
    g0 = ogg.encode_page(0x0000C2C2, 0, 5, [255], b"G" * 255, flags=BOS)
    g1 = ogg.encode_page(0x0000C2C2, 1, -1, [3], b"END", flags=CONT | EOS)
    return g0 + g1


def _unfinished_packet() -> bytes:
    w0 = ogg.encode_page(0x0000C3C3, 0, 3, [3, 255], b"abc" + b"X" * 255, flags=BOS)
    w1 = ogg.encode_page(0x0000C3C3, 1, -1, [255], b"Y" * 255, flags=CONT | EOS)
    return w0 + w1


def _truncated_header() -> bytes:
    return b"OggS\x00\x02\x00"  # 'OggS' candidate with only 7 of 27 header bytes


def _truncated_segment_table() -> bytes:
    page = ogg.encode_page(0x12345678, 3, 11, [10, 10, 10, 10, 10], b"P" * 50, flags=BOS | EOS)
    return page[:29]  # 27 header bytes + 2 of the 5 segment-table bytes


# ---------------------------------------------------------------------------
# Fixture registry: (name, builder, category, description, construction, expect)
# category: "valid" | "warning_only" | "invalid"
# expect: coarse assertions checked on every generation (full detail lives in
#         expected/<name>.json; these guards catch accidental drift early).
# ---------------------------------------------------------------------------

GENERATED: list[dict[str, Any]] = [
    {
        "name": "multi_stream.ogg", "build": _multi_stream, "category": "valid",
        "description": "两个逻辑流按页交织（grouped multiplexing）：A 流 3 页 4 包，B 流 2 页 3 包；B 的 EOS 先于 A 的 EOS。",
        "construction": "A=0x11111111: p0 BOS seq0 granule0 lacing[7,7] 载荷 alpha-0|alpha-1; p1 seq1 granule20 lacing[7] alpha-2; p2 seq2 EOS granule40 lacing[7] alpha-3。B=0x22222222: p0 BOS seq0 granule10 lacing[6] beta-0; p1 seq1 EOS granule30 lacing[6,6] beta-1|beta-2。文件页序 A0,B0,A1,B1,A2。",
        "expect": {"valid": True, "error_codes": [], "warning_codes": [], "pages": 5, "streams": 2, "packets": 7, "orphaned": 0, "complete_streams": 2, "packets_by_serial": {0x11111111: 4, 0x22222222: 3}},
    },
    {
        "name": "chained.ogg", "build": _chained, "category": "valid",
        "description": "两个逻辑流串行链接（chaining）：第一个流完整结束后才开始第二个流。",
        "construction": "流1=0x0000AAAA: p0 BOS seq0 granule1 [5,5] c1-a|c1-b; p1 EOS seq1 granule2 [5] c1-c。流2=0x0000BBBB: p0 BOS seq0 granule1 [4] c2-a; p1 EOS seq1 granule2 [4] c2-b。文件页序 流1p0,流1p1,流2p0,流2p1（4 页 2 流 5 包）。",
        "expect": {"valid": True, "error_codes": [], "warning_codes": [], "pages": 4, "streams": 2, "packets": 5, "orphaned": 0, "complete_streams": 2, "packets_by_serial": {0x0000AAAA: 3, 0x0000BBBB: 2}},
    },
    {
        "name": "zero_len_packet.ogg", "build": _zero_len_packet, "category": "valid",
        "description": "含 0 长包以及长度恰为 255/510 的包（以 lacing 0 终止）：验证 [0] 与 [255,0]/[255,255,0] 切分。",
        "construction": "serial=0x00000007，单页 flags=BOS|EOS(0x06) seq=0 granule=42；包序列 ['', 'A'*255, 'B'*510, '', 'C', '']（6 包 766 字节）；lacing=[0,255,0,255,255,0,0,1,0]（9 段）。",
        "expect": {"valid": True, "error_codes": [], "warning_codes": [], "pages": 1, "streams": 1, "packets": 6, "orphaned": 0, "complete_streams": 1, "segments_on_page": [0, 255, 0, 255, 255, 0, 0, 1, 0], "payload_len": 766},
    },
    {
        "name": "max_page.ogg", "build": _max_page, "category": "valid",
        "description": "单页 255 段载荷的极端页：255 个 1 字节包，page_segments=255，payload_len=255，total_len=537。",
        "construction": "serial=0x0000CCCC，单页 flags=BOS|EOS seq=0 granule=255；lacing=[1]*255（255 段）；载荷=字节 0x00..0xFE 各成一个 1 字节包；packet_count=255。",
        "expect": {"valid": True, "error_codes": [], "warning_codes": [], "pages": 1, "streams": 1, "packets": 255, "orphaned": 0, "complete_streams": 1, "payload_len": 255},
    },
    {
        "name": "max_payload_page.ogg", "build": _max_payload_page, "category": "valid",
        "description": "RFC 最大页：255 段全 255 → 65025 字节载荷，total_len=65307；该包跨到第 2 页（continued|EOS）才结束，granule 只写在结束页。",
        "construction": "serial=0x0000DDDD: p0 BOS seq0 granule=-1 lacing=[255]*255（65025 字节，包前半，无包完成）; p1 flags=continued|EOS seq1 granule=77 lacing=[5]（5 字节）；合成一个 65030 字节包。载荷为确定性字节 (i*31+7)&0xFF, i=0..65029。",
        "expect": {"valid": True, "error_codes": [], "warning_codes": [], "pages": 2, "streams": 1, "packets": 1, "orphaned": 0, "complete_streams": 1, "page_totals": [65307, 33]},
    },
    {
        "name": "cross_page_packet.ogg", "build": _cross_page_packet, "category": "valid",
        "description": "包跨 3 页：A('head')、B(775 字节，page0 开始、page1 整页仅 255 延续、page2 结束)、C('ok')；granule 只写在包结束的页（page1 为 -1）。",
        "construction": "serial=0x0000EEEE: p0 BOS seq0 granule=1 lacing=[4,255] 载荷 'head'+B[0:255]（A 完成，B 未完成）; p1 continued seq1 granule=-1 lacing=[255] 载荷 B[255:510]（无包完成）; p2 continued|EOS seq2 granule=42 lacing=[255,10,2] 载荷 B[510:775]+'ok'（B、C 完成）。B[i]=(i*7+3)&0xFF。",
        "expect": {"valid": True, "error_codes": [], "warning_codes": [], "pages": 3, "streams": 1, "packets": 3, "orphaned": 0, "complete_streams": 1, "packet_lengths": [4, 775, 2], "packet_granules": [1, 42, 42], "page_granules": [1, -1, 42]},
    },
    {
        "name": "bad_crc.ogg", "build": _bad_crc, "category": "invalid",
        "description": "坏 CRC：页结构完整、版本 0、CRC 字段被写成 计算值^0xFFFFFFFF；期望 bad_crc，页进入 pages[] 但被隔离（不参与组包，无流/包）。",
        "construction": "serial=0x0000BAD0，单页 flags=BOS|EOS seq=0 granule=0 lacing=[11] 载荷 'hello world'；先算正常 CRC，再把 CRC 字段覆盖为 crc^0xFFFFFFFF（其余字节不变）。",
        "expect": {"valid": False, "error_codes": ["bad_crc"], "warning_codes": [], "pages": 1, "streams": 0, "packets": 0, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "truncated.ogg", "build": _truncated, "category": "invalid",
        "description": "页尾截断：两页流（p0 BOS 正常，p1 EOS 含 10 字节载荷）在文件末尾被截掉 5 字节；期望 truncated_payload + missing_eos，p0 仍完整解析并产出包。",
        "construction": "serial=0x0000C0DE: p0 BOS seq0 granule=1 lacing=[3,5] 载荷 'abc'+'hello'; p1 EOS seq1 granule=2 lacing=[6,4] 载荷 'world!'+'tail'（39 字节）。文件 = (p0+p1) 去掉最后 5 字节，即 p1 只有 34/39 字节（5/10 载荷字节）。",
        "expect": {"valid": False, "error_codes": ["truncated_payload", "missing_eos"], "warning_codes": [], "pages": 1, "streams": 1, "packets": 2, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "trailing_junk.ogg", "build": _trailing_junk, "category": "warning_only",
        "description": "有效页后附 31 字节不含 'OggS' 的垃圾：仅 trailing_junk 警告，不影响页/流/包；--check 返回 0，--strict 返回 1。",
        "construction": "有效单页流 serial=0x00000042 flags=BOS|EOS seq=0 granule=1 lacing=[2] 载荷 'ok'（27 头 + 1 段表 + 2 载荷 = 30 字节）；后接垃圾 0xDEADBEEF*3 + 'junk after eos' + 5 个 0x00（12+14+5=31 字节），文件共 61 字节。",
        "expect": {"valid": True, "error_codes": [], "warning_codes": ["trailing_junk"], "pages": 1, "streams": 1, "packets": 1, "orphaned": 0, "complete_streams": 1, "junk_bytes": 31},
    },
    {
        "name": "bad_version.ogg", "build": _bad_version, "category": "invalid",
        "description": "非零版本：stream_structure_version=1（该页 CRC 仍按实际字节正确计算）；期望 invalid_version，页进入 pages[] 但被隔离。",
        "construction": "serial=0x00000BAD，单页 flags=BOS|EOS seq=0 granule=0 lacing=[7] 载荷 'version'；version 字段=1，CRC 覆盖含 version=1 的整页（零 CRC 字段）→ checksum_ok=true。",
        "expect": {"valid": False, "error_codes": ["invalid_version"], "warning_codes": [], "pages": 1, "streams": 0, "packets": 0, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "empty.ogg", "build": _empty, "category": "invalid",
        "description": "0 字节空文件：期望 empty_input（不是合法 Ogg 物理位流）。",
        "construction": "空文件，0 字节，sha256=e3b0c442...b855。",
        "expect": {"valid": False, "error_codes": ["empty_input"], "warning_codes": [], "pages": 0, "streams": 0, "packets": 0, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "junk_only.ogg", "build": _junk_only, "category": "invalid",
        "description": "纯非 Ogg 数据（无 'OggS'）：期望 no_ogg_pages。",
        "construction": "文本 'this is definitely not an ogg bitstream\\n' 重复 2 次（74 字节），不含 'OggS'。",
        "expect": {"valid": False, "error_codes": ["no_ogg_pages"], "warning_codes": [], "pages": 0, "streams": 0, "packets": 0, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "leading_junk.ogg", "build": _leading_junk, "category": "warning_only",
        "description": "首个 'OggS' 前有 20 字节前缀垃圾：扫描器按捕获模式重新同步，leading_junk 警告；页 offset 变为 20，内容仍有效。",
        "construction": "前缀 'ID3-ish-prefix-bytes'（20 字节，不含 OggS）+ 有效单页流 serial=0x00000042 flags=BOS|EOS seq=0 granule=1 lacing=[2] 'ok'。",
        "expect": {"valid": True, "error_codes": [], "warning_codes": ["leading_junk"], "pages": 1, "streams": 1, "packets": 1, "orphaned": 0, "complete_streams": 1, "junk_bytes": 20, "page_offsets": [20]},
    },
    {
        "name": "junk_between_pages.ogg", "build": _junk_between_pages, "category": "warning_only",
        "description": "两页之间插入 15 字节不含 'OggS' 的垃圾：按捕获模式重同步，skipped_junk 警告，第二页 offset 顺延，流完整。",
        "construction": "serial=0x00000043: p0 BOS seq0 granule=1 [1] 'a'; 中间垃圾 '--resync-junk--'（15 字节）; p1 EOS seq1 granule=2 [1] 'b'。",
        "expect": {"valid": True, "error_codes": [], "warning_codes": ["skipped_junk"], "pages": 2, "streams": 1, "packets": 2, "orphaned": 0, "complete_streams": 1, "junk_bytes": 15},
    },
    {
        "name": "empty_page.ogg", "build": _empty_page, "category": "valid",
        "description": "中间含一个 0 段页（page_segments=0，total_len=27，granule=-1，不完成包）：合法，包跨过空页继续由同一流重组。",
        "construction": "serial=0x0000E0E0: p0 BOS seq0 granule=5 [3] 'one'; p1 seq1 无 flags granule=-1 segments=[] payload=''（27 字节）; p2 EOS seq2 granule=9 [3,3] 'two'|'end'。",
        "expect": {"valid": True, "error_codes": [], "warning_codes": [], "pages": 3, "streams": 1, "packets": 3, "orphaned": 0, "complete_streams": 1, "page_totals": [31, 27, 35]},
    },
    {
        "name": "truncated_header.ogg", "build": _truncated_header, "category": "invalid",
        "description": "'OggS' 候选后不足 27 字节：期望 truncated_header（available=7, needed=27），不产生页记录。",
        "construction": "7 字节：'OggS' + version 0x00 + flags 0x02 + 1 个 0x00，随后 EOF。",
        "expect": {"valid": False, "error_codes": ["truncated_header"], "warning_codes": [], "pages": 0, "streams": 0, "packets": 0, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "truncated_segment_table.ogg", "build": _truncated_segment_table, "category": "invalid",
        "description": "页头条声明 5 个段但段表被截断（只有 2 个段表字节）：期望 truncated_segment_table（available=29, needed=32）。",
        "construction": "取 serial=0x12345678 seq=3 granule=11 flags=BOS|EOS、lacing=[10]*5 载荷 'P'*50 的 82 字节页，截为前 29 字节（27 头 + 2 段表字节）。",
        "expect": {"valid": False, "error_codes": ["truncated_segment_table"], "warning_codes": [], "pages": 0, "streams": 0, "packets": 0, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "seq_gap.ogg", "build": _seq_gap, "category": "invalid",
        "description": "页序号断序：同流页序号 0,2,3（缺 seq=1）。期望 sequence_gap（expected=1, actual=2, missing_pages=1）；包仍按结构重组（3 包）。",
        "construction": "serial=0x0000A1A1: p0 BOS seq0 granule=1 [4] 'zero'; p1 seq2 granule=2 [3] 'two'; p2 EOS seq3 granule=3 [5] 'three'。",
        "expect": {"valid": False, "error_codes": ["sequence_gap"], "warning_codes": [], "pages": 3, "streams": 1, "packets": 3, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "missing_bos.ogg", "build": _missing_bos, "category": "invalid",
        "description": "流的第一页没有 BOS 标志：期望 missing_bos（offset=0, page_index=0, sequence=0）；包仍重组，first_in_stream 全为 false，complete=false。",
        "construction": "serial=0x0000B0B0: p0 flags=0 seq0 granule=1 [5] 'first'; p1 EOS seq1 granule=2 [4] 'last'。",
        "expect": {"valid": False, "error_codes": ["missing_bos"], "warning_codes": [], "pages": 2, "streams": 1, "packets": 2, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "missing_eos.ogg", "build": _missing_eos, "category": "invalid",
        "description": "流在 EOF 结束但无 EOS 页：期望 missing_eos（offset=EOF, last_page_index=1, last_sequence=1）；两包均完整，无 incomplete_packet。",
        "construction": "serial=0x0000E0E1: p0 BOS seq0 granule=1 [3] 'one'; p1 无 flags seq1 granule=2 [3] 'two'; 文件到此结束。",
        "expect": {"valid": False, "error_codes": ["missing_eos"], "warning_codes": [], "pages": 2, "streams": 1, "packets": 2, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "continuation_missing.ogg", "build": _continuation_missing, "category": "invalid",
        "description": "上一页以 255 结束（包未完）但下一页未置 continued：期望 continuation_flag_missing；丢弃 255 字节残包（进 orphaned_partials），后续新包 'end' 正常重组。",
        "construction": "serial=0x0000C0C0: p0 BOS seq0 granule=1 lacing=[4,255] 载荷 'done'+'X'*255（'done' 完成，'X'*255 为未完成包开头）; p1 EOS seq1 granule=2 flags=EOS（无 continued）lacing=[3] 载荷 'end'。",
        "expect": {"valid": False, "error_codes": ["continuation_flag_missing"], "warning_codes": [], "pages": 2, "streams": 1, "packets": 2, "orphaned": 1, "complete_streams": 0, "orphan_reasons": ["continuation_flag_missing"]},
    },
    {
        "name": "continuation_unexpected.ogg", "build": _continuation_unexpected, "category": "invalid",
        "description": "上一页没有未完成包但下一页置了 continued：期望 unexpected_continuation；该页首片段 'de'（lacing 2）无起点被丢弃进 orphaned_partials，其后新包 'fgh' 正常重组。",
        "construction": "serial=0x0000C1C1: p0 BOS seq0 granule=1 [3] 'abc'; p1 flags=continued|EOS seq1 granule=9 lacing=[2,3] 载荷 'de'+'fgh'。",
        "expect": {"valid": False, "error_codes": ["unexpected_continuation"], "warning_codes": [], "pages": 2, "streams": 1, "packets": 2, "orphaned": 1, "complete_streams": 0, "orphan_reasons": ["unexpected_continuation"]},
    },
    {
        "name": "reserved_flags.ogg", "build": _reserved_flags, "category": "invalid",
        "description": "header_type_flag 保留位 0x08 被置位（flags=0x0E）：期望 reserved_flag_bits；页仍按低位 BOS|EOS 参与重组，流有 1 包但 error，complete=false。",
        "construction": "serial=0x0000F00D，单页 flags=0x0E（bos|eos|reserved 0x08）seq=0 granule=3 lacing=[4] 载荷 'data'，CRC 正常。",
        "expect": {"valid": False, "error_codes": ["reserved_flag_bits"], "warning_codes": [], "pages": 1, "streams": 1, "packets": 1, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "duplicate_bos.ogg", "build": _duplicate_bos, "category": "invalid",
        "description": "同流出现第二个 BOS 页：期望 duplicate_bos（offset=p1 偏移, page_index=1, sequence=1）；3 包仍重组，complete=false。",
        "construction": "serial=0x0000D0D0: p0 BOS seq0 granule=1 [1] 'a'; p1 BOS seq1 granule=2 [1] 'b'; p2 EOS seq2 granule=3 [1] 'c'。",
        "expect": {"valid": False, "error_codes": ["duplicate_bos"], "warning_codes": [], "pages": 3, "streams": 1, "packets": 3, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "page_after_eos.ogg", "build": _page_after_eos, "category": "invalid",
        "description": "EOS 页之后同流又出现一页：期望 page_after_eos（offset=p1 偏移）；两包仍重组，has_eos=true 但 complete=false。",
        "construction": "serial=0x0000EAEA: p0 BOS|EOS seq0 granule=1 [1] 'a'; p1 无 flags seq1 granule=2 [1] 'b'。",
        "expect": {"valid": False, "error_codes": ["page_after_eos"], "warning_codes": [], "pages": 2, "streams": 1, "packets": 2, "orphaned": 0, "complete_streams": 0},
    },
    {
        "name": "warn_granule.ogg", "build": _warn_granule, "category": "warning_only",
        "description": "granule 与完成包不一致（仅警告）：p0 无包完成但 granule=5；p1 完成 1 包但 granule=-1。valid=true/status=ok_with_warnings；流 complete=true。",
        "construction": "serial=0x0000C2C2: p0 BOS seq0 granule=5 lacing=[255] 载荷 'G'*255（包未完，无包完成，granule 应为 -1）; p1 continued|EOS seq1 granule=-1 lacing=[3] 载荷 'END'（完成 258 字节包，granule 不应为 -1）。",
        "expect": {"valid": True, "error_codes": [], "warning_codes": ["granule_set_without_packet_end", "granule_minus_one_with_packet_end"], "pages": 2, "streams": 1, "packets": 1, "orphaned": 0, "complete_streams": 1},
    },
    {
        "name": "unfinished_packet.ogg", "build": _unfinished_packet, "category": "invalid",
        "description": "EOS 页结束时仍有未完成包（尾段仍为 255）：期望 incomplete_packet（at_eos=true，510 字节，start_page_index=0）；残包进 orphaned_partials，完整包 'abc' 保留。",
        "construction": "serial=0x0000C3C3: p0 BOS seq0 granule=3 lacing=[3,255] 载荷 'abc'+'X'*255; p1 continued|EOS seq1 granule=-1 lacing=[255] 载荷 'Y'*255（仍无终止段）。",
        "expect": {"valid": False, "error_codes": ["incomplete_packet"], "warning_codes": [], "pages": 2, "streams": 1, "packets": 1, "orphaned": 1, "complete_streams": 0, "orphan_reasons": ["incomplete_at_eos"]},
    },
]


# ---------------------------------------------------------------------------
# Build / analyse
# ---------------------------------------------------------------------------

def _fixture_specs() -> list[dict[str, Any]]:
    specs: list[dict[str, Any]] = []
    for entry in GENERATED:
        spec = dict(entry)
        spec["kind"] = "synthetic"
        spec["data"] = entry["build"]()
        specs.append(spec)
    for name in REAL_SAMPLES:
        # Read from the in-repo tracked fixture copy, not an external backup dir.
        src = OUT / name
        if not src.exists():
            raise SystemExit("missing real sample: %s" % src)
        data = src.read_bytes()
        codec = "Opus" if name.endswith(".opus") else "Vorbis"
        specs.append({
            "name": name,
            "kind": "real_sample",
            "category": "valid",
            "data": data,
            "description": "真实 %s 样本，原样复制自 moonmux_backup/testdata/%s（未改动任何字节）。" % (codec, name),
            "construction": "逐字节复制 moonmux_backup/testdata/%s；sha256 与源文件一致；期望 status=ok、无 error/warning。" % name,
            "expect": {"valid": True, "error_codes": [], "warning_codes": [], "complete_streams": 1},
        })
    return specs


def _assert_expect(name: str, report: dict[str, Any], expect: dict[str, Any]) -> None:
    def want(key: str, got: Any, expected: Any) -> None:
        if got != expected:
            raise SystemExit("fixture %s: expectation mismatch for %s: got %r, expected %r" % (name, key, got, expected))

    want("valid", report["valid"], expect["valid"])
    want("error_codes", report["error_codes"], expect["error_codes"])
    want("warning_codes", report["warning_codes"], expect["warning_codes"])
    # Counts are asserted when declared; the real samples only declare validity
    # and completeness (their exact counts are recorded in expected/*.json and
    # may legitimately differ if the upstream sample bytes ever change).
    for key, actual in (("pages", report["pages_total"]), ("streams", report["streams_total"]),
                        ("packets", report["packets_total"]), ("orphaned", report["orphaned_partials_total"]),
                        ("complete_streams", report["streams_complete"])):
        if key in expect:
            want(key, actual, expect[key])
    if "junk_bytes" in expect:
        want("junk_bytes", report["junk_bytes_total"], expect["junk_bytes"])
    if "segments_on_page" in expect:
        want("segments_on_page", report["pages"][0]["segments"], expect["segments_on_page"])
    if "payload_len" in expect:
        want("payload_len", report["pages"][0]["payload_len"], expect["payload_len"])
    if "page_totals" in expect:
        want("page_totals", [p["total_len"] for p in report["pages"]], expect["page_totals"])
    if "packet_lengths" in expect:
        want("packet_lengths", [q["length"] for q in report["streams"][0]["packets"]], expect["packet_lengths"])
    if "packet_granules" in expect:
        want("packet_granules", [q["granule"] for q in report["streams"][0]["packets"]], expect["packet_granules"])
    if "page_granules" in expect:
        want("page_granules", [p["granule"] for p in report["pages"]], expect["page_granules"])
    if "page_offsets" in expect:
        want("page_offsets", [p["offset"] for p in report["pages"]], expect["page_offsets"])
    if "orphan_reasons" in expect:
        want("orphan_reasons", [o["reason"] for s in report["streams"] for o in s["orphaned_partials"]], expect["orphan_reasons"])
    if "packets_by_serial" in expect:
        want("packets_by_serial", {s["serial"]: s["packet_count"] for s in report["streams"]}, expect["packets_by_serial"])


def build_all() -> tuple[list[dict[str, Any]], dict[str, dict[str, Any]], dict[str, bytes]]:
    """Build fixture bytes, oracle reports and canonical expected-JSON bytes."""
    specs = _fixture_specs()
    reports: dict[str, dict[str, Any]] = {}
    expected_blobs: dict[str, bytes] = {}
    for spec in specs:
        name = spec["name"]
        data = spec["data"]
        assert isinstance(data, bytes)
        report = ogg.analyze(data, name)
        _assert_expect(name, report, spec["expect"])
        expected_status = {"valid": "ok", "warning_only": "ok_with_warnings", "invalid": "invalid"}[spec["category"]]
        if report["status"] != expected_status:
            raise SystemExit("fixture %s: category %s but status %s" % (name, spec["category"], report["status"]))
        reports[name] = report
        expected_blobs[name] = ogg.dumps_report(report).encode("utf-8")
    return specs, reports, expected_blobs


# ---------------------------------------------------------------------------
# External reconciliation state / manifest / README
# ---------------------------------------------------------------------------

def load_external() -> dict[str, Any] | None:
    if EXTERNAL.exists():
        try:
            return json.loads(EXTERNAL.read_text(encoding="utf-8"))
        except Exception as exc:  # noqa: BLE001
            raise SystemExit("cannot parse %s: %s" % (EXTERNAL, exc))
    return None


def _external_summary(ext: dict[str, Any] | None) -> dict[str, Any]:
    if ext is None:
        return {
            "available": False,
            "status": "not_available",
            "note": "ffmpeg 未就绪，未做外部对账",
            "source": None,
        }
    return {
        "available": bool(ext.get("available")),
        "status": ext.get("status", "unknown"),
        "note": ext.get("note", ""),
        "source": "testdata/ogg/external_reconciliation.json",
        "ffmpeg": ext.get("ffmpeg"),
        "ffprobe": ext.get("ffprobe"),
        "ffmpeg_version": ext.get("ffmpeg_version"),
    }


def _external_confirmation(name: str, kind: str, ext: dict[str, Any] | None) -> dict[str, Any]:
    if kind != "real_sample":
        return {
            "status": "not_applicable",
            "tool": "ffmpeg/ffprobe",
            "confirmed": False,
            "details": "synthetic container fixture with non-codec payload; codec-level ffmpeg confirmation is not applicable (real samples carry the external check)",
        }
    if ext and ext.get("available") and name in ext.get("samples", {}):
        sample = ext["samples"][name]
        return {
            "status": sample.get("status", "unknown"),
            "tool": "ffmpeg/ffprobe",
            "confirmed": bool(sample.get("confirmed")),
            "details": sample.get("summary", ""),
        }
    return {
        "status": "not_available",
        "tool": "ffmpeg/ffprobe",
        "confirmed": False,
        "details": "ffmpeg 未就绪，未做外部对账",
    }


def _expected_rel(name: str) -> str:
    return "testdata/ogg/expected/%s.json" % name


def _fixture_rel(name: str) -> str:
    return "testdata/ogg/%s" % name


def build_manifest(
    specs: list[dict[str, Any]],
    reports: dict[str, dict[str, Any]],
    expected_blobs: dict[str, bytes],
    ext: dict[str, Any] | None,
) -> dict[str, Any]:
    entries: list[dict[str, Any]] = []
    for spec in specs:
        name = spec["name"]
        report = reports[name]
        blob = expected_blobs[name]
        entry = {
            "name": name,
            "path": _fixture_rel(name),
            "kind": spec["kind"],
            "category": spec["category"],
            "bytes": len(spec["data"]),
            "sha256": ogg.sha256_hex(spec["data"]),
            "expected_valid": report["valid"],
            "expected_status": report["status"],
            "expected_error_codes": list(report["error_codes"]),
            "expected_warning_codes": list(report["warning_codes"]),
            "expected_pages": report["pages_total"],
            "expected_streams": report["streams_total"],
            "expected_streams_complete": report["streams_complete"],
            "expected_packets": report["packets_total"],
            "expected_orphaned_partials": report["orphaned_partials_total"],
            "expected_json": _expected_rel(name),
            "expected_json_bytes": len(blob),
            "expected_json_sha256": ogg.sha256_hex(blob),
            "description": spec["description"],
            "construction": spec["construction"],
            "external_confirmation": _external_confirmation(name, spec["kind"], ext),
        }
        entries.append(entry)

    counts = {
        "total": len(entries),
        "synthetic": sum(1 for e in entries if e["kind"] == "synthetic"),
        "real_sample": sum(1 for e in entries if e["kind"] == "real_sample"),
        "valid": sum(1 for e in entries if e["category"] == "valid"),
        "warning_only": sum(1 for e in entries if e["category"] == "warning_only"),
        "invalid": sum(1 for e in entries if e["category"] == "invalid"),
    }
    return {
        "schema": "moonmux-ogg-fixtures-v1",
        "description": "Deterministic Ogg (RFC 3533) fixture corpus + expected oracle reports for differential verification of the MoonBit Ogg implementation.",
        "oracle": {"path": "tools/oracle/ogg_oracle.py", "name": ogg.ORACLE_NAME, "version": ogg.ORACLE_VERSION, "spec": ogg.SPEC_NAME},
        "generator": "tools/oracle/make_fixtures.py",
        "expected_dir": "testdata/ogg/expected",
        "deterministic": True,
        "counts": counts,
        "total_fixture_bytes": sum(e["bytes"] for e in entries),
        "total_expected_bytes": sum(e["expected_json_bytes"] for e in entries),
        "external_tools": _external_summary(ext),
        "how_to_regenerate": [
            "D:\\Miniconda\\python.exe tools\\oracle\\make_fixtures.py",
            "D:\\Miniconda\\python.exe tools\\oracle\\make_fixtures.py --check",
            "D:\\Miniconda\\python.exe tools\\oracle\\make_fixtures.py --external   (optional: rerun ffmpeg/ffprobe checks)",
        ],
        "fixtures": entries,
    }


def render_fixtures_readme(manifest: dict[str, Any]) -> str:
    counts = manifest["counts"]
    ext = manifest["external_tools"]
    if ext.get("available"):
        ext_text = "已就绪并通过 `ogg_ffmpeg_check.py` 对账（status=%s）；细节见 `external_reconciliation.json` 与 `verification/M0-oracle.md`。" % ext.get("status")
    else:
        ext_text = "**ffmpeg 未就绪，未做外部对账**（`%s`）；真实样本仅由本 oracle 独立解析，期望 JSON 已生成。" % (ext.get("note") or "ffmpeg not available")
    lines: list[str] = []
    a = lines.append
    a("# testdata/ogg — Ogg 语料与期望结果")
    a("")
    a("本目录由 `tools/oracle/make_fixtures.py` **确定性生成**（不含时间戳）；不要手工编辑，改生成器或 `tools/oracle/ogg_oracle.py` 后重新生成：")
    a("")
    a("```powershell")
    a("D:\\Miniconda\\python.exe tools\\oracle\\make_fixtures.py           # 重新生成 fixture / expected / manifest / 本 README")
    a("D:\\Miniconda\\python.exe tools\\oracle\\make_fixtures.py --check   # 只读校验磁盘内容是否与生成器一致")
    a("D:\\Miniconda\\python.exe tools\\oracle\\make_fixtures.py --external  # 可选：重新运行 ffmpeg/ffprobe 对账并更新 manifest")
    a("```")
    a("")
    a("## 概览")
    a("")
    a("- 语料：**%d** 个 fixture = synthetic **%d** + real_sample **%d**；分类 valid **%d** / warning_only **%d** / invalid **%d**。" % (
        counts["total"], counts["synthetic"], counts["real_sample"], counts["valid"], counts["warning_only"], counts["invalid"]))
    a("- 字节数：fixture 合计 **%d** 字节；expected JSON 合计 **%d** 字节。" % (manifest["total_fixture_bytes"], manifest["total_expected_bytes"]))
    a("- oracle：`tools/oracle/ogg_oracle.py` v%s（独立 Python 实现，规范 RFC 3533；不依赖本库/旧库/Rust 参考实现）。" % manifest["oracle"]["version"])
    a("- 外部对账：%s" % ext_text)
    a("- 机器可读索引：`fixtures.json`（含每个文件的字节数、sha256、期望分类/错误码/计数、构造方式、外部确认状态）；期望 JSON 在 `expected/<文件名>.json`（含全部页字段与每包 sha256/长度/granule/边界标志）。")
    a("")
    a("## 判定语义（与 `tools/oracle/README.md` 一致）")
    a("")
    a("- `valid` ⇔ `error_count == 0`；`status` ∈ `ok` / `ok_with_warnings` / `invalid`。warning 不使文件 invalid。")
    a("- `--check` 默认：valid（含 warning）→ 退出码 0；invalid → 1；`--check --strict` 时 warning 也判失败；用法/IO 错误 → 2。")
    a("- **页级隔离**：版本≠0 或 CRC 校验失败的页仍出现在 `pages[]`（`admissible=false`，带 `error_codes`），但不进入逻辑流/包重组；因此 `bad_crc.ogg`/`bad_version.ogg` 有页记录、无 stream/packet。")
    a("- **保留位**：`header_type_flag` 的 0x08+ 位非零是 error（`reserved_flag_bits`），但低 3 位仍可解释，页**不隔离**，照常参与重组。")
    a("- **不完整页**（截断的头/段表/载荷）不产生 `pages[]` 记录，细节（期望/可用字节数等）在 `findings`。")
    a("- **流校验**：缺 BOS（`missing_bos`）、重复 BOS（`duplicate_bos`）、缺 EOS（`missing_eos`）、EOS 后仍有同流页（`page_after_eos`）、序号断档/倒退（`sequence_gap`/`sequence_out_of_order`）、continued 标志与未完成包不一致（`continuation_flag_missing`/`unexpected_continuation`）、包未完成（`incomplete_packet`）均为 **error**。")
    a("- **垃圾**：首个 `OggS` 之前/两页之间被跳过的字节（`leading_junk`/`skipped_junk`）以及最后一页之后不含 `OggS` 的尾随字节（`trailing_junk`）均为 **warning**；纯垃圾/空文件为 error（`no_ogg_pages`/`empty_input`）；任何位置出现 `OggS` 候选但不足 27 字节按 `truncated_header` 处理。")
    a("- **granule 一致性**（仅 warning）：页无完成包但 granule≠-1（`granule_set_without_packet_end`），或有完成包但 granule=-1（`granule_minus_one_with_packet_end`）。granule 的 codec 语义不做判断。")
    a("- **包重组是结构性的**：即使出现断序/缺 BOS 等 error，只要 lacing 结构完整，完整包仍按顺序输出；`first_in_stream`/`last_in_stream` 按“结束页带 BOS/EOS 且包是该页第一个/最后一个包”计算（镜像 Rust 参考的 `first_packet_stream`/`last_packet_stream`），因此 `missing_bos.ogg` 的包 first_in_stream 均为 false，`duplicate_bos.ogg` 两个 BOS 页的首包都为 true。")
    a("")
    a("## fixture 一览")
    a("")
    a("| 文件 | 类别 | kind | bytes | pages | streams | packets | status | error_codes | warning_codes | 说明 |")
    a("|---|---|---|---:|---:|---:|---:|---|---|---|---|")
    for e in manifest["fixtures"]:
        a("| `%s` | %s | %s | %d | %d | %d | %d | %s | %s | %s | %s |" % (
            e["name"], e["category"], e["kind"], e["bytes"], e["expected_pages"], e["expected_streams"], e["expected_packets"],
            e["expected_status"], ", ".join(e["expected_error_codes"]) or "-", ", ".join(e["expected_warning_codes"]) or "-", e["description"]))
    a("")
    a("## 构造与期望明细")
    a("")
    for e in manifest["fixtures"]:
        a("### `%s`" % e["name"])
        a("")
        a("- 分类：**%s**（`expected_valid=%s`，`status=%s`）；%d 字节；sha256 `%s`。" % (
            e["category"], str(e["expected_valid"]).lower(), e["expected_status"], e["bytes"], e["sha256"]))
        a("- 计数：pages=%d，streams=%d（complete %d），packets=%d，orphaned_partials=%d。" % (
            e["expected_pages"], e["expected_streams"], e["expected_streams_complete"], e["expected_packets"], e["expected_orphaned_partials"]))
        a("- 期望错误码：`%s`；期望警告码：`%s`。" % (e["expected_error_codes"] or "（无）", e["expected_warning_codes"] or "（无）"))
        a("- 构造：%s" % e["construction"])
        a("- 期望 JSON：`%s`（sha256 `%s`）。" % (e["expected_json"], e["expected_json_sha256"]))
        a("- 外部确认：%s" % e["external_confirmation"]["status"])
        a("")
    a("## 外部对账")
    a("")
    a("- 状态：`%s` — %s" % (ext.get("status"), ext.get("note") or ""))
    if ext.get("available"):
        a("- ffmpeg：`%s`；ffprobe：`%s`；版本：%s" % (ext.get("ffmpeg"), ext.get("ffprobe"), ext.get("ffmpeg_version")))
        for name, sample in sorted((load_external() or {}).get("samples", {}).items()):
            a("- `%s`：status=%s，confirmed=%s — %s" % (name, sample.get("status"), sample.get("confirmed"), sample.get("summary", "")))
    else:
        a("- 说明：本机检查了 PATH、`D:\\ffmpeg\\bin`、`D:\\tools\\ffmpeg` 等位置，均未找到可用的 `ffmpeg`/`ffprobe`；未下载/安装，外部对账留待工具就绪后执行 `python tools/oracle/ogg_ffmpeg_check.py`（或 `make_fixtures.py --external`）。")
    a("- 真实样本仍由独立 oracle 完整解析（页/流/包/CRC/边界），期望 JSON 不依赖 ffmpeg。")
    a("")
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Write / check
# ---------------------------------------------------------------------------

def _dump_json(obj: Any) -> str:
    return json.dumps(obj, ensure_ascii=False, indent=2) + "\n"


def write_all(do_external: bool = False) -> int:
    specs, reports, expected_blobs = build_all()

    OUT.mkdir(parents=True, exist_ok=True)
    EXPECTED.mkdir(parents=True, exist_ok=True)

    for spec in specs:
        name = spec["name"]
        (OUT / name).write_bytes(spec["data"])
        (EXPECTED / (name + ".json")).write_bytes(expected_blobs[name])

    # External reconciliation runs after the real samples have been written so
    # that it operates on the fixture copies in testdata/ogg.
    if do_external:
        try:
            import ogg_ffmpeg_check
        except Exception as exc:  # noqa: BLE001
            raise SystemExit("cannot import ogg_ffmpeg_check.py: %s" % exc)
        result = ogg_ffmpeg_check.run_external_check(ROOT, write=True)
        print("external check: available=%s status=%s%s" % (
            result.get("available"), result.get("status"),
            (" — " + result.get("note", "")) if result.get("note") else ""))

    ext = load_external()
    manifest = build_manifest(specs, reports, expected_blobs, ext)
    readme = render_fixtures_readme(manifest)
    (OUT / "fixtures.json").write_text(_dump_json(manifest), encoding="utf-8", newline="\n")
    (OUT / "README.md").write_text(readme, encoding="utf-8", newline="\n")

    # Remove stale expected files that are no longer part of the corpus.
    expected_names = {s["name"] + ".json" for s in specs}
    for stale in sorted(EXPECTED.glob("*.json")):
        if stale.name not in expected_names:
            stale.unlink()

    print("wrote %d fixtures, %d expected JSON, fixtures.json (%d bytes), README.md (%d bytes)" % (
        len(specs), len(expected_blobs),
        (OUT / "fixtures.json").stat().st_size, (OUT / "README.md").stat().st_size))
    c = manifest["counts"]
    print("counts: total=%d synthetic=%d real=%d valid=%d warning_only=%d invalid=%d; fixtures=%d bytes, expected=%d bytes" % (
        c["total"], c["synthetic"], c["real_sample"], c["valid"], c["warning_only"], c["invalid"],
        manifest["total_fixture_bytes"], manifest["total_expected_bytes"]))
    return 0


def check_all() -> int:
    specs, reports, expected_blobs = build_all()
    ext = load_external()
    manifest = build_manifest(specs, reports, expected_blobs, ext)
    readme = render_fixtures_readme(manifest)

    problems: list[str] = []
    names = {s["name"] for s in specs}
    expected_names = {s["name"] + ".json" for s in specs}

    for spec in specs:
        name = spec["name"]
        path = OUT / name
        if not path.exists():
            problems.append("missing fixture: %s" % path.relative_to(ROOT))
        elif path.read_bytes() != spec["data"]:
            problems.append("fixture differs from generator output: %s" % path.relative_to(ROOT))
        exp_path = EXPECTED / (name + ".json")
        if not exp_path.exists():
            problems.append("missing expected: %s" % exp_path.relative_to(ROOT))
        elif exp_path.read_bytes() != expected_blobs[name]:
            problems.append("expected JSON differs from oracle output: %s" % exp_path.relative_to(ROOT))

    if not (OUT / "fixtures.json").exists():
        problems.append("missing manifest: testdata/ogg/fixtures.json")
    elif (OUT / "fixtures.json").read_text(encoding="utf-8") != _dump_json(manifest):
        problems.append("manifest differs from generator output: testdata/ogg/fixtures.json")
    if not (OUT / "README.md").exists():
        problems.append("missing testdata/ogg/README.md")
    elif (OUT / "README.md").read_text(encoding="utf-8") != readme:
        problems.append("README differs from generator output: testdata/ogg/README.md")

    # Unknown/stale files under testdata/ogg (top level and expected/).
    if OUT.exists():
        for path in sorted(OUT.iterdir()):
            if path.is_file() and path.name not in names and path.name not in GENERATED_ROOT_FILES:
                problems.append("unexpected file in testdata/ogg: %s" % path.name)
        if EXPECTED.exists():
            for path in sorted(EXPECTED.iterdir()):
                if path.is_file() and path.name not in expected_names:
                    problems.append("unexpected file in testdata/ogg/expected: %s" % path.name)

    if problems:
        for p in problems:
            print("PROBLEM: " + p)
        print("check FAILED: %d problem(s)" % len(problems))
        return 1
    print("check OK: %d fixtures, %d expected JSON files, fixtures.json, README.md are up to date and match the generator" % (len(specs), len(expected_blobs)))
    return 0


def main(argv: list[str] | None = None) -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[attr-defined]
        sys.stderr.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[attr-defined]
    except Exception:  # pragma: no cover
        pass
    parser = argparse.ArgumentParser(
        description="Deterministic generator/checker for testdata/ogg (Ogg oracle corpus).",
        epilog="Without --check the script (re)writes fixtures, expected JSON, fixtures.json and testdata/ogg/README.md.",
    )
    parser.add_argument("--check", action="store_true", help="read-only: verify on-disk corpus/expected/manifest/README match the generator; exit 1 on drift")
    parser.add_argument("--external", action="store_true", help="before writing/checking, run ogg_ffmpeg_check.py to refresh external_reconciliation.json (write mode only)")
    args = parser.parse_args(argv)
    if args.external and args.check:
        parser.error("--external cannot be combined with --check (run --external first, then --check)")
    if args.check:
        return check_all()
    return write_all(do_external=args.external)


if __name__ == "__main__":
    sys.exit(main())
