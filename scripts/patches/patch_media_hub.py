#!/usr/bin/env python3
"""Patch Ubuntu Touch media-hub-server for kernels without AppArmor SO_PEERSEC.

When DBus GetConnectionCredentials omits LinuxSecurityLabel, media-hub-server
throws std::runtime_error("apparmor::Context cannot be created for empty name.").
This patches the empty-label branch at 0x33610 to fall back to "unconfined".
"""
import argparse
import struct
from pathlib import Path


def cbz(pc: int, target: int, reg: int) -> bytes:
    imm19 = ((target - pc) >> 2) & 0x7FFFF
    return struct.pack("<I", 0x34000000 | (imm19 << 5) | reg)


def adrp(pc: int, target_page: int, reg: int) -> bytes:
    delta_pages = (target_page - (pc & ~0xFFF)) >> 12
    immlo = delta_pages & 0x3
    immhi = (delta_pages >> 2) & 0x7FFFF
    return struct.pack("<I", 0x90000000 | (immlo << 29) | (immhi << 5) | reg)


def add_imm(rd: int, rn: int, imm12: int) -> bytes:
    return struct.pack("<I", 0x91000000 | ((imm12 & 0xFFF) << 10) | (rn << 5) | rd)


def movz_w(rd: int, imm16: int) -> bytes:
    return struct.pack("<I", 0x52800000 | ((imm16 & 0xFFFF) << 5) | rd)


def b(pc: int, target: int) -> bytes:
    imm26 = ((target - pc) >> 2) & 0x3FFFFFF
    return struct.pack("<I", 0x14000000 | imm26)


def main() -> None:
    parser = argparse.ArgumentParser(description="Patch media-hub-server empty AppArmor label fallback")
    parser.add_argument("src", type=Path, help="Input media-hub-server binary")
    parser.add_argument("dst", type=Path, help="Output patched binary")
    args = parser.parse_args()

    data = bytearray(args.src.read_bytes())
    expected = cbz(0x33610, 0x336B4, 0)
    if data[0x33610:0x33614] != expected:
        raise SystemExit(f"Unexpected bytes at 0x33610: {data[0x33610:0x33614].hex()} != {expected.hex()}")

    data[0x33610:0x33614] = cbz(0x33610, 0x33ED4, 0)
    data[0x33ED4:0x33ED8] = adrp(0x33ED4, 0x55000, 27)
    data[0x33ED8:0x33EDC] = add_imm(27, 27, 0x3D8)  # "unconfined"
    data[0x33EDC:0x33EE0] = movz_w(1, 10)
    data[0x33EE0:0x33EE4] = b(0x33EE0, 0x33690)

    args.dst.write_bytes(data)
    print(f"Patched {args.src} -> {args.dst}")


if __name__ == "__main__":
    main()
