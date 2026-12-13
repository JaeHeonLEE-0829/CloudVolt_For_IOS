# Muse Code 마일스톤 실행 런북 (`MUSE_RUNBOOK.md`)

> 사용자가 채팅(아이폰 Muse 앱 포함)에서 **"M0~M1 시작해줘"**, **"M2 진행해줘"**, **"다음 단계 진행해줘"**처럼 짧게 지시하면, Muse Code는 이 문서의 해당 마일스톤 지침을 **전체 작업 프롬프트로 간주**하여 순서대로 실행합니다.

---

## 공통 실행 절차 (모든 마일스톤 시작 전 필수)

1. `AGENTS.md`, `docs/PRD_AND_ARCHITECTURE.md`, `docs/RISK_AND_CROSS_PLATFORM_MITIGATION.md`, `docs/FEATURE_PARITY_CHECKLIST.md`, `.agents/memory/MEMORY.md`를 먼저 읽고 불변 원칙을 확인한다.
2. 현재 OS(`uname -s`)를 확인한다.
   - **Linux / Ubuntu 원격 환경**: `libsodium-dev`, `libsqlite3-dev`, `rclone`, `swift`가 없다면 `./scripts/setup-ubuntu.sh`를 실행해 환경을 맞춘다.
   - **macOS 환경**: `xcodegen`, `swiftformat`, `swiftlint` 존재를 확인한다.
3. **2-Tier 크로스플랫폼 경계 엄수**:
   - Tier 1 (`Packages/VaultCrypto`, `Packages/DriveClient`, `Packages/VaultCore`): Apple 전용 SDK `import` 절대 금지, 네트워크 파일은 `#if canImport(FoundationNetworking) import FoundationNetworking #endif` 필수.
   - Tier 2 (`Packages/VaultAppleAdapters`, `Packages/VaultMedia`, `Packages/VaultArchive`, `Packages/VaultUI`, `Apps/`): Apple 전용 구현 격리.
   - Extension 타깃(`CloudVaultFileProvider`, `CloudVaultShare`)에는 `VLCKit`, `librclone` 절대 금지.
4. **완료 및 검증 규칙**:
   - 작업 후 반드시 `./scripts/verify-env.sh`를 실행해 실제 출력으로 통과를 확인한다.
   - Linux 환경에서는 Tier 2(iOS UI/Xcode 타깃)를 로컬 검증 완료로 보고하지 말고, 사용자 승인 후 커밋·푸시하여 GitHub Actions `macos-15` CI(`.github/workflows/ci.yml`)로 검증한다.
   - 완료된 항목은 `docs/FEATURE_PARITY_CHECKLIST.md`에서 `[x]`로 갱신한다.
   - 사용자가 명시적으로 요청하기 전에는 `git commit` / `git push`를 수행하지 않는다.

---

## 마일스톤별 상세 실행 지침

### M0 — 프로젝트 골격 & 도구 설정
- **목표**: XcodeGen + 로컬 SPM 2-Tier 패키지 + 린트/포맷 설정 완성.
- **작업 내용**:
  1. `project.yml` 생성: `CloudVaultApp`(iOS 18+ / iPadOS 18+), `CloudVaultFileProvider`(`NSFileProviderReplicatedExtension`), `CloudVaultShare`(Share Extension), App Group `group.local.cloudvault`, OAuth URL Scheme 변수(`CLOUDVAULT_OAUTH_REVERSED_CLIENT_ID`).
  2. Tier 1 패키지 골격 생성: `Packages/VaultCrypto`, `Packages/DriveClient`, `Packages/VaultCore` (`Package.swift` Swift 6 StrictConcurrency 활성화, Linux `swift test` 통과 확인).
  3. Tier 2 패키지 골격 생성: `Packages/VaultAppleAdapters`, `Packages/VaultMedia`, `Packages/VaultArchive`, `Packages/VaultUI`.
  4. `.swiftformat`, `.swiftlint.yml` 생성.
- **완료 기준**: `./scripts/verify-env.sh` 통과 + `project.yml` YAML 유효성 및 Extension 가드레일 통과.

### M1 — `VaultCrypto` (순수 Swift `rclone crypt` 100% 호환 코어)
- **목표**: 데스크톱 `CloudVault`와 바이트 단위로 100% 호환되는 암복호화 코어 완성.
- **작업 내용**:
  1. `scrypt(N=16384, r=8, p=1, dkLen=80)` 키 파생 (`password2` 빈 값일 때 rclone 표준 기본 16B 솔트 적용).
  2. 파일명/폴더명 암복호화: 입력 전 **Unicode NFC 정규화 강제** → PKCS#7(16B) → AES-256-EME → base32hex(`0-9a-v`) lowercase 무패딩 (`filename_encryption=standard`, `directory_name_encryption=true`).
  3. 파일 내용 암복호화: `RCLONE\0\0` 32B 헤더 + 64KiB SecretBox 청크 + 16B Poly1305 태그 + 24B 리틀엔디언 논스 증가 + O(1) 임의 오프셋 Range Seek 복호화.
  4. `rclone obscure` 암복호화 및 `CloudVault-복구키트.txt` 양방향 파서/생성기.
  5. 단위 테스트 + 환경에 `rclone` CLI가 있으면 **실제 `rclone` 바이너리와의 양방향 바이트 대조 오라클 테스트**(한글 NFC/NFD, 0B, 64KiB 경계, 다중 청크, Range Seek, 변조 태그 인증 실패).
- **완료 기준**: `swift test --package-path Packages/VaultCrypto` 및 `./scripts/verify-env.sh` 100% 통과.

### M2 — `DriveClient` + Google OAuth PKCE + 초기 설정 (`Setup`)
- **목표**: Google Drive v3 연동 및 데스크톱 복구 키트로 실제 보관함 연결.
- **작업 내용**:
  1. `Packages/DriveClient` (Tier 1): Drive REST API v3 (목록, Range 다운로드, Resumable 업로드, 폴더 생성/이동/이름변경/휴지통, Changes, About 용량 조회) + Mock `URLProtocol` 테스트.
  2. `Packages/VaultAppleAdapters` (Tier 2): `AppAuth-iOS` PKCE OAuth, App Group 공유 Keychain(`AfterFirstUnlockThisDeviceOnly`), 복구 키트 가져오기/내보내기 및 QR 스캔 어댑터.
  3. `vaultIsEmpty`는 반드시 crypt 레이어가 아닌 **Drive 원본 폴더 직접 조회**로 구현.
  4. `Packages/VaultUI`: 4단계 Setup 온보딩 UI (Google 로그인, 새 보관함/기존 보관함/복구키트, 복구키트 저장 확인, MEGA 선택 연결).
- **완료 기준**: Tier 1 `swift test` 통과 + macOS CI 빌드 통과.

### M3 — 보관함 탐색기 & 즐겨찾기
- **목표**: iPhone/iPadOS 적응형 파일 탐색기 및 로컬 즐겨찾기 완성.
- **작업 내용**:
  1. `VaultCore`: 즐겨찾기 엔진(최대 500폴더 / 5,000항목 / 깊이 8단계 / 이름 60자), 정렬/분류(Grouping), 이동/병합 충돌 정책(`keepBoth`/`merge`), 삭제 유예 Undo 타이머(`5/10/20/30초`), 네비게이션 히스토리(스크롤·선택 복원).
  2. `VaultUI`: iPhone 4탭 + iPadOS `NavigationSplitView` 3-컬럼/우측 인스펙터, 원본 브랜드 컬러(`#2C62D6` 및 파일 종류별 8종 틴트), 목록/아이콘(중·대·특대)/분류 헤더, 다중 선택, 드래그 앤 드롭, 키보드 단축키, 트랙패드 호버 미리보기(`200~1000px`).
- **완료 기준**: `VaultCore` 단위 테스트 + macOS CI 통과.

### M4 — 로컬 FTS5 색인 검색 & Google Drive 휴지통
- **목표**: 초고속 로컬 검색, 속성 집계, Drive 휴지통 실시간 복호화 복원.
- **작업 내용**:
  1. `VaultCore`: `GRDB.swift` SQLite WAL + FTS5 로컬 이름 색인 구축/증분 갱신, 폴더 범위 칩 검색, 검색 결과→원본 폴더 점프, 최근 검색어(1~10개, 200자, NFC 중복 제거, 백업 제외), 선택 항목 다중 속성 집계.
  2. `VaultCore` + `VaultUI`: Google Drive 휴지통 복호화 목록(최대 20,000항목/깊이 60단계), 선택 복원(충돌 검사), 영구 삭제, 휴지통 비우기.
- **완료 기준**: `VaultCore` FTS5·휴지통 테스트 + macOS CI 통과.

### M5 — 통합 전송 매니저 & 백그라운드 전송
- **목표**: 업로드/다운로드 통합 큐, 비교/충돌, 안정적 ETA, 백그라운드 연장.
- **작업 내용**:
  1. `VaultCore`: 배치 상태 머신(`waiting`/`scanning`/`asking`/`running`/`done`/`failed`/`cancelled`), `cryptcheck` 동등 비교, 충돌(`replace`/`skip`/`keepBoth`), 날짜만 다른 파일(`ask`/`compare`/`same`), 스무딩 ETA, 성능 단계(`normal`/`fast`/`max`) 및 MB/s 제한, 오프라인/403·429 자동 재시도.
  2. `VaultAppleAdapters` + `VaultUI`: `BGProcessingTask`, Live Activity / Dynamic Island 진행률, 플로팅 미니 전송 바, iPad 다중 창 전송 모니터.
- **완료 기준**: 전송 상태 머신·ETA·충돌 테스트 + macOS CI 통과.

### M6 — 썸네일 엔진 & 인앱 미디어 스트리밍 플레이어
- **목표**: 4단계 이미지 썸네일, 동영상 Range Read 썸네일/스트리밍, 재생 캐시.
- **작업 내용**:
  1. `VaultMedia`: 64/256/512/1024px 렌디션 및 1/2/4/8GB LRU 캐시(48MB/100MP 제한, 90% 정리, 큰 미리보기 50% 상한), `wantNow` 우선순위 + `demote` 백그라운드 강등 + 403/429 백오프.
  2. 동영상 1MB 블록 캐시(`HEAD 2 / TAIL 1 / SPAN 2`, 최대 64MB) + **1차 `AVAssetResourceLoaderDelegate` (소켓 미사용)** + **2차 `VLCKit`용 256-bit 토큰 보호 `127.0.0.1` Loopback 프록시**(백그라운드 복귀 자동 재바인딩).
  3. 인앱 사진 갤러리, 영상·오디오 스트리밍 플레이어, PDF/텍스트/QuickLook 뷰어, 재생 캐시(`5/10/20/50GB/무제한`, `1h/1d/7d`).
- **완료 기준**: 블록 캐시·LRU·토큰 검증 테스트 + macOS CI 통과.

### M7 — 원격 압축 해제 & 비밀번호 금고 · 무결성 검증 · MEGA 마이그레이션
- **목표**: 보관함 내 압축 해제, 3단계 검증, MEGA 마이그레이션 완성.
- **작업 내용**:
  1. `VaultArchive`: ZIP/7z/RAR/TAR 및 분할 압축 해제, Zip Slip·파일명 충돌 사전 차단, CP949/Shift-JIS/UTF-8 인코딩 선택, 폴더 감싸기·원본 처리(100% 업로드 확인 후 휴지통), Keychain 비밀번호 금고(최대 50개 자동 순차 시도).
  2. `VaultCore` + `VaultUI`: 3단계 무결성 검증(`size`/`quick`/`download`) 및 리포트 내보내기, MEGA 마이그레이션 큐(메인 앱 전용 선택적 슬림 `librclone.xcframework`).
- **완료 기준**: Zip Slip/충돌/검증 테스트 + macOS CI 통과.

### M8 — File Provider · Share Extension · 안전장치 · 구독 알림 · 최종 QA
- **목표**: Apple `파일` 앱 및 공유 시트 통합, 백업/진단/구독 알림/보안 잠금 완성.
- **작업 내용**:
  1. `CloudVaultFileProvider`: `NSFileProviderReplicatedExtension` (온디맨드 목록·복호화·암호화·이동·삭제, 피크 메모리 엄수).
  2. `CloudVaultShare`: Share Extension (공유 시트 → 보관함 폴더 피커 → 업로드 큐 적재).
  3. `VaultCore` + `VaultUI`: 로컬 상태 백업(최대 14개·50MB·32MB 디스크 가드·SHA-256), 민감정보 완전 마스킹 진단 리포트, Google 구독 알림(`ending-soon` 7일/`ended`/`quota-shrunk`/`over-quota` + 로컬/외장 저장소 전체 복호화 백업), Face ID/Touch ID 앱 잠금 및 백그라운드 Privacy Blur.
- **완료 기준**: `FEATURE_PARITY_CHECKLIST.md` 전 항목 완료 + `ubuntu-24.04` 및 `macos-15` CI 전체 통과.
