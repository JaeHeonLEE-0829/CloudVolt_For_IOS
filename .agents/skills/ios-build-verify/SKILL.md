---
name: ios-build-verify
description: XcodeGen 재생성, SwiftPM 테스트, Seatbelt 안전 경로(-derivedDataPath ./.derived-data) xcodebuild 및 SwiftLint/SwiftFormat 검증을 수행합니다.
---

# iOS 빌드 및 품질 검증 절차

Muse Code의 macOS Seatbelt 샌드박스 안에서 안전하게 빌드·테스트하려면 아래 순서를 따르십시오.

1. **프로젝트 파일 동기화** (`project.yml`이 존재하는 경우):
   ```bash
   xcodegen generate
   ```
2. **Swift Package 단위 테스트** (빠른 피드백 루프):
   ```bash
   for pkg in Packages/*; do
     if [ -f "$pkg/Package.swift" ]; then
       swift test --package-path "$pkg"
     fi
   done
   ```
3. **iOS 시뮬레이터 빌드/테스트** (반드시 로컬 DerivedData 지정):
   ```bash
   xcodebuild test \
     -project CloudVault.xcodeproj \
     -scheme CloudVaultApp \
     -destination 'platform=iOS Simulator,name=iPhone 16 Pro' \
     -derivedDataPath ./.derived-data
   ```
   - `MobileBuildMCP` 도구가 연결되어 있다면 `xcodebuild` 대신 MCP 빌드/테스트/스크린샷 도구를 우선 사용해도 좋습니다.
4. **포맷 및 린트**:
   ```bash
   swiftformat --lint .
   swiftlint lint --strict
   ```
5. 실패 시 첫 번째 컴파일/테스트 오류부터 근본 원인을 해결하고, 검증 통과 사실을 실제 명령 출력에 근거해 보고하십시오.
