# wch-closed-loop

先阅读 [SKILL.md](SKILL.md)，按本次任务选择步骤。适用于 Windows x64 上的沁恒 RISC-V MCU，默认 wlink，可选 OpenOCD 或串口 ISP。使用串口 ISP 前说明免按键条件和上电时机，不支持或未知时提前提示按板卡说明设置 BOOT 跳线或其他启动方式。参考工程不限制芯片、目录、串口或验证方法。

- 工程生成的配置、辅助脚本、测试报告、日志和备份默认放在工程内的 `.wch-loop/`，沿用工程原有构建产物路径。Skill 目录仅供读取，维护 Skill 源码和打包除外。
- 新环境先运行 `scripts\doctor.ps1 -Task base`，其他依赖按任务检查。安装和自动修复需明确授权。
- 入口为 `scripts\wch-loop.cmd <操作> -ProjectDir <工程>`（默认 Restricted 策略可用），或 `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\wch-loop.ps1 <操作> -ProjectDir <工程>`；兼容 closed_loop.ps1。Profile 可临时提供。遵守 [配置和安全说明](references/profiles.md)。
- 型号不匹配、目标不明、越界或保护范围冲突时禁止写入。首次和换板按 first 完成整片备份，失败不得绕过。不得自动解除读保护；仅串口 ISP 的 `isp-unprotect` 可在用户明确授权并传 `-ConfirmUnprotect` 时单独执行，完成后需重新 probe 并再次授权才可烧录。
- 没有用户授权不对设备执行烧录、debug 暂停等操作。有输出可用 monitor（command/tcp/udp/serial/sdi）或 OpenOCD `debug` 快照；debug 会暂停 CPU，不是完整调试闭环，也不计入功能通过。WCH OpenOCD resume 可能改变 CH32V208 时钟，需要恢复时设置 `debug.reset_after=true` 或随后 reset。区分 PASS 的具体范围，报告查看 scope、full_loop 和 steps。不得把 PARTIAL、MANUAL、模拟结果说成实板通过。
- 仅维护源码仓库，不直接编辑已安装副本。文本 UTF-8 无 BOM，PowerShell 脚本仅 ASCII。改动后运行 `dev\checks.ps1`、`python dev\test_loop.py` 和 `python dev\test_monitor.py`。
