# 移植台账

本文件记录移植行为与上游实现的对应关系。上游快照与许可证在 `reference/`；精确提交与
压缩包哈希在 `reference/SOURCES.json`。

## Ogg —— 来自 RustAudio/ogg 0.9.1（BSD-3-Clause）

上游文件：`reference/ogg-src/src/{crc.rs,reading.rs,writing.rs,lib.rs}`。

| 上游（Rust） | 本仓库（MoonBit） | 说明 |
|---|---|---|
| `crc::get_tbl_elem` / `lookup_array` | `ogg/crc.mbt`（`crc32_update`、`crc32`） | 256 项表；测试中保留逐位参考实现 |
| `reading::PageParser`（头部、段表、包数据、CRC 校验） | `ogg/page.mbt`（`PageHeader`、`Page::parse`、`parse_pages`） | 逐步解析器的内存等价物 |
| `reading::OggPage` | `ogg/page.mbt`（`Page`） | 暴露解析字段供 `dump`/`verify` 使用 |
| `reading::BasePacketReader` | `ogg/reading.mbt`（`PacketSetReader`） | 相同状态机：按 serial 缓存页、跨页拼接、首末标志、continuation 检查 |
| `reading::PacketReader` | `ogg/reading.mbt`（`PacketReader`） | 基于内存 `Array[Page]`；相同 `read_packet` 循环 |
| `reading::Packet` | `ogg/reading.mbt`（`Packet`） | `data`、页/流内首末、absgp、校验和、serial |
| `writing::PacketWriter` + `PacketWriteEndInfo` | `ogg/writing.mbt`（`PacketWriter`、`PacketWriteEndInfo`） | 按 serial 累积与刷页规则相同 |
| `reading::PacketReader::seek_absgp` | 未移植 | `seek` 命令用页/granule 查找，见下 |
| `async_api` 模块 | 未移植 | 仅内存/CLI |
| `OggReadError` | `ogg/error.mbt`（`OggError`） | 类型化 enum + `describe` |

有意偏差：

- `parse_pages` 作用于内存 `BytesView`；重捕获扫描对应 Rust 的
  `UntilPageHeaderReader`：`OggS` 之前的字节跳过，最后有效页之后的尾部垃圾忽略
  （需要时由 `verify` 作为 finding 报告）。
- MoonBit 中所有整数/偏移运算使用 `Int`（32 位）并显式边界检查；文件大小限制由 CLI
  文档说明。
- 保留的头部类型位会被校验（规范要求为零），Rust 参考实现忽略它们；见 `verify` findings。

## WAV —— 来自 ruuda/hound 3.5.1（Apache-2.0）

上游文件：`reference/hound-src/src/{lib.rs,read.rs,write.rs}`。

| 上游（Rust） | 本仓库（MoonBit） | 说明 |
|---|---|---|
| `WavSpec`、`SampleFormat`、`WavReader` 头校验、`Sample::read*` | `wav/wav.mbt` | `WavFile::parse` / `decode_int` / `decode_float`；RIFF 块遍历、fmt/fact/data、PCM 8/16/24/32、float 32/64、EXTENSIBLE、24-in-4 |
| `WavWriter::new_with_spec_ex`、`write_headers`、`write_pcmwaveformat`、`write_waveformatextensible`、`channel_mask`、`update_header`、`Sample::write*` | `wav/write.mbt` | 整文件 `to_bytes`/`encode_wav`；规范布局；无回写（seek-back） |
| `hound::Error`、`FormatError` 检查 | `wav/error.mbt` | 细粒度 `WavError` enum |
| 流式 `Read`/`Write`/`Seek` | 未移植 | 仅内存 `Bytes` API |

有意偏差（详见 `wav/wav.mbt` / `wav/write.mbt` 与 `verification/M6-wav.md`）：

- 支持 64 位 IEEE float（在 hound 32 位 float 路径之外）；
- 写出时对 RIFF 奇数长度块做 pad，读取时容忍；
- 构造函数做主动布局校验；
- 规范写回对未知/多余块**不保真**（未知块丢弃）；
- 没有流式 `WavWriter` API，也没有旧申报中的“块保真逐字节往返”。

## 编解码器元数据 —— 依据规范，不是移植

`codec/`（OpusHead、Vorbis 识别头、OpusTags/VorbisComment）按 RFC 7845 §5.1–5.2 与
Vorbis I 规范 §4.2.2/§5.2 实现，不来自 hound 或 Rust `ogg` crate（二者均不实现编解码器头）。
注释/键/UTF-8 与长度边界按 `wav` 无关的测试与真实 fixture 校验。

### Opus TOC（RFC 6716）

M7 新增 `codec/opus_toc.mbt`（`opus_packet_samples`），按 RFC 6716 §3.1（TOC 字节）、
§3.2.1–§3.2.5（code 0–3）与 Figure 5 实现。旧项目把 code-3 帧数字节读作
`data[1] >> 2`；RFC 6716 位图是 MSB-first `|v|p| M |`，即 `v = b >> 7`、
`p = (b >> 6) & 1`、`M = b & 0x3F`。测试覆盖 configs 0–31（帧长表）、code 0–3、
60 ms 包各 v/p 组合（`0xfb 0x03`、`0xfb 0x43`、`0x7b 0x83`、`0x7b 0x43`），并拒绝
M=0、M·帧长 > 120 ms 与截断 padding。真实 libopus 60 ms / 500 ms / 3 s / 6 s 文件见
`verification/M7-acceptance-60ms.md`。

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

`codec/opus_toc.mbt` 被 MP4 写侧复用，保证同一条 60 ms TOC 修复覆盖两条路径。
读取侧校验所有 box 长度/偏移、样本计数与 `stts`/`stsz` 一致性；畸形输入返回类型化错误
（fail closed）。

## 解码管线 —— 不移植，委托生态

`pipeline/to_wav.mbt` 是新的胶水代码，不是移植的解码器。它先用本项目的 `ogg/` 校验 Ogg
（verify、单流、包组装），再按音频头分派，把解码交给纯 MoonBit 包：

- `LL728/moonopus@0.2.2` —— vendored 于 `vendor/moonopus`，含 RFC 6716 code-3 位序补丁
  （见 `vendor/README.md`）；CELT-only、mono、configs 28–31。
- `LL728/moonvorbis@0.1.4` —— registry 依赖（支持 stereo）。

WAV 编码使用项目自己的 `wav/` 写侧（`WavFile::from_int_samples`）。解码器覆盖上限以
exit 1 消息暴露；见 README 与 M8 报告。真实素材验证（M8）表明：Opus 解码速度和精度
可接受；Vorbis 解码很慢（真实 3.77 s stereo 约 84 s）且与 ffmpeg 有样本差异。

## 未移植

- `reading::PacketReader::seek_absgp`（CLI `seek` 是 `cmd/main/cmd_trim.mbt` 里的页/granule
  查找，不是该方法的移植）。
- 流式 `WavWriter`/`WavReader` API、2 GiB 流式上限（全部整文件读入内存）。
- Opus-in-MP4 之外的 MP4 box（视频、AAC、fragment 等）；单音轨 Opus remux 之外的 MP4
  写/编辑；Vorbis setup 校验；Opus/Vorbis 之外的解码。
- 旧申报中的独立 `manifest/` 公共模块、增量 `PageReader`、Ogg 页级补丁、granule 二分
  `seek`、坏页重同步预算、WAV 块保真往返、`to-wav` gate v3 内存/CPU 预算等（见 M8 报告 §4）。
