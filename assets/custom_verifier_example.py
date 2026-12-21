#!/usr/bin/env python3
"""Minimal custom verifier template for wch-closed-loop (serial.verifier = "custom").

Contract (see assets/custom_verifier_contract.md):
  * closed_loop.ps1 calls:
      python custom_verifier.py --port COM4 --baud 115200 --seconds 6.5 --out-dir <run>\\serial
  * write <out-dir>/verify.json = {"schema_version":1,"verdict":"PASS|FAIL|MANUAL","problems":[...],"evidence":{...}}
  * exit 0 for PASS/MANUAL, 1 for FAIL, 2 for capture errors

This example captures text for --seconds, saves <out-dir>/capture.log and checks a
project-specific rule (replace the TODO section). It is NOT used by the demo profile.
"""
import argparse
import json
import re
import sys
import time
from pathlib import Path

try:
    import serial
except ImportError:
    print("pyserial is required: pip install pyserial", file=sys.stderr)
    sys.exit(2)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", required=True)
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--seconds", type=float, default=6.0)
    ap.add_argument("--out-dir", default=".")
    args, _unknown = ap.parse_known_args()

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    problems = []
    evidence = {}

    try:
        ser = serial.Serial(args.port, args.baud, timeout=0.1)
    except Exception as exc:  # noqa: BLE001
        print(f"CAPTURE ERROR: {args.port}: {exc}", file=sys.stderr)
        return 2

    ser.reset_input_buffer()
    t0 = time.monotonic()
    buf = b""
    while time.monotonic() - t0 < args.seconds:
        buf += ser.read(4096)
    ser.close()
    text = buf.decode("utf-8", errors="replace")
    (out_dir / "capture.log").write_text(text, encoding="utf-8")

    # TODO: replace with your own acceptance rules, for example:
    hits = re.findall(r"\[DATA\] seq=(\d+)", text)
    evidence["data_lines"] = len(hits)
    if len(hits) < 2:
        problems.append(f"expected >= 2 [DATA] lines, got {len(hits)}")

    verdict = "FAIL" if problems else "PASS"
    report = {
        "schema_version": 1,
        "verdict": verdict,
        "problems": problems,
        "evidence": evidence,
    }
    (out_dir / "verify.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, ensure_ascii=False))
    return 0 if verdict in ("PASS", "MANUAL") else 1


if __name__ == "__main__":
    sys.exit(main())
