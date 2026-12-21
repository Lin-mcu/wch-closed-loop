# wch-closed-loop

面向**沁恒（WCH）芯片**的嵌入式闭环开发 Skill：`build → 静态分析 → 探针校验 → 整片备份门槛 → 烧录 → 回读校验 → 复位后串口/自定义验收`。
通过 Git 仓库维护与分发（也可用 Release zip），**不要求装 MounRiver Studio**，不依赖 IDE 插件，不绑定某个 Agent——核心脚本纯命令行可独立运行。

- 版本：见 `VERSION`；变更见 `CHANGELOG.md`
- 许可证：MIT（本仓库）；第三方 `wlink.exe`：MIT OR Apache-2.0（见 `NOTICE`、`third_party\wlink\`）
- 已验证环境：Windows 10/11 x64、PowerShell 5.1、Python 3.13 + pyserial 3.5、WCH RISC-V Embedded GCC 15.2、cppcheck 2.23.0、wlink 0.1.3、WCH-LinkE（固件 v3.2）
- 已验证 profile：`profiles\ch32v208_eth_rs485_mb.json`（CH32V208RBT6 + ETH-RS485-MB V1.03，COM4=CH340 接板载 RS-485，PB3 LED 1 Hz，USART1 重映射 PB6/PB7 115200 打印）

## 目录结构

```
wch-closed-loop/
├─ SKILL.md / AGENTS.md / README.md      # Agent 入口（薄壳） / 无 skill 机制入口 / 人读说明
├─ VERSION / CHANGELOG.md / LICENSE / NOTICE
├─ scripts/
│  ├─ doctor.ps1             # 环境自检：-Fix 自动装、-OfflineDir 离线、-Hardware 读芯片/UID
│  ├─ closed_loop.ps1        # 通用闭环（profile 驱动）
│  ├─ serial_acceptance.py   # 内置串口验收（[LED]/[DATA] 协议，支持 --trigger）
│  ├─ install.ps1            # 安装 skill 到本地目录；-LinkAgents 给检测到的 Agent skills 目录建 junction
│  ├─ update.ps1             # 更新：-Check / git pull / -FromZip / -FromDir
│  ├─ prune.ps1              # 清理旧 run（默认保留 30 个），不动备份
│  └─ lib\common.ps1         # 工具发现与公共函数
├─ references/               # 按需阅读：环境、profile、硬件信息收集、故障排查、文档管理、Git 维护
├─ profiles/                 # 已验证 profile（目前 ch32v208_eth_rs485_mb）
├─ assets/                   # profile/board/gitignore 模板、Makefile 示例、自定义验证器契约与示例
├─ third_party/wlink/        # wlink.exe 0.1.3 + 许可证 + SHA256 + 上游 README
└─ dev/                      # checks.ps1、check_utf8.py、release.ps1（不进入发布 zip 的运行时）
```

## 同事快速上手

### 方式 A：Git 克隆（推荐，便于更新）

```powershell
git clone <内网Git地址>/wch-closed-loop.git "$env:LOCALAPPDATA\wch-closed-loop\skill"
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\wch-closed-loop\skill\scripts\install.ps1" -LinkAgents
```

- `install.ps1` 会运行 `doctor.ps1 -Fix`：用 `winget` 安装缺失的 Python / cppcheck / make，`pip` 安装 pyserial，必要时从 `-OfflineDir`（或 `WCH_GCC_ARCHIVE`、本机 WCH 压缩包）解压独立 WCH GCC 到 `%LOCALAPPDATA%\wch-closed-loop\runtime\toolchain\`。不修改系统全局 PATH，不需要 MounRiver Studio。
- `-LinkAgents` 会在 `%USERPROFILE%\.config\opencode\skills\wch-closed-loop` 以及 `-AgentSkillDirs` 指定的目录创建指向安装目录的 junction；其他 Agent 可直接读取 `AGENTS.md`，或在各自 skills 目录手工建链接/复制。
- 之后在任意项目里让 Agent 使用 `wch-closed-loop` Skill，或直接运行脚本。更新：`scripts\update.ps1`（`git pull --ff-only` 后重跑安装自检）；`scripts\update.ps1 -Check` 查看远程 tag。

### 方式 B：发布 zip（无 Git / 离线）

下载 `wch-closed-loop-vX.Y.Z.zip` 与 `SHA256SUMS.txt` → 核对哈希 → 解压到任意目录 → 运行其中的 `scripts\install.ps1 -LinkAgents [-OfflineDir <离线工具目录>]`。
之后更新：`scripts\update.ps1 -FromZip <新 zip>`。企业内网不便访问外网时，把 `RISC-V Embedded GCC15.7z` 放进离线目录并用 `-OfflineDir` 指定。

### 在项目中使用

1. 复制 `profiles\ch32v208_eth_rs485_mb.json`（或 `assets\profile_template.json`）到项目根并命名为 `wch-loop.profile.json`，按项目改 `build.cmd / build.bin / chip / serial` 等字段（字段说明见 `references\profiles.md`）。
2. （建议）按 `references\hardware-onboarding.md` 整理项目 `docs\wch-loop\board.md` 并入库。
3. 运行：
   ```powershell
   powershell -ExecutionPolicy Bypass -File "<skill>\scripts\closed_loop.ps1" -ProfilePath "<project>\wch-loop.profile.json" -ProjectDir "<project>"
   ```
4. 读报告：`<project>\reports\runs\<时间戳>_<runid>\summary.md`（人读）与 `run.json`（机读）；`<project>\reports\latest.json` 指向最近一次。
5. 退出码：`0 PASS`、`1 FAIL`、`2 用法/中止`、`3 PARTIAL`（可选工具缺失降级）、`4 MANUAL`（需人工确认）。

## doctor 检查什么

- host 硬性：Windows x64、PowerShell ≥5.1、Skill 文件完整、Python 3 + pyserial、WCH RISC-V GCC、GNU make、wlink（校验包内 `wlink.exe` 的 SHA256）、可写的数据目录。
- host 可选（缺失→警告/降级）：cppcheck、git、7z/tar（仅用于解压 GCC `.7z`）。
- target（需要板子，缺失不阻止 host 自检通过）：WCH-Link 探针（`wlink list`，只读不 attach）、串口枚举、`-Hardware` 时的芯片/UID/FlashSize（`wlink status`，结束自动 `wlink reset quit`）。
- 详细检测顺序、环境变量与手工安装命令见 `references\environment.md`。

## 文档与产物（详见 references\document-management.md）

- **运行证据**：`<project>\reports\runs\<stamp>_<runid>\`（`summary.md`、`run.json`、`run.log`、`env_report.json`、`build\`、`static\`、`flash\`、`serial\`），默认 `reports\` 加入项目 `.gitignore`，可用 `scripts\prune.ps1` 清理。
- **备份**：`%LOCALAPPDATA%\wch-closed-loop\backups\<chip_uid>\<时间>_<大小>_<基址>.bin` + `manifest.json`（芯片/UID、大小、分块、sha256、恢复命令、恢复记录）；不随项目仓库、不进 zip、默认不进 Git、永不自动清理。首次在该板烧录（或 UID 无匹配备份）且 `flash.erase=true` 时必须先生成/校验备份，否则中止烧录；空板可把 `backup.mode` 设为 `off`。
- **入项目 Git**：`wch-loop.profile.json`、`docs\wch-loop\board.md`、人工挑选的里程碑摘要 `docs\wch-loop\acceptance\*.md`；不入 Git：`reports\`、`backups\`、`*.local.json`、构建产物。
- **Skill 自身文档**：`SKILL.md`（薄壳）、`references\`（按需读）、`profiles\`（仅已验证）、`CHANGELOG.md`、`VERSION`。全部文本 UTF-8 无 BOM；`.ps1` 仅 ASCII（兼容 PowerShell 5.1）。

## 验证状态

2026-12-21 在 CH32V208RBT6 / ETH-RS485-MB V1.03 + WCH-LinkE 上实测 `closed_loop.ps1` 全流程 PASS：
`build`（8548 B）→ cppcheck（0 findings）→ GCC `-fanalyzer -Wall -Wextra -Werror` → probe `CH32V208RBT6`（UID `ae-d7-29-72-ab-3c-82-86`）→ 首次备份（160 KB 分块 dump + manifest + sha256）→ `wlink flash -e` → 回读 `diffBytes=0` → `wlink reset quit` 触发 COM4@115200 串口验收（`[BOOT]/[CLK]/[READY]/[LED]/[DATA]` 校验通过，主机 `[DATA]` 间隔约 1.0 s）。

## 维护与发版（维护人）

```powershell
# 发版前检查（UTF-8 无 BOM、PS 语法、Python 编译、JSON、wlink 哈希、禁止文件）
powershell -ExecutionPolicy Bypass -File dev\checks.ps1
# 打包到 dist\：wch-closed-loop-v<版本>.zip + SHA256SUMS.txt（zip 内含逐文件 SHA256SUMS）
powershell -ExecutionPolicy Bypass -File dev\release.ps1
git tag -a v1.0.0 -m "wch-closed-loop 1.0.0"
git push origin main --tags
```

发布 zip 附带说明与升级流程见 `references\maintainer-git.md`。
