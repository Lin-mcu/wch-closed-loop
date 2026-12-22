"""Windows CLI regression tests. Only the isolated copy gets mock probe functions."""
import json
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
function Invoke-Exe($Exe,$Arguments,$TimeoutSec,$WorkingDirectory) {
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
    scripts = root / "scripts"
    shutil.copytree(ROOT / "scripts", scripts)
    common = scripts / "lib/common.ps1"
    common.write_text(common.read_text().replace("function Invoke-Exe {", "function Invoke-RealExe {") + MOCK)
    # Keep mock CLI runs from colliding with a real hardware session's mutexes in the same Windows session.
    runtime = scripts / "lib/runtime.ps1"
    lock_prefix = f"Local\\WchLoopTest{os.getpid()}-"
    runtime.write_text(runtime.read_text(encoding="utf-8").replace("Local\\WchLoop-", lock_prefix), encoding="utf-8")
    env = dict(os.environ, WCH_LOOP_DATA=str(root / "runtime"), TEST_UID="ab-cd-12-34",
               TEST_FLASH=str(root / "mem"), TEST_LOG=str(root / "writes"))
    env.pop("PSModulePath", None)
    (root / "mem").write_bytes(bytes(1024))
    (root / "board.cfg").touch()
    (root / "build.cmd").write_text("@echo demo>demo.bin\n")
    profile = {}
    path = root / "wch-loop.profile.json"

    def check(action, code=0, write=False, extra=()):
        if profile:
            path.write_text(json.dumps(profile))
        log = root / "writes"
        log.write_text("")
        proc = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                               scripts / "closed_loop.ps1", "-ProjectDir", root, "-Action", action, *extra],
                              env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=45)
        output = proc.stdout.decode("utf-8", "replace")
        assert proc.returncode == code and bool(log.stat().st_size) == write, output
        report = json.loads((root / "reports/latest.json").read_text())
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
    last = json.loads((root / "reports/latest.json").read_text())
    assert last["full_loop"] is False
    manifest = next((root / "runtime/backups").glob("*/manifest.json"))
    saved = json.loads(manifest.read_text())["entries"][0]["file"]
    (manifest.parent / saved).write_bytes(b"damaged")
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
    check("serial")
    # monitor type serial/sdi accepts top-level expect_regex by normalizing it into expect.regex.
    profile["monitor"] = dict(type="serial", port="FAKE", seconds=0.02, expect_regex="Hello")
    mon = check("monitor")
    assert mon["channel"] == "serial"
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
    assert "protected" in check("flash",1)["fatal_error"]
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
    profile["flash"]["images"] = [dict(file="demo.hex"), dict(file="demo.elf")]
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
    print("offline regression passed")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="wch test ") as folder:
        run(Path(folder))
