# M6 — WAV（RIFF/WAVE）移植与验证记录

> 日期：2026-12-17 · 工具链：moon `0.1.20261207` / moonc `v1.0.0-rc2+ca74ebe6d`
> 参考：ruuda/hound 3.5.1（Apache-2.0，commit `9a11bf0f8229e6f990b4365b1332c9aec5317d9d`，`reference/hound-src/`）
> 证据日志：`verification/logs/wav-oracle-check.txt`（当前）、`verification/logs/test.log`（全量 120 条）；WAV 补测：`verification/logs/wav_porter_test.log`（81 条）、`verification/logs/wav_porter_oracle.log`、`verification/logs/wav_porter_check.log`、`verification/logs/wav_porter_fmt.log`
> · 2026-12-19 核查并修复（审查 C11/C14）：WAV 注释/describe 已与实现对齐；解析 `fmt` 新增
>   `block_align % channels != 0` 拒绝（`WavError::BlockAlignNotMultipleOfChannels`）、
>   `WavFile::checked_frames()` 与从 `data` 推导的 `sample_count()`。WAV 测试由 81 条增加
>   （新增 block_align/checked_frames 负例；最终条数以 M9/日志为准）。§2 的 81/81 为修复前基线。

## 1. 交付内容

| 文件 | 内容 | hound 参考 |
|---|---|---|
| `wav/wav.mbt` | `SampleFormat`、`WavSpec`、`WavFile`、RIFF 遍历（fmt/fact/data/未知块跳过、奇数填充）、PCM 8/16/24/32、IEEE float 32/64、EXTENSIBLE（SubFormat GUID、channelMask、validBits 回退）、24-in-4、`decode_int`/`decode_float`、`default_channel_mask` | `src/lib.rs`、`src/read.rs` 的 WavReader/格式校验/样本读取 |
| `wav/write.mbt` | 规范写侧：`new`/`new_with_layout`/`from_int_samples`/`from_float_samples`/`to_bytes`/`encode_wav`；PCMWAVEFORMAT vs 40 字节 EXTENSIBLE 布局、channelMask、RIFF pad、范围/溢出校验 | `src/write.rs` 的 WavWriter/new_with_spec_ex/write_*、`src/lib.rs` 的 Sample::write* |
| `wav/error.mbt` | `WavError` 枚举（Truncated/BadRiffTag/…/SampleOutOfRange 等）+ `describe` | hound `Error` 分类的细粒度化 |
| `wav/wav_samples_test.mbt` | 22 条黑盒测试：16 个真实/合成样本、全格式解码、写路径、错误路径、roundtrip 语料（`write_roundtrip_file` 写 `testdata/wav/roundtrip/`） | — |
| `wav/wav_write_test.mbt` | 22 条写侧测试：14 个 WRITE_CASES 的构造→编码→头字节断言→回读→样本/元数据一致→幂等；hound 24-in-4 字节级一致；写侧错误（范围/布局/溢出）/特殊 float64/公共结构体不变量 | hound `src/write.rs`、`s24_wav_write`、`wide_write_should_signal_error` |
| `wav/wav_edges_test.mbt` | 17 条正向边界测试：奇数块 pad、奇数 data 长度、零帧 data、重复 fmt（后者生效）、fact、多 data/尾部块忽略、RIFF size 不可信、24-in-4 高字节忽略、16-byte fmt 的 32-bit PCM、WAVE_FORMATEX 24-bit、float tag3 32/64、EXT validBits 回退 | hound `src/read.rs` 边界语义 + 规范扩展 |
| `wav/wav_errors_test.mbt` | 20 条错误路径测试：逐项断言 `WavError` 变体，含 64 个确定性伪随机坏缓冲 + 对有效文件逐字节变异不 panic | hound `Error`/格式校验 + fail-closed |

第三方依赖：`wav/` **零依赖**（`wav/moon.pkg` 仅在 `for "test"` 中导入 `moonbitlang/x/fs` 用于读写 fixture）。

## 2. 自动化测试（81/81）

```
moon test --deny-warn --target native -p wav
→ Total tests: 81, passed: 81, failed: 0
```

覆盖：
- **16 个 hound testsamples 全部解析**（与 `reference/hound-src/testsamples` 逐字节相同）：`pcmwaveformat-*`、`waveformatex-*`（16/18 字节 fmt、extra 块、LIST 跳过、bogus RIFF size 容忍）、`waveformatextensible-*`（24bit-192k、24-in-4、32bit、float、validBits=0 回退）、`nonstandard-01/02`、`pop.wav` 等；逐文件断言 channels/rate/bits/container/frames/format tag/mask、前若干样本值、全量数据哈希（oracle 提供）、解码覆盖。
- 写路径：`from_int_samples`/`from_float_samples` 14 个 WRITE_CASES（PCM 8/16/24/32、24-in-4、多声道、自定义/默认 channel mask、float32/64），写→读采样/规格一致；规范编码的幂等性。
- 错误路径（`wav_errors_test.mbt`，20 条）：空输入/短输入、坏 RIFF/WAVE tag、0 声道、0 bits、bits 非 8 倍数、bits 超出容器、byte_rate 不一致（含 u32 溢出）、非法 format tag、PCM fmt 长度 14/20、WAVE_FORMATEX 的 32-bit PCM 拒绝/24-bit 接受、非法 float 长度/cbSize/bits、EXT 长度 <40、cbSize≠22、未知 GUID（完整 16 字节比较）、validBits 越界/不支持、fact 长度/截断、data 长度非样本/声道整数倍、截断 fmt/data/chunk、以及 64 个确定性伪随机坏缓冲 + 对有效文件逐字节变异均不 panic → 逐项 `assert_eq` 到精确 `WavError` 变体。
- 正向边界（`wav_edges_test.mbt`，17 条）：奇数长度未知块（含非零 pad）、奇数 data 长度（有/无 pad）、零帧 data、重复 fmt 后者生效、fact（4/8 字节、0xFFFFFFFF、data 后忽略）、多 data 只取第一个、尾部垃圾忽略、RIFF size 0/44/46/1000/0xFFFFFFFF 均不参与校验、data 声明长度小于物理长度、16-byte PCMWAVEFORMAT 32-bit、18-byte WAVE_FORMATEX 24-bit（cbSize 忽略）、40-byte PCM fmt、tag 3 的 32/64-bit、validBits=0 回退、24-in-4 第 4 字节非零仍只取低 24 位。
- 写侧（`wav_write_test.mbt`，22 条）：14 个 WRITE_CASES 均断言 `to_bytes` 头字节（fmt 长度/tag/block_align/byte_rate/container bits/validBits/cbSize/channelMask/GUID/data 长度/RIFF 大小/pad）、回读元数据、解码样本与输入逐值相等、再次编码幂等；另断言 24-in-4 输出与 hound 样本逐字节相同、`encode_wav`/`new`/`from_int_samples` 一致、写侧错误（SampleOutOfRange、IncompleteFrame、InvalidChannelCount、InvalidSampleRate、UnsupportedSampleBits、UnsupportedContainerLayout、BlockAlignOverflow、ByteRateOverflow、InvalidSampleFormat）、float64 特殊值（-0.0/±1e300/1e-300）位级往返、公共结构体字面量不变量在 encode/decode 时重新校验。

## 3. 独立 oracle 差分验证：全部 PASS

独立 oracle：`tools/oracle/wav_oracle.py`（纯 Python 标准库，按 RIFF 规范独立解析/编码，不使用 hound 或本库代码）。

```
D:\Miniconda\python.exe tools\oracle\wav_oracle.py --check
→ RESULT: PASS (fixtures 16/16, fuzz rejected 6/6, roundtrip 14/14;
   roundtrip files are byte-identical to the oracle encoder)
```

| 检查 | 内容 | 结果 |
|---|---|---|
| fixture 对账 | 16 个 WAV 的元数据/数据哈希/样本值与 oracle `expected.json` 一致；fixture 与 `reference/hound-src/testsamples` 字节相同 | 16/16 |
| fuzz 语料 | 6 个损坏/恶意 WAV（越界 chunk 声明、0 bits、截断、OOM 声明等）全部被拒绝且无 panic | 6/6 |
| 写路径对账 | MoonBit 测试写出的 14 个 canonical 文件与 oracle 自己编码的结果 **逐字节相同** | 14/14 |

- `expected.json`（33.5 KB）由 oracle 生成；fuzz 语料在 `testdata/wav/fuzz/`；roundtrip 输出在 `testdata/wav/roundtrip/`（测试运行时由 `wav_samples_test.mbt` 的 `write_roundtrip_file` 生成，已 gitignore；`--check` 前需先跑 `moon test -p wav`）。`wav_write_test.mbt` 只在内存中验证同一批 WRITE_CASES，不写盘，因此两套测试不会互相覆盖。
- 真实文件字节副本在 `testdata/wav/`（16 个，来自 hound 的 `testsamples/`，Apache-2.0，已署名）。

## 4. CLI 实际使用

`info` 已接入 WAV（与 Ogg 同一命令）：

```
$ main.exe info testdata\wav\waveformatextensible-24bit-4byte-48kHz-stereo.wav
file: testdata\wav\waveformatextensible-24bit-4byte-48kHz-stereo.wav
size: 84 bytes
container: wav
format: PCM (integer)
channels: 2
sample_rate: 48000
bits_per_sample: 24
container_bits: 32
channel_mask: 0x3
frames: 2
duration: 0.000 s

$ main.exe info testdata\wav\pop.wav --json
{"file":"testdata\\wav\\pop.wav","size":268,"container":"wav","format":"pcm","channels":1,
 "sample_rate":44100,"bits_per_sample":16,"container_bits":16,"channel_mask":1,
 "frames":100,"duration_ms":2}
```

未实现的部分（明确登记）：WAV 的 `verify` 子命令（目前只做 `info`；WAV 解析错误会让 `info` 以 exit 1 返回）；WAV 写命令（当前通过 MoonBit API 写路径 + oracle 验证，没有 CLI 写 WAV 的命令）。

## 5. 与 hound 的差异（有意/已知）

1. **整文件内存 API**，不是流式 `WavReader`/`WavWriter`（无 `Read`/`Write`/`Seek`）；`to_bytes` 一次性构造规范文件，替代 hound 的回填 header。
2. **扩展支持**：IEEE float 64 位；24-in-4 容器保持（按 hound 样本语义）；RIFF 奇数块填充（规范要求；hound 的流式 reader 不实现 pad；本实现读时容忍并写时补齐）；EXTENSIBLE `validBits=0` 回退等按 hound 行为。
3. **更主动的布局校验**：`WavFile::new*` 在构造时拒绝非法 channels/rate/bits/container/overflow；`to_bytes` 的 chunk 布局由 `plan_layout` 预先决定。
4. **规范写侧不保块**：不保留原文件的 fmt 原始字节、LIST/fact/尾部块、tag 选择；读后可重新编码为 canonical 形式。**未实现**旧库的“块保真逐字节 `to_bytes`”承诺；这一点在 `wav/write.mbt` 注释中写明。
5. `WavError` 是细粒度枚举（旧 hound 为 `FormatError(&str)` / `IoError` 两态）；`describe` 保留信息。
6. 不支持 WAV 的 RF64/W64、压缩格式（ADPCM 等）、多 data chunk 合并（按规范只取第一个 data；hounds 行为同系列）——超出 hound 范围的均不做。
7. **注释/文档口径（审查 C11，2026-12-19 已对齐）**：① `new_with_layout`/`to_bytes` **原样拷贝样本字节**，24-in-4 第 4 容器字节保留（解码忽略，匹配 hound `read_le_i24_4`），仅 `from_int_samples` 构造时写零；② `UnsupportedPcmBits` 仅指 tag=1 且 fmt 为 18/40 字节扩展 WAVEFORMATEX 头时 32 位 PCM 被拒——16 字节 PCMWAVEFORMAT 与 `WAVE_FORMAT_EXTENSIBLE` 的 32 位 PCM 均被接受（`waveformatextensible-32bit-48kHz-stereo.wav` fixture 实测 `info` 成功、bits=32）；③ `new_with_layout` 的布局校验覆盖声道/采样率/位宽/容器与 `data.length() % block_align`（`IncompleteFrame`）。
8. **`block_align` 非整除 / `WavFile.frames`（审查 C14，2026-12-19 已修复）**：`wav/wav.mbt` 的 `read_fmt_chunk` 在 `block_align % channels != 0` 时返回 `WavError::BlockAlignNotMultipleOfChannels(block_align, channels)`（新增枚举变体，describe 为 `block align N is not a multiple of the channel count M`），不再用整数商猜每样本字节数；PoC（3ch、`block_align=5`、bits=8、data=30；`block_align=8`、bits=16、data=48）现均 `exit 1`。已解析/构造的 `frames` 恒等于 `data` 推导值。`WavFile` 仍为 `pub(all)`，`frames` 为兼容保留的公开字段（手工字面量可携带陈旧值）；新增 `WavFile::checked_frames() -> Result[Int32, WavError]` 从 `data` 交叉校验，`sample_count()` 改为经 `checked_sample_count` 从 `data` 推导（不再依赖 `frames`）。`decode_*`/`to_bytes` 本就不依赖 `frames`，无越界路径。

## 6. 局限 / 未完成

- 未用 ffmpeg/ffprobe 对 WAV 做外部工具对账（WAV 侧目前只有独立的 `wav_oracle.py` 对账；ffmpeg 已在 2026-12-17 晚安装于 `../ffmpeg/bin`，但本里程碑未跑 WAV 的 ffmpeg 对账；Ogg 侧已确认，见 `M0-oracle.md` §11）。
- 未做覆盖率引导的 fuzz；已有 6 个 oracle fuzz 语料 + `wav_errors_test.mbt` 的 64 个确定性伪随机坏缓冲与逐字节变异冒烟。
- 没有 WAV `verify`/写命令的 CLI；没有流式写（`WavWriter` 增量）API。
- 未在 wasm-gc/js 目标测试（`supported_targets` 目前只有 native）。
- 未测超大文件（>2 GiB）与极端 channel 数（仅到 4 声道 + 默认 mask 覆盖；`from_int_samples` 可构造更多声道但未逐一验证）。
- 注：CLI 输入另有 256 MiB 硬上限（除 `mux` 外 14 条业务子命令，先整读再检查，超过 exit 2），该上限是压缩输入文件上限，不是 PCM 预算；详见 README。

## 7. 复现

```powershell
Set-Location <repo>
$env:MOON_HOME = '<workspace>\.mooninstall\extracted'
$moon = '<workspace>\.mooninstall\extracted\bin\moon.exe'
& $moon check --deny-warn --target native -p wav
& $moon fmt --check
& $moon test --deny-warn --target native -p wav
& 'D:\Miniconda\python.exe' tools\oracle\wav_oracle.py --check
```

补测（wav-porter）实测：`moon check -p wav --deny-warn` 退出 0；`moon fmt --check` 退出 0；`moon test -p wav --deny-warn` → `Total tests: 81, passed: 81, failed: 0`；`wav_oracle.py --check` → `RESULT: PASS (fixtures 16/16, fuzz rejected 6/6, roundtrip 14/14; ...)`。日志见 `verification/logs/wav_porter_*.log`；其中 `wav_porter_oracle.log` 与首轮 `wav-oracle-check.txt` 逐字节相同（SHA-256 `4DD11CD3A2F06A215BC759397BA2AAB4601201A3581E74F45D98B1F9E35C7F1F`）。

补测新增的 3 个测试文件与 lead 首轮的 `wav_samples_test.mbt` 合计 22 + 22 + 20 + 17 = 81 条；`wav_samples_test.mbt` 未改动，roundtrip 文件仍由其中 `write_roundtrip_file` 写入，新增的 `wav_write_test.mbt` 不写盘，无同名 helper 冲突。
