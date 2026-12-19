#!/usr/bin/env bash
set -euo pipefail

# CloudVault for iOS & iPadOS — 크로스플랫폼(Linux/macOS) 자동 분기 검증 스크립트
# 사용법: ./scripts/verify-env.sh [--ci]

CI_MODE=false
if [[ "${1:-}" == "--ci" ]]; then
  CI_MODE=true
fi

OS="$(uname -s)"
CORE_PACKAGES=("VaultCrypto" "DriveClient" "VaultCore")
FORBIDDEN_APPLE_IMPORTS='^\s*(import|@testable import)\s+(UIKit|SwiftUI|AppKit|Security|FileProvider|AVFoundation|AVKit|QuickLook|QuickLookThumbnailing|AppAuth|GoogleSignIn|KeychainAccess|VLCKit|MobileVLCKit|Nuke|NukeUI|UnrarKit|PLzmaSDK|LocalAuthentication|BackgroundTasks|ActivityKit)\b'

echo "=== CloudVault Cross-Platform Verifier ==="
echo "OS: $OS | CI_MODE: $CI_MODE | PWD: $(pwd)"

check_core_apple_leak() {
  local leaked=0
  for pkg in "${CORE_PACKAGES[@]}"; do
    local pkg_dir="Packages/$pkg"
    if [[ -d "$pkg_dir" ]]; then
      if grep -rnE "$FORBIDDEN_APPLE_IMPORTS" "$pkg_dir/Sources" "$pkg_dir/Tests" 2>/dev/null; then
        echo "::error::코어 패키지 $pkg 에 Linux 비호환 Apple 전용 프레임워크 import가 포함되어 있습니다!"
        leaked=1
      fi
    fi
  done
  if [[ "$leaked" -ne 0 ]]; then
    echo "실패: VaultCrypto, DriveClient, VaultCore 는 순수 Swift/크로스플랫폼 의존성만 허용됩니다."
    echo "Apple SDK 구현체는 Packages/VaultAppleAdapters 로 분리하세요."
    exit 1
  fi
}

check_foundation_networking() {
  if [[ -d "Packages/DriveClient/Sources" ]]; then
    if grep -rnE '\bURLSession|URLRequest|HTTPURLResponse\b' "Packages/DriveClient/Sources" >/dev/null 2>&1; then
      while IFS= read -r file; do
        if grep -qE '\bURLSession|URLRequest|HTTPURLResponse\b' "$file" && ! grep -q 'FoundationNetworking' "$file"; then
          echo "::error::$file 에서 URLSession/URLRequest 를 사용하지만 '#if canImport(FoundationNetworking)' 가 누락되었습니다."
          exit 1
        fi
      done < <(find "Packages/DriveClient/Sources" -name '*.swift')
    fi
  fi
}

# 멈춘 단계가 어디인지 공개 어노테이션으로 드러내기 위한 타임아웃 래퍼입니다.
run_with_timeout() {
  local seconds="$1"; shift
  perl -e 'alarm shift; exec @ARGV' "$seconds" "$@"
}

run_core_swift_tests() {
  local tested=0
  for pkg in "${CORE_PACKAGES[@]}"; do
    if [[ -f "Packages/$pkg/Package.swift" ]]; then
      echo "--- swift test: Packages/$pkg ---"
      echo "::notice::swift test 시작: Packages/$pkg"
      # 실패 시 로그를 못 보는 환경에서도 원인을 확인할 수 있도록
      # error:/실패 줄을 GitHub 어노테이션(::error::)으로 다시 냅니다.
      local test_log
      test_log="$(mktemp)"
      set +e
      run_with_timeout 600 swift test --package-path "Packages/$pkg" 2>&1 | tee "$test_log"
      local test_status="${PIPESTATUS[0]}"
      set -e
      if [[ "$test_status" -ne 0 ]]; then
        grep -E 'error:|XCTAssert|failed|Fatal error' "$test_log" | head -n 50 | while IFS= read -r line; do
          echo "::error::swift test $pkg: ${line//%/%25}"
        done
        tail -n 20 "$test_log" | while IFS= read -r line; do
          echo "::error::tail: ${line//%/%25}"
        done
        echo "::error::swift test 실패: Packages/$pkg (exit $test_status)"
        exit "$test_status"
      fi
      tested=$((tested + 1))
    fi
  done
  if [[ "$tested" -eq 0 ]]; then
    echo "[안내] 아직 생성된 코어 패키지(Packages/VaultCrypto 등)가 없습니다 (M0 이전 기획 단계)."
  fi
}

if [[ "$OS" == "Linux" ]]; then
  echo "[Linux/Ubuntu 모드]"
  command -v swift >/dev/null 2>&1 || { echo "오류: swift 툴체인이 설치되어 있지 않습니다."; exit 1; }
  swift --version

  if ! command -v rclone >/dev/null 2>&1; then
    echo "[경고] rclone CLI가 설치되어 있지 않습니다. 암호화 오라클 테스트를 위해 './scripts/setup-ubuntu.sh'를 실행하세요."
  else
    echo "rclone: $(rclone version | head -n 1)"
  fi

  check_core_apple_leak
  check_foundation_networking
  run_core_swift_tests

  if [[ -f "project.yml" ]] && [[ "$CI_MODE" == false ]]; then
    echo ""
    echo "[중요] Linux 환경에서는 Xcode/iOS 시뮬레이터 빌드가 불가능합니다."
    echo "       VaultUI / VaultMedia / Apps/ 변경 사항은 GitHub Actions macos-15 CI(gh run watch) 또는 원격 Mac으로 검증하세요."
  fi

elif [[ "$OS" == "Darwin" ]]; then
  echo "[macOS 모드]"
  check_core_apple_leak
  check_foundation_networking
  if [[ "${SKIP_CORE_TESTS:-false}" == true ]]; then
    echo "[안내] 코어 테스트는 Linux 작업에서 확인하므로 건너뜁니다."
  else
    run_core_swift_tests
  fi

  if [[ -f "project.yml" ]]; then
    command -v xcodegen >/dev/null 2>&1 || { echo "오류: xcodegen 이 필요합니다 (brew install xcodegen)."; exit 1; }
    echo "::notice::xcodegen generate 시작"
    XCODEGEN_LOG="$(mktemp)"
    set +e
    xcodegen generate 2>&1 | tee "$XCODEGEN_LOG"
    XCODEGEN_STATUS="${PIPESTATUS[0]}"
    set -e
    if [[ "$XCODEGEN_STATUS" -ne 0 ]]; then
      tail -n 30 "$XCODEGEN_LOG" | while IFS= read -r line; do
        echo "::error::xcodegen: ${line//%/%25}"
      done
      exit "$XCODEGEN_STATUS"
    fi

    mkdir -p ./.derived-data
    SCHEME="${XCODE_SCHEME:-CloudVaultApp}"
    # 러너/Xcode 버전에 따라 시뮬레이터 이름이 다를 수 있어(iPhone 16 Pro가
    # 없을 수 있음) 사용 가능한 iPhone 시뮬레이터를 동적으로 고릅니다.
    # XCODE_DESTINATION이 지정되면 그 값을 그대로 씁니다.
    if [[ -n "${XCODE_DESTINATION:-}" ]]; then
      DEST="$XCODE_DESTINATION"
    else
      SIM_ID="$(xcrun simctl list devices available --json 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
found = []
for runtime, devices in data.get("devices", {}).items():
    if "iOS" not in runtime:
        continue
    for device in devices:
        if device.get("isAvailable") and device.get("name", "").startswith("iPhone"):
            found.append((device["name"], runtime, device["udid"]))
# Pro 모델을 우선하고, 그다음 이름순 마지막을 고릅니다.
found.sort(key=lambda d: ("Pro" in d[0], d[0], d[1]))
print(found[-1][2] if found else "")
' || true)"
      if [[ -n "$SIM_ID" ]]; then
        DEST="platform=iOS Simulator,id=$SIM_ID"
        # 시뮬레이터가 켜지는 데 4분쯤 걸립니다. 빌드하는 동안 미리 켜 둡니다.
        (xcrun simctl boot "$SIM_ID" >/dev/null 2>&1 || true) &
      else
        DEST="platform=iOS Simulator,name=iPhone 16 Pro"
      fi
    fi
    echo "--- xcodebuild test ($SCHEME / $DEST) ---"
    # 실패 시 로그 본문을 못 보는 환경(비로그인 공개 페이지)에서도 원인을
    # 확인할 수 있도록 error: 줄을 GitHub 어노테이션(::error::)으로 다시 냅니다.
    XCODE_LOG="$(mktemp)"
    set +e
    echo "::notice::xcodebuild test 시작: $SCHEME / $DEST"
    run_with_timeout 900 xcodebuild test \
      -project CloudVault.xcodeproj \
      -scheme "$SCHEME" \
      -destination "$DEST" \
      -derivedDataPath ./.derived-data \
      COMPILER_INDEX_STORE_ENABLE=NO \
      CODE_SIGNING_ALLOWED=NO 2>&1 | tee "$XCODE_LOG"
    XCODE_STATUS="${PIPESTATUS[0]}"
    set -e
    if [[ "$XCODE_STATUS" -ne 0 ]]; then
      grep -E 'error:|note:' "$XCODE_LOG" | head -n 50 | while IFS= read -r line; do
        echo "::error::${line//%/%25}"
      done
      tail -n 20 "$XCODE_LOG" | while IFS= read -r line; do
        echo "::error::tail: ${line//%/%25}"
      done
      echo "::error::xcodebuild test 실패 (exit $XCODE_STATUS). 위 error: 줄들을 확인하세요."
      exit "$XCODE_STATUS"
    fi
  else
    echo "[안내] project.yml 이 아직 없어 xcodebuild 단계를 건너뜁니다 (M0 이전 기획 단계)."
  fi

  if find . -maxdepth 4 -name '*.swift' -not -path './.derived-data/*' -not -path './.build/*' | grep -q .; then
    # 린트 실패도 공개 어노테이션으로 원인을 볼 수 있게 합니다.
    for lint_cmd in "swiftformat --lint ." "swiftlint lint --strict"; do
      lint_bin="${lint_cmd%% *}"
      if command -v "$lint_bin" >/dev/null 2>&1; then
        LINT_LOG="$(mktemp)"
        set +e
        $lint_cmd >"$LINT_LOG" 2>&1
        LINT_STATUS=$?
        set -e
        if [[ "$LINT_STATUS" -ne 0 ]]; then
          grep -E 'error:|warning:|require formatting|violations' "$LINT_LOG" | head -n 30 | while IFS= read -r line; do
            echo "::error::$lint_bin: ${line//%/%25}"
          done
          exit "$LINT_STATUS"
        fi
      fi
    done
  else
    echo "[안내] 아직 .swift 소스 파일이 없어 swiftformat/swiftlint 를 건너뜁니다 (M0 이전 기획 단계)."
  fi
else
  echo "지원하지 않는 OS: $OS (Linux 또는 macOS 에서 실행하세요)"
  exit 1
fi

echo "=== 검증 완료 ==="
