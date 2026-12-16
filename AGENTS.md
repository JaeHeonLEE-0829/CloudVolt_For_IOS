# AGENTS.md — CloudVault for iOS & iPadOS

이 문서는 **Meta Muse Code** 에이전트가 `CloudVolt_For_IOS` 저장소에서 작업할 때 반드시 따라야 하는 최상위 프로젝트 지침입니다.

---

## 1. 프로젝트 정체성 및 불변 원칙

- **목표**: 데스크톱 `CloudVault` (Electron + React + rclone, v13.13)를 **iOS 18+ / iPadOS 18+** 네이티브 앱으로 100% 동일 기능 포팅합니다.
- **절대 호환성 원칙**:
  1. Google Drive의 암호화 보관함(`gdrive:vault` 기본 경로)은 데스크톱 `CloudVault`와 **바이트 단위로 100% 호환**되어야 합니다.
  2. `rclone crypt` 규격(`filename_encryption = standard`, `directory_name_encryption = true`, `filename_encoding = base32`, `scrypt` 키 파생, 32B 헤더 + 64KiB SecretBox 청크)을 절대 변경하지 마십시오.
  3. **한글 파일명 Unicode NFC 정규화 불변식**: Apple APFS/iOS(`UIDocumentPicker`, `FileProvider`)는 NFD(자모 분해형) 문자열을 반환할 수 있으므로, `VaultCrypto` 파일명 암호화·이름 비교·FTS5 색인·충돌 검사 입력 전 반드시 **Unicode NFC**로 정규화하십시오.
  4. **복구 키트(`CloudVault-복구키트.txt`)** 형식을 데스크톱과 양방향 호환으로 유지하십시오.
  5. Google Drive 안에는 **암호화된 보관함 파일과 폴더만** 저장합니다. 즐겨찾기, 로컬 이름 인덱스, 썸네일 캐시, 최근 검색어, 다운로드 기록, 설정, 백업 등 모든 앱 메타데이터는 기기 로컬(App Group 공유 컨테이너)에만 저장합니다.
- **언어 및 UX 원칙**:
  - 사용자에게 노출되는 모든 UI 문자열, 알림, 오류 메시지, 접근성 라벨은 자연스러운 **한국어**로 작성합니다(한글 조사 `은/는`, `이/가`, `을/를` 처리 포함).
  - 기획 세부 사항은 반드시 [docs/PRD_AND_ARCHITECTURE.md](docs/PRD_AND_ARCHITECTURE.md)와 [docs/FEATURE_PARITY_CHECKLIST.md](docs/FEATURE_PARITY_CHECKLIST.md)를 먼저 확인하십시오.
  - 사용자가 **"M0~M1 시작해줘"**, **"M2 진행해줘"**, **"다음 단계 진행해줘"**처럼 짧게 지시하면, 반드시 [docs/MUSE_RUNBOOK.md](docs/MUSE_RUNBOOK.md)의 해당 마일스톤 지침을 전체 프롬프트로 간주해 순서대로 실행하십시오.

---

## 2. 기술 스택 및 모듈 아키텍처

- **언어 / 동시성**: Swift 6 (`StrictConcurrency` 활성화, `Sendable` 및 Actor 격리 준수)
- **UI 프레임워크**: SwiftUI + Observation (`@Observable`), iOS 18.0+ / iPadOS 18.0+
- **프로젝트 관리**: `XcodeGen` (`project.yml`을 단일 진실 공급원으로 유지하며 `.xcodeproj`를 수동 편집하지 않음)
- **2-Tier 크로스플랫폼 모듈 경계 (Linux Ubuntu ↔ macOS iOS 공존 원칙)**:
  - **Tier 1 — Linux 완전 테스트 가능 코어 (Apple 전용 SDK `import` 절대 금지)**:
    - `VaultCrypto`: 순수 Swift `rclone crypt` 암복호화, `rclone obscure` 복호화, 키 파생(`scrypt`), 파일명 EME/base32hex/NFC 변환, 복구 키트 파서/생성기.
    - `DriveClient`: Google Drive REST API v3 클라이언트, Range Read, Resumable Upload, Changes/Trash API. **네트워크 파일에는 반드시 `#if canImport(FoundationNetworking) import FoundationNetworking #endif`를 포함하십시오.**
    - `VaultCore`: 로컬 이름 인덱스(SQLite C API 직접 래퍼 + FTS5, 외부 의존성 없음), 전송 매니저 상태 머신, 휴지통 복원 엔진, 즐겨찾기/최근검색/설정/안전백업/진단, 구독 상태 평가.
    - **엄격 금지**: 위 3개 코어 패키지에는 `UIKit`, `SwiftUI`, `Security`, `FileProvider`, `AVFoundation`, `AppAuth`, `KeychainAccess`, `VLCKit`, `LocalAuthentication` 등 Apple 전용 프레임워크를 절대 `import`하지 마십시오. Keychain·OAuth·생체잠금·문서피커 등은 코어에서 `Sendable` Protocol로 추상화하십시오.
  - **Tier 2 — Apple 전용 어댑터 & UI (macOS / GitHub Actions `macos-15`에서 빌드·검증)**:
    - `VaultAppleAdapters`: Keychain(Security 직접 구현), OAuth PKCE(`ASWebAuthenticationSession` 자체 구현), Face ID/Touch ID, `BGProcessingTask`, Live Activity.
    - `VaultMedia`: 4단계 썸네일(64/256/512/1024px) 스토어, `AVAssetResourceLoaderDelegate` Range 복호화 스트리밍(1차) + 토큰 보호 `127.0.0.1` Loopback HTTP 프록시(MKV 등은 메인 앱의 `VLCVideoEngine`이 이 주소를 MobileVLCKit으로 재생. `VaultMedia`·`VaultUI`는 VLCKit에 의존하지 않음).
    - `VaultArchive`: ZIP/TAR/GZIP/BZIP2 순수 Swift 자체 해제(DEFLATE·Huffman·BWT 자체 구현, 외부 의존성 없음). XZ/7z(LZMA 규모)·RAR(unrar 라이선스)는 보류, Zip Slip·파일명 충돌 검증, Keychain 비밀번호 금고(최대 50개).
    - `VaultUI`: iPhone/iPadOS 적응형 뷰, 디자인 토큰, SF Symbols 및 파일 종류별 컬러 시스템, Dynamic Type.
- **앱 및 익스텐션 타깃 (`Apps/`)**:
  - `CloudVaultApp`: 메인 앱. MEGA 마이그레이션은 PC 버전 전용이라 넣지 않습니다.
  - `CloudVaultFileProvider`: `NSFileProviderReplicatedExtension` (`파일` 앱 통합).
  - `CloudVaultShare`: `Share Extension` (외부 앱 공유 → 보관함 업로드).
- **핵심 메모리 제약 (Extension Guardrail)**:
  - `CloudVaultFileProvider`와 `CloudVaultShare`에는 **절대 Go/`librclone`이나 `VLCKit`을 링크하지 마십시오**. 두 익스텐션은 오직 경량 순수 Swift 모듈(`VaultCrypto`, `DriveClient`, `VaultCore` 일부)만 의존해 Apple 메모리 상한(File Provider ~15~60MB, Share ~120MB)을 준수해야 합니다.

---

## 3. 빌드, 린트, 테스트 명령 규약 (Linux / macOS 자동 분기)

실행 중인 환경(Ubuntu/Linux 또는 macOS)에 따라 **`./scripts/verify-env.sh`**를 우선 실행하십시오. 세부 대응 시나리오는 [docs/RISK_AND_CROSS_PLATFORM_MITIGATION.md](docs/RISK_AND_CROSS_PLATFORM_MITIGATION.md)를 확인하십시오.

```bash
# 0) 크로스플랫폼 자동 검증 (Linux: 코어 swift test + Apple import 오염 검사 / macOS: 전체 Xcode 빌드)
./scripts/verify-env.sh

# 1) Ubuntu/Linux 환경 초기 부트스트랩 (최초 1회)
./scripts/setup-ubuntu.sh

# 2) macOS 전용: Xcode 프로젝트 생성 및 시뮬레이터 테스트 (Seatbelt 안전 경로 필수)
xcodegen generate
xcodebuild test \
  -project CloudVault.xcodeproj \
  -scheme CloudVaultApp \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' \
  -derivedDataPath ./.derived-data

# 3) 포맷 및 린트 확인
swiftformat --lint .
swiftlint lint --strict
```

- **Linux / Ubuntu 환경 제한 원칙**:
  - Linux 환경에서는 코어 패키지(`VaultCrypto`, `DriveClient`, `VaultCore`)의 `swift test`와 `rclone` CLI 오라클 교차 검증만 직접 수행할 수 있습니다.
  - **Linux 컨테이너 안에서 macOS VM(KVM/Hackintosh)을 띄우려 하지 마십시오.** Tier 2(`VaultAppleAdapters`, `VaultUI`, `Apps/`) 컴파일 검증은 GitHub Actions `macos-15` CI(`.github/workflows/ci.yml`, `gh run watch`) 또는 원격 Mac 빌더를 통해 확인하고, 미검증 iOS UI 코드를 "빌드 통과"로 보고하지 마십시오.
- Xcode/시뮬레이터 제어를 위해 `MobileBuildMCP` 도구가 연결되어 있다면 우선 활용하십시오.
- 한 번의 작업 완료 보고 전에 관련 `swift test`, `./scripts/verify-env.sh`, 또는 `xcodebuild test`를 실제로 실행해 통과 여부를 검증하십시오.

---

## 4. 보안, 개인정보 및 로깅 금지 규칙

데스크톱 `CloudVault`의 진단 마스킹 철학을 그대로 계승합니다:
- `password`, `password2`, `access_token`, `refresh_token`, `client_secret`, 압축 파일 비밀번호는 **절대** `os.Logger`, 콘솔, 파일 로그, 오류 메시지, 진단 리포트에 평문으로 기록하지 마십시오.
- Google Drive `fileId` 및 암호화된 경로(`gcrypt` 원문 암호명)도 사용자 화면 오류나 영구 로그에 노출하지 말고 마스킹하거나 사용자 친화적 한국어 메시지로 치환하십시오.
- 민감 설정·비밀번호는 반드시 **App Group 공유 Keychain**(`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`)에 저장하십시오.
- 실제 Google OAuth Client Secret이나 테스트 계정의 `rclone.conf` / 복구 키트를 절대 커밋하지 마십시오. 테스트는 고정된 더미 벡터만 사용합니다.

---

## 5. Git 및 협업 작업 위생 규칙

- **세션을 시작할 때 열린 이슈와 최근 CI 결과를 먼저 확인하십시오.** 이 저장소는 협업 에이전트와 공유되며, 협업 에이전트가 이슈·풀리퀘스트·메시지를 남길 수 있습니다. 원격 변경과 겹치는 작업은 충돌을 피하고, 처리 결과는 해당 이슈/PR에 남기십시오.
- **사용자가 명시적으로 요청하기 전에는 `git commit`, `git amend`, `git push`를 수행하지 마십시오.**
- 작업 중 임시 파일/스크래치는 저장소 바깥이나 `.derived-data/`에 두고, 불필요한 부수 변경은 작업 종료 전 원복하십시오.
- `.xcodeproj` 대신 `project.yml`과 Swift 패키지 파일이 항상 최신 상태와 일치하도록 유지하십시오.

---

## 6. Meta Muse Code 멀티에이전트 & 메모리 활용 규칙

- `.agents/memory/MEMORY.md`는 세션 시작 시 참조할 핵심 불변식 인덱스입니다. 중요한 설계 결정이나 까다로운 트러블슈팅을 해결한 뒤에는 해당 주제 파일에 간결히 갱신하십시오.
- 작업 규모가 크면 `.agents/agents/`에 정의된 전문 서브에이전트를 활용하십시오:
  - `swift-architect` (`muse-wonder-1.0`, `high`): 모듈 경계, Actor 설계, 복잡한 상태 머신, 코드 리뷰.
  - `ios-worker` (`muse-ember-1.1`, `medium`): 단위 모듈/화면 구현 및 테스트 작성 (병렬 실행 시 소유 파일/디렉터리를 명확히 분리).
  - `crypto-verifier` (`muse-spark-1.2`, `high`): `rclone crypt` 호환성, 테스트 벡터, 보안/마스킹 검증.
  - `ui-polisher` (`muse-ember-1.1`, `medium`): SwiftUI iPhone/iPadOS 레이아웃, 다크 모드, Dynamic Type, 한국어 카피.
- **참고 (Apple Silicon macOS 제약)**: 현재 공개 `aarch64-apple-darwin` Muse Code 바이너리에는 V8 Workflow 엔진이 포함되지 않을 수 있습니다. `Workflow` 도구가 비활성화된 환경에서는 단일 서브에이전트 호출(`subagents`)로 파일 소유권을 분리해 병렬 위임하십시오.
