// bunshim —— 让 macOS 版的 Bun 能在 iOS 上启动
//
// Bun 是 macOS 构建，引用了一个只存在于 macOS 11+ 的 API：
//   void pthread_jit_write_protect_np(bool enabled)   // JIT 的 W^X 切换
// iOS 的 libSystem 里没有这个符号，dyld 在启动绑定阶段就报：
//   Symbol not found: _pthread_jit_write_protect_np
//
// 尝试过但没用：
//  - fishhook 重定向（constructor 里的代码根本执行不到，dyld 先退出了）
//  - dyld __interpose（replacee 要引用原函数，iOS 上没有 -> 链接/解析失败）
//
// 最终做法：直接导出同名符号，靠 DYLD_FORCE_FLAT_NAMESPACE=1 让 dyld
// 忽略 two-level namespace，按加载顺序用我们这个实现。
//
// 用法：
//   DYLD_FORCE_FLAT_NAMESPACE=1 \
//   DYLD_INSERT_LIBRARIES=/var/mobile/bin/bunshim.dylib \
//   /var/mobile/bin/bun --version

#include <stdbool.h>
#include <stdio.h>

// 同名导出；iOS 上不需要也不应该切 W^X，JIT 由越狱环境的内核补丁处理
void pthread_jit_write_protect_np(bool enabled) {
  (void)enabled;
}

// 顺带把可能一起缺的几个 JIT 相关符号也提供上（有就满足，没有不影响）
int pthread_jit_write_protect_supported_np(void) {
  return 1;
}

__attribute__((constructor)) static void bunshim_init(void) {
  fprintf(stderr, "[bunshim] loaded (flat-namespace shim)\n");
}
