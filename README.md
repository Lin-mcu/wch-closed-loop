# wch-closed-loop

V1.5.5 · Windows x64 · 沁恒 RISC-V MCU。可直接运行，也可由能执行本地命令的 Agent 调用。默认 wlink，可选 OpenOCD 或[串口 ISP](references/profiles.md#串口-isp)。型号支持取决于工具、探针和工程配置。

## 同事首次使用

Windows x64 用户可直接运行脚本。希望 Agent 自动发现 Skill 时，首次双击根目录的 **一键安装.cmd**。它根据当前用户已有的配置目录创建 Windows 目录链接，随后执行基础自检。**环境检查.cmd** 可单独检查基础环境。两个入口都不会自动安装依赖或连接硬件。

| 获取方式 | 首次操作 | 后续更新 |
|---|---|---|
| Git | 在克隆目录双击一键安装，保留仓库路径 | 在原目录执行 `git pull --ff-only`，无需重装 |
| 发布 ZIP | 校验后完整解压，双击一键安装，成功后可删除解压目录 | 解压新版并再次双击安装，或用下方更新命令 |

ZIP 默认复制到 `%LOCALAPPDATA%\wch-closed-loop\skill`。设置 `WCH_LOOP_DATA` 时改为该目录下的 `skill`。标准包含 wlink，其他工具按任务准备。首次使用前关闭旧会话，打开新会话输入 `$wch-closed-loop` 或直接要求 Agent 读取 `SKILL.md`。未显示时可重启 Agent。

## 快速开始

获取源码或核对 `SHA256SUMS.txt` 后解压发布包。在根目录执行以下命令，无需安装插件。

```powershell
.\scripts\wch-loop.cmd doctor -Task base
.\scripts\wch-loop.cmd inspect -ProjectDir 'D:\Project'
```

`.cmd` 仅对启动的 PowerShell 进程使用 `-ExecutionPolicy Bypass`。也可直接用 `scripts\wch-loop.ps1`。旧入口 `scripts\closed_loop.ps1` 默认执行 `run`，可能写入设备。

- [Agent 工作流](SKILL.md) · [环境与依赖](references/environment.md) · [首板接入](references/hardware-onboarding.md)
- [命令、配置与报告](references/profiles.md) · [wlink 模板](assets/profile_template.json) · [OpenOCD 模板](assets/profile_openocd.json) · [故障排查](references/troubleshooting.md)

## 调试口和串口 ISP 怎么选

- 日常开发、反复下载、备份和调试优先用 [WCH-Link](https://www.wch.cn/products/wch-link)。沁恒 RISC-V 使用相应的单线或双线调试接口，ARM SWD 是另一种接口。探针接好后通常无需切换 BOOT 或反复断电。
- 设备只引出 UART，且已有可核验的整片备份时，ISP 接线更方便。支持免按键的板卡通常还需重新上电，其他板卡可能需要手动设置跳线。先看[入口选择及配置示例](references/profiles.md#串口-isp)。需要人工上电时先用 `probe` 等待串口就绪，再由 Agent 弹窗或文字提示。取消后不进入写入阶段。已授权且无需人工操作时沿用原命令。

## 解除代码保护

默认写入流程不会自动解除代码保护。仅在用户明确授权后单独执行 `.\scripts\wch-loop.cmd isp-unprotect -ProjectDir <工程> -ConfirmUnprotect`；先核对型号、UID、BootLoader、保护状态（RDPR/WRP），调用 `wchisp config unprotect` 后重新读取并确认 `unprotected`。保护状态下无法备份，解除保护可能擦除原固件；日志和报告单独生成，操作本身不烧录，成功后仍需重新 probe 并再次授权才可烧录。必须使用包含 `WriteConfig` 修复的 wchisp 构建：`0.3.0` release 会显示成功但实际未解除，Skill 会通过重新 `info` 判定 FAIL；已实测 `nightly`（2026-11-15）。`isp-unprotect` 默认拒绝未命中受测哈希的外部构建，确需其他已核对构建时显式设置 `wchisp.allow_untested=true`。CH5x（含 CH58x）的读保护位 `CFG_ROM_READ` 位于 `USER_CFG`，`wchisp config unprotect` 使用其他系列寄存器布局，本版会在调用工具前明确拒绝，不执行解除。

## 串口 ISP 环境

仅用 wlink、OpenOCD 或采集日志时无需安装 wchisp。已有工具会自动复用。选用 ISP 后，可在 Skill 根目录执行专项检查。

```powershell
.\scripts\wch-loop.cmd doctor -Task wchisp -ProjectDir 'D:\Project' -ProfilePath 'D:\Project\wch-loop.profile.json'
```

目标已经在 ISP 时可用 `-BootMode ready` 单独检查下载工具。缺少工具并获准安装时，使用 `doctor -Task wchisp -Fix -OfflineDir D:\Tools`。安装源、版本校验及可选的分阶段验收见[串口 ISP](references/profiles.md#串口-isp)。wchisp 是第三方 GPL-2.0 工具，不随 Skill 分发；许可与来源说明见 [NOTICE](NOTICE)。

## 实测范围

V1.4.2 前期验收在 CH32V208WBU6 上使用手动 BOOT 和 `ready` 模式，完成 ISP 探测、下载和协议校验。恢复 APP 后通过 `-FlashRunId` 关联串口采集及周期断言。测试板未执行整片备份，分阶段结果为 `full_loop=false`。V1.5.0 在 CH584 实板（COM5，UART1 PA8/PA9）上完成手动 BOOT 探测、免按键 `power_on` 握手、单镜像写入、ISP verify、复位和 UART 周期心跳断言（`scope=full`、`full_loop=true`，`backup.mode=off`，保持读保护位）。该次实板验证暴露的 nightly 配置位解析和 CH58x 读保护识别问题已在 V1.5.1 修复并完成离线回归。V1.5.1 已在 CH584 实板复测只读 `probe`（正确报告读保护、flags 和状态型号）及 `flash` 读保护写入阻断（擦除前中止，未执行烧录）。V1.5.2 在 `SKILL.md` 补充需要用户操作时使用 Agent 内交互弹窗提示的工作流，脚本逻辑未变；离线回归通过，并在 CH584 实板上按后台等待 + Agent 内弹窗流程复测只读 `probe` 与读保护触发的写入阻断（未执行烧录）。V1.5.3 完善串口 ISP 分阶段交互、保护冲突识别和报告证据，仅离线验证。V1.5.4 补充 ISP 提示文件与等待脚本、跨字段保护冲突判定、`-IspProbeRunId` 的原始 boot_mode 校验和摘要格式。CH584 已验证提示、只读探测和保护阻断，未执行擦写。V1.5.5 改善提示有效期、快速握手、只读超时重试及关联报告证据，仅做离线验证。

V1.4.0 串口 ISP 使用外部 `wchisp.exe`（不随包分发），等待握手还需 Python 和 pyserial。已在 CH32V208WBU6（COM8，PA9/PA10，CH340）实板验证只读 probe、受保护目标拦截、`isp-unprotect`（使用修复版 nightly wchisp）、解除后 probe、单镜像 flash 和 ISP verify；`wchisp 0.3.0` release 的 `WriteConfig` 缺陷会导致解除保护无效。执行 `scripts\wch-loop.cmd doctor -Task wchisp` 检查依赖。

V1.3.1 仅整理文档和模板。V1.3.0 在 CH32V208RBT6 + WCH-LinkE 的 GPIO_Toggle 工程上，wlink 和 OpenOCD 均完成写入、回读和串口断言。OpenOCD 无打印回读及 PC/SP 快照另有独立记录。`resume` 后时钟可能变化，允许复位时可用 `debug.reset_after=true`。

保护阻断用模拟钩子验证。该报告未覆盖真实读保护、实板恢复、其他型号或蓝牙、网络、SDI 实机采集。任意能输出数据的接收工具均可通过 `monitor.cmd` 接入，无需串口。

## 安装及更新

`-LinkAgents` 按以下目录识别。也可以明确指定目标，不依赖自动检测。

| Agent | 检测目录（相对用户主目录） | 链接位置 |
|---|---|---|
| Codex | `.codex` | `.agents\skills\wch-closed-loop` |
| OpenCode | `.config\opencode` | `.config\opencode\skills\wch-closed-loop` |
| Claude Code | `.claude` | `.claude\skills\wch-closed-loop` |

```powershell
# 只链接 Codex
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install.ps1 -Agents codex
# 指定多个 Agent
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install.ps1 -Agents codex,opencode,claude
# 其他 Agent 的 skills 父目录
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install.ps1 -AgentSkillDirs 'D:\MyAgent\skills'
```

相同链接可重复使用。遇到同名真实目录或不同目标的链接，保留原内容并报告 SKIP，安装返回非零。没有检测到 Agent 时先启动相应客户端或使用上面的指定方式。只在获准后使用 `-Fix` 安装依赖。


- Git 安装可用 `scripts\update.ps1 -Check` 查看远程标签，运行 `scripts\update.ps1` 快进更新。解压安装使用 `scripts\update.ps1 -FromZip <新包路径>`。

## 数据和维护

新工程的运行文件集中在工程目录下的 `.wch-loop/`。配置可用 `init -Save` 生成，报告入口为 `reports/latest.json`，备份在 `backups/<UID>/`。旧报告目录可继续使用，旧公共备份只读复核。工具链仍可共享。建议在工程 Git 中忽略 `.wch-loop/` 和 `*.local.json`，尤其不要提交设备备份。按需单独共享脱敏配置。

可用 `scripts\prune.ps1 -ProjectDir <工程> -Keep 30 -WhatIf` 预览过期报告，不清理备份。

在源码仓库维护 `VERSION` 与 [变更记录](CHANGELOG.md)。检查通过后可打包到 `dist/`，同时生成包内逐文件校验清单和外部 ZIP 校验值。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File dev\checks.ps1
python dev\test_loop.py
python dev\test_monitor.py
python dev\test_isp_tools.py
python dev\test_deploy.py
powershell -NoProfile -ExecutionPolicy Bypass -File dev\release.ps1
```

本仓库采用 MIT 许可，第三方 wlink 见 NOTICE。
