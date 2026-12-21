# 移植台账

本文件记录移植行为与上游实现的对应关系。上游快照在 `reference/`（不随发布包分发）；
精确提交与压缩包哈希在 `reference/SOURCES.json`。**随发布包分发的第三方许可证全文在
`LICENSES/`**：`LICENSES/RustAudio-ogg-BSD-3-Clause.txt`（BSD-3-Clause）与
`LICENSES/ruuda-hound-Apache-2.0.txt`（Apache-2.0），并在 `NOTICE`、`THIRD_PARTY.md`
与移植源码文件头完整保留版权声明、许可条件与免责声明。

## Ogg —— 来自 RustAudio/ogg 0.9.1（BSD-3-Clause）

上游文件：`reference/ogg-src/src/{crc.rs,reading.rs,writing.rs,lib.rs}`。
随包许可证：`LICENSES/RustAudio-ogg-BSD-3-Clause.txt`；完整版权声明、BSD-3-Clause
条件与免责声明同时内联在 `THIRD_PARTY.md`、`NOTICE` 与 `ogg/*.mbt` 源码头。
移植文件头不得删除该许可块。

| 上游（Rust） | 本仓库（MoonBit） | 说明 |
|---|---|---|
| `crc::get_tbl_elem` / `lookup_array` | `ogg/crc.mbt`（`crc32_update`、`crc32`、`crc32_page_range_checked`） | 256 项表；测试中保留逐位参考实现；页 CRC 范围检查（C10） |
| `reading::PageParser`（头部、段表、包数据、CRC 校验） | `ogg/page.mbt`（`Page`、`parse_page_at`、`parse_pages`） | 逐步解析器的内存等价物 |
| `reading::OggPage` | `ogg/page.mbt`（`Page`） | 暴露解析字段供 `dump`/`verify` 使用 |
| `reading::BasePacketReader` | `ogg/reading.mbt`（`PacketSetReader`） | 相同状态机：按 serial 缓存页、跨页拼接、首末标志、continuation 检查 |
| `reading::PacketReader` | `ogg/reading.mbt`（`PacketReader`） | 基于内存 `Array[Page]`；相同 `read_packet` 循环 |
| `reading::Packet` | `ogg/reading.mbt`（`Packet`） | `data`、页/流内首末、absgp、校验和、serial |
| `writing::PacketWriter` + `PacketWriteEndInfo` | `ogg/writing.mbt`（`PacketWriter`、`PacketWriteEndInfo`） | 按 serial 累积与刷页规则相同；2026-12-19 加 per-serial ended 与 `write_packet_checked`/`error`/`has_error`/`is_ended`/`to_bytes_checked`（C9），旧 `write_packet -> Unit` 保留签名但记录 sticky error |
| `reading::PacketReader::seek_absgp` | 未移植 | `seek` 命令用页/granule 查找，见下 |
| `async_api` 模块 | 未移植 | 仅内存/CLI |
| `OggReadError` | `ogg/error.mbt`（`OggError`） | 类型化 enum + `describe` |

有意偏差：

- `parse_pages` 作用于内存 `BytesView`；重捕获扫描对应 Rust 的
  `UntilPageHeaderReader`：`OggS` 之前的字节跳过，最后有效页之后的尾部垃圾忽略
  （需要时由 `verify` 作为 finding 报告）。
- MoonBit 中 Ogg 的整数/偏移运算使用 `Int`（32 位）并显式边界检查；CLI 输入另受
  **256 MiB 硬上限**约束（`cmd/main/util.mbt`：`256 × 1024 × 1024 = 268,435,456` 字节）。
  除 `mux` 外的 14 条业务子命令在 `read_input_or_exit` 中**先整读输入文件再检查长度**，
  超过即 `exit 2`、不产生输出；`mux` 不读单个输入文件，不套用该上限。256 MiB 是**压缩
  输入文件**上限，不是 PCM 内存预算（`to-wav` 输出与中间数组无预算）。
- MP4 读取侧（2026-12-19 修复 A1/B10/N1 后）所有 box 长度/偏移与样本表运算改用 Int64
  先检后算；Ogg/MP4 的公开解析入口对畸形输入 fail closed（见下文）。
- 保留的头部类型位会被校验（规范要求为零），Rust 参考实现忽略它们；见 `verify` findings。
- `encode_page` 校验 `header_type` 为完整 Int32 0..255 且仅低 3 位（`0x01`/`0x02`/`0x04`），
  越界值（`0x100`、`-256` 等）返回 `InvalidFlags` 而非截断（C8）；`verify` 增加 grouped 多流
  物理 BOS 排序检查（`late_bos`；chained 合法，B13），findings 带稳定 `code`，与独立 oracle
  对齐。
- 2026-12-19 修复 C10：`crc32_page_range` 对非法范围（`start < 0`、`start > end`、`end > len`）
  显式 abort（不再静默返回 0 或越界索引）；新增 `crc32_page_range_checked` 返回
  `Result[UInt32, OggError]` 供解析路径传播。`verify` 仍只做 Ogg 容器结构校验（N2：不解析
  OpusHead/OpusTags、不校验 Opus 包）。

## WAV —— 来自 ruuda/hound 3.5.1（Apache-2.0）

上游文件：`reference/hound-src/src/{lib.rs,read.rs,write.rs}`。
随包许可证：`LICENSES/ruuda-hound-Apache-2.0.txt`（与根 `LICENSE` 同为 Apache-2.0）；
`wav/wav.mbt`、`wav/write.mbt`、`wav/error.mbt` 文件头保留 hound 的版权与 Apache-2.0 声明。

| 上游（Rust） | 本仓库（MoonBit） | 说明 |
|---|---|---|
| `WavSpec`、`SampleFormat`、`WavReader` 头校验、`Sample::read*` | `wav/wav.mbt` | `WavFile::parse` / `decode_int` / `decode_float`；RIFF 块遍历、fmt/fact/data、PCM 8/16/24/32、float 32/64、EXTENSIBLE、24-in-4 |
| `WavWriter::new_with_spec_ex`、`write_headers`、`write_pcmwaveformat`、`write_waveformatextensible`、`channel_mask`、`update_header`、`Sample::write*` | `wav/write.mbt` | 整文件 `to_bytes`/`encode_wav`；规范布局；无回写（seek-back） |
| `hound::Error`、`FormatError` 检查 | `wav/error.mbt` | 细粒度 `WavError` enum |
| 流式 `Read`/`Write`/`Seek` | 未移植 | 仅内存 `Bytes` API |

有意偏差（详见 `wav/wav.mbt` / `wav/write.mbt` 与 `verification/M6-wav.md`）：

- 支持 64 位 IEEE float（在 hound 32 位 float 路径之外）；
- 写出时对 RIFF 奇数长度块做 pad，读取时容忍；
- 构造函数做主动布局校验（声道/采样率/位宽/容器布局）；`UnsupportedPcmBits` 仅指 tag=1
  且 fmt 为 18/40 字节扩展 WAVEFORMATEX 头时 32 位 PCM 不被接受——16 字节 PCMWAVEFORMAT
  与 `WAVE_FORMAT_EXTENSIBLE`（tag 0xFFFE）均接受 32 位 PCM（C11，2026-12-19 注释/describe
  已对齐实现）；`new_with_layout`/`to_bytes` 原样拷贝样本字节，24-in-4 第四容器字节保留，
  仅 `from_int_samples` 构造时写零，解码忽略该字节；
- 规范写回对未知/多余块**不保真**（未知块丢弃）；
- 没有流式 `WavWriter` API，也没有旧申报中的“块保真逐字节往返”；
- **`block_align` 非整除的畸形 fmt 拒绝（C14，2026-12-19 修复）**：`read_fmt_chunk` 在
  `block_align % channels != 0` 时返回 `WavError::BlockAlignNotMultipleOfChannels(block_align, channels)`，
  不再取整数商猜每样本字节数；已解析/构造的 `frames` 恒等于 `data` 推导值。`WavFile` 仍为
  `pub(all)`，`frames` 字段为兼容保留；`WavFile::checked_frames() -> Result[Int32, WavError]`
  从 `data` 交叉校验，`sample_count()` 也经 `checked_sample_count` 从 `data` 推导。

## 编解码器元数据 —— 依据规范，不是移植

`codec/`（OpusHead、Vorbis 识别头、OpusTags/VorbisComment）按 RFC 7845 §5.1–5.2 与
Vorbis I 规范 §4.2.2/§5.2 实现，不来自 hound 或 Rust `ogg` crate（二者均不实现编解码器头）。
注释/键/UTF-8 与长度边界按 `wav` 无关的测试与真实 fixture 校验。

- `OpusHead.channel_mapping` 对 mapping family 0 返回**物化的** `[0]`（mono）或 `[0, 1]`
  （stereo），其他 family 每声道一项；相关注释已按实现修正（审查 C11）。
- `OpusTags` 读取接受注释列表之后的任意尾随字节（RFC 7845 §5.2 允许的零填充/opaque 数据），
  写入时原样回写（`CommentList.trailing`）；`tag` 改写保留原尾随字节，`remux` 只校验不保留
  （MP4 无对应字段），`to-ogg` 写最小 OpusTags。VorbisComment 仍拒绝 framing 后的多余字节。
  2026-12-19 修复 B1；`codec/comment.mbt`、`mp4/write.mbt`、`cmd/main/cmd_edit.mbt`、
  `vendor/moonopus/opus_head.mbt`。

### Opus TOC 与 Opus 包结构校验（RFC 6716）

M7 新增 `codec/opus_toc.mbt`（`opus_packet_samples`），按 RFC 6716 §3.1（TOC 字节）、
§3.2.1–§3.2.5（code 0–3）与 Figure 5 实现。旧项目把 code-3 帧数字节读作
`data[1] >> 2`；RFC 6716 位图是 MSB-first `|v|p| M |`，即 `v = b >> 7`、
`p = (b >> 6) & 1`、`M = b & 0x3F`。测试覆盖 configs 0–31（帧长表）、code 0–3、
60 ms 包各 v/p 组合（`0xfb 0x03`、`0xfb 0x43`、`0x7b 0x83`、`0x7b 0x43`）、M=0 与
M·帧长 > 120 ms 拒绝。真实 libopus 60 ms / 500 ms / 3 s / 6 s 文件见
`verification/M7-acceptance-60ms.md`。

2026-12-19 修复（审查 A3）：M7 时的 `opus_packet_samples` 只读取 TOC/config/code 与
code-3 的 M 位计算时长，**并未实现**完整的 padding/R5–R7 校验（旧 `PORTING.md` 与本表
“拒绝截断 padding”的表述超出当时实现），`remux` 曾把该时长结果当作包有效性检查。
现在 `opus_packet_samples`（签名不变）对 Opus 包做**完整 RFC 6716 结构校验并返回时长**：
R1–R7（帧数 1..48、总时长 ≤120 ms、code 1 奇数长度、code 2 帧长和、code 3 padding 长度
P≤N−2、CBR 整除、VBR 显式帧长/隐式末帧 ≤1275 等）；`remux` 逐包调用它，`to-ogg` 重建
OpusHead 后再做 codec 校验并逐样本校验 Opus 包。零长 DTX 帧结构合法，允许容器转封装
（不涉及解码）。

## MP4 / Opus-in-MP4 —— ISO/IEC 14496-12 + RFC 7845/dOps

没有移植固定版本的第三方 MP4 实现；`mp4/` 按 ISO Base Media File Format 的 box 定义
（ISO/IEC 14496-12）与 Opus-in-ISOBMFF 的 `Opus`/`dOps` sample entry 定义编写，并用
ffmpeg 生成的 MP4（`testdata/media/opus_60ms_ffmpeg.m4a`）与 ffprobe 交叉验证。

| Box / 行为 | 本仓库 |
|---|---|
| 顶层 `ftyp`、`mdat`、`moov`；`mvhd`、`trak/tkhd`、`edts/elst`、`mdia/mdhd/hdlr`、`minf/smhd/dinf/stbl` | `mp4/write.mbt`（`remux_ogg_opus`）写 ftyp+mdat+moov；`mp4/read.mbt` 解析 ftyp/moov 并跳过未知 box |
| `Opus` sample entry + `dOps`（channels、pre-skip、input rate、output gain、mapping family） | `mp4/write.mbt` 由 Ogg OpusHead 生成；`mp4/read.mbt` 由 dOps 重建 OpusHead |
| `stts`/`stsc`/`stsz`/`stco` 样本表、`sgpd`/`sbgp` roll、`edts/elst` pre-skip | 写侧输出单 chunk 表；读侧接受定长或逐样本 `stsz`、`stco`/`co64`、多段 `stsc` run，忽略 `btrt`/`free`/`udta` |
| Ogg → MP4 包映射 | 音频包逐字节拷贝；末包时长按 Ogg granule 裁剪（与 ffmpeg 自身 remux 行为一致）；`pre_skip` 保留为 `dOps.pre_skip` 与 `elst.media_time` |
| MP4 → Ogg | `demux_mp4_opus` 重建 OpusHead、写最小 OpusTags、拷贝音频包并累计 granule |
| granule / 裁剪 | `stts` = Ogg 各包时长；末包缩短使 `sum(stts) == 最终 Ogg granule`；`mdhd` timescale 48000；`mvhd`/`tkhd`/`elst` 用 1000（ms） |

`codec/opus_packet_samples`（`codec/opus_toc.mbt`）被 MP4 写侧复用，保证同一条 60 ms TOC
修复覆盖两条路径。读取侧（2026-12-19 修复 A1/B10/N1 后）所有 box 长度/偏移与样本表运算
用 Int64 先检后算；拒绝多 `stsd` entry、非 1 的 `description_index`、乱序/越界 `stsc`、
`stco`/`co64` 并存、重复关键 box（`stsd`/`stts`/`stsc`/`stsz`/`stco`/`co64`/`dOps`/`mdhd`/
`hdlr`/…）等；畸形输入返回 `Result` 的 `Err`（`String` 消息，fail closed；不是类型化错误
枚举，见审查 C12）。`dOps`/`OpusHead` 校验一致：family 0 仅 1/2 声道、family 1 ≤8 声道、
非 0 family 的 `stream_count`/`coupled_count`/mapping 约束（S≥1、M≤S、S+M≤255、
mapping 每项 <S+M 或 255）；`to-ogg` 重建 OpusHead 后再做 codec 校验。

## 解码管线 —— 不移植，委托生态

`pipeline/to_wav.mbt` 是新的胶水代码，不是移植的解码器。它先用本项目的 `ogg/` 校验 Ogg
（`@ogg.verify_bytes`、单流非链式、包组装），再按音频头分派，把解码交给纯 MoonBit 包：

- `LL728/moonopus@0.2.2` —— vendored 为主模块子包 `WangYF0829/moonmux/vendor/moonopus`
  （2026-12-19 起；不再声明 registry 依赖）；CELT-only、mono、configs 28–31；
  不支持 SILK/hybrid/stereo（`to-wav` 以 exit 1 拒绝）、**DTX/空帧（PLC）**、Ogg 串联与多流
  复用（`vendor/moonopus/README.md`）。本地补丁（见 `vendor/README.md`）：M7 的 RFC 6716
  code-3 位序；2026-12-19 的 `output_gain`（Q7.8 dB，RFC 7845 §5.1，B3）、granule 全程
  Int64 校验（B4）、`OpusHead` 尾随字节容忍（B1）。
- `LL728/moonvorbis@0.1.4` —— 2026-12-19 起以 vendored 副本放在
  `vendor/moonvorbis/`，作为主模块子包 `WangYF0829/moonmux/vendor/moonvorbis`
  （不再是独立 workspace/registry 依赖；支持 stereo）。本地补丁：`BitReader`
  有界索引/overrun（A2）、`decoder`/`vorbis_setup`/
  `vorbis_info`/`mapping`/`codebook` 越界与引用校验、`vorbis_comment` 长度回绕、
  `vorbis_stream.trim_to_granule` 改为 `Result`：granule 比实际解码多出 ≤8192 帧
  （Vorbis 最大块大小）时视为合法编码器尾部 padding，裁到实际解码长度（与 ffmpeg 一致：
  实测 ffmpeg/libvorbis 的 3.794 s 文件 granule 167315、双方实际都解码 166400 帧）；超过
  8192 帧、声道不等长、无 granule、链式与多流报错（B5）。**残留限制**：小于等于 8192 帧
  的删包缺口（如 44032 vs granule 44100）与合法尾部 padding 仅凭 Ogg granule 不可区分，
  不会被拒绝；此项只能部分修复。解码算法与 stereo 范围不变，样本差异与性能不变。

`to-wav` 的容器前置校验只由 `ogg/verify` 完成（**N2：只校验 Ogg 容器结构，不解析 codec、
不校验 Opus 包**）；随后 `pipeline` 在调用 decoder 前做防御性预检：Opus 空包由 `pipeline`
返回 Err、载荷 ≤1 字节的 DTX/空帧由 `moonopus` 返回 Err（不输出静音、不做 PLC 隐藏）；
Vorbis 检查 comment/setup 头 magic 与最小长度、空音频包、音频区 header 位，以及超出
8192 帧容忍界限的 granule 超长（A2/B5）。WAV 编码使用项目自己的 `wav/` 写侧
（`WavFile::from_int_samples`）。
解码器覆盖上限以 exit 1 消息暴露；见 README 与 M8 报告。真实素材验证（M8）表明：Opus
解码速度和精度可接受；Vorbis 解码很慢（真实 3.77 s stereo 约 84 s）且与 ffmpeg 有样本差异。

## 未移植

- `reading::PacketReader::seek_absgp`（CLI `seek` 是 `cmd/main/cmd_trim.mbt` 里的页/granule
  查找，不是该方法的移植）。
- 流式 `WavWriter`/`WavReader` API、2 GiB 流式上限（全部整文件读入内存；另见 256 MiB
  压缩输入硬上限：除 `mux` 外 14 条业务子命令先整读再检查，超过 exit 2；`mux` 不套用该上限）。
- Opus-in-MP4 之外的 MP4 box（视频、AAC、fragment 等）；单音轨 Opus remux 之外的 MP4
  写/编辑；Vorbis setup gate v3；Opus/Vorbis 之外的解码；Opus DTX/空帧（PLC）解码。
- 旧申报中的独立 `manifest/` 公共模块、增量 `PageReader`、Ogg 页级补丁、granule 二分
  `seek`、坏页重同步预算、WAV 块保真往返、`to-wav` gate v3 内存/CPU 预算等（见 M8 报告 §4）。
