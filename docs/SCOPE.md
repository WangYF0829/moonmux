# 重写范围

本重写替代旧 `moonmux` v0.9.9，提供规模更小、已验证的 Ogg + WAV + Opus-in-MP4
容器工具链与 15 个旧业务子命令（另有 `version`/`help`）。旧项目的独立终审因“合法 60 ms Ogg Opus 被误报为零帧”
未通过；用户随后要求验证重写能否完成该任务，并用真实不同长度的音视频执行全部申报项目。
由此产生了 M7/M8 的范围变更，记录于此。

设计规则：

1. 容器行为移植自宽松许可的参考实现：Ogg 来自 RustAudio/ogg，WAV 来自 ruuda/hound。
   MP4/Opus 封装按 ISO/IEC 14496-12 与 Opus `Opus`/`dOps` sample entry 定义编写，
   并与 ffmpeg 输出交叉验证；Opus TOC 按 RFC 6716。
2. 音频**解码器**依赖只允许放在 `pipeline/`：vendored 打补丁的
   `LL728/moonopus@0.2.2`（CELT-only、mono、configs 28–31）与 vendored 的
   `LL728/moonvorbis@0.1.4`（stereo；2026-12-19 起 `vendor/moonvorbis/`，含 BitReader 边界
   修复与空包/截断头拒绝，见 `vendor/README.md`）。`ogg/`、`codec/`、`wav/`、`mp4/` 零依赖。
   本项目不重写解码器。
3. 功能只有经过真实文件端到端验证才算“完成”，不只是单元测试。每条声明对应测试、
   oracle 或矩阵断言。
4. 不完整/受限行为在下方与 README 明说；不会因为 API 存在就标为完成。

## 已实现并验证

| 领域 | 功能 | 证据 |
|---|---|---|
| Ogg | CRC-32（RFC 3533）、页解析/序列化、lacing、跨页包、逻辑流/链式流、`verify`（含物理 BOS 排序 `late_bos`；findings 带 `severity`/`code`/`message`） | M1–M2、M0-oracle、M9 |
| Ogg | `PacketReader` / `PacketWriter`（内存；`write_packet_checked`/`error`/`has_error`/`is_ended`/`to_bytes_checked`，EndStream 后写入不追加、记 sticky error，C9） | M1–M2、M9 |
| 编解码器 | OpusHead、Vorbis ID header、OpusTags/VorbisComment 读写 | M3 |
| 编解码器 | Opus 包完整 RFC 6716 结构校验（R1–R7/padding/CBR-VBR/120 ms）与 TOC → samples/frames，**含 code 3 M=3（60 ms）** | M7、M9、`codec/opus_toc.mbt` |
| CLI | `info`（Ogg/WAV/MP4）、`verify`、`dump`（坏结构/组装失败 exit 1；`--json` 错误对象；>64 B 包给 `sha256`）、`tags` | M4、M7、M9 |
| WAV | PCM 8/16/24/32、IEEE float 32/64、Extensible、24-in-4、规范写回 | M6 |
| CLI | `demux`、`mux`（包往返、manifest `moonmux-demux v1`） | M5 |
| MP4 | Opus-in-MP4 `inspect`、Ogg Opus → MP4 `remux`、MP4 → Ogg `to-ogg` | **M7** |
| 解码 | Ogg Opus/Vorbis → PCM WAV 16/24-bit（`to-wav`） | **M7** |
| CLI | `cat`、`split`、`extract`、`tag`、`seek`、`chop` | **M8** |
| 全量验证 | 60 ms–6 s Opus、1–2.5 s Vorbis、WAV、MP4；全部 15 个业务子命令（另有 `version`/`help`）；**205 次调用 / 479 断言**（2026-12-19 修复后；原 195/444）；ffprobe/ffmpeg/oracle | **M7**、M9、`verification/logs/acceptance-matrix.txt` |
| 真实素材 | 2 条真实录像音轨（Opus/Vorbis/AAC）+ 3 个 Windows 系统 WAV；**84 断言 / 62 次调用**（2026-12-19 修复后；原 73/60）；真实视频轨不支持已实测 | **M8**、M9、`verification/logs/realworld-audit.txt` |
| 边界/负例 | 16 WAV info 对 oracle、15 命令 help/usage、tag 保序、cat/split/extract、seek/chop、8 类坏输入 × 14 命令；**304 次调用 / 628 断言**（2026-12-19 修复后；原 304/444） | **M9**、`verification/logs/edgecases.txt` |
| 全量回归门禁 | `tools/verify_all.py` **13 项** = fmt/check/test/build（4）+ build 后 9 项：WAV oracle、Ogg oracle 自检（当前 18 项）、`make_fixtures --check`、`ogg_ffmpeg_check --no-write`（可选）、`verify_ogg_cli`（29 fixture；46 调用/5383 断言）、demux/mux 13 往返 + 10 负例（115 调用/1456 断言）、矩阵（205/479）、边界（304/628）、真实素材（62/84，可选）；`--skip-realworld` 或素材不足时 12 执行 + 1 SKIP（不打印“每个阶段均通过”）。耗时随 Vorbis 解码/负载波动（2026-12-18 的 10 阶段实测 377–1729 s；13 项修复后实测以 lead 日志为准） | **M9**、`verification/logs/full-regression.txt` |

## 已验证的限制（也见 README / M8 报告）

- **`to-wav` Opus**：`moonopus` 0.2.2 只解 CELT-only、mono、fullband configs 28–31。
  合法的 SILK/hybrid 或 stereo Opus 会被 exit 1 + 明确消息拒绝（fixture
  `opus_60ms_hybrid_mono.ogg`、`opus_1s_stereo.ogg`）。`remux`/`to-ogg` 是包拷贝，
 不受此限，mono/stereo 与任意 Opus 模式均可转封装。
  此外 `moonopus` 0.2.2 **不支持 Opus DTX/空帧（PLC）**（`vendor/moonopus/README.md` 明示）：
  `to-wav` 对载荷 ≤1 字节的空帧/DTX 包以 exit 1 明确拒绝（不输出静音、不做 PLC 隐藏）；
  `remux` 只校验包结构（结构合法的零长 DTX 帧仍可转封装），`to-ogg` 原样拷贝、不解码。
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
- **`verify` 只做 Ogg 容器结构校验**：CRC-32、页序号、BOS/EOS、continuation、未完成包、
  granule 警告、坏字节重同步、物理 BOS 排序（`late_bos`；chained 前流全 EOS 后新 BOS 合法）；
  findings 带 `code`；**不解析 OpusHead/OpusTags，也不按 RFC 6716 校验 Opus 包**。
  `verify` 返回 OK 不等于 codec 合法。`to-ogg` 先调 `@ogg.verify_bytes` 做容器校验，再对重建
  的 OpusHead 与各音频包做 codec 校验；`remux` 逐包做完整 RFC 6716 结构校验（R1–R7）；
  `to-wav` 先在 `ogg/verify` 把关容器层，再交给解码器。
- **`chop`** 是页精度，不是采样精度：头页保留、时间轴归零（Opus 清 pre-skip），音频页
  载荷不变但重排页序号；3 s 文件 1000–2000 ms → 0–2.034 s（页约 1 s）；真实 10.67 s
  文件 2000–4000 ms → 3.060 s。`seek` 只做页查找：按每条逻辑流自身识别头/granule 时基，
  坏 Opus/Vorbis 头报错 exit 1（不回退毫秒），仅完全无 codec magic 的合成 fixture 以
  granule=ms 只读回退；`tag` 仅单流 Opus/Vorbis；
  `cat` 在 serial 冲突时重编码换号；`split` 按链边界拆；`extract` 页精确拷贝；
  `info` 不支持带视频轨的 MP4。
- **输入上限（256 MiB 硬上限）**：除 `mux` 外的 14 条业务子命令（`info`、`verify`、`dump`、
  `tags`、`demux`、`remux`、`to-ogg`、`to-wav`、`cat`、`split`、`extract`、`tag`、`seek`、
  `chop`）先把输入文件整读入内存，再检查 `256 × 1024 × 1024 = 268,435,456` 字节上限；
  超过（≥ 268,435,457 字节）即 `exit 2`、stderr 报 `input is N bytes; the limit is 268435456 bytes (256 MiB)`、
  不产生输出。`mux` 不读单个输入文件，不套用该上限（manifest 文本/总包数/输出无总量预算；
  单包声明长度受 manifest 解析限制，超大会因长度不符被拒）。**256 MiB 是压缩输入文件上限，
  不是 PCM 内存预算**：`to-wav` 输出 PCM 与中间数组不设预算，小压缩输入可扩张出更大 PCM。
- **WAV `block_align` 非整除 / `WavFile.frames`（C14，2026-12-19 已修复）**：解析 `fmt` 时
  `block_align % channels != 0` 直接拒绝（`WavError::BlockAlignNotMultipleOfChannels(block_align, channels)`），
  不再用整数商猜每样本字节数；`WavFile::checked_frames() -> Result[Int32, WavError]` 从 `data`
  校验帧数，`sample_count()` 也从 `data` 推导。`WavFile` 仍为 `pub(all)`，`frames` 字段为兼容
  保留（手工字面量可携带陈旧值，应以 `checked_frames`/`sample_count` 为准）。
- **错误类型口径**：`ogg`/`wav` 用类型化枚举 `OggError`/`WavError`；`codec`/`mp4`/`pipeline`
  的公开 `Result` 以 `String` 消息或 `CodecError` fail-closed 返回，不是统一类型化错误枚举（C12）。
- **Windows 路径（2026-12-19 修复 B9/N4 后）**：`mux` manifest 的文件名校验拒绝 `CON`/`PRN`/
  `AUX`/`NUL`/`COM1–9`/`LPT1–9`（含扩展名、大小写不敏感）、尾点/尾空格、`< > : " / \ | ? *`
  与控制字符（解析阶段 exit 1 `unsafe packet file name`）；`demux` 正常生成的 6 位数字包名
  不会触发。路径支持 UNC（`\\server\share\...`、`//server/share/...`）与 `\\?\`/`\\?\UNC\`
  前缀，绝对路径 ≥240 字符自动转 `\\?\` 扩展形式（>260 字符长路径可工作）；普通短路径不变。
- **输出与覆盖策略（2026-12-19 修复 B7/N3）**：`demux`/`mux`/`split` 要求目标不存在（已存在
  exit 2），先 staging 再原子 rename（不替换已存在目标，关闭 TOCTOU）；`remux`/`to-ogg`/
  `to-wav`/`cat`/`extract`/`tag`/`chop` 仍覆盖已有输出（保持幂等重跑），但改为同目录临时文件 +
  `MoveFileExW(REPLACE_EXISTING)` 原子替换，失败/中断不留半成品。所有写命令拒绝 output 与
  任一输入为同一文件（规范化别名/大小写/分隔符/`.`/`..`/硬链接 identity），exit 2；**不允许
  in-place**（`tag in==out`、`chop in==out` 等均拒绝）；`mux` 还拒绝 output 别名到 manifest/包文件。
- **CLI 边界（2026-12-19 修复）**：`help`/`help <已知命令>`/`help --help`/`help -h` → exit 0；
  `help <未知主题>`、`help <cmd> <多余参数>`、普通未知命令 → exit 2（C7）。`dump` 对坏页/
  结构 error/packet 组装失败 exit 1，`--json` 输出错误对象且不输出 pages/packets；合法
  warning-only 仍 exit 0（B8）。`seek` 坏 Opus/Vorbis 头 exit 1（B11）；`verify` 报 `late_bos`
  （B13）。`crc32_page_range` 对非法范围显式 abort，`crc32_page_range_checked` 返回 `Result`
  （C10）；`encode_page` 对 `header_type` 做完整 0..255 与低 3 位校验（C8）。
- 整文件读入内存；无 Vorbis setup gate、无 2 GiB 流式。

## 与旧申报书相比尚未实现的项（如实列出）

旧申报的 **15 个业务子命令已全部实现并实测**（另有 `version`/`help`），但旧申报中的以下库/工程能力**没有**
在新代码里实现（因此不能称为“全部申报项目已完成”）：

- 独立 `manifest/` 公共模块与 API（新库在 `cmd/main` 内读写 manifest 文本）。
- 增量/流式 `ogg.PageReader`、按大小攒页策略、页级补丁、granule 二分 `seek`、
  坏页重同步预算、链式流链接 API（新库是内存页解析 + 包读写 + CLI）。
- 流式 `WavWriter`、WAV 块保真逐字节往返（新 `wav/` 是规范写回，未知块不保真）。
- Vorbis setup gate v3、`to-wav` 内存/CPU 双预算、`MOONMUX_MAX_PCM_MB`、2 GiB 闸门、
  `extract --force` 幂等覆盖语义、旧版退出码/消息细节（如链式 `remux` 旧为 exit 2，
  新为 exit 1）。
- 旧版 484 tests、覆盖率/CI/benchmark/确定性变异 fuzz 体系；新库是 143 tests（2026-12-18
  基线；2026-12-19 修复新增测试后的最终总数以 M9/日志为准）+ 独立 oracle + 矩阵 + 真实素材
  脚本 + 边界/负例 + 一条命令全量回归。
- 新库包为 `ogg`、`codec`、`wav`、`mp4`、`pipeline`、`cli`、`cmd/main`；
  没有 `manifest/`、`examples/`、`.github/` CI。

## 明确不做（新范围）

- **不做音频编码器**（Opus/Vorbis 编码）；**不做视频解码/解封装**；**不做 Opus/Vorbis 之外的音频
  格式解码**（AAC/ALAC/MP3/FLAC 等）——已实现并声明的解码只有 `to-wav` 的受限 Opus（CELT
  mono fullband 28–31）与 Vorbis（stereo）→ WAV PCM。也不做 MP4 视频/多轨/AAC 支持、采样级
  `chop`/`seek`、bug-for-bug 兼容旧版消息与 bug、WASM/JS 目标。

## 证据

`verification/` 记录各里程碑实际运行的命令、计数、哈希与残留风险。M7 是 60 ms 验收与
全部命令的合成多长度矩阵；M8 是真实录像音轨/系统声音补充审计与逐项能力核对；M9 是
边界/负例补强、发现并修复的 bug、以及“每次改动后全量回归”的门禁（2026-12-19 的修复与
最终测试计数以 M9 更新及 `verification/logs/` 为准）。
`reference/` 保存固定上游快照；`tools/oracle/` 是独立 Python oracle；
`tools/verify_ogg_cli.py`、`tools/verify_demux_mux.py`、`tools/verify_acceptance.py`、
`tools/verify_realworld.py`、`tools/verify_edgecases.py` 与总入口 `tools/verify_all.py`
是可复现的验证脚本。
