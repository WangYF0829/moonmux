#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Optional external reconciliation for the two real Ogg samples (ffmpeg/ffprobe).

This is a *test-only* helper: ffmpeg/ffprobe are never runtime dependencies of
moonmux.  It looks for an already-installed ffmpeg/ffprobe (PATH, common
locations such as D:\\ffmpeg\\bin and D:\\tools\\ffmpeg, or an extraction under
tools/cache); it never downloads or installs anything.  If the tools are not
ready it records ``ffmpeg 未就绪，未做外部对账`` and exits with code 3.

For each real sample (``testdata/ogg/opus_sample.opus`` and
``testdata/ogg/vorbis_sample.ogg``) it runs:

  1. ffprobe -count_packets ... -of json     stream/format facts + packet count
  2. ffmpeg -c:a copy -f ogg <tmp>/remux.ogg  remux, then the independent
                                              oracle re-analyses the remux and
                                              compares page/packet counts and
                                              per-packet sha256 lists
  3. ffmpeg -f null -                         full decode to the null muxer

and writes the deterministic summary to ``testdata/ogg/external_reconciliation.json``
(no timestamps / elapsed times / temp paths).  Run
``tools/oracle/make_fixtures.py --external`` to refresh the manifest afterwards
(or use ``--external`` there directly).

Exit codes: 0 available and all samples confirmed; 1 mismatch; 3 not available;
2 usage/error.
"""

from __future__ import annotations

import argparse
import contextlib
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.dont_write_bytecode = True  # keep tools/oracle free of __pycache__ artifacts
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))
import ogg_oracle as ogg  # noqa: E402

OUT = ROOT / "testdata" / "ogg"
EXTERNAL = OUT / "external_reconciliation.json"
REAL_SAMPLES = ("opus_sample.opus", "vorbis_sample.ogg")

SEARCH_DIRS = [
    r"D:\ffmpeg\bin",
    r"D:\ffmpeg",
    r"D:\tools\ffmpeg\bin",
    r"D:\tools\ffmpeg",
    r"C:\ffmpeg\bin",
    r"C:\Program Files\ffmpeg\bin",
    r"C:\Program Files (x86)\ffmpeg\bin",
]
SEARCHED_NOTE = ["PATH (shutil.which)", "env FFMPEG_PATH / FFPROBE_PATH"] + SEARCH_DIRS + ["<workspace>/ffmpeg/bin", "<repo>/ffmpeg/bin", "<repo>/tools/cache/** (extracted archives)"]
TIMEOUT_SECONDS = 240
MAX_STDERR_CHARS = 600


def find_tool(name: str, root: Path = ROOT) -> str | None:
    """Locate an existing ``ffmpeg``/``ffprobe`` without downloading anything."""
    env_value = os.environ.get(name.upper() + "_PATH")
    if env_value:
        candidate = Path(env_value)
        if candidate.is_file():
            return str(candidate)
    found = shutil.which(name)
    if found:
        return found
    exe = name + (".exe" if os.name == "nt" else "")
    candidates: list[Path] = [Path(d) / exe for d in SEARCH_DIRS]
    # Portable installs kept next to the repo: <workspace>/ffmpeg/bin (the
    # layout the user installed on 2026-12-17) and <repo>/ffmpeg/bin.
    for extra in (root.parent / "ffmpeg" / "bin", root.parent / "ffmpeg", root / "ffmpeg" / "bin"):
        candidates.append(extra / exe)
    cache = root / "tools" / "cache"
    if cache.is_dir():
        try:
            candidates.extend(sorted(cache.rglob(exe)))
        except OSError:
            pass
    for candidate in candidates:
        if candidate.is_file():
            return str(candidate)
    return None


@contextlib.contextmanager
def _scratch_dir(prefix: str = "moonmux_ogg_ext_"):
    """Workspace scratch directory for ffmpeg's remux output.

    Python's ``tempfile.mkdtemp`` creates a 0o700 directory; under the DSH
    Windows sandbox such a directory cannot be listed/written afterwards
    (PermissionError [WinError 5] during cleanup). A normally-created directory
    under ``_build/`` inherits the workspace ACL and works. The path is removed
    afterwards on a best-effort basis and is replaced by ``<TMP>`` in the
    recorded command/stderr, so the JSON stays deterministic.
    """
    base = ROOT / "_build" / "tmp_oracle_ffmpeg"
    base.mkdir(parents=True, exist_ok=True)
    path = base / (prefix + str(os.getpid()))
    if path.exists():
        shutil.rmtree(path, ignore_errors=True)
    path.mkdir()
    try:
        yield str(path)
    finally:
        shutil.rmtree(path, ignore_errors=True)


def _run(argv: list[str], timeout: int = TIMEOUT_SECONDS) -> tuple[int, str, str]:
    try:
        proc = subprocess.run(argv, capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return -9, "", "timeout after %d seconds" % timeout
    except OSError as exc:
        return -1, "", "OSError: %s" % exc
    stdout = proc.stdout.decode("utf-8", errors="replace")
    stderr = proc.stderr.decode("utf-8", errors="replace")
    return proc.returncode, stdout, stderr


def _clean(text: str, temp_dir: str | None = None) -> str:
    text = text.replace("\r\n", "\n").replace("\r", "\n").strip()
    if temp_dir:
        text = text.replace(temp_dir, "<TMP>").replace(temp_dir.replace("\\", "/"), "<TMP>")
    if len(text) > MAX_STDERR_CHARS:
        text = text[:MAX_STDERR_CHARS] + "...(truncated)"
    return text


def _display_argv(argv: list[str], temp_dir: str | None = None) -> list[str]:
    shown = list(argv)
    if temp_dir:
        shown = [a.replace(temp_dir, "<TMP>").replace(temp_dir.replace("\\", "/"), "<TMP>") for a in shown]
    return shown


def _as_int(value: Any) -> int | None:
    try:
        return int(value)
    except (TypeError, ValueError):
        return None


def _check_sample(ffmpeg: str, ffprobe: str, path: Path, source_note: str) -> dict[str, Any]:
    report = ogg.analyze(path.read_bytes(), path.name)
    orig_packets = [p["sha256"] for s in report["streams"] for p in s["packets"]]
    orig_lengths = [p["length"] for s in report["streams"] for p in s["packets"]]
    sample: dict[str, Any] = {
        "source": source_note,
        "oracle": {
            "valid": report["valid"],
            "status": report["status"],
            "pages": report["pages_total"],
            "streams": report["streams_total"],
            "streams_complete": report["streams_complete"],
            "packets": report["packets_total"],
            "total_packet_bytes": report["total_packet_bytes"],
            "packet_sha256_lists_sha256": ogg.sha256_hex(("\n".join(orig_packets)).encode("ascii")),
            "error_codes": report["error_codes"],
            "warning_codes": report["warning_codes"],
        },
    }

    # 1. ffprobe stream/format facts + packet count.
    probe_argv = [
        ffprobe, "-v", "error", "-count_packets",
        "-show_entries",
        "format=format_name,duration,size,bit_rate:stream=index,codec_name,codec_type,channels,sample_rate,start_time,duration,nb_read_packets",
        "-of", "json", str(path),
    ]
    probe_rc, probe_out, probe_err = _run(probe_argv)
    probe: dict[str, Any] = {"returncode": probe_rc, "command": _display_argv(probe_argv), "stderr": _clean(probe_err)}
    try:
        parsed = json.loads(probe_out)
    except Exception:  # noqa: BLE001 - malformed ffprobe output is recorded, not fatal
        parsed = {}
        probe["stdout_non_json"] = probe_out[:400]
    fmt = parsed.get("format", {}) if isinstance(parsed, dict) else {}
    streams = parsed.get("streams", []) if isinstance(parsed, dict) else []
    audio = next((s for s in streams if s.get("codec_type") == "audio"), streams[0] if streams else {})
    probe.update({
        "format_name": fmt.get("format_name"),
        "duration": _as_float_or_text(fmt.get("duration")),
        "size": _as_int(fmt.get("size")),
        "bit_rate": _as_int(fmt.get("bit_rate")),
        "codec_name": audio.get("codec_name"),
        "codec_type": audio.get("codec_type"),
        "channels": _as_int(audio.get("channels")),
        "sample_rate": _as_int(audio.get("sample_rate")),
        "stream_start_time": _as_float_or_text(audio.get("start_time")),
        "stream_duration": _as_float_or_text(audio.get("duration")),
        "nb_read_packets": _as_int(audio.get("nb_read_packets")),
        "nb_streams": len(streams),
    })
    # ffprobe's nb_read_packets counts only audio packets: it excludes the codec
    # headers (2 for Opus: OpusHead + OpusTags; 3 for Vorbis: identification +
    # comment + setup). The oracle counts every Ogg packet. Account for that
    # documented ffmpeg behaviour instead of comparing raw counts.
    header_packets = {"opus": 2, "vorbis": 3}.get(probe["codec_name"] or "", 0)
    expected_audio_packets = report["packets_total"] - header_packets
    probe["header_packets_excluded_by_ffprobe"] = header_packets
    probe["expected_audio_packets"] = expected_audio_packets
    packet_count_matches = (
        header_packets > 0
        and probe["nb_read_packets"] is not None
        and probe["nb_read_packets"] == expected_audio_packets
    )
    probe_ok = probe_rc == 0 and "ogg" in (probe["format_name"] or "")
    sample["ffprobe"] = probe
    sample["probe_packet_count_matches_oracle"] = packet_count_matches

    # 2. Remux with stream copy and re-analyse the result with the oracle.
    with _scratch_dir() as td:
        tmp_ogg = Path(td) / "remux.ogg"
        remux_argv = [
            ffmpeg, "-v", "error", "-nostdin", "-y", "-i", str(path),
            "-map", "0:a:0", "-c:a", "copy", "-f", "ogg", str(tmp_ogg),
        ]
        remux_rc, _remux_out, remux_err = _run(remux_argv)
        remux: dict[str, Any] = {
            "returncode": remux_rc,
            "command": _display_argv(remux_argv, td),
            "stderr": _clean(remux_err, td),
        }
        remux_ok = False
        if remux_rc == 0 and tmp_ogg.is_file():
            remux_data = tmp_ogg.read_bytes()
            remux_report = ogg.analyze(remux_data, "remux.ogg")
            remux_packets = [p["sha256"] for s in remux_report["streams"] for p in s["packets"]]
            remux_lengths = [p["length"] for s in remux_report["streams"] for p in s["packets"]]
            # ffmpeg regenerates the comment header on remux (vendor becomes its
            # own Lavf version; OpusTags/VorbisComment are rewritten), so packet
            # index 1 normally differs. Every other packet must be identical.
            differing = [i for i, (a, b) in enumerate(zip(remux_packets, orig_packets)) if a != b]
            only_comment_header_differs = (
                len(remux_packets) == len(orig_packets) and differing == [1]
            )
            remux.update({
                "bytes": len(remux_data),
                "valid": remux_report["valid"],
                "status": remux_report["status"],
                "pages": remux_report["pages_total"],
                "streams": remux_report["streams_total"],
                "packets": remux_report["packets_total"],
                "packet_count_matches_oracle": remux_report["packets_total"] == report["packets_total"],
                "packet_sha256_lists_equal": remux_packets == orig_packets,
                "packet_length_lists_equal": remux_lengths == orig_lengths,
                "differing_packet_indices": differing,
                "only_comment_header_differs": only_comment_header_differs,
                "error_codes": remux_report["error_codes"],
                "warning_codes": remux_report["warning_codes"],
            })
            remux_ok = (
                remux_report["valid"]
                and remux_report["streams_total"] == report["streams_total"]
                and remux_report["packets_total"] == report["packets_total"]
                and (remux_packets == orig_packets or only_comment_header_differs)
            )
        else:
            remux["error"] = "ffmpeg remux produced no output file"
        sample["remux"] = remux

        # 3. Full decode to the null muxer (proves the demuxed packets decode).
        decode_argv = [
            ffmpeg, "-v", "error", "-nostdin", "-i", str(path),
            "-map", "0:a:0", "-f", "null", "-",
        ]
        decode_rc, _decode_out, decode_err = _run(decode_argv)
        sample["decode"] = {
            "returncode": decode_rc,
            "command": _display_argv(decode_argv),
            "stderr": _clean(decode_err),
            "ok": decode_rc == 0,
        }
        decode_ok = decode_rc == 0

    confirmed = bool(probe_ok and packet_count_matches and remux_ok and decode_ok)
    sample["confirmed"] = confirmed
    sample["status"] = "confirmed" if confirmed else "mismatch"
    sample["summary"] = (
        "ffprobe codec=%s channels=%s rate=%s audio_packets=%s (oracle %d total - %d headers = %d audio, match=%s); "
        "remux valid=%s packets=%s sha_equal=%s comment_header_only_diff=%s; decode rc=%d"
        % (
            probe["codec_name"], probe["channels"], probe["sample_rate"], probe["nb_read_packets"],
            report["packets_total"], probe["header_packets_excluded_by_ffprobe"], expected_audio_packets,
            packet_count_matches,
            remux.get("valid"), remux.get("packets"), remux.get("packet_sha256_lists_equal"),
            remux.get("only_comment_header_differs"), decode_rc,
        )
    )
    return sample


def _as_float_or_text(value: Any) -> Any:
    if value is None:
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return value


def run_external_check(root: Path = ROOT, write: bool = True) -> dict[str, Any]:
    """Run ffprobe/ffmpeg reconciliation and (optionally) write the JSON result."""
    out_dir = root / "testdata" / "ogg"
    ext_path = out_dir / "external_reconciliation.json"
    ffmpeg = find_tool("ffmpeg", root)
    ffprobe = find_tool("ffprobe", root)

    if not ffmpeg or not ffprobe:
        missing = [n for n, p in (("ffmpeg", ffmpeg), ("ffprobe", ffprobe)) if not p]
        result: dict[str, Any] = {
            "available": False,
            "status": "not_available",
            "note": "ffmpeg 未就绪，未做外部对账",
            "missing": missing,
            "searched": SEARCHED_NOTE,
            "samples": {},
        }
        if write:
            out_dir.mkdir(parents=True, exist_ok=True)
            ext_path.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8", newline="\n")
        return result

    version_rc, version_out, _version_err = _run([ffmpeg, "-version"], timeout=30)
    version_line = version_out.splitlines()[0].strip() if version_rc == 0 and version_out.splitlines() else "unknown"
    samples: dict[str, Any] = {}
    for name in REAL_SAMPLES:
        path = out_dir / name
        backup = root.parent / "moonmux_backup" / "testdata" / name
        if path.is_file():
            sample = _check_sample(ffmpeg, ffprobe, path, "testdata/ogg/%s (copied from moonmux_backup/testdata, byte-identical)" % name)
            # Guard: the fixture copy must still be byte-identical to the backup sample.
            if backup.is_file():
                sample["byte_identical_to_backup_source"] = backup.read_bytes() == path.read_bytes()
            samples[name] = sample
        elif backup.is_file():
            sample = _check_sample(ffmpeg, ffprobe, backup, "moonmux_backup/testdata/%s (fixture copy missing)" % name)
            sample["fixture_copy_present"] = False
            samples[name] = sample
        else:
            samples[name] = {"status": "missing", "confirmed": False, "summary": "sample not found: %s" % path}

    all_confirmed = all(s.get("confirmed") for s in samples.values()) and len(samples) == len(REAL_SAMPLES)
    result = {
        "available": True,
        "status": "confirmed" if all_confirmed else "mismatch",
        "note": (
            "ffprobe/ffmpeg 对账通过（ffprobe 的 nb_read_packets 只数音频包，不含 Opus/Vorbis 头包；"
            "ffmpeg remux 会重写注释头 packet，其余包逐字节一致；全量解码通过）"
            if all_confirmed
            else "ffmpeg/ffprobe 可用但存在不一致，详见 samples"
        ),
        "ffmpeg": ffmpeg,
        "ffprobe": ffprobe,
        "ffmpeg_version": version_line,
        "searched": SEARCHED_NOTE,
        "samples": samples,
    }
    if write:
        out_dir.mkdir(parents=True, exist_ok=True)
        ext_path.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8", newline="\n")
    return result


def main(argv: list[str] | None = None) -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[attr-defined]
        sys.stderr.reconfigure(encoding="utf-8", newline="\n")  # type: ignore[attr-defined]
    except Exception:  # pragma: no cover
        pass
    parser = argparse.ArgumentParser(
        description="Optional ffmpeg/ffprobe reconciliation for the real Ogg samples (never downloads/installs tools).",
        epilog="Exit codes: 0 confirmed; 1 mismatch; 3 ffmpeg/ffprobe not available; 2 usage/error.",
    )
    parser.add_argument("--json", action="store_true", help="print the reconciliation JSON instead of the text summary")
    parser.add_argument("--no-write", action="store_true", help="do not write testdata/ogg/external_reconciliation.json")
    args = parser.parse_args(argv)

    result = run_external_check(ROOT, write=not args.no_write)
    if args.json:
        sys.stdout.write(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    else:
        if not result.get("available"):
            print("ffmpeg 未就绪，未做外部对账 (missing: %s)" % ", ".join(result.get("missing", [])))
            print("searched: " + "; ".join(result.get("searched", [])))
        else:
            print("ffmpeg: %s (%s)" % (result["ffmpeg"], result.get("ffmpeg_version")))
            print("ffprobe: %s" % result["ffprobe"])
            for name, sample in sorted(result.get("samples", {}).items()):
                print("- %s: status=%s confirmed=%s" % (name, sample.get("status"), sample.get("confirmed")))
                print("  summary: %s" % sample.get("summary"))
                probe = sample.get("ffprobe", {})
                if probe:
                    print("  ffprobe command: %s" % " ".join(probe.get("command", [])))
                    print("  ffprobe: format=%s codec=%s channels=%s rate=%s nb_read_packets=%s stderr=%r" % (
                        probe.get("format_name"), probe.get("codec_name"), probe.get("channels"),
                        probe.get("sample_rate"), probe.get("nb_read_packets"), probe.get("stderr", "")))
                remux = sample.get("remux", {})
                if remux:
                    print("  remux command: %s" % " ".join(remux.get("command", [])))
                    print("  remux: rc=%s valid=%s pages=%s packets=%s packets_identical=%s stderr=%r" % (
                        remux.get("returncode"), remux.get("valid"), remux.get("pages"), remux.get("packets"),
                        remux.get("packet_sha256_lists_equal"), remux.get("stderr", "")))
                dec = sample.get("decode", {})
                if dec:
                    print("  decode command: %s" % " ".join(dec.get("command", [])))
                    print("  decode: rc=%s stderr=%r" % (dec.get("returncode"), dec.get("stderr", "")))
            print("external status: %s%s" % (result["status"], " — " + result.get("note", "") if result.get("note") else ""))

    if not result.get("available"):
        return 3
    return 0 if result.get("status") == "confirmed" else 1


if __name__ == "__main__":
    sys.exit(main())
