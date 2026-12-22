"""Acquire a WCH UART ISP boot window using only IDENTIFY, never erase/write."""
from pathlib import Path
import sys
import time

BODY = b"\xa1\x12\x00\x00\x00MCU ISP & WCH.CN"
IDENTIFY = b"\x57\xab" + BODY + bytes([sum(BODY) & 255])


def wait_isp(port, seconds, clock=time.monotonic, ready=None):
    end = clock() + seconds
    pending = bytearray()
    text_run = 0
    saw_text = False
    while clock() < end:
        port.write(IDENTIFY)
        if ready:
            ready()
            ready = None
        chunk = port.read(64)  # 10 ms timeout, including partial frames
        for byte in chunk:
            text_run = text_run + 1 if 32 <= byte <= 126 else 0
            saw_text |= text_run >= 6
        pending.extend(chunk)
        while len(pending) >= 9:
            if pending[:4] == b"\x55\xaa\xa1\x00":
                size = int.from_bytes(pending[4:6], "little")
                if 2 <= size <= 64:
                    if len(pending) < size + 7:
                        break
                    if sum(pending[2:6+size]) & 255 == pending[6+size]:
                        return pending[6:8].hex()
            del pending[0]
    if saw_text:
        raise TimeoutError("Possible APP output while waiting for ISP. Check UART port, "
                           "BOOT/ISP settings and power-cycle per board manual.")
    raise TimeoutError("No ISP handshake. Check UART pins, power cycle and no-key option; "
                       "if unsupported, set BOOT/ISP jumper per board manual before power-up.")


if __name__ == "__main__":
    import serial

    with serial.Serial(sys.argv[1], 115200, timeout=0.010, write_timeout=1) as uart:
        uart.reset_input_buffer()
        signal = Path(sys.argv[3]).touch if len(sys.argv) > 3 else None
        try:
            print(wait_isp(uart, float(sys.argv[2]), ready=signal))
        except TimeoutError as error:
            print(error, file=sys.stderr)
            sys.exit(2)
