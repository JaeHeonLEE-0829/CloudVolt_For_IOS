# CloudVault for iOS & iPadOS

> **Google Drive `rclone crypt` 암호화 보관함 — iOS / iPadOS 네이티브 포팅 프로젝트**  
> 데스크톱 `CloudVault` (`JaeHeonLEE-0829/CloudVault`, v13.13)의 모든 기능과 암호화 규격을 100% 호환하면서, iPhone 및 iPadOS 환경에 최적화된 세련된 네이티브 UX/UI로 재탄생시키는 프로젝트입니다.

---

## 핵심 목표

1. **100% 암호화·데이터 호환성**: 데스크톱 `CloudVault`와 동일한 Google Drive `rclone crypt` (`standard` 파일명 암호화, `base32` 설정의 base32hex 인코딩, 폴더명 암호화, `NaCl SecretBox` 64KiB 청크 암호화) 규격을 준수하여, PC·iPhone·iPad 간 동일한 보관함을 실시간으로 공유합니다.
2. **100% 기능 동등성**: 탐색기, 초고속 로컬 색인 검색, 즐겨찾기, 이미지·동영상 썸네일, 재생 캐시, 통합 전송 매니저, 원격 압축 해제 & 암호 금고, Google Drive 휴지통 복원, 3단계 무결성 검증, 안전장치·로컬 백업·진단 리포트, Google 저장 용량 구독 알림까지 누락 없이 구현합니다. MEGA에서 가져오기는 PC 버전에서만 할 수 있습니다.
3. **세련된 iOS / iPadOS 네이티브 UX/UI**:
   - **iPhone**: 한 손 조작 중심의 하단 탭 바, 플로팅 미니 전송 바, 롱프레스 미리보기, Dynamic Island / Live Activity 전송 진행률, Face ID 앱 잠금.
   - **iPadOS**: `NavigationSplitView` 사이드바 레이아웃, 다중 창(`WindowGroup`), 트랙패드 호버 미리보기, 키보드 단축키, Split View 드래그 앤 드롭.
   - **OS 깊은 통합**: Apple `파일` 앱 연동(`NSFileProviderReplicatedExtension`), 시스템 공유 시트(`Share Extension`), 백그라운드 전송(`BGProcessingTask`).

---

## 개발 상태 (2026-12-14)

M0~M8 마일스톤 구현이 완료돼 원격 main에 반영됐고,
2026-12-13 실행 #41에서 macOS CI가 처음으로 전체
통과한 뒤 실행 #51까지 성공했습니다(Linux 코어 테스트,
iOS 컴파일·시뮬레이터 테스트, SwiftFormat·SwiftLint).
이후 탐색기·미디어·구독 알림·전체 복호화 백업·Extension
연동, 복구 키트 원본 형식(BOM+CRLF) 정합, BZIP2 자체
해제, iOS OAuth Client ID 적용까지 완료됐습니다. 기능
체크리스트는 50개 완료, 26개 미완 상태입니다(2026-12-17 점검). 저장소는
협업 에이전트와 공유를 시작해, 세션 시작 시 열린 이슈·
PR·최근 CI를 먼저 확인합니다.

남은 것은 실계정·실기기 검증(Google 실로그인, File
Provider 온디맨드, Live Activity, Face ID 등), 번들 ID·서명·App Group 실계정 설정입니다.
XZ/7z/RAR은 도입 보류로 결정이 끝난 후속
과제입니다. 기능별 완료/미완 상태는
[docs/FEATURE_PARITY_CHECKLIST.md](docs/FEATURE_PARITY_CHECKLIST.md),
개발 노하우와 결정 근거는
[docs/DEVELOPMENT_NOTES.md](docs/DEVELOPMENT_NOTES.md),
실전에서 얻은 교훈과 재사용할 기술 자산은
[docs/KNOWHOW.md](docs/KNOWHOW.md),
동영상 PiP·타임라인이 반드시 지켜야 할 고정 체크리스트는
[docs/VIDEO_PIP_CHECKLIST.md](docs/VIDEO_PIP_CHECKLIST.md)를
참고하세요.

## 문서 인덱스

| 문서 | 설명 |
| --- | --- |
| [AGENTS.md](AGENTS.md) | **Meta Muse Code** 루트 프로젝트 지침서 (아키텍처·보안·테스트·서브에이전트 규칙) |
| [docs/MUSE_RUNBOOK.md](docs/MUSE_RUNBOOK.md) | **짧은 명령 실행 런북** (아이폰 Muse 앱 등에서 한 줄 명령으로 M0~M8 실행) |
| [docs/PRD_AND_ARCHITECTURE.md](docs/PRD_AND_ARCHITECTURE.md) | 마스터 기획서: 호환성 스펙, 플랫폼 매핑, UX/UI, 화면별 기능, 추천 오픈소스, 로드맵 |
| [docs/FEATURE_PARITY_CHECKLIST.md](docs/FEATURE_PARITY_CHECKLIST.md) | 원본 데스크톱 기능 100% 대조 체크리스트 |
| [docs/RISK_AND_CROSS_PLATFORM_MITIGATION.md](docs/RISK_AND_CROSS_PLATFORM_MITIGATION.md) | 설계 취약점 및 Linux/Ubuntu 크로스플랫폼 환경 10대 실패 케이스 대응 매뉴얼 |
| [docs/KNOWHOW.md](docs/KNOWHOW.md) | **실전 노하우·실패 교훈** — v1.0.12~v1.0.16 AVPlayerViewController 교체 시 연쇄 회귀, 재도전 때 재사용할 기술 자산, 함정·안티패턴, 배포/CI 운영 노하우 |
| [docs/VIDEO_PIP_CHECKLIST.md](docs/VIDEO_PIP_CHECKLIST.md) | **동영상 PiP 고정 체크리스트** — 백그라운드 PiP·인앱 PiP·영상 이동 방지·타임라인 정확성의 불변식·시험·회귀 점검 |
| [.github/workflows/ci.yml](.github/workflows/ci.yml) | 이중 CI 파이프라인 (Ubuntu 코어 `swift test` + `macos-15` Xcode iOS 빌드/가드레일) |
| [scripts/verify-env.sh](scripts/verify-env.sh) | Linux/macOS 자동 분기 검증 스크립트 |
| [.agents/memory/MEMORY.md](.agents/memory/MEMORY.md) | Muse Code가 세션 시작 시 참조하는 프로젝트 메모리 인덱스 |
| [.agents/agents/](.agents/agents/) | 역할별 커스텀 서브에이전트 정의 (`swift-architect`, `ios-worker`, `crypto-verifier`, `ui-polisher`) |
| [.agents/skills/](.agents/skills/) | 반복 검증 작업 스킬 (`ios-build-verify`, `rclone-crypt-test-vectors`) |

---

## Meta Muse Code 시작 가이드

이 저장소는 **Meta Muse Code** (`muse`) 에이전트 환경에 맞추어 설계되었습니다.

### 1. 개발 환경 준비 (macOS 또는 Ubuntu/Linux 원격)

**macOS (전체 iOS 빌드 & 시뮬레이터)**
```bash
# 1) Meta Muse Code 설치
curl -fsSL https://dev.meta.ai/install.sh | bash
muse --version

# 2) iOS 개발 및 에이전트 자동화 필수 도구 설치 (Homebrew)
brew install xcodegen swiftformat swiftlint
```

**Ubuntu / Linux 원격 환경 (코어 패키지 `VaultCrypto`·`DriveClient`·`VaultCore` 개발 & `rclone` 교차 검증)**
```bash
curl -fsSL https://dev.meta.ai/install.sh | bash
chmod +x scripts/setup-ubuntu.sh scripts/verify-env.sh
./scripts/setup-ubuntu.sh
./scripts/verify-env.sh
```
> Linux 환경에서 수정한 iOS UI/어댑터 코드는 main에 올릴 때 설치 파일 빌드(`.github/workflows/release-ipa.yml`)로 컴파일을 확인하고, 시험은 하루 한 번 CI(`.github/workflows/ci.yml`)가 돌립니다.

### 2. 권장 Muse Code 전역 설정 (`~/.config/muse/settings.json`)

macOS에서 Xcode 빌드/테스트/시뮬레이터 제어를 에이전트가 직접 수행할 수 있도록 [`getsentry/MobileBuildMCP`](https://github.com/getsentry/MobileBuildMCP)를 MCP 서버로 연결하는 것을 권장합니다.

```json
{
  "schema_version": 1,
  "permissions": {
    "default_profile": "auto-review"
  },
  "mcp_servers": {
    "mobile-build": {
      "transport": "stdio",
      "command": "npx",
      "args": ["-y", "mobile-build-mcp@latest"],
      "mode": "optional"
    }
  }
}
```

> **주의**: `settings.json`에는 반드시 `"schema_version": 1`이 포함되어야 합니다.

### 3. 세션 시작 및 첫 실행 프롬프트

```bash
cd /path/to/CloudVolt_For_IOS
muse --model muse-wonder-1.0 --reasoning-effort high
```

처음 실행 시 워크스페이스 신뢰(**Trust workspace**)를 승인하면 `AGENTS.md`, `.agents/memory/`, `.agents/agents/`, `.agents/skills/`가 자동으로 활성화됩니다.

#### 추천 첫 프롬프트 (M0~M1 시작)

```text
@AGENTS.md 와 @docs/PRD_AND_ARCHITECTURE.md 를 먼저 읽고 전체 구조를 파악해줘.
우선 M0(XcodeGen project.yml 및 로컬 Swift Package 골격 생성)를 @swift-architect 와 함께 설계·생성한 뒤,
M1(VaultCrypto 모듈의 rclone crypt 순수 Swift 구현 및 테스트 벡터 검증)을 진행하자.
빌드와 테스트는 항상 로컬 DerivedData(./.derived-data)를 사용해 확인해줘.
```

## 오픈소스 라이선스

MKV/AVI/WMV/FLV/WEBM 재생에 VideoLAN의 [MobileVLCKit](https://code.videolan.org/videolan/VLCKit/-/tree/3.7.5)
3.7.5(GNU LGPL 2.1)를 동적 프레임워크로 씁니다. `scripts/fetch-vlckit.sh`가
VideoLAN 배포 파일을 받아 체크섬을 확인하며, 안 쓰는 armv7 슬라이스만 뺍니다.
라이선스 전문은 [MobileVLCKit-LICENSE.txt](Apps/CloudVaultApp/Sources/MobileVLCKit-LICENSE.txt)와
앱의 설정 > 오픈소스 라이선스에 있습니다.
