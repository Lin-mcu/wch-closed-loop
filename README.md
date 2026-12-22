# wch-closed-loop

V1.4.2 · Windows x64 · 沁恒 RISC-V MCU。可直接运行，也可由能执行本地命令的 Agent 调用。默认 wlink，可选 OpenOCD 或[串口 ISP](references/profiles.md#串口-isp)。型号支持取决于工具、探针和工程配置。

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
- 设备只引出 UART，且已有可核验的整片备份时，ISP 接线更方便。支持免按键的板卡通常还需重新上电，其他板卡可能需要手动设置跳线。先看[入口选择及配置示例](references/profiles.md#串口-isp)。

## 解除代码保护

默认写入流程不会自动解除代码保护。仅在用户明确授权后单独执行 `.\scripts\wch-loop.cmd isp-unprotect -ProjectDir <工程> -ConfirmUnprotect`；先核对型号、UID、BootLoader、保护状态（RDPR/WRP），调用 `wchisp config unprotect` 后重新读取并确认 `unprotected`。保护状态下无法备份，解除保护可能擦除原固件；日志和报告单独生成，操作本身不烧录，成功后仍需重新 probe 并再次授权才可烧录。必须使用包含 `WriteConfig` 修复的 wchisp 构建：`0.3.0` release 会显示成功但实际未解除，Skill 会通过重新 `info` 判定 FAIL；已实测 `nightly`（2026-11-15）。`isp-unprotect` 默认拒绝未命中受测哈希的外部构建，确需其他已核对构建时显式设置 `wchisp.allow_untested=true`。

## 串口 ISP 环境

仅用 wlink、OpenOCD 或采集日志时无需安装 wchisp。已有工具会自动复用。选用 ISP 后，可在 Skill 根目录执行专项检查。

```powershell
.\scripts\wch-loop.cmd doctor -Task wchisp -ProfilePath 'D:\Project\wch-loop.profile.json'
```

目标已经在 ISP 时可用 `-BootMode ready` 单独检查下载工具。缺少工具并获准安装时，使用 `doctor -Task wchisp -Fix -OfflineDir D:\Tools`。安装源、版本校验及可选的分阶段验收见[串口 ISP](references/profiles.md#串口-isp)。wchisp 是第三方 GPL-2.0 工具，不随 Skill 分发；许可与来源说明见 [NOTICE](NOTICE)。

## 实测范围

V1.4.2 前期验收在 CH32V208WBU6 上使用手动 BOOT 和 `ready` 模式，完成 ISP 探测、下载和协议校验。恢复 APP 后通过 `-FlashRunId` 关联串口采集及周期断言。测试板未执行整片备份，分阶段结果为 `full_loop=false`。免按键握手尚待实板验证。本次发布前新增的工具原子替换和 APP 输出诊断仅做离线测试。

V1.4.0 串口 ISP 使用外部 `wchisp.exe`（不随包分发），等待握手还需 Python 和 pyserial。已在 CH32V208WBU6（COM8，PA9/PA10，CH340）实板验证只读 probe、受保护目标拦截、`isp-unprotect`（使用修复版 nightly wchisp）、解除后 probe、单镜像 flash 和 ISP verify；`wchisp 0.3.0` release 的 `WriteConfig` 缺陷会导致解除保护无效。执行 `scripts\wch-loop.cmd doctor -Task wchisp` 检查依赖。

V1.3.1 仅整理文档和模板。V1.3.0 在 CH32V208RBT6 + WCH-LinkE 的 GPIO_Toggle 工程上，wlink 和 OpenOCD 均完成写入、回读和串口断言。OpenOCD 无打印回读及 PC/SP 快照另有独立记录。`resume` 后时钟可能变化，允许复位时可用 `debug.reset_after=true`。

保护阻断用模拟钩子验证。该报告未覆盖真实读保护、实板恢复、其他型号或蓝牙、网络、SDI 实机采集。任意能输出数据的接收工具均可通过 `monitor.cmd` 接入，无需串口。

## 安装及更新

- `scripts\install.ps1` 默认只诊断。按需使用 `-LinkAgents` 创建 OpenCode 目录链接，`-AgentSkillDirs` 可指定其他目录。仅获授权后用 `-Fix` 安装依赖，离线工具目录用 `-OfflineDir` 指定。
- Git 安装可用 `scripts\update.ps1 -Check` 查看远程标签，运行 `scripts\update.ps1` 快进更新。解压安装使用 `scripts\update.ps1 -FromZip <新包路径>`。

## 数据和维护

默认备份在 `%LOCALAPPDATA%\wch-closed-loop\backups\<UID>\`。建议在工程内忽略 `reports/`、`backups/` 和 `*.local.json`。可用 `scripts\prune.ps1 -ProjectDir <工程> -Keep 30 -WhatIf` 预览过期报告，不清理备份。

在源码仓库维护 `VERSION` 与 [变更记录](CHANGELOG.md)。检查通过后可打包到 `dist/`，同时生成包内逐文件校验清单和外部 ZIP 校验值。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File dev\checks.ps1
python dev\test_loop.py
python dev\test_monitor.py
python dev\test_isp_tools.py
powershell -NoProfile -ExecutionPolicy Bypass -File dev\release.ps1
```

本仓库采用 MIT 许可，第三方 wlink 见 NOTICE。
