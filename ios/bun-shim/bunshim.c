// bunshim —— 让 macOS 版的 Bun 能在 iOS 上启动
//
// Bun 是 macOS 构建，引用了一些 macOS 11+/只存在于 libSystem 的 JIT 相关 API，
// iOS 上没有。shim 把这些符号都提供一份，再配合 retarget_import.py
// 把 bun 对这些符号的绑定目标改成 shim。
//
// 已证实存在的：
//   pthread_jit_write_protect_np            （W^X 切换）
//   pthread_jit_write_protect_supported_np  （问支不支持）
//
// 往后再报新符号，就往这里加一个实现，retarget 脚本会自动把导入表指向它。

#include <stdbool.h>
#include <stdio.h>

// JIT 写保护切换：iOS 上不需要显式切，交给越狱环境的内核补丁处理
void pthread_jit_write_protect_np(bool enabled) {
  (void)enabled;
}

int pthread_jit_write_protect_supported_np(void) {
  return 1;
}

int pthread_jit_write_protect_supported(void) {
  return 1;
}

__attribute__((constructor)) static void bunshim_init(void) {
  fprintf(stderr, "[bunshim] loaded\n");
}
