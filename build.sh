#!/bin/sh
# 编译 SplashBar 并安装到 ~/Applications/SplashBar.app (ad-hoc 签名)
set -eu
cd "$(dirname "$0")"
app="$HOME/Applications/SplashBar.app"
mkdir -p build "$app/Contents/MacOS"
xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
  -framework SwiftUI -framework AppKit -framework ServiceManagement -framework IOKit \
  Sources/SplashBar.swift -o build/SplashBar
cp Info.plist "$app/Contents/Info.plist"
cp build/SplashBar "$app/Contents/MacOS/SplashBar"
codesign --force --deep -s - "$app"
echo "installed: $app"
