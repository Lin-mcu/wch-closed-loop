"""Exercise Windows launchers in a disposable profile only."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def exercise(tmp, archive=None):
    home = tmp / "user"
    data = tmp / "data"
    env = dict(os.environ, USERPROFILE=str(home), LOCALAPPDATA=str(home / "local"),
               WCH_LOOP_DATA=str(data), WCH_LOOP_NO_PAUSE="1", TEMP=str(tmp), TMP=str(tmp))
    env.pop("PSModulePath", None)
    shell = ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass"]
    assert subprocess.check_output(shell + ["-Command", "Write-Output $env:USERPROFILE"],
                                   env=env).decode().strip() == str(home)
    agents = [home / p for p in (".agents/skills", ".config/opencode/skills", ".claude/skills")]
    for d in (home / ".codex", home / ".config/opencode", home / ".claude"):
        d.mkdir(parents=True)
    if archive:
        with zipfile.ZipFile(archive) as z:
            z.extractall(tmp)
        src = tmp / archive.stem
    else:
        src = tmp / "skill 示例"
        shutil.copytree(ROOT / "scripts", src / "scripts")
        for name in ("VERSION", "SKILL.md", "AGENTS.md", "一键安装.cmd", "环境检查.cmd"):
            shutil.copy(ROOT / name, src / name)

    def call(*args, ok=True):
        cmd = list(args) if args[0].endswith(".cmd") else shell + ["-File", *args]
        proc = subprocess.run(cmd, cwd=src, env=env, capture_output=True, timeout=40)
        assert (proc.returncode == 0) == ok, (args, proc.stdout, proc.stderr)

    call(str(src / "环境检查.cmd"))
    assert not (data / "skill").exists()
    if not archive:
        (src / ".git").mkdir()
    call(str(src / "一键安装.cmd"))
    call(str(src / "一键安装.cmd"))
    dest = data / "skill" if archive else src
    assert all((p / "wch-closed-loop").samefile(dest) for p in agents)
    assert not (dest / "scripts/scripts").exists()
    # Validate link resolution without ever writing into the installed copy.
    env["TEST_LINK"] = str(agents[0] / "wch-closed-loop")
    env["TEST_DEST"] = str(dest)
    guard = r"""
. "$env:TEST_LINK\scripts\lib\common.ps1"
try { Get-ProjectOutput $env:TEST_DEST '.wch-loop\reports'; exit 1 }
catch { if ($_.Exception.Message -notmatch 'Output inside Skill') { throw }; exit 0 }
"""
    subprocess.run(shell + ["-Command", guard], env=env, check=True, timeout=15)
    if archive:
        (dest / "scripts/lib/common.ps1").write_text("stale")
        call("scripts/update.ps1", "-FromZip", str(archive), "-SkipDoctor")
        assert (dest / "scripts/lib/common.ps1").read_bytes() == (src / "scripts/lib/common.ps1").read_bytes()
        assert not (dest / "scripts/lib/lib").exists()
        shutil.rmtree(src)
        assert (agents[0] / "wch-closed-loop/SKILL.md").is_file()
    else:
        assert not (data / "skill").exists()
        (src / "VERSION").write_text("updated")
        assert (agents[0] / "wch-closed-loop/VERSION").read_text() == "updated"
        alt = tmp / "custom"
        call("scripts/install.ps1", "-AgentSkillDirs", str(alt), "-SkipDoctor")
        assert (alt / "wch-closed-loop").samefile(src)
        call("scripts/install.ps1", "-InstallDir", str(tmp / "other"), "-Agents", "codex",
             "-SkipDoctor", ok=False)
        assert (agents[0] / "wch-closed-loop").samefile(src)
        existing = tmp / "existing/wch-closed-loop"
        existing.mkdir(parents=True)
        call("scripts/install.ps1", "-AgentSkillDirs", str(existing.parent), "-SkipDoctor", ok=False)
        assert not list(existing.iterdir())
    print("Isolated deployment passed:", "ZIP" if archive else "Git")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="wch deploy ") as folder:
        exercise(Path(folder), Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else None)
