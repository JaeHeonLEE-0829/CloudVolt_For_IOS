# Meta Muse Code 환경 노하우 (`CloudVolt_For_IOS`)

1. **2-Tier 크로스플랫폼 경계 (Linux/Ubuntu ↔ macOS 공존)**
   - **Tier 1 (`VaultCrypto`, `DriveClient`, `VaultCore`)**: 순수 Swift + Linux 호환 SPM만 허용. Apple 전용 프레임워크(`UIKit`, `SwiftUI`, `Security`, `FileProvider`, `AVFoundation`, `AppAuth`, `KeychainAccess`, `VLCKit`) `import` 절대 금지.
   - `DriveClient` 등 네트워크 코드에는 `#if canImport(FoundationNetworking) import FoundationNetworking #endif` 필수.
   - **Tier 2 (`VaultAppleAdapters`, `VaultMedia`, `VaultUI`, `Apps/`)**: Apple 전용 구현체 격리.

2. **OS별 검증 루프 (`./scripts/verify-env.sh`)**
   - **Linux / Ubuntu**: `libsodium-dev`, `libsqlite3-dev`, `rclone`을 `./scripts/setup-ubuntu.sh`로 설치한 뒤 `./scripts/verify-env.sh`로 Tier 1 `swift test`와 Apple SDK 오염 검사를 수행합니다.
   - **중요**: Linux 컨테이너 안에서 macOS VM(KVM/Hackintosh)을 시도하지 말고, Tier 2 변경 사항은 GitHub Actions `macos-15` CI(`.github/workflows/ci.yml`, `gh run watch`)로 검증합니다.
   - **macOS**: Seatbelt 샌드박스 쓰기 제한을 피하기 위해 항상 `xcodebuild ... -derivedDataPath ./.derived-data` 옵션을 사용하십시오.

3. **`XcodeGen` & 병렬 실행**
   - `.xcodeproj` 수동 편집 금지. `project.yml` 수정 후 `xcodegen generate` 실행.
   - 공개 `aarch64-apple-darwin` Muse Code 빌드에서는 V8 Workflow 엔진이 없을 수 있으므로 일반 서브에이전트(`subagents`)에 파일 소유권을 분리해 병렬 위임하십시오.
