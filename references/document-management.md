# 文档与运行产物管理（references/document-management.md）

核心原则：**Skill 静态文档、项目文档、运行证据三类分开**；运行产物绝不写进 Skill 包目录（升级覆盖不会丢数据，也不随 zip 分发）。

## 三类文档

| 类别 | 内容 | 位置 | 是否入 Git | 维护者 |
|---|---|---|---|---|
| A. Skill 静态文档 | `SKILL.md`、`AGENTS.md`、`README.md`、`references\*.md`、`profiles\*.json`、`assets\*`、`CHANGELOG.md`、`VERSION`、`LICENSE`、`NOTICE`、`third_party\` 许可证、发布时生成的 `SHA256SUMS` | Skill 仓库 / 安装目录（只读使用；clone 模式可 pull 更新） | 是（Skill 源仓库） | 维护人，随版本发布 |
| B. 项目文档 | `wch-loop.profile.json`、`docs\wch-loop\board.md`、可选的里程碑验收摘要 `docs\wch-loop\acceptance\*.md` | 同事的项目仓库 | **是**，跟代码一起版本化 | 项目负责人/同事 |
| C. 运行产物/证据 | 每次闭环的 `summary.md`、`run.json`、`run.log`、`env_report.json`、`build\`、`static\`、`flash\`、`serial\`；备份与 manifest；`install_log`；`runtime\` | 报告：`<project>\reports\`；备份/安装日志/工具缓存：`%LOCALAPPDATA%\wch-closed-loop\`（可用 `WCH_LOOP_DATA` 改） | **默认否** | 脚本生成，只增不改 |

## 运行产物结构

```
<project>\reports\
├─ latest.json                              最近一次运行指针（run_id、scope、full_loop、verdict、exit_code、run_dir……）
├─ build-record.json                        最近一次成功构建记录（build 或 run；守护未变化产物复用）
└─ runs\20261221_163512_ab12cd\             <YYYYMMDD_HHMMSS>_<6位runid>，一次运行一个目录，不覆盖历史
   ├─ summary.md                            一页人读报告（由 run.json 生成；不要手改）
   ├─ run.json                              机器读总报告（schema_version=1）
   ├─ run.log                               全过程控制台记录
   ├─ env_report.json                       本次动作的工具发现快照
   ├─ build\build.log / size.log            构建命令、退出码、输出；GNU size（可用时）
   ├─ static\cppcheck.log / analyzer.log / custom.log
   ├─ flash\probe.log / backup.log / flash.log / verify.log（可用时还有分段镜像 image*）
   ├─ test_N.log                            每条 tests 命令的独立日志
   ├─ monitor.json / monitor.bin / monitor.log / monitor.stdout.log  网络/自定义 monitor 采集（按类型存在）
   ├─ debug.log                             独立 debug 快照原始输出（WCH_PC/WCH_SP 与可选 wch_loop_snapshot）
   └─ serial\settings.json / capture.bin / capture.log / acceptance.json / verifier.log / reset.log（或 verify.json）

%LOCALAPPDATA%\wch-closed-loop\            （WCH_LOOP_DATA）
├─ skill\                                  install.ps1 安装的 Skill 副本（clone 就地使用时可不经此处）
├─ runtime\toolchain\gcc_<时间>\            doctor -Fix 解压的独立 WCH RISC-V GCC
├─ offline\                                可选：放 RISC-V Embedded GCC15.7z 等离线包
├─ install_log\install_<时间>.log          自动安装记录
├─ reports\env_report.json                 doctor 最近一次自检报告
└─ backups\<chip_uid>\
   ├─ <stamp>_<runid>_<size>_<base>.bin     整片备份（分块 dump 拼接；默认 size 取 probe FlashSize）
   ├─ ranges.json                          独立 backup.range 区域备份的清单（不解除整片备份要求）
   └─ manifest.json                        entries[]：file、base、size、chunk_bytes、sha256、backend、uid、chip、chipid、
                                            created_local/utc、wlink_version、restore_cmd
```

`init`、`inspect`、`plan`、`backups` 只输出 JSON/报告，不创建 `runs\`；执行动作（run/build/check/probe/backup/flash/verify/reset/serial/monitor/debug/test/restore）生成运行目录。资源锁竞争（`Resource busy`）在创建报告前中止，通常没有 run.json。
`run.json` 顶层字段：`schema_version、kind、action、verdict、exit_code、scope、full_loop、backend、channel、channel_label、protection、full_restore、assertions{serial,monitor,tests}、device_state、evidence{native_readback,function_asserted,custom_flash}、run_id、started_local/utc、finished_local/utc、duration_s、skill_version、skill_root、data_root、host、profile{name,path,sha256,schema_version,vendor}、project_dir、project_git{available,commit,dirty,branch}、reports_dir、run_dir、tools、options、backup、fatal_error、problems[]、steps{...}、artifacts`。`debug` 的结构化结果位于 `steps.debug.data`（pc/sp/pc_raw/sp_raw/snapshot/reset_after），不是独立顶层字段。
每一步包含 `status`（PASS/FAIL/SKIPPED/MANUAL/UNAVAILABLE/WARN/NOT_REQUIRED）、`degraded`、`detail`、`elapsed_ms`（自上一个步骤记录以来的墙钟差，包含中间开销）与可选的 `data`（证据与日志相对路径；`debug` 的 `data.pc/sp/pc_raw/sp_raw/snapshot/reset_after/log`、`monitor` 的 `asserted/pattern/log/bin`、`openocd_warning` 的降级标记等）。任何一份历史报告都能对上是哪版 Skill、哪版 profile/代码、哪块板（UID）、哪个固件 sha256 跑出来的。

## 结论与退出码

| verdict | exit | 含义 |
|---|---|---|
| PASS | 0 | 所有启用的步骤通过（禁用/未配置的步骤 SKIPPED 不影响） |
| FAIL | 1 | 有启用步骤失败，或运行中止（如芯片不匹配、备份失败） |
| （用法错误） | 2 | profile 不存在/非法/非 WCH/缺必填字段/工程目录不存在（通常没有 run 报告） |
| PARTIAL | 3 | 无失败，但存在降级/不可用步骤（如 cppcheck 未安装、未确认目标、未配置检查或测试） |
| MANUAL | 4 | 无失败，验证器要求人工确认（不算自动 PASS） |

## 什么进 Git、什么不进

| 进项目 Git | 不进项目 Git（建议写入项目 `.gitignore`，模板 `assets\gitignore.template`） |
|---|---|
| `wch-loop.profile.json`、`docs\wch-loop\board.md`、人工挑选的里程碑摘要 `docs\wch-loop\acceptance\*.md` | `reports\`、`backups\`、`*.local.json`、`*.log`、构建产物 `build/`、`*.bin/.elf/.map` |

- 备份文件（原产品固件）可能敏感：默认放用户级 `%LOCALAPPDATA%\wch-closed-loop\backups\<UID>\`，也可通过 profile `backup.dir` 指到团队受控备份盘；**不进 zip、不进 Skill 仓库、默认不进项目 Git**。
- 里程碑留档：把某次 PASS 的 `summary.md` 摘录（可删去本机路径/用户名/UID）到 `docs\wch-loop\acceptance\` 后提交；原始 `reports\runs\` 仍按保留策略本地清理。
- Skill 仓库不提交：`dist\`（发布 zip）、`runtime\`、`offline\`、`reports\`、`backups\`、`*.local.json`、`*.zip`、`*.bundle`、`*.log`。

## 使用规则

- **只读不改**：`run.json`、`run.log`、`capture.log`、`acceptance.json`、原始日志是证据，不要手改；要补充说明另写 `notes.md` 或重跑。`summary.md` 由脚本从 `run.json` 生成。
- **Agent 读文档顺序**：`SKILL.md` → 项目 `wch-loop.profile.json`；失败时 `references\troubleshooting.md`；写新 profile 时 `references\profiles.md`、`hardware-onboarding.md`；不要每次把所有 references 都读入上下文。
- **新坑回流**：某块板子/某个芯片的新发现先写进项目 `docs\wch-loop\board.md`（入项目 Git）；通用问题由维护人合入 Skill 的 `references\troubleshooting.md` 并升版本。
- **分享/脱敏**：报告含本机路径、用户名、COM 口、UID；备份是原固件。对外分享用 `summary.md` 或挑选后的验收摘要；备份不要通过聊天工具随意传。
- **编码**：全部文本 UTF-8 无 BOM；`.ps1` 仅 ASCII（Windows PowerShell 5.1 对无 BOM 的非 ASCII 会按系统代码页解析）；JSON 使用不转义中文的 UTF-8。
- **版本兼容**：报告与 profile 均带 `schema_version`；Skill 升版本后旧报告仍可读；profile 字段变化在 `CHANGELOG.md` 写明迁移方法。

## 保留与清理

- `reports\runs\` 默认保留最近 30 个（按需调整）：
  ```powershell
  powershell -ExecutionPolicy Bypass -File "<skill>\scripts\prune.ps1" -ProjectDir "<project>" -Keep 30 [-WhatIf]
  ```
  `prune.ps1` 只删除最旧的 `runs\<stamp>_<runid>` 目录，不动 `latest.json`，**永不删除备份**。
- `latest.json` 始终指向最近一次运行（无论 PASS/FAIL），方便脚本/人快速定位。
- 备份没有自动过期清理；确需删除由人根据 manifest 判断。

## Skill 静态文档维护

- `SKILL.md` 保持简短（触发描述 + 工作流 + 红线 + references 导览）；细节写 `references\`，每份标注适用版本/最后验证日期/验证板子。
- `profiles\` 只放**实测验证过**的 profile；每个带 `verified` 字段（日期、板子、skill 版本、备注）。未验证的项目 profile 放各自项目仓库。
- 发版流程见 `references\maintainer-git.md`。
