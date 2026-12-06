#!/usr/bin/env bash
# 交叉编译 iOS 宿主壳，组装 Payload/magpie.app，打成不签名的 IPA。
# 签名交给 TrollStore（安装时会 ldid 重签 app 内所有 Mach-O）。
#
# 注意：IPA 必须是 Payload/xxx.app 这个结构、Payload 在 zip 根目录。
# 上一版在 Payload 目录内部 zip magpie.app，zip 根变成了 magpie.app，
# TrollStore 报「解析错误 301 Unable to locate app bundle」。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

BIN="build/ios/magpie"
PAYLOAD="build/ios/Payload"
APP="$PAYLOAD/magpie.app"

if [ ! -f "$BIN" ]; then
  echo "没有 $BIN（上游 job 的 artifact 没到这个路径）" >&2
  ls -la build/ios 2>/dev/null || true
  exit 1
fi

SDK="$(xcrun -sdk iphoneos --show-sdk-path)"
echo "iphoneos SDK: $SDK"

rm -rf "$PAYLOAD" "build/ios/magpiehost"
mkdir -p "$APP"

echo "→ 编译宿主壳（iphoneos, arm64）"
# CGRectInset 在 CoreGraphics、CGRect 在 CoreGraphics，UIKit.tbd 不替它导出；
# AVAudioSession 在 AVFoundation；dispatch_* 在 libSystem（自动链）。
xcrun -sdk iphoneos clang \
  -arch arm64 \
  -target arm64-apple-ios15.0 \
  -isysroot "$SDK" \
  -fobjc-arc -O2 -Wall -Wno-unused-parameter \
  -framework Foundation \
  -framework UIKit \
  -framework CoreGraphics \
  -framework QuartzCore \
  -framework WebKit \
  -framework AVFoundation \
  -framework CoreMedia \
  -framework CoreVideo \
  -framework AudioToolbox \
  -o "build/ios/magpiehost" \
  ios/host/main.m

file build/ios/magpiehost || true
ls -lh build/ios/magpiehost || true

cp build/ios/magpiehost "$APP/MagpieHost"
cp ios/host/Info.plist "$APP/Info.plist"
cp "$BIN" "$APP/magpie"
if [ -f THIRD_PARTY_NOTICES ]; then
  cp THIRD_PARTY_NOTICES "$APP/THIRD_PARTY_NOTICES"
fi
chmod 755 "$APP/MagpieHost" "$APP/magpie"

# 图标（有就用项目里的，没有也能装，只是白图标；失败不影响出包）
ICON=""
for cand in site/public/img/icon-1024.png site/public/img/icon-256.png internal/gui/icon-1024.png; do
  if [ -f "$cand" ]; then ICON="$cand"; break; fi
done
if [ -n "$ICON" ]; then
  echo "→ 图标来自 $ICON"
  /usr/bin/sips -z 120 120 "$ICON" --out "$APP/AppIcon60x60@2x.png" >/dev/null 2>&1 || true
  /usr/bin/sips -z 180 180 "$ICON" --out "$APP/AppIcon60x60@3x.png" >/dev/null 2>&1 || true
  /usr/bin/sips -z 1024 1024 "$ICON" --out "$APP/AppIcon1024.png" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :CFBundleIcons dict" "$APP/Info.plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :CFBundleIcons:CFBundlePrimaryIcon dict" "$APP/Info.plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconFiles array" "$APP/Info.plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconFiles:0 string AppIcon60x60" "$APP/Info.plist" >/dev/null 2>&1 || true
fi

# 先给个 ad-hoc 签名，TrollStore 装的时候会再 ldid 重签一遍
codesign --force --sign - "$APP/magpie" >/dev/null 2>&1 || true
codesign --force --sign - "$APP/MagpieHost" >/dev/null 2>&1 || true
codesign --force --sign - "$APP" >/dev/null 2>&1 || true

# 产物信息，方便对着日志看
{
  echo "host:   $(file -b "$APP/MagpieHost")"
  echo "magpie: $(file -b "$APP/magpie")"
  echo "size:   $(du -sh "$APP" | cut -f1)"
  otool -l "$APP/magpie" | grep -A4 LC_BUILD_VERSION | head -20 || true
} | tee build/ios/ipa-info.txt

echo "→ 打包 IPA（zip 根必须是 Payload/）"
rm -f build/ios/magpie-ios.ipa
(
  cd "$ROOT/build/ios"
  zip -qry magpie-ios.ipa Payload
)

# 自检：zip 里第一条必须是 Payload/magpie.app/
echo "→ 校验 IPA 结构"
unzip -l build/ios/magpie-ios.ipa | head -6
if ! unzip -l build/ios/magpie-ios.ipa | grep -q "Payload/magpie.app/"; then
  echo "IPA 里没有 Payload/magpie.app/，TrollStore 会报解析错误 301" >&2
  exit 1
fi
ls -lh build/ios/magpie-ios.ipa
