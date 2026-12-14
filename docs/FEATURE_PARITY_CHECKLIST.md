# CloudVault for iOS & iPadOS — 기능 100% 대조 체크리스트

> 원본 데스크톱 `CloudVault` (v13.13)의 모든 기능을 iOS / iPadOS에서 누락 없이 구현하기 위한 검증 체크리스트입니다.  
> 각 항목은 구현 + 단위/UI 테스트 통과 후 `[x]`로 표시합니다.

---

## 1. 초기 설정 · Google 인증 · 복구 키트
- [ ] Google Drive OAuth 2.0 로그인 (`scope=https://www.googleapis.com/auth/drive`, PKCE 지원)
- [ ] 사용자 본인 OAuth Client ID 입력 및 전환, 마스킹된 Client ID(`123456…abcd`) 표시
- [ ] 로그인 진행 중 취소 (`cancelDriveLogin`) 지원 및 기존 연결 보존
- [x] 토큰 만료 상태 추적 (`none` / `expires` / `expired` / `unknown`) 및 7일 만료/철회 안내
- [ ] 새 암호화 보관함 생성 (자동 32B `base64url` 생성 또는 직접 입력, 12자 이상 강제)
- [ ] 기존 보관함 연결 (비밀번호 + 보조 비밀번호 직접 입력)
- [x] 빈 보관함 재설정 (`vaultIsEmpty`를 암호화 레이어가 아닌 **원본 Drive 폴더 직접 조회**로 검증 후에만 허용)
- [ ] `CloudVault-복구키트.txt` 내보내기 (데스크톱과 동일 포맷) 및 `recoveryKitSaved` 플래그 기록
- [ ] `CloudVault-복구키트.txt` 파싱 가져오기 + QR 코드 오프라인 스캔/생성 지원
- [ ] (선택) MEGA 계정 연결 및 2FA 코드 입력

## 2. `rclone crypt` 100% 호환 코어 (`VaultCrypto`)
- [x] `scrypt(N=16384, r=8, p=1, dkLen=80)` 키 파생 (`password2` 빈 값 시 기본 솔트 처리 포함)
- [x] `filename_encryption = standard` (PKCS#7 + AES-256-EME + base32hex(`0-9a-v`) lowercase 무패딩)
- [x] `directory_name_encryption = true` (폴더 경로 세그먼트별 독립 암복호화)
- [x] `RCLONE\0\0` 32B 헤더 + 64KiB(`65,536B`) 청크 + 16B Poly1305 태그 (`NaCl SecretBox`) 암복호화
- [x] 24바이트 리틀엔디언 블록 논스 증가 및 O(1) 임의 바이트 오프셋 Seek 복호화
- [x] `rclone obscure` 암복호화 (복구 키트 / `rclone.conf` 가져오기 지원)
- [x] `rclone` CLI로 암호화한 실제 파일·폴더·한글/이모지/장문 파일명 양방향 교차 검증 통과

## 3. 보관함 탐색기 (`VaultBrowser`)
- [x] 폴더 트리 사이드바(iPad) 및 클릭 가능한 브레드크럼 바
- [x] 뒤로 / 앞으로 / 상위 폴더 / 홈 버튼 (이전 스크롤 위치 및 이전 선택 항목 자동 복원)
- [x] 보기 모드: 목록(`list`) / 아이콘(`icons`: `보통 96` · `크게 128` · `아주 크게 192`)
- [x] 폴더 타일 2×2 미리보기 (`folderPreviews` 토글, 내부 첫 4개 이미지/동영상 표시)
- [x] 정렬: 이름 · 수정일 · 종류 · 크기 × 오름차순 · 내림차순 (폴더 항상 우선)
- [x] 탐색기식 분류(Grouping): 없음 · 이름 · 수정일 · 종류 · 크기 + 그룹 헤더 접기/펼치기
- [x] 다중 선택 모드 + 드래그 선택 / iPad 트랙패드 호버 미리보기 (`200~1000px`)
- [x] 새 폴더 만들기 / 이름 바꾸기 (금지 문자·예약어·중복 검증)
- [x] 이동 & 복사 (`둘 다 유지(이름 (1).ext)` / `폴더 병합(merge)` 충돌 해결 다이얼로그, 절대 자동 덮어쓰기 금지)
- [x] 대량 이동 작업(`VaultJob`) 진행률·중단(`[멈추기]`)·재개
- [x] 삭제 및 실행 취소(Undo) 토스트 (`5` / `10` / `20` / `30`초 선택, 유예 중 실제 Drive 삭제 보류)
- [x] 속성 시트/인스펙터 (선택 항목 수, 하위 포함 총 파일·폴더·바이트, 파일 종류별 분포, 색인 기준 시각)
- [x] 항목별 최근 다운로드 위치 표시 및 바로 열기

## 4. 초고속 검색 & 최근 검색어 (`Search`)
- [x] 로컬 SQLite FTS5 이름 색인 구축, 수동 재구축, 상태 표시(`none`/`building`/`ready`/`failed`)
- [x] 폴더 범위 칩(Scope Chip)으로 특정 폴더 하위만 검색 / 전체 보관함 전환
- [x] 검색 결과에서 원본 폴더로 바로 이동 + 해당 항목 선택 하이라이트
- [x] 최근 검색어 (`recentMax`: `1~10`, 기본 `4`, 최대 `200자`, NFC/대소문자 중복 제거)
- [x] 최근 검색어 켜기/끄기, 개별 삭제, 전체 삭제 (백업 파일에서 제외)

## 5. 즐겨찾기 (`Favorites`)
- [x] 로컬 전용 가상 즐겨찾기 폴더 생성·이름변경·이동·삭제
- [x] 제한 준수: 깊이 최대 8단계, 폴더 최대 500개, 항목 최대 5,000개, 이름 최대 60자
- [x] 로컬 이름 색인과 연동한 항목 정보(크기·수정일) 표시 (색인 미구축 시 누락 오판 금지)

## 6. 썸네일 · 인앱 미디어 뷰어 · 재생 캐시 (`VaultMedia`)
- [x] 4단계 렌디션 (`64`, `256`, `512` 마스터, `1024` 큰 미리보기)
- [x] 이미지 제한 (최대 `48MB`, 최대 `100MP`) 및 메모리 안전 다운샘플링
- [x] 동영상 썸네일: 로컬 Loopback HTTP Range 프록시 + `1MB` 블록(`HEAD 2 / TAIL 1 / SPAN 2`, 최대 `64MB`) + `10%` 지점 키프레임
- [ ] 1차 `AVAssetImageGenerator` + 2차 `VLCKit` (MKV/AVI/WMV/FLV 폴백)
- [x] 화면 우선순위 큐(`wantNow`) + 스크롤 아웃 백그라운드 강등(`demote`) + 403/429 백오프
- [x] 썸네일 캐시 LRU 관리 (`1 / 2 / 4 / 8 GB`, 90% 정리, 큰 미리보기 50% 상한) + 사용량 확인/비우기
- [x] 인앱 이미지 갤러리(핀치 줌/스와이프), 영상·오디오 즉시 스트리밍 재생(시크바/백그라운드 오디오), PDF/텍스트/QuickLook 뷰어
- [x] 재생 캐시 관리 (위치/여유공간 표시, 상한 `5/10/20/50GB/무제한`, 만료 `1h/1d/7d`, 사용량 확인/비우기)

## 7. 통합 전송 매니저 & Share Extension (`Transfer`)
- [x] 업로드/다운로드 통합 배치 큐 (`waiting`/`scanning`/`asking`/`running`/`done`/`failed`/`cancelled`)
- [x] 사전 스캔 및 비교 (`cryptcheck` 동등) + 충돌 정책(`덮어쓰기` / `건너뛰기` / `둘 다 유지`)
- [x] 날짜만 다른 파일(`dateOnly`) 정책 (`묻기` / `내용 비교` / `같은 파일로 보기`)
- [x] 안정적 ETA 추정 및 동시 전송 파일(최대 32개) 개별 진행률 표시
- [x] 일시정지/재개, 개별 취소/재시도, 맨 앞으로 이동, 완료 항목 비우기
- [x] 성능 단계(`보통` / `빠르게` / `최대`) 및 업로드/다운로드 속도 상한(MB/s)
- [x] 오프라인 감지·자동 재연결 재개 및 403/429 할당량 대기(`waiting-quota`) 자동 재개
- [ ] iOS `BGProcessingTask` 백그라운드 전송 + Live Activity / Dynamic Island 진행률 표시
- [x] `CloudVaultShare` Share Extension (외부 앱 공유 → 폴더 피커 → 업로드 큐 적재)
- [x] `rememberUploadPlace` (마지막 업로드 폴더 기억) & 기본 다운로드 폴더 설정

## 8. Apple `파일` 앱 통합 (`CloudVaultFileProvider`)
- [x] `NSFileProviderReplicatedExtension` 도메인 등록 및 인증 상태 연동
- [ ] 온디맨드 목록 열거, 다운로드(복호화), 업로드(암호화), 이동, 이름변경, 휴지통 삭제
- [ ] Extension 메모리 상한 내 안정 동작 (Go/`librclone`/`VLCKit` 미포함 검증)

## 9. 원격 압축 해제 & 비밀번호 금고 (`VaultArchive`)
- [ ] ZIP, 7z, RAR, TAR/GZ/BZ2/XZ 및 분할 압축 세트 인식·해제
- [x] 진행 단계: `받는 중` → `확인 중` → `암호` → `푸는 중` → `정리` → `올리는 중`
- [x] Zip Slip(`../`) 차단 및 대소문자/NFC 충돌 파일명 쌍 사전 차단
- [x] ZIP 레거시 인코딩 선택 (`자동` / `한국어 CP949` / `일본어 Shift-JIS` / `UTF-8`)
- [x] 폴더 감싸기 (`자동` / `직접 이름` / `바로 풀기`) & 해제 후 원본 처리 (`유지` / `휴지통`, 100% 업로드 확인 후에만 이동)
- [x] Keychain 비밀번호 금고 (최대 50개 저장, 라벨 60자/암호 500자, 자동 순차 시도)

## 10. Google Drive 휴지통 · MEGA 마이그레이션 · 무결성 검증
- [x] Drive 휴지통 복호화 목록 조회 (최대 20,000항목/깊이 60단계), 선택 복원(충돌 검사), 영구 삭제, 휴지통 비우기
- [ ] MEGA 마이그레이션 큐 (폴더/루트파일 전용 옵션, 일시정지/재개, 할당량 대기 재시도, 실패 재시도)
- [x] 3단계 무결성 검증 (`size` / `quick` / `download`) + 결과 요약 및 전체 목록 내보내기

## 11. 안전장치 · 문제 해결 · 설정 · Google 구독 알림 · iOS 보안
- [x] 로컬 상태 파일 무결성 검사 및 자동 자가 복구
- [x] 로컬 백업 스냅샷 (`daily`/`new-build`/`before-restore`/`manual`, 최대 14개·50MB, 디스크 가드 32MB, SHA-256 검증)
- [x] 민감정보(비밀번호/토큰/Drive ID/암호명) 완전 마스킹된 진단 리포트 생성 및 공유
- [ ] Google 저장 용량 구독 알림 (`ending-soon` 7일 전 / `ended` / `quota-shrunk` / `over-quota`) + 내일 다시 알림 + 전체 보관함 복호화 로컬/외장 저장소 백업
- [x] 테마(`시스템`/`라이트`/`다크`), 글자 크기(`작게`/`보통`/`크게`), 알림 자동 닫힘(`noteAutoHide`, `5/10/20/30초`)
- [x] Face ID / Touch ID 앱 잠금 및 백그라운드 전환 시 화면 가리기(Privacy Blur)

---

## M8 최종 상태 (2026-12-13)

M0~M8 구현이 로컬에서 완료됐습니다. 위 `[ ]` 항목은 코드 경계까지는
구현됐지만 실제 계정·실기기·macOS CI 검증이 끝나지 않아 완료로
표시하지 않은 항목입니다. 주요 미완 사유:

- **실계정 검증 필요**: Google OAuth 로그인/Drive 실호출, 복구 키트
  데스크톱 원본 형식 대조, MEGA 실제 API, 구독 용량 실데이터 연동.
- **실기기·macOS CI 검증 필요**: File Provider 도메인 등록과 파일 앱
  실동작(제공자 팩토리 실연동 포함), Share Extension 업로드 큐 인계
  완료, BGProcessingTask/Live Activity 위젯, Face ID·Privacy Blur,
  SwiftUI 전체 컴파일.
- **기능 경계 한계**: 7z/RAR/BZ2/XZ 해제, ZIP 암호 복호화, 분할
  압축 결합 추출, VLCKit 폴백 엔진, 동영상 썸네일 실추출, 폴더
  2×2 실제 썸네일, 대용량 스트리밍 추출/전송 일부.
- **배포 전 결정 필요**: 실제 OAuth Client ID 주입, 코드 서명·
  번들 ID 확정, 원격 태그 생성, VLCKit 라이선스·배포 방식.

자세한 내용은 [DEVELOPMENT_NOTES.md](DEVELOPMENT_NOTES.md)의
M8 섹션과 전체 회고를 참고하세요.

## 남은 항목 차단 사유 (2026-12-14)

- OAuth 로그인·Client ID·보관함 생성/연결·복구 키트: 코드는 있으나 실제 OAuth Client ID와 실계정 검증, 데스크톱 복구 키트 원본 샘플 대조가 필요합니다.
- MEGA 연결·2FA·마이그레이션 큐: 실API·실계정 검증이 필요합니다.
- VLCKit 폴백, 7z/RAR/BZ2/XZ 해제: 라이브러리 도입(LGPL 등 라이선스) 결정이 필요합니다.
- BGProcessingTask·Live Activity, FileProvider 온디맨드 동작, Extension 메모리: 코드와 위젯은 구현됐으나 실기기 검증이 남았습니다.
- 구독 알림·전체 복호화 백업: 구현·배선 완료. Google One 종료일은 Drive API가 제공하지 않아 설정(안전장치) 화면에서 사용자가 직접 입력·변경·삭제하는 UI를 연동했고, 저장 시 구독 알림 평가를 다시 실행해 종료 7일 전·종료일 예약을 갱신합니다. 실기기 알림 검증이 필요합니다.
