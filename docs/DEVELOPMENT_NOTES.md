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

### 복구 키트 원본 대조 (2026-12-14)

- 데스크톱 원본 구조를 확보해 `RecoveryKit.text(createdOn:)`가 안내 문구·
  공백 수·rclone 복구 절차까지 원본과 동일하게 생성하고, 파일 내보내기
  (`RecoveryKitAdapter.data(for:)`)는 원본처럼 UTF-8 BOM + CRLF로 인코딩합니다.
  더미 값 골든 테스트로 형식을 고정했습니다(실제 비밀값 사용 금지).
- **CRLF 파싱 함정**: Swift에서 `"\r\n"`은 하나의 문자 클러스터라
  `split(separator: "\n")`으로 쪼개지지 않습니다. 트리밍만으로는 부족하고
  파싱 전에 BOM 제거와 CRLF→LF 정규화가 필요합니다. 정규화 없이 원본을
  읽으면 전체가 한 줄로 취급돼 비밀번호를 찾지 못합니다.
- 파서는 라벨에 `password2`를 `password`보다 먼저 검사합니다(부분 문자열 충돌 방지).
  비밀번호 값에 콜론이 있어도 첫 콜론 뒤 전체를 값으로 유지합니다.

---

## M2 — DriveClient + OAuth PKCE + Setup

### 의존성 결정: AppAuth/KeychainAccess 대신 자체 구현

- PRD 권장안(AppAuth-iOS, KeychainAccess) 대신 외부 의존성을 추가하지 않고
  `ASWebAuthenticationSession` 기반 자체 PKCE와 `Security` 프레임워크 직접
  Keychain 구현을 택했습니다.
  - 이유: Linux에서 Tier 2를 검증할 수 없는 상태에서 SPM 네트워크 fetch와
    ObjC 의존성을 추가하면 macOS CI 실패 원인이 늘어납니다. M1의 무의존성
    원칙과도 일관됩니다.
  - PKCE는 RFC 7636 고정 벡터로, 인증 URL/form 인코딩/콜백 파싱은 순수
    로직 테스트로 검증했습니다. 실제 Google 계정 로그인은 미검증입니다.
- `ASWebAuthenticationSession(url:callbackURLScheme:)` 고전 이니셜라이저는
  iOS 17.4+에서 deprecated 경고가 날 수 있습니다. 새 API로 바꾸려면
  macOS CI 로그를 먼저 확인하세요.
- 로그인 취소는 세션 박스를 보관해 `session.cancel()`을 호출합니다.
  취소해도 저장된 기존 토큰은 건드리지 않습니다(연결 보존).

### Keychain 함정

- **App Group(`group.local.cloudvault`)과 Keychain Access Group은 다릅니다.**
  Access Group은 팀 ID 접두사가 붙은 값이라, 실제 개발자 팀이 정해지기 전에는
  `accessGroup: nil`(앱 기본 그룹)로 두고, Extension 공유 시점에 팀 ID 접두사
  값을 명시해야 합니다. entitlement에도 같은 값이 필요합니다.
- 접근성은 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`로 통일합니다.
  `WhenUnlocked`로 두면 잠금 상태 백그라운드 전송에서 토큰을 못 읽습니다.
- 빈 문자열 저장과 삭제(nil)를 구분합니다. `password2`가 빈 값인 보관함이
  있어 빈 문자열도 의미 있는 값입니다.
- 서명 없는 macOS CI에서는 Keychain 왕복 테스트가 entitlement 문제로
  실패할 수 있어, 실제 왕복은 테스트하지 않았습니다.

### DriveClient Mock 테스트 기법

- `URLProtocol` 목은 Linux에서 제한이 있어, 전송 계층을
  `DriveHTTPTransport` 프로토콜로 추상화하고 테스트에서는 요청을 기록하는
  목 전송을 주입합니다. 덕분에 Tier 1 테스트가 Linux/macOS 모두 돕니다.
- 오류 메시지에 토큰·fileId·응답 본문을 넣지 않습니다. Google 오류는
  reason 코드로만 분류하고, 전송 오류 원문은 버립니다.
- Resumable 업로드의 308 응답은 `Range: bytes=0-N` 헤더로 서버가 받은
  바이트를 알려줍니다. 재개 시 서버 오프셋부터 보내야 하며, 비최종 청크는
  256KiB 배수여야 합니다. 편의 메서드가 이 규칙을 어길 수 있는 극단
  케이스는 세션 API로 직접 제어하세요.
- `vaultIsEmpty`는 crypt 복호화를 하지 않고 원본 폴더 자식을 직접 조회합니다.
  복호화 불가능한 이름의 자식이 있어도 "비어 있지 않음"으로 판정하는
  테스트로 이 불변식을 고정했습니다. 휴지통 자식도 존재로 셉니다.

### Setup 상태 머신 분리

- 단계 전이·검증·마스킹·만료 평가는 VaultCore(Tier 1) 순수 로직으로 분리해
  Linux에서 테스트하고, SwiftUI 화면은 클로저 액션 주입만 받습니다.
  덕분에 실제 계정 없이 목으로 전체 흐름을 테스트할 수 있습니다.
- 로그인 취소 후 늦게 도착한 결과가 새 로그인을 건드리지 않게
  ViewModel에 세대(generation) 카운터를 뒀습니다.
- QR 스캔에는 `NSCameraUsageDescription`이 필요합니다(project.yml과
  Info.plist 양쪽에 추가). QR 페이로드는 복구 키트 텍스트 전체라
  평문 비밀번호가 들어갑니다. 2,000바이트 상한을 뒀고, 화면에 복구 키트
  본문을 렌더링하지 않습니다.

### 문서 정정: base32hex

- M1에서 확인한 대로 rclone `filename_encoding=base32`의 실제 알파벳은
  base32hex(`0-9a-v`)입니다. PRD·런북·체크리스트·AGENTS·메모리·README의
  "RFC 4648" 서술을 정정했습니다. 설정명 `base32` 자체는 바꾸지 않았습니다.

### 검증 한계 (M2)

- 실제 Google 계정 로그인, 실제 Drive API 호출, Keychain 왕복, QR 스캔은
  실계정/실기기 검증이 필요합니다. 체크리스트 1절에서는 토큰 만료 추적과
  빈 보관함 판정만 완료로 표시했습니다.
- Tier 2 코드는 Linux에서 `canImport` 가드로 Apple 전용 부분이 제외된
  순수 로직만 테스트됐습니다. SwiftUI/어댑터 컴파일은 macOS CI 몫입니다.
- SwiftFormat 버전 차이로 M1 파일 6개가 로컬 린트에서 걸려 빈 줄을
  보강했습니다. CI는 brew 최신 버전을 쓰므로 결과가 달라질 수 있습니다.

## M3 — 보관함 탐색기 & 즐겨찾기

### M2 푸시 재시도 결과

- M3 시작 시 M2 스냅샷 푸시를 1회 재시도했으나 승인 카드가 다시 만료되어
  원격에 반영되지 않았습니다(사용자 거부가 아님). 반복 재시도하지 않고
  M3를 로컬로 진행했으며, M3 완료 후 푸시 1회에 M2+M3 변경을 합본으로
  담는 방식으로 전환했습니다.

### 탐색기 코어 설계

- 정렬·분류·이름 검증·이동 충돌 계획·삭제 유예·네비게이션 히스토리·
  즐겨찾기 엔진을 VaultCore(Tier 1) 순수 로직으로 분리해 Linux 테스트로
  고정했습니다. SwiftUI 화면은 `BrowserViewModel` 상태만 렌더링합니다.
- 이름 비교는 NFC 정규화 + 대소문자 무시 키로 합니다. macOS/iOS 파일
  시스템과 Drive 양쪽에서 대소문자만 다른 이름이 충돌로 보일 수 있어
  보수적으로 중복 판정합니다.
- 이동 충돌은 절대 자동 덮어쓰지 않습니다. `keepBoth`는 `이름 (1).ext`
  규칙으로 계획 단계에서 이름을 예약하고, `merge`는 폴더만 병합하며
  파일 충돌은 이름 변경으로 떨어집니다. 실제 Drive 이동은 액션 클로저
  경계 뒤에 있어 목 데이터로 전체 흐름을 검증할 수 있습니다.
- 삭제 유예 중에는 항목을 화면에서만 숨기고 실제 삭제 액션은 만료
  시점에만 호출합니다. 시계(`BrowserClock`)를 주입해 5/10/20/30초
  Undo 타이머를 테스트에서 결정적으로 검증합니다.
- 즐겨찾기 항목 상태는 "색인 없음"과 "색인에 없음"을 구분합니다. 색인이
  아직 구축되지 않았을 때 항목을 누락으로 오판하면 안 됩니다.
- 즐겨찾기 JSON 영속은 원자적 파일 교체로 쓰고, ISO8601 날짜 인코딩이
  소수초를 버리므로 테스트 날짜는 정수 초로 고정해야 왕복 비교가
  안정적입니다.

### UI와 린트

- iPhone 4탭 / iPad `NavigationSplitView` 3컬럼, 브랜드 컬러 `#2C62D6`,
  파일 종류별 8종 틴트(PRD 값), 목록/아이콘 중·대·특대, 분류 헤더,
  다중 선택, 드래그 앤 드롭 이동, 키보드 단축키, 호버 미리보기
  (200~1000px 클램프)를 구현했습니다. 실제 썸네일은 M6에서 연결하므로
  폴더 2×2 타일은 현재 종류 아이콘으로 표시합니다.
- SwiftLint 타입 본문 길이 제한 때문에 ViewModel 작업과 셀/툴바 뷰를
  `+Operations`/`+Cells` 확장 파일로 분리했습니다. 다른 파일의 확장은
  `private(set)` 세터에 접근할 수 없어 해당 프로퍼티는 `internal(set)`로
  열었습니다.
- SwiftLint 실행에는 `LD_LIBRARY_PATH`에 Swift 툴체인 `usr/lib`를
  넣어야 `libsourcekitdInProc.so`를 찾습니다. SwiftFormat은
  `swiftformat_linux/swiftformat_linux` 바이너리를 씁니다(소스 폴더의
  Mach-O 바이너리는 Linux에서 실행 불가).

### 검증 한계 (M3)

- VaultCore 테스트와 린트, Tier 2 문법 파싱까지만 로컬 검증했습니다.
  SwiftUI 컴파일·실행, 실제 Drive 목록/이동/삭제, 대량 이동 작업,
  드래그 선택, 최근 다운로드 바로 열기는 미검증이라 체크리스트에
  표시하지 않았습니다. macOS CI 결과는 조회 수단이 없어 미확인입니다.

## M4 — 로컬 FTS5 검색 & Drive 휴지통

### 색인 기술 선택: GRDB 대신 SQLite C API 직접 래퍼

- GRDB.swift는 SPM 네트워크 페치를 요구하고 Tier 1 패키지에 큰 의존성
  그래프를 더합니다. File Provider Extension 메모리 예산(15~60MB)과
  Linux/macOS 양쪽 재현성(오프라인 빌드)을 우선해, 시스템 SQLite3를
  직접 쓰는 최소 C 래퍼(`CSQLite3` shim + `SQLiteDatabase`)를 택했습니다.
- shim은 `sqlite3.h` 전체를 포함하지 않고 실제로 호출하는 안정적인
  공개 C API 선언만 담습니다. 이유: 개발 VM에는 런타임
  `libsqlite3.so.0`만 있고 `libsqlite3-dev`(헤더+`libsqlite3.so`
  심볼릭 링크)가 없으며, `apt-get update`가 네트워크 문제로 장시간
  멈춰 설치할 수 없었습니다. 로컬에서는
  `/usr/lib/x86_64-linux-gnu/libsqlite3.so -> libsqlite3.so.0` 심볼릭
  링크를 만들어 링크했습니다. CI Linux 잡은 `libsqlite3-dev`를
  설치하고, Apple SDK는 `libsqlite3`를 내장하므로 양쪽 모두 링크됩니다.
  새 VM에서 재현할 때는 `libsqlite3-dev` 설치가 정석입니다.
- WAL 모드, `synchronous=NORMAL`, `busy_timeout=5000`, 페이지 캐시
  약 2MB(`cache_size=-2000`), `mmap_size=0`으로 Extension 메모리를
  아낍니다. 색인 파일은 App Group 컨테이너 전제이며 Drive에 올리지
  않습니다.
- FTS5 사용 가능 여부는 `sqlite3_compileoption_used('ENABLE_FTS5')`
  진단과 별개로, 실제 FTS5 가상 테이블 생성 성공 여부로 런타임
  판정합니다. 실패하면 `name_key LIKE` 부분 검색으로 자동 폴백하고
  `backend`가 `.likeFallback`으로 표시됩니다. 폴백 경로는
  `forceLikeFallback`으로 테스트합니다.

### 한글 부분 검색 실측과 바이그램 토큰화

- 실측(SQLite 3.45.1, `ENABLE_FTS5=1`): `unicode61`은 한글 단어를
  통째로 토큰화해 "한글문서보고서.pdf"에서 "문서"/"보고"를 찾지
  못하고, `trigram`은 3글자 미만 검색어("여행", "문서", "메모")를
  아예 찾지 못합니다. 접두 질의(`"문서"*`)도 중간 부분 문자열에는
  닿지 않습니다.
- 해결: 이름의 영숫자 런(run)을 1글자+2글자(바이그램) 토큰으로 풀어
  FTS5에 색인하고, 검색어도 같은 바이그램 AND 질의로 바꿉니다.
  "문서"는 바이그램 토큰 하나로, "한글문"은 "한글" AND "글문"으로
  찾습니다. 바이그램이 떨어져 있어 생기는 거짓 양성(예: `abxcde`가
  `abc` 질의에 걸림)은 Swift 후필터의 실제 부분 문자열 검사로
  제거합니다. 이름은 색인·검색 모두 NFC + 소문자로 정규화합니다.
- 대가: 색인 크기가 이름 길이의 약 2배 토큰으로 늘고, 랭킹은
  FTS5 `bm25` 대신 일치 오프셋→폴더 우선→이름순으로 단순화했습니다.
  수만 항목 규모에서는 문제없지만, 항목이 수십만으로 늘면 재검토가
  필요합니다.
- SwiftFormat이 다중 조건 `if`의 `{`를 다음 줄로 내리면 SwiftLint
  `opening_brace`와 충돌합니다. 조건을 변수로 분리하거나 중첩
  `if let`으로 바꿔 회피했습니다. 액터 타입 본문 길이 제한 때문에
  검색/저장 내부도 `NameIndex+Search`/`+Storage` 확장으로 분리했습니다.

### 최근 검색어

- 별도 JSON 문서로 저장하고 `excludedFromBackup` 플래그를 문서에
  명시합니다. 실제 파일 리소스 값(`isExcludedFromBackup`) 적용은
  Apple 어댑터가 맡아야 하며 아직 연결되지 않았습니다.
- 끄면 저장된 검색어를 즉시 지우고, 켜진 동안만 기록합니다.
  200자 초과는 잘라서 저장합니다.

### 휴지통 정책

- Drive API: `trashedTime`/`explicitlyTrashed` 필드 추가,
  `files.list?q=trashed = true`(삭제 시각 최신순),
  `POST files/emptyTrash`로 비우기.
- 최대 20,000항목까지 표시하고 초과 시 `isTruncated`로 명시합니다.
  원래 경로는 휴지통 목록 안의 조상 체인과 보관함 루트까지만
  해석합니다(조상마다 메타데이터 API를 부르면 호출이 폭주하므로,
  그 밖은 "원래 위치 알 수 없음"). 깊이 60단계를 넘는 항목은
  목록에 보이지만 복원을 막습니다.
- 복원 충돌은 NFC+대소문자 무시 이름 비교로 검사하고 자동
  덮어쓰기는 절대 하지 않습니다. 기본은 충돌 항목 건너뛰기,
  선택 시 `이름 (1).ext`로 바꿔 둘 다 유지합니다.
- 복호화 실패 항목은 암호화 이름을 노출하지 않고 "복호화할 수 없는
  항목"으로 표시합니다. 영구 삭제/비우기는 가능하고, 복원은 암호화
  이름 동등성으로 충돌을 검사해 허용합니다(다른 비밀번호 보관함
  항목일 수 있어 UI 경고 대상).
- 최근 삭제/복원 마커는 24시간 표시 기간으로 구현했습니다.
  데스크톱의 정확한 표시 기간은 미확인입니다.

### 검증 한계 (M4)

- VaultCore 47개, DriveClient 19개, VaultCrypto 18개(1개 스킵)
  테스트와 SwiftFormat/SwiftLint, YAML, Extension 가드레일,
  Tier 2 `dump-package`까지 로컬 검증했습니다. FTS5 백엔드
  (`backend == .fts5`, SQLite 3.45.1)와 한글 부분 검색은 실제
  테스트로 확인했습니다.
- SwiftUI 컴파일·실행, 실제 Drive 휴지통 호출, App Group 파일 배치,
  백업 제외 리소스 값 적용은 미검증입니다. macOS CI 결과는 조회
  수단이 없어 미확인입니다. 앱 진입점의 실계정 색인/휴지통 연결은
  어댑터가 `SearchActions.live`/`TrashActions.live`를 주입할 때
  완성되며, 현재 앱은 목 데이터로 동작합니다.

## M5 — 통합 전송 매니저

### 엔진 설계 결정

- 전송 엔진은 `TransferEngine` 액터 하나가 큐 전체를 소유하고,
  실제 전송은 `TransferExecuting` 프로토콜 뒤로 분리했습니다.
  엔진은 상태 전이·동시성·재시도만 책임지고, 암호화/Drive
  파이프라인(`VaultTransferExecutor`)은 실행기 구현입니다.
  덕분에 목 실행기로 상태 머신을 Linux에서 전부 테스트할 수
  있습니다.
- 배치 상태는 저장하지 않고 항목 상태에서 파생합니다. 저장하면
  항목과 배치 상태가 어긋나는 버그가 생기기 쉽습니다.
  `asking`(충돌 확인 대기) 항목이 있는 배치는 해결 전까지
  배치 전체 스케줄을 멈춥니다. 사용자가 충돌을 확인하는 동안
  같은 폴더에 다른 파일이 먼저 올라가면 이름 충돌 판정이
  달라질 수 있기 때문입니다.
- 실패 분류는 `TransferFailure`로 통일했습니다. 오프라인과
  할당량(403/429)은 횟수 제한 없이 백오프 재시도하고,
  `maxAttempts`는 일반 재시도 가능 오류에만 적용합니다.
  할당량 대기는 서버 `Retry-After`를 백오프보다 우선 존중합니다.
  재시도 대기 중에는 동시 실행 슬롯을 유지하므로, 할당량
  대기가 길어지면 다른 전송이 밀릴 수 있습니다.
- 일시정지/취소는 실행 중 Task 취소로 전파하되, 항목 상태는
  `paused`/`cancelled`로 남기고 `CancellationError`를 실패로
  기록하지 않습니다. 전체 일시정지를 풀 때는 전체 일시정지로
  멈춘 항목만 되살리고 개별 일시정지는 유지합니다.
- 큐 영속화는 App Group 전제 JSON 문서(`JSONTransferQueueStore`,
  원자적 쓰기)입니다. 진행률 저장은 1초 스로틀이고 상태 변경은
  즉시 저장합니다. 복원 시 `running`이던 항목은 `waiting`으로
  되돌려 재개 가능하게 하고 `asking`/`paused`는 유지합니다.
  Drive에는 올리지 않습니다.

### 암호화 파이프라인과 재개

- 업로드는 64KiB 평문 청크를 암호화한 뒤, Drive Resumable
  요구사항대로 256KiB 단위(마지막 청크 제외)로 모아 씁니다.
  암호 청크가 65,552바이트라 단위와 맞지 않으므로 바이트
  버퍼 누적이 필요합니다. 이때 `Data.removeFirst` 후
  `startIndex != 0`인 상태에서 `subdata(in: 0..<…)`를 부르면
  트랩합니다. `prefix`/`dropFirst`로 잘라 새 `Data`를 만드는
  쪽이 안전합니다(1MiB 업로드 테스트가 이 버그를 잡았습니다).
- 업로드 재개는 64KiB 블록 경계 + 기존 헤더(논스)가 있어야
  같은 암호문을 이어 쓸 수 있습니다. 이를 위해
  `VaultStreamEncryptor(keys:existingHeader:startingBlockIndex:)`
  와 `VaultStreamDecryptor(keys:header:startingBlockIndex:)`를
  공개했습니다. 다만 실행기는 아직 재개 헤더를 항목에 저장하지
  않아 재시도 시 처음부터 올립니다. 헤더를 큐 문서에 저장하면
  이어 올리기가 가능해집니다(헤더는 비밀이 아닙니다).
- 다운로드 재개는 임의 오프셋을 허용합니다. 블록 경계로 내려
  읽어 복호화한 뒤 앞부분을 버립니다. 실행기는 로컬 파일
  크기를 확인한 뒤 `transferredBytes`부터 이어받습니다.
- 308 응답으로 서버가 덜 받았다고 하면 `DriveResumableChunkSink`
  가 수신 지점부터 다시 보냅니다. 세션 주소는 자격 증명
  역할을 하므로 로그·큐 문서에 저장하지 않습니다.
- 속도 제한은 방향별 토큰 버킷(`TransferRateLimitGate`)이고
  버스트는 1초분까지 허용합니다. MB/s 변환은 1MB=1024×1024
  바이트 기준입니다. ETA는 지수 이동평균(알파 0.2)으로
  스무딩합니다.

### 비교와 충돌 정책

- `cryptcheck` 동등 비교: 크기 다름→다름, 양쪽 MD5 다름→다름,
  MD5 같음→동일, MD5 없고 수정일만 다름→`dateOnly`.
  날짜만 다른 파일 정책은 묻기/내용 비교/같은 파일로 보기
  세 가지이며, 내용 비교인데 MD5가 없으면 묻기로 떨어집니다.
- 충돌 정책 기본값은 묻기(`asking`)입니다. 자동 덮어쓰기는
  기본으로 하지 않고, 둘 다 유지는 탐색기와 같은
  `이름 (1).ext` 규칙(`MoveConflictPlanner.uniqueName`)을
  재사용합니다. 상대경로 매칭은 NFC+대소문자 무시 키 기준이라
  NFD 이름도 같은 파일로 매칭됩니다.
- 폴더 업로드는 트리를 평탄화하되 빈 폴더 항목을 유지해
  대상에 빈 폴더도 만듭니다.

### Apple 어댑터 가드 설계

- `BGProcessingTask`/`ActivityKit` 코드는
  `#if canImport(...) && os(iOS)`로 격리했습니다. 두 프레임워크는
  macOS에서 사용 불가하거나 제한적이라 `canImport`만으로는
  macOS 빌드가 깨질 수 있습니다. 그 외 플랫폼에서는 팩토리가
  Noop 어댑터로 떨어집니다.
- `BGTask`는 Sendable이 아니어서 `@preconcurrency import`와
  잠금 박스로 감쌌습니다. 만료 핸들러는 내부 Task를 취소합니다.
- Live Activity 상태는 순수 모델(`TransferLiveActivityState`)과
  ActivityKit 래퍼 `ContentState`(원시 타입만, Codable+Hashable)를
  분리했습니다. 잠금 화면 표시에는 Widget Extension 타깃이
  추가로 필요하며 아직 없습니다. 그래서 체크리스트의
  BG/Live Activity 항목은 표시하지 않았습니다.
- `project.yml`에는 앱 타깃에만 `UIBackgroundModes: [processing]`,
  `BGTaskSchedulerPermittedIdentifiers`, `NSSupportsLiveActivities`
  를 추가했습니다. Extension 가드레일은 그대로입니다.

### 검증 한계 (M5)

- `./scripts/verify-env.sh` 전체 통과: VaultCore 90개(신규 43개),
  VaultCrypto 21개(1개 스킵), DriveClient 19개. 어댑터 순수
  로직 테스트 6개, SwiftFormat/SwiftLint 위반 0건(112파일),
  YAML·Extension 가드레일, Tier 2 `dump-package` 통과.
- SwiftUI 뷰와 ActivityKit/BackgroundTasks 가드 내부 코드는
  Linux에서 타입체크되지 않았습니다. 실제 Drive 전송, 백그라운드
  연장, Live Activity 표시는 실기기·macOS CI 확인이 필요합니다.
  앱은 아직 목 엔진으로 동작하며, 실연동은 어댑터가 실제
  `TransferEngine`+`VaultTransferExecutor`를 주입할 때 완성됩니다.
- 원격 푸시는 M2~M5 합본으로 1회 시도합니다. 승인 만료 시
  원격은 M1 상태로 남고 로컬 커밋·태그만 유지됩니다.

## M6 — 썸네일 엔진 & 인앱 미디어 스트리밍 플레이어

### 코어/어댑터 분리 원칙

- 썸네일 LRU·우선순위 큐·백오프·음성 캐시, 동영상 1MB 블록
  플래너/LRU, 루프백 토큰·HTTP Range 파서, 이어보기·갤러리·
  재생 캐시 정책은 전부 VaultCore(Tier 1) 순수 로직으로 두고
  Linux 테스트로 고정했습니다. ImageIO/AVFoundation/Network/
  SwiftUI/AVKit/PDFKit/QuickLook 코드는 VaultMedia·VaultUI
  (Tier 2)에 `canImport` 가드로 격리해, 가드 밖 순수 부분은
  Linux에서도 컴파일·테스트됩니다(VaultMedia 25개 통과).
- VLCKit과 Nuke는 의존성으로 추가하지 않았습니다. VLCKit은
  LGPL 동적 프레임워크 배포 결정이 필요하고, 지금은
  `VLCPlaybackEngine` 프로토콜 경계와 확장자 라우터
  (mkv/avi/wmv/flv/webm → 폴백)만 두었습니다. 폴백 엔진이
  없으면 한국어 오류로 안내합니다. Extension 가드레일
  (VLCKit/librclone/VaultMedia 미링크)은 그대로입니다.
- 데이터 공급은 `MediaDataProvider`(평문 크기 + 평문 Range
  읽기) 프로토콜로 추상화했습니다. 실연동은 Drive Range
  다운로드 + `VaultCrypt.cipherRange`/`decryptRange` 조합으로
  앱 어댑터가 채웁니다. VaultMedia에 DriveClient 의존성을
  넣지 않은 이유입니다.

### 썸네일·블록 캐시 규칙

- 렌디션 64/256/512/1024px, 캐시 상한 1/2/4/8GB(기본 2GB,
  GB=1024³바이트). 삽입 시 큰 미리보기(1024)가 전체 상한의
  50%를 넘으면 그쪽부터, 이후 전체를 상한 90%까지 LRU
  정리합니다. 단독 항목이 90% 상한을 넘으면 넣자마자 자기
  자신이 축출될 수 있습니다.
- 우선순위는 wantNow > normal > prefill > demoted, 같은
  우선순위는 FIFO입니다. 중복 등록은 우선순위만 승격하고
  시도 횟수·최초 등록 시각을 유지합니다. demote/cancel은
  항목의 전 렌디션에 적용됩니다.
- 403/429 백오프는 지수(기본 2초, 상한 300초)에
  `Retry-After`가 더 길면 그쪽을 씁니다. 실패한 썸네일은
  음성 캐시(기본 TTL 1시간)로 재시도를 억제합니다.
- 이미지 제한 48MB/100MP는 경계값(정확히 같으면 허용)을
  테스트로 고정했고, 차원을 모르면 바이트 초과를 먼저
  판정합니다.
- 동영상 블록은 1MB 단위, 초기 HEAD 2 + TAIL 1, 재생
  지점 span ±2, 캐시 상한 64MB입니다. 보호 블록(HEAD/TAIL)은
  축출에서 마지막까지 남고, 그래도 초과하면 오래된 보호
  블록부터 축출합니다.
- 폴더 2×2 미리보기는 `FolderPreviewSelector`(직속 자식 중
  이미지/동영상, 자연 정렬, 최대 4개)로 통일했습니다. 실제
  썸네일 이미지 연결은 아직이라 타일은 종류 아이콘을
  표시합니다.

### 스트리밍 보안 설계

- 1차 경로는 소켓을 열지 않는 `AVAssetResourceLoaderDelegate`
  (`cloudvault-stream://` 커스텀 스킴)입니다. 델리게이트는
  약하게 참조되므로 팩토리가 자산과 함께 반환하고, 호출자가
  재생 종료까지 강하게 붙잡아야 합니다.
- 2차 루프백 프록시는 127.0.0.1 임의 포트에만 바인딩하고
  세션별 256-bit 토큰(64자 hex, 상수시간 비교)을
  `/stream/<token>/<파일명>` 경로로 검증합니다. 항목 ID는
  URL에 넣지 않고 서버 레지스트리(파일명→항목)로 조회하므로,
  같은 파일명 재발급 시 최신 항목으로 교체됩니다(단일 재생
  전제). `rebind()`/`stop()` 시 레지스트리를 비우므로
  포그라운드 복귀 후에는 URL을 다시 발급해야 합니다(포트도
  바뀜, 토큰은 유지). 오류 응답 본문에 경로·토큰을 넣지
  않습니다.
- 코어 `HTTPRangeParser`는 만족 불가 구간도 `nil`로 뭉개
  416을 구분할 수 없어, 서버는 416 구분이 되는 로컬 파서를
  씁니다. 다중 구간 Range는 전체 응답으로 유도합니다.

### 재생 상태

- 이어보기는 5초 미만 또는 끝에서 10초 이내면 기록을
  지웁니다. 길이를 모르는 상태(목 플레이어)에서는 저장하지
  않습니다. 길이 0으로 저장하면 기존 기록이 삭제되기
  때문입니다.
- 재생 캐시 정책은 만료(1시간/1일/7일) 먼저, 그다음 용량
  (5/10/20/50GB/무제한) 초과분을 LRU로 축출합니다. 설정
  화면은 있으나 실제 캐시 저장소·위치/여유공간 표시는
  콜백 경계라 체크리스트에 표시하지 않았습니다.
- 앱 `UIBackgroundModes`에 `audio`를 추가했습니다(백그라운드
  오디오). 탐색기에서 파일을 탭하면 미디어 뷰어가 열립니다.

### 검증 한계 (M6)

- `./scripts/verify-env.sh` 전체 통과(VaultCore 114개 포함),
  VaultMedia 25개, SwiftFormat/SwiftLint 위반 0건(135파일),
  YAML·Extension 가드레일, Tier 2 `dump-package` 통과.
  MediaViewModel 테스트 15개는 VaultUI가 Linux에서 SwiftUI
  모듈 부재로 빌드되지 않아 임시 하네스로 실행해 통과를
  확인했습니다. Linux Swift 6.0.3은 @Observable 프로퍼티를
  `nonisolated init`에서 초기화하는 기존 패턴을 거부하므로,
  macOS CI Swift에서 이 패턴이 통과하는지 확인이 필요합니다.
- ImageIO/AVFoundation/Network/SwiftUI/AVKit/PDFKit/QuickLook
  가드 코드는 구문 검사까지만 했고 타입 검사·실행은
  미검증입니다. 특히 NWListener의 127.0.0.1 바인딩, 리소스
  로더 재생/취소 타이밍, 갤러리 제스처 충돌은 macOS CI와
  실기기 확인이 필요합니다. 루프백 실소켓 통합 테스트는
  없습니다.
- 체크리스트 6절은 5개만 표시했습니다. 동영상 썸네일
  실추출, VLCKit 폴백 엔진, 재생 캐시 실저장소는 미완이라
  표시하지 않았습니다.
- 원격 푸시는 M2~M6 합본으로 1회 시도합니다. 승인 만료 시
  원격은 M1 상태로 남고 로컬 커밋·태그만 유지됩니다.

## M7 — 압축 해제 · 무결성 검증

### 의존성 선택: 외부 패키지 없이 순수 Swift 자체 구현

- ZIPFoundation/PLzmaSDK/UnrarKit/SWCompression을 추가하지
  않았습니다. 오프라인 재현성, Extension 메모리 예산, 라이선스
  (Unrar는 재배포 제약) 때문입니다. 대신 ZIP(store/deflate),
  TAR(ustar/pax/GNU longname), GZIP을 순수 Swift로 구현하고
  DEFLATE inflate도 자체 구현했습니다. 7z/RAR/BZ2/XZ는 탐지 후
  한국어 `unsupportedFormat` 오류와 `ArchiveEngineProviding`
  프로토콜 경계만 둡니다. 체크리스트 포맷 항목은 그래서
  표시하지 않았습니다.
- ZIP 암호화(ZipCrypto/AES)는 복호화 미지원입니다. 비밀번호를
  받는 API 자체를 두지 않아 평문 노출 경로가 없고, 암호화
  항목은 `passwordRequired` 오류로 안내합니다. 비밀번호 금고
  (최대 50개/라벨 60자/암호 500자, 자동 순차 시도)는
  `SecretStoring` 경계 뒤에 있어 Keychain 어댑터와 연결됩니다.
- 분할 압축은 세트 탐지·누락 보고까지만 하고 파트 결합
  추출은 미지원입니다. 전체를 메모리 `Data`로 다루므로
  기본 상한 128MiB, 대용량 스트리밍은 후속 과제입니다.

### 파일명 인코딩 함정

- Linux Foundation은 CP949뿐 아니라 ShiftJIS도
  `String(bytes:encoding:)`로 디코딩하지 못합니다(nil 반환,
  실측). iOS/Linux 동작 일치를 위해 CP949/CP932 매핑
  테이블을 Python 표준 코덱으로 생성해 델타 인코딩→DEFLATE→
  base64로 소스에 내장하고(각 약 15~18KB), 첫 사용 시 자체
  Inflate로 풉니다. 출처는 소스 주석에 명시했습니다.
- `auto`는 UTF-8 플래그→UTF-8 유효성→CP949/ShiftJIS
  휴리스틱 점수(한글 음절/가나 가중, 반각 가타카나 감점)
  순입니다. 한자 위주 파일명은 오판할 수 있어 명시 선택으로
  우회합니다.

### 안전 규칙

- 추출은 쓰기 전 전 항목 검증(Zip Slip, 심링크/하드링크,
  암호화, 중복·기존 충돌) 후에만 시작해 부분 쓰기가
  없습니다. 대상 폴더 내 기존 심링크 컴포넌트 경유 탈출도
  차단하고 덮어쓰기는 기본 금지입니다.
- 코어 플래너가 NFC+대소문자 충돌 쌍, 압축 폭탄(전개
  상한·비율), 여유 공간, 폴더 감싸기를 사전 검사합니다.
  원본 휴지통 이동은 업로드 확인 100%일 때만 허용하고
  그 외(NaN 포함)는 원본을 유지합니다.

### 무결성 검증

- 비교할 사본이 없어 블록 인증 태그가 풀리는지로 판정합니다(#37).
  `size`는 크기만, `quick`은 헤더와 처음·마지막 블록, `full`은
  모든 블록을 봅니다. 내보내기에 fileId를 넣지 않습니다.
- rclone crypt는 전체 길이를 따로 저장하지 않아, 블록 경계에
  딱 맞게 잘린 파일은 어느 수준으로도 찾지 못합니다.

### 검증 한계 (M7)

- `./scripts/verify-env.sh` 전체 통과(VaultCore 147개,
  VaultArchive 25개 별도 실행), SwiftLint `--strict` 위반
  0건(146파일), 변경 파일 SwiftFormat 통과, YAML·Extension
  가드레일, Tier 2 `dump-package` 통과. UI 뷰모델 테스트
  12개는 임시 하네스로 Linux 실행 통과를 확인했습니다.
- SwiftFormat 전체 실행 시 기존 M6 파일 5개에 빈 줄 1개씩
  추가되는 차이가 있어 해당 파일은 원복했습니다. 포맷 검사는
  변경 파일 범위로 확인했습니다.
- SwiftLint blanket disable은 파일 끝 `swiftlint:enable`이
  필요하고, `file_length`는 enable하면 그 지점에서 다시
  위반이 됩니다. SwiftFormat의 다중행 괄호 규칙과
  SwiftLint `opening_brace`가 충돌하는 파일은 해당 규칙만
  파일 단위로 끕니다.
- macOS/iOS 컴파일, 실제 Drive 연동, 실기기 동작은
  미검증입니다. 원격 푸시는 M2~M7 합본으로 1회 시도합니다.

## M8 — Extension · 안전장치 · 최종 QA

### 푸시 상태

- M2~M7 합본 푸시(140개 파일)를 아침에 다시 시도했으나 승인
  카드가 만료되어 원격은 여전히 M1 커밋 `917cdf6`입니다.
  승인 만료 후에는 반복 재시도하지 않는 규칙에 따라, M8 완료
  후 최종 합본 푸시는 사용자 승인이 있을 때 한 번 시도합니다.
- 로컬 마일스톤 커밋과 태그(m0~m8-complete)는 전부 보존되어
  있어 승인 한 번으로 누적 변경이 한 커밋으로 올라갑니다.
  원격 태그는 커넥터에 생성 도구가 없어 사용자가 직접 만들어야
  합니다.

### 코어/Extension 분리

- 안전장치 로직은 전부 VaultCore 순수 로직으로 두고 Linux
  테스트로 고정했습니다: 백업 스냅샷(최대 14개·총 50MB·개별
  20MB·여유 32MB 가드, SHA-256 매니페스트, 양호 백업 최소
  3개 보호 prune, 색인/캐시/썸네일 제외), 진단 마스킹(비밀값·
  Bearer·key=value·이메일·Drive fileId·base32hex 암호명),
  구독 알림(overQuota > ended > endingSoon 7일 > quotaShrunk,
  snooze와 다음 날 09:00 재알림), 앱 잠금 상태 머신(즉시/1/5/
  15분), Share 업로드 큐(App Group 스테이징, NFC 정규화),
  File Provider 식별자/제공자 경계(페이지 200, 메모리 다운로드
  상한 8MB).
- SHA-256은 VaultCrypto 내부 구현에 `SHA256Digest` 공개
  래퍼를 추가해 재사용했습니다. 새 암호 프리미티브를 또 만들지
  않는 것이 원칙입니다.
- File Provider/Share Extension은 Tier 1만 링크합니다.
  제공자 팩토리가 `nil`인 인증 전 상태에서는
  `notAuthenticated`로 거절하므로, 실연동 시 팩토리에
  `VaultFileProviding` 구현체를 연결해야 파일 앱에서 동작합니다.
  폴더 생성 연산이 코어 경계에 없어 `createItem` 폴더는 한국어
  오류로 거절하고, working set은 루트 목록으로 근사합니다.
- Share 큐 경계가 `Data` 단위라 항목당 64MB 가드를 뒀습니다.
  대용량은 파일 복사 기반 큐로 확장해야 합니다.

### 린트 함정 (M8에서 재확인)

- SwiftFormat `wrapMultilineStatementBraces`와 SwiftLint
  `opening_brace`가 충돌하는 파일은 파일 첫 줄에
  `swiftlint:disable opening_brace`, 파일 끝에
  `swiftlint:enable opening_brace`를 쌍으로 넣어야
  `blanket_disable_command`를 피합니다.
- 타입/함수 본문 길이 위반은 비활성화보다 파일 분리
  (`+Settings`, `+Staging`, `+Mutations` 확장 파일)와 헬퍼
  추출로 해결했습니다. 확장 파일로 옮긴 멤버는 `private`를
  풀어야 같은 모듈에서 접근됩니다.
- 이 VM에는 `libsqlite3.so` 링커 심링크가 없어 VaultCore
  테스트에 `LIBRARY_PATH=/tmp/cv-libs`(so.0 심링크) 우회가
  필요합니다. `LD_LIBRARY_PATH`만으로는 링크가 안 됩니다.
  CI는 `libsqlite3-dev`를 설치하므로 해당 없습니다.
- SwiftLint Linux 바이너리는
  `LD_LIBRARY_PATH=<swift toolchain>/usr/lib`가 있어야
  SourceKit을 찾습니다.

### 검증 한계 (M8)

- `./scripts/verify-env.sh` 전체 통과: VaultCrypto 21개
  (1개 스킵), DriveClient 19개, VaultCore 168개(신규 안전
  코어 21개 포함). VaultAppleAdapters Linux 빌드 성공,
  Tier 2 패키지 7개 `dump-package` 통과, 변경 파일
  SwiftFormat·SwiftLint `--strict` 위반 0건, `project.yml`
  YAML과 Extension 가드레일(Tier 1만 링크) 확인.
- macOS/iOS 컴파일, File Provider·Share 실동작, Face ID,
  Privacy Blur, Live Activity는 실기기/macOS CI 검증이
  필요합니다. 원격 푸시가 승인되어야 CI가 돕니다.

## 전체 회고 (M0~M8)

### 잘된 선택

- **무의존성 순수 Swift 코어**: 암호·압축·색인·전송까지 외부
  패키지 없이 구현해 Linux/macOS 재현성과 Extension 메모리
  예산을 지켰습니다. 대신 7z/RAR/VLCKit 같은 큰 포맷·코덱은
  경계만 두고 미완으로 남겼습니다.
- **오라클·실측 우선**: rclone CLI 양방향 대조로 base32hex와
  EME 변형을 잡았고, FTS5 토크나이저와 CP949 디코딩 불가도
  실측으로 확인해 설계를 바꿨습니다. 문서 서술을 믿지 말고
  실제 바이너리/런타임으로 검증하는 것이 이 프로젝트의
  핵심 노하우입니다.
- **코어/어댑터 분리**: 상태 머신과 정책은 Tier 1 순수
  로직으로 테스트하고, Apple 프레임워크는 Tier 2 경계 뒤에
  격리해 Linux에서 대부분을 검증할 수 있었습니다.

### 남은 결정·제공 사항 (사용자 몫)

1. **GitHub 푸시 승인**: M2~M8 합본 푸시 승인 카드 승인.
   이후 macOS CI 결과 확인과 실패 수정이 최우선입니다.
2. **원격 태그**: m0~m8-complete를 GitHub에서 직접 생성.
3. **복구 키트 원본 샘플**: 데스크톱 `CloudVault-복구키트.txt`
   실제 파일(민감정보 마스킹본 가능)로 형식 양방향 대조.
4. **OAuth 실제 Client ID**와 reversed client ID 주입,
   번들 ID·코드 서명·App Group 실계정 설정.
5. **실계정 검증**: Google 로그인/Drive, 구독 용량.
6. ~~VLCKit 도입 여부~~: 2026-12-16 도입(아래 "VLCKit 재생" 참고).
7. **7z/RAR 해제**: 라이브러리 도입과 Unrar 라이선스 검토.

---

## CI 실패 분석과 수정 (2026-12-13, M8 이후)

### 확인된 실패 원인 (공개 로그)

- 실행 #6(`bd4d182`, M2~M8): Linux/macOS 두 잡 모두
  "The job was not started because recent account payments have failed or your
  spending limit needs to be increased"로 **시작조차 못 했습니다.** 코드 오류가
  아니라 비공개 저장소의 Actions 결제/지출 한도 문제였습니다. 저장소를 공개로
  전환해 이후 CI는 무료로 돕니다.
- 실행 #4(M0)·#5(M1): Linux 잡은 성공, macOS 잡은 **Extension Guardrail Check
  단계에서 exit 1**로 실패해 iOS 빌드 자체가 실행되지 않았습니다. 원인은 macOS
  러너 기본 `python3`에 PyYAML이 없어 `import yaml`이 실패한 것으로 추정됩니다
  (워크플로에 설치 단계가 없었고 Extension 의존성 자체는 정상).
- 즉 M0~M8 동안 macOS iOS 빌드는 한 번도 검증된 적이 없습니다. 공개 전환 후
  첫 푸시에서 처음으로 실제 iOS 빌드가 검증됩니다.

### 수정 내역

- 가드레일 검사를 PyYAML 없이 표준 라이브러리만으로 `project.yml`의 Extension
  의존성을 파싱하도록 교체했습니다. 로컬에서 정상 케이스 통과와 VLCKit 합성
  케이스 실패(exit 1)를 모두 확인했습니다.
- `brew install`은 이미 설치된 도구를 건너뛰도록 바꿨습니다(느리고 네트워크에
  따라 실패 가능). 잡별 `timeout-minutes`(Linux 30/macOS 60)와
  `concurrency` 취소도 추가했습니다.
- `scripts/verify-env.sh` macOS 경로: 시뮬레이터 이름을 `iPhone 16 Pro`로
  고정하지 않고 `xcrun simctl`로 사용 가능한 iPhone을 동적으로 고릅니다
  (`XCODE_DESTINATION` 지정 시 우선). `CODE_SIGNING_ALLOWED=NO`도 명시했습니다.
- SwiftFormat 0.64.8 기준 8개 파일에 빈 줄 누락이 있어 포맷을 적용했습니다.
  이 상태로는 macOS CI의 `swiftformat --lint .`가 실패했을 것입니다.
  SwiftLint 0.65.1 `--strict`는 163개 파일 위반 0건입니다. 단, brew 최신
  버전과 로컬 버전이 다르면 린트 결과가 달라질 수 있습니다(버전 드리프트 주의).

### 로컬 최대 검증 결과 (2026-12-13)

- `./scripts/verify-env.sh` 전체 통과(약 2분 10초).
- Tier 1: VaultCrypto 21개, DriveClient 19개, VaultCore 168개 통과.
- Tier 2 중 Linux 가능분: VaultAppleAdapters 39개, VaultArchive 25개,
  VaultMedia 25개 통과. 단, 이 VM에는 `libsqlite3-dev` 심링크가 없어
  `LIBRARY_PATH`에 `libsqlite3.so` 심링크를 만들어 우회했습니다
  (CI Linux 잡은 `libsqlite3-dev`를 설치하므로 문제없음).
- VaultUI는 SwiftUI가 없어 Linux 빌드 불가. 대신 전체 Swift 파일 163개를
  `swiftc -parse`로 구문 검사해 실패 0건을 확인했습니다(타입 검사는 아님).
- rclone 오라클: 이 VM에 rclone이 없어 원래 스킵됐습니다. 공식 정적 바이너리
  **rclone v1.76.1**(최초 대조 때의 v1.60.1보다 최신)을 받아 오라클 테스트를
  실제로 실행해 양방향 대조 통과를 확인했습니다.
- 공개 전환 전 비밀값 스캔: 추적 파일 196개와 전체 Git 히스토리에서 실제
  토큰/비밀번호/client secret/개인정보가 없음을 확인했습니다. 검출된 것은
  전부 더미 테스트 값, `example.com`, placeholder Client ID뿐입니다.

---

## CI 복구 노하우 (실행 #6~#41)

실행 **#41(커밋 `58011f8`)에서 Linux·macOS 잡이 처음으로 전체 성공**했습니다.
그 전까지 macOS iOS 빌드는 한 번도 통과한 적이 없었고, 실패 원인은 코드
오류만이 아니라 결제·권한·로그 접근 같은 환경 문제가 겹쳐 있었습니다.
아래는 재발 시 그대로 따라 할 수 있는 체크리스트입니다.

### 결제/지출 한도 차단

- [ ] 잡이 시작조차 못 하고 "The job was not started because recent account
  payments have failed or your spending limit needs to be increased"가 뜨면
  코드 오류가 아닙니다(실행 #6). 비공개 저장소의 Actions 결제/지출 한도
  문제이므로, 코드를 고치며 재실행하지 말고 결제 상태부터 확인합니다.
- [ ] 개발 중에는 저장소를 **공개로 전환**하면 Actions가 무료로 돌아 이
  차단이 해소됩니다. 단, 공개 전환 전에 비밀값 스캔(추적 파일 + 전체 Git
  히스토리)을 먼저 끝내야 합니다.
- [ ] 계정 자체에 billing lock이 걸린 경우에는 공개 전환으로도 풀리지
  않을 수 있습니다. 그때는 GitHub Billing 설정에서 결제 수단/한도를
  직접 해결해야 합니다.

### macOS 가드레일과 PyYAML

- [ ] macOS 러너 기본 `python3`에는 PyYAML이 없어, 가드레일 스크립트의
  `import yaml`이 실패해 iOS 빌드 단계에 도달하지 못할 수 있습니다.
  스크립트는 가능하면 표준 라이브러리만으로 파싱하게 만듭니다.
- [ ] pip로 설치해야 한다면 PEP 668(externally-managed-environment) 때문에
  `pip install pyyaml`만으로는 거부됩니다. 러너에서는
  `pip install --break-system-packages pyyaml`처럼
  `--break-system-packages`를 붙여야 합니다.

### Muse GitHub 앱의 workflows 권한 부재

- [ ] Muse GitHub 앱에는 `workflows` 권한이 없어 `.github/workflows/`
  파일 푸시가 `403 Resource not accessible by integration`으로 거부됩니다.
  이 권한은 사용자도 추가로 부여할 수 없습니다(metadata 읽기와
  code·issues·pull requests 읽기/쓰기뿐).
- [ ] 그래서 워크플로 파일은 사용자가 GitHub 웹에서 직접 편집해야 합니다.
  안내할 때는 삽입 위치와 최종 형태를 한 번에 정확히 제시합니다.
- [ ] 단계(step)를 삽입할 때 기존 단계의 `name:`/`run:` 쌍 사이에 끼워
  넣으면 YAML 구조가 깨져 "Invalid workflow file"이 됩니다. 새 단계는
  기존 단계 블록이 끝난 뒤, 다음 `- name:`과 같은 들여쓰기로 통째로
  넣어야 합니다.

### 로그를 볼 수 없을 때: 어노테이션으로 드러내기

- [ ] CI 로그를 로그인 없이/커넥터로 볼 수 없으면, `scripts/verify-env.sh`가
  `xcodebuild` 출력의 `error:`/`note:`/`tail:` 줄을 골라
  `::error::` 워크플로 명령으로 재출력하게 합니다. 어노테이션은 공개 API
  `check-runs/{id}/annotations`로 조회할 수 있어 로그 없이도 실패 원인을
  읽을 수 있습니다.
- [ ] 단계마다 `::notice::`로 진행 표시를 남기고 단계별 타임아웃(예: 코어
  테스트 각 10분, `xcodebuild` 15분)을 걸면, 잡이 멈춰도 마지막 notice
  위치로 어디서 멈췄는지 드러납니다. 타임아웃 없이 오래 도는 잡은
  "진행 중"인지 "멈춤"인지 구분할 수 없습니다.

### FileProvider 프로토콜 함정

- [ ] Extension 클래스는 `NSObject`를 상속해야 합니다. 빠뜨리면 프로토콜
  적합성 오류가 납니다.
- [ ] 프로토콜 메서드에는 `override`를 붙이지 않습니다(상위 클래스 메서드가
  아님). 붙이면 컴파일 오류입니다.
- [ ] `init(domain:)`은 비옵셔널 하나만 둡니다. 옵셔널 버전과 중복 정의하면
  "multiple matching" 모호성 오류가 납니다.
- [ ] `item(...)` 계열 메서드는 `Progress`를 반환해야 합니다.
- [ ] `contentType`은 비옵셔널입니다. 옵셔널로 선언하면 프로토콜 요구사항과
  맞지 않습니다.
- [ ] `initialPage` 같은 상수는 `as NSFileProviderPage`로 명시 변환합니다.
  암시적 변환에 기대면 타입 추론이 실패할 수 있습니다.

### Swift 6 동시성 함정

- [ ] `@MainActor @Observable` 뷰모델의 `nonisolated init`에서는 프로퍼티에
  대입할 수 없습니다. 프로퍼티에 기본값을 추가해도 풀리지 않으므로,
  init 자체를 메인 액터 격리로 두거나 초기화 방식을 바꿔야 합니다.
- [ ] 뷰모델 확장이 다른 파일에 있으면 확장에도 `@MainActor`를 명시합니다.
  본체 선언의 격리가 확장에 자동 적용되지 않습니다.
- [ ] `private(set)` 프로퍼티는 다른 파일의 확장에서 세터에 접근할 수
  없습니다. 확장에서 써야 하면 `internal(set)`로 엽니다.
- [ ] `sending` 클로저가 캡처하는 `completionHandler`는 그대로 캡처하면
  동시성 오류가 납니다. `@unchecked Sendable` 박스로 감싸 전달합니다.
- [ ] `loadItem` 콜백의 `Any?` 값은 콜백 안에서 곧바로 Sendable 타입으로
  변환한 뒤 밖으로 내보냅니다. `Any?`를 그대로 캡처해 넘기지 않습니다.
- [ ] `Task` 안에서 `Self.` 정적 호출을 쓰면 `self` 캡처로 취급될 수
  있으니, 캡처 의도를 확인하고 필요하면 타입명을 직접 씁니다.

### SwiftFormat/SwiftLint는 빌드 뒤 단계

- [ ] SwiftFormat/SwiftLint 단계가 `xcodebuild` 뒤에 있으면, 컴파일이
  통과한 뒤에도 린트 위반으로 잡 전체가 실패할 수 있습니다. "빌드 성공"과
  "잡 성공"을 구분해서 봅니다.
- [ ] 린트 실패도 로그를 못 볼 수 있으므로, 위반 줄을 어노테이션으로
  출력하게 해 두면 `check-runs/{id}/annotations`로 바로 확인할 수
  있습니다.
- [ ] 프로토콜이 요구하는 메서드 파라미터 수는 줄일 수 없으므로, 해당
  줄에만 `swiftlint:disable:next` 예외를 답니다. 파일 전체를 끄지
  않습니다.
- [ ] SwiftFormat `wrapMultilineStatementBraces`는 다중행 조건의 여는
  중괄호를 다음 줄로 내리는데, 이는 SwiftLint `opening_brace`와 충돌합니다.
  해당 파일에는 기존 관례대로 파일 상단 `swiftlint:disable opening_brace`와
  파일 끝 `swiftlint:enable opening_brace` 쌍을 둡니다(끝 주석 앞에는
  SwiftFormat이 요구하는 빈 줄 필요). 길이 규칙(`file_length` 등) 예외도
  같은 disable/enable 쌍으로 답니다. `file_length`만 blanket disable이
  허용돼 enable이 없어도 됩니다.

### 승인 카드 만료 대응

- [ ] GitHub 쓰기는 매번 승인이 필요하고 승인 카드는 만료될 수 있습니다.
  변경을 배치로 묶어 푸시 횟수를 최소화합니다(마일스톤/수정 묶음당 1회).
- [ ] 카드가 만료되면 전체를 다시 만들지 말고, 같은 파일 묶음만 그대로
  재푸시합니다. 만료는 사용자 거부가 아니므로 내용을 바꾸지 않습니다.

### 복구 완료 기준

- [ ] 실행 #41(커밋 `58011f8`)에서 Linux·macOS 잡이 처음으로 전체
  성공했습니다. 이후 CI 실패는 이 커밋을 기준으로 "언제부터 깨졌는지"를
  이분 탐색하면 됩니다.

### Google One 종료일 입력 UI 연동 (2026-12-14)

- Drive API(`about.get`)는 Google One 종료일을 주지 않으므로, 종료일은
  사용자가 안전장치 화면에서 직접 입력·변경·삭제합니다. 값은
  `SubscriptionAlertRecord.expiryDate`에 해당 날 0시로 정규화해
  저장하고, 나머지 기록(알림 지문·스누즈·용량 기준값)은 보존합니다
  (`SubscriptionAlertRecordStoring.saveExpiryDate`).
- 판정기(`SubscriptionNotificationPlanner.decide`)는 상태 제공자가
  종료일을 넘기지 않아도 기록에 저장된 종료일로 평가합니다. 기록이
  종료일의 원본이라, 저장 직후 `refresh()`만으로 종료 7일 전·종료일
  예약이 다시 잡히고 삭제 시 해제됩니다
  (`SubscriptionAlertCoordinator.setExpiryDate`).
- 미연결 상태에서도 종료일 기록 자체는 저장해 다음 연결 때
  반영합니다. Drive 조회 실패 시에도 저장된 종료일 기준으로 화면을
  갱신합니다.
- 복구키트 QR은 생성 코드(`RecoveryKitQRCode`)가 있었으나 표시 UI가
  없어, 설정 복구키트 단계에 명시적 탭으로만 여는 QR 표시를
  추가했습니다. 페이로드에 비밀번호가 평문으로 들어가므로 비밀번호가
  바뀌면 표시 중인 QR을 즉시 지웁니다.

### 압축·미디어 도구 결정 (2026-12-14, 사용자 일임)

- **결정**: 외부 라이브러리 없이 순수 Swift 자체 구현을 유지합니다.
  BZIP2/TAR.BZ2 해제를 자체 구현해 ZIP/TAR/GZ/BZ2까지 지원합니다.
  라이선스 부담이 없고 Extension 메모리 상한에도 안전합니다.
- **XZ/7z**: LZMA/LZMA2 디코더는 규모가 커서 자체 구현 비용이
  높습니다. MIT인 SWCompression/PLzmaSDK 도입이 후보이나, 공개
  저장소·오프라인 재현성 정책상 의존성 추가는 보류합니다.
- **RAR**: UnrarKit은 unrar 라이선스(타 압축기 재구현 금지 조항)
  검토가 필요해 보류합니다. 탐지 후 미지원 안내를 유지합니다.
- **VLCKit**: LGPL이라 메인 앱에만 동적 링크하면 배포 가능하지만,
  바이너리 크기와 App Store 심사·소스 공개 의무를 고려해 보류합니다.
  AVFoundation 재생을 기본으로 유지하고, MKV 등 미지원 코덱은
  안내 메시지로 처리합니다.

### 협업 운영 규칙 (2026-12-14, 협업 에이전트 공유 시작)

- **세션 시작 시 먼저 확인**: 열린 이슈, 열린/최근 병합된 PR,
  최근 CI 실행 결과, 원격 `main` 헤드 SHA를 확인한 뒤 작업을
  시작합니다. 협업 에이전트가 남긴 이슈·PR·메시지와 겹치는
  작업은 충돌을 피하고, 처리 결과는 해당 이슈/PR에 남깁니다.
- **`push-files` 스냅샷 덮어쓰기 주의**: 푸시는 로컬 파일
  스냅샷을 원격에 얹는 방식이라, 원격이 그 사이 움직였으면
  (협업 PR 병합 등) 오래된 스냅샷이 상대 변경을 되돌릴 수
  있습니다. 푸시 직전 원격 헤드가 예상 SHA와 같은지 확인하고,
  달라졌으면 덮어쓰지 말고 원격 변경을 로컬에 먼저 반영해
  대조(reconcile)한 뒤 푸시합니다. 보내는 파일은 실제로
  바뀐 것만으로 최소화합니다.
- **PR 중복 반영 방지**: PR을 반영하기 전에 같은 변경이 이미
  원격 `main`이나 로컬에 들어갔는지 PR diff와 대조합니다.
  이미 병합·반영된 PR은 다시 적용하지 않고, 일부만 겹치면
  겹치지 않는 부분만 골라 반영해 중복 커밋·이중 구현을
  만들지 않습니다.

### 분할 압축 세트 인식·결합 (2026-12-14)

- **인식 패턴**: `.zip.001`/`.7z.001`/`.tar.gz.001` 등 번호 접미사
  (1000번 이상 네 자리 허용), `.part1.rar`(part01 패딩 폭 유지해
  누락 이름 안내), 구형 RAR `.rar`+`.r00`, 스팬 ZIP `.z01`+`.zip`,
  형식 미상 `.001`. 파일명은 NFC 정규화 후 비교하고, 같은 파일명
  반복은 중복 파트로 세지 않으며, 같은 번호의 다른 파일명은
  중복으로, 0번 파트는 무효로 판정합니다.
- **완성도 한계**: 파일명만으로는 마지막 파트가 더 있는지 알 수
  없어(스팬 ZIP만 마지막 `.zip` 존재로 확정 가능) `isComplete`는
  보유 범위 내 누락·중복 없음으로 정의하고, `guidanceMessage`에
  이 한계와 빠진 파트 파일명, 7z/RAR/XZ 미지원 안내를 한국어로
  함께 제공합니다. 정규식은 본체를 비탐욕(`.+?`)으로 잡아야
  `data.tar.gz.001`의 본체가 `data.tar`로 잘못 잡히지 않습니다.
- **결합 해제**: 번호 접미사는 원본 바이트 절단이라 순서 결합 후
  기존 `ArchiveReader`로 이어지며 Zip Slip·출력 상한·덮어쓰기
  금지 검증을 그대로 거칩니다. 결합 크기 상한(기본 512MiB)과
  파트 데이터 누락·중복·무효 오류를 별도로 둡니다.
- **스팬 ZIP 정규화**: Info-ZIP 실측으로 오프셋이 디스크 상대값임
  (중앙 디렉터리 오프셋은 마지막 디스크 기준, 로컬 오프셋은 해당
  디스크 기준, 스패닝 서명 4바이트 포함)을 확인했습니다. 파트
  크기로 디스크 시작 위치를 계산해 EOCD·중앙 디렉터리·ZIP64
  로케이터/레코드의 디스크 번호와 오프셋을 절대값으로 패치한
  결합본을 파서에 넘깁니다. 실제 `zip -s 64k` 산출물(z01~z03+zip)
  로 바이트 동일 추출을 검증했습니다.
- **CI #52 린트 실패(2026-12-14)**: Linux 코어 검증은 통과했지만
  macOS 잡이 `SplitArchive.swift` SwiftFormat 린트
  (extensionAccessControl·numberFormatting·conditionalAssignment)
  에서 실패했습니다. 새 파일은 푸시 전에 SwiftFormat 린트와
  SwiftLint `--strict`를 함께 돌려야 하며, 긴 파서 함수·테스트
  클래스는 기존 파일 관례대로 파일 상단/하단
  `swiftlint:disable`/`enable` 쌍으로
  cyclomatic_complexity·function_body_length·type_body_length·
  file_length를 명시합니다. 로컬에 Swift 툴체인이 없어도
  SwiftFormat·SwiftLint Linux 정적 바이너리로 린트만은
  검증할 수 있습니다.

### 탐색기·전송·검색·휴지통 실연동 (2026-12-14, 이슈 #5)

- **원인**: 실기기에서 메인 화면이 목 데이터(`문서`·`사진`·`메모.txt`·
  `백업.zip`, 전송 76%)를 보여줬습니다. `BrowserViewModel` 기본값이
  `mockItems`, `makeBrowserActions()`가 `BrowserActions.mock`에서
  시작, `VaultBrowserRootView`가 검색/휴지통/전송 뷰 모델 기본값
  (목 액션)을 썼기 때문입니다.
- **탐색기**: `BrowserActions`에 `loadItems`·`isLiveDataSource`를
  추가하고, 앱은 빈 목록으로 시작해 `DriveVaultListing.browserItems()`
  재귀 조회(복호화 이름·평문 크기·부모 Drive ID)로 실목록을
  불러옵니다. 폴더 생성·이름 변경·이동·복사·휴지통 이동은
  `DriveVaultBrowserService`가 Drive 메타데이터 API로 수행합니다.
  파일 복사는 `files.copy`(DriveClient `copyFile`)로 암호문 그대로
  복제하고, 폴더 복사는 재귀 생성+복사, 폴더 병합은 하위 항목
  이동 후 빈 원본 폴더를 휴지통으로 보냅니다. 충돌은 자동
  덮어쓰기 없이 `이름 (1)` 둘 다 유지가 기본입니다. 이동/복사
  작업이 끝나면 실목록을 다시 불러와 임시 복사 ID를 확정합니다.
- **검색**: 로컬 이름 색인(FTS5, App Group `SharedState`)에 연결하고
  탐색기 목록을 불러올 때마다 색인을 갱신합니다. 최근 검색어도
  같은 디렉터리에 저장합니다.
- **휴지통**: 코어 `VaultTrashEngine`(DriveClientTrashService +
  보관함 루트 ID)에 연결했습니다.
- **전송**: 코어 `TransferEngine` + `VaultTransferExecutor`에
  연결하고 큐를 `SharedState/transfer-queue.json`에 저장해 재실행
  시 복원·재개합니다. 엔진은 자격 증명이 필요해 첫 사용 때
  만들며, 연결 전에는 빈 큐로 표시합니다(샘플 배치 없음).
- **샘플 배너**: 네 액션 경계 모두 `isLiveDataSource`를 가지며,
  목 액션 화면(미리보기·테스트·색인 생성 실패 폴백)은 상단에
  "샘플 데이터예요. 실제 보관함 내용이 아니에요." 배너를 표시합니다.
- **남은 간극(정직 기록)**: 업로드/다운로드 시작 UI(문서 피커 등)와
  Share 큐 항목의 전송 엔진 등록, `BGProcessingTask` 핸들러의
  엔진 재개, 전송 속도 제한 게이트의 실행기 연결은 아직 없습니다.
  전송 화면은 실제 엔진 상태를 보여주지만, 새 전송을 거는 진입점은
  후속 작업입니다. 실기기 검증(실계정 목록·이동·복사·휴지통·검색)
  도 아직 필요합니다.

### 활동 로그·새 버전 확인 (2026-12-14, 이슈 #6·#7)

- **활동 로그 코어**: `VaultCore/ActivityLog.swift`의
  `ActivityLogStore`(actor)가 최근 2,000줄/약 1MB 순환 저장으로
  앱 전용 Application Support 파일에 남습니다. App Group에 두지
  않아 재서명 설치로 그룹 이름이 바뀌어도 본 앱 로그는 유지됩니다.
  기록 시점과 내보낼 때 두 번 마스킹하고, 메시지에는 개수·상태·
  오류 영역/코드만 적습니다(파일 이름·토큰·복구키트 본문 금지).
- **앱 연결**: `AppActivityLog`가 같은 항목을 `os.Logger`에도
  보내고, 앱 시작·인증 상태·공유 큐 개수, Google 로그인 성공/실패,
  보관함 비밀번호 저장 시도, 실제 Drive 목록 개수/실패를 기록합니다.
  진단 리포트는 실제 색인 연결 여부, 빌드 번호, 기기 종류, 최근
  로그 200줄을 포함하고, 하는 일이 없던 "공유 경계로 보내기"
  버튼은 "활동 로그 지우기"로 교체했습니다. Drive 요청 단위·전송·
  확장 로그는 후속 연결 지점입니다.
- **새 버전 확인 코어**: `VaultCore/AppUpdate.swift`에 버전 비교
  (`v` 접두사·빌드 메타데이터 처리), GitHub 최신 릴리즈 JSON 해석,
  하루 1회 확인 정책을 두고 Linux 테스트로 검증했습니다.
  안전장치 화면 "앱 업데이트"에서 계정 정보 없이 공개 릴리즈만
  확인합니다. 릴리즈가 아직 없으면 그 사실을 안내합니다.
- **남은 간극(정직 기록)**: `v*` 태그 릴리즈 워크플로와 AltStore
  소스 JSON 갱신은 `.github/workflows` 권한이 있는 협업 에이전트/
  소유자 몫이라 이슈 #6 댓글로 요청했습니다. 실기기에서 로그가
  쌓이고 공유되는지, 업데이트 확인 문구가 맞는지도 검증이 필요합니다.

### 실기기 휴지통·목록 지적 수정 (2026-12-14, 이슈 #5)

- **휴지통 목록 400**: Drive `files.list`의 `orderBy` 유효 키에
  `trashedTime`이 없어 `listTrashedFiles()`가 항상 400을 받았습니다.
  정렬 키를 보내지 않고 삭제 시각 정렬은 `VaultTrashEngine`이
  합니다. 목 전송 테스트가 잘못된 값을 기대값으로 검증하고 있어
  함께 고쳤습니다. 실 API 유효 키 목록을 테스트 기대값에 박지
  말고, 문서로 확인한 제약을 주석·노트에 남기세요.
- **휴지통 범위 안전**: Drive 휴지통 목록은 계정 전체입니다.
  `VaultTrashEngine.loadListing()`은 부모 체인이 보관함 루트로
  이어지는 항목만 남기고(살아 있는 조상 폴더는 메타데이터 조회+
  캐시), 체인을 확인할 수 없으면 제외합니다. 복원·영구 삭제도
  같은 검증을 거칩니다. 계정 전체를 비우는 API
  (`files/emptyTrash` 등)는 `DriveClient`에서 제거했고, 비우기는
  보관함 범위 목록의 명시적 삭제 항목만 항목별로 영구 삭제합니다.
- **목록 첫 표시 지연**: 탐색기 목록은 보관함 전체를 순차 순회한
  뒤에야 표시됐습니다. 같은 깊이 폴더를 최대 8개 동시 조회하고,
  깊이 단계마다 누적 부분 목록(첫 단계는 루트 직속)을
  `BrowserActions.loadItemsProgressively`로 먼저 표시합니다.
  검색 색인 갱신은 최종 목록으로만 합니다.
- **남은 검증**: 새 빌드 실기기에서 휴지통 목록·비우기 범위,
  루트 목록 첫 표시 시간, 부분 목록 표시 중 선택·이동 동작을
  확인해야 합니다.

### 목록 요청 재시도와 전송 오류 구분 (2026-12-14, 이슈 #5)

- **GET 재시도**: 폴더 수백 개 보관함에서 목록 요청 하나가 실패하면
  전체 불러오기가 처음부터 다시 시작하던 문제를 줄이기 위해,
  `DriveClient.perform`이 멱등한 GET 요청에 한해 재시도 가능한
  오류(429·5xx·전송 끊김)를 `DriveRetryPolicy`(기본 최대 3회,
  0.5초부터 지수 백오프, `Retry-After` 존중·30초 상한)로 다시
  보냅니다. 쓰기(POST/PATCH/DELETE/업로드 PUT)는 서버에 이미
  닿았을 수 있어 자동 재시도하지 않습니다.
- **오류 구분**: 전송 계층 오류를 모두 `networkUnavailable`로
  뭉개던 것을, 오프라인(`notConnectedToInternet` 등)과 연결
  중간 끊김(`networkConnectionLost`·`timedOut`·
  `cannotConnectToHost` → 새 `connectionInterrupted`)으로
  구분했습니다. 온라인인데 끊긴 경우 "네트워크에 연결할 수
  없습니다"로 안내하지 않고, 전송 엔진에서는 `offline`이 아닌
  `retryable`로 분류합니다. `URLError.cancelled`는
  `CancellationError`로 전파합니다.
- **남은 검증**: 새 빌드 실기기에서 큰 보관함 첫 표시와
  백그라운드 복귀 시 목록 불러오기 동작, 재시도가 실제로
  스피너 시간을 줄이는지 확인해야 합니다. 앱이 다시 앞으로
  올 때 이어서 불러오기는 아직 없습니다.

### CI #64 SwiftLint 지적 수정 (2026-12-14)

- **원인**: CI #62~#64 macOS 작업이 빌드·테스트가 아니라
  SwiftLint(`--strict`) 지적 5건으로 실패했습니다. 로컬
  Linux에는 SwiftLint가 없어 annotations로만 확인했습니다.
- **수정**: 동작 변경 없이 구조만 나눴습니다.
  `DriveRetryPolicy`를 별도 파일로 분리(파일 길이),
  재시도 테스트를 `DriveClientRetryTests`로 분리(타입 본문
  길이), `VaultTrashEngine` 내부 도우미를 같은 파일
  extension으로 이동하고 `loadListing`의 항목 조립을
  `makeListing`으로 추출(타입·함수 본문 길이),
  `walk` 호출의 후행 클로저를 `visit:` 레이블로 변경
  (다중 클로저 규칙).
- **교훈**: 큰 타입·파일에 기능을 더할 때는 SwiftLint 상한
  (파일 600줄, 타입 본문 250줄, 함수 본문 50줄)을 먼저
  확인하고, 넘으면 같은 커밋에서 분리합니다.

### 이슈 #28 진단 로그·오류 분류 (2026-12-15)

- **증상**: 0.2.2 진단 리포트에 `DriveError 코드 7`,
  `AppServiceError 코드 0`만 남아 원인 특정 불가. 코드 7은
  선언 순서상 `networkUnavailable`, 코드 0은 `notConnected`.
- **교훈**: Swift enum을 `NSError`로 브리징하면 코드가 선언
  순서에 의존하므로 로그만으로 케이스를 복원할 수 없습니다.
  `DriveError.diagnosticSummary`·`AppServiceError.diagnosticSummary`
  (케이스 이름 + HTTP 상태, 비밀값 없음)를 `logFailure`에 함께
  남기도록 했습니다. 새 오류 케이스를 추가할 때 요약도 같이
  추가하십시오.
- **오분류 수정**: Keychain에서 Client ID/보관함 비밀번호를
  못 읽는 경우(재서명 설치 후 App Group·Keychain 그룹 변경
  가능)를 `notConnected` 하나로 뭉개지 않고
  `missingClientID`/`missingVaultPassword`로 나눴습니다.
  보관함 루트 폴더 없음은 `vaultFolderNotFound`, 메타데이터
  크기 없음은 `DriveError.invalidResponse`로 바로잡았습니다.
- **기타**: 로그인 중복 실행 가드, 복구키트 저장 성공/실패
  로깅, `diagnostics.launchInProgress` 플래그로 이전 실행
  비정상 종료 기록(백그라운드 진입 시 해제)을 추가했습니다.
  MetricKit 도입은 #21 진단 범위 확대에서 함께 판단합니다.

### 스냅샷 푸시 전 원격 대조 필수 (2026-12-15 CI #82~#85)

- **증상**: main CI #81(`6e15acc`)까지 성공, #82~#85 macOS 잡이
  컴파일 오류로 실패(Linux 성공). `BrowserViewModel+FolderLoad.swift`가
  참조하는 `loadFolderItems`·`hasCompleteLiveListing`·
  `folderLoadStates` 선언이 사라져 있었다.
- **원인**: 로컬 작업본이 PR #11 머지 이전 상태였는데, 이슈
  #28·#27 수정 스냅샷 푸시가 그 오래된 로컬 파일 내용을 그대로
  올려 PR #11 변경(연 폴더 바로 불러오기, 목록 썸네일, 사진 앱
  실제 저장 등)을 되돌렸다. 스냅샷 푸시는 파일 전체를 교체하므로
  로컬이 뒤처진 파일은 원격의 최신 변경을 조용히 지운다.
- **복구**: 마지막 정상 커밋 `6e15acc`와 현재 main을 파일별로
  대조해(차이 12개 파일), 의도된 변경(이슈 #28 진단·분류,
  이슈 #27 설정 유지, SideStore 문서)은 유지하고 되돌려진
  PR #11 변경만 복원한 병합본을 푸시했다.
- **교훈**: 스냅샷 푸시 전에 반드시 원격 main 최신 커밋과
  푸시 대상 파일 각각을 대조하십시오. 로컬 작업본이 협업
  에이전트·PR 머지보다 뒤처져 있으면 먼저 원격 내용으로
  동기화한 뒤 그 위에 변경을 얹어야 합니다. 푸시 직후에는
  CI 결과를 확인하고, macOS 실패 시 annotations로 원인을
  특정하십시오. 로컬 Linux 검증 통과는 macOS 통과가 아닙니다.
- 후속: 복구 푸시 뒤 SwiftFormat 빈 줄(#86), SwiftLint 타입 본문·
  파일 길이 상한(#87), SwiftFormat braces(#88)를 차례로 고쳤고,
  #89 macOS 잡은 러너 확보 실패로 취소됐습니다(코드 실패 아님).
  설정 저장·복원 도우미는 타입 밖 extension으로, 진단 테스트는
  별도 파일로 분리해 상한을 지켰습니다.

### MEGA는 PC 버전 전용 (2026-12-16)

- 소유자 결정으로 MEGA 연결·마이그레이션을 iOS 앱에서 화면, 코드,
  테스트까지 모두 뺐습니다. 다시 추가하지 마십시오.
- 초기 설정은 3단계(Google 로그인, 보관함 설정, 복구 키트 저장)입니다.

### VLCKit 재생 (2026-12-16, 이슈 #22)

- **바이너리**: VideoLAN 공식 `MobileVLCKit` 3.7.5를
  `scripts/fetch-vlckit.sh`가 받습니다(233MB, SHA-256 고정). SPM
  `binaryTarget`은 zip만 받는데 안정판은 tar.xz뿐이고, VideoLAN의
  `Package.swift`는 4.0 개발판(870MB)만 가리켜 쓰지 않았습니다.
- `xcodegen generate`가 `preGenCommand`로 스크립트를 먼저 실행합니다.
  `vendor/`는 커밋하지 않습니다. 버전을 올릴 때는 파일 이름과 체크섬을
  CocoaPods 명세(`MobileVLCKit.podspec.json`)와 대조하고, 앱의 라이선스
  화면과 README의 버전도 함께 고칩니다.
- VLCKit 3.x 함정: 멈추기 전에 해제하면 assert로 죽을 수 있고, 여는 중에
  `pause()`를 부르면 재생이 끝나며, 기본 로그에 재생 주소가 남습니다.
  `VLCVideoEngine`이 셋 다 막습니다.

### 압축 풀기 실연동 (2026-12-16, 이슈 #37)

- 파일 목록에서 압축 파일을 길게 눌러 "압축 풀기"를 엽니다. 압축 파일을
  임시 폴더로 받고(최대 1GiB, 푼 뒤 최대 2GiB), 파일을 하나씩 업로드
  스테이징 폴더에 푼 다음 보관함에 폴더를 만들고 전송 큐에 넣습니다.
- 앱 경로는 `ArchiveFile`입니다. 압축 파일을 mmap으로 읽고 출력은 1MiB
  정도씩 디스크에 써서 크기와 상관없이 메모리를 조금만 씁니다. TAR.GZ와
  TAR.BZ2는 TAR를 임시 파일로 먼저 풉니다.
- 받아 둔 파일의 보호 등급은 `completeUntilFirstUserAuthentication`입니다.
  `complete`로 두면 화면이 잠긴 뒤 mmap 읽기에서 앱이 죽을 수 있습니다.
- 보관함 항목은 덮어쓰거나 지우지 않습니다. 같은 이름이 있으면 새 이름을
  쓰고 원본 압축 파일은 남깁니다. 폴더를 만들다 실패하면 이미 만든 빈
  폴더도 지우지 않고 남깁니다.
- 안 되는 것: 분할 세트, 암호 걸린 압축, 7z/RAR/XZ, 링크가 든 압축,
  항목 10,000개 초과.

### 백그라운드 전송 (2026-12-18)

- 0.2.31까지는 `BGProcessingTask` 처리 내용이 비어 있어 앱이 화면에서 사라지면
  전송이 멈췄습니다. 지금은 `TransferBackgroundKeeper`가 전송 중에
  `BGContinuedProcessingTask`를 하나 요청하고 진행률을 알립니다.
- SideStore는 설치할 때 번들 ID와 함께 `BGTaskSchedulerPermittedIdentifiers`의
  앞부분도 바꿉니다. 작업 식별자는 실행 중인 번들 ID로 만들어야 합니다.
- 식별자는 요청마다 새로 만듭니다. 같은 것을 두 번 등록하면 앱이 꺼집니다.
- 잠금 화면에 보이는 제목과 부제에는 파일 이름을 넣지 않습니다.
- 중간에 끊긴 업로드는 그 파일의 처음부터 다시 올립니다(업로드 세션을 저장하지 않음).

### 특정 MP4가 소리만 나오던 문제 (2026-12-21)

- 증상: `.mp4`인데 재생은 되고 소리도 나지만 화면에 QuickTime 오디오 아이콘만
  보이는 파일이 있었습니다. 같은 `.mp4`라도 정상 재생되는 파일도 있었습니다.
- 원인: 재생 엔진을 확장자만으로 골랐습니다(`MediaPlaybackRouter`).
  `.mp4`/`.mov`/`.m4v`는 항상 `AVPlayer`로 보냈는데, 파일 안의 영상 코덱이
  기기의 AVFoundation에 없으면(VP9·AV1·10비트 H.264, `hev1`로 표시된 HEVC 등)
  AVKit은 그 파일을 오디오로 보고 소리만 재생합니다.
- 수정: 재생 전에 `SystemVideoProbe`가 `AVURLAsset`의 트랙 정보
  (`isPlayable`·`isDecodable`·`naturalSize`)를 읽어 `SystemVideoCapability`로
  판정하고, 영상을 그릴 수 없으면 `MediaViewModel`에 기록해 VLCKit 화면으로
  넘깁니다. 판정 결과는 항목 ID별로 기억해 다시 열 때는 바로 VLC로 엽니다.
  대표 장면 썸네일도 AVFoundation이 프레임을 못 뽑으면 VLCKit으로 뽑습니다.
- 함정: `AVAsset`의 `isPlayable`만 보면 안 됩니다. 영상 트랙이 없거나
  트랙별 `isPlayable`·`isDecodable`·크기가 0이면 영상을 그리지 못합니다.
  판정을 읽지 못한 경우(취소·연결 오류)는 기존처럼 시스템 플레이어로 엽니다.
- 테스트: 코덱별로 만든 작은 `.mp4`(H.264, VP9, `hev1` HEVC)를
  `Packages/VaultUI/Tests/VaultUITests/Fixtures`에 두고 시뮬레이터에서
  `SystemVideoProbe`를 검증합니다. MPEG-4 Part 2(`mp4v`)는 시뮬레이터의
  AVFoundation이 재생 가능으로 답해 표본에서 뺐습니다 — 어떤 코덱을 재생할 수
  있는지는 기기·OS의 AVFoundation 답을 따릅니다.

### 마이너 확장자 재생 버퍼링 조사 (2026-12-21)

- 계기: `.mov` 재생이 버퍼링된다는 보고. 확장자(`mov` 등)별 캐시 결함인지,
  큰 파일·비트레이트 문제인지 조사했습니다.
- 결론: **확장자별 캐시·라우팅 결함은 없습니다.** `.mov`는 `.mp4`와 같은
  경로(`MediaPlaybackRouter` → AVFoundation → `LoopbackStreamServer` →
  `ReadAheadMediaDataProvider` → `BlockCachingMediaDataProvider`)를 탑니다.
  확장자로 갈리는 곳은 재생 엔진(MP4/MOV/M4V=AVPlayer, MKV/AVI 등=VLCKit)
  뿐이고, 블록 캐시 키(`itemID#blockIndex`)·프록시·Range 처리에는 확장자가
  들어가지 않습니다.
- 대신 스트리밍 계층의 공통 한계가 큰 동영상을 느리게 만들고 있었습니다.
  1. 미리 받기 폭이 1MB 블록 4개(4MB)뿐이었습니다. Drive는 요청마다 첫 응답에
     1초 넘게 걸려(내려받기 8구간 병렬 처리 주석 참고), 1MB 요청 4~5개가
     동시에 나가는 이 구조는 초당 2~3MB 안팎이 한도로 추정됩니다. 아이폰
     카메라 `.mov`(4K HEVC, 초당 5~8MB)는 이 한도에 걸립니다. → 8블록(8MB)으로
     넓혔습니다.
  2. `prefetch`가 "바로 앞 블록이 캐시에 있을 때만" 시작돼, 시크·첫 재생 직후
     첫 1MB를 받은 뒤에야 미리 받기가 시작되었습니다. → 1MB 이상 스트리밍
     읽기는 앞 블록이 없어도 미리 받기를 시작합니다(작은 탐침 요청·목차 읽기는
     기존처럼 건너뜀).
  3. `readPlainRange`와 `prepareForThumbnail`이 걸친 블록을 하나씩 차례로
     기다렸습니다. 여러 블록에 걸친 읽기(시크 직후, 대표 장면 추출)가 블록 수만큼
     왕복을 기다렸습니다. → 요청 범위의 블록을 동시에 받습니다.
  4. Drive 클라이언트가 `URLSession.shared`를 써서 iOS 호스트당 연결 한도(4개)에
     묶여 있었습니다. → `DriveHTTPSession`(연결 한도 8, 디스크 응답 캐시 없음)을
     만들어 Drive 클라이언트에 넣었습니다.
- 주의: `.mov`도 `.mp4`처럼 첫 열기·시크 직후 파일 끝의 목차(moov)를 읽기 때문에,
  목차가 파일 끝에 있는 큰 `.mov`는 목차가 앞에 있는 `faststart` `.mp4`보다 첫
  재생까지 오래 걸립니다. 이는 캐시 버그가 아니라 컨테이너 구조 차이입니다.
- 아직 연결하지 않은 것: 설정 화면의 **재생 캐시 저장소(`PlaybackCacheStore`,
  10GB·1일)** 는 재생 스트리밍과 연결돼 있지 않습니다. 지금은 앱 메모리의 64MB
  블록 캐시만 있어 앱을 다시 켜거나 오래된 블록이 밀려나면 다시 내려받습니다.
  "한 번 본 영상은 다시 버퍼링 없이" 같은 디스크 캐시는 별도 설계·검증이
  필요해 이번 수정에 넣지 않았습니다.
- 테스트: `ReadAheadMediaDataProviderTests`에 블록 크기 읽기의 즉시 미리 받기,
  시크 직후 미리 받기, 작은 탐침 요청은 미리 받지 않음, 여러 블록 동시 읽기,
  썸네일 준비 동시 받기 검사를 추가했습니다.

### 디스크 재생 캐시 연결과 첫/끝 블록 선조회 (1.0.5, 2026-12-21)

- 설정 화면에만 있던 `PlaybackCacheStore`(기본 10GB·1일)를 스트리밍 블록 캐시의
  2차 계층으로 연결했습니다. 1차는 메모리 LRU(64MB), 2차는 디스크이고, 앱을
  다시 켜도 한 번 본 블록은 Drive에 다시 요청하지 않습니다.
- 블록 키는 `itemID#blockIndex`이고 파일 이름은 기존처럼 `entry-<SHA-256>.blk`
  해시라 항목 ID가 드러나지 않습니다. 블록 파일도 캐시 폴더의 항목 파일로
  저장되므로 기존 만료·용량 상한(LRU)·`prune`·`clear`·`status` 경로와 설정
  화면의 사용량·비우기 버튼이 그대로 맞물립니다. 블록을 하나 쓸 때마다 폴더를
  다시 훑지 않도록 사용량 추정치를 두고, 상한을 넘을 때만 정리합니다.
- 디스크 캐시 읽기·쓰기 실패는 재생을 막지 않고 Drive·메모리 경로로 이어집니다.
  앱에서 만든 블록 캐시는 썸네일과 스트리밍이 함께 쓰며, 설정 화면 비우기와
  로그아웃 때 디스크와 메모리 블록을 모두 비웁니다.
- 파일 크기를 안 첫 읽기(`BlockCachingMediaDataProvider.readPlainRange`)에서
  HEAD 2블록 + TAIL 1블록을 동시에 선조회합니다. 작은 탐침(`bytes=0-1`) 뒤
  파일 끝의 `moov` 목차를 곧바로 읽어도 블록이 이미 오거나 도착해 있어
  왕복을 더 기다리지 않습니다. `prewarm`·`prepareForThumbnail`도 같은 선조회
  작업을 공유해 중복 요청하지 않습니다.
- 테스트: `PlaybackCacheBlockTests`(블록 저장·조회·만료·용량·삭제),
  `BlockCacheAndThumbnailTests`(디스크 2차 계층·실패 무시·비우기),
  `ReadAheadMediaDataProviderTests`(첫 탐침의 첫/끝 블록 동시 선조회와
  추가 왕복 없음)를 추가·갱신했습니다.

### 영상 경량 사본과 재생 화질 버튼 (1.0.6, 2026-12-21)

- 데스크톱 `CloudVault` v13.19의 영상 경량 사본 규약(480p / 720p)을
  `VaultCore`의 `LiteCopyName`에 그대로 옮겼습니다. 사본은 원본과 같은 폴더에
  `<원본 이름>.__cv<480p|720p>.s<원본 크기 base36>.mp4` 이름으로 있고,
  이름 안의 화질·원본 크기만으로 원본과 연결됩니다(별도 매니페스트 없음).
  이름 생성·파싱(대소문자·앞의 0 없는 base36), 예약 표시(`.__cv`) 판정,
  원본 크기 불일치·수정 시각 2분 초과 낡음/고아 판정(미래 날짜 원본 예외),
  143 UTF-8 바이트 이름 상한을 데스크톱과 같게 검사합니다.
- 경량 사본은 보관함 항목이 아닙니다. 폴더 목록(`DriveVaultListing.directItems`),
  폴더 내려받기·백업 목록, File Provider 열거에서 숨기고, 이름 색인(SQLite)의
  구축·증분 갱신·원격 변경·검색·폴더 미리보기·파일 수 합계에도 넣지 않습니다
  (예전 색인에 남은 사본은 조회에서 거릅니다). 재생 화질 메뉴만
  `DriveVaultBrowserService.companionItems(for:)`로 같은 폴더의 사본 항목을
  이름·폴더·크기·수정 시각까지 확인해 찾습니다.
- `MediaViewModel`에 `PlaybackQuality`(`original` / `p720` / `p480`),
  `quality`, `availableQualities`, `setQuality(_:)`를 넣었습니다. 유효한 사본이
  있으면 720p → 480p 순서로 기본 화질을 골라 원본을 기다리지 않고 바로 재생하고,
  사본이 없으면 원본·화질 메뉴 숨김입니다. 상단 툴바(`QualityMenu`)와 재생 설정
  시트의 화질 선택은 재생 위치·속도·자막을 유지한 채 스트림 주소만 바꿉니다.
  AVPlayer(`MediaStreamPlayer`)와 VLCKit(`VLCVideoPlayerView`) 모두 기존처럼
  `currentStreamURL` 변화를 보고 다시 열며 `position`으로 시크합니다.
- 생애주기: 원본 파일을 휴지통으로 보낼 때 같은 폴더의 사본도 휴지통으로
  보내고(폴더는 안의 사본과 함께 이동), 이름을 바꾸거나 다른 폴더로 옮길 때
  사본 이름을 새 원본 이름으로 다시 지어 따라 옮깁니다. 옮길 자리에 같은 이름의
  사본이 있으면 오래된 사본을 먼저 휴지통으로 보냅니다. File Provider의
  삭제·이름 변경·이동도 같은 규칙을 따릅니다. 폴더를 나열할 때
  `staleCompanionNames`로 낡거나 고아가 된 사본을 찾아 백그라운드에서 Drive
  휴지통으로 정리하고, 정리 실패는 로그만 남기고 목록 표시·본 작업을 막지 않습니다.
- 테스트: `LiteCopyNameTests`(이름·파싱·143바이트·낡음/고아·폴더 정리·유효 사본
  선택·`PlaybackQuality` 6개), `NameIndexTests`에 사본 숨김 검증 1개,
  `MediaViewModelQualityTests`(기본 720p 선택·화질 전환 시 위치/속도/자막 유지·
  480p만 있을 때·사본 없음·전환 실패 복구 4개). `VaultCore` 267개,
  `VaultMedia` 63개 테스트 통과, `swiftformat --lint .` 0/318,
  `swiftlint lint --strict` 위반 0.

### 파일별 화질 기억과 폴더별 화질 정책 (1.0.7, 2026-12-21)

- `VaultCore`에 `PlaybackQualityPolicyStore`를 추가했습니다. 파일별 마지막에 고른
  화질(`itemID` → `PlaybackQuality`)과 폴더별 기본 화질 정책(폴더 경로 →
  `FolderQualityPolicy`)을 함께 담는 순수 값 타입이며, 기기 로컬
  `UserDefaults`(`media.qualityPolicy`)에 JSON으로 저장합니다(Drive에는 올리지 않음).
- 처음 고를 화질의 우선순위는 **파일별 기억 화질 > 가장 가까운 폴더 정책(현재 폴더 →
  상위 폴더 경로 상속) > 앱 기본값(경량 사본 우선: 720p → 480p → 원본)** 입니다.
  `MediaViewModel.setQuality(_:)`로 화질을 바꾸면 성공한 뒤 그 파일의 선택을 기억하고,
  다음에 같은 파일을 열 때 그 화질로 엽니다. 기억한 화질의 경량 사본이 없거나 낡아
  지금 고를 수 없으면 기억은 지우지 않고 폴더 정책 → 앱 기본값 순으로 안전하게
  내려갑니다. 사본이 다시 유효해지면 기억한 화질로 돌아옵니다.
- 폴더별 정책은 `경량 사본 우선` / `항상 원본` 두 가지이며, 정하지 않은 폴더는 상위
  폴더 정책을 따릅니다(`기본값 (상위 설정 · 경량 우선)`). 폴더 항목의 컨텍스트 메뉴
  `동영상 화질 정책`과 동영상 재생 설정 시트의 `폴더 화질 정책`, 설정 > 재생 >
  `동영상 화질 정책` 화면에서 정합니다.
- 설정의 `동영상 화질 정책` 화면에서는 등록한 폴더별 정책을 경로 순으로 보고 하나씩
  지우거나 모두 지울 수 있고, 파일별로 기억한 화질의 개수와 모두 지우기도 함께
  보여줍니다. 재생 설정 시트에는 지금 파일의 화질 기억을 지우는 행을 더했습니다.
- 테스트: `PlaybackQualityPolicyTests` 11개(기본값·파일별 기억 우선·사본이 없을 때
  폴백·폴더 상속과 가까운 정책 우선·루트 정책·경로 정규화·목록 정렬·JSON 왕복),
  `MediaViewModelQualityPolicyTests` 4개(선택 저장과 재열기·폴더 상속·사본이 사라졌을
  때 폴백·저장과 초기화). `VaultCore` 284개 테스트 통과(이 중 신규 11개),
  VaultUI 품질/정책 테스트는 Linux 스크래치에서 8개(기존 4 + 신규 4) 통과.

### 미디어 뷰어 위쪽 막대 쓸어 숨기기 (1.0.7, 2026-12-21)

- 사진·동영상 뷰어(가로 화면 포함)에서 위쪽 막대(닫기·파일명·툴바)를 **위로 쓸면**
  숨기고, **아래로 쓸면** 다시 보여 줍니다. 기존의 누르기 전환, 재생 중 10초 자동
  숨김과 함께 동작합니다.
- 판정은 `VaultCore`의 `ViewerChromeSwipe`가 맡습니다. 화면 맨 위 영역(안전 영역
  위쪽 + 64pt, 세로 123pt·가로 64pt 안팎)에서 시작한 세로 쓸기(세로 이동 24pt 이상,
  가로 이동의 1.5배 이상)만 받습니다. 보이는 막대는 위로, 숨긴 막대는 아래로만
  반응하며 사진이 확대 중이면(확대 배율 1.01 초과) 사진 이동에 맡깁니다.
- 내비게이션 막대 위 손길은 SwiftUI 콘텐츠로 오지 않고 사진 확대·페이지 넘기기·동영상
  쓸어 닫기 제스처와 부딪히므로, `ChromeSwipeGestureView`가 창에 `UIPanGestureRecognizer`를
  하나 답니다. `cancelsTouchesInView = false`, 버튼 누르기는 그대로 통과, 세로 쓸기의
  방향이 지금 상태에서 의미 있을 때만 시작하며, 시작한 쓸기는 다른 팬 제스처보다 먼저
  봅니다. 재생 설정·정보 시트가 열린 동안과 작은 화면에서는 끕니다.
- `PlayerGestures.closes`는 화면 위쪽 영역에서 시작한 아래로 쓸기로 동영상을 닫지
  않아(숨긴 막대를 꺼내는 동작), 쓸어 닫기는 그 아래 영역에서만 동작합니다. 왼쪽
  가장자리에서 옆으로 쓸어 닫기는 그대로입니다. 시작점은 창 좌표로 재어 화면 기준
  세로 위치를 씁니다.
- `MediaViewModel`에는 사진 확대 상태(`isPhotoZoomed`)와 정보 시트 상태
  (`isInfoSheetPresented`)를 두었고, 사진을 넘기거나 뷰어를 닫을 때 확대 상태를 풉니다.
- 테스트: `ViewerChromeSwipeTests` 6개(세로/가로 위쪽 영역, 위로 숨김·아래로 보임,
  반대 방향·짧은 쓸기·옆 쓸기·영역 밖·확대 중 무시), `MediaViewModelPlaybackTests`에
  위쪽 영역 쓸어 닫기 제외와 사진 확대 상태 초기화 검사 추가.

### 상단 막대 쓸기 재작성과 재생 캐시 비우기 먹통 수정 (1.0.8, 2026-12-21)

- 실기기(1.0.7) 보고: ① 위쪽 막대를 쓸어 숨기기/다시 보이기가 동작하지 않음,
  ② 「재생 캐시 비우기」를 누르면 앱이 멈추고 강제 종료 뒤에는 캐시가 비워져 있음.
- **①의 원인과 수정**: 1.0.7은 시스템 내비게이션 막대를 두고 `UIViewRepresentable`
  배경에서 `UIWindow`에 `UIPanGestureRecognizer`를 달았는데, `gestureRecognizerShouldBegin`이
  `velocity(in:)`의 방향·세기로 시작 여부를 정하고(초기 속도가 작거나 흔들리면 시작하지
  못함), 시작 영역이 가로에서 64pt(막대 바로 아래·가장자리에서 시작하면 밖)로 좁았으며,
  시스템 막대를 `.toolbar(.hidden/.visible)`로 켜고 끄는 방식이 iOS 26의 유리 막대·창
  수준 제스처와 겹치면 반영이 미덥지 않았습니다. 그래서 사진·동영상 뷰어는
  **시스템 내비게이션 막대를 늘 숨기고 위쪽 막대를 뷰어 화면 안에 직접 그립니다**
  (`ViewerTopBar`, `MediaViews+TopBar.swift`). 막대는 `hidesChrome` 조건으로 넣고 빼며
  `.move(edge: .top).combined(with: .opacity)` 전환을 씁니다. 쓸기 제스처는
  `UIGestureRecognizerRepresentable`(`ChromeSwipeGesture`)로 뷰어 전체(막대 포함)에
  붙입니다(브라우저 뒤로 쓸기 `BackSwipeGesture`와 같은 방식). 판정은 `VaultCore`의
  `ViewerChromeSwipe`가 맡습니다.
  - 보이는 막대 시작 영역 = `max(안전 영역 위쪽 + 64, 96)`(가로 96pt·세로 123pt),
    숨긴 막대를 꺼내는 가장자리 영역 = `max(안전 영역 위쪽 + 64, 132)`.
  - 시작 방향 판정은 속도 대신 **처음 이동 거리**(`translation`)로 하고(0이면 속도로 대체),
    최소 이동 20pt·세로 우세 1.2배 이상이면 숨김/보임을 정합니다. 확대 중·시트 열림·
    작은 화면에서는 비활성입니다.
  - 다른 팬 제스처(페이지 넘기기·사진 확대 스크롤·동영상 쓸어 닫기)보다 먼저 보고
    `cancelsTouchesInView = false`라 막대 단추 누르기는 그대로 통과합니다.
    `PlayerGestures.closes`의 위쪽 영역 제외는 새 `isInTopZone`(가로 96pt)을 그대로 씁니다.
  - 정보 단추는 `PhotoGalleryView`의 `.toolbar`에서 `MediaViewerView`의 위쪽 막대·시트로
    옮겼습니다(`showsInfo`, `isInfoSheetPresented` 연결 유지).
  - 테스트: `ViewerChromeSwipeTests` 9개(가로/세로 넉넉한 영역·숨김/보임·가장자리 꺼내기·
    반대 방향·짧은/옆 쓸기·확대 중 무시·최소 거리·시작 방향), `ViewerChromeSwipeGestureTests`
    (제스처 코디네이터의 시작점·시작 방향 판정).
- **②의 원인과 수정**: `PlaybackCacheStore.clear()`가 `FileManager`로 캐시 폴더의 수천 개
  `.blk` 항목을 훑어(파일마다 `destinationOfSymbolicLink` 예외 생성 + 속성 조회) 하나씩
  `removeItem`하고, 이어서 화면 스냅샷용 `status()`가 다시 전체를 훑었습니다. 1MB 블록
  캐시가 수 GB(수천~1만 파일)로 커진 기기에서 이 작업이 오래 묶여 화면이 멈췄고,
  취소된 선조회 작업이 `try? await diskCache.storeBlock`으로 비운 뒤 캐시를 다시 채울
  수도 있었습니다.
  - `clear()`는 이제 캐시 폴더를 같은 볼륨의 옆 폴더(`.<이름>-trash-<uuid>`)로 **통째로
    옮기고**(순간 이동) 새 빈 폴더를 만들어 `settings.json`만 다시 쓴 뒤, 옛 폴더 삭제는
    전용 `DispatchQueue`(utility)에 맡기고 바로 반환합니다(파일 수와 무관한 O(1)).
    설정·캐시 항목이 아닌 파일(메모 등)은 새 폴더로 되돌려 남깁니다. 이동이 실패할 때만
    예전처럼 항목별로 지웁니다. 지난 실행에서 남은 옛 폴더는 저장소를 만들 때
    백그라운드에서 치웁니다.
  - `scanEntries()`·`cachedBlock()`의 심볼릭 링크 판별은 `attributesOfItem`의
    `.type == .typeSymbolicLink`로 바꿔 파일마다 예외를 만들던 호출을 없앴습니다.
  - `BlockCachingMediaDataProvider`에 비우기 세대(`cacheGeneration`)를 두어, 비우기 전에
    시작한 요청이 끝나도 디스크·메모리 캐시에 다시 쓰지 않습니다(저장 직후 세대가 바뀌면
    방금 쓴 블록을 지웁니다). `removeAllCachedBlocks()`가 세대를 올리고 선조회를 취소합니다.
  - 설정 화면은 비우는 동안 스피너를 보이고, 끝나면 "재생 캐시를 모두 비웠어요." 안내를
    가볍게 표시합니다.
  - 테스트: `PlaybackCacheClearTests` 5개(폴더 교체 즉시 반환·백그라운드 삭제·메모 파일 유지·
    설정 유지·재열기·없는 폴더·연속 비우기·남은 옛 폴더 정리), `BlockCacheClearRaceTests`
    1개(비우는 중이던 원본 읽기가 끝나도 캐시가 다시 채워지지 않음).
- 검증: `VaultCore` 287개·`VaultMedia` 69개 테스트 통과(Linux Swift 6.0.3),
  `swiftformat --lint .` 0/330, `swiftlint lint --strict --no-cache` 위반 0.
  VaultUI(UIKit/SwiftUI) 부분은 Linux에서 구문 검사만 가능해 macOS CI·Release 아카이브
  빌드로 확인합니다.

### 상단 막대 꺼내기 쓸어내리기 영역을 화면 위쪽 절반으로 확대 (1.0.9, 2026-12-21)

- 실기기(1.0.8) 보고: 상단 바를 숨긴 뒤 다시 꺼내려고 화면 맨 위 끝에서 아래로 쓸면
  iOS 시스템 알림 센터가 함께 내려왔습니다(`IMG_0709.jpg`). 원인은 숨긴 막대를 꺼내는
  시작 영역이 화면 맨 위 가장자리 132pt 안팎에 묶여 있어, 사용자가 상태 표시줄을 건드려야
  했던 것입니다.
- `VaultCore/ViewerChromeSwipe`의 숨긴 막대 꺼내기 영역을 **화면 위쪽 절반**(화면 높이의 0.5)으로
  넓히고, 맨 위쪽은 시스템 상태 표시줄·알림 센터 가장자리와 겹치지 않도록 비워 둡니다.
  - 위쪽 경계 `showZoneTopEdge(safeAreaTop:) = max(안전 영역 위쪽, 24pt)`: 세로 화면에서는
    상태 표시줄·다이나믹 아일랜드 아래(안전 영역 위쪽, 예: 59~62pt)에서 시작해야 하고,
    가로처럼 안전 영역 위쪽이 0이면 맨 위 24pt를 비웁니다.
  - 아래쪽 경계 `showZoneBottomEdge(safeAreaTop:screenHeight:) = max(화면 높이 × 0.5, 위쪽 경계)`:
    화면 중앙 위쪽 아무 데서나 아래로 쓸면 꺼냅니다. 화면 높이를 모르면(0 이하) 예전
    가장자리 기준(max(안전 영역 + 64, 132))으로 되돌아갑니다.
  - 보이는 막대를 위로 쓸어 숨기는 영역(`topZoneHeight`)은 기존 그대로(세로 123pt·가로 96pt)입니다.
  - 사진 확대 중(`isZoomed`)에는 기존처럼 사진 이동에 양보합니다.
- `ChromeSwipeGesture`(`ViewerChromeSwipeView.swift`)는 창 높이를 함께 넘기고, 손을 댄 순간의
  막대 상태(`startedChromeHidden`)와 확대 상태를 기억해 쓸기 도중 상태가 바뀌어도 시작할 때의
  의도대로 판정합니다.
- `PlayerGestures.closes`는 `isChromeHidden`·화면 높이를 함께 받아, **바가 숨겨져 있을 때
  화면 위쪽 절반에서 시작한 아래 쓸기는 동영상 닫기 대신 상단 바 꺼내기(.show)에 양보**합니다.
  바가 보일 때는 기존처럼 위쪽 막대 영역 밖의 아래 쓸기로 닫습니다. 숨겨진 상태에서도
  화면 아래쪽 절반의 아래 쓸기와 왼쪽 가장자리 옆 쓸어 닫기는 그대로 동작합니다.
  `PlayerGestures`도 쓸기 시작 순간의 막대 상태를 기억해, 같은 손길에서 `.show`가 먼저
  반영되어도 동영상이 닫히지 않게 합니다. `SystemVideoPlayer`·`VLCTouchSurface`가
  `viewModel.hidesChrome`을 전달합니다.
- 테스트: `ViewerChromeSwipeTests` 9개(보이는 막대·방향·최소 거리·확대·시작 방향),
  `ViewerChromeSwipeShowZoneTests` 5개(세로/가로 위쪽 절반 경계, 상태 표시줄 제외, 낮은 절반 제외,
  화면 높이 미상 폴백, 100pt 넘는 아래 쓸기도 `.show`), `ViewerChromeSwipeGestureTests`
  (코디네이터의 위쪽 절반 시작점·상태별 영역), `MediaViewModelPlaybackTests`에 숨긴 상태
  동영상 닫기 분기 검사 추가.
- 검증: `VaultCore` 292개 테스트 통과(Linux Swift 6.0.3), 변경 파일 `swiftc -parse` 통과,
  `swiftformat --lint .` 0/330, `swiftlint lint --strict --no-cache` 위반 0.
  VaultUI(UIKit/SwiftUI)와 VaultUITests는 Linux에서 구문 검사만 가능해 macOS CI·Release
  아카이브 빌드로 확인합니다.

### 상단 바 쓸기 제스처 계층 재설계 — 막대 직접 받기·본문은 뷰어 컨테이너 인식기 (1.0.10, 2026-12-21)

- 실기기(1.0.9) 보고: 상단 바 쓸기가 여전히 동작하지 않고, 바를 내리려고 화면 위에서
  아래로 쓸면 iOS 알림 센터가 내려옵니다(`IMG_0709.jpg`).
- **원인**: 1.0.8·1.0.9가 붙인 `.gesture(ChromeSwipeGesture)`(`UIGestureRecognizerRepresentable`)는
  SwiftUI가 관리하는 제스처 호스트 뷰에 인식기를 다는데, 사진·동영상 본문은
  `TabView(.page)`의 스크롤 뷰·`ZoomingImageScrollView`(`UIScrollView`)·`AVPlayerViewController`·
  VLC의 `UIView`처럼 UIKit 뷰로 그려집니다. 이 본문 위로 들어온 손길은 SwiftUI 제스처
  호스트를 거치지 않아 인식기의 `shouldReceive`가 불리지 않았고, 그래서 막대 숨기기·꺼내기가
  본문 위에서 동작하지 않았습니다. 1.0.7의 `UIWindow` 인식기는 손길은 받았지만 숨긴 막대를
  꺼내는 시작 영역이 알림 센터가 가져가는 맨 위 가장자리(세로 123pt·가로 64pt)에 묶여 있었고
  시작 판정이 순간 속도에 기댔습니다. 1.0.9는 꺼내기 영역만 위쪽 절반으로 넓혔을 뿐
  손길이 인식기에 닿지 않는 원인은 그대로였습니다.
- **수정 — 세 겹으로 보장**:
  1. **`ViewerTopBar` 자체에 SwiftUI `DragGesture(minimumDistance: 12)`**: 막대 전체를
     `.contentShape(Rectangle())`로 손길 영역으로 만들고 `.highPriorityGesture`로 붙여,
     막대 위(단추 포함)를 위로 쓸면 다른 무엇에도 막히지 않고 `hidesChrome = true`가 됩니다.
     최소 이동 12pt 뒤에만 인식하므로 막대 단추·메뉴 누르기는 그대로 동작합니다.
  2. **막대 주변 투명 스트립(`topBarSwipeStrip`)**: 막대가 보이는 동안 위쪽 영역
     (`ViewerChromeSwipe.topZoneHeight`, 세로 123pt·가로 96pt)만큼 `Color.clear` +
     `contentShape(Rectangle())`의 SwiftUI `DragGesture` 스트립을 막대 뒤에 깔아, 막대 바로
     아래 여백에서 시작한 위로 쓸기와 빈 곳 누르기(숨기기)도 UIKit 본문에 막히지 않게 했습니다.
     사진을 확대한 동안에는 `allowsHitTesting(false)`로 사진 이동에 맡깁니다.
  3. **뷰어 컨테이너 UIKit 팬 인식기(`ViewerChromeSwipeProbe: UIViewRepresentable`)**:
     `ChromeSwipeGesture`(`UIGestureRecognizerRepresentable`)를 대신해, 표지 뷰가 화면에 붙으면
     **창(window)이 아니라 이 뷰어를 담은 컨테이너 뷰**(표지 뷰에서 창 직전까지 올라간 가장
     바깥 조상 뷰)를 찾아 `UIPanGestureRecognizer`를 직접 답니다. 컨테이너 뷰는 `TabView` 페이지·
     확대 스크롤 뷰·`AVPlayerViewController`·VLC 화면을 모두 품는 실제 UIKit 조상이라
     본문에서 시작한 손길도 `shouldReceive`·`shouldBegin`으로 그대로 받습니다. 화면에서
     빠지거나 뷰어가 닫히면(`dismantleUIView`) 인식기를 뗍니다.
     - 보일 때: 위쪽 영역(세로 123pt·가로 96pt)에서 시작한 위로 쓸기 → 숨김.
     - 숨겼을 때: 상태 표시줄 아래 ~ 화면 위쪽 절반(세로 59~437pt, 가로 24~196.5pt)에서
       시작한 아래로 쓸기 → 다시 보임. 맨 위 베젤을 건드리지 않아 알림 센터가 내려오지 않습니다.
     - 다른 팬 제스처(페이지 넘기기·확대 스크롤·동영상 쓸어 닫기·AVPlayer 내부)보다 먼저 보고
       (`shouldBeRequiredToFailBy`), `cancelsTouchesInView = false`로 단추·탭을 막지 않습니다.
       방향이 가로이거나 현재 상태와 반대면 즉시 양보합니다(`ViewerChromeSwipe.begins`).
- **판정 헬퍼**: `VaultCore/ViewerChromeSwipe.barSwipe(translation:isChromeHidden:)` 추가 —
  막대·스트립 위 DragGesture용으로 시작점 재검사 없이 최소 이동 20pt·세로 우세 1.2배·방향만 봅니다.
- 테스트: `ViewerChromeSwipeBarTests` 2개(막대 위로 숨김/아래로 보임·반대 방향 무시, 최소 거리·
  세로 우세 경계), `ViewerChromeSwipeGestureTests`를 새 `ViewerChromeSwipeProbe.Coordinator`에 맞춤.
- 검증: `VaultCore` 294개 테스트 통과(Linux Swift 6.0.3), 변경 파일 `swiftc -parse` 통과,
  `swiftformat --lint .` 0/330, `swiftlint lint --strict --no-cache` 위반 0.
  VaultUI(UIKit/SwiftUI)와 VaultUITests는 Linux에서 구문 검사만 가능해 macOS Release 아카이브
  빌드로 확인합니다.

### 상단 바 위로 쓸기 대각선 허용·페이지 넘김 차단, 숨긴 막대 복귀 손잡이 (1.0.11, 2026-12-21)

- 실기기(1.0.10) 보고: “폰 바깥을 긁으면서 화면안으로 손가락을 들어오게 하면 아이폰 기본창이
  뜨고, 살짝 아래에서 긁어서 내려오면 잘 내려오고 반대(위로 쓸기)도 올라갑니다. 그런데
  반대는 손가락 조금만 잘못해도 다음 사진이나 동영상으로 넘어가버립니다.”
- **원인 ① — 대각선 위로 쓸기가 판정에서 빠져 페이지 넘기기에 뺏김**: `ViewerChromeSwipe.begins`가
  `|dy| > |dx|`를, `action`·`barSwipe`가 `|dy| > |dx| × 1.2`를 요구해 손가락이 조금만 옆으로
  기울어도 바 쓸기가 실패했습니다. 실패하면 `TabView(.page)` 스크롤 뷰의 팬이 그대로 페이지를
  넘겼습니다. 또한 보이는 막대 영역(`topZoneHeight`)이 세로 123pt·가로 96pt로 막대 바로 아래
  여백이 좁았습니다.
  - `ViewerChromeSwipe`: 엄격한 `verticalDominance`(1.2배) 대신 대각선 허용 비율 `diagonalRatio`
    0.65를 씁니다. 세로 이동이 가로 이동의 0.65배 이상이면 대각선이어도 `begins`가 시작하고
    `action`이 바 숨김/보임으로 판정합니다. 숨김은 `hideMinimumDistance` 12pt(`dy < -12`),
    꺼냄은 `minimumDistance` 20pt부터 받습니다. 막대·손잡이의 `DragGesture`용
    `barSwipe`는 `barMinimumDistance` 12pt·`barDiagonalRatio` 0.6을 씁니다(`translation.height < -12`).
    보이는 막대 영역은 `barAllowance` 100·`minimumTopZone` 100으로 넓혀 세로 159pt(상태 표시줄
    아래 ~ 상단 160pt 안팎)·가로 100pt까지 받습니다. 화면 높이를 모를 때 숨긴 막대 꺼내기 폴백은
    `max(안전 영역 위쪽 + 100, 132)`입니다.
  - `ViewerChromeSwipeProbe.Coordinator`: 컨테이너 안의 `UIScrollView.panGestureRecognizer`들
    (특히 `TabView(.page)` 페이지 넘김 스크롤 뷰)에 `require(toFail: 바 인식기)`를 걸어, 바 쓸기가
    잡히면 같은 손길이 페이지 넘김으로 이어지지 않게 했습니다. 확대한 사진을 옮기는
    `ZoomingImageScrollView`는 타입으로 구분해 제외합니다. 손길을 받기 전(`shouldReceive`)과
    레이아웃·표시 갱신 때마다 다시 훑어 뒤늦게 생성된 스크롤 뷰도 묶고, 스크롤 뷰 팬과는
    동시 인식(`shouldRecognizeSimultaneouslyWith`)을 허용하지 않습니다.
  - `ViewerTopBar`·`topBarSwipeStrip`의 `DragGesture`도 같은 `barSwipe` 판정을 쓰므로 손가락이
    살짝 비틀어진 위로 쓸기도 바만 깔끔히 숨깁니다.
- **원인 ② — 베젤 바깥 터치는 iOS가 가로채 알림 센터가 내려옴**: 앱이 OS 제스처를 막을 수
  없으므로, 사용자가 베젤까지 손가락을 올리지 않아도 되게 보강했습니다. 막대가 숨겨진 동안
  상태 표시줄 바로 아래 가운데(`safeAreaTop + 6pt`)에 아주 작고 은은한 반투명 알약
  (보이는 모양 36x4pt, 탭 영역 96x44pt)을 둡니다(`viewerChromeGrabHandleOverlay`). 탭하거나
  아래로 쓸면(`barSwipe(isChromeHidden: true) == .show`) 즉시 막대가 돌아오고, 바가 보이면
  사라집니다. 기존처럼 상태 표시줄 아래 ~ 화면 위쪽 절반 아무 곳에서 아래로 쓸어도 꺼내지며,
  그 아래 쓸기도 대각선 허용폭을 넓혔습니다. 사진의 한 번 누르기(`ZoomableImageView.onTap`),
  동영상의 플레이어 탭(`SystemVideoPlayer.onTap`·`VLCTouchSurface.onTap`)은 `hidesChrome`을
  토글하므로 손잡이 탭(막대 보이기)과 충돌하지 않습니다.
- 테스트: `VaultCoreTests/ViewerChromeSwipeTests` — 위쪽 영역 159/100pt, 대각선 위로/아래로 쓸기
  (`testDiagonalUpSwipeInTopZoneHidesBarInsteadOfPaging`), 시작 방향 대각선 허용, `barSwipe` 최소
  12pt·0.6배, 화면 높이 미상 폴백 159/132. `VaultUITests/ViewerChromeSwipeGestureTests` —
  코디네이터의 위쪽 영역·대각선 `allowsBegin`, `deferredScrollViews`가 `ZoomingImageScrollView`를
  빼는지 검사.
- 검증: `VaultCore` 295개 테스트 통과(Linux Swift 6.0.3), 변경 파일 `swiftc -parse` 통과,
  `swiftformat --lint .` 0/330, `swiftlint lint --strict --no-cache` 위반 0.
  VaultUI(UIKit/SwiftUI)와 VaultUITests는 Linux에서 구문 검사만 가능해 macOS Release 아카이브
  빌드로 확인합니다.
- 버전 1.0.11(빌드 102).

### 시스템 플레이어 기본 컨트롤과 위쪽 막대 겹침 수정 (1.0.12, 2026-12-21)

- 실기기(1.0.11) 보고: 동영상 화면에서 `AVPlayerViewController`의 기본 상단 컨트롤
  (X·PiP·AirPlay·음소거)과 뷰어의 위쪽 막대(`ViewerTopBar`)가 같은 자리에 겹쳐
  글자와 단추가 가려졌습니다(`IMG_0712.jpg`, 화면 녹화). 가로로 돌리면 기본 컨트롤이
  저절로 떠 위쪽 막대와 포개졌고, 세로에서도 한 번 누르면 위쪽 막대와 기본 컨트롤이
  제각각 뜨고 지면서 서로 겹치거나 토글 상태가 어긋났습니다. VLC 화면은 앱이 그린
  조절 막대 하나만 써서 문제가 없었습니다.
- **원인**: `SystemVideoPlayer`의 `AVPlayerViewController`는 `showsPlaybackControls = true`로
  기본 재생 컨트롤을 켜 두었는데, 이 컨트롤은 뷰어 상태(`hidesChrome`)와 따로 움직이며
  회전·탭 때 자기 상단 단추(X·PiP·AirPlay·음소거)를 위쪽 막대와 같은 자리에 그립니다.
  위쪽 막대도 탭으로 따로 숨고 나와 두 겹의 상단 막대가 겹쳤습니다. `showsPlaybackControls`는
  화면에 떠 있는 동안 껐다 켜는 용도가 아니어서(Apple 문서: 켜고 끄면 UI 요소를 만들고
  부숩니다) 상태에 맞춰 토글하는 방식은 쓸 수 없습니다.
- **수정 — 기본 컨트롤을 끄고 앱의 조절 막대 하나로 통일**:
  - `MediaViews+Players.swift`의 `SystemVideoPlayer`는 `AVPlayerViewController` 대신
    영상만 그리는 `VideoPlayerLayerView`(`AVPlayerLayer`) UIView를 씁니다
    (`videoGravity`는 기존처럼 화면 크기 설정을 따름). 시스템 기본 재생 컨트롤이 아예
    없으므로 회전·탭과 무관하게 위쪽 막대와 겹칠 일이 없습니다.
  - **`VideoPlayerControls`**(`VideoPlayerControls.swift`, VaultUI)를 추가했습니다. VLC 화면의
    `VLCPlayerControls`와 같은 모양·동작으로, `hidesChrome`을 그대로 따라 위쪽 막대와 함께
    숨고 나오며(탭 토글·10초 자동 숨김·쓸어 숨기기/꺼내기 연동) 다음을 담당합니다.
    - 가운데 재생/일시정지, 10초 뒤로·앞으로
    - 아래 재생 위치 막대(지난 시간·남은 시간, 막대 어디를 눌러도 그 위치로 이동)
    - 배속 메뉴(0.5~2배, 기존 `PlaybackPreferences.supportedRates`·`viewModel.setRate`)
    - 음소거 단추(`MediaStreamPlayer.setMuted`, 화질을 바꿔 플레이어를 새로 열어도 유지)
    - AirPlay 기기 선택(`AVRoutePickerView`, 동영상용이라 `prioritizesVideoDevices = true`)
    - 화면 속 화면 단추(`AVPictureInPictureController(playerLayer:)`). `VideoPictureInPicture`
      (`VideoPictureInPicture.swift`)가 `AVPlayerLayer`에 연결하고, PiP 시작·종료 상태를
      `AVPictureInPictureControllerDelegate`(`nonisolated` 메서드로 받아 메인 액터에서 반영)로
      추적합니다. 앱을 내릴 때 저절로 PiP로 넘어가는
      `canStartPictureInPictureAutomaticallyFromInline = true`도 그대로 유지합니다.
      PiP가 떠 있는 동안 인라인 영상이 비므로 가운데에 "화면 속 화면에서 재생 중" 안내를 보여 줍니다.
  - 작은 화면(미니 플레이어)에서는 기존처럼 조절 막대를 띄우지 않습니다(`isMiniPlayer`).
  - **가로 화면 안전 영역**: `viewerTopBarOverlay`의 `ViewerTopBar`에 `proxy.safeAreaInsets`의
    좌우 값을 더해, 가로에서 다이나믹 아일랜드·베젤 쪽에 닫기·동작 단추가 걸치지 않게 했습니다.
    조절 막대는 기존 VLC 막대처럼 가로(`verticalSizeClass == .compact`)에서 좌우 64pt·아래 44pt,
    세로에서 좌우 20pt·아래 96pt를 비웁니다.
  - `MediaStreamPlayer`에 `isMuted`/`setMuted(_:)`를 추가하고 새로 만든 `AVPlayer`에도 적용합니다.
  - `VLCVideoPlayer`·`VLCPlayerControls`는 바꾸지 않았습니다.
- 검증: `VaultCore` 295개·`VaultMedia` 69개 테스트 통과(Linux Swift 6.0.3), 변경 파일
  `swiftc -parse` 통과, `swiftformat --lint .` 0/332, `swiftlint lint --strict --no-cache` 위반 0.
  VaultUI(UIKit/SwiftUI·AVKit) 부분은 Linux에서 구문 검사만 가능해 macOS Release 아카이브 빌드로 확인합니다.
- 버전 1.0.12(빌드 103).

### PiP 싱크·복귀 버그 수정, 플레이어 조절 막대 유리 디자인, 사진 앱 저장 확인·취소 (1.0.13, 2026-12-21)

- 실기기(1.0.12) 보고: 위쪽 막대 겹침은 해결됐지만 ① 플레이어 조절 막대가
  밋밋한 반투명 검은 박스로 바뀌어 디자인이 떨어졌고, ② PiP(화면 속 화면)를 쓰는
  동안과 원래 영상으로 복귀할 때 **싱크가 밀리거나 넘어가는** 심각한 버그가 새로
  생겼습니다(1.0.11의 `AVPlayerViewController`에서는 없던 문제). ③ 동영상을 사진 앱에
  저장할 때 묻지 않고 바로 복호화·복사하며, 진행 중에 멈출 방법이 없었습니다.
- **PiP 원인 분석** (`VideoPictureInPicture`·`MediaViews+Players`·`MediaStreamPlayer`·`MediaViewModel`):
  - 1.0.12는 `AVPictureInPictureController(playerLayer:)`를 쓰면서 델리게이트의
    `pictureInPictureController(_:restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:)`와
    종료 전(`willStop`) 알림을 구현하지 않았습니다. Apple 문서: 이 복귀 알림을 구현하지 않으면
    PiP 창의 "앱으로 복귀"를 눌렀을 때 AVKit 기본 동작으로 재생이 끊기고, PiP 창에서 바뀐
    재생 상태·위치가 앱에 전달되지 않습니다. AVPlayerLayer는 PiP가 떠 있는 동안 프레임 공급이
    멈추므로(Apple 문서), 복귀 처리가 없으면 인라인 화면이 멈춘 채 소리만 앞서 나가고 뒤늦게
    영상이 따라 뛰는(싱크 밀림·점프) 증상이 납니다.
  - PiP 창의 재생/일시정지 단추는 `AVPlayer`를 직접 움직여 뷰 모델의 `isPlaying`·`position`과
    어긋났습니다. 뒤처진 `position`을 기준으로 `setPlaying(true)`가 다시 시크하던 경로
    (`abs(playerSeconds - viewModel.position) > 1`)가 원래 화면 복귀 시 위치를 되돌리는
    점프의 원인이 될 수 있어, 플레이어가 끝에 머물러 있을 때만 처음으로 옮기도록 바꿨습니다.
  - `AVAudioSession` 모드를 `.default`로 두어 동영상 재생 세션(`.moviePlayback`)과 달랐고,
    PiP에서 다시 재생할 때 쓰는 `AVPlayer.defaultRate`를 맞추지 않아 고른 배속이 풀렸습니다.
- **PiP 수정**:
  - `VideoPictureInPicture`를 다시 썼습니다. `AVPictureInPictureControllerDelegate`의
    시작(willStart·didStart)·실패·종료(willStop·didStop)·**복귀(restore)** 를 모두 받아,
    복귀 요청이 오면 그 자리에서 원래 영상 화면을 되돌리고(작은 화면이면 뷰어를 다시 열고,
    위쪽 막대를 보이고, 플레이어의 실제 재생 위치·상태를 뷰 모델에 맞춤)
    `completionHandler(true)`를 즉시 알립니다(`MainActor.assumeIsolated` — AVKit은 메인 스레드에서 부름).
    PiP가 아직 준비되지 않았으면 2초까지 짧게 기다렸다가 한 번 시작하고, 레이어·플레이어가
    바뀌면(화질 변경) 컨트롤러를 새로 연결하며, 뷰어가 닫히면(`dismantleUIView`) 떠 있던 PiP를 정리합니다.
  - `MediaStreamPlayer`: PiP가 떠 있는 동안(`observesExternalPlayback`) 시간 관찰 주기마다
    플레이어의 실제 `timeControlStatus`를 뷰 모델에 반영하고(`syncPlaybackState(isPlaying:)`),
    PiP 종료·복귀 시 `syncFromPlayer(viewModel:)`로 위치와 재생 여부를 한 번에 맞춥니다.
    새 플레이어에 `defaultRate = effectiveRate`, `automaticallyWaitsToMinimizeStalling = true`,
    오디오 세션 `.playback` + `.moviePlayback` 모드를 적용합니다.
  - `MediaViewModel.syncPlaybackState(isPlaying:)`를 추가했습니다(`seekCount`를 올리지 않아
    플레이어를 다시 옮기지 않고, 멈추면 이어보기 위치를 남김).
  - `SystemVideoPlayer.updateUIView`는 플레이어가 바뀌면 PiP 컨트롤러도 새 플레이어에 연결합니다.
- **디자인: 방향 비교 후 직접 조절 막대를 유리 재질로 개선(방향 2 선택)**
  - 방향 1(`AVPlayerViewController`의 기본 컨트롤을 다시 켜기)은 재검토 결과 쓸 수 없었습니다:
    기본 컨트롤의 X 닫기 단추와 상단 단추(X·PiP·AirPlay·음소거)를 개별로 숨기는 공개 API가 없어
    `ViewerTopBar`와 겹침이 다시 생기고, 위쪽 막대를 동영상에서 통째로 없애면 화질·재생 설정·
    사진 앱 저장·공유·내려받기·항목 정보 같은 앱 동작을 쓸 길이 사라집니다. 플레이어 프레임을
    위쪽 막대로 줄이면 전체 화면 영상이 편지함처럼 작아져 부자연스럽습니다.
  - 그래서 방향 2로 가되, `VideoPlayerControls`를 iOS 시스템 플레이어에 가깝게 다시 디자인했습니다:
    화면 전체를 덮던 검은 반투명 판 대신 위아래 가장자리만 부드럽게 어둡히는 그라데이션,
    가운데 재생/일시정지는 76pt 재질 원형 단추와 54pt 10초 건너뛰기 원형 단추(얇은 테두리·부드러운 그림자),
    아래쪽은 `.ultraThinMaterial` 둥근 패널 하나에 재생 위치 막대(진행 채움·원형 손잡이, 막대 어디를
    눌러도 이동, VoiceOver 조절 동작)와 지난/남은 시간·배속·음소거·AirPlay·PiP 단추를 모았습니다.
    PiP가 떠 있을 때의 "화면 속 화면에서 재생 중" 안내도 같은 재질 캡슐입니다.
- **사진 앱에 저장 확인·진행 중 취소**:
  - 상단 바와 내비게이션 막대의 "사진 앱에 저장"은 이제 바로 실행하지 않고
    "사진 앱에 저장할까요?" 확인 창을 띄웁니다. 파일 이름과 크기, 복호화·복사 안내를 보여 주고
    "사진 앱에 저장"/"취소"를 묻습니다. 취소하면 아무 작업도 시작하지 않습니다.
  - 저장 중에는 화면 위쪽에 진행률(`saveProgress`)과 **취소** 단추가 있는 배너를 보여 줍니다.
    취소하면 `MediaViewModel.cancelSaveToPhotos()`가 작업을 취소하고, 사진 보관함에 넘기기 전에
    `Task.checkCancellation()`으로 중단하며(앱 계층 `saveItemToPhotos`·`writePlainFile`·`readChunk`),
    복호화한 임시 파일을 즉시 지우고 `CancellationError`로 알립니다. 화면은 실패 알림 대신
    "저장을 취소했어요" 안내를 띄워 오류처럼 보이지 않습니다.
  - `MediaActions.saveToPhotos`가 진행률 콜백(`onProgress: 0...1`)을 받도록 바꿨고,
    `MediaViewModel`에 `saveProgress`·`saveOutcome`(`PhotoSaveOutcome`: saved/cancelled/failed)·
    `startSaveToPhotos()`·`cancelSaveToPhotos()`를 추가했습니다. 뷰는 `saveOutcome` 변화로
    "저장했어요"/"저장을 취소했어요"를 구분해 띄우고, 실패는 기존 오류 알림으로 보여 줍니다.
  - `VaultUITests/MediaViewModelSaveTests`: 진행률·저장 성공 결과, 진행 중 취소가 `.cancelled`로
    끝나고 오류 문구가 남지 않는지, 어댑터가 취소를 던진 경우를 추가했습니다(새 시그니처에 맞춰 기존 시험 갱신).
- 검증: `VaultCore` 295개·`VaultMedia` 69개 테스트 통과(Linux Swift 6.0.3), 변경 파일
  `swiftc -parse` 통과, `swiftformat --lint .` 0/332, `swiftlint lint --strict --no-cache` 위반 0.
  VaultUI(UIKit/SwiftUI·AVKit)와 VaultUITests는 Linux에서 구문 검사만 가능해 macOS Release 아카이브
  빌드와 실기기 테스트로 확인합니다.
- 버전 1.0.13(빌드 104).

### PiP 반복 버그·자가 복구(플랜 B)·백그라운드 재생/검은 화면 수정 (1.0.14, 2026-12-22)

- 실기기(1.0.13) 보고:
  ① PiP가 한두 번은 괜찮지만 세 번 이상 이어 가면(가끔 두 번 만에) 다른 영상이 재생되거나
  타임라인이 엉뚱하게 어긋납니다.
  ② 앱을 백그라운드로 보내도 동영상 재생(소리)이 이어지지 않습니다.
  ③ 시청 중 백그라운드로 보냈다가 돌아오면 소리는 들리는데 화면이 검게 남습니다.
  추가 요청: 개선 뒤 생길 후속 버그까지 막고, 예기치 못한 AVKit/iOS 버그를 피할 플랜 B까지.
- **원인 분석** (`VideoPictureInPicture`·`MediaViews+Players`·`MediaStreamPlayer`·`MediaViewModel`·`MediaViews+Gallery`·`MiniVideoPlayer`·`VideoPlayerLayerView`):
  - **PiP 반복 뒤 다른 영상·어긋난 타임라인**: 1.0.13은 콜백을 콜백을 보낸 항목·플레이어·세션 세대와
    대조하지 않았습니다. `MediaStreamPlayer`의 `generation`은 인스턴스마다 별개라, 갤러리를 넘겨
    이전 영상의 `VideoPlayerView`(플레이어·PiP)가 내려가고 새 영상의 `VideoPlayerView`가 올라오는
    사이에 두 인스턴스가 같은 `MediaViewModel`에 동시에 붙어 있었습니다.
    - 이전 영상의 0.5초 시간 관찰(`syncPlaybackPosition`)·길이(`duration = …`)·재생 여부
      (`syncPlaybackState`)가 새 영상의 `position`/`duration`/`isPlaying`을 덮어썼고, 그 값이 새
      플레이어의 시크 위치가 되어 타임라인이 튀었습니다.
    - 이전 영상 PiP의 `restoreUserInterfaceForPictureInPictureStop`은 `viewModel.isPlayable`만 보고
      (새 영상도 재생 가능) `true`를 돌려줘 새 화면을 되돌린 채 이전 플레이어 시간을 새 영상에 썼고,
      불려 있던 `AVPictureInPictureController`가 같은 `VideoPictureInPicture` 인스턴스의 단일
      `handle(event)`로 늦은 willStop/didStop을 보내 새 세션의 `isActive`·`observesExternalPlayback`을
      흔들었습니다.
    - `MediaViewModel.playbackDidEnd()`가 직전 위치 값으로 다음 영상(`.playNext`)이나 끝으로
      넘기면서 "다른 영상이 재생"되는 경로도 열려 있었습니다.
    - `attach`가 새 컨트롤러를 만들 때 이전 컨트롤러를 끊지 않고 `delegate`를 닮아 둔 채 교체했고,
      연속 누르기에서 `startPictureInPicture()` 요청이 겹칠 수 있었습니다.
  - **백그라운드 재생 소실**: 1.0.12에서 `AVPlayerViewController`를 버리고 `AVPlayerLayer`로 직접 그리면서
    `AVPlayer.audiovisualBackgroundPlaybackPolicy`를 설정하지 않았습니다(기본 `.automatic`). Apple 문서대로
    영상을 표시하는 플레이어는 백그라운드에서 자동 일시정지되므로, `.continuesIfPossible`과 백그라운드에서
    레이어 분리가 필요했습니다. `AVAudioSession` `.playback`/`.moviePlayback`, `UIBackgroundModes` `audio`는
    이미 `project.yml`과 `MediaStreamPlayer`에 있었습니다.
  - **복귀 뒤 검은 화면(소리만)**: 배경에서 `AVPlayerLayer`의 영상 표면이 회수되거나 플레이어가 분리된 뒤
    앞으로 나와도 `playerLayer.player`를 다시 붙이는 경로가 없었습니다(화질 변경 등으로 플레이어가 바뀔 때만
    `updateUIView`가 다시 붙였음).
- **수정 — 세대(itemID + generation) 가드(Defense-in-depth)**:
  - `VaultCore/PlaybackSessionCore.swift`(신규)에 `PlaybackSessionToken`·`PlaybackSessionGuard`·
    `PlaybackHealthEvaluator`·`PictureInPictureSession`·`VideoSurfaceState`를 추가했습니다(Linux 단위 시험 대상).
  - `MediaViewModel`이 `playbackSession`을 관리하고 항목이 바뀌거나(`open`·`next`·`previous`·`goTo`·`close`)
    스트림 주소가 바뀌면(화질 변경·다시 불러오기) 새 세대를 엽니다. `syncPlaybackPosition`·`syncPlaybackState`·
    `reportDuration`·`reportPlaybackFailure`·`useFallbackPlayback`의 토큰 판 `…(token:)`를 추가하고,
    기존 무토큰 API는 기존 호출자(목 시험·VLC)용으로 남겨 두었습니다.
  - `MediaStreamPlayer`는 항목 ID·세션 토큰·스트림 주소(`boundItemID`/`boundToken`/`boundURL`)에 묶이고,
    0.5초 시간 관찰·길이 알림·시크·재생 상태·PiP 복귀 콜백마다 토큰과 실제 `AVPlayerItem.asset` 주소를
    대조합니다. 묶이지 않은 플레이어는 다음 콜백에서 소리를 멈추고 해제됩니다. 재생 세대나 주소가 바뀌면
    `mediaStreamPlayback`의 `.task(id: PlaybackStreamBinding(url:generation:))`이 다시 돌아 새 플레이어를
    만듭니다.
  - `VideoPictureInPicture`는 컨트롤러를 붙일 때마다 `PictureInPictureSession` 세대를 올리고, 옵저버가
    세대를 들고 와 세대가 다르면 시작·종료·복귀 알림을 모두 무시합니다. 레이어·플레이어가 바뀌면 이전
    컨트롤러의 delegate를 먼저 끊습니다. 연속 누르기에서 시작 요청이 겹치지 않고(`toggle()`이
    `.cancelPendingStart`를 돌려주고 AVKit이 늦게 시작하면 didStart 직후 멈춤), 이전 항목의 PiP 복귀는
    `streamPlayer.isBound(to:)`가 거절합니다.
  - `VideoPlayerView`는 `itemID`를 받아 뷰가 다른 항목으로 재사용되면 PiP 세션을 끊고, 앱 화면의
    영상 페이지(`PhotoGalleryView`)·작은 화면(`MiniVideoPlayer`) 모두 해당 항목 ID를 넘깁니다.
    한 번에 현재 항목 세션의 플레이어·PiP만 살아 있게 되어 인접/이전 페이지가 소리나 시간을 건드리지 못합니다.
- **수정 — 자가 복구(플랜 B)**:
  - `PlaybackHealthEvaluator.evaluateBinding`: 이전 세대·항목 불일치는 즉시 해제(`.releaseStale`),
    플레이어 자산 주소나 스트림 주소가 다르면 현재 항목·위치로 재바인딩(`.rebind`).
  - `evaluateTimeline`: `NaN`·무한·음수(`.invalidTime`), 길이를 0.25초 넘게 벗어남(`.outOfRangeTime`),
    PiP 복귀 직후 마지막 동기화 위치에서 `경과 시간 × 배속 + 3초` 넘게 뛴 경우(`.restoreJump`)를 잡아
    잘못된 재생을 즉시 멈추고(pause) 신뢰 위치로 시크·재개하거나 플레이어를 새로 묶습니다. 오래 PiP를 켜 둔
    정상 진행은 경과 시간으로 허용해 오탐하지 않습니다.
  - 자가 복구 횟수·이유·안내(`selfHealCount`·`recoveryCount`·`lastRecoveryReason`·`recoveryNotice`)를
    `MediaViewModel`에 두고, 복구 순간 화면 위에 2.5초 안내 캡슐을 띄웁니다.
  - **사용자용 플랜 B**: 재생 설정 시트와 PiP 중 중앙 영역에 **"재생 문제 복구 (재동기화)"** 단추를
    추가했습니다. `MediaViewModel.recoverPlayback()`이 현재 항목·위치·재생 여부를 유지한 채 세대를 새로 열어
    플레이어·PiP를 완전히 새로 묶고(주소가 비었으면 다시 불러옴), `recoveryCount` 변화를 본 뷰가
    `AVPlayerLayer`에 플레이어를 다시 붙입니다. 재생 설정 시트의 **"PiP 안전 모드"** 토글
    (`PlaybackPreferences.pipSafeMode`, 기본 꺼짐)은 자동 PiP(`canStartPictureInPictureAutomaticallyFromInline`)와
    주기적 외부 재생 추적을 끄고 PiP가 끝날 때마다 위치를 맞춘 뒤 깨끗한 플레이어로 다시 묶습니다.
- **수정 — 백그라운드 재생 복구·검은 화면 방지**:
  - `MediaStreamPlayer`가 새 `AVPlayer`마다 `audiovisualBackgroundPlaybackPolicy = .continuesIfPossible`을
    설정하고, 재생 준비와 레이어 재연결 때 `AVAudioSession`을 `.playback`/`.moviePlayback`으로 활성화합니다
    (`UIBackgroundModes: [processing, audio]` 확인).
  - `SystemVideoPlayer.Coordinator`가 `VideoSurfaceState`로 배경·포그라운드·PiP를 관리합니다:
    `didEnterBackground`에서 PiP가 떠 있지 않으면 `playerLayer.player = nil`로 떼어 내 오디오만 계속 재생,
    `willEnterForeground`/`didBecomeActive`에서 `playerLayer.player`를 다시 붙이고 레이아웃을 갱신,
    `didBecomeActive`에서 상태와 다르게 비어 있는 레이어도 다시 붙입니다. PiP가 활성(`willStart`·`didStart`)이면
    레이어를 떼지 않고, 배경 알림이 먼저 와 떼어 둔 뒤 자동 PiP가 시작되면 `willStart`에서 레이어를 다시 붙입니다.
    배경 중 PiP가 끝나면 다시 떼고, 복구 요청은 상태와 무관하게 레이어와 PiP 연결을 새로 맞춥니다.
- **시험**:
  - `VaultCoreTests/PlaybackSessionCoreTests`: 세대 토큰 거절, 바인딩·타임라인 자가 점검(무효 시간·범위 이탈·
    복귀 점프·긴 배경 진행·배속), PiP 5회 반복·연속 토글·이전 세대 콜백 무시·항목 전환 뒤 이전 세션 격리(3회 반복),
    5회 PiP 사이클 외부 틱 시뮬레이션, 영상 표면 배경↔복귀·PiP 중 배경/복귀·자동 PiP 순서·복구 재연결·
    플레이어 교체, `PlaybackPreferences.pipSafeMode` 왕복·예전 저장값 호환까지 16개 시험.
  - `VaultUITests/MediaViewModelPiPTests`: 이전 항목 토큰 콜백 거절, `recoverPlayback()` 세대 갱신·상태 유지,
    자가 재동기화 보정·재바인딩 토큰 검증, PiP 안전 모드 저장·복원 (4개).
- 검증: `VaultCore` 312개(신규 16 포함)·`VaultMedia` 69개 테스트 통과(Linux Swift 6.0.3), 변경 파일
  `swiftc -parse` 통과, `swiftformat --lint .` 0/335, `swiftlint lint --strict --no-cache` 위반 0.
  VaultUI(UIKit/SwiftUI·AVKit)·VaultUITests는 Linux에서 구문 검사만 가능하므로 macOS 빌드
  (`release-ipa.yml`)와 실기기로 확인합니다. 실기기에서 확인할 것: PiP 3회 이상 반복·연속 토글·항목 전환 뒤
  PiP, 백그라운드 오디오 지속, 복귀 뒤 검은 화면 해소, "재생 문제 복구"·"PiP 안전 모드" 동작.
- 버전 1.0.14(빌드 105).

### PiP 다른 영상 이동·타임라인 정확성·거짓 오류·터치 음량 수정 (1.0.15, 2026-12-22)

- 실기기(1.0.14) 보고: ① 인앱 PiP(작은 화면)로 내리면 다른 영상으로 바뀜(녹화: A 13초 → 내리기 →
  B 13초 0:01 → 내리기 → C 6초 0:00). ② 재생 중 "문제가 생겼어요 / 이 파일을 재생하지 못했어요" 거짓 창.
  ③ 물리 버튼 없이 터치로 음량을 조절할 수 없음(음소거만 가능). ④ 고정 체크리스트 MD 요청.
  녹화 프레임 분석: 최소화 순간 미니 창이 *다른* 영상의 0:00부터 새로 재생됨(길이도 그 영상의 것).
- **원인 — 작은 화면으로 내릴 때 이웃 영상으로 바뀜**:
  - `PhotoGalleryView`의 `TabView(selection:)` 바인딩 setter가 선택 값을 그대로
    `MediaViewModel.goTo(itemID:)`에 넘겼습니다. `TabView(.page)`는 화면이 사라지거나 크기가 바뀌는
    순간 사용자 쓸기 없이 선택 값을 이웃 페이지로 되돌려 쓰며, `fullScreenCover`가 닫힐 때(작은 화면
    으로 내리기) 그 되돌림 값이 `goTo`로 들어가 항목을 바꿨습니다(세션 토큰 갱신·위치/길이 초기화·
    주소 nil → 미니 플레이어의 `.task(id: item.id)`가 새 영상을 0:00부터 자동 재생). 1.0.14의 세대
    가드는 *이전* 세션의 콜백만 막았고, "정상 통로인 선택 값"이 현재 항목을 바꾸는 경로는 열려 있었습니다.
  - 수정: `VaultCore/GallerySwipeCore.swift`에 `GallerySwipeDirection`·`GallerySwipeDetector`·
    `GallerySwipeGate`를 추가. `PhotoGalleryView`는 페이지 넘김 스크롤 뷰의 팬 인식기를 지켜보는
    `PagerSwipeObserver`로 "손가락 가로 쓸기가 끝난 방향"만 `armGallerySwipe`로 문을 열고, 선택 값은
    `gallerySelectionChanged(to:)`가 문이 열려 있고 그 방향의 **바로 이웃 페이지**일 때만 한 번
    소비해 `goTo`합니다. `minimize`·`expand`·`close`·`requestClose`·`resetPlaybackState`는 문을 닫고
    작은 화면 상태에서는 문을 열지 않습니다.
- **수정 — 타임라인 정확성(화면 인계·스트림 재사용·자동 재생 1회)**:
  - `MediaViewModel`에 `loadedStreamTargetID`를 두어, 같은 항목·화질의 스트림이 이미 열려 있으면
    `loadCurrentContent()`가 `actions.streamURL`을 다시 부르지 않고 돌아갑니다(뷰어 재등장 때
    루프백 서버를 껐다 켜던 것이 타임라인 끊김·거짓 오류의 씨앗이었음). `setQuality`는 새 대상 ID를 기록.
  - `MediaViewModel`이 **주인 플레이어**(`playbackDriver`, weak)를 하나만 두고
    `claimPlaybackDriver`/`releasePlaybackDriver`/`isPlaybackDriver`로 관리합니다. 새 화면의 플레이어가
    주인이 될 때 이전 주인은 `MediaStreamPlayer.handOffAndStandDown()`으로 `AVPlayer.currentTime()`의
    실제 위치와 `timeControlStatus` 기준 재생 여부를 `handoffPosition`·`syncPlaybackState`에 남기고 소리만
    멈춘 채 물러납니다. 새 플레이어는 그 위치로 `toleranceBefore/.after = .zero`로 시크한 뒤
    재생합니다(`handoffPosition`은 `playbackDidEnd`를 부르지 않아 끝 무렵에도 다음 영상으로 넘어가지 않음).
    0.5초 시간 관찰은 주인 플레이어만 반영합니다(`handedOff`·`isPlaybackDriver` 검사).
  - 새 항목 자동 재생은 `consumeAutoPlay()`로 항목당 한 번만 합니다. 작은 화면↔뷰어를 오갈 때
    일시정지 상태를 재생으로 바꾸지 않습니다.
  - 같은 주소로 이미 재생 중인 인스턴스의 `prepare`는 플레이어를 새로 만들지 않습니다(안전망).
- **수정 — 거짓 "재생하지 못했어요" 창**:
  - 원인: (a) 뷰어가 다시 나타날 때 `loadCurrentContent`가 스트림 서버를 끊고 새로 만들어, 전환 중
    만들어진 옛 플레이어의 길이 읽기가 실패하고, 그 실패가 세대 갱신 *전*의 현재 토큰으로 도착하면
    `reportPlaybackFailure`가 오류 창을 띄웠습니다. (b) 일시적 자산 읽기 실패를 곧바로 알렸습니다.
  - 수정: 위 스트림 재사용으로 서버 교체 자체를 없앴고, `MediaStreamPlayer.startPlayer`는 실패 시
    `PlaybackStartRetry`로 최대 3회(0.35초·0.8초 간격) 다시 시도한 뒤에도 지금 세션·지금 주인일 때만
    `reportPlaybackFailure`를 부릅니다. `NSURLErrorCancelled`(-999)는 취소로 보고 알리지 않습니다.
- **추가 — 터치 음량 조절**:
  - `PlaybackPreferences.volume`(0...1, 예전 저장값은 1)과 `MediaViewModel.volume`·`isMuted`·
    `setVolume(_:persist:)`·`commitVolume()`·`toggleMute()`·`setMuted(_:)`를 추가하고, 새 `AVPlayer`에
    `volume`·`isMuted`를 적용합니다(`MediaStreamPlayer.applyAudio`, `makePlayer`). 다른 항목을 열면
    음소거는 풀립니다.
  - `VideoPlayerControls`: 아래 패널의 스피커 단추(음소거·음량에 따라 `speaker.slash`/`wave.1~3`)를
    누르면 패널 안에서 가로 음량 막대가 펼쳐집니다(같은 유리 패널·재생 위치 막대와 같은 모양).
    왼쪽 단추로 음소거를 오가고, 막대는 누르거나 끄는 즉시 `setVolume(persist: false)`로 반영하고
    손을 떼면 저장합니다. 4초 동안 손대지 않으면 저절로 접힙니다. VoiceOver 조절 동작 포함.
- **문서**: `docs/VIDEO_PIP_CHECKLIST.md`를 고정 체크리스트로 추가(사용자 4항목 + 잔버그·음량의
  코드 불변식·시험·실기기 회귀 점검), `README.md` 문서 인덱스에서 연결.
- **시험**:
  - `VaultCoreTests/GallerySwipeCoreTests`(10개): 쓸기 방향 판정(느린 끌기·짧은 튕김·세로/대각선/폭 0·되돌림),
    `GallerySwipeGate`(이웃·방향·1회 소비·만료), 3회 이상 작은 화면·시스템 PiP 반복 + 가짜 선택 값
    전부 거절 + 진짜 이웃 쓸기 1회만 반영 + 타임라인 연속성 통합 시뮬레이션, `PlaybackStartRetry`
    (2회 재시도 후 보고·취소 무시), `PlaybackPreferences.volume` 왕복·범례 호환·범위 보정.
  - `VaultUITests/MediaViewModelPiPTests`에 6개 추가: 사용자 쓸기 없는 선택 값 거절/작은 화면 중 문 닫힘/
    실제 쓸기만 이웃 이동, 최소화·복귀 3회 반복 시 항목·토큰 불변, `handoffPosition` 토큰 검증·`.playNext`
    미발동, 자동 재생 1회, 같은 스트림 재사용, 음량·음소거 저장·보정.
- 검증: `VaultCore` 322개 테스트 통과(Linux Swift 6.0.3, 신규 10 포함), `VaultUI`의 `MediaViewModel` 계열
  시험 34개를 Linux 스텁 패키지로 빌드·통과(PiPTests 10·MediaViewModelTests 16·QualityTests 4·QualityPolicyTests 4),
  변경 파일 `swiftc -parse` 통과, `swiftformat --lint .` 0/337, `swiftlint lint --strict --no-cache` 위반 0.
  VaultUI(UIKit/SwiftUI·AVKit)와 VaultUITests 실제 타깃은 macOS 빌드(`release-ipa.yml`)와 실기기로 확인합니다.
- 버전 1.0.15(빌드 106).

### 단일 플레이어 소유·한 페이지 갤러리로 PiP 화면 깜빡임·타임라인 초기화·이웃 영상 튐 수정 (1.0.16, 2026-12-22)

- 실기기(1.0.15) 녹화 보고: ① `IMG_9706`을 열 때 이웃 `IMG_9699`가 한 프레임 번쩍임. ② `IMG_9710`을 0:02에서
  작은 화면으로 내렸다 복귀하면 0:00으로 초기화되고, 내리는 동안 미니 창이 검은 화면. ③ 미니↔복귀를 반복하면
  `IMG_9706→IMG_9697→IMG_9698→IMG_9699→IMG_9710→IMG_9707`처럼 이웃 영상들이 연달아 튀고, 마지막에는 컨트롤 없이
  멈춘 화면. 고쳐지지 않으면 `v1.0.11`(`8fee067`, `AVPlayerViewController` 교체 전)로 롤백하기로 한 회차입니다.
- **원인 ① — 뷰어·작은 화면이 플레이어를 매번 새로 만듦**: `VideoPlayerView`와 `MiniVideoPlayer`가 각자
  `@State private var streamPlayer = MediaStreamPlayer()`·`@State private var pictureInPicture = VideoPictureInPicture()`를
  소유했고, `mediaStreamPlayback`의 `.onDisappear { streamPlayer.teardown() }`가 화면이 사라질 때마다 `AVPlayer`를
  멈추고 버렸습니다. 새 화면의 뷰가 같은 주소로 새 `AVPlayer`를 만들어 길이를 다시 읽고 `position`으로 시크하는 동안
  미니 창이 검은 화면이었고, 길이를 읽기 전에는 `0:00`으로 보였으며, 이전 플레이어의 시간·PiP 콜백이 겹쳤습니다.
- **원인 ② — `TabView(.page)` 선택 값 점프·이웃 페이지 선행 렌더**: `PhotoGalleryView`가
  `TabView(selection:)` + `.tabViewStyle(.page)`로 모든 페이지를 `ForEach`로 만들고 각 페이지 뒤에
  `PagerSwipeObserver`를 붙였습니다. `TabView(.page)`가 화면 열기·`fullScreenCover` 재확장·크기 변화 때 선택 값을
  첫 페이지·이웃 페이지로 되돌리거나 그 페이지를 먼저 그려 이웃 영상이 번쩍였고, 최소화·복귀가 반복되면 이웃
  영상들이 연달아 바뀌었습니다. 1.0.15의 `GallerySwipeGate`는 선택 값 변화를 막았지만 `TabView`가 페이지를 먼저
  그리는 것과 내부 스크롤 위치는 막지 못했습니다.
- **수정 — 단일 플레이어 소유(`MediaViewModel.streamPlayer`)**:
  - `MediaViewModel`이 하나뿐인 `MediaStreamPlayer`(내부)를 소유하고 `VideoPlayerView`·`MiniVideoPlayer`가 그
    인스턴스를 함께 씁니다. 뷰에 `@State streamPlayer`·`.onDisappear { teardown() }`를 없앴습니다.
  - `MediaStreamPlayer.schedulePrepare(url:viewModel:allowsFallback:)`가 준비 작업을 엔진 수명에 묶어(뷰의 `.task`
    취소에 영향받지 않음) 같은 주소·세션의 플레이어가 이미 있으면 그대로 이어 쓰고, 같은 주소를 이미 준비 중이면
    작업 하나만 굴립니다. `teardown()`은 진행 중 준비 작업을 취소하며, `MediaViewModel.resetPlaybackState()`
    (항목 전환·뷰어 닫기·화질 변경)에서만 `streamPlayer.teardown()`을 부릅니다. 작은 화면↔뷰어 전환은 이 함수를
    부르지 않아 플레이어·타임라인이 그대로 유지됩니다.
- **수정 — 단일 영상 표면·PiP 호스트(`VideoPlaybackHost`)**:
  - `VaultBrowserRootView`가 `@State playbackHost = VideoPlaybackHost()` 하나를 만들어
    `.environment(\.videoPlaybackHost, playbackHost)`로 뷰어·작은 화면·전체 화면 전환에 내려 줍니다.
  - 호스트가 하나뿐인 `VideoPlayerLayerView`(표면)·`VideoPictureInPicture`(PiP 컨트롤러)·`PlayerGestures`·
    `VideoSurfaceState`·배경 전환 알림을 소유합니다. `SystemVideoPlayer`(뷰어·작은 화면 공통)는 자기 `UIView`
    컨테이너에 표면 뷰를 옮겨 담기만 합니다(`claimSurface`/`updateSurface`/`releaseSurface`). 같은 표면에 같은
    플레이어를 다시 붙이지 않고 레이어를 새로 만들지 않아 전환 중에도 PiP 컨트롤러가 끊기지 않습니다.
  - 환경이 없는 미리보기·화면 시험에서는 `VideoPlayerView`가 자기 호스트(`soloHost`)를 하나 만들어 씁니다.
  - `audiovisualBackgroundPlaybackPolicy = .continuesIfPossible`, 배경에서 레이어를 떼었다가 앞으로 오면 다시 붙이는
    규칙, 터치 음량 막대·유리 재질 컨트롤·거짓 오류 제거는 그대로 유지했습니다.
- **수정 — 한 페이지 갤러리(No `TabView(.page)`)**:
  - `PhotoGalleryView`는 `viewModel.currentItem` 한 페이지만 `.id(item.id)`로 마운트합니다. `TabView`와
    `PagerSwipeObserver`를 제거해 이웃 페이지가 마운트·`onAppear`되지 않으므로 열기·복귀 때 첫 페이지나 이웃
    영상이 한 프레임도 그려지지 않습니다. 작은 화면 상태(`isMiniPlayer`)에서는 어떤 페이지도 그리지 않습니다.
  - 좌우 페이지 넘김은 `GallerySwipeArea`가 뷰어 컨테이너에 직접 다는 `UIPanGestureRecognizer` 하나가 맡습니다.
    시작은 `GallerySwipeDetector.shouldBegin`(가로 이동이 세로보다 클 때만), 끝은 `GallerySwipeDetector.direction`으로
    판정해 `MediaViewModel.swipeGallery(_:)`로 바로 이웃 항목에만 옮깁니다(작은 화면·확대 중에는 꺼짐). 세로 쓸기
    (닫기·막대 꺼내기)·확대 사진 옮기기와는 동시 인식으로 공존합니다.
  - `MediaViewerView`의 `.task(id: currentItem?.id)`는 `isMiniPlayer` 동안 내용·이웃 불러오기를 건너뜁니다.
    기존 `GallerySwipeGate`·`gallerySelectionChanged`·`armGallerySwipe`는 시험·호환을 위해 남겨 두었습니다.
- **문서**: `docs/VIDEO_PIP_CHECKLIST.md`에 불변식 5(단일 플레이어·표면 소유)와 6(한 페이지 갤러리)을 추가하고
  1.0.15 원인 기록을 갱신했습니다.
- **시험**:
  - `VaultCoreTests/GallerySwipeCoreTests.testSwipeRecognizerBeginsOnlyForHorizontalGestures` 추가.
  - `VaultUITests/MediaViewModelPiPTests`에 3개 추가: 작은 화면↔뷰어 5회 반복에서 같은 엔진·플레이어 객체 ID·항목
    ID·세션 토큰·스트림 URL·위치·길이·재생 상태 유지 + teardown 없음(이웃 영상 둘·사진이 있는 목록), `swipeGallery`
    이웃 한 페이지 이동·작은 화면 거절·끝 정지, 갤러리 페이지가 아닌 항목 건너뛰기.
  - 검증: `VaultCore` 323개 테스트 통과(Linux Swift 6.0.3, 신규 1 포함), `VaultUI`의 `MediaViewModel` 계열 시험 37개를
    Linux 스텁 패키지로 빌드·통과(PiPTests 13·MediaViewModelTests 16·QualityTests 4·QualityPolicyTests 4), 변경 파일
    `swiftc -parse` 통과, `swiftformat --lint .` 0건, `swiftlint lint --strict --no-cache` 위반 0.
    VaultUI(UIKit/SwiftUI·AVKit) 실제 타깃은 macOS 빌드(`release-ipa.yml`)와 실기기로 확인합니다.
- 버전 1.0.16(빌드 107).
