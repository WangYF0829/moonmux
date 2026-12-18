#!/usr/bin/env python3
"""Independent RIFF/WAVE oracle for the MoonBit `wav/` port.

This script parses WAV files from first principles with the Python standard
library only (`struct`, `hashlib`, `json`, `pathlib`). It does NOT import
hound, the MoonBit library, or the stdlib `wave` module, so it can serve as
an independent cross-check of `wav/`.

What it does
------------
* default (no arguments):
    Parse every `testdata/wav/*.wav` fixture and every
    `testdata/wav/fuzz/*.wav` corpus file, and write `testdata/wav/expected.json`.
    `expected.json` records the fmt fields, chunk layout, data offset/length,
    frame count, effective sample format, full decoded sample arrays for the
    small fixtures, data SHA-256 and a FNV-1a 32-bit hash. It also embeds the
    expectations for the write-path round-trip cases (canonical bytes produced
    by this script's own RIFF encoder, see `WRITE_CASES`).
* `--check`:
    Re-parse all fixtures and compare them to `expected.json`; check that the
    fixtures are byte-identical to `reference/hound-src/testsamples/`; check
    that every fuzz corpus file is rejected; then parse the files the MoonBit
    tests wrote to `testdata/wav/roundtrip/` and require them to be
    byte-identical to this oracle's canonical encoding of `WRITE_CASES` and to
    decode to the expected metadata/samples. Exit status 0 iff everything
    matches. Prints a deterministic report suitable for pasting into
    `verification/M6-wav.md`.
* `--dump FILE`:
    Print the oracle's parsed metadata (and samples) for one file as JSON.

The oracle intentionally follows the RIFF/WAVE specification: chunks are
padded to even boundaries, the first `data` chunk is used, and everything
after it is ignored. Hound's streaming reader does not implement the pad byte;
this is a deliberate, documented extension of the port.

Run from anywhere:
    python tools/oracle/wav_oracle.py
    python tools/oracle/wav_oracle.py --check
"""

from __future__ import annotations

import argparse
import hashlib
import json
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "testdata" / "wav"
FUZZ_DIR = FIXTURES / "fuzz"
ROUNDTRIP_DIR = FIXTURES / "roundtrip"
EXPECTED_PATH = FIXTURES / "expected.json"
REFERENCE_DIR = ROOT / "reference" / "hound-src" / "testsamples"

PCM_GUID = bytes.fromhex("0100000000001000800000aa00389b71")
FLOAT_GUID = bytes.fromhex("0300000000001000800000aa00389b71")

FMT_TAG_PCM = 0x0001
FMT_TAG_IEEE_FLOAT = 0x0003
FMT_TAG_EXTENSIBLE = 0xFFFE

FNV_OFFSET = 2166136261
FNV_PRIME = 16777619


class OracleError(Exception):
    """The oracle considers the file malformed (or unsupported)."""


def fnv1a32(data: bytes) -> int:
    h = FNV_OFFSET
    for byte in data:
        h ^= byte
        h = (h * FNV_PRIME) & 0xFFFFFFFF
    return h


def fnv1a32_hex(data: bytes) -> str:
    return "0x%08x" % fnv1a32(data)


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _u16(data: bytes, offset: int) -> int:
    return struct.unpack_from("<H", data, offset)[0]


def _u32(data: bytes, offset: int) -> int:
    return struct.unpack_from("<I", data, offset)[0]


def _default_channel_mask(channels: int) -> int:
    """One bit per channel, clamped to the 18 defined speaker positions."""
    return (1 << min(max(channels, 0), 18)) - 1


def decode_samples(
    raw: bytes,
    *,
    channels: int,
    bits: int,
    bytes_per_sample: int,
    sample_format: str,
) -> list:
    """Decode raw interleaved sample bytes to ints (Int format) or floats.

    This is an independent implementation of the sample encoding rules:
    8-bit PCM is unsigned offset binary; wider integers are little-endian
    two's complement; a 24-in-4 container keeps the low 24 bits and ignores
    the fourth byte; floats are little-endian IEEE 754.
    """
    if bytes_per_sample <= 0:
        raise OracleError("bytes_per_sample is zero")
    count = len(raw) // bytes_per_sample
    out: list = []
    for i in range(count):
        o = i * bytes_per_sample
        if sample_format == "int":
            if (bits, bytes_per_sample) == (8, 1):
                out.append(raw[o] - 128)
            elif (bits, bytes_per_sample) == (16, 2):
                out.append(struct.unpack_from("<h", raw, o)[0])
            elif (bits, bytes_per_sample) in ((24, 3), (24, 4)):
                # Low 24 bits, sign-extended from bit 23; hound's
                # read_le_i24_4 ignores the top container byte as well.
                u = raw[o] | (raw[o + 1] << 8) | (raw[o + 2] << 16)
                out.append(u - 0x1000000 if u & 0x800000 else u)
            elif (bits, bytes_per_sample) == (32, 4):
                out.append(struct.unpack_from("<i", raw, o)[0])
            else:
                raise OracleError(
                    f"unsupported integer layout bits={bits} bytes={bytes_per_sample}"
                )
        else:
            if (bits, bytes_per_sample) == (32, 4):
                out.append(struct.unpack_from("<f", raw, o)[0])
            elif (bits, bytes_per_sample) == (64, 8):
                out.append(struct.unpack_from("<d", raw, o)[0])
            else:
                raise OracleError(
                    f"unsupported float layout bits={bits} bytes={bytes_per_sample}"
                )
    return out


def parse_wav(data: bytes) -> dict:
    """Parse one complete in-memory RIFF/WAVE file, independently.

    Raises OracleError for anything malformed or unsupported. The returned dict
    contains the fields that `expected.json` records.
    """
    n = len(data)
    if n < 12:
        raise OracleError("file shorter than the 12-byte RIFF header")
    if data[0:4] != b"RIFF":
        raise OracleError("no RIFF tag")
    riff_size = _u32(data, 4)
    if data[8:12] != b"WAVE":
        raise OracleError("no WAVE tag")

    pos = 12
    fmt = None
    fact_frames = None
    chunks: list = []
    data_offset = None
    data_length = None

    while pos < n:
        if n - pos < 8:
            raise OracleError(f"truncated chunk header at offset {pos}")
        cid = data[pos : pos + 4]
        clen = _u32(data, pos + 4)
        payload = pos + 8
        if clen > n - payload:
            raise OracleError(
                f"chunk {cid!r} at offset {pos} claims {clen} bytes, "
                f"only {n - payload} remain"
            )
        chunks.append(
            {
                "id": cid.decode("ascii", errors="replace"),
                "offset": pos,
                "length": clen,
            }
        )
        if cid == b"fmt ":
            fmt = _parse_fmt(data, payload, clen)
        elif cid == b"fact":
            if clen < 4:
                raise OracleError(f"fact chunk is only {clen} bytes long")
            fact_frames = _u32(data, payload)
            pos = payload + clen + (clen & 1)
            # The pad byte only exists if another byte follows the payload.
            if (clen & 1) and payload + clen >= n:
                pos = payload + clen
            continue
        elif cid == b"data":
            if fmt is None:
                raise OracleError("data chunk before fmt chunk")
            data_offset = payload
            data_length = clen
            break
        # Unknown chunk: skip payload and RIFF pad byte (spec: to even size).
        pos = payload + clen + (clen & 1)
        if (clen & 1) and payload + clen >= n:
            # No room for a pad byte at physical EOF; the next iteration will
            # report a missing data chunk if one is required.
            pos = payload + clen
        continue

    if fmt is None:
        raise OracleError("missing fmt chunk")
    if data_offset is None:
        raise OracleError("missing data chunk")

    channels = fmt["channels"]
    bits = fmt["bits_per_sample"]
    bytes_per_sample = fmt["bytes_per_sample"]
    sample_format = fmt["sample_format"]
    if data_length % bytes_per_sample != 0:
        raise OracleError(
            "data chunk length is not a multiple of the container sample size"
        )
    num_samples = data_length // bytes_per_sample
    if num_samples % channels != 0:
        raise OracleError(
            "number of sample values is not a multiple of the channel count"
        )
    raw = data[data_offset : data_offset + data_length]
    samples = decode_samples(
        raw,
        channels=channels,
        bits=bits,
        bytes_per_sample=bytes_per_sample,
        sample_format=sample_format,
    )

    entry = {
        "file": None,  # filled by the caller
        "size": n,
        "riff_size_field": riff_size,
        "fmt_tag": fmt["fmt_tag"],
        "sample_format": sample_format,
        "channels": channels,
        "sample_rate": fmt["sample_rate"],
        "bits_per_sample": bits,
        "container_bits": fmt["container_bits"],
        "bytes_per_sample": bytes_per_sample,
        "block_align": fmt["block_align"],
        "byte_rate": fmt["byte_rate"],
        "fmt_chunk_len": fmt["fmt_chunk_len"],
        "cb_size": fmt["cb_size"],
        "valid_bits": fmt["valid_bits"],
        "channel_mask": fmt["channel_mask"],
        "subformat_guid": fmt["subformat_guid"],
        "extensible": fmt["fmt_tag"] == FMT_TAG_EXTENSIBLE,
        "fact_frames": fact_frames,
        "data_offset": data_offset,
        "data_length": data_length,
        "frames": num_samples // channels,
        "data_sha256": sha256_hex(raw),
        "data_fnv1a32": fnv1a32(raw),
        "data_fnv1a32_hex": fnv1a32_hex(raw),
        "samples": samples,
        "chunks_before_or_at_data": chunks,
    }
    return entry


def _parse_fmt(data: bytes, start: int, clen: int) -> dict:
    if clen < 16:
        raise OracleError(f"fmt chunk is {clen} bytes (need at least 16)")
    if start + clen > len(data):
        raise OracleError("fmt chunk payload is truncated")
    fmt_tag, channels, sample_rate, byte_rate, block_align, w_bits = struct.unpack_from(
        "<HHIIHH", data, start
    )
    cb_size = _u16(data, start + 16) if clen >= 18 else None
    valid_bits = None
    channel_mask = 0
    subformat_guid = None
    if channels == 0:
        raise OracleError("fmt chunk has zero channels")
    bytes_per_sample = block_align // channels
    if w_bits > bytes_per_sample * 8:
        raise OracleError(
            f"wBitsPerSample {w_bits} exceeds container {bytes_per_sample * 8} bits"
        )
    expected_byte_rate = block_align * sample_rate
    if expected_byte_rate > 0xFFFFFFFF or byte_rate != expected_byte_rate:
        raise OracleError("fmt chunk byte rate is inconsistent")
    if w_bits == 0:
        raise OracleError("wBitsPerSample is 0")
    if w_bits % 8 != 0:
        raise OracleError(f"wBitsPerSample {w_bits} is not a multiple of 8")
    if sample_rate == 0 or sample_rate > 0x7FFFFFFF:
        raise OracleError(f"sample rate {sample_rate} is out of range")

    bits = w_bits
    container_bits = w_bits
    if fmt_tag == FMT_TAG_PCM:
        if clen not in (16, 18, 40):
            raise OracleError(f"unsupported PCM fmt chunk length {clen}")
        if clen in (18, 40) and w_bits not in (8, 16, 24):
            raise OracleError(f"PCM WAVEFORMATEX wBitsPerSample {w_bits} is invalid")
        sample_format = "int"
        if clen in (18, 40) and cb_size != 0:
            # Hound ignores cbSize for PCM, and so does this oracle (it is
            # read in _parse_fmt only for reporting).
            pass
    elif fmt_tag == FMT_TAG_IEEE_FLOAT:
        if clen not in (16, 18):
            raise OracleError(f"unsupported IEEE float fmt chunk length {clen}")
        if clen == 18 and cb_size != 0:
            raise OracleError(f"IEEE float WAVEFORMATEX cbSize is {cb_size}, not 0")
        if w_bits not in (32, 64):
            raise OracleError(f"unsupported IEEE float wBitsPerSample {w_bits}")
        sample_format = "float"
    elif fmt_tag == FMT_TAG_EXTENSIBLE:
        if clen < 40:
            raise OracleError(f"EXTENSIBLE fmt chunk is only {clen} bytes")
        if cb_size != 22:
            raise OracleError(f"EXTENSIBLE cbSize is {cb_size}, not 22")
        valid_bits = _u16(data, start + 18)
        channel_mask = _u32(data, start + 20)
        subformat_guid = data[start + 24 : start + 40]
        if subformat_guid == PCM_GUID:
            sample_format = "int"
        elif subformat_guid == FLOAT_GUID:
            sample_format = "float"
        else:
            raise OracleError(
                "unsupported EXTENSIBLE SubFormat GUID " + subformat_guid.hex()
            )
        subformat_guid = subformat_guid.hex()
        if valid_bits > 0:
            bits = valid_bits
        if bits > bytes_per_sample * 8:
            raise OracleError(
                f"valid bits {bits} exceed container {bytes_per_sample * 8} bits"
            )
    else:
        raise OracleError(f"unsupported format tag {fmt_tag}")

    if sample_format == "int":
        supported = [(8, 1), (16, 2), (24, 3), (24, 4), (32, 4)]
    else:
        supported = [(32, 4), (64, 8)]
    if (bits, bytes_per_sample) not in supported:
        raise OracleError(
            f"unsupported sample layout bits={bits} bytes={bytes_per_sample}"
        )

    return {
        "fmt_tag": fmt_tag,
        "channels": channels,
        "sample_rate": sample_rate,
        "bits_per_sample": bits,
        "container_bits": container_bits,
        "bytes_per_sample": bytes_per_sample,
        "block_align": block_align,
        "byte_rate": byte_rate,
        "fmt_chunk_len": clen,
        "cb_size": cb_size,
        "valid_bits": valid_bits,
        "channel_mask": channel_mask,
        "subformat_guid": subformat_guid,
        "sample_format": sample_format,
    }


def parse_fixture(path: Path) -> dict:
    entry = parse_wav(path.read_bytes())
    entry["file"] = path.name
    return entry


# ---------------------------------------------------------------------------
# Write-path expectations.
#
# Each case is a (spec, samples) vector authored here, independently of the
# MoonBit tests. `encode_canonical` builds the bytes that hound's writer layout
# would produce (plus the RIFF pad byte for odd data lengths, which hound
# omits), so `--check` can demand that the MoonBit writer emits exactly these
# bytes for the same vectors. The MoonBit test uses the same vectors and
# writes its output to testdata/wav/roundtrip/<file>.
# ---------------------------------------------------------------------------

WRITE_CASES = [
    {
        "file": "pcm16_mono.wav",
        "channels": 1,
        "sample_rate": 44100,
        "bits_per_sample": 16,
        "sample_format": "int",
        "container_bytes": 2,
        "samples": [2, -3, 5, -7],
    },
    {
        "file": "pcm16_stereo.wav",
        "channels": 2,
        "sample_rate": 44100,
        "bits_per_sample": 16,
        "sample_format": "int",
        "container_bytes": 2,
        "samples": [2, -3, 5, -7, 11, -13, 17, -19],
    },
    {
        "file": "pcm8_mono_odd.wav",
        "channels": 1,
        "sample_rate": 8000,
        "bits_per_sample": 8,
        "sample_format": "int",
        "container_bytes": 1,
        "samples": [-128, 0, 127],
    },
    {
        "file": "pcm8_stereo.wav",
        "channels": 2,
        "sample_rate": 11025,
        "bits_per_sample": 8,
        "sample_format": "int",
        "container_bytes": 1,
        "samples": [-128, -53, 89, 127, 0, -1, 1, 64],
    },
    {
        "file": "pcm24_mono_ext.wav",
        "channels": 1,
        "sample_rate": 48000,
        "bits_per_sample": 24,
        "sample_format": "int",
        "container_bytes": 3,
        "samples": [-17, 4194319, -6291437, 8355817],
    },
    {
        "file": "pcm24_in4_stereo_ext.wav",
        "channels": 2,
        "sample_rate": 48000,
        "bits_per_sample": 24,
        "sample_format": "int",
        "container_bytes": 4,
        "channel_mask": 3,
        "samples": [-96, 23052, 8388607, -8360672],
    },
    {
        "file": "pcm32_stereo_ext.wav",
        "channels": 2,
        "sample_rate": 48000,
        "bits_per_sample": 32,
        "sample_format": "int",
        "container_bytes": 4,
        "samples": [19, -229373, 33587161, -2147483497],
    },
    {
        "file": "pcm16_4ch_ext_mask0x33.wav",
        "channels": 4,
        "sample_rate": 44100,
        "bits_per_sample": 16,
        "sample_format": "int",
        "container_bytes": 2,
        "channel_mask": 0x33,
        "samples": [2, -3, 5, -7, 11, -13, 17, -19],
    },
    {
        "file": "pcm16_3ch_ext_defaultmask.wav",
        "channels": 3,
        "sample_rate": 44100,
        "bits_per_sample": 16,
        "sample_format": "int",
        "container_bytes": 2,
        "samples": [1, 2, 3, -1, -2, -3, 32767, -32768, 0, 100, -100, 7],
    },
    {
        "file": "pcm8_3ch_ext.wav",
        "channels": 3,
        "sample_rate": 22050,
        "bits_per_sample": 8,
        "sample_format": "int",
        "container_bytes": 1,
        "samples": [-128, 0, 127, 1, -1, 64],
    },
    {
        "file": "float32_mono_ext.wav",
        "channels": 1,
        "sample_rate": 44100,
        "bits_per_sample": 32,
        "sample_format": "float",
        "container_bytes": 4,
        "samples": [2.0, 3.0, -16411.0, 1019.0],
    },
    {
        "file": "float32_stereo_ext.wav",
        "channels": 2,
        "sample_rate": 48000,
        "bits_per_sample": 32,
        "sample_format": "float",
        "container_bytes": 4,
        "channel_mask": 3,
        "samples": [0.25, -0.5, 1.0, -1.0, 0.0, 0.125, -0.125, 3.5],
    },
    {
        "file": "float64_stereo_ext.wav",
        "channels": 2,
        "sample_rate": 96000,
        "bits_per_sample": 64,
        "sample_format": "float",
        "container_bytes": 8,
        "channel_mask": 3,
        "samples": [0.25, -0.5, 1.0, -1.0, 0.125, -0.125, 3.5, 100.25],
    },
    {
        "file": "float64_mono_ext.wav",
        "channels": 1,
        "sample_rate": 44100,
        "bits_per_sample": 64,
        "sample_format": "float",
        "container_bytes": 8,
        "samples": [2.0, 3.0, -16411.5, 1019.0],
    },
]


def _encode_write_samples(case: dict) -> bytes:
    bits = case["bits_per_sample"]
    container = case["container_bytes"]
    sample_format = case["sample_format"]
    out = bytearray()
    for value in case["samples"]:
        if sample_format == "int":
            if bits == 8:
                if not (-128 <= value <= 127):
                    raise OracleError(f"int8 sample out of range: {value}")
                raw = value + 128
            elif bits == 16:
                if not (-32768 <= value <= 32767):
                    raise OracleError(f"int16 sample out of range: {value}")
                raw = value & 0xFFFF
            elif bits == 24:
                if not (-8388608 <= value <= 8388607):
                    raise OracleError(f"int24 sample out of range: {value}")
                raw = value & 0xFFFFFF
            elif bits == 32:
                if not (-2147483648 <= value <= 2147483647):
                    raise OracleError(f"int32 sample out of range: {value}")
                raw = value & 0xFFFFFFFF
            else:
                raise OracleError(f"unsupported int bits {bits}")
            out += raw.to_bytes(container, "little", signed=False)
        else:
            if bits == 32 and container == 4:
                out += struct.pack("<f", value)
            elif bits == 64 and container == 8:
                out += struct.pack("<d", value)
            else:
                raise OracleError(f"unsupported float layout {bits}/{container}")
    return bytes(out)


def write_case_dict(case: dict) -> dict:
    """Canonical metadata for a WRITE_CASES entry (what `--check` expects)."""
    channels = case["channels"]
    rate = case["sample_rate"]
    bits = case["bits_per_sample"]
    container = case["container_bytes"]
    sample_format = case["sample_format"]
    extensible = channels > 2 or bits > 16
    tag = FMT_TAG_EXTENSIBLE if extensible else (
        FMT_TAG_IEEE_FLOAT if sample_format == "float" else FMT_TAG_PCM
    )
    if extensible:
        mask = case.get("channel_mask", _default_channel_mask(channels))
    else:
        mask = 0
    block_align = channels * container
    byte_rate = rate * block_align
    raw = _encode_write_samples(case)
    return {
        "file": case["file"],
        "fmt_tag": tag,
        "sample_format": sample_format,
        "channels": channels,
        "sample_rate": rate,
        "bits_per_sample": bits,
        "container_bits": container * 8,
        "bytes_per_sample": container,
        "block_align": block_align,
        "byte_rate": byte_rate,
        "channel_mask": mask,
        "valid_bits": bits if extensible else None,
        "extensible": extensible,
        "data_length": len(raw),
        "frames": len(case["samples"]) // channels,
        "data_sha256": sha256_hex(raw),
        "data_fnv1a32": fnv1a32(raw),
        "samples": case["samples"],
    }


def encode_canonical(case: dict) -> bytes:
    """Independently encode a WRITE_CASES vector in the port's canonical layout.

    Canonical layout == hound 3.5.1 writer layout, plus the RIFF pad byte for
    odd-length data chunks. fmt is 16 bytes (PCMWAVEFORMAT, tag 1 or 3) when
    `channels <= 2 && bits <= 16`, otherwise 40 bytes (WAVEFORMATEXTENSIBLE,
    tag 0xFFFE, cbSize 22, valid bits = bits_per_sample, container bits =
    container * 8, explicit mask or one bit per channel clamped to 18).
    """
    meta = write_case_dict(case)
    raw = _encode_write_samples(case)
    tag = meta["fmt_tag"]
    channels = meta["channels"]
    rate = meta["sample_rate"]
    bits = meta["bits_per_sample"]
    container = meta["bytes_per_sample"]
    block_align = meta["block_align"]
    byte_rate = meta["byte_rate"]
    if meta["extensible"]:
        # First 24 bytes of the EXTENSIBLE fmt payload: base WAVEFORMATEX
        # (16) + cbSize (2) + valid bits (2) + channel mask (4), followed by
        # the 16-byte SubFormat GUID.
        fmt_payload = struct.pack(
            "<HHIIHHHHI",
            0xFFFE,
            channels,
            rate,
            byte_rate,
            block_align,
            container * 8,
            22,
            bits,
            meta["channel_mask"],
        )
        guid = FLOAT_GUID if case["sample_format"] == "float" else PCM_GUID
        fmt_payload += guid
        assert len(fmt_payload) == 40
    else:
        fmt_payload = struct.pack(
            "<HHIIHH",
            tag,
            channels,
            rate,
            byte_rate,
            block_align,
            bits,
        )
        assert len(fmt_payload) == 16
    pad = b"\x00" if (len(raw) & 1) else b""
    body = b"WAVE" + b"fmt " + struct.pack("<I", len(fmt_payload)) + fmt_payload
    body += b"data" + struct.pack("<I", len(raw)) + raw + pad
    out = b"RIFF" + struct.pack("<I", len(body)) + body
    return out


def write_case_expected(case: dict) -> dict:
    """expected.json entry for a write case, including golden bytes digest."""
    entry = write_case_dict(case)
    golden = encode_canonical(case)
    entry["canonical_size"] = len(golden)
    entry["canonical_sha256"] = sha256_hex(golden)
    entry["canonical_fnv1a32"] = fnv1a32(golden)
    return entry


# ---------------------------------------------------------------------------
# Generate / check
# ---------------------------------------------------------------------------


def _fixture_names() -> list:
    return sorted(p.name for p in FIXTURES.glob("*.wav") if p.is_file())


def _fuzz_names() -> list:
    if not FUZZ_DIR.is_dir():
        return []
    return sorted(p.name for p in FUZZ_DIR.glob("*.wav") if p.is_file())


def generate() -> dict:
    fixtures = []
    for name in _fixture_names():
        fixtures.append(parse_fixture(FIXTURES / name))

    fuzz = []
    for name in _fuzz_names():
        path = FUZZ_DIR / name
        blob = path.read_bytes()
        entry = {"file": name, "size": len(blob)}
        try:
            parse_wav(blob)
            entry["oracle_rejects"] = False
            entry["oracle_error"] = None
        except OracleError as exc:
            entry["oracle_rejects"] = True
            entry["oracle_error"] = str(exc)
        fuzz.append(entry)

    write_cases = [write_case_expected(case) for case in WRITE_CASES]
    doc = {
        "oracle": "tools/oracle/wav_oracle.py",
        "description": (
            "Generated by the independent RIFF/WAVE oracle (struct only; no "
            "hound code, no MoonBit, no stdlib wave module). Regenerate with "
            "`python tools/oracle/wav_oracle.py`; verify with `--check`."
        ),
        "fixtures_dir": "testdata/wav",
        "fixture_count": len(fixtures),
        "fuzz_count": len(fuzz),
        "write_case_count": len(write_cases),
        "files": fixtures,
        "fuzz": fuzz,
        "write_cases": write_cases,
    }
    EXPECTED_PATH.write_text(
        json.dumps(doc, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    return doc


def _fail(errors: list, message: str) -> None:
    errors.append(message)


def check(quiet: bool = False) -> int:
    errors: list = []
    if not EXPECTED_PATH.is_file():
        print(
            f"FAIL: {EXPECTED_PATH} is missing; run `python tools/oracle/wav_oracle.py` first",
            file=sys.stderr,
        )
        return 1
    expected = json.loads(EXPECTED_PATH.read_text(encoding="utf-8"))

    fixture_entries = expected.get("files", [])
    fixture_pass = 0
    for exp in fixture_entries:
        name = exp["file"]
        path = FIXTURES / name
        if not path.is_file():
            _fail(errors, f"fixture missing: {name}")
            continue
        actual = parse_fixture(path)
        if actual != exp:
            diffs = [
                k
                for k in sorted(set(exp) | set(actual))
                if exp.get(k) != actual.get(k)
            ]
            _fail(errors, f"fixture {name} differs from expected.json in: {diffs}")
            continue
        ref = REFERENCE_DIR / name
        if ref.is_file() and ref.read_bytes() != path.read_bytes():
            _fail(errors, f"fixture {name} is not byte-identical to reference/{name}")
            continue
        fixture_pass += 1
        if not quiet:
            print(
                "PASS fixture %-58s fmt=%-5d ch=%d rate=%-6d bits=%-2d "
                "container=%-2d frames=%-3d data=%-3d fnv=%s"
                % (
                    name,
                    actual["fmt_tag"],
                    actual["channels"],
                    actual["sample_rate"],
                    actual["bits_per_sample"],
                    actual["bytes_per_sample"],
                    actual["frames"],
                    actual["data_length"],
                    actual["data_fnv1a32_hex"],
                )
            )

    fuzz_entries = expected.get("fuzz", [])
    fuzz_pass = 0
    for exp in fuzz_entries:
        name = exp["file"]
        path = FUZZ_DIR / name
        if not path.is_file():
            _fail(errors, f"fuzz fixture missing: {name}")
            continue
        try:
            parse_wav(path.read_bytes())
            _fail(errors, f"fuzz fixture {name} was accepted by the oracle")
            continue
        except OracleError as exc:
            if not exp.get("oracle_rejects", False):
                _fail(errors, f"fuzz fixture {name} expectation is stale")
                continue
            fuzz_pass += 1
            if not quiet:
                print(
                    "PASS fuzz    %-58s rejected: %s" % (name, str(exc))
                )

    write_entries = expected.get("write_cases", [])
    write_pass = 0
    for exp in write_entries:
        name = exp["file"]
        path = ROUNDTRIP_DIR / name
        case = next((c for c in WRITE_CASES if c["file"] == name), None)
        if case is None:
            _fail(errors, f"write case {name} is not defined in WRITE_CASES")
            continue
        golden = encode_canonical(case)
        if sha256_hex(golden) != exp.get("canonical_sha256"):
            _fail(errors, f"write case {name}: expected.json golden digest is stale")
            continue
        if not path.is_file():
            _fail(
                errors,
                f"roundtrip file missing: {path.relative_to(ROOT)} "
                "(run `moon test --deny-warn --target native -p wav` first)",
            )
            continue
        actual_bytes = path.read_bytes()
        actual_meta = parse_wav(actual_bytes)
        actual_meta["file"] = name
        wanted = write_case_dict(case)
        diffs = [
            k
            for k in sorted(set(wanted) | set(actual_meta))
            if k in wanted and wanted.get(k) != actual_meta.get(k)
        ]
        if diffs:
            _fail(errors, f"roundtrip {name}: oracle parse differs in {diffs}")
            continue
        if actual_bytes != golden:
            _fail(
                errors,
                f"roundtrip {name}: bytes differ from oracle canonical encoding "
                f"(actual {len(actual_bytes)} bytes, golden {len(golden)} bytes)",
            )
            continue
        if actual_meta["data_sha256"] != wanted["data_sha256"]:
            _fail(errors, f"roundtrip {name}: data sha256 mismatch")
            continue
        write_pass += 1
        if not quiet:
            print(
                "PASS write   %-58s fmt=%-5d ch=%d bits=%-2d container=%-2d "
                "mask=0x%x bytes=%d sha256=%s"
                % (
                    name,
                    actual_meta["fmt_tag"],
                    actual_meta["channels"],
                    actual_meta["bits_per_sample"],
                    actual_meta["bytes_per_sample"],
                    actual_meta["channel_mask"],
                    len(actual_bytes),
                    actual_meta["data_sha256"][:16],
                )
            )

    if errors:
        print("\nFAILURES:")
        for message in errors:
            print("  - " + message)
        print(
            f"\nRESULT: FAIL (fixtures {fixture_pass}/{len(fixture_entries)}, "
            f"fuzz {fuzz_pass}/{len(fuzz_entries)}, "
            f"roundtrip {write_pass}/{len(write_entries)})"
        )
        return 1

    print(
        f"\nRESULT: PASS (fixtures {fixture_pass}/{len(fixture_entries)}, "
        f"fuzz rejected {fuzz_pass}/{len(fuzz_entries)}, "
        f"roundtrip {write_pass}/{len(write_entries)}; "
        f"roundtrip files are byte-identical to the oracle encoder)"
    )
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        description="Independent RIFF/WAVE oracle for the MoonBit wav/ port."
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="verify expected.json, fixtures, fuzz corpus and roundtrip outputs",
    )
    parser.add_argument(
        "--quiet", action="store_true", help="only print the RESULT line"
    )
    parser.add_argument(
        "--dump", metavar="FILE", help="print parsed metadata/samples for one WAV"
    )
    args = parser.parse_args(argv)

    if args.dump:
        path = Path(args.dump)
        try:
            entry = parse_wav(path.read_bytes())
        except OracleError as exc:
            print(f"INVALID: {exc}", file=sys.stderr)
            return 1
        entry["file"] = path.name
        print(json.dumps(entry, indent=2))
        return 0

    if args.check:
        return check(quiet=args.quiet)

    doc = generate()
    print(
        "wrote %s: %d fixtures, %d fuzz files, %d write cases"
        % (
            EXPECTED_PATH.relative_to(ROOT),
            doc["fixture_count"],
            doc["fuzz_count"],
            doc["write_case_count"],
        )
    )
    print("fixtures:")
    for entry in doc["files"]:
        print(
            "  %-58s fmt=%-5d ch=%d rate=%-6d bits=%-2d container=%-2d frames=%-3d"
            % (
                entry["file"],
                entry["fmt_tag"],
                entry["channels"],
                entry["sample_rate"],
                entry["bits_per_sample"],
                entry["bytes_per_sample"],
                entry["frames"],
            )
        )
    print("fuzz corpus (all must be rejected):")
    for entry in doc["fuzz"]:
        print(
            "  %-58s %s"
            % (entry["file"], "rejected" if entry["oracle_rejects"] else "ACCEPTED?!")
        )
    if not all(entry["oracle_rejects"] for entry in doc["fuzz"]):
        print("ERROR: oracle accepted a fuzz corpus file", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
