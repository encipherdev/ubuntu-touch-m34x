#!/usr/bin/env python3
"""Patch 32-bit libaudioclient.so AudioSystem::releaseAudioSessionId().

Halium does not run Android's media.audio_flinger service. When camera_service
tears down AudioRecord after video recording, ~AudioRecord() calls
AudioSystem::releaseAudioSessionId() -> get_audio_flinger(), which loops
indefinitely in ServiceManager::getService("media.audio_flinger") while holding
AudioSystem::gLock. Returning immediately via `bx lr` prevents the deadlock.
"""
import argparse
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser(description="Patch 32-bit libaudioclient.so releaseAudioSessionId")
    parser.add_argument("src", type=Path, help="Input /android/system/lib/libaudioclient.so")
    parser.add_argument("dst", type=Path, help="Output patched .so")
    args = parser.parse_args()

    data = bytearray(args.src.read_bytes())
    sig = bytes.fromhex("70b582b005460f480c467844")
    idx = data.find(sig)
    if idx == -1:
        raise SystemExit("AudioSystem::releaseAudioSessionId signature not found")
    if data.find(sig, idx + 1) != -1:
        raise SystemExit("Multiple signature matches found")

    data[idx:idx + 2] = bytes.fromhex("7047")  # bx lr (Thumb-2)
    args.dst.write_bytes(data)
    print(f"Patched {args.src} -> {args.dst} (file offset {idx:#x})")


if __name__ == "__main__":
    main()
