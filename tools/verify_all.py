#!/usr/bin/env python3
"""全量回归入口：每次改动项目后都运行本脚本。

依次执行（不做任何增量跳过，全部重新跑；阶段名不带硬编码计数）：

  1. moon fmt --check
  2. moon check --deny-warn --target native
  3. moon test --deny-warn --target native          （测试数见输出/verify-all-moon-test.txt）
  4. moon build --deny-warn --target native cmd/main
  5. wav_oracle --check                             （WAV oracle）
  6. ogg_oracle --selftest                          （独立 oracle 自检；项数见输出/日志，当前 18 项）
  7. make_fixtures --check                          （fixtures/expected/README 生成器一致性）
  8. ogg_ffmpeg_check --no-write                    （可选 ffmpeg/ffprobe 外部对账；无 ffmpeg 时 SKIP）
  9. verify_ogg_cli                                 （29 个 Ogg fixture 差分）
 10. verify_demux_mux                               （13 往返 + 10 负例；含独立 oracle packet SHA 对账）
 11. verify_acceptance                              （多长度矩阵；含 MP4 解码帧数/PCM 对账）
 12. verify_edgecases                               （边界/负例；坏输入断言收紧）
 13. verify_realworld                               （真实录像音轨 + 系统声音；可选，缺素材时 SKIP）

V9 动态计数校验：
  * verify_ogg_cli / verify_demux_mux / verify_acceptance / verify_edgecases /
    verify_realworld 在结尾打印 `COUNTS: commands=<N> assertions=<M> ...`，并在
    实际计数不等于各自的 EXPECTED_* 常量时自行退出 1；
  * verify_all 再解析该行并与下面的 EXPECTED_COUNTS 精确比对（realworld 按
    实际 WAV 数缩放）。计数行缺失或不匹配都会让该阶段 FAIL，因此断言/命令
    覆盖缩水不会被静默 PASS。详情与最终数字以各脚本常量为准。

V2：Ogg oracle 自检、fixture 生成器一致性、ffmpeg 外部对账都已纳入全量。
`ogg_ffmpeg_check.py --no-write` 在 ffmpeg/ffprobe 不可用时退出 3，本脚本
把它记为 SKIP（不伪报 PASS）；退出 1（mismatch）仍为 FAIL。

V3/N5：realworld 的素材判定统一由 verify_realworld.discover_materials() 提供
（默认自动探测 <workspace>/dataset/vedio 与 C:\\Windows\\Media；可用环境变量
MOONMUX_REALWORLD_VIDEO_DIR / MOONMUX_REALWORLD_WAV_DIR 或 --video-dir /
--wav-dir 覆盖）。至少 2 个真实 mp4 且至少 1 个系统 WAV 才运行；目录缺失或
存在但为空 → SKIP（与 verify_realworld.py 单独运行一致，不会 FAIL）。
--skip-realworld 或素材缺失时，尾行是 `RESULT: PASS (realworld skipped) — ...`
而不是“每个阶段均通过”，并在合计中单列 SKIP 阶段数。
verification/logs/realworld-audit.txt 旧日志保留作历史参考，不代表本轮结果。

V10 口径：`wav_oracle.py --check` 的 fuzz 6/6 在 Python oracle 解析器上执行；
MoonBit WAV 解析器的鲁棒性另有 wav/wav_errors_test.mbt 的 64 个确定性随机缓冲
+ 全字节变异 no-panic 测试，不能把 6/6 读成 MoonBit 解析器拒绝了这些文件。
V5 备注：MP4 全前缀/单字节变异测试的严格判定在 mp4/robust_wbtest.mbt（由 MP4
侧维护）；本脚本不重复其 no-panic 断言。`verify` 只校验 Ogg 容器层，不解析
Opus/Vorbis 头或包（N2），不要把 verify OK 读成 codec 合法。

全部输出汇总到 `verification/logs/full-regression.txt`，各阶段详细日志保留在
`verification/logs/`。任一阶段失败则整体退出码非 0。

用法：
  D:\\Miniconda\\python.exe tools/verify_all.py
  D:\\Miniconda\\python.exe tools/verify_all.py --skip-realworld   # 没有真实素材时
  D:\\Miniconda\\python.exe tools/verify_all.py --video-dir DIR --wav-dir DIR
"""
from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / "tools"
sys.path.insert(0, str(TOOLS))
import verify_realworld as vr  # noqa: E402  (shared material detection, N5)

LOGS = ROOT / "verification" / "logs"
SUMMARY = LOGS / "full-regression.txt"

# V9: exact counts printed by the child scripts' `COUNTS:` line.
# key -> (commands, assertions); verify_realworld is the full material set
# (2 videos + 3 system WAVs) and is scaled by REALWORLD_PER_WAV for fewer WAVs.
EXPECTED_COUNTS: dict[str, tuple[int, int]] = {
    "verify_ogg_cli": (46, 5383),
    "verify_demux_mux": (115, 1456),
    "verify_acceptance": (205, 479),
    "verify_edgecases": (304, 628),
    "verify_realworld": (62, 84),
}
REALWORLD_PER_WAV = (1, 2)
# V2/V9: the oracle selftest must still report at least this many passing
# subtests (its own counter; `--selftest` exits 1 on any failure).
MIN_OGG_SELFTEST = 18


def scrub(s: str) -> str:
    """Drop local username/home and absolute repo prefixes from logs."""
    s = s.replace(str(ROOT), "<repo>").replace(str(ROOT.parent), "<workspace>")
    # Also cover Python-repr style doubled backslashes in tracebacks.
    s = re.sub(r"C:(?:\\\\|\\|/)Users(?:\\\\|\\|/)[^\\\s'\"]+", "<user>", s)
    return s


def find_moon() -> tuple[str | None, str | None]:
    candidates = [
        os.environ.get("MOON"),
        str(ROOT.parent / ".mooninstall" / "extracted" / "bin" / "moon.exe"),
        shutil.which("moon"),
    ]
    exe = next((c for c in candidates if c and Path(c).exists()), None)
    home = os.environ.get("MOON_HOME")
    if not home:
        h = ROOT.parent / ".mooninstall" / "extracted"
        home = str(h) if h.exists() else None
    return exe, home


def parse_counts(out: str) -> tuple[int, int] | None:
    """Parse the last `COUNTS: commands=N assertions=M` line printed by a child."""
    found: tuple[int, int] | None = None
    for line in out.splitlines():
        if not line.startswith("COUNTS:"):
            continue
        mc = re.search(r"\bcommands?=(?:expected_commands=)?(\d+)", line)
        ma = re.search(r"\b(?:assertions?|checks?)=(?:expected_assertions=)?(\d+)", line)
        if mc and ma:
            found = (int(mc.group(1)), int(ma.group(1)))
    return found


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--skip-realworld", action="store_true", help="skip tools/verify_realworld.py (no real media)")
    ap.add_argument("--video-dir", default=None, help="real video dir (default: env MOONMUX_REALWORLD_VIDEO_DIR or auto-detect)")
    ap.add_argument("--wav-dir", default=None, help="system WAV dir (default: env MOONMUX_REALWORLD_WAV_DIR or auto-detect)")
    args = ap.parse_args()
    LOGS.mkdir(parents=True, exist_ok=True)
    # The Windows console may be GBK; always emit UTF-8 and let child Python
    # processes do the same, so captured output/logs never contain U+FFFD.
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass
    moon, moon_home = find_moon()
    if not moon:
        print("moon executable not found (set MOON or MOON_HOME)", file=sys.stderr)
        return 2
    env = os.environ.copy()
    if moon_home:
        env["MOON_HOME"] = moon_home
    env["PYTHONIOENCODING"] = "utf-8"
    env["PYTHONUTF8"] = "1"
    py = sys.executable

    log_prefix = "verify-all-"
    stages: list[dict] = [
        {"key": "moon-fmt", "name": "moon fmt --check", "cmd": [moon, "fmt", "--check"], "log": log_prefix + "moon-fmt.txt"},
        {"key": "moon-check", "name": "moon check --deny-warn --target native", "cmd": [moon, "check", "--deny-warn", "--target", "native"], "log": log_prefix + "moon-check.txt"},
        {"key": "moon-test", "name": "moon test --deny-warn --target native", "cmd": [moon, "test", "--deny-warn", "--target", "native"], "log": log_prefix + "moon-test.txt"},
        {"key": "moon-build", "name": "moon build --deny-warn --target native cmd/main", "cmd": [moon, "build", "--deny-warn", "--target", "native", "cmd/main"], "log": log_prefix + "moon-build.txt"},
        {"key": "wav-oracle", "name": "wav_oracle --check", "cmd": [py, str(TOOLS / "oracle" / "wav_oracle.py"), "--check"], "log": log_prefix + "wav-oracle.txt"},
        {"key": "ogg-oracle-selftest", "name": "ogg_oracle --selftest", "cmd": [py, str(TOOLS / "oracle" / "ogg_oracle.py"), "--selftest"], "log": log_prefix + "ogg-oracle-selftest.txt"},
        {"key": "ogg-fixtures-check", "name": "make_fixtures --check", "cmd": [py, str(TOOLS / "oracle" / "make_fixtures.py"), "--check"], "log": log_prefix + "ogg-fixtures-check.txt"},
        {"key": "ogg-ffmpeg-check", "name": "ogg_ffmpeg_check --no-write (optional ffmpeg)", "cmd": [py, str(TOOLS / "oracle" / "ogg_ffmpeg_check.py"), "--no-write"], "log": log_prefix + "ogg-ffmpeg-check.txt", "optional_skip_codes": {3}},
        {"key": "verify_ogg_cli", "name": "verify_ogg_cli", "cmd": [py, str(TOOLS / "verify_ogg_cli.py")], "log": log_prefix + "ogg-cli.txt"},
        {"key": "verify_demux_mux", "name": "verify_demux_mux", "cmd": [py, str(TOOLS / "verify_demux_mux.py")], "log": log_prefix + "demux-mux.txt"},
        {"key": "verify_acceptance", "name": "verify_acceptance", "cmd": [py, str(TOOLS / "verify_acceptance.py")], "log": "acceptance-matrix.txt"},
        {"key": "verify_edgecases", "name": "verify_edgecases", "cmd": [py, str(TOOLS / "verify_edgecases.py")], "log": None},
    ]

    video_dir = Path(args.video_dir) if args.video_dir else vr.DEFAULT_VIDEO_DIR
    wav_dir = Path(args.wav_dir) if args.wav_dir else vr.DEFAULT_WAV_DIR
    videos, wavs, skip_reason = vr.discover_materials(video_dir, wav_dir)
    skipped: list[tuple[str, str]] = []
    if args.skip_realworld:
        skipped.append(("verify_realworld", "explicit --skip-realworld"))
    elif skip_reason:
        skipped.append(("verify_realworld", skip_reason))
    else:
        stages.append({
            "key": "verify_realworld",
            "name": "verify_realworld",
            "cmd": [py, str(TOOLS / "verify_realworld.py"), "--video-dir", str(video_dir), "--wav-dir", str(wav_dir)],
            "log": None,
        })

    lines: list[str] = []
    results: list[dict] = []

    def emit(s: str = "") -> None:
        lines.append(s)
        print(s)

    start_all = time.time()
    emit("moonmux 全量回归（verify_all.py）")
    emit("根目录: <repo>")
    emit("moon: moon（版本见 verification/logs/toolchain.txt）")
    emit(f"时间: {time.strftime('%Y-%m-%d %H:%M:%S')}")
    emit("V10 口径: wav_oracle fuzz 6/6 在 Python oracle 解析器上执行；MoonBit WAV 解析器另有 no-panic 测试（见 README/报告 V10）")
    emit("")
    for st in stages:
        t0 = time.time()
        p = subprocess.run(st["cmd"], cwd=str(ROOT), env=env, capture_output=True, text=True, encoding="utf-8", errors="replace")
        dt = time.time() - t0
        out = scrub((p.stdout or "") + (p.stderr or ""))
        if st.get("log"):
            (LOGS / st["log"]).write_text(out, encoding="utf-8", newline="\n")
            log_path = f"verification/logs/{st['log']}"
        else:
            log_path = "(脚本自身日志见 verification/logs/)"
        tail = "\n".join([ln for ln in out.splitlines() if ln.strip()][-3:])
        rc = p.returncode
        counts = parse_counts(out)
        expected: tuple[int, int] | None = None
        if st["key"] in EXPECTED_COUNTS:
            expected = EXPECTED_COUNTS[st["key"]]
            if st["key"] == "verify_realworld":
                missing = len(vr.WAV_NAMES) - len(wavs)
                expected = (expected[0] - missing * REALWORLD_PER_WAV[0], expected[1] - missing * REALWORLD_PER_WAV[1])
        note = ""
        if st["key"] == "ogg-oracle-selftest" and rc == 0:
            m = re.search(r"selftest:\s*(\d+)\s+passed,\s*(\d+)\s+failed", out)
            if m is None or int(m.group(2)) != 0 or int(m.group(1)) < MIN_OGG_SELFTEST:
                rc = 1
                note = (f"oracle selftest count mismatch: "
                        f"{m.group(0) if m else 'no selftest summary'} (need >= {MIN_OGG_SELFTEST} passed, 0 failed)")
        if rc == 0 and expected is not None:
            if counts is None:
                rc = 1
                note = f"missing COUNTS line (expected commands={expected[0]} assertions={expected[1]})"
            elif counts != expected:
                rc = 1
                note = (f"count mismatch: got commands={counts[0]} assertions={counts[1]}, "
                        f"expected commands={expected[0]} assertions={expected[1]}")
        if rc in st.get("optional_skip_codes", set()):
            reason = tail.splitlines()[-1] if tail else "optional check not available in this environment"
            skipped.append((st["key"], reason))
            emit(f"[SKIP] {st['name']}  ({dt:.1f}s)  {reason}  log: {log_path}")
            continue
        results.append({"key": st["key"], "name": st["name"], "rc": rc, "dt": dt, "log": log_path,
                        "counts": counts, "expected": expected, "note": note, "tail": tail})
        status = "PASS" if rc == 0 else f"FAIL(exit {rc})"
        count_txt = ""
        if counts is not None:
            count_txt = f"  commands={counts[0]} assertions={counts[1]}"
            if expected is not None and counts != expected:
                count_txt += f" (expected commands={expected[0]} assertions={expected[1]})"
        emit(f"[{status}] {st['name']}  ({dt:.1f}s){count_txt}  log: {log_path}")
        if note:
            emit("  " + note)
        if rc != 0:
            emit("  --- last output lines ---")
            for ln in tail.splitlines():
                emit("  " + ln)
        elif st["key"] in ("wav-oracle", "ogg-oracle-selftest", "ogg-fixtures-check", "ogg-ffmpeg-check",
                           "verify_ogg_cli", "verify_demux_mux", "verify_acceptance", "verify_edgecases",
                           "verify_realworld"):
            emit("  " + tail.replace("\n", "\n  "))

    skipped_real = any(k == "verify_realworld" for k, _ in skipped)
    if skipped:
        emit("")
        for key, reason in skipped:
            emit(f"[SKIP] {key}: {reason}")
        if skipped_real:
            emit("       真实素材阶段本轮未执行；verification/logs/realworld-audit.txt 是历史日志"
                 "（保留作历史参考，不代表本轮结果）")
    total = time.time() - start_all
    passed = [r for r in results if r["rc"] == 0]
    failed = [r for r in results if r["rc"] != 0]
    total_items = len(passed) + len(skipped) + len(failed)
    emit("")
    emit(f"合计阶段: {len(passed)} 通过 + {len(skipped)} 跳过 + {len(failed)} 失败（共 {total_items} 项）；"
         f"失败: {len(failed)}；总耗时: {total:.1f}s")
    emit("汇总日志: verification/logs/full-regression.txt")
    if failed:
        emit("RESULT: FAIL — " + "; ".join(r["name"] for r in failed))
        rc_out = 1
    elif skipped:
        names = ", ".join(k for k, _ in skipped)
        tag = "realworld skipped" if skipped_real else f"{len(skipped)} skipped"
        emit(f"RESULT: PASS ({tag}) — {len(passed)} 个执行阶段通过；跳过: {names}"
             f"（跳过阶段未验证，不能计入通过；改动后必须重跑本脚本）")
        rc_out = 0
    else:
        emit("RESULT: PASS — 每个阶段均通过（改动后必须重跑本脚本）")
        rc_out = 0
    SUMMARY.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
    return rc_out


if __name__ == "__main__":
    raise SystemExit(main())
