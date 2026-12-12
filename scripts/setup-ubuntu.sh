#!/usr/bin/env bash
set -euo pipefail

# Ubuntu 22.04 / 24.04 환경에서 CloudVault 코어 Swift 패키지(VaultCrypto, DriveClient, VaultCore)
# 개발 및 rclone 실시간 오라클 교차 검증을 위한 시스템 의존성 부트스트랩 스크립트입니다.

if [[ "$(uname -s)" != "Linux" ]]; then
  echo "이 스크립트는 Ubuntu/Debian Linux 전용입니다."
  exit 1
fi

echo "=== Ubuntu 의존성 점검 및 설치 ==="
if command -v apt-get >/dev/null 2>&1; then
  SUDO=""
  if [[ "$(id -u)" -ne 0 ]] && command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  fi
  $SUDO apt-get update
  $SUDO apt-get install -y \
    libsodium-dev \
    libsqlite3-dev \
    libcurl4-openssl-dev \
    pkg-config \
    rclone \
    python3-yaml \
    curl \
    unzip
else
  echo "apt-get 을 찾을 수 없습니다. 수동으로 libsodium-dev, libsqlite3-dev, rclone 을 설치하세요."
fi

echo ""
echo "=== Swift 툴체인 확인 ==="
if command -v swift >/dev/null 2>&1; then
  swift --version
else
  echo "[안내] Swift 6.0+ 가 PATH 에 없습니다. swiftly 또는 공식 Docker 이미지(swift:6.0-noble)를 사용하세요:"
  echo "  curl -L https://swiftlang.github.io/swiftly/swiftly-install.sh | bash"
fi

echo ""
echo "=== rclone 확인 ==="
rclone version | head -n 2
echo "준비 완료. './scripts/verify-env.sh' 로 현재 저장소 상태를 점검하세요."
