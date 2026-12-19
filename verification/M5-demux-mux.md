# M5 — `demux` / `mux` 包级往返验证

> 日期：2026-12-17 · 工具链：moon `0.1.20261207` / moonc `v1.0.0-rc2+ca74ebe6d`
> 证据日志：`verification/logs/demux-mux.txt` · 脚本：`tools/verify_demux_mux.py`
> 实现：`cmd/main/cmd_demux_mux.mbt`（CLI 解析在 `cli/cli.mbt`）
> · 2026-12-19 更新：输出改为 staging + 原子 rename（不覆盖已存在目标）；manifest 文件名校验
>   拒绝 Windows 保留名/尾点/非法字符；路径支持 UNC 与 `\\?\` 长路径；`mux` 输出拒绝与
>   manifest/包文件别名；负例由 9 增至 10。脚本现为 **115 次调用 / 1456 断言**（含 oracle
>   packet SHA-256 对账，V6）；最终数字以 lead 实测日志为准。

## 1. 命令契约

```text
moonmux demux <input.ogg> <outdir>   # <outdir> 必须不存在
moonmux mux <dir> <output.ogg>       # <output.ogg> 必须不存在
```

`demux`：
1. 读入（≤256 MiB，`read_input_or_exit` 先整读再检查，超过 exit 2）→ `verify_bytes`，
   **只要有 error 就 exit 1，不创建任何输出目录**；warning（垃圾字节等）允许。
2. `parse_pages` + `packets_of_pages` + `group_streams`（按首次出现顺序）。
3. 先在同级 staging 临时目录写 `<outdir>/s<N>/NNNNNN.bin`（每个包一个文件，6 位序号）+
   `<outdir>/manifest.txt`，写完整后一次性原子 rename 发布；目标目录已存在即 exit 2（不覆盖）。
4. 输出/输入关系：`outdir` 不得是输入文件的别名（规范化路径/大小写/分隔符/`.`/`..`/硬链接
   identity），否则 exit 2；禁止 in-place。
5. 退出码：0 成功；1 输入校验失败；2 用法/IO/输出目录已存在/别名/写失败。

`mux`：
1. 读 `<dir>/manifest.txt` 并严格校验：头 `moonmux-demux v1`；流序号从 1 连续；`serial`/`packets` 合法；每行 4 个字段；包数与声明一致；长度/粒度/`end_page` 合法；重复 serial 拒绝。包文件名必须是裸名：拒绝 `/`、`\`、`:`、`..` 路径穿越与 `<>"|?*`、控制字符；2026-12-19 起还拒绝 Windows 保留设备名 `CON`/`PRN`/`AUX`/`NUL`/`COM1–9`/`LPT1–9`（含扩展名、大小写不敏感）与尾点/尾空格，报 `unsafe packet file name`（解析阶段 exit 1）。
2. 读取每个包文件并核对 manifest 长度（不符 → exit 1；缺文件/IO 错误 → exit 2）。
3. `PacketWriter` 重建：**先按 manifest 顺序为每条流写 BOS 页**（单包流用 `EndStream`；多包流首包按 `end_page` 或“多流时强制 EndPage”结束 BOS 页），**再逐流写其余包**，按 `end_page` hint 调 `EndPage`，末包 `EndStream`。
4. 生成后先 `verify_bytes`（有 error 即拒绝写出；2026-12-19 起含物理 BOS 排序），再经同目录
   临时文件 + 原子 rename 发布输出；输出已存在或 `output` 别名到 manifest/任一包文件 →
   exit 2（不覆盖）。
5. 退出码：0 成功；1 manifest/数据错误；2 用法/IO/输出已存在/输出别名/写失败。

### Manifest（`moonmux-demux v1`）

```text
moonmux-demux v1
stream 1 serial=1647431420 packets=303
000000.bin 19 0 1
000001.bin 61 0 1
000002.bin 273 48000 0
...
```

每包一行：`<file> <length> <absgp> <end_page>`。

- `absgp`：该包结束页的 granule（即 `Packet::absgp_page`）。
- `end_page`：**不是** RFC 的 `last_in_page` flag，而是由原页 lacing 计算的 EndPage 提示 = “该包是原页上最后一个完成的包”（`#segments < 255` 的累计计数）。这样即使原页以一个跨页 partial 包结尾（此时 RFC `last_in_page=false`），也能在 mux 时先 flush 该页，保留该包的 granule。例：`cross_page_packet.ogg` 的包 granule `[1,42,42]` 在 remux 后仍为 `[1,42,42]`（首包原 `last_in_page=false`）。

## 2. 往返验证：PASS（13 个 valid/warning-only fixture + 10 个负例；115 调用 / 1456 断言）

```
D:\Miniconda\python.exe tools\verify_demux_mux.py
→ RESULT: PASS (13 round-trips + 10 negative cases; 1456 assertions, 115 commands)
```

脚本对 `fixtures.json` 中 `expected_valid=true` 的 **13** 个 fixture（9 valid + 4 warning-only）逐一：
1. `demux` → 0；`mux` → 0；
2. 独立 oracle `ogg_oracle.py --check remux.ogg` → exit 0（全部被接受为 valid）；本库 `verify --json` → `ok:true`；
3. 再 `demux remux.ogg`，逐流比较 **serial 列表、包数、每个包字节、每个包 absgp（granule）**；
4. 对照原文件报告是否逐字节相同、页数变化、`end_page` hint 变化。

实测结果（完整表见 `verification/logs/demux-mux.txt`）：

| fixture | 包数 | oracle | 逐字节相同 | 页数 原→新 | end_page hint 变化 |
|---|---|---|---|---|---|
| multi_stream.ogg | 7 | OK | 否（重排交织） | 5→6 | 1 |
| chained.ogg | 5 | OK | 否（重组为 grouped） | 4→5 | 1 |
| zero_len_packet.ogg | 6 | OK | **是** | 1→1 | 0 |
| max_page.ogg | 255 | OK | **是** | 1→1 | 0 |
| max_payload_page.ogg | 1 | OK | **是** | 2→2 | 0 |
| cross_page_packet.ogg | 3 | OK | 否（3→2 页） | 3→2 | 0 |
| trailing_junk.ogg | 1 | OK | 否（垃圾被丢弃） | 1→1 | 0 |
| leading_junk.ogg | 1 | OK | 否（垃圾被丢弃） | 1→1 | 0 |
| junk_between_pages.ogg | 2 | OK | 否（垃圾被丢弃） | 2→2 | 0 |
| empty_page.ogg | 3 | OK | 否（空页被丢弃） | 3→2 | 0 |
| warn_granule.ogg | 1 | OK | 否（granule 异常页规范化） | 2→1 | 0 |
| **opus_sample.opus** | 303 | OK | **是**（66,581 B 逐字节） | 9→9 | 0 |
| **vorbis_sample.ogg** | 48 | OK | **是**（7,742 B 逐字节） | 3→3 | 0 |

关键结论：
- **13/13** 的 remux 输出被独立 oracle 与其他校验判定为有效；包字节、包数、serial、每包 granule 全部保持。
- **5 个** fixture 与原文件逐字节相同（含两个真实样本 `opus_sample.opus`、`vorbis_sample.ogg`，以及 `max_page`、`zero_len_packet`、`max_payload_page`）——即真实文件在 `demux → mux` 后**完全无损**。
- 其余差异都是已定义的规范化：物理交织/链式顺序、空页、垃圾字节、granule 异常页不保留（见 §4）。
- `cross_page_packet` 3→2 页但 granule `[1,42,42]` 保持（`end_page` hint 机制生效）。

### 负例（10 个，全部 PASS）

| 用例 | 期望 | 实测 |
|---|---|---|
| `demux bad_crc.ogg <newdir>` | exit 1 且不创建输出目录 | 通过 |
| `demux` 到已存在目录 | exit 2 | 通过 |
| `mux` 输出已存在（不覆盖） | exit 2 | 通过 |
| `mux` 目录无 manifest | exit 2 | 通过 |
| manifest 头错误 | exit 1，不写输出 | 通过 |
| 包文件名 `../000000.bin`（路径穿越） | exit 1，不写输出 | 通过 |
| manifest 长度比文件多 1 | exit 1，不写输出 | 通过 |
| 包文件被删除 | exit 2，不写输出 | 通过 |
| `demux` 1 个参数（第 9 条）/ `mux` 3 个参数（第 10 条） | exit 2 | 通过 |

另：M5 脚本的负例表覆盖上表；2026-12-19 新增的保留名（`NUL`/`CON`/`foo.` 等）、UNC/`\\?\`/
长路径、输出别名/in-place、原子写不留半成品等定向用例在 `cmd/main` 新测试与
`tools/verify_edgecases.py` 中覆盖（见 M9 §8）。`verify_demux_mux.py` 同时对 demux manifest
的 packet SHA-256 与独立 oracle 报告对账（V6），不再只依赖同源 CLI 比较。

另：`cli/cli_wbtest.mbt` 新增 1 条（共 6 条 CLI 测试）覆盖 demux/mux 两参数解析、缺参/多参、`--json` 拒绝、`--help`、usage 文本。

## 3. 设计权衡 / 已知差异

1. **不保留物理页顺序**：mux 输出固定为 “所有 BOS 页（manifest 流顺序）→ 逐流剩余包”。因此：
   - 交织多流（`multi_stream`）会重排为 grouped；
   - 链式（`chained`）会变成 BOS 页前置的 grouped 流，不再保持 chained 顺序；
   - 空页（`empty_page`）不输出；
   - 垃圾字节（leading/trailing/inter-page junk）被丢弃；
   - `warn_granule` 的异常页 granule 被规范化。
   以上仍为合法 Ogg（oracle、`verify` 均接受），包级语义不变。
2. **不逐字节保真**：`mux` 的页面切分由 `PacketWriter` 决定；对非规范输入（跨页 partial、首包未结束的 BOS 页等）页边界可能不同。真实 Opus/Vorbis 文件与 5 个规范 fixture 逐字节一致。
3. **零包流**：`demux` 能写出 `packets=0` 的流；`mux` 明确拒绝（exit 1， “empty streams are not supported by mux”）。oracle 语料无此输入；未实现空 BOS|EOS 页重建。
4. **manifest 不是旧库格式**：新格式固定 4 字段 + 严格校验（拒绝重复 serial、路径穿越、长度不符）；不兼容旧 `manifest.txt`。
5. **大输入**：全内存（输入上限 256 MiB）；未测超大文件/极多流；不测 RLE/稀疏写。
6. （历史）M5 时 CLI 只做 `demux`/`mux`；`cat`/`split`/`extract`/`tag`/`seek`/`chop` 已在 M7/M8 实现并验证。
7. 2026-12-19 起：manifest 文件名拒绝 Windows 保留名/尾点/非法字符；路径支持 UNC 与 `\\?\`
   扩展形式（绝对路径 ≥240 字符自动转换，>260 字符长路径可工作）；`demux`/`mux`/`split` 不
   覆盖已有目标并改为 staging + 原子 rename；`mux` 的 output 不得与 manifest/包文件同文件。

## 4. 复现

```powershell
Set-Location <repo>
$env:MOON_HOME = '<workspace>\.mooninstall\extracted'
$moon = '<workspace>\.mooninstall\extracted\bin\moon.exe'
& $moon check --deny-warn --target native
& $moon test  --deny-warn --target native
& $moon fmt --check
& $moon build --deny-warn --target native cmd/main
& 'D:\Miniconda\python.exe' tools\verify_demux_mux.py

# 手工查看见证：
$exe = '_build\native\debug\build\WangYF0829\moonmux\cmd\main\main.exe'
& $exe demux testdata\ogg\opus_sample.opus _build\scratch\demo_opus
& $exe mux   _build\scratch\demo_opus _build\scratch\demo_opus.ogg
& 'D:\Miniconda\python.exe' tools\oracle\ogg_oracle.py --check _build\scratch\demo_opus.ogg
```
