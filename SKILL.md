---
name: wch-closed-loop
description: 沁恒（WCH）芯片嵌入式闭环开发：代码→静态分析→编译→WCH-Link 烧录→回读校验→复位后串口/自定义验收。当用户要在 CH32 等沁恒工程上跑闭环、搭建或检查新电脑的开发环境（doctor）、把现有工程接入闭环（生成 profile）、排查烧录/串口无输出/乱码，或打包分发该流程时使用。WCH-only closed-loop: doctor, build, static analysis, wlink flash, readback verify, serial acceptance.
---

# wch-closed-loop

仅支持**沁恒（WCH）芯片**的闭环流程 Skill；芯片型号、功能、原理图、工程结构由项目决定（通过项目 `wch-loop.profile.json` + 可选自定义验证器）。核心是 `scripts\` 下的确定性脚本，**任何 Agent 或纯命令行都能直接运行**；本文件只描述如何编排和解读。

Skill 根目录记为 `<skill>`（本文件所在目录）。所有脚本 UTF-8 无 BOM、PowerShell 5.1+ 兼容、仅支持 Windows 10/11 x64。

## 入口命令

```powershell
# 1) 环境自检（只查不改）；-Fix 允许自动安装 Python/pyserial/cppcheck/make 并解压离线 GCC 压缩包
powershell -ExecutionPolicy Bypass -File "<skill>\scripts\doctor.ps1"
powershell -ExecutionPolicy Bypass -File "<skill>\scripts\doctor.ps1" -Fix [-OfflineDir <目录>] [-Hardware]

# 2) 一键闭环（默认读 <project>\wch-loop.profile.json）
powershell -ExecutionPolicy Bypass -File "<skill>\scripts\closed_loop.ps1" -ProfilePath "<project>\wch-loop.profile.json" -ProjectDir "<project>"

# 3) 安装/更新/清理
powershell -ExecutionPolicy Bypass -File "<skill>\scripts\install.ps1" -LinkAgents
powershell -ExecutionPolicy Bypass -File "<skill>\scripts\update.ps1" [-Check | -FromZip <zip> | -FromDir <dir>]
powershell -ExecutionPolicy Bypass -File "<skill>\scripts\prune.ps1" -ProjectDir "<project>" -Keep 30
```

## 工作流（每次任务按此顺序）

1. **先 doctor**：新电脑/新环境先跑 `doctor.ps1`（可 `-Fix`）。读输出或 `env_report.json`：
   - 缺 host hard 项（Python/pyserial、WCH RISC-V GCC、make、wlink 等）→ 先按 `remedy` 修复，不硬跑闭环；
   - 缺 cppcheck 不算致命：对应步骤会 `SKIPPED (degraded)`，闭环最多 `PARTIAL`。
   - 没有板子/探针时也可以先只跑 doctor；需要芯片/UID 时用 `doctor.ps1 -Hardware`（结束时自动 `wlink reset quit`）。
2. **定位或创建 profile**：项目根找 `wch-loop.profile.json`（其次 `profile.json`、`docs\wch-loop\wch-loop.profile.json`）。没有时：
   - 先读 `references\profiles.md` 与 `references\hardware-onboarding.md`；
   - 向同事收集最少信息：芯片型号、探针、构建命令与 bin 路径、调试/打印通道、主机 COM 口与波特率、期望现象；
   - 从 `assets\profile_template.json` 复制并填写；功能/协议非内置 `[LED]/[DATA]` 时用自定义验证器（`serial.verifier="custom"`，见 `assets\custom_verifier_contract.md`）；
   - **禁止**把 `vendor` 改为非 `wch`；不支持非沁恒芯片。
3. **运行闭环**：`closed_loop.ps1`。步骤：`build → static_cppcheck → static_analyzer → probe → backup → flash → verify → serial`。
   - `probe` 芯片不匹配会立即中止，绝不烧录；
   - `flash.erase=true` 时 `backup.mode=first` 会校验/创建整片备份（`%LOCALAPPDATA%\wch-closed-loop\backups\<UID>\` + `manifest.json` + 恢复命令），备份失败中止烧录；
   - `serial` 步骤默认用 `wlink reset quit` 触发复位后再采集（避免 wlink attach 时钟副作用），详见 `references\troubleshooting.md`。
4. **解读报告并回复**：读 `reports\runs\<stamp>_<runid>\summary.md`（或 `run.json`）。退出码/结论：
   - `PASS`(0)：闭环通过，给出关键证据（固件 sha256、芯片/UID、备份、回读 diffBytes=0、串口行数与主机间隔）；
   - `PARTIAL`(3)：有可选工具缺失导致降级（通常是 cppcheck）→ 运行 `doctor.ps1 -Fix` 后重跑；
   - `MANUAL`(4)：验证器要求人工确认，不算自动 PASS；
   - `FAIL`(1)：按 `problems` 与失败步骤定位；常见原因查 `references\troubleshooting.md`；需要改代码时先说明修改点，改完重新跑完整闭环；
   - `ABORT / exit 2`：profile/用法错误，修正后再跑。
5. **收尾**：把项目 `wch-loop.profile.json`、`docs\wch-loop\board.md` 留在项目仓库；报告默认不入库（`reports\`）；如需里程碑留档，把 `summary.md` 摘录到 `docs\wch-loop\acceptance\`。备份文件不要放进仓库或聊天工具。

## 红线（必须遵守）

- **只支持沁恒（WCH）芯片**；profile `vendor` 必须为 `wch`。不接非 WCH 芯片。
- **探针芯片与 `chip.probe_match` 不匹配时绝不烧录**；没有备份（`backup.mode=first` 且 manifest 校验失败）绝不在擦除模式下烧录。
- 不静默跳过失败步骤；不把 `PARTIAL`/`MANUAL` 说成 `PASS`。
- 不擅自修改同事电脑的系统 PATH、不静默安装需要管理员权限的驱动；自动安装仅限 doctor `-Fix` 已列出的项，且先向用户说明。
- 不直接编辑已安装的 Skill 目录（升级会覆盖）；通用改进写回 Skill 仓库并升版本。
- 遇到串口乱码/零字节先查 `references\troubleshooting.md`，不要先怀疑硬件或改代码。

## 按需阅读

| 文件 | 何时读 |
|---|---|
| `references\environment.md` | 某工具缺失、要手装/离线安装、环境变量、工具版本与检测顺序 |
| `references\profiles.md` | 写/改 `wch-loop.profile.json`、自定义 flash/verify/reset/验证器 |
| `references\hardware-onboarding.md` | 同事提供新板子/新原理图/新芯片，需要收集信息生成 `board.md`/profile |
| `references\troubleshooting.md` | 任一步骤失败、串口无输出/乱码、wlink/备份/串口异常 |
| `references\document-management.md` | 报告目录、保留清理、备份清单、哪些文档入 Git、脱敏 |
| `references\maintainer-git.md` | 维护 Skill 仓库、发版 zip、Git 分发与更新（维护人） |

## 已验证范围

当前实测验证的 profile：`profiles\ch32v208_eth_rs485_mb.json`（CH32V208RBT6 / ETH-RS485-MB V1.03，WCH-LinkE，COM4=CH340 接板载 RS-485，PB3 LED 1 Hz + USART1 重映射 PB6/PB7 115200 打印，内置 `[LED]/[DATA]` 验证器）。其他沁恒芯片/板子/功能可通过 profile + 自定义验证器接入，首次跑通前视为未验证模板。
