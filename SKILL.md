---
name: wch-closed-loop
description: 在 Windows x64 上分析、构建和验证沁恒 WCH RISC-V MCU 工程。支持 wlink、OpenOCD 备份回读和烧录，串口 ISP（wchisp）下载校验，多种日志采集、业务测试和独立 OpenOCD 快照。适合可运行本地命令的 Agent。
---

# wch-closed-loop

先明确本次要验证的功能和允许的设备操作。按需选择步骤，不要求固定型号、工程目录、串口或持久化 Profile。

## 从工程开始

在 Skill 根目录运行。新环境先检查基础依赖，再查看工程线索。

```powershell
$project = 'D:\Project'
.\scripts\wch-loop.cmd doctor -Task base -ProjectDir $project
.\scripts\wch-loop.cmd inspect -ProjectDir $project
```

后续使用 `.\scripts\wch-loop.cmd <操作> -ProjectDir $project`，可加 `-ProfilePath <json>`。优先复用工程命令，运行前核对脚本、Profile 和 Tcl。仅补充当前操作缺少的信息。依赖按任务检查，未经授权不安装、不执行 `-Fix` 或修改全局 PATH。

| 需求 | 操作 |
|---|---|
| 编译或静态检查 | `build` 或 `check` |
| 预览已有镜像和写入范围 | `plan` |
| 查看备份或重新采集 | `backups` 或 `monitor`，无需重烧 |
| 验收业务功能 | `test` 执行工程测试 |
| 烧录并验证 | 按需使用 `probe`、`backup`、`flash`、`verify`、`reset`，或组合 `run` |
| 解除代码保护（仅明确授权） | 单独执行 `isp-unprotect -ConfirmUnprotect`，完成后不自动烧录 |

将工程相关产物放在工程目录。辅助脚本、临时文件、验收笔记分别放入工程 `.wch-loop/scripts/`、`.wch-loop/temp/` 和本次报告目录。保持原有固件构建目录，不向 Skill 目录写入工程文件。找不到工程时先确认路径。

## 写入前

- 需要验收功能时对照 `inspect` 给出的入口候选、当前源码、构建目标和预期输出。README 与源码冲突时说明差异，避免对错误镜像应用旧断言。

- 先确认授权。默认 wlink，可选 OpenOCD 或[串口 ISP](references/profiles.md#串口-isp)。按[首板接入](references/hardware-onboarding.md)核对目标、地址、擦除粒度和保护区。身份不明、型号不符、越界或保护冲突时禁止写入，检测到保护时停止写入，不自动解锁。
- 解除保护可能擦除固件，仅在明确授权后按[独立操作说明](references/profiles.md#解除代码保护显式操作)执行并复核状态。后续烧录须重新探测并另获授权。
- 默认 `first` 在首次和换板时完成整片备份。失败即停止，禁止切换模式绕过。备份仅留本地。恢复前核对备份来源并取得明确授权，`restore -Full` 会覆盖保护区。

## 需要用户操作时

优先使用 Agent 的交互提问工具。没有弹窗时用聊天或控制台提示。没有后台能力时先说明步骤，让用户等控制台出现 `Waiting on` 再上电。无人值守且需要人工操作时，报告待处理事项，不替用户确认。

- 交互式 ISP 先说明接线和 BOOT 条件，后台只启动 `probe`。可运行 `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\wait_isp_prompt.ps1 -ProjectDir "<工程>" -TimeoutSec 30`，优先加 `-RunId <本次完整运行ID>`。后台进程可见时可加 `-BackgroundPid <进程号>`，也可直接观察本次命令的 `Waiting on`。
- 只在退出码 0 且状态为 `waiting` 时提示端口、按键步骤和 `remaining_s`。退出码 3 表示命令已结束，2 表示未取得有效提示，均应查看后台结果。不要根据旧文件或单独的 ready 标记弹窗。可为用户预留 90–120 秒。`auto` 转手动时用同一运行 ID 加 `-AfterAttempt 1` 等待下一轮。
- 弹窗可选“已完成 / 取消”。取消或未确认时停止后续流程，只读等待可终止或自行超时。不要在等待确认时后台启动写入、恢复或解除保护。没有收到取消也不等于确认。
- 用户完成操作且探测通过后，检查目标和保护状态。若已获写入授权且仍在 ISP，使用 [`-IspProbeRunId`](references/profiles.md#串口-isp) 关联本次探测。已授权且无需人工交互的流程可直接执行原命令。
- `manual` 验收如实记录用户结果，保留原始 MANUAL。破坏性操作先说明风险并取得明确授权，已有明确且适用的授权不重复询问。超时或失败不自动重试擦写。

## 串口 ISP

仅 ISP 设备操作需要 wchisp。优先复用已有工具，缺失时用 `doctor -Task wchisp` 按所选启动方式检查，获准后再专项修复。手动切换 BOOT 后可用 `-FlashRunId` 将后续验收关联到烧录报告，分别说明设备身份、镜像及断言证据。

使用 `flash.tool=wchisp` 时，按[交互步骤](#需要用户操作时)区分接线说明和实际操作时机。默认采用 `manual`。可选 `auto` 在上电握手超时后提示手动 BOOT，已知不支持时设 `wchisp.no_key=false`。仅在资料确认并已启用免按键时使用 `power_on`，提示等待后给目标板重新上电。若不支持或情况不明，先说明是否需要设置 BOOT 跳线、按 ISP 键或由固件进入，按板卡手册操作。已进入 ISP 可用 `ready`。不能把免按键理解为免上电，也不要自动改启动配置。

先用 `plan` 检查单镜像、起始地址和擦除风险。串口就绪后在等待窗口内上电。握手成功无法证明用户没有操作 BOOT，记录实际按键或跳线情况。wchisp 无法制作整片备份，首次和换板需用支持回读的工具完成。报告中的 `isp_verify` 表示协议校验，APP 运行需另有断言。

## 选择验收方式

- 有输出时可使用任意接收工具。蓝牙、Wi-Fi、USB 等可通过 `monitor.cmd` 接入，也可用内置 TCP、UDP、串口或 SDI。按工程设置断言。
- 烧录后无输出，先核对固件实际通道、引脚映射、时钟与采集时机，见[排查说明](references/troubleshooting.md)。
- 无打印时可直接使用业务测试。需要查看 CPU 状态且获准暂停时，单独执行 OpenOCD `debug` 获取 PC/SP 快照。采集失败不自动暂停。CH32V208 实测 `resume` 后时钟可能变化，允许复位时可设 `debug.reset_after=true`。

从工程 `.wch-loop/reports/latest.json`（旧工程可沿用 `reports/latest.json`，以命令输出为准） 找到 `run.json`，结合 `scope`、`full_loop`、`steps` 和实际断言说明验证范围。PASS 只覆盖所选任务，快照不能证明业务通过。失败时先查日志和 `device_state`，避免重复擦写。

详见[命令、配置和判定](references/profiles.md)、[故障排查](references/troubleshooting.md)及[安装和维护](README.md)。
