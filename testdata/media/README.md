# testdata/media —— 真实编码媒体 fixture

本目录的 Ogg Opus / Vorbis / WAV / MP4 文件均由 ffmpeg（便携版 `../ffmpeg/bin`）
+ `libopus` / `libvorbis` 编码产生（正弦 `lavfi sine` 音源；`opus_sample.opus` 与
`vorbis_sample.ogg` 是旧库的真实样本，在 `testdata/ogg/`）。它们用于 M7 的全量矩阵
（`tools/verify_acceptance.py`），也是仓库内可复现的最小真实编码素材。

> 真实录像/系统声音（非合成）验证见 `verification/M8-real-world-audit.md`；
> 那些素材只在**本机测试**中使用，不入库（`tools/verify_realworld.py`）。

| 文件 | 生成方式（ffmpeg） | 用途 |
|---|---|---|
| `opus_60ms_celt_mono.ogg` | `-f lavfi -i sine=…:duration=0.06 -c:a libopus -b:a 96k -application audio -frame_duration 60 -f ogg` | **60 ms 验收特例**：2 包 `fb 03`（code 3, M=3），1608 B |
| `opus_500ms_celt_mono.ogg` | 同上，`duration=0.5` | 500 ms code-3 CELT |
| `opus_1s_20ms_mono.ogg` | `duration=1 -frame_duration 20` | 1 s code-0 20 ms CELT |
| `opus_3s_celt_mono.ogg` | `duration=3 -frame_duration 60` | 3 s code-3 CELT；页约 1 s |
| `opus_60ms_hybrid_mono.ogg` | `acceptance_60ms_silk60`（Hybrid FB 60 ms，`7b 43`） | 合法 60 ms 非 CELT：`to-wav` 明确拒绝 |
| `opus_1s_stereo.ogg` | `-ac 2 -application audio -frame_duration 20` | CELT stereo：`to-wav` 明确拒绝（moonopus 仅 mono） |
| `vorbis_2500ms_stereo.ogg` | `-f lavfi sine=…:duration=2.5 -ac 2 -c:a libvorbis -q:a 4 -f ogg` | 2.5 s Vorbis stereo；to-wav 16/24-bit |
| `sine_500ms_stereo.wav` | `-f lavfi sine=…:duration=0.5 -ac 2 -c:a pcm_s16le` | WAV info（22050 帧） |
| `opus_60ms_ffmpeg.m4a` | `ffmpeg -i opus_60ms_celt_mono.ogg -map 0:a:0 -c:a copy -f mp4` | 验证 MP4 reader 兼容 ffmpeg 布局（fixed stsz、free/udta、timescale 48000） |

复用 `testdata/ogg/` 的 `opus_sample.opus`（6 s 真实样本）与 `vorbis_sample.ogg`
（1 s 真实样本）也在矩阵内。

说明：

- 实际编码的 libopus 60 ms 包是 `TOC=0xfb`（config 31 CELT fullband 20 ms，code 3，
  M=3）；这正是旧 `codec/opus_toc.mbt` 误判的输入。**旧项目终审所用的 60 ms 样本**
  `_build/scratch/acceptance/v_audio60.ogg` 与本目录的 `opus_60ms_celt_mono.ogg`
  为同一文件（1608 B）。
- 这些 fixture 只用于测试；许可证/来源说明见 `THIRD_PARTY.md`。
- 矩阵与 M8 的报告、日志：`verification/M7-acceptance-60ms.md`、
  `verification/M8-real-world-audit.md`、`verification/logs/`。
