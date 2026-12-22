"""Generic serial capture; hardware-specific expectations belong in profiles."""
import json
import re
import subprocess
import sys
import time
from pathlib import Path

import serial


def main(directory, port):
    config = json.loads((directory / "settings.json").read_text(encoding="utf-8"))
    duration = float(config.get("seconds", 6))
    if duration <= 0:
        raise ValueError("seconds must be positive")
    # Only retry opening the just-released ISP port, never replay requests.
    deadline = time.monotonic() + (0.5 if config.get("isp_handoff") else 0)
    while True:
        try:
            stream = serial.Serial(port, int(config.get("baud", 115200)), timeout=.1,
                                   bytesize=config.get("data_bits", 8), parity=config.get("parity", "N"),
                                   stopbits=config.get("stop_bits", 1))
            break
        except serial.SerialException:
            if time.monotonic() >= deadline:
                raise
            time.sleep(.025)
    with stream:
        if config.get("trigger"):
            proc = subprocess.run(config["trigger"], check=True, timeout=60, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            if config.get("check_ocd"):
                (directory / "reset.log").write_bytes(proc.stdout)
                if b"WCH_LOOP_DONE" not in proc.stdout.splitlines() or re.search(rb"(?mi)^\s*Error\s*:", proc.stdout):
                    raise RuntimeError("OpenOCD reset failed")
        start = time.monotonic()
        data = bytearray()
        stamps, exchanges = [], []
        ok = True
        encoding = config.get("encoding", "utf-8")
        for step in config.get("steps") or [config]:
            offset = len(data)
            tx = bytes.fromhex(step.get("send_hex", "")) + step.get("send_text", "").encode(encoding)
            sent = time.monotonic()
            if tx:
                stream.write(tx)
            limit = step.get("timeout_ms", duration * 1000) / 1000
            expected = step.get("expect") if step is not config else None
            if isinstance(expected, str):
                expected = {"contains": expected}
            if expected and not any(expected.get(k) for k in ("contains", "regex", "hex")):
                raise ValueError("step expects contains, regex or hex")
            matched = not expected
            while time.monotonic() - sent < limit:
                chunk = stream.read(max(1, stream.in_waiting))
                if chunk:
                    stamps.append([round(time.monotonic() - start, 6), len(data), len(chunk)])
                    data.extend(chunk)
                    goal = config.get("expect") or {}
                    if (config.get("stop_on_success") and step is config and not goal.get("reject_regex")
                            and any(goal.get(k) for k in ("hex", "regex", "contains", "min_bytes"))
                            and len(data) >= goal.get("min_bytes", 1)
                            and bytes.fromhex(goal.get("hex", "")) in data
                            and goal.get("contains", "") in data.decode(encoding, "replace")
                            and re.search(goal.get("regex", ""), data.decode(encoding, "replace"))):
                        break
                    if expected:
                        reply = data[offset:]
                        decoded = reply.decode(encoding, errors="replace")
                        matched = (expected.get("contains", "") in decoded
                                   and bytes.fromhex(expected.get("hex", "")) in reply
                                   and re.search(expected.get("regex", ""), decoded) is not None)
                        if matched:
                            break
            exchanges.append(dict(sent_s=sent-start, tx_hex=tx.hex(), rx_offset=offset,
                                  elapsed_ms=(time.monotonic()-sent)*1000, matched=matched))
            if not matched:
                ok = False
                break
    text = data.decode(config.get("encoding", "utf-8"), errors="replace")
    (directory / "capture.bin").write_bytes(data)
    (directory / "capture.log").write_text(text, encoding="utf-8")
    expect = config.get("expect") or {}
    passed = (ok and len(data) >= expect.get("min_bytes", 1)
              and expect.get("contains", "") in text
              and bytes.fromhex(expect.get("hex", "")) in data
              and re.search(expect.get("regex", ""), text) is not None
              and not (expect.get("reject_regex") and re.search(expect["reject_regex"], text)))
    result = dict(bytes=len(data), chunks=stamps, exchanges=exchanges, verdict="PASS" if passed else "FAIL")
    (directory / "acceptance.json").write_text(json.dumps(result), encoding="utf-8")
    print(result["verdict"], len(data), "bytes")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1]), sys.argv[2]))
