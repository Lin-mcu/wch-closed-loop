"""Isolated doctor tests, no hardware, executable launches or real downloads."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def run(root):
    user = root / "user"
    root = root / "skill"
    root.mkdir()
    for name in ("SKILL.md", "AGENTS.md", "VERSION"):
        shutil.copy(ROOT / name, root)
    shutil.copytree(ROOT / "scripts", root / "scripts")
    lib = root / "scripts/lib/isp_tool.ps1"
    payload = b"not executable"
    digest = hashlib.sha256(payload).hexdigest()
    pin = next(line for line in lib.read_text().splitlines() if line.startswith("$script:IspHash ="))
    lib.write_text(lib.read_text().replace(pin, f"$script:IspHash = '{digest}'"))
    env = dict(os.environ, WCH_LOOP_DATA=str(user), PATH=os.environ["SystemRoot"] + r"\System32")
    env.pop("WCHISP_PATH", None)
    env.pop("PSModulePath", None)
    exe = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"
    project = root.parent / "project"
    project.mkdir()
    profile = project / "wch-loop.profile.json"
    profile.write_text(json.dumps({"wchisp": {"boot_mode": "ready"}}))

    def check(*args, ok=True):
        proc = subprocess.run([exe, "-NoProfile", "-ExecutionPolicy", "Bypass",
                               "-File", "scripts/doctor.ps1", "-Task", "wchisp",
                               "-ProfilePath", profile, *args], cwd=root, env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=25)
        assert (proc.returncode == 0) == ok, proc.stdout
        return proc.stdout

    assert b"MISSING" in check(ok=False)
    assert (project / ".wch-loop/reports/env_report.json").is_file()
    offline = root / "offline"
    offline.mkdir()
    binary = offline / "wchisp.exe"
    binary.write_bytes(b"bad")
    fix = ["-Fix", "-OfflineDir", offline]
    assert b"SHA256 mismatch" in check(*fix, ok=False)
    assert not list(user.rglob("wchisp.exe"))
    binary.unlink()
    with zipfile.ZipFile(offline / "wchisp-win-x64.zip", "w") as z:
        z.writestr("tool/wchisp.exe", payload)
    assert b"via runtime" in check(*fix)
    target, = user.rglob("wchisp.exe")
    stamp = target.stat().st_mtime_ns
    assert b"pyserial" not in check(*fix)
    assert target.stat().st_mtime_ns == stamp
    target.write_bytes(b"modified")
    assert b"SHA256 mismatch" in check(ok=False)
    binary.write_bytes(b"bad replacement")
    assert b"SHA256 mismatch" in check(*fix, ok=False)
    assert target.read_bytes() == b"modified"
    binary.unlink()
    # On Windows this handle permits reads but denies replacement.
    with target.open("rb"):
        check(*fix, ok=False)
        assert target.read_bytes() == b"modified"
    # Corrupt the installed copy just before the post-install check in the sandbox.
    original = lib.read_text()
    guard = "if ((Get-Sha256 $dest)"
    lib.write_text(original.replace(guard, "[IO.File]::WriteAllText($dest,'corrupt'); " + guard))
    assert b"Installed wchisp SHA256 mismatch" in check(*fix, ok=False)
    assert target.read_bytes() == b"modified"
    lib.write_text(original)
    repair = check(*fix)
    assert b"runtime wchisp hash mismatch" in repair and b"Installed verified" in repair
    assert target.read_bytes() == payload
    binary.write_bytes(payload)
    env["WCHISP_PATH"] = str(binary)
    assert b"via WCHISP_PATH" in check()
    (project / "wch-loop.local.json").write_text(json.dumps({"wchisp": {"path": str(binary)}}))
    assert b"via profile" in check()
    print("ISP doctor regression passed")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="isp tools ") as tmp:
        run(Path(tmp))
