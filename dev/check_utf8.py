#!/usr/bin/env python3
"""Pre-release text hygiene check for the wch-closed-loop repository.

Rules:
  * every text file is valid UTF-8 WITHOUT BOM (docs, scripts, templates, JSON, Markdown)
  * every .ps1 file is pure ASCII (Windows PowerShell 5.1 reads BOM-less UTF-8 as ANSI)
  * no NUL bytes in text files
  * no forbidden runtime artifacts in the repository (zip/bundle/log/backup bins, *.local.json)

Exit code 0 = clean, 1 = issues found.
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

SKIP_DIRS = {".git", "dist", "runtime", "reports", "backups", "offline", "__pycache__"}
BINARY_EXT = {".exe", ".7z", ".zip", ".png", ".jpg", ".pdf", ".bin", ".elf", ".hex", ".map", ".bundle"}
FORBIDDEN_NAMES = {"reports", "backups", "runtime", "offline"}
FORBIDDEN_SUFFIX = {".zip", ".bundle", ".log"}
FORBIDDEN_FILE_PATTERNS = (".local.json",)

issues = []


def main() -> int:
    checked = 0
    for path in sorted(ROOT.rglob("*")):
        rel = path.relative_to(ROOT).as_posix()
        parts = set(path.relative_to(ROOT).parts)
        if parts & SKIP_DIRS:
            continue
        if path.is_dir():
            if path.name in FORBIDDEN_NAMES and path.parent == ROOT:
                issues.append(f"forbidden runtime directory present in repo: {rel}")
            continue
        name = path.name.lower()
        if path.suffix.lower() in FORBIDDEN_SUFFIX or name.endswith(FORBIDDEN_FILE_PATTERNS):
            issues.append(f"forbidden artifact present in repo: {rel}")
            continue
        if path.suffix.lower() in BINARY_EXT:
            continue
        data = path.read_bytes()
        if b"\x00" in data[:4096]:
            issues.append(f"NUL bytes in text file: {rel}")
            continue
        checked += 1
        if data.startswith(b"\xef\xbb\xbf"):
            issues.append(f"UTF-8 BOM present: {rel}")
            continue
        try:
            data.decode("utf-8")
        except UnicodeDecodeError as exc:
            issues.append(f"not valid UTF-8: {rel} ({exc})")
            continue
        if path.suffix.lower() == ".ps1":
            non_ascii = [(i, b) for i, b in enumerate(data) if b >= 0x80]
            if non_ascii:
                issues.append(f"PowerShell script must be ASCII-only: {rel} ({len(non_ascii)} non-ASCII bytes)")
    print(f"check_utf8: text files checked: {checked}")
    if issues:
        for msg in issues:
            print("  ISSUE:", msg)
        print(f"check_utf8: FAILED ({len(issues)} issue(s))")
        return 1
    print("check_utf8: PASSED (all text files UTF-8 without BOM; .ps1 files ASCII-only; no forbidden artifacts)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
