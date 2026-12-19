#!/usr/bin/env bash
set -euo pipefail

# 빌드에 쓰는 Xcode를 고정합니다. 러너 이미지의 기본 Xcode가 바뀌면 같은 코드도 새 SDK 규칙으로
# 빌드돼 화면 모양이나 동작이 예고 없이 달라질 수 있습니다. 올릴 때는 이 값을 바꾸고 기기에서 확인하세요.
PINNED="/Applications/Xcode_26.6.app"

if [[ -d "$PINNED" ]]; then
  sudo xcode-select -s "$PINNED"
else
  # 러너에서 이 버전이 빠지면 빌드를 막지 않고 기본 Xcode로 가되, 눈에 띄게 알립니다.
  echo "::warning::고정한 Xcode($PINNED)가 러너에 없어 기본 Xcode로 빌드합니다. scripts/select-xcode.sh 를 새 버전으로 올리고 기기에서 확인하세요."
fi
xcodebuild -version
