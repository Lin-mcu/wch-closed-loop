# 环境与工具链（references/environment.md）

1.1 起支持 `doctor.ps1 -Task base|build|check|wlink|openocd|serial`，1.4.1 起增加 `wchisp`。下文完整自检的依赖按任务选用。OpenOCD 通过 OPENOCD_PATH、PATH 或 MounRiver 安装目录发现。install 默认只检测，明确指定 -Fix 才安装。


`scripts\doctor.ps1` 负责检测；本文件说明检测顺序、环境变量、手工/离线安装方式。
不需要安装 MounRiver Studio（MRS）：只用其独立工具链也可以，完全没装 MRS 时由 Skill 的独立 GCC 压缩包提供工具链。

## 检测顺序与覆盖方式

| 项 | 级别 | 自动发现顺序（`scripts\lib\common.ps1`） | 覆盖用环境变量 |
|---|---|---|---|
| Python 3.x | host 硬性 | `WCH_PYTHON` → PATH `python.exe`/`python3.exe` → `%LOCALAPPDATA%\Programs\Python\Python3*` → `C:\Python3*` → `%ProgramFiles%\Python3*`（要求 `Python 3.x` 且版本输出正常；跳过 Store 占位 stub） | `WCH_PYTHON` |
| pyserial | host 硬性 | `python -c "import serial"` | — |
| WCH RISC-V GCC | host 硬性 | `WCH_GCC_BIN`/`WCH_GCC_DIR` → 运行数据目录 `runtime\toolchain\**\riscv32-wch-elf-gcc.exe`（也接受 `riscv32-unknown-elf-gcc.exe`、`riscv-none-embed-gcc.exe`、`riscv-none-elf-gcc.exe`）→ PATH → MRS 目录（`D:\MounRiver\...\Toolchain\RISC-V Embedded GCC*\bin`、`C:\MounRiver\...`、`MRS_HOME`） | `WCH_GCC_BIN` 或 `WCH_GCC_DIR`（bin 目录或工具链根目录均可） |
| GNU make | host 硬性 | `MAKE_PATH` → PATH `make.exe`/`mingw32-make.exe` → `runtime\make\**\make.exe` → `C:\Program Files (x86)\GnuWin32\bin\make.exe`、`C:\Program Files\GnuWin32\bin\make.exe`、WinGet Links → MRS `...\Build_Tools\Make\bin` | `MAKE_PATH`（exe 或目录） |
| cppcheck | host **可选**（缺失→对应步骤 degraded，结论 PARTIAL） | `CPPCHECK_PATH` → PATH → `C:\Program Files\Cppcheck\cppcheck.exe`、`C:\Program Files (x86)\Cppcheck\cppcheck.exe`、`%LOCALAPPDATA%\Programs\Cppcheck\cppcheck.exe`、WinGet Links → `runtime\cppcheck\**\cppcheck.exe` | `CPPCHECK_PATH`（exe 或目录） |
| wlink | host 硬性 | `WLINK_PATH` → Skill 自带 `third_party\wlink\wlink.exe`（校验 `third_party\wlink\SHA256`，不匹配给 WARN）→ PATH | `WLINK_PATH`（exe 或目录） |
| wchisp（仅 ISP） | host 专项 | `wchisp.path` → `WCHISP_PATH` → 用户 runtime `runtime\wchisp\nightly-20261115\wchisp.exe` → `third_party\wchisp\wchisp.exe` → PATH；对 runtime/bundled 强制校验受测 SHA-256 | `wchisp.path`、`WCHISP_PATH`；可选 `wchisp.sha256` 锁定外部构建 |
| WCH-Link 探针 | target | `wlink list`（只读，不 attach；要求出现 `WCH-Link`，RV 模式） | — |
| 串口 | target | `pyserial list_ports`（打印 COM 号、描述、VID:PID；CH340 为 `1A86:7523`） | — |
| 芯片/UID | target（仅 `-Hardware`） | `wlink status` 解析 `Attached chip:`、`Chip ESIG: FlashSize(NKB) UID(...)`、`Flash protected:`；**无论成功失败最后都执行 `wlink reset quit`** | — |

运行数据目录：`WCH_LOOP_DATA`（默认 `%LOCALAPPDATA%\wch-closed-loop`），包含 `skill\`（安装目录，若不是 clone 就地使用）、`runtime\`（含 `toolchain\`、`wchisp\nightly-20261115\` 等）、`backups\`（旧备份，只读兼容）、`install_log\`、`reports\env_report.json`（独立主机检查，指定 `-ProjectDir` 时写入工程报告目录）、`offline\`（可放离线 GCC/wchisp 压缩包）。

## doctor 退出码与模式

- `doctor.ps1`：0 = host 硬性项无缺失；1 = 有 host 硬性项缺失（target 缺失默认只显示 MISSING，不影响退出码）。
- `-RequireTarget`：target 有缺失也返回 1。
- `-Fix`：先按缺失项执行自动修复，再重建检查列表。自动修复范围（仅这些）：
  - `winget install -e --id Python.Python.3.12`
  - `<python> -m pip install pyserial`
  - `winget install -e --id Cppcheck.Cppcheck`
  - `winget install -e --id GnuWin32.Make`
  - 解压独立 WCH GCC 压缩包（`.7z`/`.zip`，需 7z.exe 或 Windows 自带 tar.exe）：查找顺序 `-OfflineDir` → 环境变量 `WCH_GCC_ARCHIVE` → `<数据目录>\offline\` → 本机已有的 MRS `Toolchain\RISC-V Embedded GCC*.7z`。解压到 `<数据目录>\runtime\toolchain\gcc_<时间>\`。
  - `doctor -Task wchisp -Fix` 仅安装/修复 wchisp：优先读取 `-OfflineDir` 中的 `wchisp.exe` 或 `wchisp-win-x64.zip`；省略离线目录时从 GitHub nightly 下载（内网镜像可用 `-IspZipUrl <HTTPS地址>`）。只接受 SHA-256 与受测 `nightly-20261115` 一致的文件，写入 `<数据目录>\runtime\wchisp\nightly-20261115\wchisp.exe`；已有合法工具不覆盖，损坏的 runtime 副本在替换包通过哈希校验后修复。该专项修复不安装 Python/pyserial 等其他依赖，按诊断另行处理。
  - 所有修复动作写入 `<数据目录>\install_log\install_<时间>.log`。
- **不会自动联网下载 GCC**：GCC 工具链体积较大，请把 WCH 官方/内部镜像的 `RISC-V Embedded GCC15.7z` 放到离线目录，或设置 `WCH_GCC_DIR` 指向已装好的工具链；也可以把该压缩包放在仓库之外的内部共享盘统一分发。
- 自动安装 Python/cppcheck/make 依赖 `winget`（Windows 10/11 自带 App Installer）；无外网时可提前手工装好，或准备安装包人工安装。

## 手工安装参考

```powershell
# winget（需可访问 winget 源）
winget install -e --id Python.Python.3.12
winget install -e --id Cppcheck.Cppcheck
winget install -e --id GnuWin32.Make
winget install -e --id 7zip.7zip          # 仅当需要用 7z.exe 解压 GCC .7z 时

# pyserial（装完 Python 后重开终端）
python -m pip install pyserial
```

### 不装 MounRiver Studio 获取独立 GCC

任选其一：

1. 把 WCH 工具链压缩包（如 `RISC-V Embedded GCC15.7z`，约 50 MB，解压后即 `bin\riscv32-wch-elf-gcc.exe` 等）放到 `-OfflineDir` 或 `%LOCALAPPDATA%\wch-closed-loop\offline\`，运行 `doctor.ps1 -Fix`；或设置 `WCH_GCC_ARCHIVE` 指向该文件。
2. 已有 WCH GCC 安装/解压目录：设置用户环境变量 `WCH_GCC_DIR=<工具链根目录或 bin 目录>`。
3. 已装 MounRiver Studio 的机器会自动发现，无需额外配置（MRS 只是可选来源之一）。

> GCC 工具链遵循其自身开源许可（GCC 为 GPL 等）；本 Skill 不随包分发 GCC。优先使用 WCH 官方下载或公司内部镜像，并用 `SHA256SUMS` 固定版本。

### wchisp（可选串口 ISP 工具，外部 GPL-2.0 软件）

wchisp 是第三方开源工具（GPL-2.0，<https://github.com/ch32-rs/wchisp>），不随 Skill 包分发。使用串口 ISP 或 `isp-unprotect` 前，可用 `doctor -Task wchisp` 检查；已手动进入 ISP 时加 `-BootMode ready` 可跳过 Python/pyserial 等待依赖检查。获准后执行 `doctor -Task wchisp -Fix -OfflineDir D:\Tools`（推荐离线提供受测 `nightly-20261115` 的 `wchisp.exe` 或 `wchisp-win-x64.zip`），或省略 `-OfflineDir` 由 GitHub nightly 下载；只写入与固定 SHA-256 `4a38fbb0c8f535e0c0aece610dca18e6fcece3891f6d5ac58c8132e025a28d21` 一致的 EXE。上游 nightly 会更新；哈希不符会停止并提示改用受测离线包。运行 `wchisp` 的 `tools` 字段与报告会记录来源、版本/SHA-256 及是否命中受测构建；外部版本可显式设置 `wchisp.path` 并用 `wchisp.sha256` 锁定。`isp-unprotect` 默认要求受测构建，若确已核对其他版本包含 `WriteConfig` 修复，才可设置 `wchisp.allow_untested=true`。`wchisp 0.3.0` release 的 `WriteConfig` 长度缺陷会导致解除保护无效，不应使用。

### WCH-Link 驱动

`wlink.exe` 只是命令行工具，WCH-LinkE/WCH-Link 的 USB 驱动需单独安装（WCH 官网，或 MRS 安装目录 `...\others\LinkDrv\WCHLink`）。装好后 `wlink list` 能看到 `WCH-Link#0 ... (RV mode)`。本 Skill 包不包含 WCH 驱动。

## 已验证的工具版本（2026-12-22）

| 工具 | 版本/来源 |
|---|---|
| RISC-V GCC | WCH `riscv32-wch-elf-gcc` 15.2.0（MRS 3 的 `RISC-V Embedded GCC15`；独立压缩包 `RISC-V Embedded GCC15.7z` 同版本） |
| GNU make | MRS 自带 `Build_Tools\Make\bin\make.exe` |
| cppcheck | 2.23.0（winget `Cppcheck.Cppcheck`） |
| Python / pyserial | Python 3.13 / pyserial 3.5 |
| wlink | 0.1.3（ch32-rs/wlink，随包，sha256 见 `third_party\wlink\SHA256`） |
| wchisp | nightly 构建（2026-11-15，ch32-rs/wchisp，GPL-2.0，不随包分发；EXE SHA-256 见上；`0.3.0` release 有 `WriteConfig` 缺陷） |
| WCH-LinkE | 固件 v3.2 (v38)，`WCH-LinkE-CH32V305` |

## wlink 说明

- 来源：<https://github.com/ch32-rs/wlink>（第三方开源，MIT OR Apache-2.0，不是 WCH 官方工具）；上游 README 自述仍在开发中 → 本 Skill 锁定 0.1.3 并校验哈希，profile 中 `flash.custom_cmd` / `verify.custom_cmd` / `reset.custom_cmd` 可替换为 WCH 官方工具或其他烧录 CLI。
- 已知副作用（CH32V208 实测）：`wlink status` / `wlink dump` / `wlink reset run` 会把芯片时钟切到 HSI-PLL 120 MHz（`RCC_CFGR0=0x0034040a`），直到一次真实复位（`wlink reset quit` 或烧录后的复位）才恢复固件的 HSE-PLL 96 MHz（`0x0029040a`）。wlink 完整流程（`run`）在串口验收前通过触发器执行 `wlink reset quit`（capture 写 `settings.json` trigger，旧 builtin 用 `--trigger`）；单独 `serial` 需 profile 设置 `reset.mode=wlink_reset_quit` 才会触发。OpenOCD 的 `debug` 在 `resume` 后同样可能保持 120 MHz（实测 COM4 144000 才正常），可用 `debug.reset_after=true` 或随后 `reset`；v1.3 的 OpenOCD `run` + `capture` 默认先打开串口再触发 `reset run`。不要绕过脚本直接用 115200 抓串口。
- `wlink dump` 单次长度过大会报 `Invalid payload length`，脚本已按 32 KB 分块 dump/回读；profile `backup.chunk_bytes` 可调。
