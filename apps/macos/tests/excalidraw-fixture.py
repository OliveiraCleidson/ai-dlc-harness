#!/usr/bin/python3
import json
import struct
import sys
import zlib

if sys.argv[1:] == ["--version"]:
    print("1.4.0-fixture")
    sys.exit(0)

assert sys.argv[1:] == ["render", "-", "--out", "-", "--format", "png", "--max-width", "2048", "--max-height", "2048",
                       "--timeout", "12000", "--fonts-url", "none"]
scene = json.load(sys.stdin)
assert scene["type"] == "excalidraw" and scene["elements"]

def chunk(name, data):
    return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))

header = struct.pack(">2I5B", 32, 32, 8, 2, 0, 0, 0)
body = (b"\x00" + b"\x80\x80\x80" * 32) * 32
sys.stdout.buffer.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(body)) + chunk(b"IEND", b""))
