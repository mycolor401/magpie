#!/usr/bin/env python3
"""给 Mach-O 追加一条 LC_LOAD_DYLIB，让 shim 成为硬依赖。

为什么需要：iOS 上 DYLD_INSERT_LIBRARIES 被 AMFI 禁用（实测 ldid/bun 都不会加载
插入的 dylib），所以只能把 shim 写成 bun 的 LC_LOAD_DYLIB 硬依赖。用 @loader_path
相对路径，这样设备上不管 jbroot 叫什么都能找到同目录的 bunshim.dylib。

用法：add_dylib.py <macho> <dylib-path>
"""
import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0xC


def align8(v):
    return (v + 7) // 8 * 8


def main(path, dylib):
    data = bytearray(open(path, "rb").read())
    magic, _cputype, _cpusub, _filetype, ncmds, sizeofcmds, _flags, _res = struct.unpack_from(
        "<IiiIIIII", data, 0
    )
    if magic != MH_MAGIC_64:
        sys.exit(f"不是 64 位 Mach-O: {magic:#x}")

    lc_start = 32
    lc_end = lc_start + sizeofcmds

    # 找文件里第一块真实数据的偏移，确认 header 后面有空间塞新 command
    first_data = None
    off = lc_start
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, off)
        if cmd == LC_SEGMENT_64:
            fileoff = struct.unpack_from("<Q", data, off + 40)[0]
            if fileoff > 0 and (first_data is None or fileoff < first_data):
                first_data = fileoff
        off += size
    if first_data is None:
        first_data = 4096

    name = dylib.encode() + b"\0"
    cmdsize = align8(24 + len(name))
    if lc_end + cmdsize > first_data:
        sys.exit(
            f"没有空间追加 load command（需要 {cmdsize}，剩 {first_data - lc_end}）"
        )

    cmd = struct.pack("<IIIIII", LC_LOAD_DYLIB, cmdsize, 24, 2, 0x10000, 0x10000)
    payload = cmd + name
    payload += b"\0" * (cmdsize - len(payload))
    data[lc_end : lc_end + cmdsize] = payload

    struct.pack_into("<I", data, 16, ncmds + 1)
    struct.pack_into("<I", data, 20, sizeofcmds + cmdsize)

    open(path, "wb").write(data)
    print(f"added LC_LOAD_DYLIB {dylib} ({cmdsize}B), ncmds {ncmds} -> {ncmds + 1}")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("用法: add_dylib.py <macho> <dylib-path>")
    main(sys.argv[1], sys.argv[2])
