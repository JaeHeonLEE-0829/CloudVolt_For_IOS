# CloudVault for iOS & iPadOS — 마스터 제품 기획서 및 아키텍처 명세 (PRD)

> **기준 원본**: `JaeHeonLEE-0829/CloudVault` (Windows Desktop Electron + React + rclone, v13.13)  
> **대상 플랫폼**: iOS 18.0+ / iPadOS 18.0+ (Swift 6, SwiftUI)  
> **작성 환경**: Meta Muse Code (`muse`) 멀티에이전트 실행 기준

---

## 1. 프로젝트 개요 및 비전

### 1.1 배경과 목표
`CloudVault`는 개인 Google Drive를 **클라이언트 측 Zero-Knowledge 암호화 보관함(`rclone crypt`)**으로 안전하게 사용할 수 있도록 설계된 데스크톱 애플리케이션입니다. v13.13에 이르러 탐색기, 초고속 색인 검색, 즐겨찾기, 이미지·동영상 썸네일(범위 읽기 기반), 재생 캐시, 통합 전송 매니저, 원격 압축 해제 및 비밀번호 금고, Google Drive 휴지통 복원, MEGA 마이그레이션, 3단계 무결성 검증, 안전장치·로컬 백업·진단, Google 저장 용량 구독 알림까지 완성도 높은 체계를 갖추었습니다.

본 프로젝트(`CloudVolt_For_IOS`)의 목표는 다음 세 가지를 동시에 달성하는 것입니다.

1. **기능 100% 동등성 (Feature Parity)**: 데스크톱 `CloudVault`가 제공하는 모든 사용자 기능, 예외 처리, 한계값, 안전장치를 iOS/iPadOS에서 동일하게 제공합니다.
2. **100% 암호화·보관함 호환성**: Windows PC에서 만든 보관함을 iPhone/iPad에서 그대로 열고, iPhone/iPad에서 올리거나 정리한 파일을 PC에서 즉시 확인할 수 있어야 합니다.
3. **세련된 iPhone / iPadOS 네이티브 UX/UI**: 단순 웹뷰 이식이 아닌, Apple Human Interface Guidelines(HIG)를 따르는 네이티브 SwiftUI 앱으로 구현하여 제스처, 햅틱, Dynamic Island, iPad 멀티컬럼·인스펙터·키보드·트랙패드, Apple `파일` 앱 연동까지 완벽히 녹여냅니다.

---

## 2. 데스크톱 ↔ iOS/iPadOS 100% 암호화 및 데이터 호환성 명세

이 섹션의 규격은 **절대 변경 불가(Invariants)**입니다.

### 2.1 Google Drive 저장 구조
- 기본 원격 이름 및 폴더 규약(데스크톱 `DEFAULT_SETTINGS` 기준):
  - `driveRemote = "gdrive"` (Google Drive 루트)
  - `vaultRemote = "gcrypt"` (`crypt` 래퍼)
  - `vaultFolder = "vault"` → 실제 Google Drive 내 암호화 루트 경로는 `gdrive:vault`
  - `sourceRemote = "mega"` (MEGA 마이그레이션 소스, 선택 사항)
- **Drive 무오염 원칙**: Google Drive의 `vault` 폴더 안에는 **오직 사용자가 올린 암호화 파일과 암호화 폴더만** 저장합니다. 썸네일 DB, 이름 색인, 즐겨찾기, 최근 검색어, 다운로드 기록, 설정, 백업 파일은 **절대 Drive에 업로드하지 않으며**, 오직 기기 로컬(App Group 공유 컨테이너)에만 보관합니다.

### 2.2 `rclone crypt` 암호화 규격 (바이트 단위 호환)
데스크톱 `setup.ts`의 `createVault` 규격과 완전히 동일해야 합니다.

| 항목 | 규격 값 | 세부 설명 |
| --- | --- | --- |
| `filename_encryption` | `standard` | 파일명 암호화 표준 모드 |
| `directory_name_encryption` | `true` | 모든 하위 폴더명도 동일 방식으로 암호화 |
| `filename_encoding` | `base32` | rclone 설정명은 `base32`이나 실제 알파벳은 base32hex(`0-9a-v`) 소문자, 패딩(`=`) 제거 (M1 오라클 검증으로 확인) |
| 최소 비밀번호 길이 | 12자 이상 | 사용자 직접 입력 시 `password` 및 `password2`(salt) 모두 12자 이상; 자동 생성 시 32바이트 `base64url` 난수 |

#### 2.2.1 키 파생 (`scrypt`)
- 알고리즘: `scrypt(password, salt, N=16384, r=8, p=1, dkLen=80)`
- `salt`: 사용자가 설정한 `password2` (UTF-8 바이트) 사용. 단, `password2`가 빈 문자열일 경우 rclone 표준 기본 솔트 16바이트(`[0xA8, 0x0D, 0xF4, 0x3A, 0x8F, 0xBD, 0x03, 0x08, 0xA7, 0xCA, 0xB8, 0x3E, 0x58, 0x1F, 0x86, 0xB1]`) 사용.
- 출력 80바이트 분할:
  - `dataKey` (32바이트, `0..<32`): 파일 내용 암호화용
  - `nameKey` (32바이트, `32..<64`): 파일/폴더명 EME 암호화용
  - `nameTweak` (16바이트, `64..<80`): 파일/폴더명 EME Tweak용

#### 2.2.2 파일명 및 폴더명 암복호화 (AES-256 EME + Base32hex)
1. **Unicode NFC 정규화 선행 (필수)**: Apple APFS/iOS(`UIDocumentPicker`, `FileProvider`)는 한글 파일명을 NFD(자모 분해형)로 반환하는 경우가 있으므로, 암호화 전 반드시 **Unicode NFC**(`.precomposedStringWithCanonicalMapping`)로 정규화한 뒤 UTF-8 바이트로 변환합니다(Windows/Linux 데스크톱과 동일한 암호화 파일명 생성 보장).
2. 정규화된 평문 이름(UTF-8 바이트)에 PKCS#7 패딩 적용(블록 크기 16바이트).
3. **AES-256-EME** (ECB-Mix-ECB, Halevi-Rogaway EME 모드)로 `nameKey`(32B)와 `nameTweak`(16B)을 사용하여 암호화.
4. 결과를 소문자 base32hex(알파벳 `0-9a-v`, 패딩 `=` 없음)로 인코딩. rclone 설정명은 `filename_encoding=base32`이지만 RFC 4648 알파벳(`a-z2-7`)이 아님에 주의.
5. 경로의 각 세그먼트(`folder/sub/file.jpg`)를 독립적으로 암복호화하여 연결.
6. `standard` 모드에서 복호화에 실패한 Drive 내 파일/폴더(다른 비밀번호로 올라간 파일 등)는 목록에서 무시하되, **"보관함이 비어 있는지(`vaultIsEmpty`)" 검사할 때는 반드시 암호화 레이어가 아닌 Drive 원본 폴더를 직접 조회**하여 기존 데이터 덮어쓰기를 방지합니다.

#### 2.2.3 파일 내용 암복호화 (`NaCl SecretBox`)
- **파일 헤더 (32바이트)**:
  - `0..<8`: 매직 시그니처 `"RCLONE\0\0"` (`[0x52, 0x43, 0x4C, 0x4F, 0x4E, 0x45, 0x00, 0x00]`)
  - `8..<32`: 24바이트 초기 랜덤 논스(`initialNonce`)
- **데이터 청크 (Chunked Stream)**:
  - 평문 블록 최대 크기: **64 KiB (`65,536` 바이트)**
  - 암호문 블록 크기: **16바이트 Poly1305 태그 + 최대 65,536바이트 암호문 = 최대 `65,552` 바이트**
  - 암호화 프리미티브: `crypto_secretbox_xsalsa20poly1305` (키 = `dataKey`)
  - 블록 인덱스 `i` (`0, 1, 2, ...`)의 논스: `initialNonce`를 **24바이트 리틀엔디언(Little-Endian) 부호 없는 정수**로 간주하여 `i`를 더한 값(carry 전파).
- **임의 위치 Seek / HTTP Range Read 복호화 공식**:
  - 평문 오프셋 `P`가 속한 블록 인덱스: `blockIndex = P / 65536`
  - 블록 내 오프셋: `inBlockOffset = P % 65536`
  - 암호문 파일에서의 바이트 오프셋: `cipherStart = 32 + blockIndex * 65552`
  - 암호문 파일 크기 `C`로부터 평문 크기 계산:
    - `blocks = (C - 32) / 65552`, `rem = (C - 32) % 65552`
    - `plainSize = blocks * 65536 + (rem > 16 ? rem - 16 : 0)` (유효하지 않은 `1..16` 잔여 바이트 거부)
  - 이 수학적 성질 덕분에 전체 파일을 다운로드하지 않고도 **동영상 탐색(Seek), 썸네일 추출, 미디어 스트리밍, File Provider 부분 읽기**가 O(1) 블록 요청으로 가능합니다.

#### 2.2.4 `rclone obscure` 호환
- `rclone.conf` 또는 복구 키트 처리 시 `rclone obscure` 포맷(16바이트 랜덤 IV + AES-256-CTR 암호문, `base64url` 무패딩 인코딩, 고정 rclone obscure 키 `[0x9c, 0x93, 0x5b, 0x48, 0x73, 0x0a, 0x55, 0x4d, 0x6b, 0xfd, 0x7c, 0x63, 0xc8, 0x86, 0xa9, 0x2b, 0xd3, 0x90, 0x19, 0x8e, 0xb8, 0x12, 0x8a, 0xfb, 0xf4, 0xde, 0x16, 0x2b, 0x8b, 0x95, 0xf6, 0x38]`) 암복호화를 지원합니다.

### 2.3 복구 키트 (`CloudVault-복구키트.txt`) 양방향 호환
데스크톱 `recoveryKitText()`가 출력하는 정확히 동일한 한국어 텍스트 형식을 iOS에서도 파싱(가져오기)하고 생성(내보내기)합니다.
- 핵심 파싱 필드:
  - `비밀번호(password)      : <value>`
  - `보조 비밀번호(password2) : <value>`
  - `저장 위치            : Google Drive 의 "<remote>"` (기본 `gdrive:vault`)
  - `파일명 암호화        : standard`
  - `폴더명 암호화        : true`
  - `파일명 인코딩        : base32`
- **iOS 편의 기능 추가**: 텍스트 파일 공유(`UIActivityViewController` / `파일` 앱 저장), 클립보드 복사(30초 후 자동 삭제 옵션), 그리고 PC ↔ iOS 간 빠르고 오프라인으로 안전하게 옮길 수 있는 **QR 코드 생성/스캔**을 지원합니다(QR은 오프라인 로컬 카메라 스캔 전용).

### 2.4 Google Drive OAuth 2.0 인증 규격
- 요청 스코프: `https://www.googleapis.com/auth/drive` (데스크톱 `scope=drive`와 동일. 기존 보관함 및 휴지통 전체 접근 필요).
- **클라이언트 ID 및 Restricted Scope 대응 정책**:
  - `https://www.googleapis.com/auth/drive`는 Google Restricted Scope에 해당하므로, 개인 사용/TestFlight 배포 모델에서는 **사용자 본인의 Google Cloud OAuth Client ID (iOS 타입, Custom URL Scheme 리다이렉트, PKCE 지원)**를 `*.xcconfig.local` (`CLOUDVAULT_OAUTH_REVERSED_CLIENT_ID`) 또는 앱 내 설정으로 연결하는 것을 기본으로 합니다.
  - 또한 데스크톱 `rclone.conf`나 사용자 정의 Desktop OAuth Client ID/Secret/Refresh Token을 가져와 토큰을 갱신하는 경로도 호환 지원합니다.
- **토큰 만료 감지**:
  - Google Cloud 테스트 모드 앱의 Refresh Token 7일 만료(`invalid_grant`) 및 사용자 권한 철회를 `SetupStatus.driveLoginExpiry` (`none | expires | expired | unknown`)로 추적하여, 만료 시 전송/탐색을 안전하게 일시 정지하고 재로그인 배너를 띄웁니다.

### 2.5 로컬 데이터 저장 분리 (App Group 공유 컨테이너)
메인 앱, File Provider Extension, Share Extension이 데이터를 공유할 수 있도록 `group.local.cloudvault` App Group 컨테이너와 공유 Keychain Access Group을 사용합니다.

| 데이터 | 저장 위치 (로컬 전용) | 비고 |
| --- | --- | --- |
| OAuth 토큰, `password`, `password2`, `client_secret` | Keychain (Access Group) | `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` |
| 압축 비밀번호 금고 (`archive-passwords.json` 동등) | Keychain (Access Group) | 최대 50개, 라벨/추가일/최근사용일 메타만 UI 노출 |
| 앱 설정 (`settings.json` 동등) | App Group JSON / UserDefaults | 백업 대상 포함 |
| 즐겨찾기 (`favorites.json` 동등) | App Group JSON | 최대 500폴더 / 5,000항목 / 깊이 8단계 / 이름 60자 |
| 로컬 이름 색인 | App Group SQLite (`GRDB.swift` + FTS5) | Google Drive Changes API 증분 갱신 지원 가능 |
| 썸네일 캐시 | App Group `Caches/thumbnails` | 1/2/4/8 GB LRU 제한, 64/256/512/1024px |
| 재생 캐시 | App Group `Caches/playback` | 5/10/20/50GB 또는 무제한, `1h`/`1d`/`7d` 만료 |
| 전송 큐 (`transfers.json` 동등) & 추출 작업 | App Group SQLite / JSON | 앱 재시작·백그라운드 복구 지원 |
| 최근 검색어 (`recent-searches.json` 동등) | App Group JSON | **로컬 백업에서 의도적 제외**, 1~10개(기본 4), 최대 200자 |
| 안전 백업 스냅샷 (`backups/`) | App Group `Application Support/backups` | 최대 14개, 총 50MB 이하, SHA-256 검증 |

---

## 3. 시스템 아키텍처 및 플랫폼 매핑

### 3.1 하이브리드 스토리지·암호화 엔진 설계
데스크톱은 모든 작업을 `rclone` 로컬 HTTP RC 데몬(`127.0.0.1`)에 위임했지만, iOS에서는 다음 두 가지 핵심 제약 때문에 **순수 Swift 네이티브 코어**를 1순위로 채택합니다.
1. iOS Extension(특히 `FileProviderExtension`)은 메모리 상한이 매우 엄격(약 15~60MB)하여 Go 런타임을 내장한 `librclone`을 상주시키면 Jetsam(OOM)으로 즉시 종료됩니다.
2. Swift URLSession + `AVAssetResourceLoader` / 로컬 Loopback 서버 + Apple Crypto/libsodium 조합이 iOS 배터리, 백그라운드 전송(`URLSessionConfiguration.background`), 썸네일 하드웨어 가속 측면에서 압도적으로 우수합니다.

따라서 아키텍처를 다음과 같이 **2-Tier 크로스플랫폼 경계**로 구성하여, Linux/Ubuntu 환경에서도 핵심 로직을 100% 컴파일·테스트할 수 있도록 설계합니다:
- **Tier 1 — Linux 테스트 가능 순수 Swift 코어 (메인 앱 & 모든 Extension 공용, Apple SDK `import` 금지)**:
  - `VaultCrypto`: `rclone crypt` 암복호화, 스트리밍 암호화 리더/라이터, Range 복호화, NFC 정규화.
  - `DriveClient`: Google Drive REST API v3 직접 연동 (`#if canImport(FoundationNetworking)` 가드 필수).
  - `VaultCore`: SQLite FTS5 이름 색인(`GRDB.swift`), 전송 매니저 상태 머신, 휴지통·즐겨찾기·백업·구독 평가.
- **Tier 2 — Apple 전용 어댑터 & UI (`VaultAppleAdapters`, `VaultMedia`, `VaultUI`, `Apps/` — macOS/CI 검증)**:
  - Keychain, AppAuth PKCE, Biometric Lock, `AVAssetResourceLoaderDelegate` / `VLCKit`, SwiftUI, `FileProviderExtension`, `ShareExtension`.
- **보조 엔진 (메인 앱 전용, 선택적)**:
  - **MEGA 마이그레이션**: 데스크톱과 동일한 `MEGA → gcrypt` 마이그레이션을 위해, 메인 앱 타깃에만 `librclone.xcframework`(`drive`, `crypt`, `mega` 백엔드만 컴파일해 경량화한 `gomobile` 빌드) 또는 독립 MEGA Swift SDK 브리지를 탑재합니다.

### 3.2 Windows 데스크톱 → iOS/iPadOS 1:1 플랫폼 매핑

| 데스크톱 (Windows / Electron) | 역할 | iOS / iPadOS 네이티브 대체 구현 |
| --- | --- | --- |
| WinFsp `X:` 드라이브 마운트 | OS 파일 탐색기 통합 및 스트리밍 열기 | **File Provider Extension (`NSFileProviderReplicatedExtension`)** → Apple `파일` 앱에 `CloudVault` 드라이브 마운트(온디맨드 다운로드/업로드) |
| Windows Shell `CloudVault.Shell.dll` + `PickerWindow` | 우클릭 → 보관함에 올리기 | **iOS Share Extension (`CloudVaultShare`)** → 사진/파일/Safari 등에서 `CloudVault에 올리기` 선택 시 폴더 트리 피커 및 즉시 큐 등록 |
| `ffmpeg.exe` + 127.0.0.1 Range 프록시 | 동영상 10% 키프레임 썸네일 추출 | **로컬 Loopback HTTP Range 복호화 프록시** + 1차 **`AVAssetImageGenerator`**(하드웨어 가속) + 2차 **`VLCKit`**(MKV/AVI/WMV/FLV 폴백) |
| Windows Shell `createThumbnailFromPath` | 이미지/문서 썸네일 | `ImageIO` (`CGImageSourceCreateThumbnailAtIndex`로 메모리 절약 다운샘플) + `QuickLookThumbnailing` |
| `7z.exe` CLI | ZIP/7z/RAR/TAR 해제 및 암호 시도 | `ZIPFoundation` (ZIP) + `PLzmaSDK` (7z) + `UnrarKit` (RAR) + `SWCompression` (TAR/GZ/BZ2/XZ) |
| Electron 별도 전송 창 (`TransfersWindow`) | 항상 볼 수 있는 전송 진행 현황 | iPhone: **플로팅 미니 전송 바 + Dynamic Island / Live Activity** / iPad: **다중 창(`WindowGroup`) + 사이드바 배지** |
| Electron `safeStorage` (DPAPI) | 암호화 비밀번호·압축 암호 저장 | **iOS Keychain** + 선택적 **Face ID / Touch ID (`LAContext`)** 생체 잠금 |
| Electron `app.log` & 진단 ZIP 저장 | 문제 해결용 마스킹 진단 로그 | `OSLog` 통합 로거 + 마스킹된 진단 리포트 텍스트/ZIP 내보내기(`ShareLink`) |
| `rclone` 백그라운드 전송 | 대용량 업/다운로드 지속 | 앱 포그라운드 스트림 + 백그라운드 **`BGProcessingTask`** & **`URLSession` 백그라운드 전송** |

---

## 4. iOS & iPadOS UX/UI 디자인 명세

### 4.1 디자인 철학 및 비주얼 아이덴티티
- **디자인 톤**: Apple HIG 기반의 정갈하고 신뢰감 있는 보안 보관함 미학 ("Apple `파일` 앱의 직관성 + 전문 클라우드 매니저의 정보 밀도").
- **라이트/다크 모드**: 시스템 설정 연동 + 앱 내 수동 선택(`시스템` / `라이트` / `다크`).
- **원본 CloudVault 브랜드 컬러 계승** (`styles.css` 디자인 토큰 매핑):
  - **Primary Accent**: `#2C62D6` (라이트) / `#4C82F7` (다크)
  - **상태 컬러**: 성공(`#17703F` / `#2A9D5C`), 경고(`#8A5300` / `#D9912A`), 위험(`#B3261E` / `#D0443B`)
  - **파일 종류별 아이콘 틴트** (원본 v13 A4 컬러 완전 일치):
    - 사진(`image`): `#1F8A4C` | 동영상(`video`): `#7A4FD0` | 소리(`audio`): `#C2408B`
    - 문서(`document`): `#2C62D6` | 글(`text`): `#5D6779` | 압축(`archive`): `#A8690A`
    - 프로그램(`app`): `#0E8A8A` | 즐겨찾기 별(`fav`): `#D9912A` | 일반(`unknown`): `#7B8494`
- **타이포그래피**: SF Pro Text / Display, Apple SD Gothic Neo 기반, iOS Dynamic Type 및 원본 글자 크기 3단계(`작게 13pt` / `보통 14pt` / `크게 16pt`) 지원.

### 4.2 기기별 적응형 레이아웃

#### A. iPhone (Compact Size Class)
- **하단 `TabView` (4탭 구조)**:
  1. **보관함**: 브레드크럼 바 + 검색 바(폴더 범위 칩) + 정렬/분류/보기 전환 메뉴 + 리스트/그리드 브라우저.
  2. **즐겨찾기**: 가상 즐겨찾기 폴더 계층 및 등록 항목, 로컬 색인 기반 상태/크기 표시.
  3. **전송** (진행 중 작업 수 배지 표시): 업로드/다운로드 배치, 이동/병합 작업, 압축 해제 작업을 통합 타임라인으로 표시.
  4. **더보기**: `휴지통`, `무결성 검증`, `MEGA 마이그레이션`, `문제 해결 · 안전장치`, `설정` 허브.
- **플로팅 미니 전송 바**: 전송이 진행 중일 때 탭 바 바로 위에 얇은 진행률 바 표시(탭하면 전송 탭/시트로 이동).
- **제스처 & 햅틱**:
  - 좌/우 스와이프 액션(즐겨찾기 추가, 이동, 삭제).
  - 롱프레스 `contextMenu` + 이미지/문서 Peek & Pop 미리보기.
  - 삭제 시 하단 플로팅 **실행 취소(Undo) 토스트** (카운트다운 게이지 + `실행 취소` 버튼).

#### B. iPadOS (Regular Size Class)
- **`NavigationSplitView` 3-컬럼 / 2-컬럼 아키텍처**:
  - **좌측 사이드바**: `보관함` (접기/펼치기 가능한 폴더 트리), `즐겨찾기`, `전송` (진행 배지), `휴지통`, `도구`(검증·마이그레이션·문제해결), `설정`, 하단 Google Drive 용량 게이지.
  - **중앙 콘텐츠**: 리스트 뷰(컬럼 헤더 정렬) 또는 아이콘 그리드(중/대/특대) + 탐색기식 분류 헤더(접기/펼치기).
  - **우측 인스펙터 (`inspector(isPresented:)`)**: 선택한 파일/폴더(또는 다중 선택 합계)의 실시간 속성, 큰 썸네일 미리보기, 최근 다운로드 위치 표시.
- **iPad 프로덕티비티 기능**:
  - **다중 창(`WindowGroup`)**: 전송 모니터나 두 폴더 창을 나란히 열기 가능.
  - **드래그 앤 드롭**: 외부 `파일`/`사진` 앱과 Split View 상태에서 파일/폴더 드래그 업로드 및 드래그 다운로드, 보관함 내부 폴더 간 드래그 이동.
  - **트랙패드 포인터 호버**: 원본 v13.1의 **호버 미리보기(200~1000px)**를 iPadOS `.onHover` 팝오버로 구현!
  - **하드웨어 키보드 단축키**: `⌘F`(검색), `⇧⌘N`(새 폴더), `⌘A`(전체 선택), `Delete`/`⌘⌫`(삭제), `Space`(미리보기), `⌘[` / `⌘]`(뒤로/앞으로), `⌘↑`(상위 폴더), `⌘I`(속성 인스펙터).

---

## 5. 화면별·기능별 상세 명세 (원본 100% 대조)

### 5.1 초기 설정, 인증 및 복구 키트 (`SetupView`)
- **4단계 온보딩 위저드**:
  1. **Google Drive 로그인**: PKCE OAuth2 로그인(사용자 본인 Client ID 입력 UI 또는 기본 설정), 연결 상태(`own`/`shared`), 마스킹된 Client ID 표시, 로그인 시각 및 토큰 만료(`none`/`expires`/`expired`/`unknown`) 배지 표시. 진행 중 로그인 취소 가능.
  2. **암호화 보관함 만들기 또는 기존 보관함 연결**:
     - *새 보관함*: 비밀번호/보조 비밀번호 자동 생성(32B `base64url`) 또는 직접 입력(각 12자 이상 강제).
     - *기존 보관함*: 비밀번호 + 보조 비밀번호 입력 또는 `CloudVault-복구키트.txt` 파일/텍스트/QR 스캔으로 즉시 복원.
     - *빈 보관함 재설정*: Drive 원본 폴더(`gdrive:vault`)가 비어 있음을 직접 확인한 경우에만 보관함 설정 초기화 허용(데이터 유실 원천 차단).
  3. **복구 키트 저장 (필수 안내)**: `CloudVault-복구키트.txt` 생성 및 저장/공유 완료 시 `recoveryKitSaved = true` 기록. "Google Drive에 올리지 말 것" 경고 배너 상시 강조.
  4. **(선택) MEGA 연결**: 마이그레이션이 필요한 경우에만 MEGA 계정 및 2FA 코드 입력 연결.

### 5.2 보관함 탐색기 (`VaultBrowserView`)
- **내비게이션**:
  - 폴더 트리, 클릭 가능한 브레드크럼, **뒤로 / 앞으로 / 상위 폴더 / 홈** 버튼.
  - 뒤로/앞으로/상위 이동 시 **이전 스크롤 위치와 방금 나왔던 폴더/항목 선택 상태 자동 복원** (원본 v13.11 동작).
- **보기 및 정렬/분류** (`UiPrefs` 100% 동일):
  - **보기 모드**: `목록(list)` / `아이콘(icons)` — 아이콘 크기 `보통(96pt)` / `크게(128pt)` / `아주 크게(192pt)`.
  - **폴더 썸네일 미리보기**: 큰 아이콘 보기에서 폴더 내부 첫 4개 사진/동영상의 썸네일을 2×2 콜라주 타일로 표시 (`folderPreviews` 토글).
  - **정렬**: 기준(`이름`, `수정일`, `종류`, `크기`) × 방향(`오름차순`, `내림차순`), 폴더 항상 우선.
  - **분류 (Grouping)**: `없음`, `이름`, `수정일`, `종류`, `크기` 기준 그룹 헤더 및 개별 그룹 접기/펼치기(원본 v13.10 B).
- **파일/폴더 작업 (CRUD)**:
  - **업로드**: 파일 앱 피커, 사진/동영상 라이브러리(`PhotosPicker`), 카메라/스캔, 외부 앱 Share Extension, 드래그 앤 드롭. `rememberUploadPlace` 설정 시 마지막 선택 위치 기억.
  - **다운로드**: 지정 기본 폴더(`downloadDir`)로 즉시 내려받기 또는 `파일` 앱 내보내기/사진 앨범 저장 선택. 항목별 최근 다운로드 위치 마크 표시 및 바로 열기.
  - **새 폴더 / 이름 바꾸기**: Windows/iOS 호환 불가 문자·예약어·중복 이름 검증.
  - **이동 & 복사 (충돌 해결 다이얼로그)**:
    - 대상 폴더에 같은 이름 존재 시 `둘 다 유지(이름 (1).ext)` 또는 `폴더 병합(merge)` 선택. 기존 항목을 절대 조용히 덮어쓰지 않음.
    - 대량 이동/병합은 전송 탭의 `VaultJob`으로 비동기 진행·중단(`[멈추기]`)·재개 가능.
  - **삭제 & 실행 취소(Undo)**:
    - 삭제 요청 시 `PendingDelete` 상태로 **유예 시간(`5초`, `10초`, `20초`, `30초`, 기본 10초)** 동안 실제 Drive 삭제를 보류하고 Undo 토스트 표시. 유예 시간 종료 후 Drive 휴지통으로 이동.
- **속성 시트 / 인스펙터 (`PropertiesView`)**:
  - 단일/다중 선택 시 로컬 이름 색인을 단일 패스로 집계하여 **선택 수(파일/폴더), 하위 포함 총 파일 수·폴더 수·총 용량, 파일 종류별 분포, 색인 기준 시각** 표시.

### 5.3 초고속 로컬 검색 (`SearchView`)
- **로컬 SQLite FTS5 색인**: Google Drive API에 매번 질의하지 않고 기기에 구축된 암호화 해제 이름 색인을 즉시 검색(수십만 개 파일도 <50ms 응답).
- **폴더 범위 칩 (Scope Chip)**: 현재 폴더 내부로 검색을 한정할지, 전체 보관함에서 검색할지 원탭 전환(원본 v13.10 A). Backspace로 칩 유지/해제 자연스럽게 동작.
- **검색 결과에서 위치로 이동**: 검색 결과의 메뉴/스와이프를 통해 **해당 항목이 있는 원본 폴더로 점프하고 그 항목을 하이라이트 선택** (원본 v13.11).
- **최근 검색어**: 최대 1~10개(기본 4개, 200자 제한, 대소문자/NFC 정규화 중복 제거), `설정`에서 켜기/끄기 및 일괄 삭제 가능(삭제 시 파일에서 즉시 제거, 백업 제외).

### 5.4 즐겨찾기 (`FavoritesView`)
- 원본 파일 경로는 유지한 채 로컬에만 가상 폴더를 만들어 정리 (`favorites.json` 규격 동일).
- 제한: **최대 8단계 깊이**, **최대 500개 폴더**, **최대 5,000개 항목**, **폴더명 최대 60자**.
- 로컬 색인과 대조하여 항목의 크기·수정일 및 존재 여부 확인(색인이 없으면 '없음'으로 오판하지 않음).
- 안내 문구 유지: *"즐겨찾기는 이 기기에만 저장되며, 보관함의 파일은 바뀌지 않습니다."*

### 5.5 썸네일 & 인앱 미디어 뷰어 (`VaultMedia`)
- **4단계 렌디션 (`64`, `256`, `512` 마스터, `1024` 큰 미리보기)**:
  - 이미지 제한: **최대 48MB**, **최대 1억 화소(100MP)** 초과 시 메모리 보호를 위해 썸네일 생략.
  - 썸네일 캐시 상한: **`1GB`, `2GB`(기본), `4GB`, `8GB`** 중 선택, `90%` 상한선 LRU 정리 (큰 미리보기 `1024px`는 전체 상한의 최대 `50%`까지 점유).
  - 화면 내 보이는 행(`wantNow`) 최우선 생성 + 스크롤 지나간 행은 백그라운드로 강등(`demote`), 폴더 내 나머지 항목은 낮은 레이트 리밋으로 백그라운드 프리필.
  - Google API `403/429 rate limit` 감지 시 즉시 자동 백오프.
- **동영상 썸네일 & 스트리밍 보안 설계 (`AVAssetResourceLoaderDelegate` 1차 + 토큰 보호 Loopback 2차)**:
  - **1MB 블록 캐시 (`HEAD 2블록` + `TAIL 1블록` + `SPAN 2블록`, 최대 64MB 읽기 제한)**를 사용합니다.
  - **1차 경로 (소켓 미사용, `AVAssetImageGenerator` / `AVPlayer`)**: 네트워크 포트를 열지 않는 **`AVAssetResourceLoaderDelegate` (`cloudvault-stream://` 커스텀 스킴)**로 인메모리 Range 복호화 스트리밍 및 10% 지점 키프레임 추출을 수행합니다(백그라운드 소켓 회수·로컬 포트 탈취 원천 차단).
  - **2차 경로 (`VLCKit` 폴백 전용)**: MKV/AVI/WMV/FLV 등 비표준 코덱만 `127.0.0.1` 루프백 HTTP 서버로 폴백하되, **세션별 256-bit 랜덤 토큰 경로(`/stream/<token>/...`) 검증** 및 포그라운드 복귀 시 자동 소켓 재바인딩을 적용합니다.
- **인앱 뷰어 & 스트리밍 플레이어**:
  - **사진**: 핀치 줌/스와이프 갤러리, EXIF 정보, 공유/사진앱 저장.
  - **동영상 / 오디오**: 로컬 Range 복호화 HTTP 프록시를 통한 **`AVPlayer` / `VLCKit` 즉시 스트리밍 재생** (전체 다운로드 대기 없음, 시크바 탐색 지원, 백그라운드 오디오 재생 및 제어 센터 연동).
  - **문서 / 텍스트**: PDFKit, Markdown/코드 구문 강조 뷰어, `QLPreviewController`(QuickLook).

### 5.6 통합 전송 매니저 & Share Extension (`TransfersView`)
- **큐 및 배치 상태 머신**:
  - 상태: `waiting` → `scanning` (`prepare` / `source` / `target`) → (`asking`: 충돌 또는 날짜만 다름) → `running` (`send` / `folders`) → `done` / `failed` / `cancelled`.
  - **파일 비교 및 충돌 정책**:
    - 충돌 시: `덮어쓰기(replace)`, `건너뛰기(skip)`, `둘 다 유지(keepBoth)`.
    - 이름·크기가 같고 수정일만 다른 파일(`dateOnly`): `묻기(ask)` / `내용 비교(compare)` / `같은 파일로 보기(same)` 정책.
  - **진행률 & 안정적 ETA**: 현재 전송 중인 파일 최대 32개 상세 표시(`퍼센트`, `크기`, `전송 바이트`, `속도`), 전체 남은 시간(ETA) 스무딩 계산.
  - **제어**: 일시정지/재개, 개별 취소/재시도, **맨 앞으로 이동(`moveToFront`)**, 완료 항목 정리.
  - **성능 단계 (`PerfLevel`) & 대역폭 제한**: `보통(normal)` / `빠르게(fast)` / `최대(max)` + 업로드/다운로드 MB/s 상한 스로틀링.
  - **오프라인 및 API 할당량 회복**: 네트워크 끊김 시 `offline` 상태 전환 후 주기적 자동 연결 확인 및 재개; Google 403/429 할당량 초과 시 `waiting-quota` 타이머 대기 후 자동 재개.
  - **iOS 특화 기능**: `BGProcessingTask` 백그라운드 전송 연장 + **Live Activity / Dynamic Island**로 잠금 화면에서도 전송률·남은 파일 확인.
  - **Share Extension**: 외부 앱에서 공유 시 App Group 컨테이너에 스테이징 후 보관함 폴더 피커를 띄워 메인 앱 전송 큐에 적재.

### 5.7 원격 압축 해제 & 비밀번호 금고 (`ArchiveExtract`)
- **지원 포맷 & 분할 압축**: `.zip`, `.7z`, `.rar`, `.tar`, `.gz`, `.bz2`, `.xz` (다중 분할 압축 세트 1개 작업으로 자동 인식).
- **처리 파이프라인**: `받는 중(receive)` → `확인 중(check)` → `암호(password)` → `푸는 중(extract)` → `정리(tidy)` → `올리는 중(upload)`.
- **안전 검사**:
  - **Zip Slip 차단**: 상위 폴더 탈출 경로(`../`) 포함 시 해제 거부.
  - **파일명 충돌 차단**: 대소문자/NFC 정규화 시 겹치는 파일명 쌍 사전 차단.
  - **여유 공간 확인**: 해제 전 기기 임시 폴더 여유 공간 검증.
- **인코딩 선택**: 구형 ZIP 한글/일본어 깨짐 방지를 위해 `자동` / `한국어(CP949)` / `일본어(Shift-JIS)` / `UTF-8` 선택 제공.
- **해제 옵션**:
  - 폴더 감싸기: `자동(단일 루트 폴더가 아니면 압축 파일명 폴더 생성)` / `직접 이름 지정` / `현재 폴더에 바로 풀기`.
  - 해제 후 원본 처리: `그대로 두기(keep)` / `휴지통으로 보내기(trash)` (업로드 100% 확인 후에만 실행, 일부 미확인 시 `kept` 상태로 원본 보존).
- **비밀번호 금고**: 최대 **50개**까지 Keychain에 암호화 저장(라벨 최대 60자, 비밀번호 최대 500자). 암호 걸린 압축 파일 발견 시 저장된 비밀번호를 자동 순차 시도하고, 실패 시 사용자 입력 팝업 + `[이 암호 저장]` 옵션 제공.

### 5.8 Google Drive 휴지통 (`RecycleBinView`)
- Google Drive 휴지통 내 암호화된 파일/폴더를 **실시간 복호화하여 원래 경로·이름·삭제 시각·크기와 함께 표시** (최대 20,000항목, 깊이 60단계 방어).
- 기능: 선택 복원(동일 이름 충돌 검사 포함), 영구 삭제, 휴지통 비우기, 최근 삭제/복원 마커 표시.

### 5.9 MEGA 마이그레이션 & 3단계 무결성 검증
- **MEGA 마이그레이션 (`MigrationView`)**: MEGA 원격의 폴더/파일을 선택하여 `gcrypt` 보관함으로 일괄 암호화 복사. 할당량 대기(`waiting-quota`) 자동 재시도, 실패 항목 재시도, 일시정지/재개.
- **무결성 검증 (`VerifyView`)**:
  - `size`: 파일 수·크기 비교 (가장 빠름)
  - `quick`: 메타데이터·해시 빠른 비교
  - `download`: 실제 복호화 다운로드 검증 (가장 확실함)
  - 결과 요약(누락/불일치/오류 건수) 및 전체 목록 리포트 내보내기.

### 5.10 안전장치, 로컬 백업, 진단 & Google 구독 알림
- **안전장치 및 로컬 백업 (`SafetyService`)**:
  - 앱 설정·즐겨찾기·전송큐 등 핵심 상태 파일 무결성 자동 검사(`ok` / `bad` / `other`) 및 손상 시 자동 자가 복구 또는 사용자 확인 후 복원.
  - 백업 스냅샷 보관 정책: `일일(daily)`, `새 빌드(new-build)`, `복원 전(before-restore)`, `수동(manual)` — **최신 14개 유지(양호 백업 최소 3개 보호)**, **총 50MB** / **개별 파일 20MB** 제한, **최소 여유 디스크 32MB** 확인, SHA-256 매니페스트 검증.
- **문제 해결 & 진단 리포트 (`TroubleshootView`)**:
  - Drive 재연결, 색인 재구축, 썸네일 캐시 비우기, 재생 캐시 설정(`5/10/20/50GB/무제한`, 만료 `1h/1d/7d`), **개인정보·비밀번호·토큰·Drive ID가 자동 마스킹된 진단 리포트 생성 및 공유**.
- **Google 저장 용량 구독 경고 (`SubscriptionMonitor`)**:
  - 종료일(`YYYY-MM-DD`) 7일 이내(`ending-soon`), 종료일 경과(`ended`), 전체 용량 축소 감지(`quota-shrunk`), 용량 초과(`over-quota`) 자동 감지.
  - "내일 다시 알림(`nextMorning`)" 또는 **"보관함 전체를 복호화하여 로컬/외장 USB-C SSD(`파일` 앱)로 일괄 백업"** 원클릭 실행.
- **iOS 전용 보안 강화**: Face ID / Touch ID 앱 잠금, 백그라운드 전환 시 앱 스위처 화면 블러(Privacy Screen), 자동 잠금 시간 설정(즉시 / 1분 / 5분 / 15분).

---

## 6. 추천 GitHub 오픈소스 레포지토리 (검증 완료)

아래 저장소들은 모두 GitHub API를 통해 실존 여부, 최근 활성도, 라이선스를 직접 확인한 검증 목록입니다. Muse Code는 구현 시 아래 라이브러리를 우선 채택하거나 레퍼런스로 참조해야 합니다.

### 6.1 암호화 및 `rclone crypt` 호환 (필수)
| 레포지토리 | 라이선스 | 역할 및 활용 방법 |
| --- | --- | --- |
| [`rclone/rclone`](https://github.com/rclone/rclone) | MIT | `backend/crypt` 공식 스펙 및 Go 테스트 벡터 추출 기준. 필요 시 `gomobile`로 MEGA 마이그레이션용 슬림 `librclone.xcframework` 빌드 |
| [`lithium0003/ccViewer`](https://github.com/lithium0003/ccViewer) | MIT | **최우선 참고 레퍼런스!** 순수 Swift로 작성된 `CryptRclone.swift` (`rclone crypt` EME·Base32·SecretBox 구현) 보유 — 설계 및 테스트 벡터 대조에 직접 참고 |
| [`jedisct1/swift-sodium`](https://github.com/jedisct1/swift-sodium) | ISC | libsodium 공식 Swift 바인딩 (`XSalsa20-Poly1305 SecretBox`, `scrypt` 키 파생) |
| [`krzyzanowskim/CryptoSwift`](https://github.com/krzyzanowskim/CryptoSwift) | NOASSERTION (zlib) | AES-256 블록 암호 (EME 파일명 암호화 구현 기반) |
| [`apple/swift-crypto`](https://github.com/apple/swift-crypto) | Apache-2.0 | SHA-256, HMAC 등 표준 암호 연산 |
| [`golang/mobile`](https://github.com/golang/mobile) | BSD-3-Clause | (선택) MEGA 마이그레이션용 `librclone.xcframework` 생성 도구(`gomobile`) |

### 6.2 Google OAuth2 인증 및 API
| 레포지토리 | 라이선스 | 역할 및 활용 방법 |
| --- | --- | --- |
| [`openid/AppAuth-iOS`](https://github.com/openid/AppAuth-iOS) | Apache-2.0 | **권장**: PKCE 지원 표준 OAuth 2.0 SDK (`ASWebAuthenticationSession` 기반). 사용자가 직접 발급한 Google iOS OAuth Client ID를 동적으로 바꿔 끼우기에 가장 유연함 |
| [`google/GoogleSignIn-iOS`](https://github.com/google/GoogleSignIn-iOS) | Apache-2.0 | 고정 단일 Client ID 사용 시 대안 SDK |
| [`google/google-api-objectivec-client-for-rest`](https://github.com/google/google-api-objectivec-client-for-rest) | Apache-2.0 | Google Drive v3 API 스키마 참조용 (단, Range 스트리밍·메모리 최적화를 위해 `DriveClient`는 `URLSession` 기반 순수 Swift 경량 구현 권장) |

### 6.3 압축 해제 (`VaultArchive`)
| 레포지토리 | 라이선스 | 역할 및 활용 방법 |
| --- | --- | --- |
| [`weichsel/ZIPFoundation`](https://github.com/weichsel/ZIPFoundation) | MIT | ZIP 아카이브 스트리밍 읽기/해제 (메모리 효율 우수) |
| [`OlehKulykov/PLzmaSDK`](https://github.com/OlehKulykov/PLzmaSDK) | 확인 필요 (7z LZMA SDK 기반) | `.7z` 암호화/다중 볼륨 압축 해제 |
| [`abbeycode/UnrarKit`](https://github.com/abbeycode/UnrarKit) | BSD-2-Clause | `.rar` (RAR4/RAR5) 암호화/분할 압축 해제 |
| [`tsolomko/SWCompression`](https://github.com/tsolomko/SWCompression) | MIT | `.tar`, `.gz`, `.bz2`, `.xz` 컨테이너 해제 |

### 6.4 미디어, 이미지 캐싱 및 동영상 폴백 (`VaultMedia`)
| 레포지토리 | 라이선스 | 역할 및 활용 방법 |
| --- | --- | --- |
| [`kean/Nuke`](https://github.com/kean/Nuke) | MIT | SwiftUI 비동기 이미지 디코딩, 다운샘플링, 메모리/디스크 캐싱 파이프라인 |
| [`videolan/vlckit`](https://github.com/videolan/vlckit) | **LGPL-2.1** | Apple `AVFoundation`이 재생·썸네일 추출하지 못하는 MKV/AVI/WMV/FLV 폴백용. **주의**: App Store 배포 시 LGPL 준수를 위해 정적 링크 대신 동적 프레임워크(`Embed & Sign`) 사용 권장 |

> **주의 (채택 제외 목록)**:
> - `arthenica/ffmpeg-kit`은 아카이브(유지보수 종료)되었습니다.
> - `kingslay/KSPlayer` 및 `kingslay/FFmpegKit`은 **GPL-3.0**이므로 App Store 비공개/독점 앱 배포 시 라이선스 충돌이 발생합니다. `AVFoundation` + `VLCKit`(LGPL-2.1 동적 프레임워크) 조합을 사용하십시오.

### 6.5 데이터 영속성, 보안 및 동시성
| 레포지토리 | 라이선스 | 역할 및 활용 방법 |
| --- | --- | --- |
| [`groue/GRDB.swift`](https://github.com/groue/GRDB.swift) | MIT | SQLite + FTS5 초고속 이름 색인, 전송 큐 영속화, WAL 모드 동시 접근(App Group) |
| [`kishikawakatsumi/KeychainAccess`](https://github.com/kishikawakatsumi/KeychainAccess) | MIT | App Group 공유 Keychain 접근 래퍼 |
| [`apple/swift-collections`](https://github.com/apple/swift-collections) | Apache-2.0 | `OrderedDictionary`, `Deque` 등 고성능 큐/캐시 자료구조 |
| [`apple/swift-async-algorithms`](https://github.com/apple/swift-async-algorithms) | Apache-2.0 | `debounce`, `throttle`, 비동기 전송 스트림 제어 |

### 6.6 Meta Muse Code 에이전트 개발·빌드·테스트 자동화
| 레포지토리 | 라이선스 | 역할 및 활용 방법 |
| --- | --- | --- |
| [`getsentry/MobileBuildMCP`](https://github.com/getsentry/MobileBuildMCP) | MIT | **핵심 MCP 서버!** Muse Code가 Xcode 빌드, 시뮬레이터 실행/스크린샷 캡처, UI 트리·로그 확인, 테스트 실행을 자율적으로 수행하도록 연결 |
| [`yonaskolb/XcodeGen`](https://github.com/yonaskolb/XcodeGen) | MIT | `project.yml` 선언 파일로 `.xcodeproj` 자동 생성 (멀티에이전트 병렬 편집 시 `.pbxproj` 머지 충돌 방지) |
| [`nicklockwood/SwiftFormat`](https://github.com/nicklockwood/SwiftFormat) | MIT | 일관된 Swift 코드 포맷 자동화 |
| [`realm/SwiftLint`](https://github.com/realm/SwiftLint) | MIT | Swift 6 동시성·코드 스멜·규칙 강제 |
| [`swiftlang/swift-testing`](https://github.com/swiftlang/swift-testing) | Apache-2.0 | 최신 매크로(`@Test`, `#expect`) 기반 단위·통합 테스트 |
| [`pointfreeco/swift-snapshot-testing`](https://github.com/pointfreeco/swift-snapshot-testing) | MIT | iPhone/iPadOS 라이트·다크 모드 UI 스냅샷 회귀 테스트 |
| [`fastlane/fastlane`](https://github.com/fastlane/fastlane) | MIT | TestFlight / App Store 서명 및 배포 자동화 |

---

## 7. 단계별 개발 로드맵 (Milestones M0 ~ M8)

| 단계 | 목표 | 핵심 산출물 및 완료 기준 (Acceptance Criteria) |
| --- | --- | --- |
| **M0** | 프로젝트 부트스트랩 | `project.yml`, 로컬 SPM 6종 골격, `CloudVaultApp`·`FileProvider`·`Share` 타깃 생성, `SwiftFormat`/`SwiftLint` 설정, 시뮬레이터 빈 앱 빌드 성공 |
| **M1** | `VaultCrypto` (암호화 코어) | `scrypt`, AES-256-EME+base32hex 파일/폴더명, SecretBox 64KiB 청크 스트림, Range Seek 복호화, `rclone obscure`, 복구 키트 파서/라이터 구현 및 **`rclone` 공식 테스트 벡터 100% 통과** |
| **M2** | `DriveClient` + 인증 + Setup | Google OAuth2 PKCE(`AppAuth-iOS`), Drive v3 목록/다운로드/업로드/삭제/용량 조회, 4단계 Setup 화면, 데스크톱 `CloudVault-복구키트.txt`로 실제 Drive 보관함 연결 검증 |
| **M3** | 보관함 탐색기 & 즐겨찾기 | iPhone 탭뷰 + iPad 3-컬럼/인스펙터, 폴더 트리/브레드크럼/히스토리 복원, 리스트/아이콘/분류/정렬, CRUD(이동·병합 충돌 해결, Undo 삭제), 즐겨찾기(500폴더/5000항목) |
| **M4** | 로컬 색인 검색 & 휴지통 | `GRDB` FTS5 색인 구축/증분 갱신, 폴더 범위 칩 검색, 검색 결과→원본 폴더 점프, 최근 검색어, 속성 집계, Google Drive 휴지통 실시간 복호화·복원·비우기 |
| **M5** | 통합 전송 매니저 & 백그라운드 | 업/다운로드 큐, 스캔·비교·충돌·날짜차이 정책, 안정적 ETA, 성능/대역폭 제한, 오프라인 자동 재개, `BGProcessingTask` + Live Activity / Dynamic Island |
| **M6** | 썸네일 & 인앱 미디어 플레이어 | 4단계 렌디션 & LRU 캐시(1/2/4/8GB), 로컬 HTTP Range 복호화 프록시, `AVAssetImageGenerator` + `VLCKit` 동영상 썸네일(1MB 2/1/2 블록·10% 지점), 인앱 사진·영상·오디오·문서 뷰어, 재생 캐시 |
| **M7** | 압축 해제·검증·마이그레이션 | `VaultArchive`(ZIP/7z/RAR/TAR, Zip Slip/충돌 차단, 인코딩 선택, Keychain 비밀번호 금고 50개), 3단계 무결성 검증, MEGA 마이그레이션(슬림 `librclone.xcframework`) |
| **M8** | OS 통합·안전장치·최종 QA | `FileProviderExtension` (`파일` 앱 연동), `ShareExtension`, 로컬 백업(14개/50MB)·자가복구·마스킹 진단 리포트, Google 구독 알림, Face ID 앱 잠금, iPhone/iPad 실기기·스냅샷 전체 QA |

---

## 8. Meta Muse Code 운용 및 최적화 가이드

이 프로젝트는 **Meta Muse Code** (`muse`)가 macOS Apple Silicon 환경에서 자율적으로 계획·구현·테스트하도록 설계되었습니다.

### 8.1 권장 모델 역할 배분
- **Lead / 아키텍트**: `muse-wonder-1.0` (`--reasoning-effort high`) — 마일스톤 설계, 패키지 인터페이스 정의, 최종 코드 리뷰.
- **구현 워커 (`.agents/agents/ios-worker.md`)**: `muse-ember-1.1` (`medium`) — 독립 패키지/화면 구현 및 단위 테스트 작성.
- **암호·보안 검증 (`.agents/agents/crypto-verifier.md`)**: `muse-spark-1.2` (`high`) — `VaultCrypto` 호환성 및 민감정보 마스킹 감사.

### 8.2 macOS Seatbelt 샌드박스 대응 팁
Muse Code는 기본적으로 macOS Seatbelt 샌드박스 안에서 실행되며, 워크스페이스 루트와 임시 디렉터리 외 시스템 전역 경로(`~/Library/Developer/Xcode/DerivedData` 등)로의 쓰기가 차단될 수 있습니다.
- 모든 `xcodebuild` 명령은 반드시 **`-derivedDataPath ./.derived-data`** 플래그를 붙여 워크스페이스 내부(`.gitignore`에 포함됨)에 산출물을 기록하십시오.
- `xcodebuild` 및 시뮬레이터 UI 제어가 필요할 때는 `MobileBuildMCP` 서버를 통해 실행하면 가장 안정적입니다.
- 워크스페이스 내 `.git`, `.muse`, `.agents` 디렉터리는 샌드박스에 의해 보호(읽기 전용)되므로, 에이전트가 임의로 설정이나 히스토리를 변조하지 않습니다.

### 8.3 공개 Apple Silicon 빌드(`aarch64-apple-darwin`) 참고 사항
현재 공개된 `aarch64-apple-darwin` Muse Code 바이너리에는 V8 Workflow 스크립트 엔진이 제외되어 있을 수 있습니다. 이 경우 `/workflows` 대신 **일반 서브에이전트(`subagents`)를 병렬로 호출**하고, 각 워커가 수정하는 Swift 패키지/폴더 소유권을 겹치지 않게(예: 워커 A는 `Packages/VaultCrypto`, 워커 B는 `Packages/DriveClient`) 분리해 지시하십시오.

### 8.4 Linux / Ubuntu · 원격 크로스플랫폼 Muse Code 운용 전략
Muse Code가 macOS가 아닌 **Linux (Ubuntu) / 원격 컨테이너**에서 실행될 때는 다음 원칙을 따릅니다. 상세 케이스(Case 1~10)는 [RISK_AND_CROSS_PLATFORM_MITIGATION.md](RISK_AND_CROSS_PLATFORM_MITIGATION.md)를 참고하십시오.
- **부트스트랩**: `./scripts/setup-ubuntu.sh`로 `libsodium-dev`, `libsqlite3-dev`, `rclone` 등을 설치하고, `./scripts/verify-env.sh`로 코어 패키지 `swift test` + Apple SDK 오염 검사를 실행합니다.
- **실시간 `rclone` 오라클 테스트**: Ubuntu에 설치된 `rclone` 바이너리를 이용해 `VaultCrypto` 암복호화 결과를 실시간 교차 검증합니다.
- **iOS UI / Xcode 빌드 검증 위임**: Linux에서는 `xcodebuild`가 불가능하므로 `VaultAppleAdapters` / `VaultUI` / `Apps/` 변경 사항은 **GitHub Actions `macos-15` CI (`.github/workflows/ci.yml`)**에 푸시 후 `gh run watch`로 실제 Xcode 빌드·테스트 통과를 확인합니다.
