"""Bounded TCP client / UDP listener. No outgoing application messages."""
import json
import re
import socket
import sys
import time
from pathlib import Path


def capture(path):
    cfg = json.loads(path.read_text(encoding="utf8"))
    tcp = cfg["type"].lower() == "tcp"
    deadline = time.monotonic() + float(cfg.get("seconds", 6))
    pattern = cfg.get("expect_regex")
    peer = cfg.get("host")
    encoding = cfg.get("encoding", "utf8")
    received = bytearray()
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM if tcp else socket.SOCK_DGRAM) as sock:
        sock.settimeout(max(.001, deadline-time.monotonic()))
        if tcp:
            sock.connect((cfg["host"], int(cfg["port"])))
        else:
            sock.bind((cfg.get("bind", "0.0.0.0"), int(cfg["port"])))
            if peer:
                peer = socket.gethostbyname(peer)
        while time.monotonic() < deadline:
            sock.settimeout(max(.001, deadline-time.monotonic()))
            try:
                if tcp:
                    block = sock.recv(65536)
                    if not block:
                        break
                else:
                    block, sender = sock.recvfrom(65536)
                    if peer and sender[0] != peer:
                        continue
                    if not peer:
                        peer = sender[0]
            except socket.timeout:
                break
            received.extend(block)
            if len(received) > cfg.get("max_bytes", 4194304):
                raise ValueError("capture byte limit exceeded")
            if pattern and cfg.get("stop_on_success") and re.search(pattern, received.decode(encoding, "replace")):
                break
    text = received.decode(encoding, "replace")
    path.with_suffix(".bin").write_bytes(received)
    path.with_suffix(".log").write_text(f"bytes={len(received)} peer={peer}\n{text}", encoding="utf-8")
    print(len(received), "bytes from", peer)
    return 0 if received and (not pattern or re.search(pattern, text)) else 1


if __name__ == "__main__":
    sys.exit(capture(Path(sys.argv[1])))
