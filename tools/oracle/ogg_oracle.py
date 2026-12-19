#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Independent RFC 3533 (Ogg version 0) oracle, fixture writer and CLI.

This module is an independent Python 3 implementation written from RFC 3533
("The Ogg Encapsulation Format Version 0").  The only thing taken from the
RustAudio/ogg snapshot in ``reference/ogg-src`` is the three public CRC test
*constants* in its ``crc.rs`` unit test; the code here does not import, call
or link against the Rust reference, the MoonBit moonmux implementation, or
the legacy moonmux code.  It uses only the Python standard library.

Contents
--------
1. Ogg CRC-32 (polynomial 0x04C11DB7, init 0, no reflection, no final XOR)
   implemented twice (bitwise + 256-entry table) and cross-checked.
2. Independent Ogg writer helpers: ``lace_packet`` / ``lace_packets`` for
   packet lacing, and ``encode_page`` / ``encode_packets_page`` for complete
   pages with automatic CRC (any flags/granule/serial/sequence/segments).
3. Whole-file scanner and page parser (sync on ``OggS``, 27-byte header,
   segment table, payload, CRC verification, structural truncation checks).
4. Per-logical-stream packet reassembly (cross-page packets, continued flag,
   BOS/EOS, sequence continuity) plus validation findings.
5. JSON document (``analyze`` / ``dumps_report``) and text rendering.
6. Self-test (``--selftest``), CRC helper (``--crc HEX``), and CLI.

CLI
---
    python ogg_oracle.py FILE                 human-readable report
    python ogg_oracle.py FILE --json          full JSON report (see README)
    python ogg_oracle.py FILE --dump-pages    text page table only
    python ogg_oracle.py FILE --check         exit 0 = valid, 1 = invalid
    python ogg_oracle.py FILE --check --strict  warnings count as failure too
    python ogg_oracle.py FILE --check --json  machine-readable check
    python ogg_oracle.py --crc 3d3d21         CRC of hex bytes -> 0x9f858776
    python ogg_oracle.py --selftest           built-in vectors/round-trips

Exit codes: report modes return 0 when analysis completed (even for invalid
files); ``--check`` returns 0/1 according to validity; usage/IO errors return
2; ``--selftest`` returns 0/1.  See ``tools/oracle/README.md`` for the full
schema and the list of finding codes.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path
from typing import Any, Iterable

ORACLE_NAME = "ogg_oracle.py"
ORACLE_VERSION = "1.0.0"
SPEC_NAME = "RFC 3533 (Ogg encapsulation format version 0)"

CAPTURE = b"OggS"
HEADER_FIXED = 27

FLAG_CONTINUED = 0x01
FLAG_BOS = 0x02
FLAG_EOS = 0x04
FLAG_RESERVED_MASK = 0xF8

CRC_POLY = 0x04C11DB7
MASK32 = 0xFFFFFFFF
GRANULE_NONE = -1
_INT64_MIN = -(1 << 63)
_INT64_MAX = (1 << 63) - 1

# The three test constants below are copied from the public unit test in
# reference/ogg-src/src/crc.rs (RustAudio/ogg 0.9.1, BSD-3-Clause).  Note that
# the upstream array is 58 bytes (27 header + 1 lacing + 30 payload), not 74:
#   27 + page_segments(1) + lacing(0x1e = 30) = 58.
_UPSTREAM_PAGE = bytes([
    0x4F, 0x67, 0x67, 0x53, 0x00, 0x02, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x74, 0xA3,
    0x90, 0x5B, 0x00, 0x00, 0x00, 0x00,
    # The spec requires the CRC field to be zeroed while hashing.
    0x00, 0x00, 0x00, 0x00,
    0x01, 0x1E, 0x01, 0x76, 0x6F, 0x72,
    0x62, 0x69, 0x73, 0x00, 0x00, 0x00, 0x00, 0x02,
    0x44, 0xAC, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x80, 0xB5, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00,
    0xB8, 0x01,
])
_UPSTREAM_PAGE_CRC = 0x3D4E946D
_UPSTREAM_PAGE_HEADER27_CRC = 0x7B374DB8
_UPSTREAM_BANG_CRC = 0x9F858776


# ---------------------------------------------------------------------------
# 1. Ogg CRC-32 (RFC 3533: poly 0x04c11db7, init 0, no reflect, no final XOR)
# ---------------------------------------------------------------------------

def _build_crc_table() -> tuple[int, ...]:
    table = []
    for i in range(256):
        r = i << 24
        for _ in range(8):
            if r & 0x80000000:
                r = ((r << 1) ^ CRC_POLY) & MASK32
            else:
                r = (r << 1) & MASK32
        table.append(r & MASK32)
    return tuple(table)


CRC_TABLE = _build_crc_table()


def crc32_bitwise(data: bytes | bytearray | memoryview, crc: int = 0) -> int:
    """Bit-at-a-time Ogg CRC-32.  ``crc`` is the running value (init 0)."""
    crc &= MASK32
    for b in bytes(data):
        crc ^= b << 24
        for _ in range(8):
            if crc & 0x80000000:
                crc = ((crc << 1) ^ CRC_POLY) & MASK32
            else:
                crc = (crc << 1) & MASK32
    return crc & MASK32


def crc32_table(data: bytes | bytearray | memoryview, crc: int = 0) -> int:
    """Byte-at-a-time table Ogg CRC-32 (same parameters as crc32_bitwise)."""
    crc &= MASK32
    for b in bytes(data):
        crc = ((crc << 8) & MASK32) ^ CRC_TABLE[((crc >> 24) ^ b) & 0xFF]
    return crc & MASK32


def crc32(data: bytes | bytearray | memoryview, crc: int = 0) -> int:
    """Ogg CRC-32 used by the parser/writer (table implementation)."""
    return crc32_table(data, crc)


def calc_page_crc(page: bytes | bytearray | memoryview) -> int:
    """CRC of a complete Ogg page with its checksum field (bytes 22..26) zeroed."""
    page = bytes(page)
    if len(page) < HEADER_FIXED:
        raise ValueError("page shorter than 27-byte header")
    if page[:4] != CAPTURE:
        raise ValueError("page does not start with OggS capture pattern")
    zeroed = page[:22] + b"\x00\x00\x00\x00" + page[26:]
    return crc32(zeroed)


# ---------------------------------------------------------------------------
# 2. Independent Ogg writer helpers (used by make_fixtures.py and selftest)
# ---------------------------------------------------------------------------

def lace_packet(data: bytes) -> list[int]:
    """Lacing values of one complete packet.

    Segments are 255 bytes while at least 255 remain, followed by a final
    value < 255.  A zero-length packet is the single lacing value 0; a packet
    whose length is a multiple of 255 ends with a 0 lacing value.
    """
    data = bytes(data)
    n = len(data)
    return [255] * (n // 255) + [n % 255]


def lace_packets(packets: Iterable[bytes]) -> tuple[list[int], bytes]:
    """Concatenate complete packets into one page's (segments, payload).

    May produce more than 255 lacing values; callers must keep each page at
    <= 255 segments (encode_page rejects more).
    """
    segments: list[int] = []
    payload = bytearray()
    for packet in packets:
        packet = bytes(packet)
        segments.extend(lace_packet(packet))
        payload.extend(packet)
    return segments, bytes(payload)


def encode_page(
    serial: int,
    sequence: int,
    granule: int,
    segments: Iterable[int],
    payload: bytes = b"",
    flags: int = 0,
    version: int = 0,
    checksum_override: int | None = None,
) -> bytes:
    """Serialize one Ogg page, computing and storing the CRC automatically.

    All header fields are caller-controlled, including reserved flag bits and
    ``version``; only these parameters are validated as structurally
    encodable: serial/sequence are uint32, granule is int64 (-1 = no packet
    ends), 0 <= len(segments) <= 255, every lacing value 0..255, and
    sum(segments) == len(payload).

    ``checksum_override`` writes that raw uint32 into the CRC field instead of
    the computed value.  It exists so fixtures can carry a deliberately bad
    CRC while keeping an otherwise well-formed page (``checksum_override=0``
    or ``computed ^ 1``); normal callers leave it as None.
    """
    if not isinstance(serial, int) or not (0 <= serial <= MASK32):
        raise ValueError("serial must be an unsigned 32-bit integer")
    if not isinstance(sequence, int) or not (0 <= sequence <= MASK32):
        raise ValueError("sequence must be an unsigned 32-bit integer")
    if not isinstance(granule, int) or not (_INT64_MIN <= granule <= _INT64_MAX):
        raise ValueError("granule must be a signed 64-bit integer")
    if not isinstance(flags, int) or not (0 <= flags <= 0xFF):
        raise ValueError("flags must be one byte (0..255)")
    if not isinstance(version, int) or not (0 <= version <= 0xFF):
        raise ValueError("version must be one byte (0..255)")
    segs = list(segments)
    if len(segs) > 255:
        raise ValueError("a page can carry at most 255 segments, got %d" % len(segs))
    for s in segs:
        if not isinstance(s, int) or not (0 <= s <= 255):
            raise ValueError("every lacing value must be an integer 0..255, got %r" % (s,))
    payload = bytes(payload)
    if sum(segs) != len(payload):
        raise ValueError(
            "sum of lacing values (%d) must equal payload length (%d)" % (sum(segs), len(payload))
        )

    header = bytearray()
    header += CAPTURE
    header.append(version & 0xFF)
    header.append(flags & 0xFF)
    header += (granule & 0xFFFFFFFFFFFFFFFF).to_bytes(8, "little", signed=False)
    header += serial.to_bytes(4, "little")
    header += sequence.to_bytes(4, "little")
    header += b"\x00\x00\x00\x00"  # CRC field, zeroed while hashing
    header.append(len(segs))
    header += bytes(segs)

    page = bytearray(header)
    page += payload
    computed = crc32(page)
    stored = computed if checksum_override is None else (checksum_override & MASK32)
    page[22:26] = stored.to_bytes(4, "little")
    return bytes(page)


def encode_packets_page(
    serial: int,
    sequence: int,
    packets: Iterable[bytes],
    granule: int = GRANULE_NONE,
    flags: int = 0,
    version: int = 0,
    checksum_override: int | None = None,
) -> bytes:
    """Serialize one page that contains the given complete packets back to back."""
    segments, payload = lace_packets(packets)
    return encode_page(
        serial,
        sequence,
        granule,
        segments,
        payload,
        flags=flags,
        version=version,
        checksum_override=checksum_override,
    )


# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

def sha256_hex(data: bytes | bytearray | memoryview) -> str:
    return hashlib.sha256(bytes(data)).hexdigest()


def hex32(value: int) -> str:
    return "0x%08x" % (value & MASK32)


def _yn(value: bool) -> str:
    return "yes" if value else "no"


def _err(code: str, message: str, **fields: Any) -> dict[str, Any]:
    finding: dict[str, Any] = {"severity": "error", "code": code, "message": message}
    finding.update(fields)
    return finding


def _warn(code: str, message: str, **fields: Any) -> dict[str, Any]:
    finding: dict[str, Any] = {"severity": "warning", "code": code, "message": message}
    finding.update(fields)
    return finding


def _unique_codes(findings: list[dict[str, Any]], severity: str) -> list[str]:
    out: list[str] = []
    for finding in findings:
        if finding["severity"] == severity and finding["code"] not in out:
            out.append(finding["code"])
    return out


# ---------------------------------------------------------------------------
# 3. Whole-file scanner / page parser
# ---------------------------------------------------------------------------

def _scan_pages(data: bytes, findings: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Split ``data`` into complete Ogg pages, appending page-level findings.

    Scanning rules (see README):
      * bytes before a capture pattern are skipped: a warning (``leading_junk``
        before the first page, ``skipped_junk`` between pages), except that a
        file with no OggS at all is an error (``no_ogg_pages``);
      * bytes after the last complete page that do not begin an ``OggS``
        candidate are ``trailing_junk`` (warning only);
      * an ``OggS`` candidate at EOF with fewer than 27 bytes available is
        ``truncated_header`` (error), never silently treated as junk;
      * truncated segment table / payload are errors, and no page record is
        emitted for the incomplete page;
      * a structurally complete page is always recorded in ``pages``, even if
        its version or CRC is invalid (``admissible=false`` in that case).
    """
    n = len(data)
    pages: list[dict[str, Any]] = []

    if n == 0:
        findings.append(_err("empty_input", "file is empty (0 bytes); no Ogg page can be decoded", offset=0, size=0))
        return pages

    pos = 0
    while pos < n:
        idx = data.find(CAPTURE, pos)
        if idx < 0:
            if not pages:
                findings.append(_err(
                    "no_ogg_pages",
                    "no 'OggS' capture pattern found in %d byte(s); not an Ogg physical bitstream" % n,
                    offset=0,
                    length=n,
                    sha256=sha256_hex(data),
                ))
            else:
                junk = data[pos:]
                findings.append(_warn(
                    "trailing_junk",
                    "%d byte(s) after the last complete page do not start a page (ignored; warning only)" % len(junk),
                    offset=pos,
                    length=len(junk),
                    sha256=sha256_hex(junk),
                ))
            break

        if idx > pos:
            junk = data[pos:idx]
            if not pages:
                findings.append(_warn(
                    "leading_junk",
                    "skipped %d byte(s) before the first 'OggS' capture pattern" % len(junk),
                    offset=pos,
                    length=len(junk),
                    sha256=sha256_hex(junk),
                ))
            else:
                findings.append(_warn(
                    "skipped_junk",
                    "skipped %d byte(s) between pages while resynchronising on 'OggS'" % len(junk),
                    offset=pos,
                    length=len(junk),
                    sha256=sha256_hex(junk),
                ))
            pos = idx

        offset = idx
        if offset + HEADER_FIXED > n:
            avail = n - offset
            findings.append(_err(
                "truncated_header",
                "page header at offset %d is truncated: %d of %d header bytes present" % (offset, avail, HEADER_FIXED),
                offset=offset,
                available=avail,
                needed=HEADER_FIXED,
                sha256=sha256_hex(data[offset:]),
            ))
            break

        version = data[offset + 4]
        flags = data[offset + 5]
        granule = int.from_bytes(data[offset + 6:offset + 14], "little", signed=True)
        serial = int.from_bytes(data[offset + 14:offset + 18], "little")
        sequence = int.from_bytes(data[offset + 18:offset + 22], "little")
        checksum = int.from_bytes(data[offset + 22:offset + 26], "little")
        segment_count = data[offset + 26]
        header_len = HEADER_FIXED + segment_count

        if offset + header_len > n:
            avail = n - offset
            findings.append(_err(
                "truncated_segment_table",
                "page at offset %d declares %d segment(s) but the segment table is truncated: need %d header bytes, %d available"
                % (offset, segment_count, header_len, avail),
                offset=offset,
                available=avail,
                needed=header_len,
                version=version,
                flags=flags,
                granule=granule,
                serial=serial,
                serial_hex=hex32(serial),
                sequence=sequence,
                segment_count=segment_count,
            ))
            break

        segments = list(data[offset + HEADER_FIXED:offset + header_len])
        payload_len = sum(segments)
        total_len = header_len + payload_len

        if offset + total_len > n:
            avail = n - offset
            payload_avail = max(0, avail - header_len)
            findings.append(_err(
                "truncated_payload",
                "page at offset %d (serial %s, seq %d) declares %d payload byte(s) in %d segment(s); only %d of %d payload byte(s) present (%d of %d page bytes)"
                % (offset, hex32(serial), sequence, payload_len, segment_count, min(payload_avail, payload_len), payload_len, avail, total_len),
                offset=offset,
                available=avail,
                needed=total_len,
                header_len=header_len,
                payload_expected=payload_len,
                payload_available=min(payload_avail, payload_len),
                segment_count=segment_count,
                segments=segments,
                version=version,
                flags=flags,
                granule=granule,
                serial=serial,
                serial_hex=hex32(serial),
                sequence=sequence,
                checksum=checksum,
            ))
            break

        page_bytes = data[offset:offset + total_len]
        calc = calc_page_crc(page_bytes)
        crc_ok = calc == checksum
        page_index = len(pages)
        page_error_codes: list[str] = []

        if version != 0:
            findings.append(_err(
                "invalid_version",
                "page at offset %d has stream_structure_version %d; RFC 3533 defines only version 0" % (offset, version),
                offset=offset,
                page_index=page_index,
                version=version,
                serial=serial,
                serial_hex=hex32(serial),
                sequence=sequence,
            ))
            page_error_codes.append("invalid_version")

        if not crc_ok:
            findings.append(_err(
                "bad_crc",
                "page at offset %d CRC mismatch: stored %s, calculated %s" % (offset, hex32(checksum), hex32(calc)),
                offset=offset,
                page_index=page_index,
                serial=serial,
                serial_hex=hex32(serial),
                sequence=sequence,
                checksum=checksum,
                checksum_calc=calc,
            ))
            page_error_codes.append("bad_crc")

        reserved_bits = flags & FLAG_RESERVED_MASK
        if reserved_bits:
            findings.append(_err(
                "reserved_flag_bits",
                "page at offset %d has reserved header_type_flag bits set (0x%02x); RFC 3533 defines only bits 0x01/0x02/0x04"
                % (offset, reserved_bits),
                offset=offset,
                page_index=page_index,
                flags=flags,
                reserved_bits=reserved_bits,
                serial=serial,
                serial_hex=hex32(serial),
                sequence=sequence,
            ))
            page_error_codes.append("reserved_flag_bits")

        ends_with_continued = bool(segments) and segments[-1] == 255
        packets_ended = sum(1 for s in segments if s < 255)
        admissible = (version == 0) and crc_ok

        page = {
            "index": page_index,
            "offset": offset,
            "total_len": total_len,
            "header_len": header_len,
            "version": version,
            "flags": flags,
            "flags_hex": "0x%02x" % flags,
            "continued": bool(flags & FLAG_CONTINUED),
            "bos": bool(flags & FLAG_BOS),
            "eos": bool(flags & FLAG_EOS),
            "reserved_bits": reserved_bits,
            "granule": granule,
            "serial": serial,
            "serial_hex": hex32(serial),
            "sequence": sequence,
            "checksum": checksum,
            "checksum_hex": hex32(checksum),
            "checksum_calc": calc,
            "checksum_calc_hex": hex32(calc),
            "checksum_ok": crc_ok,
            "segment_count": segment_count,
            "segments": segments,
            "payload_len": payload_len,
            "packet_count": packets_ended,
            "ends_with_continued": ends_with_continued,
            "admissible": admissible,
            "error_codes": page_error_codes,
        }
        pages.append(page)
        pos = offset + total_len

    return pages


# ---------------------------------------------------------------------------
# 4. Logical-stream packet reassembly and validation findings
# ---------------------------------------------------------------------------

def _assemble(data: bytes, pages: list[dict[str, Any]], findings: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Reassemble packets per logical stream from admissible pages.

    Only pages with ``admissible == true`` (version 0 and valid CRC) take part
    in stream assembly; CRC-failed / bad-version pages stay visible in
    ``pages`` but are quarantined.  Every admissibility-independent error is
    still reported as a finding.  Packets are assembled structurally from the
    lacing values, so e.g. a sequence gap does not prevent the neighbouring
    pages' complete packets from being reported.
    """
    order: list[int] = []
    states: dict[int, dict[str, Any]] = {}

    def add(severity: str, code: str, message: str, serial: int, **fields: Any) -> dict[str, Any]:
        finding = _finding(severity, code, message, serial=serial, serial_hex=hex32(serial), **fields)
        findings.append(finding)
        if serial in states:
            bucket = states[serial]["error_codes"] if severity == "error" else states[serial]["warning_codes"]
            if code not in bucket:
                bucket.append(code)
        return finding

    def finalize_orphan(st: dict[str, Any], cur: dict[str, Any], reason: str | None = None) -> dict[str, Any]:
        reason_text = reason or cur.get("orphan_reason") or "orphan"
        raw = bytes(cur["data"])
        entry = {
            "reason": reason_text,
            "has_start": cur["kind"] == "valid",
            "length": len(raw),
            "sha256": sha256_hex(raw),
            "start_page_index": cur["start_page_index"],
            "start_page_offset": cur["start_page_offset"],
            "start_sequence": cur["start_sequence"],
            "start_segment_index": cur["start_segment_index"],
            "end_page_index": cur.get("end_page_index"),
            "end_sequence": cur.get("end_sequence"),
            "end_segment_index": cur.get("end_segment_index"),
        }
        st["orphaned"].append(entry)
        return entry

    def emit_unexpected_continuation(serial: int, entry: dict[str, Any]) -> None:
        add(
            "error",
            "unexpected_continuation",
            "continued flag set but no packet is open; %d-byte fragment from page %d has no valid start and was dropped"
            % (entry["length"], entry["start_page_index"]),
            serial,
            offset=entry["start_page_offset"],
            page_index=entry["start_page_index"],
            sequence=entry["start_sequence"],
            orphaned_length=entry["length"],
            orphaned_sha256=entry["sha256"],
            orphaned_end_page_index=entry["end_page_index"],
            orphaned_end_sequence=entry["end_sequence"],
        )

    def handle_missing_continuation(st: dict[str, Any], partial: dict[str, Any], page: dict[str, Any], serial: int) -> None:
        raw = bytes(partial["data"])
        add(
            "error",
            "continuation_flag_missing",
            "previous page ended with an unfinished packet but page %d (seq %d) does not set the continued flag; %d-byte partial packet was dropped"
            % (page["index"], page["sequence"], len(raw)),
            serial,
            offset=page["offset"],
            page_index=page["index"],
            sequence=page["sequence"],
            previous_sequence=st["prev_sequence"],
            orphaned_length=len(raw),
            orphaned_sha256=sha256_hex(raw),
            orphaned_start_page_index=partial["start_page_index"],
            orphaned_start_sequence=partial["start_sequence"],
        )
        reason = "continuation_flag_missing" if partial["kind"] == "valid" else None
        entry = finalize_orphan(st, partial, reason=reason)
        if partial["kind"] == "orphan":
            emit_unexpected_continuation(serial, entry)

    # Physical-order state for the grouped-multiplexing rule (RFC 3533 §4 /
    # Appendix A): all BOS pages of a group must precede every data page. A
    # new logical stream may start with BOS after data pages only once every
    # earlier stream has ended (chained streams).
    seen_data_page = False

    for page in pages:
        if not page["admissible"]:
            continue

        serial = page["serial"]
        page_index = page["index"]
        offset = page["offset"]
        sequence = page["sequence"]
        segs = page["segments"]

        if serial not in states:
            order.append(serial)
            states[serial] = {
                "serial": serial,
                "page_indices": [],
                "page_offsets": [],
                "page_sequences": [],
                "packets": [],
                "orphaned": [],
                "partial": None,
                "prev_sequence": None,
                "has_bos": False,
                "has_eos": False,
                "eos_page_index": None,
                "eos_page_sequence": None,
                "bos_page_index": None,
                "error_codes": [],
                "warning_codes": [],
            }
        st = states[serial]

        # --- physical grouped-BOS ordering ---------------------------------
        # A BOS page for a not-yet-seen stream that appears after a data page
        # is a late BOS when any earlier stream is still open. Chained streams
        # are allowed: the earlier streams have all carried EOS by then.
        first_page_of_stream = st["prev_sequence"] is None
        if page["bos"] and first_page_of_stream and seen_data_page:
            open_prior = [s for s in order if s != serial and not states[s]["has_eos"]]
            if open_prior:
                add(
                    "error",
                    "late_bos",
                    "BOS page %d (seq %d) for new logical stream %s appears after data pages while logical stream(s) %s have not ended; grouped multiplexing requires all BOS pages before any data page"
                    % (page_index, sequence, hex32(serial), ", ".join(hex32(s) for s in open_prior)),
                    serial,
                    offset=offset,
                    page_index=page_index,
                    sequence=sequence,
                    open_streams=[hex32(s) for s in open_prior],
                )

        # --- BOS / EOS / sequence continuity -------------------------------
        if st["prev_sequence"] is None:
            if not page["bos"]:
                add(
                    "error",
                    "missing_bos",
                    "first page of logical stream %s lacks the BOS flag" % hex32(serial),
                    serial,
                    offset=offset,
                    page_index=page_index,
                    sequence=sequence,
                )
        else:
            if page["bos"]:
                add(
                    "error",
                    "duplicate_bos",
                    "BOS flag set on page %d (seq %d) after the first page of logical stream %s"
                    % (page_index, sequence, hex32(serial)),
                    serial,
                    offset=offset,
                    page_index=page_index,
                    sequence=sequence,
                )
            expected = (st["prev_sequence"] + 1) & MASK32
            if sequence != expected:
                delta = (sequence - expected) & MASK32
                if delta < 0x80000000:
                    add(
                        "error",
                        "sequence_gap",
                        "page sequence %d does not follow %d (expected %d); %d page(s) appear to be missing"
                        % (sequence, st["prev_sequence"], expected, delta),
                        serial,
                        offset=offset,
                        page_index=page_index,
                        sequence=sequence,
                        expected_sequence=expected,
                        previous_sequence=st["prev_sequence"],
                        missing_pages=delta,
                    )
                else:
                    add(
                        "error",
                        "sequence_out_of_order",
                        "page sequence %d goes backwards relative to expected %d (previous %d)"
                        % (sequence, expected, st["prev_sequence"]),
                        serial,
                        offset=offset,
                        page_index=page_index,
                        sequence=sequence,
                        expected_sequence=expected,
                        previous_sequence=st["prev_sequence"],
                        backward_by=(expected - sequence) & MASK32,
                    )
            if st["has_eos"]:
                add(
                    "error",
                    "page_after_eos",
                    "page %d (seq %d) for logical stream %s appears after a page carrying the EOS flag"
                    % (page_index, sequence, hex32(serial)),
                    serial,
                    offset=offset,
                    page_index=page_index,
                    sequence=sequence,
                    eos_page_index=st["eos_page_index"],
                    eos_sequence=st["eos_page_sequence"],
                )

        # Page-level errors (reserved flag bits) are surfaced on the stream too.
        for code in page["error_codes"]:
            if code not in st["error_codes"]:
                st["error_codes"].append(code)

        # --- granule-position consistency (warnings; codec-independent part) --
        ended = page["packet_count"]
        if ended == 0 and page["granule"] != GRANULE_NONE:
            add(
                "warning",
                "granule_set_without_packet_end",
                "page %d (seq %d) carries granule %d but no packet ends on it (RFC 3533 uses -1 for that case)"
                % (page_index, sequence, page["granule"]),
                serial,
                offset=offset,
                page_index=page_index,
                sequence=sequence,
                granule=page["granule"],
                packets_ended=0,
            )
        elif ended > 0 and page["granule"] == GRANULE_NONE:
            add(
                "warning",
                "granule_minus_one_with_packet_end",
                "page %d (seq %d) carries granule -1 although %d packet(s) end on it"
                % (page_index, sequence, ended),
                serial,
                offset=offset,
                page_index=page_index,
                sequence=sequence,
                granule=-1,
                packets_ended=ended,
            )

        # --- page membership bookkeeping ------------------------------------
        st["page_indices"].append(page_index)
        st["page_offsets"].append(offset)
        st["page_sequences"].append(sequence)
        if page["bos"] and st["bos_page_index"] is None:
            st["bos_page_index"] = page_index
        if page["bos"]:
            st["has_bos"] = True
        if page["eos"]:
            st["has_eos"] = True
            if st["eos_page_index"] is None:
                st["eos_page_index"] = page_index
                st["eos_page_sequence"] = sequence

        # --- reassembly -----------------------------------------------------
        partial = st["partial"]
        nseg = len(segs)

        if nseg == 0:
            # A zero-segment page completes nothing.  With no open packet, a
            # continued flag has nothing to continue; with an open packet a
            # plain page breaks the continuation and orphans it.
            if page["continued"]:
                if partial is None:
                    empty_cur = {
                        "kind": "orphan",
                        "orphan_reason": "unexpected_continuation",
                        "data": bytearray(),
                        "start_page_index": page_index,
                        "start_page_offset": offset,
                        "start_sequence": sequence,
                        "start_segment_index": None,
                        "end_page_index": page_index,
                        "end_sequence": sequence,
                        "end_segment_index": None,
                    }
                    entry = finalize_orphan(st, empty_cur)
                    emit_unexpected_continuation(serial, entry)
                # else: page continues an open packet without adding bytes.
            else:
                if partial is not None:
                    st["partial"] = None
                    handle_missing_continuation(st, partial, page, serial)
        else:
            payload = data[offset + page["header_len"]:offset + page["total_len"]]

            cur: dict[str, Any] | None
            if page["continued"]:
                if partial is not None:
                    cur = partial
                    st["partial"] = None
                else:
                    cur = {
                        "kind": "orphan",
                        "orphan_reason": "unexpected_continuation",
                        "data": bytearray(),
                        "start_page_index": page_index,
                        "start_page_offset": offset,
                        "start_sequence": sequence,
                        "start_segment_index": 0,
                    }
            else:
                cur = None
                if partial is not None:
                    st["partial"] = None
                    handle_missing_continuation(st, partial, page, serial)

            slot = 0
            cursor = 0
            seg_i = 0
            while seg_i < nseg:
                value = segs[seg_i]
                if cur is None:
                    cur = {
                        "kind": "valid",
                        "data": bytearray(),
                        "start_page_index": page_index,
                        "start_page_offset": offset,
                        "start_sequence": sequence,
                        "start_segment_index": seg_i,
                    }
                cur["data"].extend(payload[cursor:cursor + value])
                cursor += value
                cur["end_page_index"] = page_index
                cur["end_sequence"] = sequence
                cur["end_segment_index"] = seg_i

                if value < 255:
                    # A packet (or an orphan fragment) ends at this segment.
                    if cur["kind"] == "valid":
                        raw = bytes(cur["data"])
                        first_in_page = slot == 0
                        last_in_page = seg_i == nseg - 1
                        packet: dict[str, Any] = {
                            "index": len(st["packets"]),
                            "length": len(raw),
                            "sha256": sha256_hex(raw),
                            "granule": page["granule"],
                            "start_page_index": cur["start_page_index"],
                            "start_page_offset": cur["start_page_offset"],
                            "start_sequence": cur["start_sequence"],
                            "start_segment_index": cur["start_segment_index"],
                            "end_page_index": page_index,
                            "end_page_offset": offset,
                            "end_sequence": sequence,
                            "end_segment_index": seg_i,
                            "first_in_page": first_in_page,
                            "last_in_page": last_in_page,
                            "first_in_stream": bool(page["bos"]) and first_in_page,
                            "last_in_stream": bool(page["eos"]) and last_in_page,
                            "spans_pages": cur["start_page_index"] != page_index,
                            "continued_from_previous_page": bool(page["continued"]) and first_in_page,
                        }
                        if len(raw) <= 64:
                            packet["data_hex"] = raw.hex()
                        st["packets"].append(packet)
                    else:
                        entry = finalize_orphan(st, cur)
                        if entry["reason"] == "unexpected_continuation":
                            emit_unexpected_continuation(serial, entry)
                    slot += 1
                    cur = None
                seg_i += 1

            # Open iff the final segment had lacing value 255.
            st["partial"] = cur

        st["prev_sequence"] = sequence
        if not page["bos"]:
            seen_data_page = True

    # --- end of physical bitstream: stream-level completeness checks ---------
    streams: list[dict[str, Any]] = []
    for serial in order:
        st = states[serial]
        last = pages[st["page_indices"][-1]]
        at_eos_last = bool(last["eos"])

        if not st["has_eos"]:
            add(
                "error",
                "missing_eos",
                "logical stream %s ends at EOF without a page carrying the EOS flag (last page index %d, seq %d)"
                % (hex32(serial), last["index"], last["sequence"]),
                serial,
                offset=len(data),
                last_page_index=last["index"],
                last_page_offset=last["offset"],
                last_sequence=last["sequence"],
            )

        partial = st["partial"]
        st["partial"] = None
        if partial is not None:
            if partial["kind"] == "orphan":
                entry = finalize_orphan(st, partial)
                emit_unexpected_continuation(serial, entry)
            else:
                entry = finalize_orphan(st, partial, reason="incomplete_at_eos" if at_eos_last else "incomplete_at_eof")
                add(
                    "error",
                    "incomplete_packet",
                    "stream %s ends with an unfinished packet: %d byte(s) started on page %d never reach a lacing value < 255"
                    % (hex32(serial), entry["length"], entry["start_page_index"]),
                    serial,
                    offset=last["offset"] if at_eos_last else len(data),
                    page_index=last["index"] if at_eos_last else None,
                    sequence=last["sequence"] if at_eos_last else None,
                    at_eos=at_eos_last,
                    start_page_index=entry["start_page_index"],
                    start_page_offset=entry["start_page_offset"],
                    start_sequence=entry["start_sequence"],
                    start_segment_index=entry["start_segment_index"],
                    length=entry["length"],
                    sha256=entry["sha256"],
                )

        packets = st["packets"]
        error_codes = list(st["error_codes"])
        stream = {
            "serial": serial,
            "serial_hex": hex32(serial),
            "pages": list(st["page_indices"]),
            "page_offsets": list(st["page_offsets"]),
            "page_sequences": list(st["page_sequences"]),
            "page_count": len(st["page_indices"]),
            "first_page_index": st["page_indices"][0],
            "last_page_index": st["page_indices"][-1],
            "bos_page_index": st["bos_page_index"],
            "eos_page_index": st["eos_page_index"],
            "has_bos": st["has_bos"],
            "has_eos": st["has_eos"],
            "first_sequence": st["page_sequences"][0],
            "last_sequence": st["page_sequences"][-1],
            "sequence_contiguous": not any(c in ("sequence_gap", "sequence_out_of_order") for c in error_codes),
            "complete": st["has_bos"] and st["has_eos"] and len(error_codes) == 0,
            "packet_count": len(packets),
            "bytes_total": sum(p["length"] for p in packets),
            "first_packet_sha256": packets[0]["sha256"] if packets else None,
            "last_packet_sha256": packets[-1]["sha256"] if packets else None,
            "packets": packets,
            "orphaned_partials": st["orphaned"],
            "error_codes": error_codes,
            "warning_codes": list(st["warning_codes"]),
        }
        streams.append(stream)

    return streams


def _finding(severity: str, code: str, message: str, **fields: Any) -> dict[str, Any]:
    finding: dict[str, Any] = {"severity": severity, "code": code, "message": message}
    finding.update(fields)
    return finding


# ---------------------------------------------------------------------------
# 5. Top-level analysis, JSON document, text rendering
# ---------------------------------------------------------------------------

def analyze(data: bytes | bytearray | memoryview, name: str = "<memory>") -> dict[str, Any]:
    """Analyse a complete Ogg physical bitstream held in memory.

    Returns the JSON-serializable oracle report documented in README.md.
    This function never raises on malformed input; every anomaly becomes a
    finding and the file's ``valid`` flag is ``error_count == 0``.
    """
    data = bytes(data)
    findings: list[dict[str, Any]] = []
    pages = _scan_pages(data, findings)
    streams = _assemble(data, pages, findings)

    error_count = sum(1 for f in findings if f["severity"] == "error")
    warning_count = sum(1 for f in findings if f["severity"] == "warning")
    valid = error_count == 0
    status = "invalid" if not valid else ("ok_with_warnings" if warning_count else "ok")
    junk_bytes = sum(
        f["length"] for f in findings if f["code"] in ("leading_junk", "skipped_junk", "trailing_junk")
    )
    return {
        "oracle": ORACLE_NAME,
        "oracle_version": ORACLE_VERSION,
        "spec": SPEC_NAME,
        "file": {"name": name, "size": len(data), "sha256": sha256_hex(data)},
        "valid": valid,
        "status": status,
        "error_count": error_count,
        "warning_count": warning_count,
        "error_codes": _unique_codes(findings, "error"),
        "warning_codes": _unique_codes(findings, "warning"),
        "pages_total": len(pages),
        "pages_admissible": sum(1 for p in pages if p["admissible"]),
        "streams_total": len(streams),
        "streams_complete": sum(1 for s in streams if s["complete"]),
        "packets_total": sum(s["packet_count"] for s in streams),
        "total_packet_bytes": sum(s["bytes_total"] for s in streams),
        "orphaned_partials_total": sum(len(s["orphaned_partials"]) for s in streams),
        "junk_bytes_total": junk_bytes,
        "pages": pages,
        "streams": streams,
        "findings": findings,
    }


def analyze_file(path: str | Path) -> dict[str, Any]:
    """Read ``path`` and return ``analyze`` of its raw bytes."""
    p = Path(path)
    return analyze(p.read_bytes(), p.name)


def dumps_report(report: dict[str, Any]) -> str:
    """Canonical JSON serialization used for ``--json`` and expected/*.json."""
    return json.dumps(report, ensure_ascii=False, indent=2) + "\n"


def check_ok(report: dict[str, Any], strict: bool = False) -> bool:
    """True if ``--check`` should succeed: no errors, and with strict no warnings."""
    if report["error_count"] > 0:
        return False
    if strict and report["warning_count"] > 0:
        return False
    return True


def check_line(report: dict[str, Any], strict: bool = False) -> str:
    """One-line human-readable verdict for ``--check``."""
    name = report["file"]["name"]
    base = "pages=%d streams=%d packets=%d errors=%d warnings=%d" % (
        report["pages_total"], report["streams_total"], report["packets_total"],
        report["error_count"], report["warning_count"],
    )
    if check_ok(report, strict=strict):
        return "OK   %s  status=%s  %s" % (name, report["status"], base)
    if report["error_count"] > 0:
        reason = "error_codes=" + ",".join(report["error_codes"])
    else:
        reason = "warning_codes=" + ",".join(report["warning_codes"]) + " (--strict)"
    return "FAIL %s  status=%s  %s  %s" % (name, report["status"], reason, base)


def _flags_text(flags: int) -> str:
    parts: list[str] = []
    if flags & FLAG_CONTINUED:
        parts.append("continued")
    if flags & FLAG_BOS:
        parts.append("bos")
    if flags & FLAG_EOS:
        parts.append("eos")
    if flags & FLAG_RESERVED_MASK:
        parts.append("reserved=0x%02x" % (flags & FLAG_RESERVED_MASK))
    return "|".join(parts) if parts else "-"


def format_page_line(p: dict[str, Any]) -> str:
    line = (
        "[%d] @%d len=%d hdr=%d ver=%d flags=%s(%s) granule=%d serial=%s seq=%d crc=%s segs=%d payload=%d pkts=%d cont_end=%s adm=%s"
        % (
            p["index"], p["offset"], p["total_len"], p["header_len"], p["version"],
            p["flags_hex"], _flags_text(p["flags"]), p["granule"], p["serial_hex"],
            p["sequence"], "ok" if p["checksum_ok"] else "BAD(calc=%s)" % p["checksum_calc_hex"],
            p["segment_count"], p["payload_len"], p["packet_count"],
            _yn(p["ends_with_continued"]), _yn(p["admissible"]),
        )
    )
    if p["error_codes"]:
        line += " err=" + ",".join(p["error_codes"])
    if p["segment_count"] <= 16:
        line += " lacing=%s" % (p["segments"],)
    return line


def format_packet_line(q: dict[str, Any]) -> str:
    line = (
        "[%d] len=%d granule=%d sha256=%s pg=[%d..%d] seq=[%d..%d] first_pg=%s last_pg=%s first_stream=%s last_stream=%s spans=%s cont_prev=%s"
        % (
            q["index"], q["length"], q["granule"], q["sha256"],
            q["start_page_index"], q["end_page_index"],
            q["start_sequence"], q["end_sequence"],
            _yn(q["first_in_page"]), _yn(q["last_in_page"]),
            _yn(q["first_in_stream"]), _yn(q["last_in_stream"]),
            _yn(q["spans_pages"]), _yn(q["continued_from_previous_page"]),
        )
    )
    if "data_hex" in q:
        line += " data=%s" % q["data_hex"]
    return line


def format_orphan_line(o: dict[str, Any]) -> str:
    return (
        "reason=%s has_start=%s len=%d sha256=%s start_pg=%s start_seq=%s start_seg=%s end_pg=%s end_seq=%s end_seg=%s"
        % (
            o["reason"], _yn(o["has_start"]), o["length"], o["sha256"],
            o["start_page_index"], o["start_sequence"], o["start_segment_index"],
            o["end_page_index"], o["end_sequence"], o["end_segment_index"],
        )
    )


def format_text(report: dict[str, Any], dump_pages_only: bool = False) -> str:
    """Human-readable report (JSON is the authoritative format)."""
    lines: list[str] = []
    f = report["file"]
    lines.append("file: %s (%d bytes, sha256 %s)" % (f["name"], f["size"], f["sha256"]))
    if not dump_pages_only:
        lines.append("status: %s (valid=%s, errors=%d, warnings=%d)" % (
            report["status"], str(report["valid"]).lower(), report["error_count"], report["warning_count"]))
        lines.append("error_codes: %s" % (", ".join(report["error_codes"]) or "(none)"))
        lines.append("warning_codes: %s" % (", ".join(report["warning_codes"]) or "(none)"))
    lines.append(
        "pages: %d (admissible %d)  streams: %d (complete %d)  packets: %d  packet_bytes: %d  orphaned_partials: %d  junk_bytes: %d"
        % (
            report["pages_total"], report["pages_admissible"], report["streams_total"],
            report["streams_complete"], report["packets_total"], report["total_packet_bytes"],
            report["orphaned_partials_total"], report["junk_bytes_total"],
        )
    )

    lines.append("")
    lines.append("pages (%d):" % report["pages_total"])
    if not report["pages"]:
        lines.append("  (none)")
    for p in report["pages"]:
        lines.append("  " + format_page_line(p))

    if not dump_pages_only:
        lines.append("")
        lines.append("streams (%d):" % report["streams_total"])
        if not report["streams"]:
            lines.append("  (none)")
        for s in report["streams"]:
            lines.append(
                "  stream serial=%s pages=%d packets=%d bytes=%d complete=%s has_bos=%s has_eos=%s contiguous=%s error_codes=[%s] warning_codes=[%s]"
                % (
                    s["serial_hex"], s["page_count"], s["packet_count"], s["bytes_total"],
                    _yn(s["complete"]), _yn(s["has_bos"]), _yn(s["has_eos"]),
                    _yn(s["sequence_contiguous"]), ",".join(s["error_codes"]), ",".join(s["warning_codes"]),
                )
            )
            lines.append("    page_indices=%s" % (s["pages"],))
            lines.append("    page_sequences=%s" % (s["page_sequences"],))
            lines.append("    page_offsets=%s" % (s["page_offsets"],))
            if not s["packets"]:
                lines.append("    packets: (none)")
            else:
                lines.append("    packets (%d):" % s["packet_count"])
                for q in s["packets"]:
                    lines.append("      " + format_packet_line(q))
            if s["orphaned_partials"]:
                lines.append("    orphaned_partials (%d):" % len(s["orphaned_partials"]))
                for o in s["orphaned_partials"]:
                    lines.append("      " + format_orphan_line(o))

        lines.append("")
        lines.append("findings (%d):" % len(report["findings"]))
        if not report["findings"]:
            lines.append("  (none)")
        for x in report["findings"]:
            lines.append("  [%s] %s: %s" % (x["severity"], x["code"], x["message"]))
    return "\n".join(lines) + "\n"


# ---------------------------------------------------------------------------
# 6. --crc helper, self-test, CLI
# ---------------------------------------------------------------------------

def decode_hex(text: str) -> bytes:
    """Parse hex bytes for ``--crc``: ignore spaces, ':', '_' and '-'; allow 0x."""
    cleaned = "".join(ch for ch in text if not ch.isspace() and ch not in ":_-")
    if cleaned[:2].lower() == "0x":
        cleaned = cleaned[2:]
    if len(cleaned) % 2 != 0:
        raise ValueError("odd number of hex digits (%d)" % len(cleaned))
    try:
        return bytes.fromhex(cleaned)
    except ValueError as exc:
        raise ValueError("invalid hex digits: %s" % exc) from None


def _eq(got: Any, want: Any, what: str = "value") -> None:
    if got != want:
        raise AssertionError("%s: got %r, want %r" % (what, got, want))


def run_selftest() -> list[dict[str, Any]]:
    """Run built-in self-tests; returns [{"name", "ok", "detail"}, ...].

    The cases are self-contained (no files needed): upstream CRC vectors,
    bitwise-vs-table CRC cross-checks, writer lacing/round-trips, max-size
    pages, cross-page packets, interleaved/chained streams, and every error /
    warning class used by the fixtures.
    """
    results: list[dict[str, Any]] = []

    def case(name: str):
        def decorator(fn):
            try:
                detail = fn()
                results.append({"name": name, "ok": True, "detail": "" if detail is None else str(detail)})
            except Exception as exc:  # noqa: BLE001 - report every failure as a test result
                results.append({"name": name, "ok": False, "detail": "%s: %s" % (type(exc).__name__, exc)})
            return fn
        return decorator

    # -- CRC -----------------------------------------------------------------
    @case("crc_upstream_vectors")
    def _crc_vectors():
        _eq(len(_UPSTREAM_PAGE), 58, "upstream page vector length")
        _eq(_UPSTREAM_PAGE[26], 1, "upstream page_segments")
        _eq(_UPSTREAM_PAGE[27], 0x1E, "upstream lacing value")
        _eq(crc32(b"==!"), _UPSTREAM_BANG_CRC, "CRC(b'==!')")
        _eq(crc32(_UPSTREAM_PAGE), _UPSTREAM_PAGE_CRC, "CRC(upstream 58-byte page)")
        _eq(crc32(_UPSTREAM_PAGE[:27]), _UPSTREAM_PAGE_HEADER27_CRC, "CRC(first 27 header bytes)")
        return "b'==!' -> 0x9f858776; 58-byte page -> 0x3d4e946d; first 27 bytes -> 0x7b374db8"

    @case("crc_bitwise_vs_table_and_incremental")
    def _crc_cross():
        samples = [
            b"", b"\x00", b"\xff", b"\x80", b"OggS", bytes(range(256)),
            bytes(((i * 73 + 19) & 0xFF) for i in range(1000)),
            b"OggS" * 200,
        ]
        x = 0x12345678
        for _i in range(32):
            x = (x * 1103515245 + 12345) & 0x7FFFFFFF
            n = x % 97
            samples.append(bytes((((x >> 3) + j * 37) & 0xFF) for j in range(n)))
            x = (x * 1103515245 + 12345) & 0x7FFFFFFF
        for s in samples:
            _eq(crc32_table(s), crc32_bitwise(s), "table vs bitwise for len=%d" % len(s))
        for s in samples[:24]:
            cut = len(s) // 3
            _eq(crc32(s), crc32_table(s[cut:], crc32_table(s[:cut])), "incremental vs one-shot len=%d" % len(s))
            _eq(crc32(s), crc32_bitwise(s[cut:], crc32_bitwise(s[:cut])), "incremental bitwise len=%d" % len(s))
        _eq(crc32(b""), 0, "CRC of empty input")
        return "%d deterministic inputs: bitwise == table; incremental == one-shot" % len(samples)

    # -- writer --------------------------------------------------------------
    @case("writer_lacing")
    def _lacing():
        for n in (0, 1, 2, 254, 255, 256, 509, 510, 511, 765, 65024, 65025, 65030):
            lacing = lace_packet(b"\xa5" * n)
            _eq(lacing, [255] * (n // 255) + [n % 255], "lace_packet(%d)" % n)
            _eq(sum(lacing), n, "sum of lacing values for %d" % n)
            _eq(all(v == 255 for v in lacing[:-1]) and lacing[-1] < 255, True, "lacing shape for %d" % n)
        _eq(lace_packet(b""), [0], "zero-length packet lacing")
        _eq(lace_packet(b"x" * 255), [255, 0], "255-byte packet needs a terminating 0")
        segs, payload = lace_packets([b"", b"ab", b"\xff" * 255, b""])
        _eq(segs, [0, 2, 255, 0, 0], "lace_packets segments")
        _eq(payload, b"ab" + b"\xff" * 255, "lace_packets payload")
        return "lacing for lengths 0..65030; 0-byte -> [0]; multiples of 255 end with 0; packets concatenate"

    @case("writer_page_layout_crc_and_roundtrip")
    def _page_layout():
        gran = 0x0102030405060708
        page = encode_page(serial=0x01020304, sequence=5, granule=gran, segments=[1], payload=b"A", flags=FLAG_BOS | FLAG_EOS)
        _eq(page[:4], b"OggS", "capture pattern")
        _eq(page[4], 0, "version")
        _eq(page[5], 0x06, "flags")
        _eq(list(page[6:14]), [0x08, 0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01], "granule little-endian bytes")
        _eq(list(page[14:18]), [0x04, 0x03, 0x02, 0x01], "serial little-endian bytes")
        _eq(list(page[18:22]), [5, 0, 0, 0], "sequence little-endian bytes")
        _eq(page[26], 1, "page_segments")
        _eq(page[27], 1, "lacing value")
        _eq(page[28:], b"A", "payload")
        _eq(len(page), 29, "page length")
        stored = int.from_bytes(page[22:26], "little")
        _eq(stored, crc32(page[:22] + b"\x00\x00\x00\x00" + page[26:]), "stored CRC == CRC over zeroed CRC field")
        _eq(calc_page_crc(page), stored, "calc_page_crc")
        minus_one = encode_page(serial=1, sequence=0, granule=-1, segments=[0], payload=b"")
        _eq(list(minus_one[6:14]), [0xFF] * 8, "granule -1 encodes as 8 x 0xff")
        rep = analyze(page, "roundtrip.ogg")
        _eq((rep["valid"], rep["error_codes"], rep["warning_codes"]), (True, [], []), "roundtrip validity")
        _eq((rep["pages_total"], rep["packets_total"], rep["streams_total"]), (1, 1, 1), "roundtrip counts")
        p = rep["pages"][0]
        _eq((p["checksum_ok"], p["granule"], p["total_len"], p["header_len"], p["serial"], p["sequence"]), (True, gran, 29, 28, 0x01020304, 5), "roundtrip page fields")
        pkt = rep["streams"][0]["packets"][0]
        _eq(pkt["sha256"], sha256_hex(b"A"), "packet sha256")
        _eq(pkt["granule"], gran, "packet granule")
        _eq((pkt["first_in_page"], pkt["last_in_page"], pkt["first_in_stream"], pkt["last_in_stream"]), (True, True, True, True), "packet boundary flags")
        _eq(pkt["data_hex"], "41", "data_hex for small packet")
        return "29-byte BOS|EOS page; header fields at RFC offsets; stored CRC; granule -1; parser round-trip"

    # -- valid structural fixtures ------------------------------------------
    @case("zero_length_and_255_multiple_packets")
    def _zero_len():
        packets = [b"", b"A" * 255, b"B" * 510, b"", b"C", b""]
        page = encode_packets_page(serial=0x00000007, sequence=0, packets=packets, granule=42, flags=FLAG_BOS | FLAG_EOS)
        rep = analyze(page, "zero_len_packet.ogg")
        _eq((rep["valid"], rep["error_codes"], rep["warning_codes"]), (True, [], []), "validity")
        p = rep["pages"][0]
        _eq((p["segment_count"], p["segments"], p["payload_len"], p["packet_count"], p["total_len"]),
            (9, [0, 255, 0, 255, 255, 0, 0, 1, 0], 766, 6, 27 + 9 + 766), "page lacing/counts")
        s = rep["streams"][0]
        _eq([q["length"] for q in s["packets"]], [0, 255, 510, 0, 1, 0], "packet lengths")
        _eq([q["sha256"] for q in s["packets"]], [sha256_hex(x) for x in packets], "packet sha256 values")
        _eq([q["index"] for q in s["packets"]], list(range(6)), "packet indices")
        _eq([(q["first_in_page"], q["last_in_page"]) for q in s["packets"]],
            [(True, False), (False, False), (False, False), (False, False), (False, False), (False, True)], "first/last in page")
        _eq([(q["first_in_stream"], q["last_in_stream"]) for q in s["packets"]],
            [(True, False), (False, False), (False, False), (False, False), (False, False), (False, True)],
            "first/last in stream: first_in_stream mirrors BOS page + first_in_page")
        _eq([q["granule"] for q in s["packets"]], [42] * 6, "packet granules")
        _eq("data_hex" in s["packets"][2], False, "no data_hex for a 510-byte packet")
        return "lacing [0,255,0,255,255,0,0,1,0]; 0, 255, 510, 0, 1, 0-byte packets; 9 segments; 766 payload bytes"

    @case("cross_page_packet_granule_and_flags")
    def _cross_page():
        blob = bytes(((i * 7 + 3) & 0xFF) for i in range(775))
        p0 = encode_page(0x0000EEEE, 0, 1, [4, 255], b"head" + blob[:255], flags=FLAG_BOS)
        p1 = encode_page(0x0000EEEE, 1, -1, [255], blob[255:510], flags=FLAG_CONTINUED)
        p2 = encode_page(0x0000EEEE, 2, 42, [255, 10, 2], blob[510:775] + b"ok", flags=FLAG_CONTINUED | FLAG_EOS)
        rep = analyze(p0 + p1 + p2, "cross_page_packet.ogg")
        _eq((rep["valid"], rep["error_codes"], rep["warning_codes"]), (True, [], []), "validity")
        _eq([p["granule"] for p in rep["pages"]], [1, -1, 42], "page granules")
        _eq([p["packet_count"] for p in rep["pages"]], [1, 0, 2], "packets ended per page")
        _eq([p["ends_with_continued"] for p in rep["pages"]], [True, True, False], "ends_with_continued per page")
        s = rep["streams"][0]
        _eq([q["length"] for q in s["packets"]], [4, 775, 2], "packet lengths")
        _eq([q["sha256"] for q in s["packets"]], [sha256_hex(b"head"), sha256_hex(blob), sha256_hex(b"ok")], "packet sha256 values")
        _eq([q["granule"] for q in s["packets"]], [1, 42, 42], "packet granule = ending page's granule")
        a, b, c = s["packets"]
        _eq((a["spans_pages"], a["start_page_index"], a["end_page_index"]), (False, 0, 0), "A location")
        _eq((a["first_in_page"], a["last_in_page"], a["first_in_stream"], a["last_in_stream"]), (True, False, True, False), "A flags")
        _eq((b["spans_pages"], b["start_page_index"], b["end_page_index"]), (True, 0, 2), "B spans pages 0..2")
        _eq((b["first_in_page"], b["last_in_page"], b["first_in_stream"], b["last_in_stream"], b["continued_from_previous_page"]), (True, False, False, False, True), "B flags")
        _eq((c["first_in_page"], c["last_in_page"], c["first_in_stream"], c["last_in_stream"], c["spans_pages"]), (False, True, False, True, False), "C flags")
        return "775-byte packet spans pages 0..2; page granules [1,-1,42]; B and C end on page 2 and both report granule 42"

    @case("max_page_255_segments_and_max_payload")
    def _max():
        packets = [bytes([i]) for i in range(255)]
        page = encode_packets_page(0x0000CCCC, 0, packets, 255, flags=FLAG_BOS | FLAG_EOS)
        _eq(len(page), 27 + 255 + 255, "255-segment page size")
        rep = analyze(page, "max_page.ogg")
        _eq((rep["valid"], rep["error_codes"], rep["warning_codes"]), (True, [], []), "validity")
        p = rep["pages"][0]
        _eq((p["segment_count"], p["payload_len"], p["packet_count"], p["total_len"], p["segments"]), (255, 255, 255, 537, [1] * 255), "page fields")
        s = rep["streams"][0]
        _eq(s["packet_count"], 255, "packet_count")
        _eq([q["length"] for q in s["packets"]], [1] * 255, "packet lengths")
        _eq([q["sha256"] for q in s["packets"]], [sha256_hex(bytes([i])) for i in range(255)], "packet sha256 values")
        _eq([q["index"] for q in s["packets"] if q["first_in_page"]], [0], "only packet 0 is first_in_page")
        _eq([q["index"] for q in s["packets"] if q["last_in_page"]], [254], "only packet 254 is last_in_page")
        _eq((s["packets"][0]["first_in_stream"], s["packets"][254]["last_in_stream"]), (True, True), "stream boundary flags")

        blob = bytes(((i * 31 + 7) & 0xFF) for i in range(65025))
        tail = bytes(((i * 31 + 7) & 0xFF) for i in range(65025, 65030))
        p0 = encode_page(0x0000DDDD, 0, -1, [255] * 255, blob, flags=FLAG_BOS)
        p1 = encode_page(0x0000DDDD, 1, 77, [5], tail, flags=FLAG_CONTINUED | FLAG_EOS)
        _eq((len(p0), len(p1)), (65307, 33), "max page size / continuation page size")
        rep2 = analyze(p0 + p1, "max_payload_page.ogg")
        _eq((rep2["valid"], rep2["error_codes"], rep2["warning_codes"]), (True, [], []), "validity (max payload)")
        q0, q1 = rep2["pages"]
        _eq((q0["payload_len"], q0["packet_count"], q0["ends_with_continued"], q0["granule"], q0["total_len"]), (65025, 0, True, -1, 65307), "max payload page fields")
        _eq((q1["payload_len"], q1["packet_count"], q1["granule"], q1["total_len"]), (65025 + 5 - 65025, 1, 77, 33), "continuation page fields")
        s2 = rep2["streams"][0]
        _eq(s2["packet_count"], 1, "one packet")
        pkt = s2["packets"][0]
        _eq((pkt["length"], pkt["sha256"]), (65030, sha256_hex(blob + tail)), "65030-byte packet")
        _eq((pkt["spans_pages"], pkt["start_page_index"], pkt["end_page_index"], pkt["granule"]), (True, 0, 1, 77), "packet spans/location")
        _eq((pkt["first_in_page"], pkt["last_in_page"], pkt["last_in_stream"]), (True, True, True), "packet flags")
        _eq("data_hex" in pkt, False, "no data_hex for a 65030-byte packet")
        return "255 one-byte packets on one page (537 bytes); 65025-byte payload page (65307 = RFC max) + 65030-byte continuation packet ending with granule 77"

    @case("interleaved_and_chained_streams")
    def _grouped():
        A, B = 0x11111111, 0x22222222
        pages = [
            encode_packets_page(A, 0, [b"alpha-0", b"alpha-1"], 0, flags=FLAG_BOS),
            encode_packets_page(B, 0, [b"beta-0"], 10, flags=FLAG_BOS),
            encode_packets_page(A, 1, [b"alpha-2"], 20),
            encode_packets_page(B, 1, [b"beta-1", b"beta-2"], 30, flags=FLAG_EOS),
            encode_packets_page(A, 2, [b"alpha-3"], 40, flags=FLAG_EOS),
        ]
        rep = analyze(b"".join(pages), "multi_stream.ogg")
        _eq((rep["valid"], rep["error_codes"]), (True, []), "grouped validity")
        _eq([s["serial"] for s in rep["streams"]], [A, B], "stream order")
        sa, sb = rep["streams"]
        _eq((sa["pages"], sb["pages"]), ([0, 2, 4], [1, 3]), "page ownership")
        _eq((sa["page_sequences"], sb["page_sequences"]), ([0, 1, 2], [0, 1]), "per-stream sequences")
        _eq([q["data_hex"] for q in sa["packets"]], [b"alpha-0".hex(), b"alpha-1".hex(), b"alpha-2".hex(), b"alpha-3".hex()], "A packets")
        _eq([q["data_hex"] for q in sb["packets"]], [b"beta-0".hex(), b"beta-1".hex(), b"beta-2".hex()], "B packets")
        _eq([q["granule"] for q in sa["packets"]], [0, 0, 20, 40], "A granules")
        _eq([q["granule"] for q in sb["packets"]], [10, 30, 30], "B granules")
        _eq((sa["packets"][1]["first_in_page"], sa["packets"][1]["last_in_page"]), (False, True), "alpha-1 flags")
        _eq((sb["packets"][0]["first_in_stream"], sb["packets"][1]["first_in_page"], sb["packets"][2]["last_in_stream"]), (True, True, True), "B boundary flags")
        _eq((sa["complete"], sb["complete"], rep["packets_total"], rep["streams_complete"], rep["streams_total"]), (True, True, 7, 2, 2), "summary")

        c1 = encode_packets_page(0xAAAA, 0, [b"c1-a", b"c1-b"], 1, flags=FLAG_BOS) + encode_packets_page(0xAAAA, 1, [b"c1-c"], 2, flags=FLAG_EOS)
        c2 = encode_packets_page(0xBBBB, 0, [b"c2-a"], 1, flags=FLAG_BOS) + encode_packets_page(0xBBBB, 1, [b"c2-b"], 2, flags=FLAG_EOS)
        rep2 = analyze(c1 + c2, "chained.ogg")
        _eq((rep2["valid"], rep2["error_codes"]), (True, []), "chained validity")
        _eq([s["serial"] for s in rep2["streams"]], [0xAAAA, 0xBBBB], "chained stream order")
        _eq([s["pages"] for s in rep2["streams"]], [[0, 1], [2, 3]], "chained page ownership")
        _eq([s["packet_count"] for s in rep2["streams"]], [3, 2], "chained packet counts")
        return "grouped: 5 interleaved pages -> 2 streams / 7 packets; chained: 2+2 pages -> 2 sequential streams / 5 packets"

    @case("late_bos_after_data_page_in_grouped_streams")
    def _late_bos():
        A, B = 0x000A0A0A, 0x000B0B0B
        # A starts, data pages follow, then B's BOS appears while A is open.
        late = b"".join([
            encode_packets_page(A, 0, [b"a0"], 1, flags=FLAG_BOS),
            encode_packets_page(A, 1, [b"a1"], 2),
            encode_packets_page(B, 0, [b"b0"], 3, flags=FLAG_BOS),
            encode_packets_page(B, 1, [b"b1"], 4, flags=FLAG_EOS),
            encode_packets_page(A, 2, [b"a2"], 5, flags=FLAG_EOS),
        ])
        rep = analyze(late, "late_bos.ogg")
        _eq((rep["valid"], rep["error_codes"]), (False, ["late_bos"]), "late BOS report")
        hits = [f for f in rep["findings"] if f["code"] == "late_bos"]
        _eq(len(hits), 1, "one late_bos finding")
        f = hits[0]
        _eq((f["severity"], f["serial"], f["page_index"], f["offset"], f["sequence"]),
            ("error", B, 2, len(encode_packets_page(A, 0, [b"a0"], 1, flags=FLAG_BOS))
             + len(encode_packets_page(A, 1, [b"a1"], 2)), 0),
            "late_bos fields")
        _eq(f["open_streams"], [hex32(A)], "open earlier streams")
        _eq((rep["packets_total"], rep["streams_total"]), (5, 2), "packets still assembled")
        # The late_bos finding is attributed to the new stream B whose BOS page
        # violates the physical order; A's own pages remain contiguous and
        # complete, while B is marked incomplete.
        _eq([s["complete"] for s in rep["streams"]], [True, False], "late BOS marks the new stream B incomplete; A stays complete")
        # All BOS pages first (valid grouped) and chained (BOS after EOS) must
        # keep passing: covered by the previous case, re-asserted here compactly.
        grouped_ok = b"".join([
            encode_packets_page(A, 0, [b"a0"], 1, flags=FLAG_BOS),
            encode_packets_page(B, 0, [b"b0"], 1, flags=FLAG_BOS),
            encode_packets_page(A, 1, [b"a1"], 2, flags=FLAG_EOS),
            encode_packets_page(B, 1, [b"b1"], 2, flags=FLAG_EOS),
        ])
        _eq((analyze(grouped_ok, "grouped_ok.ogg")["valid"],
             analyze(grouped_ok, "grouped_ok.ogg")["error_codes"]), (True, []), "grouped all-BOS-first valid")
        chained_ok = b"".join([
            encode_packets_page(A, 0, [b"a0"], 1, flags=FLAG_BOS),
            encode_packets_page(A, 1, [b"a1"], 2, flags=FLAG_EOS),
            encode_packets_page(B, 0, [b"b0"], 1, flags=FLAG_BOS),
            encode_packets_page(B, 1, [b"b1"], 2, flags=FLAG_EOS),
        ])
        _eq((analyze(chained_ok, "chained_ok.ogg")["valid"],
             analyze(chained_ok, "chained_ok.ogg")["error_codes"]), (True, []), "chained BOS-after-EOS valid")
        return "late BOS for a new stream after a data page while an earlier stream is open -> error late_bos; all-BOS-first grouped and chained stay valid"

    @case("empty_page_and_empty_stream_pages")
    def _empty_pages():
        e0 = encode_packets_page(0x0000E0E0, 0, [b"one"], 5, flags=FLAG_BOS)
        e1 = encode_page(0x0000E0E0, 1, -1, [], b"")
        e2 = encode_packets_page(0x0000E0E0, 2, [b"two", b"end"], 9, flags=FLAG_EOS)
        rep = analyze(e0 + e1 + e2, "empty_page.ogg")
        _eq((rep["valid"], rep["error_codes"], rep["warning_codes"]), (True, [], []), "zero-segment page is valid")
        pe = rep["pages"][1]
        _eq((pe["segment_count"], pe["segments"], pe["payload_len"], pe["total_len"], pe["packet_count"], pe["granule"], pe["flags"]), (0, [], 0, 27, 0, -1, 0), "empty page fields")
        s = rep["streams"][0]
        _eq([q["data_hex"] for q in s["packets"]], [b"one".hex(), b"two".hex(), b"end".hex()], "packets around empty page")
        _eq((s["packet_count"], s["complete"], [q["granule"] for q in s["packets"]]), (3, True, [5, 9, 9]), "granules across empty page")
        # A single BOS|EOS zero-segment page is a complete (empty) logical stream.
        only = encode_page(0x0000E0E1, 0, -1, [], b"", flags=FLAG_BOS | FLAG_EOS)
        rep2 = analyze(only, "empty_stream.ogg")
        _eq((rep2["valid"], rep2["error_codes"], rep2["warning_codes"], rep2["packets_total"]), (True, [], [], 0), "empty stream page validity")
        s2 = rep2["streams"][0]
        _eq((s2["has_bos"], s2["has_eos"], s2["complete"], s2["packet_count"], s2["pages"]), (True, True, True, 0, [0]), "empty stream fields")
        return "zero-segment middle page with granule -1 is valid and completes no packet; BOS|EOS zero-segment page is a complete stream with 0 packets"

    # -- invalid / warning fixtures -----------------------------------------
    @case("bad_crc_and_bad_version_quarantine_pages")
    def _bad_pages():
        good = encode_packets_page(0xBAD0, 0, [b"hello world"], 0, flags=FLAG_BOS | FLAG_EOS)
        calc = int.from_bytes(good[22:26], "little")
        bad = encode_packets_page(0xBAD0, 0, [b"hello world"], 0, flags=FLAG_BOS | FLAG_EOS, checksum_override=calc ^ 0xFFFFFFFF)
        rep = analyze(bad, "bad_crc.ogg")
        _eq((rep["valid"], rep["status"], rep["error_codes"], rep["warning_codes"]), (False, "invalid", ["bad_crc"], []), "bad_crc report")
        _eq((rep["pages_total"], rep["pages_admissible"], rep["streams_total"], rep["packets_total"]), (1, 0, 0, 0), "bad_crc counts")
        p = rep["pages"][0]
        _eq((p["checksum_ok"], p["admissible"], p["error_codes"], p["checksum_calc"], p["checksum"]), (False, False, ["bad_crc"], calc, calc ^ 0xFFFFFFFF), "bad_crc page fields")
        f = rep["findings"][0]
        _eq((f["code"], f["severity"], f["offset"], f["page_index"], f["checksum"], f["checksum_calc"], f["serial"], f["sequence"]), ("bad_crc", "error", 0, 0, calc ^ 0xFFFFFFFF, calc, 0xBAD0, 0), "bad_crc finding fields")

        bad_ver = encode_packets_page(0xBAD1, 0, [b"version"], 0, flags=FLAG_BOS | FLAG_EOS, version=1)
        rep2 = analyze(bad_ver, "bad_version.ogg")
        _eq((rep2["valid"], rep2["status"], rep2["error_codes"]), (False, "invalid", ["invalid_version"]), "bad_version report")
        _eq((rep2["pages_total"], rep2["pages_admissible"], rep2["streams_total"], rep2["packets_total"]), (1, 0, 0, 0), "bad_version counts")
        p2 = rep2["pages"][0]
        _eq((p2["version"], p2["checksum_ok"], p2["admissible"], p2["error_codes"]), (1, True, False, ["invalid_version"]), "bad_version page fields")
        f2 = rep2["findings"][0]
        _eq((f2["code"], f2["offset"], f2["page_index"], f2["version"], f2["serial"], f2["sequence"]), ("invalid_version", 0, 0, 1, 0xBAD1, 0), "bad_version finding fields")
        return "bad CRC and version=1 pages are reported in pages[] with error codes but quarantined (admissible=false); no streams/packets"

    @case("truncated_page_keeps_earlier_pages")
    def _truncated():
        p0 = encode_packets_page(0x0000C0DE, 0, [b"abc", b"hello"], 1, flags=FLAG_BOS)
        p1 = encode_packets_page(0x0000C0DE, 1, [b"world!", b"tail"], 2, flags=FLAG_EOS)
        cut = 5
        data = (p0 + p1)[: len(p0) + len(p1) - cut]
        rep = analyze(data, "truncated.ogg")
        _eq((rep["valid"], rep["status"], rep["error_codes"]), (False, "invalid", ["truncated_payload", "missing_eos"]), "truncated report")
        _eq((rep["pages_total"], rep["streams_total"], rep["packets_total"]), (1, 1, 2), "truncated counts")
        f = rep["findings"][0]
        _eq((f["code"], f["offset"], f["needed"], f["available"], f["segment_count"], f["payload_expected"], f["payload_available"], f["segments"]), ("truncated_payload", len(p0), len(p1), len(p1) - cut, 2, 10, 5, [6, 4]), "truncated_payload fields")
        _eq((f["serial"], f["sequence"], f["flags"], f["granule"]), (0x0000C0DE, 1, FLAG_EOS, 2), "truncated_payload header fields")
        s = rep["streams"][0]
        _eq((s["has_bos"], s["has_eos"], s["complete"], s["page_offsets"]), (True, False, False, [0]), "truncated stream state")
        _eq([q["data_hex"] for q in s["packets"]], [b"abc".hex(), b"hello".hex()], "earlier packets kept")
        _eq(rep["findings"][1]["code"], "missing_eos", "missing_eos finding")
        _eq((rep["findings"][1]["offset"], rep["findings"][1]["last_page_index"]), (len(data), 0), "missing_eos fields")

        whole = p0 + p1
        rep2 = analyze(whole[:-1] , "truncated_one_byte.ogg")
        _eq(rep2["error_codes"], ["truncated_payload", "missing_eos"], "one byte short")
        f2 = rep2["findings"][0]
        _eq((f2["payload_expected"], f2["payload_available"], f2["available"], f2["needed"]), (10, 9, len(whole) - 1 - len(p0), len(p1)), "one-byte-short details")
        return "last page cut by 5 bytes: earlier page kept; errors=[truncated_payload, missing_eos]; finding carries expected/available counts"

    @case("truncated_header_and_segment_table")
    def _truncated_headers():
        rep = analyze(b"OggS\x00\x02\x00", "truncated_header.ogg")
        _eq((rep["valid"], rep["error_codes"], rep["pages_total"], rep["streams_total"]), (False, ["truncated_header"], 0, 0), "truncated header report")
        f = rep["findings"][0]
        _eq((f["code"], f["offset"], f["available"], f["needed"]), ("truncated_header", 0, 7, 27), "truncated_header fields")

        page = encode_page(0x12345678, 3, 11, [10, 10, 10, 10, 10], b"P" * 50, flags=FLAG_BOS | FLAG_EOS)
        rep2 = analyze(page[:29], "truncated_segment_table.ogg")
        _eq((rep2["valid"], rep2["error_codes"], rep2["pages_total"], rep2["streams_total"]), (False, ["truncated_segment_table"], 0, 0), "truncated segment table report")
        f2 = rep2["findings"][0]
        _eq((f2["code"], f2["offset"], f2["available"], f2["needed"], f2["segment_count"], f2["serial"], f2["sequence"], f2["granule"]), ("truncated_segment_table", 0, 29, 32, 5, 0x12345678, 3, 11), "truncated_segment_table fields")
        return "OggS candidate shorter than 27 bytes -> truncated_header; cut segment table -> truncated_segment_table; no page record either way"

    @case("junk_trailing_leading_between_and_non_ogg")
    def _junk():
        good = encode_packets_page(0x00000042, 0, [b"ok"], 1, flags=FLAG_BOS | FLAG_EOS)
        junk = b"\xde\xad\xbe\xef" * 3 + b"junk after eos" + b"\x00" * 5
        rep = analyze(good + junk, "trailing_junk.ogg")
        _eq((rep["valid"], rep["status"], rep["error_count"], rep["warning_count"]), (True, "ok_with_warnings", 0, 1), "trailing junk status")
        _eq((rep["error_codes"], rep["warning_codes"], rep["junk_bytes_total"]), ([], ["trailing_junk"], len(junk)), "trailing junk codes")
        _eq((rep["pages"][0]["offset"], rep["pages"][0]["total_len"], rep["packets_total"], rep["streams_complete"]), (0, len(good), 1, 1), "trailing junk leaves page/stream intact")
        f = rep["findings"][0]
        _eq((f["severity"], f["code"], f["offset"], f["length"], f["sha256"]), ("warning", "trailing_junk", len(good), len(junk), sha256_hex(junk)), "trailing_junk finding fields")
        _eq((check_ok(rep), check_ok(rep, strict=True)), (True, False), "--check accepts warnings, --strict does not")
        _eq(check_line(rep).split()[0], "OK", "check line OK")
        _eq(check_line(rep, strict=True).split()[0], "FAIL", "strict check line FAIL")

        lead = b"ID3-ish-prefix-bytes"
        rep2 = analyze(lead + good, "leading_junk.ogg")
        _eq((rep2["valid"], rep2["status"], rep2["error_codes"], rep2["warning_codes"], rep2["junk_bytes_total"]), (True, "ok_with_warnings", [], ["leading_junk"], len(lead)), "leading junk")
        _eq((rep2["pages"][0]["offset"], rep2["streams"][0]["packets"][0]["data_hex"]), (len(lead), b"ok".hex()), "leading junk offsets")
        f2 = rep2["findings"][0]
        _eq((f2["code"], f2["offset"], f2["length"], f2["sha256"]), ("leading_junk", 0, len(lead), sha256_hex(lead)), "leading_junk finding fields")

        mid = b"--resync-junk--"
        g0 = encode_packets_page(0x00000043, 0, [b"a"], 1, flags=FLAG_BOS)
        g1 = encode_packets_page(0x00000043, 1, [b"b"], 2, flags=FLAG_EOS)
        rep3 = analyze(g0 + mid + g1, "junk_between_pages.ogg")
        _eq((rep3["valid"], rep3["status"], rep3["error_codes"], rep3["warning_codes"], rep3["junk_bytes_total"]), (True, "ok_with_warnings", [], ["skipped_junk"], len(mid)), "skipped junk")
        _eq((rep3["pages"][0]["offset"], rep3["pages"][1]["offset"], rep3["streams"][0]["packets"][0]["data_hex"], rep3["streams"][0]["packets"][1]["data_hex"]), (0, len(g0) + len(mid), b"a".hex(), b"b".hex()), "skipped junk offsets/packets")
        f3 = rep3["findings"][0]
        _eq((f3["code"], f3["offset"], f3["length"], f3["sha256"]), ("skipped_junk", len(g0), len(mid), sha256_hex(mid)), "skipped_junk finding fields")

        junk_only = b"this is definitely not an ogg bitstream\n" * 2
        rep4 = analyze(junk_only, "junk_only.ogg")
        _eq((rep4["valid"], rep4["status"], rep4["error_codes"], rep4["warning_codes"], rep4["pages_total"], rep4["streams_total"], rep4["packets_total"]), (False, "invalid", ["no_ogg_pages"], [], 0, 0, 0), "junk only report")
        f4 = rep4["findings"][0]
        _eq((f4["code"], f4["offset"], f4["length"], f4["sha256"]), ("no_ogg_pages", 0, len(junk_only), sha256_hex(junk_only)), "no_ogg_pages fields")
        _eq(check_ok(rep4), False, "--check rejects junk-only file")

        rep5 = analyze(b"", "empty.ogg")
        _eq((rep5["valid"], rep5["status"], rep5["error_codes"], rep5["file"]["size"], rep5["file"]["sha256"]), (False, "invalid", ["empty_input"], 0, sha256_hex(b"")), "empty input report")
        return "trailing junk => warning only (--check OK, --strict FAIL); leading/skipped junk => warning + shifted offsets; junk-only/empty => errors"

    @case("reserved_flags_granule_warnings_and_reserved_page")
    def _reserved():
        res = encode_packets_page(0x0000F00D, 0, [b"data"], 3, flags=FLAG_BOS | FLAG_EOS | 0x08)
        rep = analyze(res, "reserved_flags.ogg")
        _eq((rep["valid"], rep["status"], rep["error_codes"], rep["warning_codes"]), (False, "invalid", ["reserved_flag_bits"], []), "reserved flags report")
        p = rep["pages"][0]
        _eq((p["flags"], p["reserved_bits"], p["bos"], p["eos"], p["admissible"], p["checksum_ok"], p["error_codes"]), (0x0E, 0x08, True, True, True, True, ["reserved_flag_bits"]), "reserved page fields")
        f = rep["findings"][0]
        _eq((f["code"], f["offset"], f["page_index"], f["flags"], f["reserved_bits"], f["serial"], f["sequence"]), ("reserved_flag_bits", 0, 0, 0x0E, 0x08, 0x0000F00D, 0), "reserved_flag_bits finding fields")
        s = rep["streams"][0]
        _eq((s["complete"], s["packet_count"], s["error_codes"], s["packets"][0]["data_hex"]), (False, 1, ["reserved_flag_bits"], b"data".hex()), "reserved flags page still assembled")

        g0 = encode_page(0x0000C2C2, 0, 5, [255], b"G" * 255, flags=FLAG_BOS)
        g1 = encode_page(0x0000C2C2, 1, -1, [3], b"END", flags=FLAG_CONTINUED | FLAG_EOS)
        rep2 = analyze(g0 + g1, "warn_granule.ogg")
        _eq((rep2["valid"], rep2["status"], rep2["error_codes"], rep2["warning_codes"]), (True, "ok_with_warnings", [], ["granule_set_without_packet_end", "granule_minus_one_with_packet_end"]), "granule warnings report")
        f0, f1 = rep2["findings"]
        _eq((f0["severity"], f0["code"], f0["offset"], f0["page_index"], f0["granule"], f0["packets_ended"]), ("warning", "granule_set_without_packet_end", 0, 0, 5, 0), "granule warning 0 fields")
        _eq((f1["severity"], f1["code"], f1["offset"], f1["page_index"], f1["granule"], f1["packets_ended"]), ("warning", "granule_minus_one_with_packet_end", len(g0), 1, -1, 1), "granule warning 1 fields")
        s2 = rep2["streams"][0]
        _eq((s2["complete"], s2["packet_count"], s2["packets"][0]["length"], s2["packets"][0]["granule"], s2["warning_codes"]), (True, 1, 258, -1, ["granule_set_without_packet_end", "granule_minus_one_with_packet_end"]), "granule warnings leave stream complete")
        _eq((check_ok(rep2), check_ok(rep2, strict=True)), (True, False), "granule warnings are non-fatal")
        return "reserved flag bit => error but page assembled; granule anomalies => warnings only (--check OK, --strict FAIL)"

    @case("sequence_gap_out_of_order_and_bos_eos_rules")
    def _state_machine():
        p0 = encode_packets_page(0x0000A1A1, 0, [b"zero"], 1, flags=FLAG_BOS)
        p1 = encode_packets_page(0x0000A1A1, 2, [b"two"], 2)
        p2 = encode_packets_page(0x0000A1A1, 3, [b"three"], 3, flags=FLAG_EOS)
        rep = analyze(p0 + p1 + p2, "seq_gap.ogg")
        _eq((rep["valid"], rep["error_codes"]), (False, ["sequence_gap"]), "sequence gap report")
        f = rep["findings"][0]
        _eq((f["code"], f["offset"], f["page_index"], f["sequence"], f["expected_sequence"], f["previous_sequence"], f["missing_pages"], f["serial"]), ("sequence_gap", len(p0), 1, 2, 1, 0, 1, 0x0000A1A1), "sequence_gap fields")
        s = rep["streams"][0]
        _eq((s["sequence_contiguous"], s["complete"], s["has_bos"], s["has_eos"], s["packet_count"]), (False, False, True, True, 3), "sequence gap stream state")
        _eq([q["data_hex"] for q in s["packets"]], [b"zero".hex(), b"two".hex(), b"three".hex()], "packets still assembled across gap")
        _eq([q["end_sequence"] for q in s["packets"]], [0, 2, 3], "packet end sequences")
        _eq((s["packets"][0]["last_in_page"], s["packets"][1]["first_in_page"], s["packets"][1]["last_in_page"], s["packets"][2]["last_in_stream"]), (True, True, True, True), "packet boundary flags across gap")

        q0 = encode_packets_page(0x0000A2A2, 0, [b"a"], 1, flags=FLAG_BOS)
        q1 = encode_packets_page(0x0000A2A2, 3, [b"b"], 2)
        q2 = encode_packets_page(0x0000A2A2, 2, [b"c"], 3, flags=FLAG_EOS)
        rep_ooo = analyze(q0 + q1 + q2, "seq_out_of_order.ogg")
        _eq(rep_ooo["error_codes"], ["sequence_gap", "sequence_out_of_order"], "out-of-order codes")
        _eq((rep_ooo["findings"][0]["missing_pages"], rep_ooo["findings"][1]["backward_by"], rep_ooo["findings"][1]["expected_sequence"]), (2, 2, 4), "out-of-order deltas")
        _eq(rep_ooo["streams"][0]["sequence_contiguous"], False, "out-of-order contiguous flag")

        m0 = encode_packets_page(0x0000B0B0, 0, [b"first"], 1)
        m1 = encode_packets_page(0x0000B0B0, 1, [b"last"], 2, flags=FLAG_EOS)
        rep_mb = analyze(m0 + m1, "missing_bos.ogg")
        _eq((rep_mb["valid"], rep_mb["error_codes"]), (False, ["missing_bos"]), "missing BOS report")
        f_mb = rep_mb["findings"][0]
        _eq((f_mb["code"], f_mb["offset"], f_mb["page_index"], f_mb["serial"], f_mb["sequence"]), ("missing_bos", 0, 0, 0x0000B0B0, 0), "missing_bos fields")
        s_mb = rep_mb["streams"][0]
        _eq((s_mb["has_bos"], s_mb["has_eos"], s_mb["complete"], s_mb["bos_page_index"], s_mb["eos_page_index"], s_mb["packet_count"]), (False, True, False, None, 1, 2), "missing BOS stream state")
        _eq([q["first_in_stream"] for q in s_mb["packets"]], [False, False], "no first_in_stream without BOS flag")
        _eq([q["last_in_stream"] for q in s_mb["packets"]], [False, True], "last_in_stream from EOS flag")

        n0 = encode_packets_page(0x0000E0E1, 0, [b"one"], 1, flags=FLAG_BOS)
        n1 = encode_packets_page(0x0000E0E1, 1, [b"two"], 2)
        rep_me = analyze(n0 + n1, "missing_eos.ogg")
        _eq((rep_me["valid"], rep_me["error_codes"]), (False, ["missing_eos"]), "missing EOS report")
        f_me = rep_me["findings"][0]
        _eq((f_me["code"], f_me["offset"], f_me["serial"], f_me["last_page_index"], f_me["last_page_offset"], f_me["last_sequence"]), ("missing_eos", len(n0 + n1), 0x0000E0E1, 1, len(n0), 1), "missing_eos fields")
        s_me = rep_me["streams"][0]
        _eq((s_me["has_bos"], s_me["has_eos"], s_me["complete"], s_me["eos_page_index"], s_me["sequence_contiguous"]), (True, False, False, None, True), "missing EOS stream state")

        d0 = encode_packets_page(0x0000D0D0, 0, [b"a"], 1, flags=FLAG_BOS)
        d1 = encode_packets_page(0x0000D0D0, 1, [b"b"], 2, flags=FLAG_BOS)
        d2 = encode_packets_page(0x0000D0D0, 2, [b"c"], 3, flags=FLAG_EOS)
        rep_db = analyze(d0 + d1 + d2, "duplicate_bos.ogg")
        _eq((rep_db["valid"], rep_db["error_codes"]), (False, ["duplicate_bos"]), "duplicate BOS codes")
        f_db = rep_db["findings"][0]
        _eq((f_db["code"], f_db["offset"], f_db["page_index"], f_db["sequence"]), ("duplicate_bos", len(d0), 1, 1), "duplicate_bos fields")
        s_db = rep_db["streams"][0]
        _eq((s_db["has_bos"], s_db["has_eos"], s_db["complete"], s_db["bos_page_index"], s_db["packet_count"]), (True, True, False, 0, 3), "duplicate BOS stream state")
        _eq([q["first_in_stream"] for q in s_db["packets"]], [True, True, False], "first_in_stream mirrors BOS-page flag (pkt 0 and duplicate-BOS pkt 1)")

        e0 = encode_packets_page(0x0000EAEA, 0, [b"a"], 1, flags=FLAG_BOS | FLAG_EOS)
        e1 = encode_packets_page(0x0000EAEA, 1, [b"b"], 2)
        rep_pae = analyze(e0 + e1, "page_after_eos.ogg")
        _eq((rep_pae["valid"], rep_pae["error_codes"]), (False, ["page_after_eos"]), "page after EOS codes")
        f_pae = rep_pae["findings"][0]
        _eq((f_pae["code"], f_pae["offset"], f_pae["page_index"], f_pae["sequence"], f_pae["eos_page_index"], f_pae["eos_sequence"]), ("page_after_eos", len(e0), 1, 1, 0, 0), "page_after_eos fields")
        s_pae = rep_pae["streams"][0]
        _eq((s_pae["has_bos"], s_pae["has_eos"], s_pae["complete"], s_pae["packet_count"], s_pae["eos_page_index"], s_pae["pages"]), (True, True, False, 2, 0, [0, 1]), "page after EOS stream state")
        return "sequence gap/out-of-order, missing BOS/EOS, duplicate BOS and page-after-EOS: expected codes, offsets, flags and stream state"

    @case("continuation_mismatches_and_unfinished_packet")
    def _continuation():
        m0 = encode_page(0x0000C0C0, 0, 1, [4, 255], b"done" + b"X" * 255, flags=FLAG_BOS)
        m1 = encode_packets_page(0x0000C0C0, 1, [b"end"], 2, flags=FLAG_EOS)
        rep = analyze(m0 + m1, "continuation_missing.ogg")
        _eq((rep["valid"], rep["status"], rep["error_codes"], rep["warning_codes"]), (False, "invalid", ["continuation_flag_missing"], []), "missing continuation report")
        f = rep["findings"][0]
        _eq((f["code"], f["offset"], f["page_index"], f["sequence"], f["previous_sequence"], f["orphaned_length"], f["orphaned_sha256"], f["orphaned_start_page_index"], f["orphaned_start_sequence"]), ("continuation_flag_missing", len(m0), 1, 1, 0, 255, sha256_hex(b"X" * 255), 0, 0), "continuation_flag_missing fields")
        s = rep["streams"][0]
        _eq([q["data_hex"] for q in s["packets"]], [b"done".hex(), b"end".hex()], "missing continuation packets")
        _eq([(q["first_in_page"], q["last_in_page"], q["first_in_stream"], q["last_in_stream"], q["granule"]) for q in s["packets"]], [(True, False, True, False, 1), (True, True, False, True, 2)], "missing continuation packet flags")
        _eq((s["complete"], s["packet_count"], len(s["orphaned_partials"]), s["error_codes"]), (False, 2, 1, ["continuation_flag_missing"]), "missing continuation stream state")
        o = s["orphaned_partials"][0]
        _eq((o["reason"], o["has_start"], o["length"], o["sha256"], o["start_page_index"], o["start_page_offset"], o["start_sequence"], o["start_segment_index"], o["end_page_index"], o["end_sequence"], o["end_segment_index"]), ("continuation_flag_missing", True, 255, sha256_hex(b"X" * 255), 0, 0, 0, 1, 0, 0, 1), "missing continuation orphan entry")
        _eq((rep["orphaned_partials_total"], rep["packets_total"], rep["total_packet_bytes"]), (1, 2, 7), "missing continuation totals")

        u0 = encode_packets_page(0x0000C1C1, 0, [b"abc"], 1, flags=FLAG_BOS)
        u1 = encode_page(0x0000C1C1, 1, 9, [2, 3], b"de" + b"fgh", flags=FLAG_CONTINUED | FLAG_EOS)
        rep2 = analyze(u0 + u1, "continuation_unexpected.ogg")
        _eq((rep2["valid"], rep2["status"], rep2["error_codes"], rep2["warning_codes"]), (False, "invalid", ["unexpected_continuation"], []), "unexpected continuation report")
        f2 = rep2["findings"][0]
        _eq((f2["code"], f2["offset"], f2["page_index"], f2["sequence"], f2["orphaned_length"], f2["orphaned_sha256"], f2["orphaned_end_page_index"], f2["orphaned_end_sequence"]), ("unexpected_continuation", len(u0), 1, 1, 2, sha256_hex(b"de"), 1, 1), "unexpected_continuation fields")
        s2 = rep2["streams"][0]
        _eq([q["data_hex"] for q in s2["packets"]], [b"abc".hex(), b"fgh".hex()], "unexpected continuation packets")
        _eq([(q["first_in_page"], q["last_in_page"], q["first_in_stream"], q["last_in_stream"], q["granule"]) for q in s2["packets"]], [(True, True, True, False, 1), (False, True, False, True, 9)], "unexpected continuation packet flags")
        o2 = s2["orphaned_partials"][0]
        _eq((o2["reason"], o2["has_start"], o2["length"], o2["sha256"], o2["start_page_index"], o2["start_segment_index"], o2["end_page_index"], o2["end_segment_index"]), ("unexpected_continuation", False, 2, sha256_hex(b"de"), 1, 0, 1, 0), "unexpected continuation orphan entry")
        _eq((s2["complete"], s2["error_codes"], rep2["orphaned_partials_total"]), (False, ["unexpected_continuation"], 1), "unexpected continuation stream state")

        w0 = encode_page(0x0000C3C3, 0, 3, [3, 255], b"abc" + b"X" * 255, flags=FLAG_BOS)
        # No packet ends on page 1, so its granule must be -1 (otherwise the
        # granule warning would also fire; that case is covered separately).
        w1 = encode_page(0x0000C3C3, 1, -1, [255], b"Y" * 255, flags=FLAG_CONTINUED | FLAG_EOS)
        rep3 = analyze(w0 + w1, "unfinished_packet.ogg")
        _eq((rep3["valid"], rep3["status"], rep3["error_codes"], rep3["warning_codes"]), (False, "invalid", ["incomplete_packet"], []), "unfinished packet report")
        f3 = rep3["findings"][0]
        _eq((f3["code"], f3["offset"], f3["page_index"], f3["sequence"], f3["at_eos"], f3["length"], f3["sha256"], f3["start_page_index"], f3["start_sequence"], f3["start_segment_index"]), ("incomplete_packet", len(w0), 1, 1, True, 510, sha256_hex(b"X" * 255 + b"Y" * 255), 0, 0, 1), "incomplete_packet fields")
        s3 = rep3["streams"][0]
        _eq(([q["data_hex"] for q in s3["packets"]], s3["orphaned_partials"][0]["reason"], s3["orphaned_partials"][0]["length"], s3["orphaned_partials"][0]["start_page_index"], s3["orphaned_partials"][0]["end_page_index"], s3["has_eos"], s3["complete"], s3["eos_page_index"]), ([b"abc".hex()], "incomplete_at_eos", 510, 0, 1, True, False, 1), "unfinished packet stream state")
        return "missing/unexpected continued flag and EOS with an unfinished packet: complete packets kept, orphans carry full sha256/length"

    @case("hex_helper_and_json_stability")
    def _helpers():
        _eq(decode_hex("3d3d21"), b"==!", "hex decode")
        _eq(decode_hex("0x3D 3d:21"), b"==!", "hex decode with prefix/separators/mixed case")
        _eq(crc32(decode_hex("3d3d21")), _UPSTREAM_BANG_CRC, "b'==!' via hex helper")
        _eq(decode_hex(""), b"", "empty hex")
        for bad in ("0", "xyz", "0x123"):
            try:
                decode_hex(bad)
            except ValueError:
                pass
            else:
                raise AssertionError("decode_hex(%r) should have failed" % (bad,))
        rep = analyze(encode_packets_page(1, 0, [b"x"], 0, flags=FLAG_BOS | FLAG_EOS), "x.ogg")
        blob = dumps_report(rep)
        _eq(json.loads(blob), rep, "JSON round-trip preserves the report")
        _eq(blob, dumps_report(analyze(blob.encode("utf-8"), "x.ogg")) if False else blob, "trivial")
        rep_b = analyze(encode_packets_page(1, 0, [b"x"], 0, flags=FLAG_BOS | FLAG_EOS), "x.ogg")
        _eq(dumps_report(rep_b), blob, "deterministic serialization")
        return "decode_hex accepts 0x/spaces/colons; JSON round-trips and serializes deterministically"

    return results


def print_selftest(results: list[dict[str, Any]], as_json: bool = False) -> int:
    passed = sum(1 for r in results if r["ok"])
    failed = len(results) - passed
    if as_json:
        payload = {"selftest": results, "passed": passed, "failed": failed, "ok": failed == 0}
        sys.stdout.write(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
    else:
        for r in results:
            prefix = "PASS" if r["ok"] else "FAIL"
            detail = ("  " + r["detail"]) if r["detail"] else ""
            print("%s %s%s" % (prefix, r["name"], detail))
        print("selftest: %d passed, %d failed" % (passed, failed))
    return 0 if failed == 0 else 1


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="ogg_oracle.py",
        description="Independent RFC 3533 Ogg page/packet oracle (stdlib only; not derived from moonmux).",
        epilog=(
            "Exit codes: report modes return 0 when analysis completed (even for invalid files); "
            "--check returns 0 if valid (errors=0; with --strict also warnings=0), 1 if invalid; "
            "usage/IO errors return 2; --selftest returns 0/1."
        ),
    )
    parser.add_argument("file", nargs="?", help="Ogg file to analyse")
    parser.add_argument("--json", action="store_true", help="emit the full JSON report")
    parser.add_argument("--dump-pages", action="store_true", help="text output: page table only (ignored with --json)")
    parser.add_argument("--check", action="store_true", help="exit 0/1 by validity; print a one-line verdict (or JSON with --json)")
    parser.add_argument("--strict", action="store_true", help="with --check: treat warnings (junk) as failure too")
    parser.add_argument("--crc", metavar="HEX", help="compute Ogg CRC-32 of the given hex bytes (e.g. 3d3d21) and exit")
    parser.add_argument("--selftest", action="store_true", help="run built-in CRC/writer/parser self-tests and exit")
    parser.add_argument("--version", action="version", version="ogg_oracle.py " + ORACLE_VERSION)
    return parser


def main(argv: list[str] | None = None) -> int:
    try:
        # newline="\n": emit canonical LF even on Windows so that `--json`
        # stdout is byte-identical to testdata/ogg/expected/*.json.
        sys.stdout.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[attr-defined]
        sys.stderr.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[attr-defined]
    except Exception:  # pragma: no cover - non-reconfigurable streams
        pass
    parser = _build_arg_parser()
    args = parser.parse_args(argv)

    if args.selftest:
        if args.file is not None or args.crc is not None:
            parser.error("--selftest cannot be combined with FILE or --crc")
        return print_selftest(run_selftest(), as_json=args.json)

    if args.crc is not None:
        if args.file is not None:
            parser.error("--crc takes no FILE")
        try:
            raw = decode_hex(args.crc)
        except ValueError as exc:
            print("ogg_oracle.py: error: --crc: %s" % exc, file=sys.stderr)
            return 2
        value = crc32(raw)
        if args.json:
            print(json.dumps({
                "input_hex": args.crc,
                "bytes": len(raw),
                "crc32": hex32(value),
                "crc32_int": value,
                "crc32_le_hex": value.to_bytes(4, "little").hex(),
            }, ensure_ascii=False, indent=2))
        else:
            print("input_hex: %s" % args.crc)
            print("bytes: %d" % len(raw))
            print("crc32: %s" % hex32(value))
            print("crc32_dec: %d" % value)
            print("crc32_le_hex: %s" % value.to_bytes(4, "little").hex())
        return 0

    if not args.file:
        parser.error("a FILE is required (or use --crc HEX / --selftest)")

    try:
        data = Path(args.file).read_bytes()
    except OSError as exc:
        print("ogg_oracle.py: error: cannot read %s: %s" % (args.file, exc), file=sys.stderr)
        return 2

    report = analyze(data, Path(args.file).name)

    if args.check:
        if args.json:
            sys.stdout.write(dumps_report(report))
        else:
            print(check_line(report, strict=args.strict))
        return 0 if check_ok(report, strict=args.strict) else 1

    if args.json:
        sys.stdout.write(dumps_report(report))
    else:
        sys.stdout.write(format_text(report, dump_pages_only=args.dump_pages))
    return 0


if __name__ == "__main__":
    sys.exit(main())
