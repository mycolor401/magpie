// bunshim —— 让 macOS 版的 Bun 能在 iOS 上启动
//
// macOS 二进制用了一些 iOS libSystem 里没有的符号。shim 每个都提供一份实现，
// 再由 retarget_import.py 把 bun 对这些符号的绑定目标改成 shim。
//
// 已覆盖（按报错顺序）：
//   pthread_jit_write_protect_np             W^X 切换（JSC 的 JIT）
//   pthread_jit_write_protect_supported_np   问支不支持
//   pthread_jit_write_protect_supported      旧名字
//   __clear_cache                            刷新指令缓存（Zig 生成代码用）

#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <libkern/OSCacheControl.h>

// JIT 写保护切换：iOS 上不需要显式切，JIT 由越狱环境的内核补丁处理
void pthread_jit_write_protect_np(bool enabled) {
  (void)enabled;
}

int pthread_jit_write_protect_supported_np(void) {
  return 1;
}

int pthread_jit_write_protect_supported(void) {
  return 1;
}

// 刷新指令缓存。不能给空实现：JIT 写完代码不刷 I-cache 会跑到旧指令上。
void __clear_cache(void *start, void *end) {
  if (start == NULL || end == NULL) {
    return;
  }
  size_t len = (size_t)((char *)end - (char *)start);
  if ((ptrdiff_t)len <= 0) {
    return;
  }
  sys_icache_invalidate(start, len);
}

__attribute__((constructor)) static void bunshim_init(void) {
  fprintf(stderr, "[bunshim] loaded\n");
}
