# magpie · Android arm64 自建记录

上游: [yetone/magpie](https://github.com/yetone/magpie) (MIT)
本仓库为 fork，用于构建并发布自用的 Android arm64 版本。

## 产物

**Release**: [`android-arm64-v0.1.5336`](https://github.com/mycolor401/magpie/releases/tag/android-arm64-v0.1.5336)

| 项 | 值 |
|---|---|
| 文件 | `magpie-cli-android-arm64` |
| 大小 | 93,651,238 字节 (89.3 MiB) |
| sha256 | `47ba73ce6c1cce9d0f15d177789e182aedc484e2a107332a0f2a7b48a9015035` |
| 版本串 | `0.1.5336-jishu` |
| 文件类型 | ELF 64-bit LSB, ARM aarch64, 动态链接 `/system/bin/linker64` |

## 构建参数

```
CGO_ENABLED=0 GOOS=android GOARCH=arm64
-tags "nogui packedassets grpcnotrace"
-trimpath
-ldflags "-s -w -X main.version=0.1.5336-jishu"
```

- `nogui` — 不链接 GTK/Wails，Termux 和无桌面环境用，保留 web UI 与全部终端命令
- `packedassets` — UI 资源打进 zip 内嵌，下载得到的就是单个裸二进制
- `grpcnotrace` — 去掉 sigstore 里 gRPC 的 tracing，缩小体积（约 7.7MB）
- `CGO_ENABLED=0` — 纯静态 Go，不依赖 NDK

## 构建环境

在设备本地的 proot Debian 13 (trixie) aarch64 容器里原生编译：

- Go 1.27.4 linux/arm64（阿里云镜像取包，`dl.google.com` 在该网络下不可达）
- 模块代理 `goproxy.cn` → 阿里云 → proxy.golang.org
- 构建机: OPPO PGEM10 / Android 15 / 8 核 arm64

复现脚本见 `build-android.sh`。

## 验证

在真机上跑过：

```
$ ./magpie --version
magpie 0.1.5336-jishu

$ ./magpie serve
● magpie gateway on http://127.0.0.1:3425
  OpenAI    http://127.0.0.1:3425/v1/chat/completions · /v1/responses
  Anthropic http://127.0.0.1:3425/v1/messages
```

稳定性测试结果：

- `GET /v1/models` 串行 200 次 → 200/200 全部 200
- 并发 20 路 × 10 波 → 200 次全部 200
- 单连接 keep-alive 跑 100 请求 → 全 200
- 无模型时 POST 请求 → 返回结构化 404 JSON，**不断连**
- 服务进程持续存活，RSS 稳定在 82MB 左右
- 日志无 panic / broken pipe / connection reset

## 已知限制

- 这是 CLI 构建（`nogui`），没有桌面窗口。手机上用 `magpie web` 开浏览器界面，或 `magpie serve` 只跑网关。
- `models.dev` / `usemagpie.ai` 的在线目录在 DNS 不通的环境下会报错，网关本体不受影响，手动 `magpie provider add` 加供应商即可。
- 上游 `yetone/magpie` 未发布官方 Android 模块；此产物是官方源码的自编译版本，非官方签名。
