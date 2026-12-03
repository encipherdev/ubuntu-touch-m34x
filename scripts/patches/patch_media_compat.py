#!/usr/bin/env python3
"""Patch Android 64-bit libmedia_compat_layer.so MediaRecorder::readAudio stack check.

In libhybris processes, tpidr_el0 points to glibc's TCB rather than Bionic's TLS,
so [tpidr_el0 + 40] can change across a glibc callback (AudioCapture thread start).
Nopping the b.ne __stack_chk_fail at 0x33040 avoids a false-positive abort.
"""
import argparse
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser(description="Patch libmedia_compat_layer.so readAudio stack check")
    parser.add_argument("src", type=Path, help="Input /android/system/lib64/libmedia_compat_layer.so")
    parser.add_argument("dst", type=Path, help="Output patched .so")
    args = parser.parse_args()

    data = bytearray(args.src.read_bytes())
    off = 0x33040
    expected = bytes.fromhex("e1000054")  # b.ne 0x3305c <__stack_chk_fail@plt>
    if data[off:off + 4] != expected:
        raise SystemExit(f"Unexpected bytes at {off:#x}: {data[off:off + 4].hex()} != {expected.hex()}")

    data[off:off + 4] = bytes.fromhex("1f2003d5")  # nop
    args.dst.write_bytes(data)
    print(f"Patched {args.src} -> {args.dst} (offset {off:#x})")


if __name__ == "__main__":
    main()
