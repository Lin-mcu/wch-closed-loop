# AGENTS.md（不依赖 Skill 机制的 Agent / 人读入口）

本仓库/目录是 `wch-closed-loop`（沁恒 WCH 芯片嵌入式闭环流程）。请先阅读 `SKILL.md` 并按其中
“入口命令 / 工作流 / 红线”执行；`SKILL.md` 同时是支持 skills 的客户端的入口文件。

要点速查：

- 仅支持沁恒（WCH）芯片；项目通过 `wch-loop.profile.json` 接入（模板：`assets\profile_template.json`，
  字段说明：`references\profiles.md`）。
- 新环境先跑 `scripts\doctor.ps1`（可 `-Fix`）；缺硬性工具先修复，不要硬跑闭环。
- 闭环入口：`scripts\closed_loop.ps1 -ProfilePath <project>\wch-loop.profile.json -ProjectDir <project>`；
  报告位于 `<project>\reports\runs\<stamp>_<runid>\summary.md` 与 `run.json`。
- 结论含义：`PASS`(0)、`FAIL`(1)、`PARTIAL`(3)、`MANUAL`(4)、用法/中止(2)；`PARTIAL`/`MANUAL` 不是 `PASS`。
- 红线：芯片不匹配禁止烧录；首次/换板未完成整片备份（`backup.mode=first`）禁止擦除烧录；不静默跳过失败步骤；
  不编辑已安装的 Skill 目录（改进走 Skill 仓库）。
- 常见故障先查 `references\troubleshooting.md`（例如 wlink attach 后 CH32V208 时钟变成 120 MHz 导致
  115200 串口乱码：采集前必须 `wlink reset quit`，脚本已内置）。
- 纯命令行可独立运行全部脚本，不依赖任何 Agent 专属工具；所有文本文件 UTF-8 无 BOM，脚本（`.ps1`）仅 ASCII。
