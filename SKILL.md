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
.\scripts\wch-loop.cmd doctor -Task base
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

## 写入前

- 先确认授权。默认 wlink，可选 OpenOCD 或[串口 ISP](references/profiles.md#串口-isp)。按[首板接入](references/hardware-onboarding.md)核对目标、地址、擦除粒度和保护区。身份不明、型号不符、越界或保护冲突时禁止写入，不自动解除读保护；解除保护只能使用单独的显式操作。
- 默认 `first` 在首次和换板时完成整片备份。失败即停止，禁止切换模式绕过。备份仅留本地。恢复前核对备份来源并取得明确授权，`restore -Full` 会覆盖保护区。

## 串口 ISP

仅 ISP 设备操作需要 wchisp。优先复用已有工具，缺失时用 `doctor -Task wchisp` 按所选启动方式检查，获准后再专项修复。手动切换 BOOT 后可用 `-FlashRunId` 将后续验收关联到烧录报告，分别说明设备身份、镜像及断言证据。

使用 `flash.tool=wchisp` 时，在调用设备前先告诉用户如何进入 ISP。仅在资料确认并已启用免按键时使用 `power_on`，提示等待后给目标板重新上电。若不支持或情况不明，先说明是否需要设置 BOOT 跳线、按 ISP 键或由固件进入，按板卡手册操作。已进入 ISP 可用 `ready`。不能把免按键理解为免上电，也不要自动改启动配置。

先用 `plan` 检查单镜像及起始地址。wchisp 无法制作整片备份，首次和换板需用支持回读的工具完成。报告中的 `isp_verify` 表示协议校验，APP 运行需另有断言。

## 解除代码保护

仅当 `flash.tool=wchisp`、目标已在 BootLoader，且 Profile 明确填写 `chip.model`（或 `probe_match`）和 `chip.uid` 时，才可在用户明确授权后单独执行 `.\scripts\wch-loop.cmd isp-unprotect -ProjectDir $project -ConfirmUnprotect`。该操作可能擦除 Code Flash，保护状态下无法备份原固件；`probe`、`flash`、`run` 不会自动解除保护。报告单独记录解除前后保护状态及 `unprotect\unprotect.log`、`unprotect\after.log`，本操作不烧录。完成后必须重新 `probe` 并再次取得明确烧录授权，才能单独运行 `flash` 或 `run`。需使用包含 `WriteConfig` 修复的 wchisp 构建；`0.3.0` release 会打印成功但实际未解除。

## 选择验收方式

- 有输出时可使用任意接收工具。蓝牙、Wi-Fi、USB 等可通过 `monitor.cmd` 接入，也可用内置 TCP、UDP、串口或 SDI。按工程设置断言。
- 无打印时可直接使用业务测试。需要查看 CPU 状态且获准暂停时，单独执行 OpenOCD `debug` 获取 PC/SP 快照。采集失败不自动暂停。CH32V208 实测 `resume` 后时钟可能变化，允许复位时可设 `debug.reset_after=true`。

从工程 `reports/latest.json` 找到 `run.json`，结合 `scope`、`full_loop`、`steps` 和实际断言说明验证范围。PASS 只覆盖所选任务，快照不能证明业务通过。失败时先查日志和 `device_state`，避免重复擦写。

详见[命令、配置和判定](references/profiles.md)、[故障排查](references/troubleshooting.md)及[安装和维护](README.md)。
