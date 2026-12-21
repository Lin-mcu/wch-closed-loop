#!/usr/bin/env python3
"""Built-in serial acceptance verifier for the wch-closed-loop demo protocol.

Protocol (printed by the firmware under test, 115200 8N1 by default):
  [BOOT] ...                              optional boot banner
  [READY] ...                             optional ready banner
  [CLK] ...                               optional clock snapshot
  [LED] t_ms=<n> state=<0|1> toggles=<n>  every 500 ms, state alternates, toggles +1
  [DATA] t_ms=<n> seq=<n> led=<0|1>       every 1000 ms, seq +1, led matches [LED] at same t_ms

The verifier captures the given serial port, parses those lines and checks
periods, monotonic counters, state consistency and host arrival deltas. It
writes <out-dir>/capture.log (raw text) and <out-dir>/acceptance.json (report).
Use a custom verifier script (see references/profiles.md) for other protocols.

--trigger runs a command after the serial port is opened (for example
'"wlink.exe" reset quit') so the MCU boots with the firmware clock setup and
the capture includes the boot banner. This avoids the wlink attach side effect
observed on CH32V208: wlink status/dump/reset-run leaves the chip running from
the tool's HSI-PLL 120 MHz setup (RCC_CFGR0=0x0034040a instead of the firmware
HSE-PLL 96 MHz 0x0029040a), which makes a 115200 host read 144000-baud garbage.

Exit codes: 0 = PASS, 1 = FAIL, 2 = capture error.
"""
import argparse
import json
import re
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

try:
    import serial
except ImportError:  # pragma: no cover
    print("pyserial is required: pip install pyserial", file=sys.stderr)
    sys.exit(2)

# Emit UTF-8 regardless of the Windows console code page (GBK/CP936).
for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, ValueError):
        pass

LINE_RE = re.compile(r"^\[(BOOT|READY|CLK|LED|DATA|ERR)\]\s*(.*)$")
KV_RE = re.compile(r"(\w+)=([^\s]+)")


def parse_line(line):
    m = LINE_RE.match(line.strip())
    if not m:
        return None
    tag, rest = m.group(1), m.group(2)
    fields = dict(KV_RE.findall(rest))
    return {"tag": tag, "raw": line.strip(), "fields": fields}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", default="COM4")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--seconds", type=float, default=6.0)
    ap.add_argument("--out-dir", default=".")
    ap.add_argument("--trigger", default=None,
                    help="command to run after the serial port is opened (e.g. '\"path\\\\wlink.exe\" reset quit')")
    ap.add_argument("--led-period-ms", type=int, default=500)
    ap.add_argument("--data-period-ms", type=int, default=1000)
    ap.add_argument("--min-data", type=int, default=2)
    args = ap.parse_args()

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    try:
        ser = serial.Serial(args.port, args.baud, timeout=0.1)
    except Exception as exc:  # noqa: BLE001
        print(f"CAPTURE ERROR: cannot open {args.port}: {exc}", file=sys.stderr)
        return 2

    ser.reset_input_buffer()
    trigger_info = None
    if args.trigger:
        # Open the port first so the boot banner (and the short reset transient) are captured.
        proc = subprocess.run(args.trigger, shell=True, capture_output=True, text=True,
                              encoding="utf-8", errors="replace", timeout=30)
        trigger_info = {"command": args.trigger, "exit": proc.returncode,
                        "output_tail": (proc.stdout + proc.stderr).strip().splitlines()[-3:]}
        time.sleep(0.05)

    t0 = time.monotonic()
    buf = b""
    raw_lines = []
    events = []
    while time.monotonic() - t0 < args.seconds:
        chunk = ser.read(4096)
        if not chunk:
            continue
        now = time.monotonic() - t0
        buf += chunk
        while b"\n" in buf:
            raw, buf = buf.split(b"\n", 1)
            text = raw.decode("utf-8", errors="replace").rstrip("\r")
            raw_lines.append(text)
            parsed = parse_line(text)
            if parsed:
                parsed["host_s"] = round(now, 3)
                events.append(parsed)
    ser.close()

    raw_path = out_dir / "capture.log"
    raw_path.write_text("\n".join(raw_lines) + "\n", encoding="utf-8")

    problems = []
    boots = [e for e in events if e["tag"] == "BOOT"]
    ready = [e for e in events if e["tag"] == "READY"]
    clocks = [e for e in events if e["tag"] == "CLK"]
    leds = [e for e in events if e["tag"] == "LED"]
    datas = [e for e in events if e["tag"] == "DATA"]

    def num(e, key):
        try:
            return int(e["fields"][key])
        except (KeyError, ValueError):
            problems.append(f"missing/invalid {key} in: {e['raw']}")
            return None

    # LED sequence checks
    prev = None
    for e in leds:
        t_ms, state, toggles = num(e, "t_ms"), num(e, "state"), num(e, "toggles")
        if None in (t_ms, state, toggles):
            continue
        if state not in (0, 1):
            problems.append(f"LED state not 0/1: {e['raw']}")
        if prev is not None:
            if t_ms - prev["t_ms"] != args.led_period_ms:
                problems.append(
                    f"LED period {t_ms - prev['t_ms']} ms != {args.led_period_ms} ms at {e['raw']}")
            if state == prev["state"]:
                problems.append(f"LED state did not alternate at {e['raw']}")
            if toggles != prev["toggles"] + 1:
                problems.append(f"LED toggles not monotonic at {e['raw']}")
        prev = {"t_ms": t_ms, "state": state, "toggles": toggles}

    # DATA sequence checks
    led_by_t = {}
    for e in leds:
        try:
            led_by_t[int(e["fields"]["t_ms"])] = int(e["fields"]["state"])
        except (KeyError, ValueError):
            pass
    prev = None
    for e in datas:
        t_ms, seq, led = num(e, "t_ms"), num(e, "seq"), num(e, "led")
        if None in (t_ms, seq, led):
            continue
        if t_ms % args.data_period_ms != 0:
            problems.append(f"DATA t_ms not a multiple of {args.data_period_ms}: {e['raw']}")
        if led_by_t.get(t_ms) != led:
            problems.append(f"DATA led={led} does not match LED state at t_ms={t_ms}: {e['raw']}")
        if prev is not None:
            if t_ms - prev["t_ms"] != args.data_period_ms:
                problems.append(
                    f"DATA period {t_ms - prev['t_ms']} ms != {args.data_period_ms} ms at {e['raw']}")
            if seq != prev["seq"] + 1:
                problems.append(f"DATA seq not monotonic at {e['raw']}")
        prev = {"t_ms": t_ms, "seq": seq}

    if len(datas) < args.min_data:
        problems.append(f"only {len(datas)} [DATA] lines captured, need >= {args.min_data}")
    if len(leds) < args.min_data * 2:
        problems.append(f"only {len(leds)} [LED] lines captured, need >= {args.min_data * 2}")

    # Host-side timing sanity: consecutive [DATA] arrival deltas
    host_deltas = []
    for a, b in zip(datas, datas[1:]):
        host_deltas.append(round(b["host_s"] - a["host_s"], 3))

    result = {
        "schema_version": 1,
        "kind": "serial_acceptance",
        "verifier": "builtin_led_data",
        "generated_local": datetime.now().astimezone().isoformat(timespec="seconds"),
        "port": args.port,
        "baud": args.baud,
        "captured_seconds": args.seconds,
        "raw_log": str(raw_path),
        "trigger": trigger_info,
        "counts": {"total_lines": len(raw_lines), "boot": len(boots), "ready": len(ready),
                   "clk": len(clocks), "led": len(leds), "data": len(datas)},
        "boot": boots[0]["raw"] if boots else None,
        "ready": ready[0]["raw"] if ready else None,
        "clock": clocks[0]["raw"] if clocks else None,
        "first_events": [e["raw"] for e in events[:8]],
        "last_events": [e["raw"] for e in events[-4:]],
        "host_data_deltas_s": host_deltas,
        "problems": problems,
        "verdict": "PASS" if not problems else "FAIL",
    }
    report_path = out_dir / "acceptance.json"
    report_path.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    print(f"port={args.port} baud={args.baud} seconds={args.seconds}")
    print(f"lines={len(raw_lines)} boot={len(boots)} ready={len(ready)} clk={len(clocks)} led={len(leds)} data={len(datas)}")
    if trigger_info:
        print("TRIGGER:", trigger_info["command"], f"(exit {trigger_info['exit']})")
    if boots:
        print("BOOT:", boots[0]["raw"])
    if clocks:
        print("CLK :", clocks[0]["raw"])
    if ready:
        print("READY:", ready[0]["raw"])
    for e in events[:6]:
        print("  ", e["raw"], f"(+{e['host_s']:.3f}s)")
    if datas:
        print("  ...")
        for e in datas[:4]:
            print("  ", e["raw"], f"(+{e['host_s']:.3f}s)")
    print("host DATA deltas (s):", host_deltas)
    print("problems:", problems if problems else "none")
    print("verdict:", result["verdict"])
    print("report:", report_path)
    return 0 if result["verdict"] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
