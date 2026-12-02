#!/usr/bin/env bash
# 在 Android 设备本地（proot Debian 容器）交叉编译 magpie 的 android/arm64 版
# 用法: build-android.sh [版本号]
set -euo pipefail

VER="${1:-0.1.5336-jishu}"
SRC=/root/build/magpie

export PATH=/usr/local/go/bin:$PATH
export GOPROXY=https://goproxy.cn,https://mirrors.aliyun.com/goproxy/,https://proxy.golang.org,direct
export GOSUMDB=sum.golang.org
export GOTOOLCHAIN=local
export HOME=/root
export GOCACHE=/root/.cache/go-build
export GOMODCACHE=/root/go/pkg/mod
export TMPDIR=/tmp

cd "$SRC"

echo "[1/3] 资源打包"
go run ./build/assetpack internal/gui/assets internal/gui/assets.zip

echo "[2/3] 编译 android/arm64  (version=$VER)"
CGO_ENABLED=0 GOOS=android GOARCH=arm64 \
  go build \
  -tags "nogui packedassets grpcnotrace" \
  -trimpath \
  -ldflags="-s -w -X main.version=$VER" \
  -o /root/build/magpie-cli-android-arm64 .

echo "[3/3] 完成"
ls -la /root/build/magpie-cli-android-arm64
sha256sum /root/build/magpie-cli-android-arm64
