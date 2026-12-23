"""Windows CLI regression tests. Only the isolated copy gets mock probe functions."""
import json
from datetime import datetime, timedelta, timezone
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MOCK = r"""
function Find-Wlink { return @{path='fake-link'; version='test'} }
function Find-OpenOcd { return @{path='fake-ocd'; version='test'} }
function Get-ProjectGitInfo { return @{available=$false} }
function Find-Gcc {}
function Find-Make {}
function Invoke-Exe($Exe,$Arguments,$TimeoutSec,$WorkingDirectory,$ReadyFile='', $Prompt='', $PromptFile='', $PromptMeta=@{}) {
    if ($Arguments[0] -like '*isp_wait.py') {
        if ($Arguments[1] -ne 'COM171') { throw 'Wrong ISP port' }
        if ($env:ISP_TIMEOUT -and $Arguments[3] -like '*power_on.ready') { return @{code=2;text='No ISP handshake'} }
        return @{code=0;text='7017'}
    }
    if ($Exe -like '*fake-isp.exe') {
        if (($Arguments[0..2] -join ' ') -ne '-s -p COM171') { throw 'Unexpected UART arguments' }
        if ($env:ISP_RETRY -and $Arguments[3] -eq 'info') {
            $script:infoCount++
            if ($script:infoCount -le [int]$env:ISP_RETRY) { return @{code=1;text='Operation timed out';lines=@('Operation timed out')} }
        }
        if ($env:ISP_BUSY) { return @{code=1;text=$env:ISP_BUSY;lines=@($env:ISP_BUSY)} }
        if ($Arguments[3] -eq 'config' -and $Arguments[4] -eq 'unprotect') {
            [IO.File]::AppendAllText($env:ISP_CMD_LOG, ($Arguments -join ' ') + [char]10)
            if ($env:ISP_UNPROTECT_FAIL) { return @{code=1;text='unprotect failed';lines=@('unprotect failed')} }
            if (!$env:ISP_UNPROTECT_NOEFFECT -and $env:ISP_CLEARED_FILE) { [IO.File]::WriteAllText($env:ISP_CLEARED_FILE, '1') }
            $ctext = 'Code Flash unprotected' + [char]10 + 'Device reset'
            return @{code=0;text=$ctext;lines=@($ctext -split [char]10)}
        }
        if ($env:ISP_FORMAT -eq 'ch58x') {
            $text="Chip: CH584[0x8416] (Code Flash: 448KiB, Data EEPROM: 32KiB)" + [char]10
            $text += "Chip UID: $env:TEST_UID" + [char]10
            $text += "BTVER(bootloader ver): 02.30" + [char]10
            $text += "Current config registers: ffffffffffffffff4d0fff4f000203008521336232dcea5f" + [char]10
            $text += "RESERVED: 0xFFFFFFFF" + [char]10
            $text += "WPROTECT: 0xFFFFFFFF" + [char]10
            $text += "  [0:0]   NO_KEY_SERIAL_DOWNLOAD 0x1 (0b1)" + [char]10
            $text += "  [1:1]   DOWNLOAD_CFG 0x1 (0b1)" + [char]10
            $text += "USER_CFG: 0x4FFF0F4D" + [char]10
            $text += "  [3:3]   CFG_RESET_EN 0x1 (0b1)" + [char]10
            $text += "  [4:4]   CFG_DEBUG_EN 0x0 (0b0)" + [char]10
            $text += "  [6:6]   CFG_BOOT_EN 0x1 (0b1)" + [char]10
            $text += "  [7:7]   CFG_ROM_READ 0x0 (0b0)" + [char]10
            if ($Arguments[3] -eq 'flash') {
                $text += "min number of erased sectors to 8; Erased 8 code flash sectors" + [char]10
                [IO.File]::AppendAllText($env:TEST_LOG, ($Arguments -join ' '))
            }
            if ($Arguments[3] -in 'flash','verify' -and !$env:ISP_BAD) { $text += 'Verify OK' + [char]10 }
            return @{code=0;text=$text;lines=@($text -split [char]10)}
        }
        $text="Chip: CH32TEST[0x7017] (Code Flash: 1KiB)" + [char]10 + "Chip UID: $env:TEST_UID"
        $cleared = ($env:ISP_CLEARED_FILE -and (Test-Path -LiteralPath $env:ISP_CLEARED_FILE))
        $readCfg = '1'
        if ($env:ISP_PROTECTED_MODE -in 'read_protected','cross_conflict') { $readCfg = '' }
        elseif (!$cleared -and ($env:ISP_PROTECTED_MODE -eq 'protected' -or $env:ISP_BLOCK)) { $readCfg = '0' }
        $cfgLine = 'NO_KEY_SERIAL_DOWNLOAD = 1'
        if ($readCfg) { $cfgLine += ' CFG_ROM_READ=' + $readCfg }
        $text += [char]10 + $cfgLine
        if ($Arguments[3] -eq 'flash') { $text += [char]10 + 'set min number of erased sectors to 8; Erased 8 code flash sectors' }
        if ($cleared) {
            $text += [char]10 + 'Code Flash protected: false' + [char]10 + 'WRP: 0xFFFFFFFF'
        } elseif ($env:ISP_PROTECTED_MODE -eq 'protected' -or $env:ISP_BLOCK) {
            $text += [char]10 + 'Code Flash protected: true' + [char]10 + 'WRP: 0xFFFFFFFF'
        } elseif ($env:ISP_PROTECTED_MODE -eq 'write_protected') {
            $text += [char]10 + 'Code Flash protected: false' + [char]10 + 'WRP: 0xFFFFFFFE'
        } elseif ($env:ISP_PROTECTED_MODE -eq 'read_protected') {
            $text += [char]10 + 'read protection: enabled'
        } elseif ($env:ISP_PROTECTED_MODE -eq 'cross_conflict') {
            $text += [char]10 + 'Code Flash protected: true' + [char]10 + 'read protection: disabled'
        } elseif ($env:ISP_PROTECTED_MODE -ne 'unknown') {
            $text += [char]10 + 'Code Flash protected: false' + [char]10 + 'WRP: 0xFFFFFFFF'
        }
        if ($env:ISP_EXTRA) { $text += [char]10 + $env:ISP_EXTRA }
        if ($Arguments[3] -eq 'flash') { [IO.File]::AppendAllText($env:TEST_LOG, ($Arguments -join ' ')) }
        if ($Arguments[3] -in 'flash','verify' -and !$env:ISP_BAD) { $text += [char]10 + 'Verify OK' }
        return @{code=0;text=$text;lines=@($text -split [char]10)}
    }
    if ($Exe -like '*python.exe') { return Invoke-RealExe $Exe $Arguments $TimeoutSec $WorkingDirectory }
    $addr = $null; $write = $false
    if ($Arguments[0] -eq '-d') { $Arguments = $Arguments[2..($Arguments.Count-1)] }
    $cmd = $Arguments -join ' '
    $text = ''
    if ($Exe -eq 'fake-link') {
        switch ($Arguments[0]) {
            'list' {
                if (!$env:NO_DEVICE) { $text = 'WCH-Link#0' }
                if ($env:MULTI) { $text += [char]10 + 'WCH-Link#1' }
            }
            'status' { $text = "Attached chip: CH32TEST (ChipID: 0x1234)" + [char]10 + "Chip ESIG: FlashSize(1 KB) UID($env:TEST_UID)" }
            'dump' { $file=$Arguments[4]; $addr=$Arguments[1]; $len=$Arguments[2] }
            'flash' { $file=$Arguments[-1]; $addr=$Arguments[-4]; $write=$true }
            'reset' {}
            default { throw $cmd }
        }
    } elseif ($Exe -eq 'fake-ocd') {
        $text = "WCH_LOOP_ID CH32TEST $env:TEST_UID 1024" + [char]10 + 'WCH_LOOP_DONE'
        if ($cmd -match 'WCH_PC \[reg pc\]' -and !$env:OCD_NO_PC) {
            $text += [char]10 + 'WCH_PC pc (/32): 0x00004200'
            $text += [char]10 + 'WCH_SP sp (/32): 0x00001000'
        }
        if ($cmd -match 'dump_image \{(.+?)\} (0x\w+) (\d+)') { $file=$Matches[1]; $addr=$Matches[2]; $len=$Matches[3] }
        elseif ($cmd -match 'flash write_image erase \{(.+?)\} (0x\w+) bin') {
            if (!$cmd.Contains('target changed')) { throw 'unguarded OpenOCD write' }
            $file=$Matches[1]; $addr=$Matches[2]; $write=$true
        }
    } else { throw "Unexpected external executable $Exe" }
    if ($env:OCD_BLOCK -and $Exe -eq 'fake-ocd') { $text += [char]10 + 'WCH_PROTECTION read_protected' }
    if ($env:OCD_ERROR -and $Exe -eq 'fake-ocd') { $text += [char]10 + 'Error: Unsupported register (enum gdb_regno)(8)' }
    if ($env:UNKNOWN_SIZE) { $text=$text.Replace('FlashSize(1 KB)','') }
    if ($env:BENIGN_OCD_ERROR -and $write -and $Exe -eq 'fake-ocd') {
        $text = 'Error: Unsupported register (enum gdb_regno)(8)' + [char]10 + $text
    }
    if ($addr) {
        $mem=[IO.File]::ReadAllBytes($env:TEST_FLASH)
        if ($write) {
            [IO.File]::AppendAllText($env:TEST_LOG, $cmd)
            $data=[IO.File]::ReadAllBytes($file)
            [array]::Copy($data,0,$mem,[int]$addr,$data.Length)
            [IO.File]::WriteAllBytes($env:TEST_FLASH,$mem)
        } else {
            if ($env:TEST_FAIL) { throw 'dump failure' }
            [IO.File]::WriteAllBytes($file,$mem[([int]$addr)..([int]$addr+[int]$len-1)])
        }
    }
    return @{code=0;text=$text;lines=@($text -split [char]10)}
}
"""


def run(root):
    scripts = root / "skill/scripts"
    shutil.copytree(ROOT / "scripts", scripts)
    common = scripts / "lib/common.ps1"
    common.write_text(common.read_text().replace("function Invoke-Exe {", "function Invoke-RealExe {") + MOCK)
    # Keep mock CLI runs from colliding with a real hardware session's mutexes in the same Windows session.
    runtime = scripts / "lib/runtime.ps1"
    lock_prefix = f"Local\\WchLoopTest{os.getpid()}-"
    runtime.write_text(runtime.read_text(encoding="utf-8").replace("Local\\WchLoop-", lock_prefix), encoding="utf-8")
    env = dict(os.environ, WCH_LOOP_DATA=str(root / "runtime"), TEST_UID="ab-cd-12-34",
               TEST_FLASH=str(root / "mem"), TEST_LOG=str(root / "writes"),
               ISP_CMD_LOG=str(root / "ispcmd"))
    env.pop("WCHISP_PATH", None)
    (root / "ispcmd").write_text("")
    env.pop("PSModulePath", None)
    (root / "mem").write_bytes(bytes(1024))
    (root / "board.cfg").touch()
    (root / "build.cmd").write_text("@echo demo>demo.bin\n")
    profile = {}
    path = root / "wch-loop.profile.json"

    def call(action, extra=()):
        if profile:
            path.write_text(json.dumps(profile))
        return subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                               scripts / "closed_loop.ps1", "-ProjectDir", root, "-Action", action, *extra],
                              env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=45)

    def check(action, code=0, write=False, extra=()):
        log = root / "writes"
        log.write_text("")
        proc = call(action, extra)
        output = proc.stdout.decode("utf-8", "replace")
        assert proc.returncode == code and bool(log.stat().st_size) == write, output
        report = json.loads((root / ".wch-loop/reports/latest.json").read_text())
        result = json.loads(Path(report["run_json"]).read_text())
        assert result["exit_code"] == code and report["run_id"] in output, output
        print(action, code, result["scope"], result["fatal_error"], flush=True)
        return result

    assert not check("build")["full_loop"]
    (root / "another.bin").write_bytes(b"ambiguous")
    check("build", 1)
    (root / "another.bin").unlink()
    check("run", 3)
    profile.update(build=dict(cmd="build.cmd", bin="demo.bin"), chip=dict(
        probe_match="CH32TEST", flash_base=0, wlink_chip="CH32TEST"), flash=dict(address=16),
        backup=dict(chunk_bytes=512), tests=[dict(cmd="echo OK",expect_regex="OK"), dict(cmd="echo OK2")])
    assert not check("run", extra=["-SkipFlash", "-SkipSerial", "-SkipStatic"])["full_loop"]
    assert check("run", write=True)["full_loop"]
    fake = root / "fake-isp.exe"
    fake.touch()
    profile["wchisp"] = dict(path=str(fake), port="COM171", boot_mode="power_on")
    profile["flash"] = dict(tool="wchisp", address=0)
    profile["chip"]["physical_size"] = 1024
    isp = check("run", write=True)
    assert isp["full_loop"] and isp["evidence"]["isp_verify"] and not isp["evidence"]["native_readback"]
    assert isp["backup"]["source"] == "existing"
    assert isp["tools"]["wchisp"]["source"] == "profile"
    entry = isp["evidence"]["isp_entry"]
    assert entry["handshake"] and entry["physical_boot"] == "unconfirmed"
    assert entry["layout"]["erased_sectors"] == 8 and entry["layout"]["minimum_sectors"] == 8
    flags = isp["steps"]["probe"]["data"]["flags"]
    assert flags["no_key_download"] == "enabled" and flags["raw"]["CFG_ROM_READ"] == "1"
    assert flags["read_protection"] == "disabled"
    state = json.loads((root / ".wch-loop/state.json").read_text())
    assert state["model"] == "CH32TEST" and state["prompt_mode"] == "power_on"
    profile["wchisp"]["boot_mode"] = "auto"
    assert check("probe")["evidence"]["isp_entry"]["attempts"] == ["power_on"]
    env["ISP_TIMEOUT"] = "1"
    assert check("probe")["evidence"]["isp_entry"]["attempts"] == ["power_on", "manual"]
    del env["ISP_TIMEOUT"]
    assert check("probe")["evidence"]["isp_entry"]["attempts"] == ["manual"]
    profile["wchisp"]["boot_mode"] = "power_on"
    assert not isp["evidence"]["app_output_matched"]
    env["ISP_RETRY"] = "1"
    probe = check("probe")
    assert probe["evidence"]["isp_entry"]["info_retried"]
    assert all((Path(probe["run_dir"]) / f"flash/info-{i}.log").exists() for i in (1, 2))
    event = json.loads((root / ".wch-loop/temp/isp_prompt.json").read_text())
    assert event["status"] == "completed" and event["run_id"] == probe["run_id"] and "message" not in event
    env["ISP_RETRY"] = "2"
    assert "timed out" in check("probe", 1)["fatal_error"]
    assert json.loads((root / ".wch-loop/temp/isp_prompt.json").read_text())["status"] == "failed"
    env["ISP_RETRY"] = "1"
    assert "timed out" in check("flash", 1, extra=["-IspProbeRunId", probe["run_id"]])["fatal_error"]
    del env["ISP_RETRY"]
    resume = ["-IspProbeRunId", probe["run_id"]]
    assert check("flash", write=True, extra=resume)["evidence"]["isp_entry"]["attempts"] == []
    env["TEST_UID"] = "ab-cd-56-78"
    assert "changed since ISP probe" in check("flash", 1, extra=resume)["fatal_error"]
    env["TEST_UID"] = "ab-cd-12-34"
    assert "Expected successful ISP probe" in check("flash", 1, extra=["-IspProbeRunId", isp["run_id"]])["fatal_error"]
    for extra in ["read protection: enabled", "[7:7] CFG_ROM_READ 0x0", "WRP: 0xFFFFFFFE", "Code Flash protected: true"]:
        env["ISP_EXTRA"] = extra
        blocked = check("flash", 1)
        assert blocked["protection"] == "conflict" and blocked["steps"]["protection"]["status"] == "BLOCKED", blocked
    del env["ISP_EXTRA"]
    env["ISP_PROTECTED_MODE"] = "cross_conflict"
    blocked = check("flash", 1)
    assert blocked["protection"] == "conflict" and blocked["steps"]["protection"]["status"] == "BLOCKED", blocked
    del env["ISP_PROTECTED_MODE"]
    saved_mode = profile["wchisp"]["boot_mode"]
    profile["wchisp"]["boot_mode"] = "bogus"
    bad = call("flash", ["-IspProbeRunId", probe["run_id"]])
    assert bad.returncode == 2 and b"Expected wchisp.boot_mode" in bad.stdout, bad.stdout
    profile["wchisp"]["boot_mode"] = saved_mode
    profile["monitor"] = dict(cmd="echo HEARTBEAT", expect_regex="HEARTBEAT")
    heartbeat = check("run", write=True)
    assert heartbeat["evidence"]["app_output_matched"] and "APP output matched" in heartbeat["device_state"]
    del profile["monitor"]
    linked = ["-FlashRunId", isp["run_id"]]
    stage = check("test", extra=linked)
    assert stage["staged_acceptance"]["assertions_passed"] and not stage["full_loop"]
    missing = check("test", 1, extra=["-FlashRunId", "20260101_000000_abcdef"])
    assert "Expected successful verified ISP flash report" in missing["fatal_error"]
    profile["chip"]["model"] = "CH_OTHER"
    mismatch = check("test", 1, extra=linked)
    assert "Linked flash model mismatch" in mismatch["fatal_error"]
    del profile["chip"]["model"]
    saved_tests = profile["tests"]
    profile["tests"] = [dict(cmd="echo NO", expect_regex="YES")]
    failed_assert = check("test", 1, extra=linked)
    assert failed_assert["staged_acceptance"] and not failed_assert["staged_acceptance"]["assertions_passed"]
    profile["tests"] = saved_tests
    profile["chip"]["uid"] = "ff-aa-bb-cc"
    assert "UID mismatch" in check("test", 1, extra=linked)["fatal_error"]
    del profile["chip"]["uid"]
    old_image = (root / "demo.bin").read_bytes()
    (root / "demo.bin").write_bytes(b"changed")
    assert "firmware" in check("test", 1, extra=linked)["fatal_error"]
    (root / "demo.bin").write_bytes(old_image)
    profile["wchisp"]["sha256"] = "0" * 64
    assert "SHA256" in check("flash", 1)["fatal_error"]
    del profile["wchisp"]["sha256"]
    profile["wchisp"]["boot_mode"] = "manual"
    assert "jumper" in check("plan")["steps"]["isp_entry"]["detail"]
    profile["wchisp"]["boot_mode"] = "ready"
    check("verify")
    env["ISP_BUSY"] = "Error: \u62d2\u7edd\u8bbf\u95ee\u3002"
    busy = check("probe", 1)
    assert "Cannot open COM171" in busy["fatal_error"] and busy["steps"]["probe"]["status"] == "FAIL"
    env["ISP_BUSY"] = "Response has invalid serial header [5b, 44]"
    msg = check("flash", 1)["fatal_error"]
    assert "Possible APP output '[D'" in msg and "BOOT" in msg and "[5b, 44]" in msg
    env["ISP_BUSY"] = "Response has invalid serial header [00, ff]"
    msg = check("probe", 1)["fatal_error"]
    assert "Unexpected UART data" in msg and "APP output" not in msg
    del env["ISP_BUSY"]
    # Explicit UART ISP unprotect: confirmation, identity checks, status transition, separate logs, no flash.
    cmd_log = root / "ispcmd"
    cleared = root / "isp-cleared"
    profile["chip"]["uid"] = "ab-cd-12-34"
    env["ISP_CLEARED_FILE"] = str(cleared)
    cmd_log.write_text("")
    proc = call("isp-unprotect")
    assert proc.returncode == 2 and b"ConfirmUnprotect" in proc.stdout, proc.stdout
    assert cmd_log.read_text() == ""
    proc = call("probe", ["-ConfirmUnprotect"])
    assert proc.returncode == 2 and b"applies to isp-unprotect only" in proc.stdout, proc.stdout
    res = check("isp-unprotect", 1, extra=["-ConfirmUnprotect"])
    assert "tested wchisp build" in res["fatal_error"] and res["steps"]["isp_tool"]["status"] == "FAIL"
    assert cmd_log.read_text() == ""
    profile["wchisp"]["allow_untested"] = True
    res = check("isp-unprotect", 1, extra=["-ConfirmUnprotect"])
    assert "already unprotected" in res["fatal_error"] and res["steps"]["unprotect"]["status"] == "FAIL"
    assert cmd_log.read_text() == ""
    env["ISP_EXTRA"] = "CFG_ROM_READ=0"
    blocked = check("isp-unprotect", 1, extra=["-ConfirmUnprotect"])
    assert blocked["steps"]["protection"]["status"] == "BLOCKED" and not cmd_log.read_text()
    del env["ISP_EXTRA"]
    env["ISP_PROTECTED_MODE"] = "unknown"
    res = check("isp-unprotect", 1, extra=["-ConfirmUnprotect"])
    assert "Cannot confirm protection" in res["fatal_error"] and cmd_log.read_text() == ""
    env["ISP_PROTECTED_MODE"] = "protected"
    env["TEST_UID"] = "ab-cd-99-99"
    res = check("isp-unprotect", 1, extra=["-ConfirmUnprotect"])
    assert "Target mismatch" in res["fatal_error"] and cmd_log.read_text() == ""
    env["TEST_UID"] = "ab-cd-12-34"
    del profile["chip"]["uid"]
    proc = call("isp-unprotect", ["-ConfirmUnprotect"])
    assert proc.returncode == 2 and b"chip.uid" in proc.stdout, proc.stdout
    assert cmd_log.read_text() == ""
    profile["chip"]["uid"] = "ab-cd-12-34"
    cleared.unlink(missing_ok=True)
    cmd_log.write_text("")
    res = check("isp-unprotect", extra=["-ConfirmUnprotect"])
    assert res["scope"] == "isp-unprotect" and res["verdict"] == "PASS" and not res["full_loop"]
    assert res["steps"]["probe"]["data"]["protection"] == "protected"
    assert res["steps"]["unprotect"]["status"] == "PASS"
    assert res["steps"]["unprotect"]["data"]["before"] == "protected"
    assert res["steps"]["unprotect"]["data"]["after"] == "unprotected"
    assert res["evidence"]["isp_unprotect"] is True and res["protection"] == "unprotected"
    assert res["device_state"] == "unprotect confirmed; no flash performed"
    assert "config unprotect" in cmd_log.read_text() and "flash" not in cmd_log.read_text()
    rdir = Path(res["run_dir"])
    assert (rdir / "unprotect/unprotect.log").exists() and (rdir / "unprotect/after.log").exists()
    assert "ISP unprotect: True" in (rdir / "summary.md").read_text(encoding="utf-8")
    assert cleared.exists()
    cleared.unlink(missing_ok=True)
    env["ISP_PROTECTED_MODE"] = "read_protected"
    res = check("isp-unprotect", extra=["-ConfirmUnprotect"])
    assert res["steps"]["probe"]["data"]["protection"] == "read_protected"
    assert res["steps"]["unprotect"]["data"]["before"] == "read_protected"
    assert res["steps"]["unprotect"]["data"]["after"] == "unprotected"
    cleared.unlink(missing_ok=True)
    env["ISP_PROTECTED_MODE"] = "write_protected"
    res = check("isp-unprotect", extra=["-ConfirmUnprotect"])
    assert res["steps"]["probe"]["data"]["protection"] == "write_protected"
    assert res["steps"]["unprotect"]["data"]["before"] == "write_protected"
    cleared.unlink(missing_ok=True)
    env["ISP_PROTECTED_MODE"] = "protected"
    env["ISP_UNPROTECT_NOEFFECT"] = "1"
    res = check("isp-unprotect", 1, extra=["-ConfirmUnprotect"])
    assert "not confirmed" in res["fatal_error"] and "WriteConfig" in res["fatal_error"] and res["steps"]["unprotect"]["status"] == "FAIL"
    del env["ISP_UNPROTECT_NOEFFECT"]
    env["ISP_UNPROTECT_FAIL"] = "1"
    res = check("isp-unprotect", 1, extra=["-ConfirmUnprotect"])
    assert "wchisp unprotect failed" in res["fatal_error"] and res["steps"]["unprotect"]["status"] == "FAIL"
    del env["ISP_UNPROTECT_FAIL"]
    for k in ("ISP_PROTECTED_MODE", "ISP_CLEARED_FILE"):
        env.pop(k, None)
    profile["wchisp"].pop("allow_untested", None)
    profile["chip"].pop("uid", None)
    cleared.unlink(missing_ok=True)
    # Real wchisp nightly CH58x output: parse bitfield lines and block writes on CFG_ROM_READ=0.
    profile["chip"]["probe_match"] = "CH584"
    env["ISP_FORMAT"] = "ch58x"
    nightly = check("probe")
    assert nightly["steps"]["probe"]["data"]["protection"] == "read_protected", nightly
    nf = nightly["steps"]["probe"]["data"]["flags"]
    linked_block = check("flash", 1, extra=["-IspProbeRunId", nightly["run_id"]])
    assert "Linked probe reports protection" in linked_block["fatal_error"]
    assert linked_block["linked_probe"]["protection"] == "read_protected"
    assert linked_block["linked_probe"]["device_reprobed"] is False
    assert nf["read_protection"] == "enabled"
    assert nf["debug_access"] == "disabled"
    assert nf["no_key_download"] == "enabled"
    assert nf["raw"]["CFG_ROM_READ"] == "0x0"
    assert nf["raw"]["CFG_DEBUG_EN"] == "0x0"
    assert nf["raw"]["CFG_BOOT_EN"] == "0x1"
    assert nf["raw"]["NO_KEY_SERIAL_DOWNLOAD"] == "0x1"
    assert nf["raw"]["USER_CFG"] == "0x4FFF0F4D"
    blocked = check("flash", 1)
    assert "Target protected" in blocked["fatal_error"]
    assert blocked["steps"]["probe"]["status"] == "PASS"
    assert blocked["steps"]["protection"]["status"] == "BLOCKED"
    assert blocked["steps"]["flash"]["status"] == "SKIPPED"
    assert (root / "writes").read_text() == ""
    cmd_log.write_text("")
    profile["chip"]["uid"] = "ab-cd-12-34"
    profile["wchisp"]["allow_untested"] = True
    res = check("isp-unprotect", 1, extra=["-ConfirmUnprotect"])
    assert "CH5x" in res["fatal_error"] and "no unprotect performed" in res["fatal_error"], res
    assert cmd_log.read_text() == ""
    profile["wchisp"].pop("allow_untested", None)
    profile["chip"].pop("uid", None)
    env.pop("ISP_FORMAT", None)
    profile["chip"]["probe_match"] = "CH_OTHER"
    check("flash", 1)
    profile["chip"]["probe_match"] = "CH32TEST"
    env["ISP_BLOCK"] = "1"
    check("flash", 1)
    del env["ISP_BLOCK"]
    env["ISP_BAD"] = "1"
    check("flash", 1, write=True)
    del env["ISP_BAD"]
    env["TEST_UID"] = "ab-cd-56-78"
    assert "backup" in check("flash", 1)["fatal_error"]
    env["TEST_UID"] = "ab-cd-12-34"
    profile["flash"]["preserve"] = [dict(address=900, size=4)]
    check("flash", 1)
    profile["flash"] = dict(tool="wchisp", address=16)
    check("plan", 1)
    del profile["wchisp"], profile["chip"]["physical_size"]
    profile["flash"] = dict(address=16)
    env["UNKNOWN_SIZE"] = "1"
    profile["chip"]["flash_size_bytes"] = 128
    check("flash",1)
    del env["UNKNOWN_SIZE"], profile["chip"]["flash_size_bytes"]
    profile["build"]["cmd"] = "echo nothing built"
    assert "unchanged" in check("run",1)["fatal_error"]
    profile["build"]["cmd"] = "build.cmd"
    profile["chip"]["physical_size"] = 1024
    profile["flash"]["images"] = [dict(file="demo.bin")]
    assert check("plan")["steps"]["plan"]["data"]["segments"][0]["address"] == "0x00000010"
    del profile["flash"]["images"]
    profile["chip"]["model"] = "CH32T"
    check("flash",1)
    del profile["chip"]["model"]
    profile["flash"]["custom_cmd"]="echo nothing"
    profile["verify"]=dict(custom_cmd="echo OK")
    assert not check("run")["full_loop"]
    del profile["flash"]["custom_cmd"],profile["verify"]
    assert check("flash", write=True)["backup"]["source"] == "existing"
    check("verify")
    last = json.loads((root / ".wch-loop/reports/latest.json").read_text())
    assert last["full_loop"] is False
    manifest = next((root / ".wch-loop/backups").glob("*/manifest.json"))
    saved = json.loads(manifest.read_text())["entries"][0]["file"]
    legacy = root / "runtime/backups" / manifest.parent.name
    shutil.copytree(manifest.parent, legacy)
    legacy_hash = (legacy / "manifest.json").read_bytes()
    (manifest.parent / saved).write_bytes(b"damaged")
    assert Path(check("flash", write=True)["backup"]["file"]).parent == legacy
    assert (legacy / "manifest.json").read_bytes() == legacy_hash
    (legacy / saved).write_bytes(b"damaged")
    assert check("flash", write=True)["backup"]["source"] == "created"
    env["NO_DEVICE"] = "1"
    check("run", 3)
    del env["NO_DEVICE"]
    env["MULTI"] = "1"
    check("flash", 1)
    profile["wlink"] = dict(device="1a86:8010:AA0000")
    check("flash", write=True)
    del env["MULTI"], profile["wlink"]
    profile["chip"]["flash_size_bytes"] = 512
    profile["backup"]["size_bytes"] = 1024
    assert check("flash", write=True)["backup"]["size"] == 1024
    profile["backup"]["range"] = dict(address=32, size=47)
    assert check("backup")["backup"]["size"] == 47
    full = check("backup", extra=["-Full"])["backup"]
    assert full["size"] == 1024
    args = ["-BackupId", Path(full["file"]).name]
    env["TEST_UID"] = "12-34-56-78"
    check("restore",1,extra=args)
    env["TEST_UID"] = "ab-cd-12-34"
    (root / "mem").write_bytes(bytes(1024))
    check("restore",write=True,extra=args)
    assert (root / "mem").read_bytes() == Path(full["file"]).read_bytes()
    del profile["backup"]["range"]
    assert check("flash", write=True)["backup"]["source"] == "existing"
    profile["static"] = dict(cmd="echo OK",expect_regex="OK")
    check("check")
    profile["static"] = dict(policy="warn", cmd="exit /b 1")
    assert check("check")["steps"]["check"]["status"] == "WARN"
    del profile["static"]
    original = profile["tests"]
    profile["tests"] = [dict(cmd="echo NO",expect_regex="YES",retries=1,timeout_s=3)]
    assert check("test",1)["steps"]["test_1"]["data"]["attempts"] == 2
    profile["tests"] = [dict(cmd="powershell -NoProfile -Command Start-Sleep 6",timeout_s=1)]
    assert check("test",1)["steps"]["test_1"]["data"]["exit"] == 124
    profile["tests"] = original
    profile["serial"] = dict(port="FAKE", seconds=0.02, expect=dict(contains="Hello", hex="ff"))
    (scripts / "serial.py").write_text("""
class Serial:
    in_waiting = 6
    def __init__(self, *args, **kwargs): self.payload = b'Hello' + bytes([255])
    def __enter__(self): return self
    def __exit__(self, *args): pass
    def write(self, tx): self.payload = tx\n    def read(self, n):
        result, self.payload = self.payload, b''
        return result
""")
    check("serial")
    profile["serial"]["expect"]["reject_regex"] = "Hello"
    check("serial", 1)
    profile["serial"].pop("expect")
    profile["serial"]["steps"] = [dict(send_text="TEST", expect="TEST"), dict(send_hex="AB", expect=dict(hex="ab"))]
    assert check("serial")["evidence"]["app_output_matched"]
    profile["serial"]["steps"] = [dict(send_text="TEST", expect="TEST")]
    assert check("serial")["evidence"]["app_output_matched"]
    del profile["serial"]["steps"]
    profile["serial"]["expect"] = dict(min_bytes=1)
    assert not check("serial")["evidence"]["app_output_matched"]
    # monitor type serial/sdi accepts top-level expect_regex by normalizing it into expect.regex.
    profile["monitor"] = dict(type="serial", port="FAKE", seconds=0.02, expect_regex="Hello")
    mon = check("monitor")
    assert mon["channel"] == "serial" and mon["evidence"]["app_output_matched"]
    assert mon["steps"]["serial"]["data"]["asserted"] is True, mon
    assert mon["assertions"]["serial"]["regex"] == "Hello", mon
    del profile["monitor"]
    del profile["serial"]
    del profile["chip"]["flash_size_bytes"]
    del profile["backup"]["size_bytes"]
    (root / "demo.bin").write_bytes(b"bad")
    assert "diffBytes" in check("verify", 1)["fatal_error"]
    profile["chip"]["probe_match"] = "other"
    check("flash", 1)
    profile["chip"]["probe_match"] = "CH32TEST"
    profile["flash"]["address"] = 1023
    check("flash", 1)
    profile["flash"]["address"] = 16
    env["TEST_UID"] = ""
    assert check("flash", write=True)["backup"]["source"] == "created"
    assert check("flash", write=True)["backup"]["source"] == "created"
    # Generated files under obj/ (e.g. MRS obj/makefile) must not count as newer sources.
    import time
    os.makedirs(root / "obj", exist_ok=True)
    (root / "obj/makefile").write_text("generated")
    future = time.time() + 60
    os.utime(root / "obj/makefile", (future, future))
    check("run", write=True)
    shutil.rmtree(root / "obj")
    # A standalone build records what it built; a following run may reuse an unchanged artifact.
    original_cmd = profile["build"]["cmd"]
    profile["build"]["cmd"] = "cmd /c exit 0"
    check("build")
    check("run", 1)
    profile["build"]["reuse_unchanged"] = True
    reuse = check("run", write=True)
    assert reuse["steps"]["build"]["data"]["images"][0]["origin"] == "reused", reuse
    del profile["build"]["reuse_unchanged"]
    profile["monitor"] = dict(type="bluetooth", cmd="echo BLE_READY", expect_regex="BLE_READY")
    check("monitor")
    del profile["monitor"]
    profile["build"]["cmd"] = original_cmd
    env["TEST_FAIL"] = "1"
    check("flash", 1)
    del env["TEST_FAIL"]
    env["TEST_UID"] = "ac-12-ab-cd"
    profile["openocd"] = dict(config="board.cfg")
    profile["flash"] = dict(tool="openocd", address=17, erase_block_bytes=16, preserve=[dict(address=16, size=1)])
    dbg = check("debug")
    assert dbg["steps"]["debug"]["data"]["pc"] == "0x00004200", dbg
    assert dbg["steps"]["debug"]["data"]["sp"] == "0x00001000", dbg
    assert dbg["device_state"] == "debug snapshot; resume requested", dbg
    env["OCD_NO_PC"] = "1"
    failed_debug = check("debug", 1)
    assert "resume requested" in failed_debug["device_state"], failed_debug
    del env["OCD_NO_PC"]
    profile["debug"] = dict(reset_after=True)
    reset_debug = check("debug")
    assert reset_debug["steps"]["debug"]["data"]["reset_after"] is True, reset_debug
    assert reset_debug["device_state"] == "debug snapshot; reset run requested", reset_debug
    del profile["debug"]
    env["OCD_BLOCK"] = "1"
    saved_reset = profile.get("reset")
    profile["reset"] = dict(recover_read_failure=True)
    blocked = check("flash", 1)
    assert "protected" in blocked["fatal_error"] and "operation blocked" in blocked["device_state"]
    if saved_reset is None:
        del profile["reset"]
    else:
        profile["reset"] = saved_reset
    del env["OCD_BLOCK"]
    env["OCD_ERROR"] = "1"
    check("probe",1)
    del env["OCD_ERROR"]
    check("flash", 1)
    profile["flash"]["preserve"][0]["address"] = 32
    env["BENIGN_OCD_ERROR"] = "1"
    check("flash", write=True)
    profile["verify"] = dict(mode="none")
    check("flash",3,write=True)
    del env["BENIGN_OCD_ERROR"],profile["verify"]
    snap = check("backup")["backup"]["file"]
    args = ["-BackupId",Path(snap).name]
    profile["flash"]["preserve"] = [dict(address=32,size=16)]
    (root / "mem").write_bytes(bytes([83])*1024)
    check("restore",write=True,extra=args)
    expected = bytearray(Path(snap).read_bytes())
    expected[32:48] = bytes([83])*16
    assert (root / "mem").read_bytes() == expected
    check("restore",write=True,extra=args+["-Full"])
    assert (root / "mem").read_bytes() == Path(snap).read_bytes()
    profile["flash"]["images"] = [dict(file="demo.bin", address=17), dict(file="demo.bin", address=19)]
    check("flash", 1)
    profile["flash"]["images"][1]["address"] = 64
    check("flash", write=True)
    (root / "demo.hex").write_text(":03001000010203E7\n:00000001FF\n")
    elf = bytearray(88)
    elf[:7] = b"\x7fELF\x01\x01\x01"
    struct.pack_into("<HH", elf, 16, 2, 243)
    struct.pack_into("<I", elf, 28, 52)
    struct.pack_into("<HH", elf, 42, 32, 1)
    struct.pack_into("<6I", elf, 52, 1, 84, 64, 64, 4, 4)
    elf[84:] = b"test"
    (root / "demo.elf").write_bytes(elf)
    profile["flash"]["images"] = [dict(file="demo.hex", address=17), dict(file="demo.elf")]
    assert "Conflicting address" in check("flash", 1)["fatal_error"]
    profile["flash"]["images"][0]["address"] = "0x10"
    check("flash", write=True)
    assert (root / "mem").read_bytes()[64:68] == b"test"
    profile["tests"].append(dict(type="manual", name="LED"))
    check("test", 4)
    profile["tests"].append(dict(cmd="exit /b 1"))
    check("test", 1)
    del profile["tests"], profile["flash"]["images"]
    (root / "new.c").touch()
    profile["build"]["cmd"] = "echo up-to-date"
    import time
    future = time.time() + 60
    os.utime(root / "new.c", (future, future))
    assert "older" in check("run", 1)["fatal_error"]
    profile["build"]["cmd"] = "exit /b 1"
    check("run", 1)
    prompt_dir = root / "prompt-project"
    (prompt_dir / ".wch-loop/temp").mkdir(parents=True)
    prompt_path = prompt_dir / ".wch-loop/temp/isp_prompt.json"
    now = datetime.now(timezone.utc)
    active = dict(run_id="20261223_000000_abcdef", pid=os.getpid(), status="waiting", attempt=2,
                  port="COM5", mode="manual", timeout_s=90, message="Waiting on COM5 prompt test",
                  created_utc=(now-timedelta(seconds=15)).isoformat(), expires_utc=(now+timedelta(seconds=75)).isoformat())

    def wait_status(data, code, *args):
        prompt_path.write_text(json.dumps(data), encoding="utf-8")
        proc = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                               scripts / "wait_isp_prompt.ps1", "-ProjectDir", prompt_dir, "-TimeoutSec", "1", *args],
                              env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=10)
        assert proc.returncode == code, proc.stdout
        return proc.stdout

    result = json.loads(wait_status(active, 0, "-AfterAttempt", "1"))
    assert result["attempt"] == 2 and 0 < result["remaining_s"] < 90
    wait_status(active, 2, "-RunId", "20261223_000000_aaaaaa")
    wait_status(active, 2, "-AfterAttempt", "2")
    wait_status(dict(active, expires_utc=now.isoformat()), 2)
    wait_status(dict(active, status="completed"), 3, "-RunId", active["run_id"])
    wait_status(dict(active, status="failed"), 3, "-RunId", active["run_id"])
    empty_dir = root / "prompt-empty"
    empty_dir.mkdir()
    miss = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                           scripts / "wait_isp_prompt.ps1", "-ProjectDir", empty_dir, "-TimeoutSec", "1"],
                          env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=10)
    assert miss.returncode == 2 and b"No ISP prompt observed" in miss.stdout, miss.stdout
    print("offline regression passed")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="wch test ") as folder:
        run(Path(folder))
