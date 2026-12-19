# AGENTS.md —— 重写规则

本仓库是旧 moonmux 的从零重写、可验证版本。

硬性规则：

1. **先参考，再实现。** 从 `reference/` 中固定的源码移植；不要凭记忆发明格式行为。
   在 `docs/PORTING.md` 记录文件/函数对应关系，移植文件保留上游版权声明。
2. **容器包不得引入三方运行时依赖。** 仅允许 `moonbitlang/x`，且只能用于 CLI
   （`cmd/main`、`cli`）的文件 I/O。音频解码器只允许放在 `pipeline/`
   （`LL728/moonopus@0.2.2` 与 `LL728/moonvorbis@0.1.4` 均以打过补丁的副本
   vendored 在 `vendor/moonopus/`、`vendor/moonvorbis/`，**作为主模块子包**
   `WangYF0829/moonmux/vendor/...` 被 `pipeline/` 导入，发布包因此携带补丁；
   本地补丁清单见 `vendor/README.md`）；`ogg/`、`codec/`、`wav/`、`mp4/`
   保持零依赖。（M7 范围变更：按用户要求，MP4 remux、`to-ogg`、`to-wav` 及其余旧命令
   现已纳入范围。2026-12-19 审查修复 A2 起，`moonvorbis` 也改为 vendored，
   以修正其 BitReader 边界检查；同日改为子包布局，避免发布后回退到 registry 版本。）
3. **每个功能都要有证据。** 未满足以下条件不得标为完成：
   - `moon check --deny-warn --target native` 与 `moon fmt --check` 通过；
   - `moon test --deny-warn --target native` 通过，且有真实断言；
   - 独立 oracle（`tools/oracle/` 下的 Python）与真实 fixture 结果一致；
   - 结果写入 `verification/<里程碑>.md`。
   零断言测试、`assert_true(true)`、“只调用 run()”的测试不算证据。
4. **失败关闭，不用 unsafe。** 新代码不得使用 `unsafe_get`/`unsafe_*`。所有长度/偏移
   先用减法或 Int64 做边界检查再索引。畸形输入返回类型化错误，不得 panic 或挂起。
5. **小文件、单一职责。** CLI 命令拆到各自文件；`cmd/main/main.mbt` 只做分发。
6. **文档只写已验证事实。** 未实现就明说。测试数字必须能从验证日志复现。
7. **工具链**：使用本机最新 `moon`（`0.1.20261207` / moonc `v1.0.0-rc2`），
   `MOON_HOME=<workspace>/.mooninstall/extracted`；保持 `--deny-warn` 干净。
   不要固定旧工具链来隐藏警告。
8. **每次改动后全量回归。** 修改代码、脚本、fixture、依赖或文档后，必须运行
   `python tools/verify_all.py`（本机没有真实录像/系统素材时用 `--skip-realworld`），
   所有阶段 PASS 才能保留改动/提交。不得只跑单测或只跑受影响测试；不得用“上次已通过”
   代替重跑。汇总日志：`verification/logs/full-regression.txt`。

命令：

```powershell
$env:MOON_HOME = '<workspace>\.mooninstall\extracted'
$moon = '<workspace>\.mooninstall\extracted\bin\moon.exe'
& $moon check --deny-warn --target native
& $moon test  --deny-warn --target native
& 'D:\Miniconda\python.exe' tools\verify_all.py   # 改动后必跑的全量回归
```

独立工具：`D:\Miniconda\python.exe`（Python 3.13）、`node` v24。
已安装时，`ffmpeg`/`ffprobe` 仅作测试 oracle（见 `verification/`）。
