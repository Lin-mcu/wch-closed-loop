"""Extract stored bytes only. Never fill holes or BSS in a sparse image."""
import json
import struct
import sys
from pathlib import Path


def ihex(data):
    base = 0
    done = False
    for line in data.decode("ascii").splitlines():
        if not line.strip():
            continue
        record = bytes.fromhex(line[1:])
        if done or not line.startswith(":") or len(record) < 5 or sum(record) % 256:
            raise ValueError("invalid HEX record/checksum or data after EOF")
        size, offset, kind = struct.unpack_from(">BHB", record)
        body = record[4:-1]
        if size != len(body):
            raise ValueError("invalid HEX length")
        if kind == 0 and offset + size <= 65536:
            yield base + offset, body
        elif kind == 1 and not size and not offset:
            done = True
        elif kind in (2, 4) and size == 2 and not offset:
            base = int.from_bytes(body, "big") << (4 if kind == 2 else 16)
        elif kind not in (3, 5) or size != 4 or offset:
            raise ValueError("invalid HEX record type or address")
    if not done:
        raise ValueError("missing EOF")


def elf(data):
    if data[:7] != b"\x7fELF\x01\x01\x01" or struct.unpack_from("<HH", data, 16) != (2, 243):
        raise ValueError("expected ELF32 little-endian executable for RISC-V")
    start = struct.unpack_from("<I", data, 28)[0]
    stride, count = struct.unpack_from("<HH", data, 42)
    if stride < 32:
        raise ValueError("invalid program headers")
    for i in range(count):
        kind, offset, _, address, size, memory = struct.unpack_from("<6I", data, start + stride * i)
        if kind == 1 and size:
            if size > memory or offset + size > len(data):
                raise ValueError("invalid PT_LOAD")
            yield address, data[offset:offset + size]


def extract(source, dest):
    parse = elf if source.suffix.lower() == ".elf" else ihex
    blocks = []
    for address, data in sorted(parse(source.read_bytes())):
        if not data:
            continue
        end = blocks[-1][0] + len(blocks[-1][1]) if blocks else -1
        if address < end or address + len(data) > 2**32:
            raise ValueError("invalid/overlapping segments")
        if address == end:
            blocks[-1][1].extend(data)
        else:
            blocks.append((address, bytearray(data)))
    if not blocks:
        raise ValueError("empty image")
    result = []
    for i, (address, data) in enumerate(blocks):
        file = dest / f"{i}.bin"
        file.write_bytes(data)
        result.append(dict(address=address, file=str(file)))
    return result


if __name__ == "__main__":
    print(json.dumps(extract(Path(sys.argv[1]), Path(sys.argv[2]))))
