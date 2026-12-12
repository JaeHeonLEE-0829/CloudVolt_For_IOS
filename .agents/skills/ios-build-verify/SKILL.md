---
name: ios-build-verify
description: Linux/macOS 실행 환경을 자동 감지해 코어 SwiftPM 테스트, Apple SDK 오염 검사, XcodeGen 및 Seatbelt 안전 경로(-derivedDataPath ./.derived-data) xcodebuild를 수행합니다.
---

# 크로스플랫폼 빌드 및 품질 검증 절차

실행 환경(Ubuntu/Linux 또는 macOS)에 따라 아래 절차를 따르십시오.

1. **통합 검증 스크립트 실행 (우선 권장)**:
   ```bash
   ./scripts/verify-env.sh
   ```
   - **Linux / Ubuntu 환경**:
     - `Packages/VaultCrypto`, `Packages/DriveClient`, `Packages/VaultCore`에 금지된 Apple SDK(`UIKit`, `SwiftUI`, `Security`, `AppAuth`, `VLCKit` 등) `import`가 없는지 정적 검사합니다.
     - `DriveClient`의 `#if canImport(FoundationNetworking)` 가드 누락 여부를 검사합니다.
     - 코어 패키지 `swift test`를 실행합니다.
     - iOS 타깃(`VaultAppleAdapters`, `VaultUI`, `Apps/`) 변경이 포함되었다면 GitHub Actions `macos-15` 워크플로우(`.github/workflows/ci.yml`) 실행 결과를 `gh run watch` 또는 `gh run view --log-failed`로 확인하고, Linux에서 검증되지 않은 iOS 빌드를 통과로 보고하지 마십시오.
   - **macOS 환경**:
     - `xcodegen generate`로 `.xcodeproj`를 동기화합니다.
     - 코어 패키지 `swift test`를 실행합니다.
     - `xcodebuild test -project CloudVault.xcodeproj -scheme CloudVaultApp -destination 'platform=iOS Simulator,name=iPhone 16 Pro' -derivedDataPath ./.derived-data`로 iOS 시뮬레이터 빌드/테스트를 실행합니다 (`MobileBuildMCP`가 있으면 우선 활용).
     - `swiftformat --lint .` 및 `swiftlint lint --strict`를 확인합니다.

2. **실패 대응**:
   - 첫 번째 컴파일/테스트 오류부터 근본 원인을 수정하고, 실제 명령 출력에 근거해서만 통과를 보고하십시오.
