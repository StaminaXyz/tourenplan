#!/bin/bash
# Baut Tourenplan.ipa (unsigniert). Braucht einen Mac mit Xcode.
set -euo pipefail
cd "$(dirname "$0")"
xcodebuild -version
OUT=Payload/Tourenplan.app
rm -rf Payload Tourenplan.ipa
mkdir -p "$OUT"
xcrun --sdk iphoneos swiftc -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
  -target arm64-apple-ios16.0 -swift-version 5 -O -parse-as-library \
  -module-name Tourenplan App.swift -o "$OUT/Tourenplan"
cp index.html Info.plist Icon60@2x.png Icon60@3x.png "$OUT/"
printf 'APPL????' > "$OUT/PkgInfo"
plutil -lint "$OUT/Info.plist"
xcrun lipo -info "$OUT/Tourenplan"
zip -qr Tourenplan.ipa Payload
rm -rf Payload
ls -l Tourenplan.ipa
