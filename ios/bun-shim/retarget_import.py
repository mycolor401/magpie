#!/usr/bin/env python3
"""把 bun 里 _pthread_jit_write_protect_np 的绑定目标从 libSystem 改到 bunshim。

为什么需要这一步：
  shim 已经作为 LC_LOAD_DYLIB 被加载了（DYLD_PRINT_LIBRARIES 能看到），但 still 报
    Symbol not found: _pthread_jit_write_protect_np
    Expected in: /usr/lib/libSystem.B.dylib
  因为 macOS 二进制用 two-level namespace，符号绑定记了“去哪个库找”，
  DYLD_FORCE_FLAT_NAMESPACE 在 iOS 上也改不了已有绑定。

所以直接改 Mach-O 的 chained fixups import 表：找到这个符号的 import，
把它的 lib_ordinal 改成 shim 在依赖列表里的序号。

用法：retarget_import.py <macho> <shim-basename>
"""
import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
LC_LOAD_DYLIB = 0xC
LC_DYLD_CHAINED_FIXUPS = 0x80000034
TARGET = b"_pthread_jit_write_protect_np"


def load_dylibs(data, ncmds):
    names = []
    off = 32
    fixups = None
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, off)
        if cmd == LC_LOAD_DYLIB:
            name_off = struct.unpack_from("<I", data, off + 8)[0]
            end = data.index(b"\0", off + name_off)
            names.append(data[off + name_off : end].decode("utf-8", "replace"))
        elif cmd == LC_DYLD_CHAINED_FIXUPS:
            fixups = struct.unpack_from("<I", data, off + 8)[0]
        off += size
    return names, fixups


def main(path, shim_name):
    data = bytearray(open(path, "rb").read())
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic != MH_MAGIC_64:
        sys.exit(f"不是 64 位 Mach-O: {magic:#x}")
    ncmds, _sizeofcmds = struct.unpack_from("<II", data, 16)

    dylibs, fixups_off = load_dylibs(data, ncmds)
    print("dylibs (ordinal 从 1 开始):")
    for i, n in enumerate(dylibs, 1):
        print(f"  {i}. {n}")

    ordinal = None
    for i, n in enumerate(dylibs, 1):
        if shim_name in n:
            ordinal = i
            break
    if ordinal is None:
        sys.exit(f"依赖列表里没有 {shim_name}（先用 add_dylib.py 注入）")
    print(f"shim ordinal = {ordinal}")

    if fixups_off is None:
        sys.exit("没有 LC_DYLD_CHAINED_FIXUPS：这个 bun 用的是旧的 bind opcodes，需要另写方案")

    (
        version,
        starts_off,
        imports_off,
        symbols_off,
        imports_count,
        imports_format,
        symbols_format,
    ) = struct.unpack_from("<7I", data, fixups_off)
    print(
        f"chained fixups: version={version} imports={imports_count} "
        f"imports_format={imports_format} symbols_format={symbols_format}"
    )

    imports_base = fixups_off + imports_off
    symbols_base = fixups_off + symbols_off
    patched = 0

    for i in range(imports_count):
        if imports_format == 1:  # DYLD_CHAINED_IMPORT (4 bytes)
            pos = imports_base + i * 4
            raw = struct.unpack_from("<I", data, pos)[0]
            lib_ord = raw & 0xFF
            weak = (raw >> 8) & 1
            name_off = raw >> 9
            pack = lambda lo, w, no: struct.pack("<I", (no << 9) | (w << 8) | lo)
        elif imports_format == 2:  # DYLD_CHAINED_IMPORT_ADDEND (4 bytes)
            pos = imports_base + i * 4
            raw = struct.unpack_from("<I", data, pos)[0]
            lib_ord = raw & 0xFF
            weak = (raw >> 8) & 1
            name_off = raw >> 9
            pack = lambda lo, w, no: struct.pack("<I", (no << 9) | (w << 8) | lo)
        elif imports_format == 3:  # DYLD_CHAINED_IMPORT_ADDEND64 (8 bytes)
            pos = imports_base + i * 8
            raw = struct.unpack_from("<Q", data, pos)[0]
            lib_ord = raw & 0xFFFF
            weak = (raw >> 16) & 1
            name_off = raw >> 32
            pack = lambda lo, w, no: struct.pack("<Q", (no << 32) | (w << 16) | lo)
        else:
            sys.exit(f"未支持的 imports_format={imports_format}")

        end = data.index(b"\0", symbols_base + name_off)
        name = data[symbols_base + name_off : end]
        if name == TARGET:
            print(f"import[{i}] {name.decode()} lib_ordinal {lib_ord} -> {ordinal} (weak={weak})")
            data[pos : pos + len(pack(0, 0, 0))] = pack(ordinal, weak, name_off)
            patched += 1

    if not patched:
        sys.exit(f"import 表里没找到 {TARGET.decode()}")

    open(path, "wb").write(data)
    print(f"done, patched {patched} import(s)")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("用法: retarget_import.py <macho> <shim-basename>")
    main(sys.argv[1], sys.argv[2])
