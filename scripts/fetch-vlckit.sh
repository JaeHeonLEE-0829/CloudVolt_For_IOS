#!/usr/bin/env bash
set -euo pipefail

# MKV 등을 재생하는 MobileVLCKit(LGPL-2.1)을 VideoLAN 배포 서버에서 고정 버전으로 받습니다.
# xcodegen generate가 먼저 실행하므로(project.yml의 preGenCommand) 따로 부를 필요가 없습니다.
# 체크섬은 VideoLAN이 올린 CocoaPods 명세(MobileVLCKit.podspec.json)의 sha256과 같습니다.
ARCHIVE="MobileVLCKit-3.7.5-a213fd11-6de05adc.tar.xz"
SHA256="a76f7a6cfcde4209b56f943e6e18400659d8a7a93ff482f8b1d059468d11e6be"

cd "$(dirname "${BASH_SOURCE[0]}")/.."
FRAMEWORK="vendor/MobileVLCKit.xcframework"
STAMP="vendor/MobileVLCKit.sha256"
if [[ -d "$FRAMEWORK" && "$(cat "$STAMP" 2>/dev/null)" == "$SHA256" ]]; then
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
curl -fsSL --retry 3 -o "$TMP/$ARCHIVE" "https://download.videolan.org/cocoapods/prod/$ARCHIVE"
echo "$SHA256  $TMP/$ARCHIVE" | shasum -a 256 -c -
tar -xJf "$TMP/$ARCHIVE" -C "$TMP" MobileVLCKit-binary/MobileVLCKit.xcframework

# 기기용 바이너리에는 쓰지 않는 armv7/armv7s가 들어 있어 앱이 65MB 커집니다.
BINARY="$TMP/MobileVLCKit-binary/MobileVLCKit.xcframework/ios-arm64_armv7_armv7s/MobileVLCKit.framework/MobileVLCKit"
lipo "$BINARY" -thin arm64 -output "$BINARY"

mkdir -p vendor
rm -rf "$FRAMEWORK"
mv "$TMP/MobileVLCKit-binary/MobileVLCKit.xcframework" "$FRAMEWORK"
echo "$SHA256" >"$STAMP"
