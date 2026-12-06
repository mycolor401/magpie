#!/bin/sh
# 把 release 里的 bun-ios-arm64.gz 解成 /var/mobile/bin/bun，配上 shim 并测试。
# 在手机（NewTerm）里跑： sh bun-setup.sh
set -e

WORK=/var/mobile/Documents
BIN=/var/mobile/bin
ENTS=/tmp/bun.ents

LDID=/var/jb/usr/bin/ldid
[ -x "$LDID" ] || LDID=$(command -v ldid)

if [ ! -f "$WORK/bun-ios-arm64.gz" ] && [ ! -x "$BIN/bun" ]; then
  echo "先把 bun-ios-arm64.gz 下到 $WORK"
  exit 1
fi

mkdir -p "$BIN"
if [ ! -x "$BIN/bun" ]; then
  echo "解压 bun ..."
  gunzip -c "$WORK/bun-ios-arm64.gz" > "$BIN/bun"
  chmod 755 "$BIN/bun"
fi

cat > "$ENTS" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>platform-application</key><true/>
	<key>com.apple.private.security.no-sandbox</key><true/>
	<key>get-task-allow</key><true/>
	<key>com.apple.private.security.storage.AppDataContainers</key><true/>
	<key>com.apple.security.cs.allow-jit</key><true/>
	<key>com.apple.security.cs.allow-unsigned-executable-memory</key><true/>
	<key>dynamic-codesigning</key><true/>
</dict>
</plist>
EOF

echo "签名 bun ..."
"$LDID" -S"$ENTS" "$BIN/bun"

if [ -f "$WORK/bunshim.dylib" ]; then
  cp "$WORK/bunshim.dylib" "$BIN/bunshim.dylib"
  chmod 755 "$BIN/bunshim.dylib"
  "$LDID" -S"$ENTS" "$BIN/bunshim.dylib"
  echo "签名 bunshim.dylib ..."
fi

echo
echo "=== 1) 带上 shim（flat namespace）==="
DYLD_FORCE_FLAT_NAMESPACE=1 \
  DYLD_INSERT_LIBRARIES="$BIN/bunshim.dylib" \
  "$BIN/bun" --version 2>&1 | head -10 || true

echo
echo "=== 2) 如果上面还有缺符号，把完整报错发我 ==="
echo "成功的话直接跑："
echo "  DYLD_FORCE_FLAT_NAMESPACE=1 DYLD_INSERT_LIBRARIES=$BIN/bunshim.dylib $BIN/bun --version"
