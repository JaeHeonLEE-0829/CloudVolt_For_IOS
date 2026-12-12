# 설계 취약점 분석 및 Linux / Ubuntu · 원격 크로스플랫폼 대응 전략

> 이 문서는 **Meta Muse Code (`muse`)**가 macOS가 아닌 **Linux (Ubuntu 22.04/24.04), Docker 컨테이너, 원격 클라우드 VM** 등 크로스플랫폼 가상 환경에서 본 프로젝트를 개발할 때 발생할 수 있는 **가장 치명적인 문제 10가지**와, iOS 앱 설계 자체의 잠재적 취약점을 사전에 차단하기 위한 공식 대응 매뉴얼입니다.

---

## 1. Linux / Ubuntu / 원격 가상 환경에서 발생하는 핵심 문제와 대응

### Case 1. Xcode / iOS SDK 부재로 인한 빌드·테스트 마비
- **문제**: Linux/Ubuntu 및 Docker 컨테이너에는 `xcodebuild`, `iOS Simulator`, `UIKit`, `SwiftUI`, `Security.framework`, `FileProvider`, `AVFoundation`이 존재하지 않습니다. Muse Code가 모든 로직을 하나의 iOS 타깃에 묶어 두면 Linux에서 `swift test`조차 실행할 수 없고, 에이전트가 컴파일되지 않는 iOS 코드를 추측으로 양산하거나 가상 macOS(Hackintosh/KVM)를 시도하다가 막히는 치명적 실패가 발생합니다.
- **대응 (2-Tier 크로스플랫폼 아키텍처)**:
  - **Tier 1 — Linux 완전 테스트 가능 코어 (`Packages/VaultCrypto`, `Packages/DriveClient`, `Packages/VaultCore`)**:
    - 순수 Swift 6 + Linux 호환 SPM 패키지(`swift-crypto`, `swift-sodium`, `CryptoSwift`, `GRDB.swift`, `swift-collections`, `swift-async-algorithms`, `SWCompression`, `ZIPFoundation`)만 의존합니다.
    - Apple 전용 프레임워크(`UIKit`, `SwiftUI`, `Security`, `KeychainAccess`, `AppAuth-iOS`, `VLCKit`, `AVFoundation`, `FileProvider`, `LocalAuthentication`)를 **단 1줄도 `import`할 수 없도록** `./scripts/verify-env.sh`의 정적 게이트로 강제합니다.
    - Keychain·OAuth·Thumbnailer·FileSystem 경로 등은 코어에 **Swift Protocol (`Sendable`)**로 정의합니다.
  - **Tier 2 — Apple 전용 어댑터 & UI (`Packages/VaultAppleAdapters`, `Packages/VaultMedia`, `Packages/VaultUI`, `Apps/`)**:
    - Keychain, AppAuth PKCE, Biometric Lock, `AVAssetResourceLoaderDelegate`, `VLCKit`, `SwiftUI`, `FileProvider`, `ShareExtension` 구현체만 격리합니다.
  - **원격 macOS 검증 루프**:
    - Linux에서 Tier 2(Apple UI/어댑터)를 수정한 경우, 에이전트는 **절대 "컴파일 검증됨"이라고 보고하지 않으며**, GitHub Actions [`macos-15` 워크플로우](../.github/workflows/ci.yml) (`gh run watch` / `gh run view --log-failed`) 또는 원격 Mac 빌더로 실제 `xcodebuild` 통과를 확인합니다.

### Case 2. Linux Swift의 `FoundationNetworking` 누락으로 인한 컴파일 실패
- **문제**: Apple(Darwin)에서는 `import Foundation`만으로 `URLSession`, `URLRequest`, `HTTPURLResponse`가 제공되지만, **Linux Swift에서는 `FoundationNetworking`을 별도 import**하지 않으면 `DriveClient`가 컴파일되지 않습니다.
- **대응**:
  - `DriveClient` 등 네트워크 파일 상단에 `#if canImport(FoundationNetworking) import FoundationNetworking #endif`를 필수화합니다.
  - `./scripts/verify-env.sh`가 `DriveClient/Sources` 내 `URLSession`/`URLRequest` 사용 파일에 `FoundationNetworking` 가드가 있는지 자동 검증합니다.

### Case 3. Linux 시스템 C 라이브러리(`libsodium-dev`, `libsqlite3-dev`) 및 `rclone` 누락
- **문제**: Ubuntu 기본 이미지에는 `swift-sodium`이 링크하는 `libsodium-dev`와 `GRDB.swift`가 링크하는 `libsqlite3-dev` 헤더가 없어 `swift test` 링크 단계에서 즉시 실패합니다.
- **대응**:
  - `./scripts/setup-ubuntu.sh` 및 GitHub Actions `linux-core-verify` 잡에서 `libsodium-dev`, `libsqlite3-dev`, `libcurl4-openssl-dev`, `pkg-config`, `rclone`, `python3-yaml`을 자동 설치합니다.
  - **Linux만의 강점(실시간 오라클 테스트)**: Ubuntu에 설치된 공식 `rclone` 바이너리를 테스트 코드(`VaultCryptoTests`)에서 호출해, Swift 구현과 공식 `rclone`의 암호화 결과를 실시간으로 바이트 대조합니다.

### Case 4. `.gitignore`의 `Packages/` 규칙으로 인한 로컬 Swift Package 누락 위험
- **문제**: 초기 `.gitignore`에 있던 `Packages/` 규칙은 SPM 캐시가 아닌 프로젝트 자체의 로컬 패키지 디렉터리(`Packages/VaultCrypto` 등)까지 Git 추적을 막는 치명적 함정이 있었습니다.
- **대응**: `.gitignore`에서 `Packages/`를 즉시 제거하여 모든 로컬 Swift 패키지가 정상 커밋·공유되도록 수정했습니다.

### Case 5. Muse Code Linux 샌드박스(`bubblewrap`) & 네트워크 `proxy-only` 제약
- **문제**: Linux에서 Muse Code는 `bubblewrap` 샌드박스 및 `proxy-only` 네트워크로 동작합니다. 호스트에 `bubblewrap`이 비활성화(또는 unprivileged user namespace 제한: Ubuntu 24.04 AppArmor 정책)되어 있거나, 첫 `swift test` 시 GitHub에서 SPM 의존성을 내려받을 때 네트워크 프록시 승인이 필요할 수 있습니다.
- **대응**:
  - Ubuntu 24.04 컨테이너/VM에서 `bubblewrap`이 동작하지 않을 때는 CI/신뢰된 컨테이너 환경에서 권한 설정을 점검하거나 `--disable-sandbox`의 위험성을 인지한 뒤 격리 컨테이너 내부에서만 사용합니다.
  - `Package.resolved`를 커밋하고 의존성을 사전 fetch(`swift package resolve`)할 수 있도록 `Package.swift` 경계를 단순화합니다.

### Case 6. Linux(`ext4`, 대소문자 구분) vs macOS/iOS(`APFS`, 기본 대소문자 미구분) 파일명 충돌
- **문제**: Ubuntu(ext4)에서는 `VaultItem.swift`와 `vaultitem.swift` 또는 `readme.md`와 `README.md`가 공존할 수 있으나, macOS/iOS 체크아웃 시 덮어쓰기 충돌이 발생합니다.
- **대응**: 모든 Swift 파일·리소스명은 엄격한 `UpperCamelCase`(Swift) / 소문자 규약을 따르고, 대소문자만 다른 파일 생성을 금지합니다.

---

## 2. 앱 설계 자체의 잠재적 취약점 및 보안·호환성 보완

### Case 7. 한글 파일명 Unicode `NFC` vs `NFD` 정규화 불일치 (치명적 호환성 버그)
- **문제**: Apple APFS/iOS(`UIDocumentPicker`, `FileProvider`)는 한글 파일명을 종종 **NFD(초성·중성·종성 분해형)**로 반환하는 반면, Windows/Linux 데스크톱 `CloudVault`는 **NFC(완성형)**를 사용합니다. NFC와 NFD는 UTF-8 바이트가 다르므로 그대로 `AES-256-EME`로 암호화하면 **PC와 iPhone에서 서로 다른 암호화 파일명이 생성되어 중복·불일치·검색 누락**이 발생합니다.
- **대응 (불변식)**:
  - `VaultCrypto`의 모든 경로/파일명 암호화 입력(`encryptName`), 이름 비교(`nameKey`), 이름 색인(`GRDB FTS5`), 충돌 검사(`keepBoth`/`merge`), 최근 검색어 키는 **반드시 `.precomposedStringWithCanonicalMapping` (Unicode NFC) 정규화를 먼저 적용**한 뒤 처리합니다.
  - 복호화된 이름이 NFD인 경우에도 내부 비교 키는 항상 NFC로 통일합니다.

### Case 8. 로컬 Loopback HTTP 프록시(`127.0.0.1`) 탈취 및 iOS 백그라운드 소켓 회수
- **문제**: 동영상 썸네일/스트리밍을 위해 `127.0.0.1:<port>` 로컬 HTTP 서버를 열 경우, 인증 없는 포트는 같은 기기 내 다른 악성 앱/웹뷰 스크립트의 접근 표적이 될 수 있고, iOS 앱이 백그라운드로 이동하면 OS가 리스닝 소켓을 강제 회수(`ECONNRESET`)해 복귀 시 재생이 멈춥니다.
- **대응**:
  1. **1차 경로 (소켓 미사용)**: Apple `AVPlayer`와 `AVAssetImageGenerator`에는 네트워크 포트를 전혀 열지 않는 **`AVAssetResourceLoaderDelegate` (`cloudvault-stream://` 커스텀 스킴)**를 사용해 인메모리 Range 복호화 스트리밍을 수행합니다.
  2. **2차 경로 (`VLCKit` 폴백 전용)**: `VLCKit` 등 로컬 HTTP URL이 꼭 필요한 경우에만 `127.0.0.1` 루프백 전용으로 바인딩하고, **요청마다 256-bit 세션 난수 토큰(`/stream/<token>/...`)을 검증**하며, `UIApplication.willEnterForegroundNotification` 시 소켓을 자동 재바인딩합니다.

### Case 9. Google OAuth `scope=drive` (Restricted Scope) 심사 및 iOS URL Scheme 빌드 제약
- **문제**: `https://www.googleapis.com/auth/drive`는 Google의 Restricted Scope에 해당하여, 불특정 다수에게 공개 App Store로 배포할 경우 Google OAuth 심사(CASA Tier 2 보안 평가 등)가 필요합니다. 또한 iOS `AppAuth`는 `Info.plist`에 `com.googleusercontent.apps.<CLIENT_ID_PREFIX>` URL Scheme이 빌드 타임에 등록되어야 동작합니다.
- **대응**:
  - **개인 사용 / TestFlight 배포 모델**: 사용자가 본인의 Google Cloud Console에서 발급한 iOS OAuth Client ID를 `Config.xcconfig` (`*.xcconfig.local`) 또는 앱 내 설정으로 연결하고, 데스크톱 `CloudVault`의 `rclone.conf` 내 OAuth Client ID/Secret/Refresh Token을 안전하게 가져와 재사용하는 경로를 모두 지원합니다.
  - `project.yml`에서 `CLOUDVAULT_OAUTH_REVERSED_CLIENT_ID` 빌드 설정 변수로 URL Scheme을 주입하도록 설계합니다.

### Case 10. iOS Extension 메모리 제한(Jetsam) 및 Keychain 백그라운드 접근 오류
- **문제**:
  - `FileProviderExtension`은 약 15~60MB에서 강제 종료되며, `BGProcessingTask` 실행 중 기기가 잠겨 있으면 `kSecAttrAccessibleWhenUnlocked` Keychain 항목을 읽지 못해 백그라운드 전송이 실패합니다.
- **대응**:
  - Extension 타깃에 `VLCKit`/`librclone` 절대 금지(`.github/workflows/ci.yml`에서 자동 차단).
  - 64KiB 스트리밍 청크 파이프라인으로 피크 메모리 10MB 이하 유지.
  - 모든 Keychain 항목의 접근성을 **`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`**로 통일해 잠금 상태 백그라운드 전송에서도 토큰/키 접근 보장.

---

## 3. 실행 환경별 검증 매트릭스 (Muse Code 작업 기준)

| 검증 대상 | Linux / Ubuntu Muse 환경 | macOS 로컬 / GitHub Actions `macos-15` |
| --- | --- | --- |
| `VaultCrypto` (암복호화·EME·SecretBox·NFC·복구키트) | **가능 (`swift test` + `rclone` 오라클)** | **가능** |
| `DriveClient` (REST v3 모델·요청/응답 파싱·Range 계산) | **가능 (`swift test` + Mock URLProtocol)** | **가능** |
| `VaultCore` (GRDB FTS5·전송 큐·충돌·백업·구독평가) | **가능 (`swift test`)** | **가능** |
| 코어 내 Apple SDK 오염 검사 / `FoundationNetworking` 검사 | **가능 (`./scripts/verify-env.sh`)** | **가능** |
| `VaultAppleAdapters` / `VaultMedia` / `VaultUI` / `Apps/` 컴파일 | **불가** → CI 위임 필수 | **가능 (`xcodebuild test`)** |
| 시뮬레이터 UI 테스트 · 스냅샷 · 실기기 배포 | **불가** → CI / Mac 위임 | **가능 (`MobileBuildMCP` / `xcodebuild`)** |
