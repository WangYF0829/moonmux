#!/usr/bin/env python3
"""全量回归入口：每次改动项目后都运行本脚本。

依次执行（不做任何增量跳过，全部重新跑）：

  1. moon fmt --check
  2. moon check --deny-warn --target native
  3. moon test --deny-warn --target native          （当前 143 tests）
  4. moon build --deny-warn --target native cmd/main
  5. tools/oracle/wav_oracle.py --check             （WAV oracle）
  6. tools/verify_ogg_cli.py                        （29 个 Ogg fixture 差分）
  7. tools/verify_demux_mux.py                      （13 往返 + 9 负例）
  8. tools/verify_acceptance.py                     （多长度矩阵：195 命令 / 444 断言）
  9. tools/verify_edgecases.py                      （边界/负例：304 命令 / 444 断言）
 10. tools/verify_realworld.py                      （真实录像音轨 + 系统声音；可选）

全部输出汇总到 `verification/logs/full-regression.txt`，各阶段详细日志保留在
`verification/logs/`。任一阶段失败则整体退出码非 0。

用法：
  D:\\Miniconda\\python.exe tools/verify_all.py
  D:\\Miniconda\\python.exe tools/verify_all.py --skip-realworld   # 没有真实素材时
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
LOGS = ROOT / "verification" / "logs"
SUMMARY = LOGS / "full-regression.txt"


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


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--skip-realworld", action="store_true", help="skip tools/verify_realworld.py (no real media)")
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

    stages: list[tuple[str, list[str], str | None]] = [
        ("moon fmt --check", [moon, "fmt", "--check"], "verify-all-moon-fmt.txt"),
        ("moon check --deny-warn --target native", [moon, "check", "--deny-warn", "--target", "native"], "verify-all-moon-check.txt"),
        ("moon test --deny-warn --target native", [moon, "test", "--deny-warn", "--target", "native"], "verify-all-moon-test.txt"),
        ("moon build --deny-warn --target native cmd/main", [moon, "build", "--deny-warn", "--target", "native", "cmd/main"], "verify-all-moon-build.txt"),
        ("wav_oracle --check", [py, str(ROOT / "tools" / "oracle" / "wav_oracle.py"), "--check"], "verify-all-wav-oracle.txt"),
        ("verify_ogg_cli (29 fixtures)", [py, str(ROOT / "tools" / "verify_ogg_cli.py")], "verify-all-ogg-cli.txt"),
        ("verify_demux_mux (13+9)", [py, str(ROOT / "tools" / "verify_demux_mux.py")], "verify-all-demux-mux.txt"),
        ("verify_acceptance (195 cmds / 444 asserts)", [py, str(ROOT / "tools" / "verify_acceptance.py")], "acceptance-matrix.txt"),
        ("verify_edgecases (304 cmds / 444 asserts)", [py, str(ROOT / "tools" / "verify_edgecases.py")], None),
    ]
    real_media_ok = (
        (ROOT.parent.parent / "dataset" / "vedio").exists()
        and Path(r"C:\Windows\Media\chimes.wav").exists()
    )
    if not args.skip_realworld and real_media_ok:
        stages.append(("verify_realworld (73 asserts / 60 cmds)", [py, str(ROOT / "tools" / "verify_realworld.py")], None))

    lines: list[str] = []
    results: list[tuple[str, int, float, str]] = []

    def emit(s: str = "") -> None:
        lines.append(s)
        print(s)

    start_all = time.time()
    emit("moonmux 全量回归（verify_all.py）")
    emit("根目录: <repo>")
    emit("moon: moon（版本见 verification/logs/toolchain.txt）")
    emit(f"时间: {time.strftime('%Y-%m-%d %H:%M:%S')}")
    emit("")
    for name, cmd, log_name in stages:
        t0 = time.time()
        p = subprocess.run(cmd, cwd=str(ROOT), env=env, capture_output=True, text=True, encoding="utf-8", errors="replace")
        dt = time.time() - t0
        out = scrub((p.stdout or "") + (p.stderr or ""))
        if log_name:
            (LOGS / log_name).write_text(out, encoding="utf-8", newline="\n")
            log_path = f"verification/logs/{log_name}"
        else:
            log_path = "(脚本自身日志见 verification/logs/)"
        tail = "\n".join([ln for ln in out.splitlines() if ln.strip()][-3:])
        results.append((name, p.returncode, dt, log_path))
        status = "PASS" if p.returncode == 0 else f"FAIL(exit {p.returncode})"
        emit(f"[{status}] {name}  ({dt:.1f}s)  log: {log_path}")
        if p.returncode != 0:
            emit("  --- last output lines ---")
            for ln in tail.splitlines():
                emit("  " + ln)
        elif name.startswith(("verify_acceptance", "verify_edgecases", "verify_realworld", "verify_ogg_cli", "verify_demux_mux")):
            emit("  " + tail.replace("\n", "\n  "))
    skipped_real = not any("verify_realworld" in r[0] for r in results)
    if skipped_real:
        emit("")
        emit("[SKIP] verify_realworld（--skip-realworld 或本机没有真实录像/Windows Media WAV）")
        emit("       真实素材证据仍见 verification/logs/realworld-audit.txt（需本机素材可复现）")
    total = time.time() - start_all
    failed = [r for r in results if r[1] != 0]
    emit("")
    emit(f"合计阶段: {len(results)}（另真实素材跳过: {skipped_real}）；失败: {len(failed)}；总耗时: {total:.1f}s")
    emit(f"汇总日志: verification/logs/full-regression.txt")
    if failed:
        emit("RESULT: FAIL — " + "; ".join(r[0] for r in failed))
        rc = 1
    else:
        emit("RESULT: PASS — 每个阶段均通过（改动后必须重跑本脚本）")
        rc = 0
    SUMMARY.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
    return rc


if __name__ == "__main__":
    raise SystemExit(main())
