// bunshim —— 让 macOS 版的 Bun 能在 iOS 上启动
//
// Bun 是 macOS 构建，它调用了一个只存在于 macOS 11+ 的 API：
//   int pthread_jit_write_protect_np(bool enabled)  // JIT 的 W^X 切换
// iOS 的 libSystem 里没有这个符号，dyld 启动时就报：
//   Symbol not found: _pthread_jit_write_protect_np
//
// 做法：这个 dylib 用 DYLD_INSERT_LIBRARIES 注入进 bun 进程，构造函数里用
// fishhook 把 bun 对这个符号的引用重定向到空实现（iOS 上不需要显式切换）。
//
// 用法：
//   DYLD_INSERT_LIBRARIES=/var/mobile/bin/bunshim.dylib /var/mobile/bin/bun --version

#include <stdio.h>
#include <stdbool.h>

#include "fishhook.h"

static void bunshim_noop_jit_write_protect(bool enabled) {
  (void)enabled;
  // iOS 上不需要也不应该切 W^X；越狱环境的 JIT 由内核补丁处理
}

static void bunshim_rebind(const char *name, void *replacement) {
  struct rebinding r;
  r.name = (char *)name;
  r.replacement = replacement;
  r.replaced = NULL;

  int rc = rebind_symbols(&r, 1);
  fprintf(stderr, "[bunshim] %s -> %p (rc=%d)\n", name, replacement, rc);
}

__attribute__((constructor)) static void bunshim_init(void) {
  fprintf(stderr, "[bunshim] loaded\n");
  bunshim_rebind("pthread_jit_write_protect_np",
                 (void *)bunshim_noop_jit_write_protect);
}
