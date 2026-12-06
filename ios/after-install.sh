#!/bin/sh
# 在 iPhone 上运行：给 TrollStore 装的 magpie.app 重新签名，加上 no-sandbox 等 entitlements。
#
# 为什么需要：TrollStore 安装 IPA 时会用自己的 entitlements（application-identifier
# = TROLLTROLL.*）重签 app 里所有 Mach-O，里面没有 com.apple.private.security.no-sandbox。
# 结果就是 app 里的壳执行 posix_spawn 时被沙盒拒绝，界面报：
#     posix_spawn 失败：1        (EPERM)
# 这个脚本把 no-sandbox / platform-application 补上再签一遍，然后 uicache。
#
# 用法（装完 IPA 后跑）：
#     sh /var/mobile/Documents/after-install.sh
# 或直接：
#     curl -fsSL https://raw.githubusercontent.com/mycolor401/magpie/ios-ipa/ios/after-install.sh \
#       -o /tmp/ai.sh && sh /tmp/ai.sh

set -e

SUDO_PASS="${SUDO_PASS:-1025}"
LDID="/var/jb/usr/bin/ldid"
UICACHE="/var/jb/usr/bin/uicache"

APP=$(ls -d /var/containers/Bundle/Application/*/magpie.app 2>/dev/null | head -1)
if [ -z "$APP" ]; then
  echo "没找到 magpie.app，先把 IPA 用 TrollStore 装了再跑这个脚本" >&2
  exit 1
fi
echo "app: $APP"

for bin in "$LDID" "$UICACHE"; do
  if [ ! -x "$bin" ]; then
    echo "缺 $bin（越狱环境不对？）" >&2
    exit 1
  fi
done

ENTS=$(mktemp /tmp/magpie.ents.XXXXXX)
cat > "$ENTS" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>application-identifier</key>
	<string>TROLLTROLL.*</string>
	<key>com.apple.developer.team-identifier</key>
	<string>TROLLTROLL</string>
	<key>com.apple.private.security.container-required</key>
	<string>ai.usemagpie.ios</string>
	<key>com.apple.private.security.no-sandbox</key>
	<true/>
	<key>com.apple.private.security.storage.AppDataContainers</key>
	<true/>
	<key>platform-application</key>
	<true/>
	<key>get-task-allow</key>
	<true/>
	<key>keychain-access-groups</key>
	<array>
		<string>TROLLTROLL.*</string>
		<string>com.apple.token</string>
	</array>
</dict>
</plist>
EOF

sign() {
  echo "sign: $1"
  echo "$SUDO_PASS" | sudo -S "$LDID" -S"$ENTS" "$1"
}

sign "$APP/MagpieHost"
sign "$APP/magpie"

# 让 SpringBoard 重新读签名
if echo "$SUDO_PASS" | sudo -S "$UICACHE" -p "$APP" 2>/dev/null; then
  echo "uicache: done"
else
  echo "uicache 失败了，手动重开 app 也能生效" >&2
fi

rm -f "$ENTS"

echo
echo "✓ 签好了。把 magpie 从后台划掉再打开（签名只在进程启动时读）。"
echo "  页面：http://127.0.0.1:3430/?k=magpie-ios-gateway"
