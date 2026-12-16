#!/usr/bin/env bash
set -euo pipefail

# CI 도구를 고정 버전으로 받아 PATH에 넣습니다. 사용법: scripts/install-tools.sh xcodegen swiftformat swiftlint
DIR="${RUNNER_TEMP:-/tmp}/tools"
mkdir -p "$DIR"

fetch() {
  local name="$1" url="$2" sha256="$3"
  curl -fsSL --retry 3 -o "$DIR/$name.zip" "https://github.com/$url"
  echo "$sha256  $DIR/$name.zip" | shasum -a 256 -c -
  unzip -qo "$DIR/$name.zip" -d "$DIR/$name"
}

for TOOL in "$@"; do
  case "$TOOL" in
    xcodegen)
      fetch xcodegen yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip \
        85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
      BIN="$DIR/xcodegen/xcodegen/bin"
      ;;
    swiftformat)
      fetch swiftformat nicklockwood/SwiftFormat/releases/download/0.64.8/swiftformat.zip \
        0e72c4bbd35c795723fcb1d9baf672eecac1a9569fed1bd8afc2f79f0c0ce67b
      BIN="$DIR/swiftformat"
      ;;
    swiftlint)
      fetch swiftlint realm/SwiftLint/releases/download/0.65.1/portable_swiftlint.zip \
        c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0
      BIN="$DIR/swiftlint"
      ;;
    *)
      echo "모르는 도구입니다: $TOOL" >&2
      exit 1
      ;;
  esac
  "$BIN/$TOOL" --version
  if [[ -n "${GITHUB_PATH:-}" ]]; then
    echo "$BIN" >>"$GITHUB_PATH"
  fi
done
