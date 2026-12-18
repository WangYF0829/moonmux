# 重写范围

本重写替代旧 `moonmux` v0.9.9，提供规模更小、已验证的 Ogg + WAV + Opus-in-MP4
容器工具链与 15 条旧 CLI 命令。旧项目的独立终审因“合法 60 ms Ogg Opus 被误报为零帧”
未通过；用户随后要求验证重写能否完成该任务，并用真实不同长度的音视频执行全部申报项目。
由此产生了 M7/M8 的范围变更，记录于此。

设计规则：

1. 容器行为移植自宽松许可的参考实现：Ogg 来自 RustAudio/ogg，WAV 来自 ruuda/hound。
   MP4/Opus 封装按 ISO/IEC 14496-12 与 Opus `Opus`/`dOps` sample entry 定义编写，
   并与 ffmpeg 输出交叉验证；Opus TOC 按 RFC 6716。
2. 音频**解码器**依赖只允许放在 `pipeline/`：vendored 打补丁的
   `LL728/moonopus@0.2.2`（CELT-only、mono、configs 28–31）与 registry 的
   `LL728/moonvorbis@0.1.4`（stereo）。`ogg/`、`codec/`、`wav/`、`mp4/` 零依赖。
   本项目不重写解码器。
3. 功能只有经过真实文件端到端验证才算“完成”，不只是单元测试。每条声明对应测试、
   oracle 或矩阵断言。
4. 不完整/受限行为在下方与 README 明说；不会因为 API 存在就标为完成。

## 已实现并验证

| 领域 | 功能 | 证据 |
|---|---|---|
| Ogg | CRC-32（RFC 3533）、页解析/序列化、lacing、跨页包、逻辑流/链式流、`verify` | M1–M2、M0-oracle |
| Ogg | `PacketReader` / `PacketWriter`（内存） | M1–M2 |
| 编解码器 | OpusHead、Vorbis ID header、OpusTags/VorbisComment 读写 | M3 |
| 编解码器 | Opus 包 TOC → samples/frames，**含 code 3 M=3（60 ms）** | M7、`codec/opus_toc.mbt` |
| CLI | `info`（Ogg/WAV/MP4）、`verify`、`dump`、`tags` | M4、M7 |
| WAV | PCM 8/16/24/32、IEEE float 32/64、Extensible、24-in-4、规范写回 | M6 |
| CLI | `demux`、`mux`（包往返、manifest `moonmux-demux v1`） | M5 |
| MP4 | Opus-in-MP4 `inspect`、Ogg Opus → MP4 `remux`、MP4 → Ogg `to-ogg` | **M7** |
| 解码 | Ogg Opus/Vorbis → PCM WAV 16/24-bit（`to-wav`） | **M7** |
| CLI | `cat`、`split`、`extract`、`tag`、`seek`、`chop` | **M8** |
| 全量验证 | 60 ms–6 s Opus、1–2.5 s Vorbis、WAV、MP4；全部 15 命令；**195 次调用 / 444 断言**；ffprobe/ffmpeg/oracle | **M7**、`verification/logs/acceptance-matrix.txt` |
| 真实素材 | 2 条真实录像音轨（Opus/Vorbis/AAC）+ 3 个 Windows 系统 WAV；**73 断言 / 60 次调用**；真实视频轨不支持已实测 | **M8**、`verification/logs/realworld-audit.txt` |
| 边界/负例 | 16 WAV info 对 oracle、15 命令 help/usage、tag 保序、cat/split/extract、seek/chop、8 类坏输入 × 14 命令；**304 次调用 / 444 断言** | **M9**、`verification/logs/edgecases.txt` |
| 全量回归门禁 | `tools/verify_all.py` 10 个阶段（fmt/check/test/build、WAV oracle、Ogg 29、demux 13+9、矩阵 195/444、边界 304/444、真实素材 73/60），耗时随 Vorbis 解码/负载波动（约 6–30 分钟或更久；实测 377–1729 s） | **M9**、`verification/logs/full-regression.txt` |

## 已验证的限制（也见 README / M8 报告）

- **`to-wav` Opus**：`moonopus` 0.2.2 只解 CELT-only、mono、fullband configs 28–31。
  合法的 SILK/hybrid 或 stereo Opus 会被 exit 1 + 明确消息拒绝（fixture
  `opus_60ms_hybrid_mono.ogg`、`opus_1s_stereo.ogg`）。`remux`/`to-ogg` 是包拷贝，
  不受此限，mono/stereo 与任意 Opus 模式均可转封装。
- **`to-wav` Vorbis**：帧数遵循 Ogg granule；但与 ffmpeg 解码存在样本差异：
  ffmpeg 生成的 2.5 s fixture 帧数一致（110250），max 218 / mean 2.2 LSB；
  真实 3.77 s 音轨帧数一致（166400），max 1273 / mean 51.7 LSB；旧
  `vorbis_sample.ogg` 下 moonvorbis 输出 44100 帧、ffmpeg 43972 帧，整体 max 1006 /
  mean 51，中段 mean≈3.6。**不是逐样本等价**。性能上纯 MoonBit 解码很慢：真实
  3.77 s stereo 约 84–369 s（负载相关）；24.17 s stereo 超过 5 分钟后被终止（见 M8 §3）。
- **MP4**：只支持单音轨 Opus-in-MP4；**无视频轨**、无 AAC/ALAC 等转码、无 fMP4/任意
  MP4 编辑。真实 H.264+AAC 视频输入在解析阶段明确失败（exit 1）；audio-only AAC MP4
  的 `info` 可显示 `codec=mp4a` 等通用信息，但 `to-ogg` 拒绝（非 Opus）。
  `to-ogg` 写最小 OpusTags（MP4 不存注释）；`remux` 只接受单流、非链式 Ogg Opus。
- **`chop`** 是页精度，不是采样精度：头页保留、时间轴归零（Opus 清 pre-skip），音频页
  载荷不变但重排页序号；3 s 文件 1000–2000 ms → 0–2.034 s（页约 1 s）；真实 10.67 s
  文件 2000–4000 ms → 3.060 s。`seek` 只做页查找；`tag` 仅单流 Opus/Vorbis；
  `cat` 在 serial 冲突时重编码换号；`split` 按链边界拆；`extract` 页精确拷贝；
  `info` 不支持带视频轨的 MP4。
- 整文件读入内存；无 Vorbis setup gate、无 2 GiB 流式。

## 与旧申报书相比尚未实现的项（如实列出）

旧申报的 **15 条 CLI 命令已全部实现并实测**，但旧申报中的以下库/工程能力**没有**
在新代码里实现（因此不能称为“全部申报项目已完成”）：

- 独立 `manifest/` 公共模块与 API（新库在 `cmd/main` 内读写 manifest 文本）。
- 增量/流式 `ogg.PageReader`、按大小攒页策略、页级补丁、granule 二分 `seek`、
  坏页重同步预算、链式流链接 API（新库是内存页解析 + 包读写 + CLI）。
- 流式 `WavWriter`、WAV 块保真逐字节往返（新 `wav/` 是规范写回，未知块不保真）。
- Vorbis setup gate v3、`to-wav` 内存/CPU 双预算、`MOONMUX_MAX_PCM_MB`、2 GiB 闸门、
  `extract --force` 幂等覆盖语义、旧版退出码/消息细节（如链式 `remux` 旧为 exit 2，
  新为 exit 1）。
- 旧版 484 tests、覆盖率/CI/benchmark/确定性变异 fuzz 体系；新库是 143 tests +
  独立 oracle + 矩阵 + 真实素材脚本 + 边界/负例 + 一条命令全量回归。
- 新库包为 `ogg`、`codec`、`wav`、`mp4`、`pipeline`、`cli`、`cmd/main`；
  没有 `manifest/`、`examples/`、`.github/` CI。

## 明确不做（新范围）

- 视频/音频编解码；Opus/Vorbis 之外的解码；MP4 视频/多轨/AAC 支持；
  采样级 `chop`/`seek`；bug-for-bug 兼容旧版消息与 bug；WASM/JS 目标。

## 证据

`verification/` 记录各里程碑实际运行的命令、计数、哈希与残留风险。M7 是 60 ms 验收与
全部命令的合成多长度矩阵；M8 是真实录像音轨/系统声音补充审计与逐项能力核对；M9 是
边界/负例补强、发现并修复的 bug、以及“每次改动后全量回归”的门禁。
`reference/` 保存固定上游快照；`tools/oracle/` 是独立 Python oracle；
`tools/verify_acceptance.py`、`tools/verify_realworld.py`、`tools/verify_edgecases.py`
与总入口 `tools/verify_all.py` 是可复现的验证脚本。
