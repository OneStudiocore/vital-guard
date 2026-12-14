#!/bin/bash
# 一键编译「夜间守护」.app（不需要 Xcode GUI，也不需要付费证书）
set -e
cd "$(dirname "$0")"

XC=/Volumes/macos/Applications/Xcode-beta.app/Contents/Developer
if [ ! -d "$XC" ]; then
  echo "找不到 Xcode，请把 XC 改成你的 Xcode 路径"
  exit 1
fi
SDK="$XC/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
SWIFTC="$XC/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"

APP="build/夜间守护.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "→ 编译 Swift 源码"
"$SWIFTC" -swift-version 5 -O -parse-as-library \
  -target arm64-apple-macosx14.0 -sdk "$SDK" \
  -o "$APP/Contents/MacOS/VitalGuard" Sources/*.swift

cp Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "→ 本地签名（ad-hoc）"
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 || true

echo "✓ 完成：$APP"
