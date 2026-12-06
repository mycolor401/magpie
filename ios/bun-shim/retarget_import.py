#!/usr/bin/env python3
"""把 bun 里那些符号的绑定目标从 libSystem 改到 bunshim。

为什么需要：macOS 二进制用 two-level namespace，符号绑定里记了“去哪个库找”，
shim 即使被加载也换不掉已有绑定（DYLD_FORCE_FLAT_NAMESPACE 在 iOS 上无效）。
所以直接改 chained fixups 的 import 表，把 lib_ordinal 指向 shim。

策略：解析 shim 实际导出的符号表，bun 的 import 里只要有同名符号，就把它
重定向过去。这样 shim 加新符号不需要改这个脚本。

用法：retarget_import.py <macho> <shim-path>
"""
import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
LC_SYMTAB = 0x2
LC_LOAD_DYLIB = 0xC
LC_DYLD_CHAINED_FIXUPS = 0x80000034
N_EXT = 0x01
N_SECT = 0x0E


def walk_load_commands(data):
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic != MH_MAGIC_64:
        sys.exit(f"不是 64 位 Mach-O: {magic:#x}")
    ncmds = struct.unpack_from("<I", data, 16)[0]
    info = {"dylibs": [], "fixups": None, "symtab": None}
    off = 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, off)
        if cmd == LC_LOAD_DYLIB:
            name_off = struct.unpack_from("<I", data, off + 8)[0]
            end = data.index(b"\0", off + name_off)
            info["dylibs"].append(data[off + name_off : end].decode("utf-8", "replace"))
        elif cmd == LC_DYLD_CHAINED_FIXUPS:
            info["fixups"] = struct.unpack_from("<I", data, off + 8)[0]
        elif cmd == LC_SYMTAB:
            info["symtab"] = struct.unpack_from("<IIII", data, off + 8)
        off += size
    return info


def exported(data, info):
    """shim 导出的外部定义符号（n_type 的 N_SECT | N_EXT）。"""
    out = set()
    if not info["symtab"]:
        return out
    symoff, nsyms, stroff, _strsize = info["symtab"]
    for i in range(nsyms):
        pos = symoff + i * 16
        n_strx, n_type, _n_sect, _n_desc, _n_value = struct.unpack_from("<IBBHQ", data, pos)
        if (n_type & N_EXT) and (n_type & 0x0E) == N_SECT:
            end = data.index(b"\0", stroff + n_strx)
            out.add(data[stroff + n_strx : end].decode("utf-8", "replace"))
    return out


def main(macho_path, shim_path):
    data = bytearray(open(macho_path, "rb").read())
    shim = bytearray(open(shim_path, "rb").read())

    shim_syms = exported(shim, walk_load_commands(shim))
    print(f"shim 导出的符号 ({len(shim_syms)}):", sorted(shim_syms))

    info = walk_load_commands(data)
    dylibs = info["dylibs"]
    print("bun 的依赖（ordinal 从 1）:")
    for i, n in enumerate(dylibs, 1):
        print(f"  {i}. {n}")

    ordinal = None
    for i, n in enumerate(dylibs, 1):
        if "bunshim" in n:
            ordinal = i
            break
    if ordinal is None:
        sys.exit("依赖列表里没有 bunshim（先用 add_dylib.py 注入）")
    print(f"shim ordinal = {ordinal}")

    if info["fixups"] is None:
        sys.exit("没有 LC_DYLD_CHAINED_FIXUPS：这个 bun 用旧式 bind opcodes，需要另写方案")

    base = info["fixups"]
    (
        version,
        _starts,
        imports_off,
        symbols_off,
        imports_count,
        imports_format,
        _symbols_format,
    ) = struct.unpack_from("<7I", data, base)
    print(f"chained fixups: version={version} imports={imports_count} format={imports_format}")

    imports_base = base + imports_off
    symbols_base = base + symbols_off
    patched, seen_jit = [], []

    for i in range(imports_count):
        if imports_format in (1, 2):
            pos = imports_base + i * 4
            raw = struct.unpack_from("<I", data, pos)[0]
            lib_ord, weak, name_off = raw & 0xFF, (raw >> 8) & 1, raw >> 9
            pack = lambda lo, w, no: struct.pack("<I", (no << 9) | (w << 8) | lo)
        elif imports_format == 3:
            pos = imports_base + i * 8
            raw = struct.unpack_from("<Q", data, pos)[0]
            lib_ord, weak, name_off = raw & 0xFFFF, (raw >> 16) & 1, raw >> 32
            pack = lambda lo, w, no: struct.pack("<Q", (no << 32) | (w << 16) | lo)
        else:
            sys.exit(f"未支持的 imports_format={imports_format}")

        end = data.index(b"\0", symbols_base + name_off)
        name = data[symbols_base + name_off : end].decode("utf-8", "replace")
        if "jit" in name:
            seen_jit.append(name)
        if name in shim_syms and lib_ord != ordinal:
            data[pos : pos + len(pack(0, 0, 0))] = pack(ordinal, weak, name_off)
            patched.append(f"{name}: {lib_ord} -> {ordinal}")

    print("bun 里出现的 jit 相关 import:", sorted(set(seen_jit)))
    for p in patched:
        print("  " + p)
    if not patched:
        print("没有可 retarget 的符号（shim 里的符号都没被 bun 引用？）")

    open(macho_path, "wb").write(data)
    print(f"done, patched {len(patched)} import(s)")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("用法: retarget_import.py <macho> <shim-path>")
    main(sys.argv[1], sys.argv[2])
