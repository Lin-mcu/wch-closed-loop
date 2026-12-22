# Git 维护与分发指南（references/maintainer-git.md）

本仓库（`wch-closed-loop`）的根目录本身就是 Skill 目录结构，clone 下来即可用；通过内部 Git 仓库作为唯一源头，发版打 tag，同时提供 Release zip 供普通同事/离线环境使用。

## 1. 仓库布局与分支

```
wch-closed-loop/                 ← Git 仓库根 = Skill 目录
├─ SKILL.md / AGENTS.md / README.md / VERSION / CHANGELOG.md / LICENSE / NOTICE
├─ scripts\   wch-loop.cmd wch-loop.ps1 closed_loop.ps1 doctor.ps1 install.ps1 update.ps1 prune.ps1
│             serial_capture.py serial_acceptance.py image_segments.py network_capture.py
│             lib\ common.ps1 project.ps1 build.ps1 static.ps1 programmer.ps1 backup.ps1 verify.ps1 serial.ps1 report.ps1 runtime.ps1
├─ references\ environment.md profiles.md hardware-onboarding.md troubleshooting.md document-management.md maintainer-git.md
├─ profiles\  ch32v208_eth_rs485_mb.json（历史实测配置）
├─ assets\    profile_minimal.json profile_template.json profile_openocd.json openocd_probe.tcl
│             board.md.template gitignore.template Makefile.example custom_verifier_*
├─ third_party\wlink\ wlink.exe + README/README-upstream/VERSION/SHA256/LICENSE-MIT/LICENSE-APACHE
├─ dev\       checks.ps1 check_utf8.py release.ps1 test_loop.py test_monitor.py（只在仓库中，不进入发布 zip）
├─ .gitattributes / .gitignore
```

- 分支：小团队 `main` 直接维护 + 发布 tag `vX.Y.Z`（SemVer，与 `VERSION` 一致）；较大改动用 `dev` 分支合并前过 `dev\checks.ps1`。`main` 设保护，仅维护人合入与打 tag。
- `.gitattributes`：文本统一规范化（`*.ps1` 工作区 CRLF，二进制标 binary）。`.gitignore` 忽略 `dist\`、`runtime\`、`reports\`、`backups\`、`offline\`、`*.local.json`、`*.zip`、`*.log` 等。
- 绝不入库：真实固件/备份、产品源码、本机 COM 口/用户名配置、工具链压缩包（大文件放 Release 附件或内网共享盘 + SHA256SUMS）。

## 2. 关联远程仓库

```powershell
cd E:\Lin\WCH\wch-closed-loop
git remote add origin <内网Git地址>/wch-closed-loop.git
git push -u origin main
git push origin --tags
```

（本仓库已在本地初始化、提交并打发布 tag（当前 `v1.3.0`）；关联远程后直接 push 即可。）

## 3. 发版流程

```powershell
# 1) 改代码/文档，更新 CHANGELOG.md，修改 VERSION（如 1.3.1）
# 2) 发版前检查（UTF-8 无 BOM、PS 语法、Python 编译、JSON 解析、wlink 哈希、禁止文件）
powershell -ExecutionPolicy Bypass -File dev\checks.ps1
python dev\test_loop.py
python dev\test_monitor.py

# 3) 生成 Release 产物：dist\wch-closed-loop-v<版本>.zip 与 dist\SHA256SUMS.txt
#    zip 内包含顶层目录 wch-closed-loop-v<版本>\ 及逐文件 SHA256SUMS；排除 dev\ .git\ dist\ 等
powershell -ExecutionPolicy Bypass -File dev\release.ps1

# 4) 提交、打 tag、推送
git add -A; git commit -m "release v1.3.1"; git tag -a v1.3.1 -m "wch-closed-loop 1.3.1"
git push origin main --tags
# 5) 在内部 Git 的 Releases 页上传 dist\wch-closed-loop-v<版本>.zip 和 dist\SHA256SUMS.txt
```

`dev\release.ps1` 会先调用 `dev\checks.ps1`；检查失败不会打包。发布 zip 里的 `SHA256SUMS` 覆盖 zip 内每个文件（`<sha256>  <相对路径>`，LF 换行）；`dist\SHA256SUMS.txt` 记录 `dist\wch-closed-loop-v<版本>.zip` 的 sha256，同事下载后先校验：

```powershell
Get-FileHash .\wch-closed-loop-v1.0.0.zip -Algorithm SHA256   # 与 SHA256SUMS.txt 对比
```

## 4. 同事侧两种使用方式

### 克隆模式（推荐给常更新同事）

```powershell
git clone <内网Git地址>/wch-closed-loop.git "$env:LOCALAPPDATA\wch-closed-loop\skill"
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\wch-closed-loop\skill\scripts\install.ps1" -LinkAgents
```

- `install.ps1`：source 等于 install dir 时不会复制（就地使用 clone，`git pull` 即更新）；`-LinkAgents` 在 `%USERPROFILE%\.config\opencode\skills\wch-closed-loop` 与 `-AgentSkillDirs` 指定目录创建 junction；随后默认只运行 `doctor.ps1 -Task base`（不改环境）；显式传 `-Fix` 才自动安装依赖，可用 `-SkipDoctor` / `-OfflineDir`。`-NoFix` 为兼容旧用法保留。
- 其他 Agent：在各自 skills 目录创建指向安装目录的 junction 或副本（如 `-AgentSkillDirs D:\tools\agent-skills`）；不支持 skill 机制的 Agent 直接读 `AGENTS.md`/`README.md`，或纯命令行运行 `scripts\*.ps1`。
- 更新：`powershell -File "<install>\scripts\update.ps1"`（`git pull --ff-only` 后重跑 `install.ps1`）；`update.ps1 -Check` 显示本地版本与 `git ls-remote --tags` 的远程 tag。
- 若未 clone 到安装目录（clone 在别处）：运行该 clone 的 `scripts\install.ps1 -InstallDir <...>` 会复制一份到安装目录（快照模式）；或直接 `-InstallDir` 指向 clone 目录就地使用。

### 发布包模式（普通同事 / 离线）

下载 zip → 校验 sha256 → 解压到任意目录 → `powershell -ExecutionPolicy Bypass -File scripts\install.ps1 -LinkAgents [-OfflineDir <离线工具目录>] [-Fix]`（复制到 `%LOCALAPPDATA%\wch-closed-loop\skill` 并默认只做基础自检；`-Fix` 才安装缺失依赖）。更新：`scripts\update.ps1 -FromZip <新zip>`（或 `-FromDir <新解压目录>`）；同样会清点并同步技能文件、重跑安装自检。无 Git 网络时也可用 `git bundle create wch-closed-loop-v1.0.0.bundle main --tags` 离线传递，对方 `git clone <bundle>` 即可得到带 tag 的仓库。日常运行在默认 `Restricted` 策略下可用 `scripts\wch-loop.cmd <操作> -ProjectDir <工程>`。

## 5. 本地配置与状态（不入库）

| 路径 | 用途 |
|---|---|
| `%LOCALAPPDATA%\wch-closed-loop\skill\` | 安装目录（zip 模式；clone 模式若直接 clone 到此则也是 git 工作树） |
| `%LOCALAPPDATA%\wch-closed-loop\runtime\` | doctor -Fix 解压的工具链/工具 |
| `%LOCALAPPDATA%\wch-closed-loop\backups\<UID>\` | 整片/区域固件备份 + manifest/ranges（受控数据，**不进 Git/zip**） |
| `%LOCALAPPDATA%\wch-closed-loop\install_log\` / `reports\` / `offline\` | 安装日志 / doctor 报告 / 离线安装包目录 |
| `<project>\reports\` | 闭环运行报告（建议 `.gitignore`；`prune.ps1` 清理旧 run） |

可用环境变量 `WCH_LOOP_DATA` 改运行数据根目录（便于把工具缓存/备份放到团队盘）。

## 6. 维护与协作约定

- **Issue / 反馈模板建议**：附 `doctor.ps1 -Quiet` 的 `env_report.json`、`run.json` 的 `verdict/problems/steps` 摘要、chip/UID、Skill 版本；不要附备份文件、完整日志里的本机用户名/路径（脱敏后给摘要）。
- **第三方升级**（wlink / 工具链 / cppcheck 版本）：更新 `third_party\wlink\*` 时同步改 `SHA256`、`VERSION`、`README.md`，在 `CHANGELOG.md` 记录并跑本机闭环回归；GCC 版本写在 `references\environment.md` 的已验证版本表。
- **已验证 profile 提升**：同事项目里跑通的 profile，若具复用价值，整理后放 `profiles\`，补齐 `verified` 字段并附日期/板子/报告版本；未验证的模板不要混入 `profiles\`。
- **许可证**：本仓库 MIT；`third_party\wlink` 为 MIT OR Apache-2.0（保留两份 LICENSE 与 `NOTICE`）；不随包分发 GCC/驱动/离线安装包（如内网 Release 附件附带，需符合各自许可与公司规定）。
- **兼容性**：修改 profile/report 字段时升 `schema_version` 并在 `CHANGELOG.md` 写迁移说明；脚本保持 Windows PowerShell 5.1 兼容与 `.ps1` 纯 ASCII。
