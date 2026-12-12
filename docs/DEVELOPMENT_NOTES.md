# 개발 노트 (Development Notes)

마일스톤을 진행하면서 얻은 환경·도구·구현 노하우를 누적 기록합니다.
재현 가능한 절차와 함정 위주로 적고, 비밀번호·토큰 등 민감정보는 절대 넣지 않습니다.

---

## 공통: 이 환경(Muse Linux VM)에서 작업하기

- OS는 Ubuntu 24.04.5 LTS(x86_64)이며 Xcode/iOS SDK가 없습니다. Tier 1 패키지
  (`VaultCrypto`, `DriveClient`, `VaultCore`)는 Linux에서 `swift test`로 검증하고,
  Tier 2(앱·Extension·SwiftUI)는 GitHub Actions `macos-15` CI로만 검증할 수 있습니다.
  Linux에서 Tier 2가 "빌드 통과"했다고 보고하면 안 됩니다.
- **macOS CI 결과 조회 수단이 없습니다.** 현재 GitHub 커넥터에는 Actions 실행
  상태/로그를 읽는 도구가 없어, 푸시 후 CI 통과 여부를 이 환경에서 확인할 수
  없습니다. 보고 시 "CI 미확인"이라고 명시하고, 사용자가 GitHub 웹에서 확인해야 합니다.
- GitHub 반영은 커넥터의 `push-files` 스냅샷 커밋으로만 수행합니다.
  - 보낼 수 있는 것: 신규/수정된 UTF-8 텍스트 파일.
  - 보낼 수 없는 것: **파일 삭제, 바이너리, 심링크, 파일 모드(실행 비트), 로컬 Git 히스토리, 태그.**
  - **원격 태그 생성 도구가 없습니다**(`list_tags`/`get_tag` 조회만 가능).
    그래서 마일스톤 태그(`m0-complete` 등)는 로컬에만 만들고, 원격 커밋 SHA를
    보고해 사용자가 원격 태그를 직접 만들 수 있게 합니다. 원격 태그를 만들었다고
    보고하면 안 됩니다.
  - GitHub 쓰기 권한은 `fresh_consent_only`라 상시 자동승인이 불가능합니다.
    승인 횟수를 줄이기 위해 **마일스톤당 `push-files` 1회로 모든 변경을 묶고**,
    다른 GitHub 쓰기 도구(`create_branch`, `create_or_update_file` 등)는 쓰지 않습니다.
  - 동기화 기록은 저장소 바깥 `~/workspace/CloudVolt_For_IOS.muse-github-snapshot-sync.json`에
    남기며, 저장소 안에 커밋하지 않습니다.
- 푸시 전에는 원격 `main` 헤드가 예상 SHA와 같은지 `list_commits`로 확인합니다.
  달라졌으면 덮어쓰지 말고 먼저 대조(reconcile)합니다.

---

## M0 — 프로젝트 골격 & 도구 설정

### Swift 툴체인 설치 (swiftly 실패 → 공식 배포본)

- `swiftly`는 이 VM의 Ubuntu 24.04.5를 지원하지 않아 설치에 실패했습니다.
- 대신 swift.org 공식 배포본 **Swift 6.0.3 (ubuntu24.04)** 을 홈 디렉터리에 풀어 사용합니다.
  - 경로: `~/.local/toolchains/swift-6.0.3-RELEASE-ubuntu24.04/usr/bin`
  - 사용법: `export PATH=$HOME/.local/toolchains/swift-6.0.3-RELEASE-ubuntu24.04/usr/bin:$PATH`
  - CI(`swift-actions/setup-swift`, Swift 6.0)와 버전을 맞추기 위해 6.0 계열을 택했습니다.
    로컬에서만 되는 최신 문법을 쓰면 CI에서 깨질 수 있으니 주의합니다.

### apt 미러 실패 우회

- `apt-get update`가 미러 오류로 실패할 수 있습니다. 이 경우 기존 패키지 목록이
  남아 있으면 `apt-get install -y libsodium-dev libsqlite3-dev rclone ...`처럼
  **업데이트 없이 직접 설치**하면 통과하는 경우가 많습니다.
  `scripts/setup-ubuntu.sh`가 `set -e`라 update 실패 시 전체가 중단되므로,
  실패하면 스크립트를 고집하지 말고 필요한 패키지만 수동 설치한 뒤 진행합니다.
- 설치 확인: `rclone version`(v1.60.1), `dpkg -l | grep -E 'libsodium|sqlite3'`.

### XcodeGen / SwiftFormat / SwiftLint 로컬 검증

- 세 도구 모두 Linux 바이너리를 `~/.local/cloudvault-tools/` 아래에 받아 두었습니다.
  - SwiftFormat: `~/.local/cloudvault-tools/swiftformat_linux/swiftformat_linux`
  - SwiftLint: `~/.local/cloudvault-tools/swiftlint_linux/swiftlint`
  - XcodeGen: `~/.local/cloudvault-tools/XcodeGen-latest/` (소스/바이너리)
- Linux에서 `xcodegen generate`로 `project.yml` 문법과 타깃 구성을 검증할 수 있지만,
  생성된 `.xcodeproj`는 커밋하지 않습니다(`project.yml`이 단일 진실 공급원).
  실제 iOS 빌드는 macOS CI 몫입니다.
- 커밋 전 `swiftformat --lint .`와 `swiftlint lint --strict`를 로컬에서 돌리면
  macOS CI의 린트 실패를 미리 잡을 수 있습니다. CI는 두 도구를 brew로 새로 설치하므로
  버전 차이로 결과가 달라질 수 있어, 로컬 통과가 CI 통과를 보장하지는 않습니다.

### OAuth placeholder와 코드 서명 비활성화

- `project.yml`의 `CLOUDVAULT_OAUTH_REVERSED_CLIENT_ID`는
  `com.googleusercontent.apps.placeholder` 자리표시자입니다. 실제 Google iOS
  OAuth Client ID가 정해지면 빌드 설정으로 주입해야 하며, 실제 값을 저장소에
  커밋하면 안 됩니다. M2(Setup/OAuth)에서 사용자 입력/로컬 xcconfig 경로를 구현합니다.
- 코드 서명은 `CODE_SIGNING_ALLOWED: NO` 등으로 비활성화했습니다. CI 시뮬레이터
  빌드와 로컬 검증에는 서명이 필요 없고, 개발자 계정/프로비저닝 없이도
  빌드가 통과하게 하기 위함입니다. TestFlight/실기기 배포 단계에서 서명을 켜고
  App Group·Keychain Access Group entitlement가 실제 팀 ID와 맞는지 확인해야 합니다.
- 번들 ID는 `local.cloudvault` 계열, App Group은 `group.local.cloudvault`입니다.

### 기타 M0 메모

- `.gitignore`에 `Packages/` 규칙이 있으면 로컬 SPM 패키지가 통째로 누락됩니다
  (RISK Case 4). 패키지 추가 후 `git status`로 추적 여부를 꼭 확인합니다.
- Extension 타깃(`CloudVaultFileProvider`, `CloudVaultShare`) 의존성에
  VLCKit/librclone이 들어가면 CI 가드레일이 실패합니다. `project.yml` 수정 시
  두 타깃의 dependencies를 먼저 확인합니다.

---

## M1 — VaultCrypto (rclone crypt 호환 코어)

### 의존성 선택: 외부 패키지 없이 순수 Swift 자체 구현

- PRD 권장안(swift-sodium, CryptoSwift, swift-crypto) 대신 **의존성 0의 순수 Swift**로
  AES-256, EME, SHA-256, scrypt, Salsa20/HSalsa20/XSalsa20, Poly1305를 직접 구현했습니다.
  - 이유 1: Linux CI(Swift 6.0)와 macOS CI 양쪽에서 SPM 네트워크 fetch 없이
    재현 가능하게 빌드됩니다. `Package.resolved` 드리프트가 없습니다.
  - 이유 2: File Provider Extension 메모리 상한(~15–60MB)에 가장 유리합니다.
    libsodium 동적 링크나 큰 의존성 그래프가 없습니다.
  - 이유 3: 바이트 호환은 결국 오라클 테스트로 증명해야 하며, 프리미티브가
    작아(AES/scrypt/Salsa/Poly1305) 자체 구현 검증 범위가 관리 가능합니다.
  - 단점: 상수 시간 보장이 라이브러리 수준이 아닙니다. 태그 비교는 상수 시간으로
    했지만, AES 테이블 룩업 등은 타이밍 공격에 완전하지 않습니다. 위협 모델상
    로컬 앱 내 암호화라 수용하되, 향후 swift-sodium 교체 시 API 경계
    (`VaultCrypt`, `VaultStreamEncryptor/Decryptor`)는 그대로 유지할 수 있게 분리했습니다.

### rclone 오라클 테스트 구성법

- 로컬 crypt remote를 임시 디렉터리에 만들고 양방향으로 대조합니다.
  ```bash
  export RCLONE_CONFIG=/tmp/oracle/rclone.conf
  # [crypttest] type=crypt, remote=local:/tmp/oracle/underlying
  # filename_encryption=standard, directory_name_encryption=true
  # password/password2는 `rclone obscure` 결과 사용
  rclone copy plain/ crypttest:        # rclone 암호화 → Swift 복호화 대조
  rclone copy crypttest: restored/     # Swift 암호화 → rclone 복호화 대조
  rclone cryptdecode crypttest: <암호화된 이름>   # 이름 대조
  rclone obscure <더미값>              # obscure 대조
  ```
- 테스트 코드(`RcloneOracleTests`)는 rclone 실행 파일을 찾지 못하면 `XCTSkip`합니다.
  Linux CI는 rclone을 설치하므로 오라클 테스트가 실제로 돌고, macOS CI에서는
  skip될 수 있습니다. 고정 벡터 테스트(아래)가 macOS에서도 호환성을 지킵니다.
- 고정 벡터 출처: rclone v1.60.1 로컬 crypt remote, 더미 비밀번호
  `test-password-1234` / `test-salt-123456`으로 생성. 실제 비밀은 테스트에 넣지 않습니다.
  scrypt 기대값은 Python `hashlib.scrypt`로 교차 확인했습니다.

### 구현 함정 모음

- **EME는 교과서 변형과 다릅니다**: rclone은 `github.com/rfjakob/eme`를 씁니다.
  `L` 표는 `2 * AES_K(0)`부터 시작하고, GF(2^128) 2배 연산은 리틀엔디언
  바이트 순서이며, 두 ECB 패스 모두 같은 방향(암호화면 둘 다 AES 암호화)입니다.
  혼합 단계에서는 `M`을 블록마다 2배로 키우며 두 번째 블록부터 xor하고,
  첫 블록은 `MC xor T xor (나머지 CCC들의 xor 합)`으로 도출합니다.
  단일 블록 벡터만으로는 이 구조를 특정할 수 없으니 반드시 2블록 이상
  이름(예: 17바이트 이상)으로 오라클 대조를 해야 합니다.
- **base32는 base32hex입니다**: rclone `filename_encoding=base32`의 알파벳은
  RFC 4648(`a-z2-7`)이 아니라 `0-9a-v`입니다. 암호화된 이름에 `0, 1, 8, 9`가
  보이고 `w-z`가 없으면 이 때문입니다. PRD의 "RFC 4648" 서술은 부정확합니다.
- **SecretBox 태그 위치**: libsodium `crypto_secretbox_easy` 형식은
  `태그(16B) + 암호문`입니다. Poly1305 키는 XSalsa20 키스트림 첫 32바이트,
  본문은 키스트림 32바이트 오프셋부터 xor합니다. 이 오프셋을 빠뜨리면
  왕복은 되지만 rclone과 호환되지 않습니다.
- **Poly1305 짧은 블록**: 데이터 뒤에 `0x01` 바이트를 붙인 값이 곧 블록 값입니다.
  여기에 `2^(8*len)`를 또 더하면 이중 계산이 됩니다. 가득 찬 16바이트 블록만
  `2^128`(림 4에 `1<<24`)을 더합니다. 최종 축소에서는 `g4 = h4 + carry - 2^26`의
  부호로 `h >= p`를 판정합니다.
- **scrypt ROMix 정수 해석**: `Integerify`는 마지막 64바이트 블록의 첫 32비트를
  리틀엔디언으로 읽습니다. N이 2의 거듭제곱이라 `& (N-1)`로 인덱스를 구합니다.
- **논스 증가**: 청크 논스는 초기 논스를 24바이트 리틀엔디언 정수로 보고
  블록 인덱스를 더합니다. 캐리 전파를 바이트 단위로 구현해야 경계에서 맞습니다.
- **NFC 정규화**: 파일명 암호화 입력은 항상
  `precomposedStringWithCanonicalMapping`을 거칩니다. NFD 입력 테스트는
  UTF-8 바이트가 실제로 다른지 먼저 assert해야 의미가 있습니다.
- **Base32 비정규 인코딩 거부**: 길이 `% 8`이 1, 3, 6인 경우와 남는 비트가
  0이 아닌 경우를 거부합니다. 잘못된 비밀번호 복호화는 PKCS#7 패딩 검사에서
  대부분 걸러지지만, 패딩이 우연히 맞으면 UTF-8 검사까지 통과해야 합니다.
- **Swift 타입 추론 시간 초과**: 비트 연산 체인을 `map` 클로저 안에 길게 쓰면
  디버그 빌드에서 "unable to type-check in reasonable time" 오류가 납니다.
  명시적 루프와 중간 변수로 쪼개면 해결됩니다.
- **디버그 빌드 scrypt 속도**: 순수 Swift scrypt는 디버그 빌드에서 느립니다.
  테스트마다 `VaultCrypt(password:password2:)`를 새로 만들면 키 파생이 반복되므로,
  테스트 수를 늘릴 때 실행 시간을 함께 확인합니다. 릴리스 빌드에서는 문제없습니다.

### 복구 키트 한계

- PRD 2.3에는 핵심 필드 형식만 있고 데스크톱 전체 안내 문구가 없어,
  생성 텍스트는 핵심 필드 왕복 호환까지만 보장합니다. 데스크톱 원본 샘플을
  확보하면 생성 형식을 바이트 단위로 맞추고 고정 샘플 테스트를 추가해야 합니다.
- 파서는 라벨에 `password2`를 `password`보다 먼저 검사합니다(부분 문자열 충돌 방지).
  비밀번호 값에 콜론이 있어도 첫 콜론 뒤 전체를 값으로 유지합니다.

---
