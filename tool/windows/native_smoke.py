"""Validate the actual release FFI binary, independently of Flutter's test DLL.

On Windows the default input is the DLL next to MusicCardX.exe. A Linux .so
can be passed explicitly for development; it is not a Windows build check.
"""

import argparse
import ctypes as c
import hashlib
from pathlib import Path
import os

RELEASE = Path("build/windows/x64/runner/Release/mcx_background.dll")
WIDTH, HEIGHT = 32, 18
CAPACITY = WIDTH * HEIGHT * 4
COLORS = (c.c_uint32 * 5)(0x182830, 0x4A8090, 0xAC8060, 0xCCCCAA, 0x223040)
TEXTURE = bytes((i * 31) % 256 for i in range(8 * 8 * 4))


def load(path):
    if os.name == "nt":
        with os.add_dll_directory(str(path.parent)):
            dll = c.CDLL(str(path))
    else:
        dll = c.CDLL(str(path))
    render = dll.mcx_render
    render.argtypes = [
        c.c_int, c.c_void_p, c.c_size_t, c.c_double, c.c_double,
        c.c_int, c.c_int, c.c_void_p, c.c_void_p, c.c_void_p,
        c.c_int, c.c_int, c.c_void_p, c.c_size_t, c.c_int,
    ]
    render.restype = c.c_int
    return render


def check(render):
    count = 0
    for mode in range(4):
        for seed in (b"12345678", b"98765432"):
            for texture in (None, TEXTURE):
                size = 8 if texture else 0
                outputs = []
                for threads in (1, 4):
                    out = (c.c_ubyte * CAPACITY)()
                    status = render(
                        mode, seed, len(seed), 1920, 1080, WIDTH, HEIGHT,
                        COLORS, texture, texture, size, size, out, CAPACITY, threads,
                    )
                    if status != 0:
                        raise RuntimeError(f"mcx_render mode={mode}, status={status}")
                    outputs.append(bytes(out))
                if outputs[0] != outputs[1]:
                    raise RuntimeError(f"Non-deterministic render: {mode}, {seed}, {size}")
                if any(v != 255 for v in outputs[0][3::4]):
                    raise RuntimeError(f"Unexpected alpha channel: {mode}, {seed}, {size}")
                count += 1
    print(f"{count} cases: 4 modes, 2 seeds, with/without texture, 1 vs. 4 threads.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("library", type=Path, nargs="?", default=RELEASE)
    path = parser.parse_args().library.resolve(strict=True)
    print(f"{path.name}: SHA256={hashlib.sha256(path.read_bytes()).hexdigest()}")
    check(load(path))


if __name__ == "__main__":
    main()
