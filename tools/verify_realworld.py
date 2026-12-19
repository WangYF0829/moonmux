#!/usr/bin/env python3
"""真实工程素材补充验证（M8，中文报告对应的脚本）。

与 `verify_acceptance.py` 的合成正弦 fixture 不同，这里用本机**真实录像/声音**
做端到端验证（仅测试用，不进入仓库）：

  * 真实视频：桌面 `dataset/vedio/*.mp4`（H.264 + AAC，含非静音语音/音乐）
      - 从视频抽取真实音频，用 ffmpeg/libopus 编成 CELT mono 60 ms Ogg；
      - 用 ffmpeg/libvorbis 编成 stereo 44.1 kHz Ogg；
      - 用 ffmpeg 编成 audio-only AAC MP4，验证非 Opus MP4 的 info / to-ogg 行为；
      - 直接对真实 H.264+AAC 视频跑 info / to-ogg：当前不支持视频轨，应“明确失败”，
        记录为已知能力边界，而不是静默错误。
  * 真实系统声音：C:\\Windows\\Media\\*.wav（PCM 16-bit stereo），验证 WAV info。

用法：
  D:\\Miniconda\\python.exe tools/verify_realworld.py [--video-dir DIR] [--wav-dir DIR] [--log FILE]
素材路径默认自动探测（<workspace>/dataset/vedio 与 C:\\Windows\\Media），也可用
环境变量 MOONMUX_REALWORLD_VIDEO_DIR / MOONMUX_REALWORLD_WAV_DIR 或上面的参数覆盖。
素材判定统一由 discover_materials() 提供：至少 2 个真实 mp4 且至少 1 个系统 WAV；
缺失/目录为空时脚本打印 SKIP 原因并以 exit 2 退出（不伪造结果）。

V4：真实 Vorbis 的 PCM 断言不再只是打印 max/mean：检查实际输出 WAV 的
channels/rate/bits 与帧数，并设宽但非空阈值 max<=2048、mean<=100（观测
1273/51.7）；Opus 分支沿用 max<=4、mean<=1.0 与 header 断言。

V8：remux 后的 MP4 不只检查 ffmpeg 解码 bool：解码 n>0、WAV header，并与
ffmpeg 自己对同一源 `-c:a copy -f mp4` 的参考 m4a 解码结果比较帧数与 PCM
（M7：ffmpeg 解 Opus-in-MP4 含 padding，60ms 实测 5448 帧 vs Ogg 内容 2880 帧，
ffmpeg 自己生成的 m4a 同为 5448 帧；故不拿 Ogg 内容帧数作 MP4 解码帧数断言）。

V9：结束时校验实际命令/断言数等于 EXPECTED_COMMANDS / EXPECTED_CHECKS
（按实际 WAV 数量缩放；完整素材集为 2 视频 + 3 WAV 的基准）。

V10：WAV oracle 的 fuzz 6/6 属于 Python oracle 解析器；MoonBit WAV 解析器另有
no-panic 测试（wav/wav_errors_test.mbt），与本脚本的真实素材检查不是同一层。
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import struct
import subprocess
import sys
import time
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import verify_acceptance as va  # noqa: E402

MEDIA = ROOT / "testdata" / "media"
WORK = ROOT / "_build" / "scratch" / "realworld_audit"
LOG = ROOT / "verification" / "logs" / "realworld-audit.txt"

DEFAULT_VIDEO_DIR = Path(os.environ.get("MOONMUX_REALWORLD_VIDEO_DIR") or (ROOT.parent.parent / "dataset" / "vedio"))
DEFAULT_WAV_DIR = Path(os.environ.get("MOONMUX_REALWORLD_WAV_DIR") or r"C:\Windows\Media")
# 两条真实视频（有非静音音轨）：10.688 s 与 3.794 s。若目录下不存在则尝试自动挑选。
PREFERRED_VIDEOS = [
    "1ec81a32039e94ae929c982473c7e441.mp4",  # 10.688 s, H.264 + AAC
    "dd617723ecc91a3c18ee5b458885da84.mp4",  # 3.794 s, AAC + H.264
]
WAV_NAMES = ["chimes.wav", "notify.wav", "Alarm01.wav"]

# V9: full material set = 2 videos + 3 system WAVs.  The WAV section adds
# PER_WAV_* per available WAV; verify_all.py scales by the same factor.
EXPECTED_COMMANDS = 62
EXPECTED_CHECKS = 84
PER_WAV_COMMANDS = 1
PER_WAV_CHECKS = 2

lines: list[str] = []


def emit(msg: str = "") -> None:
    lines.append(msg)
    print(msg)


def rel(p: Path) -> str:
    try:
        return str(p.relative_to(ROOT))
    except Exception:
        return str(p)


def run(args: list[str], timeout: int = 600) -> subprocess.CompletedProcess:
    return va.run(args, timeout=timeout)


def ffmpeg_encode(ffmpeg: str, src: Path, dst: Path, codec_args: list[str]) -> bool:
    p = run([ffmpeg, "-v", "error", "-nostdin", "-y", "-i", str(src), "-vn", *codec_args, str(dst)])
    return p.returncode == 0


def ffmpeg_decode_to_wav(ffmpeg: str, src: Path, dst: Path) -> bool:
    return va.ffmpeg_decode(ffmpeg, src, dst)


def discover_materials(video_dir: Path | None = None, wav_dir: Path | None = None) -> tuple[list[Path], list[Path], str | None]:
    """Single source of truth for realworld material detection (N5).

    Returns (videos, wavs, skip_reason).  Both verify_realworld.py and
    verify_all.py call this so an empty/missing directory is always a SKIP
    (never a FAIL caused by a detection mismatch).  Two videos are needed
    because the Opus and Vorbis encodes use videos[0] and videos[1].
    """
    video_dir = Path(video_dir) if video_dir is not None else DEFAULT_VIDEO_DIR
    wav_dir = Path(wav_dir) if wav_dir is not None else DEFAULT_WAV_DIR
    videos: list[Path] = [video_dir / n for n in PREFERRED_VIDEOS if (video_dir / n).is_file()]
    if len(videos) < 2 and video_dir.is_dir():
        for p in sorted(video_dir.glob("*.mp4")):
            if p.is_file() and p not in videos:
                videos.append(p)
            if len(videos) >= 2:
                break
    videos = videos[:2]
    wavs = [wav_dir / n for n in WAV_NAMES if (wav_dir / n).is_file()]
    if len(videos) < 2:
        if not videos:
            return videos, wavs, f"no real videos (*.mp4) found in {video_dir}"
        return videos, wavs, f"need at least 2 real videos in {video_dir}, found {len(videos)}"
    if not wavs:
        return videos, wavs, f"no system WAV ({', '.join(WAV_NAMES)}) found in {wav_dir}"
    return videos, wavs, None


def compare_pcm(ours: Path, ref: Path) -> tuple[int, int, float, float, int, int]:
    n1, c1, sw1, r1, d1 = va.read_wav(ours)
    n2, c2, sw2, r2, d2 = va.read_wav(ref)
    if n1 != n2 or c1 != c2 or sw1 != sw2 or r1 != r2:
        return (n1, n2, -1.0, -1.0, 0, 0)
    if sw1 != 2:
        return (n1, n2, 0.0, 0.0, 1, 1)
    a = struct.unpack("<%dh" % (n1 * c1), d1)
    b = struct.unpack("<%dh" % (n2 * c2), d2)
    diffs = [abs(x - y) for x, y in zip(a, b)]
    if not diffs:
        return (n1, n2, 0.0, 0.0, 0, 0)
    return (n1, n2, float(max(diffs)), sum(diffs) / max(1, len(diffs)), sum(1 for x in a if x != 0), max(abs(x) for x in a))


def oracle_check(path: Path) -> None:
    p = run([sys.executable, str(va.ORACLE), "--check", str(path)])
    va.check(p.returncode == 0, f"oracle rejects {path.name}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", default=None)
    ap.add_argument("--video-dir", default=str(DEFAULT_VIDEO_DIR))
    ap.add_argument("--wav-dir", default=str(DEFAULT_WAV_DIR))
    ap.add_argument("--log", default=str(LOG), help="log output path (default: verification/logs/realworld-audit.txt; use a scratch path when testing synthetic material so the historical log is not overwritten)")
    args = ap.parse_args()
    log_path = Path(args.log)
    exe = args.exe or next((str(p) for p in va.EXE_CANDIDATES if p.exists()), None)
    ffmpeg = va.find_tool("FFMPEG_PATH", "ffmpeg", va.FFMPEG_CANDIDATES)
    ffprobe = va.find_tool("FFPROBE_PATH", "ffprobe", va.FFPROBE_CANDIDATES)
    if not exe or not ffmpeg or not ffprobe:
        print("missing exe/ffmpeg/ffprobe", file=sys.stderr)
        return 2
    video_dir = Path(args.video_dir)
    wav_dir = Path(args.wav_dir)
    videos, wavs, skip_reason = discover_materials(video_dir, wav_dir)
    if skip_reason:
        print(f"SKIP: realworld materials unavailable ({skip_reason}); nothing verified", file=sys.stderr)
        print("RESULT: SKIP (realworld skipped — 真实素材缺失或目录为空，未执行真实素材验证)", file=sys.stderr)
        return 2
    if WORK.exists():
        shutil.rmtree(WORK)
    WORK.mkdir(parents=True)
    started = time.time()
    emit("M8 真实工程素材补充验证（真实录像音轨 + Windows 系统声音）")
    emit(f"exe: {va.shown(exe)}")
    emit(f"ffmpeg: {va.shown(ffmpeg)}")
    # Only basenames are logged; full local paths are never written to the repo.
    emit(f"videos: {[v.name for v in videos]}")
    emit(f"wavs: {[w.name for w in wavs]}")
    emit("")

    # ---------------------------------------------------------- real videos probes
    emit("== 0. 真实视频直接输入（H.264 + AAC）：当前范围只支持音频轨，应明确失败 ==")
    video_probe: dict[str, dict] = {}
    for v in videos:
        pj = va.ffprobe_json(ffprobe, v, ["-show_entries", "format=duration,size:stream=index,codec_type,codec_name,channels,sample_rate,width,height"])
        va.check(pj is not None, f"ffprobe cannot read real video {v.name}")
        if pj:
            video_probe[v.name] = pj
            kinds = [(s.get("codec_type"), s.get("codec_name")) for s in pj["streams"]]
            emit(f"  - {v.name}: ffprobe streams={kinds} duration={pj['format']['duration']}s")
        p = va.run([exe, "info", str(v), "--json"])
        va.check(p.returncode == 1, f"real video {v.name}: info should exit 1 (unsupported video track), got {p.returncode}")
        va.check("audio track" in p.stderr or "handler=vide" in p.stderr, f"real video {v.name}: info error not clear: {p.stderr[:120]}")
        p2 = va.run([exe, "to-ogg", str(v), str(WORK / "video_no.ogg")])
        va.check(p2.returncode == 1 and not (WORK / "video_no.ogg").exists(), f"real video {v.name}: to-ogg should fail cleanly without output")
        emit("    我们的 info / to-ogg：exit 1，未支持视频轨（明确报错；不会输出假文件）")
    emit("")

    # ------------------------------------------------------- encode real audio Ogg
    emit("== 1. 从真实视频音轨编码出真实内容素材（libopus / libvorbis / AAC） ==")
    opus_src = WORK / "real_opus_60ms_mono.ogg"
    vorbis_src = WORK / "real_vorbis_stereo.ogg"
    aac_src = WORK / "real_aac.m4a"
    va.check(ffmpeg_encode(ffmpeg, videos[0], opus_src, ["-ac", "1", "-ar", "48000", "-c:a", "libopus", "-b:a", "96k", "-application", "audio", "-frame_duration", "60", "-f", "ogg"]),
             "encode real opus failed")
    va.check(ffmpeg_encode(ffmpeg, videos[1], vorbis_src, ["-ac", "2", "-ar", "44100", "-c:a", "libvorbis", "-q:a", "4", "-f", "ogg"]),
             "encode real vorbis failed")
    va.check(ffmpeg_encode(ffmpeg, videos[1], aac_src, ["-c:a", "aac", "-b:a", "128k"]), "encode real aac failed")
    emit(f"  - Opus CELT mono 60 ms ← {videos[0].name}: {opus_src.stat().st_size} B")
    emit(f"  - Vorbis stereo 44.1 kHz ← {videos[1].name}: {vorbis_src.stat().st_size} B")
    emit(f"  - AAC audio-only MP4 ← {videos[1].name}: {aac_src.stat().st_size} B")
    emit("")

    # ------------------------------------------------------------- real audio WAV
    emit("== 2. 真实系统声音 WAV（Windows Media）info 对账 ==")
    for w in wavs:
        wf = wave.open(str(w), "rb")
        n, c, sr, sw = wf.getnframes(), wf.getnchannels(), wf.getframerate(), wf.getsampwidth()
        raw = wf.readframes(n)
        wf.close()
        peak = max(abs(x) for x in struct.unpack("<%dh" % (len(raw) // 2), raw)) if sw == 2 else -1
        rc, ij, p = va.jrun(exe, ["info", str(w), "--json"])
        va.check(rc == 0 and ij is not None and ij.get("container") == "wav", f"real wav {w.name}: info failed rc={rc}")
        if ij:
            va.check(ij["channels"] == c and ij["frames"] == n and ij["sample_rate"] == sr and ij["bits_per_sample"] == sw * 8,
                     f"real wav {w.name}: info mismatch {ij}")
            emit(f"  - {w.name}: {n} frames / {c}ch / {sr} Hz / {sw*8}-bit，peak={peak}（非静音）；info 与 Python wave 一致")
    emit("")

    # ------------------------------------------------------------- real Opus path
    emit("== 3. 真实语音/音乐音轨 → Opus CELT mono 60 ms：全链路 ==")
    expected = va.oracle_report(opus_src)
    opus_packets = len([p for s in expected["streams"] for p in s["packets"]])
    n_audio = opus_packets - 2
    rc, info, p = va.jrun(exe, ["info", str(opus_src), "--json"])
    va.check(rc == 0 and info and info["streams"][0]["packets"] == opus_packets, "real opus: info packets")
    # 参考帧数来自 ffmpeg 直接解码
    ref_opus = WORK / "ref_opus.wav"
    va.check(ffmpeg_decode_to_wav(ffmpeg, opus_src, ref_opus), "real opus: ffmpeg decode failed")
    ref_n, ref_c, ref_sw, ref_rate, _ = va.read_wav(ref_opus)
    va.check(ref_n > 0 and ref_c == 1 and ref_sw == 2 and ref_rate == 48000,
             f"real opus: ffmpeg reference decode header/frames unexpected ({ref_n},{ref_c},{ref_sw},{ref_rate})")
    info_ms = info["streams"][0]["duration_ms"]
    va.check(abs(info_ms - round(ref_n * 1000 / 48000)) <= 2, f"real opus: info duration {info_ms} vs frames {ref_n}")
    emit(f"  - 源：{opus_src.stat().st_size} B, pages={expected['pages_total']}, packets={opus_packets}（音频 {n_audio}）")
    emit(f"  - info：{info_ms} ms；ffmpeg 解码 {ref_n} 帧（{ref_n/48000:.3f} s）")
    rc, vj, _ = va.jrun(exe, ["verify", str(opus_src), "--json"])
    va.check(rc == 0 and vj and vj.get("ok"), "real opus: verify")
    rc, dj, _ = va.jrun(exe, ["dump", str(opus_src), "--json"])
    va.check(rc == 0 and dj and len(dj["pages"]) == expected["pages_total"], "real opus: dump")
    p = va.run([exe, "tags", str(opus_src)])
    va.check(p.returncode == 0 and "vendor:" in p.stdout, "real opus: tags")
    dmx = WORK / "opus_demux"
    va.check(va.run([exe, "demux", str(opus_src), str(dmx)]).returncode == 0, "real opus: demux")
    muxed = WORK / "opus_muxed.ogg"
    va.check(va.run([exe, "mux", str(dmx), str(muxed)]).returncode == 0, "real opus: mux")
    if muxed.exists():
        oracle_check(muxed)
        va.check(va.packet_shas(va.oracle_report(muxed)) == va.packet_shas(expected), "real opus: demux/mux changed packets")
    # remux -> MP4
    m4a = WORK / "opus.m4a"
    p = va.run([exe, "remux", str(opus_src), str(m4a)])
    va.check(p.returncode == 0 and m4a.exists(), "real opus: remux")
    rc, mj, _ = va.jrun(exe, ["info", str(m4a), "--json"])
    if mj and mj.get("tracks"):
        t = mj["tracks"][0]
        va.check(t["codec"] == "Opus" and t["samples"] == n_audio, "real opus: mp4 samples")
        va.check(t["content_samples"] == ref_n, f"real opus: mp4 content_samples {t['content_samples']} != ffmpeg frames {ref_n}")
        va.check(abs(t["duration_ms"] - info_ms) <= 2, "real opus: mp4 duration")
    pj = va.ffprobe_json(ffprobe, m4a, ["-show_entries", "format=duration,format_name:stream=codec_name,channels,sample_rate,nb_frames"])
    va.check(pj is not None, "real opus: ffprobe rejects remuxed MP4")
    if pj:
        st = pj["streams"][0]
        va.check(st["codec_name"] == "opus" and int(st["channels"]) == 1 and int(st["sample_rate"]) == 48000, "real opus: ffprobe stream")
        va.check(st.get("nb_frames") == str(n_audio), f"real opus: ffprobe nb_frames {st.get('nb_frames')} != {n_audio}")
        va.check(abs(float(pj["format"]["duration"]) * 1000 - ref_n * 1000 / 48000) <= 3, "real opus: ffprobe duration")
        emit(f"  - remux：{m4a.stat().st_size} B；ffprobe duration={pj['format']['duration']}s, nb_frames={st.get('nb_frames')}；ffmpeg 可解码")
    m4a_dec = WORK / "m4a_dec.wav"
    if va.check(ffmpeg_decode_to_wav(ffmpeg, m4a, m4a_dec), "real opus: ffmpeg decode MP4"):
        dn, dc, dsw, drate, _ = va.read_wav(m4a_dec)
        va.check(dn > 0, "real opus: ffmpeg decode of MP4 produced zero frames")
        va.check(dc == 1 and dsw == 2 and drate == 48000,
                 f"real opus: ffmpeg MP4 decode header {dc}ch/{dsw * 8}bit/{drate}Hz")
        # V8 / M7: compare decoder-for-decoder with ffmpeg's own MP4 reference
        # (padding in the decoded PCM is legitimate; 60 ms -> 5448 frames).
        ref_m4a = WORK / "ffref.m4a"
        ref_m4a_dec = WORK / "ffref_dec.wav"
        if va.check(va.ffmpeg_m4a_reference(ffmpeg, opus_src, ref_m4a)
                    and ffmpeg_decode_to_wav(ffmpeg, ref_m4a, ref_m4a_dec),
                    "real opus: ffmpeg MP4 reference (copy remux + decode) failed"):
            rn, rc_, rsw, rrate, _ = va.read_wav(ref_m4a_dec)
            va.check(dn == rn,
                     f"real opus: ffmpeg decoded our MP4 to {dn} frames vs ffmpeg's own MP4 reference {rn} "
                     f"(M7 padding; Ogg content={ref_n})")
            va.check(dn >= ref_n and rn >= ref_n,
                     f"real opus: MP4 decode {dn}/{rn} frames truncated below Ogg content {ref_n}")
            ncmp = min(dn, rn)
            da = struct.unpack("<%dh" % (ncmp * dc), va.read_wav(m4a_dec)[4][: ncmp * dc * 2])
            db = struct.unpack("<%dh" % (ncmp * rc_), va.read_wav(ref_m4a_dec)[4][: ncmp * rc_ * 2])
            ddiffs = [abs(x - y) for x, y in zip(da, db)]
            dmx = float(max(ddiffs)) if ddiffs else 0.0
            dmean = (sum(ddiffs) / len(ddiffs)) if ddiffs else 0.0
            va.check(dmx <= 4 and dmean <= 1.0,
                     f"real opus: MP4 PCM vs ffmpeg MP4 reference max={dmx:g} mean={dmean:.3f} (limits 4/1.0)")
            emit(f"  - remux MP4 ffmpeg 解码：{dn} 帧（ffmpeg 自身 m4a 参考 {rn} 帧；Ogg 内容 {ref_n} 帧，M7 padding 口径）；PCM 对参考 max_diff={dmx:g} LSB，mean_diff={dmean:.3f} LSB")
    back = WORK / "opus_back.ogg"
    p = va.run([exe, "to-ogg", str(m4a), str(back)])
    va.check(p.returncode == 0 and back.exists(), "real opus: to-ogg")
    if back.exists():
        oracle_check(back)
        got = va.packet_shas(va.oracle_report(back))
        orig = va.packet_shas(expected)
        va.check(got[:1] == orig[:1] and got[2:] == orig[2:], "real opus: to-ogg head/audio packets changed")
    # to-wav
    wav16 = WORK / "opus16.wav"
    t0 = time.time()
    p = va.run([exe, "to-wav", str(opus_src), str(wav16)])
    dec_seconds = time.time() - t0
    va.check(p.returncode == 0 and wav16.exists(), "real opus: to-wav")
    n1, n2, mx, mean, nonzero, peak = compare_pcm(wav16, ref_opus)
    va.check(n1 == n2 == ref_n, f"real opus: to-wav frames {n1}/{n2} vs ref {ref_n}")
    va.check(mx <= 4 and mean <= 1.0, f"real opus: PCM max={mx} mean={mean}")
    c1, sw1, r1 = va.read_wav(wav16)[1:4]
    va.check(c1 == 1 and sw1 == 2 and r1 == 48000, "real opus: wav header")
    emit(f"  - to-wav 16-bit：{n1} 帧；对 ffmpeg：max_diff={mx} LSB，mean_diff={mean:.3f} LSB；峰值={peak}（非静音）；耗时 {dec_seconds:.2f}s")
    wav24 = WORK / "opus24.wav"
    p = va.run([exe, "to-wav", str(opus_src), str(wav24), "24"])
    va.check(p.returncode == 0 and wav24.exists() and va.read_wav(wav24)[0] == ref_n, "real opus: to-wav 24-bit frames")
    if wav24.exists():
        n24, c24, sw24, r24, _ = va.read_wav(wav24)
        va.check(c24 == 1 and sw24 == 3 and r24 == 48000,
                 f"real opus: to-wav 24-bit header {c24}ch/{sw24 * 8}bit/{r24}Hz")
    # tag / seek / chop / extract / split / cat
    tagged = WORK / "opus_tagged.ogg"
    p = va.run([exe, "tag", str(opus_src), str(tagged), "TITLE=真实录音", "COMMENT=from real video"])
    va.check(p.returncode == 0 and tagged.exists(), "real opus: tag")
    if tagged.exists():
        oracle_check(tagged)
        va.check("TITLE=真实录音" in va.run([exe, "tags", str(tagged)]).stdout, "real opus: tag not visible")
        o = va.packet_shas(expected)
        g = va.packet_shas(va.oracle_report(tagged))
        va.check(o[0] == g[0] and o[2:] == g[2:], "real opus: tag changed audio packets")
        deleted = WORK / "opus_tagged_del.ogg"
        va.check(va.run([exe, "tag", str(tagged), str(deleted), "TITLE="]).returncode == 0, "real opus: tag delete")
        if deleted.exists():
            oracle_check(deleted)
            va.check("TITLE=" not in va.run([exe, "tags", str(deleted)]).stdout, "real opus: tag delete failed")
    p = va.run([exe, "seek", str(opus_src), "5000"])
    va.check(p.returncode == 0 and "time_ms=" in p.stdout, "real opus: seek")
    emit(f"  - seek 5000 ms：{p.stdout.strip()}")
    chop = WORK / "opus_chop.ogg"
    p = va.run([exe, "chop", str(opus_src), str(chop), "2000", "4000"])
    va.check(p.returncode == 0 and chop.exists(), "real opus: chop")
    if chop.exists():
        oracle_check(chop)
        va.check(ffmpeg_decode_to_wav(ffmpeg, chop, WORK / "chop_dec.wav"), "real opus: ffmpeg decode chop")
        pj = va.ffprobe_json(ffprobe, chop, ["-show_entries", "format=duration"])
        if pj:
            emit(f"  - chop 2000..4000 ms：{chop.stat().st_size} B，verify OK，ffmpeg 可解码，ffprobe duration≈{pj['format']['duration']}s（页精度）")
    ex1 = WORK / "extract1.ogg"
    va.check(va.run([exe, "extract", str(opus_src), "1", str(ex1)]).returncode == 0 and ex1.exists() and ex1.read_bytes() == opus_src.read_bytes(), "real opus: extract single != input")
    spd = WORK / "split_single"
    va.check(va.run([exe, "split", str(opus_src), str(spd)]).returncode == 0 and (spd / "part1.ogg").exists() and (spd / "part1.ogg").read_bytes() == opus_src.read_bytes(), "real opus: split single != input")
    cat1 = WORK / "cat_real_plus_60ms.ogg"
    va.check(va.run([exe, "cat", str(opus_src), str(MEDIA / "opus_60ms_celt_mono.ogg"), str(cat1)]).returncode == 0 and cat1.exists(), "real opus: cat")
    if cat1.exists():
        oracle_check(cat1)
    emit("  - tag 增/删、seek、chop、extract/split（单流逐字节）、cat：全部通过 oracle/ffmpeg/verify")
    emit("")

    # ----------------------------------------------------------- real Vorbis path
    emit("== 4. 真实音轨 → Vorbis stereo 44.1 kHz：to-wav（独立解码器差异如实记录） ==")
    vexp = va.oracle_report(vorbis_src)
    vp = len([p for s in vexp["streams"] for p in s["packets"]])
    rc, vinfo, _ = va.jrun(exe, ["info", str(vorbis_src), "--json"])
    va.check(rc == 0 and vinfo and vinfo["streams"][0]["packets"] == vp, "real vorbis: info packets")
    va.check(va.jrun(exe, ["verify", str(vorbis_src), "--json"])[2].returncode == 0, "real vorbis: verify")
    va.check(va.jrun(exe, ["dump", str(vorbis_src), "--json"])[2].returncode == 0, "real vorbis: dump")
    va.check(va.run([exe, "tags", str(vorbis_src)]).returncode == 0, "real vorbis: tags")
    vd = WORK / "vorbis_demux"
    va.check(va.run([exe, "demux", str(vorbis_src), str(vd)]).returncode == 0, "real vorbis: demux")
    vmux = WORK / "vorbis_muxed.ogg"
    va.check(va.run([exe, "mux", str(vd), str(vmux)]).returncode == 0, "real vorbis: mux")
    if vmux.exists():
        oracle_check(vmux)
        va.check(va.packet_shas(va.oracle_report(vmux)) == va.packet_shas(vexp), "real vorbis: demux/mux changed packets")
    ref_vorbis = WORK / "ref_vorbis.wav"
    va.check(ffmpeg_decode_to_wav(ffmpeg, vorbis_src, ref_vorbis), "real vorbis: ffmpeg decode failed")
    vn, vc, vsw, vrate, _ = va.read_wav(ref_vorbis)
    va.check(vn > 0 and vc == 2 and vsw == 2 and vrate == 44100,
             f"real vorbis: ffmpeg reference decode header/frames unexpected ({vn},{vc},{vsw},{vrate})")
    vwav = WORK / "vorbis16.wav"
    t0 = time.time()
    p = va.run([exe, "to-wav", str(vorbis_src), str(vwav)], timeout=900)
    vdec_seconds = time.time() - t0
    va.check(p.returncode == 0 and vwav.exists(), f"real vorbis: to-wav failed rc={p.returncode}")
    if vwav.exists():
        vn1, vc1, vsw1, vrate1, _ = va.read_wav(vwav)
        n1, n2, mx, mean, nonzero, peak = compare_pcm(vwav, ref_vorbis)
        # V4: actual output header must be 2ch / 16-bit / 44100 Hz, and PCM must
        # stay within a wide but non-empty tolerance (observed max 1273, mean 51.7).
        va.check(vc1 == 2 and vsw1 == 2 and vrate1 == 44100,
                 f"real vorbis: wav header channels={vc1} bits={vsw1 * 8} rate={vrate1} (expected 2ch/16bit/44100)")
        va.check(n1 == n2 == vn, f"real vorbis: to-wav frames {n1}/{n2} vs ref {vn}")
        va.check(mx >= 0 and mean >= 0 and mx <= 2048 and mean <= 100.0,
                 f"real vorbis: PCM vs ffmpeg decode max={mx:g} mean={mean:.3f} (limits 2048/100; observed 1273/51.7)")
        emit(f"  - to-wav 16-bit：{n1} 帧（ffmpeg {n2}）；{vc1}ch/16bit/{vrate1} Hz；耗时 {vdec_seconds:.1f}s（≈{vdec_seconds/(n1/vrate1):.0f}× 实时，慢是已知限制）")
        emit(f"  - 对 ffmpeg 解码：max_diff={mx} LSB，mean_diff={mean:.2f} LSB，峰值={peak}（独立 Vorbis 解码器，不保证逐样本一致）")
    emit("")

    # ------------------------------------------------------------ AAC MP4 & reject
    emit("== 5. 真实音轨的 audio-only AAC MP4：info 可读；to-ogg 明确拒绝非 Opus ==")
    rc, aj, p = va.jrun(exe, ["info", str(aac_src), "--json"])
    va.check(rc == 0 and aj is not None and aj.get("container") == "mp4", "real aac: info should report MP4")
    if aj and aj.get("tracks"):
        t = aj["tracks"][0]
        va.check(t["codec"] == "mp4a" and t["channels"] == 2 and t["samples"] > 0, f"real aac: info track {t}")
        emit(f"  - info：container=mp4, codec={t['codec']}, {t['channels']}ch/{t['sample_rate']} Hz, samples={t['samples']}, duration≈{t['duration_ms']} ms（generic sample entry）")
    p = va.run([exe, "to-ogg", str(aac_src), str(WORK / "aac_no.ogg")])
    va.check(p.returncode == 1 and "not Opus" in p.stderr and not (WORK / "aac_no.ogg").exists(), "real aac: to-ogg should reject non-Opus")
    emit("  - to-ogg：exit 1，'the track is not Opus (codec=mp4a)'，无输出")
    emit("")

    elapsed = time.time() - started
    emit(f"真实素材验证结束：退出码检查/断言 {va.checks} 条，命令调用 {va.commands} 次，耗时 {elapsed:.1f}s")
    expected_commands = EXPECTED_COMMANDS - (len(WAV_NAMES) - len(wavs)) * PER_WAV_COMMANDS
    expected_checks = EXPECTED_CHECKS - (len(WAV_NAMES) - len(wavs)) * PER_WAV_CHECKS
    emit(f"COUNTS: commands={va.commands} assertions={va.checks} "
         f"expected_commands={expected_commands} expected_assertions={expected_checks} "
         f"(videos={len(videos)} wavs={len(wavs)})")
    if va.commands != expected_commands:
        va.failures.append(f"command count {va.commands} != expected {expected_commands}")
    if va.checks != expected_checks:
        va.failures.append(f"assertion count {va.checks} != expected {expected_checks}")
    if va.failures:
        emit(f"FAILURES ({len(va.failures)}):")
        for f in va.failures:
            emit("  - " + f)
        rc = 1
    else:
        emit("RESULT: PASS（真实录像音轨 + 系统声音；视频轨不支持已明确记录）")
        rc = 0
    log_path.parent.mkdir(parents=True, exist_ok=True)
    log_path.write_text(va.scrub("\n".join(lines)) + "\n", encoding="utf-8", newline="\n")
    print(f"log: {va.shown(log_path)}")
    return rc


if __name__ == "__main__":
    raise SystemExit(main())
