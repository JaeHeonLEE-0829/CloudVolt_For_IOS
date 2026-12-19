# SideStore 자동 업데이트·설치 노하우

2026-12-15, CloudVault v0.2.2를 iPhone(iOS 27.2.1)에 SideStore
0.7.0 나이틀리로 실제 설치하면서 겪은 전 과정을 정리한 문서입니다.
다른 프로젝트에서 같은 방식(무서명 IPA + SideStore 소스)을 쓸 때
그대로 재사용할 수 있게, 프로젝트 고유 값과 일반 노하우를 구분해
적었습니다.

## 전체 구조

```
main에 코드 반영
  → v* 태그 푸시 (예: v0.2.3)
  → GitHub Actions release-ipa.yml 실행 (macOS 러너)
      · 서명 없는 IPA 빌드 (CODE_SIGNING_ALLOWED=NO)
      · sidestore-source.json 생성 (버전·크기·다운로드 주소·권한)
      · GitHub Release 발행 + IPA·소스 JSON 첨부
  → 기기의 SideStore가 고정 소스 주소를 읽음
      https://github.com/<owner>/<repo>/releases/latest/download/sidestore-source.json
  → 새 버전이 있으면 SideStore에 업데이트 표시
  → 사용자가 업데이트를 누르면 본인 Apple ID로 재서명해 설치
  → 7일마다 서명 갱신 필요 (자동 새로고침으로 처리)
```

핵심 포인트:

- **소스 주소는 `releases/latest/download/...` 고정 주소**를 씁니다.
  릴리즈가 새로 나올 때마다 주소가 바뀌지 않으므로 기기에 한 번만
  등록하면 됩니다. 단, `latest`는 가장 최근 릴리즈를 가리키므로
  소스 JSON이 붙지 않은 릴리즈를 발행하면 주소가 깨집니다.
  모든 릴리즈에 소스 JSON을 첨부하는 워크플로를 유지하세요.
- **소스 식별자(identifier)는 한 번 정하면 바꾸지 않습니다.**
  바꾸면 기기에서 다른 소스로 취급돼 업데이트 연결이 끊깁니다.
- 소스 JSON에는 구버전 SideStore가 요구하는 앱 최상위 필드
  (`version`, `versionDate`, `downloadURL`, `size`)와 `versions`
  배열을 **둘 다** 넣습니다.
- IPA는 서명 없이 빌드합니다. SideStore가 기기에서 사용자 Apple
  ID로 서명하므로 인증서·프로비저닝 프로파일을 저장소에 둘 필요가
  없습니다. 비밀값이 CI에 전혀 들어가지 않는 것이 이 방식의 장점입니다.
- 태그만 올리면 나머지가 자동입니다. 릴리즈 노트·첨부 파일을
  손으로 만들지 마세요. 손으로 만든 릴리즈는 소스 JSON 누락 같은
  실수가 생깁니다.

## 기기 쪽 준비 (사용자 1회 설정)

1. SideStore 설치 (나이틀리 빌드 권장 — 안정판에는 anisette 관련
   옵션이 없을 수 있습니다).
2. VPN 터널 준비. LocalDevVPN은 앱스토어에서 내려가 더 이상 쓸 수
   없는 경우가 있습니다. 그 경우 **WireGuard(EMProxy) 방식**을 씁니다.
   - SideStore에서 EMProxy (WireGuard) Server를 켭니다. 메뉴가 안
     보이면 Experimental Features 또는 User Customizations 안을
     확인하세요. 안정판에서는 EMProxy가 제거되고 StosVPN으로
     전환됐고, EMProxy 항목은 나이틀리에 남아 있습니다.
   - WireGuard 설정을 내보내 WireGuard 앱에 가져오고 터널을 켭니다.
   - 설정을 다시 내보냈다면 WireGuard 앱의 기존 터널을 지우고
     새로 가져와야 합니다. 옛 설정을 쓰면 피어 IP를 찾지 못합니다.
3. SideStore에 소스 고정 주소를 등록합니다.
4. Apple ID로 로그인합니다 (아래 anisette 오류 참고).
5. 앱 설치 시 확장 처리 팝업에서 선택합니다 (아래 참고).

## 자동 새로고침 (서명 갱신)

무료 Apple ID 서명은 7일이면 만료됩니다. 단축어 자동화로
갱신합니다.

- 자동화: WireGuard 터널 켜기 → SideStore "모든 앱 새로고침" →
  터널 끄기. 매일 새벽 등 기기가 충전·Wi-Fi 상태일 때 실행되게
  겁니다.
- 새로고침에는 VPN 터널과 Wi-Fi가 필요합니다. 터널이 꺼진 상태의
  새로고침은 실패합니다.
- 만료가 임박하면 My Apps에 남은 일수가 표시됩니다. 7 DAYS 버튼을
  눌러 수동 갱신도 됩니다.

## 겪은 오류와 해결 (실전 기록)

오류 문구만 보고 원인을 특정하는 것이 핵심입니다. 아래는 실제로
겪은 순서대로 정리했습니다.

### 1. DeviceEndpointNotInitialized (터널 피어 도달 불가)

```
SideStore is unable to reach the device endpoint: VPN tunnel iface
is up but tunnel peer IP is not yet reachable — Cause:
DeviceEndpointNotInitialized
```

- 소스에 앱이 정상 표시되는데 이 오류가 나면 소스(JSON) 문제가
  아니라 기기 쪽 터널/원격 페어링 문제입니다.
- 원인 후보 1: **RemotePair 포트 어긋남.** iOS가 원격 페어링
  서비스 포트를 기본값 49152에서 다른 값으로 바꿔 광고하는데
  SideStore가 옛 포트를 계속 보는 경우입니다. 실제로 실제 포트
  49152인데 Connection Config에 12700이 들어 있어 실패했습니다.
  - 확인: `Settings > Experimental Features > Network Discovery >
    Local`에서 녹색 체크가 있는 Remote Pairing
    (_remotepairing._tcp.) 항목의 포트 확인.
  - 수정: Connection Config의 RemotePair Port를 그 값으로 바꾸거나
    비워 둡니다. 포트는 재부팅·재연결 때마다 바뀔 수 있으니
    재발하면 다시 확인합니다.
- 원인 후보 2: 터널 자체가 안 붙은 경우. Tunnel IP·Device IP가
  N/A로 보이면 터널 문제입니다. EMProxy를 켜고 WireGuard 설정을
  다시 내보내 가져온 뒤 터널을 켜세요. 아이폰 재부팅도 도움이
  됩니다.
- 원인 후보 3: **SideStore가 뒤에서 오래 멈춰 있다 돌아온 경우.**
  WireGuard는 연결됨으로 보이지만 SideStore 안의 EMProxy 연결이
  죽어 있어 첫 시도가 실패합니다(아이폰·아이패드 모두 재현,
  em_proxy가 다시 연결하지 않음). VPN을 껐다 켜도 안 낫고,
  잠시 뒤 다시 하면 되는 것도 이 때문입니다.
  - 수정: 앱 전환기에서 SideStore를 위로 밀어 완전히 끈 뒤 다시
    열고, 화면에 둔 채 15초쯤 기다렸다가 UPDATE를 누릅니다.
  - 근본 해결은 SideStore 쪽 "Background Keepalive"가 들어간
    고친 나이틀리입니다. 앱(CloudVault)을 고쳐서 막을 수 있는
    문제가 아닙니다.
  - Connection Config의 Confirm을 눌러 "Changes saved"가 떠도
    Active가 No로 남으면 이 경우입니다. 설정값은 멀쩡하니 고치지
    말고 SideStore를 완전히 껐다 켭니다.
  - 이 상태를 오래 두면 저장 공간이 찹니다(아래 5번).
- 정상화 신호: 로그에 `tcpProbe 10.7.0.1:49152 -> reachable`,
  피어 IP 확정, `tunnel_create_rppairing succeeded`가 찍힙니다.
  여기까지 오면 연결은 정상이고 다음 단계 오류를 봐야 합니다.

### 2. OperationError 28 "You are not signed in"

- 연결·다운로드·검증까지 진행된 뒤 서명 단계에서 실패하면
  SideStore에 Apple ID 로그인이 안 돼 있는 것입니다.
- Settings 맨 위 계정 항목에서 로그인한 뒤 다시 설치합니다.
  2단계 인증 코드가 필요할 수 있습니다.

### 3. 로그인 401 / ADI 오류 (anisette)

```
Failed to Sign In — HTTP error (401): Apple PTM/TK endpoint
returned HTTP 401
ADI native error (-45061 / -45063)
503 Service Temporarily Unavailable
-80045 / -80046
```

비밀번호 문제가 아니라 Apple 인증(anisette) 쪽 문제입니다.
아래 순서를 그대로 따르는 것이 중요합니다.

1. `Settings > User Customizations`에서 **On-Device Anisette 끄기**
   (재시작 요구 시 재시작). 메뉴가 안 보이면 Advanced Settings
   안을 확인합니다.
2. `Settings > Anisette Servers`에서 **SideStore (New)**
   (new.ani.sidestore.io) 선택, 맨 아래 **Auto Rotation 끄기**.
3. `User Customizations > Anisette Client Configuration` 아래
   Remote Server Sync에서 **Fetch** → **Save as Overrides**.
   - Client Info가 아래 값으로 바뀌었는지 확인합니다. 여전히
     macOS 26.6이면 직접 입력하고, 뒤로 가지 말고 반드시 Save를
     누릅니다.
     ```
     <MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>
     ```
4. `User Customizations`에서 **Reset adi.pb**.
   - Keep Headers 옵션이 보이면 **체크한 상태로** 리셋합니다.
     풀면 Client Info가 기본값으로 돌아가 오류가 재발합니다.
   - 메뉴가 안 보이면 화면 맨 아래까지 스크롤하세요. 빌드마다
     위치가 다를 수 있습니다.
5. SideStore를 앱 전환 화면에서 완전히 종료했다가 다시 열고,
   VPN 터널이 켜진 상태에서 로그인합니다. 처리 중에는 다시
   누르지 말고 기다립니다.

주의:

- 로그인 성공 후 **On-Device Anisette를 다시 켜지 마세요.**
  재로그인을 요구하면서 같은 오류가 돌아온다는 보고가 있습니다.
- 그래도 실패하면 Anisette Servers에서 jkcoxson
  (mac-ani.jkcoxson.com)으로 바꿔 3~5를 반복하거나, Reset adi.pb를
  Fetch보다 먼저 하는 순서로 한 번 바꿔 재시도합니다.
- 안정판 0.7.0에는 anisette 옵션이 없을 수 있습니다. 나이틀리
  빌드를 쓰세요.

### 4. 앱 확장 처리 팝업

확장이 들어 있는 앱을 설치하면 세 가지 선택지가 뜹니다.

- **Keep App Extensions (Use Main Profile)**: 확장이 메인 프로필을
  공유합니다. App ID를 아끼지만 확장 entitlement가 어긋나 일부
  기능이 깨질 수 있습니다.
- **Keep App Extensions (Register App ID for Each Extension)**:
  확장마다 App ID를 등록합니다. 실기기 검증 목적이면 이쪽을
  고르세요. 파일 앱 연동(File Provider), 공유 확장, 위젯이 제대로
  서명됩니다.
- **Remove App Extensions**: 확장이 빠집니다.

잘못 골랐으면 앱을 지울 필요 없이, 소스에서 다시 설치하면 팝업이
다시 뜹니다. 기존 앱 위에 덮어 설치돼 데이터는 유지됩니다.

무료 Apple ID 제한: 동시 사이드로드 앱 3개(SideStore 포함),
App ID 등록 7일에 10개. 앱 본체와 확장이 각각 App ID를 차지하므로
확장 3개짜리 앱은 한 번에 4개를 씁니다. My Apps 아래에 남은
App ID 수가 표시됩니다.

### 5. SideStore가 켜자마자 꺼짐 / 저장 공간 부족 (콘솔 로그 폭주)

2026-12-19, 아이패드에서 실제로 겪었습니다.

- 증상: "Operation Failed"가 되풀이되다가 어느 날 SideStore가
  열리자마자 홈 화면으로 떨어집니다. 충돌 보고서도 남지 않습니다.
  기기 여유 공간이 0.1GB대였습니다.
- 원인: 1번의 원인 후보 3 상태(EMProxy 연결이 죽은 SideStore)에서
  SideStore가 `Unable to set UDP timeout … Rebinding to socket`
  오류를 끝없이 되풀이하며 앱 컨테이너의
  `Documents/ConsoleLogs/console_*.log`에 초당 약 1.5MB를 씁니다.
  49분에 4.45GB가 쌓인 파일이 있었고, 사흘 치가 7.1GB였습니다.
- 해결: 그 폴더의 `console_*.log`를 지웁니다. 지우자마자 SideStore가
  정상으로 열렸고 업데이트도 한 번에 됐습니다. PC에서는
  pymobiledevice3의 house arrest(앱 컨테이너 접근)로 지울 수
  있습니다. 같은 폴더가 파일 앱에 보이면 거기서 지워도 됩니다.
- 이 로그는 끌 수 없었습니다.
  - 설정값 `isDebugModeEnabled`를 꺼도 실행할 때마다 새 로그가
    생깁니다. Developer Options에는 상세 로깅 스위치와 "Rotate
    Logs on Startup"만 있습니다.
  - `ConsoleLogs` 자리에 빈 파일을 두어 폴더 생성을 막으면
    SideStore가 실행 직후 죽습니다. 하지 마세요.
- 재발 방지: PC의 예약 작업이 하루 두 번 pymobiledevice3로 기기의
  SideStore를 끄고(1번 원인 후보 3을 줄임) 콘솔 로그를 지우게
  했습니다. SideStore를 끈 다음에 지워야 열린 파일을 건드리지
  않습니다. 기기가 PC 가까이에 없거나 PC가 꺼진 날은 돌지 않으니,
  저장 공간이 갑자기 줄면 이 폴더부터 봅니다.
- 교훈: "앱이 조용히 꺼진다"는 기기 여유 공간과 앱 컨테이너 크기를
  먼저 잽니다. syslog와 충돌 보고서에는 단서가 없었습니다.

## 알려진 표시 문제 (다음 릴리즈에서 수정)

- **What's New에 "nil" 표시**: 소스 JSON의 `versions` 항목에
  `localizedDescription`이 없어서 생깁니다. 워크플로의 소스 생성
  부분에서 `versions` 항목에도 설명을 넣어야 합니다.
- **홈 화면 아이콘이 흰색 격자 플레이스홀더**: 앱에 AppIcon 에셋
  카탈로그가 없어서 생깁니다. 소스 JSON의 iconURL(저장소
  `docs/altstore/icon.png`)은 SideStore 목록 표시용일 뿐, 설치된
  앱 아이콘과는 별개입니다. 앱 타깃에 아이콘 에셋을 추가해야
  합니다.

## 다른 프로젝트에 재사용할 때 체크리스트

- [ ] `v*` 태그 푸시로 무서명 IPA + 소스 JSON을 릴리즈에 첨부하는
      워크플로 준비 (인증서·비밀값 불필요)
- [ ] 소스 identifier를 정하고 이후 변경 금지
- [ ] 소스 JSON에 최상위 필드와 `versions` 배열 모두 포함,
      `versions` 항목에도 `localizedDescription` 포함
- [ ] 앱 아이콘 에셋 카탈로그 포함 (플레이스홀더 방지)
- [ ] 고정 소스 주소(`releases/latest/download/...`)를 문서에 명시,
      모든 릴리즈에 소스 JSON 첨부 유지
- [ ] 사용자에게 안내: WireGuard 터널, anisette 설정 순서, 확장
      선택지, 7일 갱신 자동화
- [ ] 릴리즈 전 macOS CI 성공 확인 후 태그 발행
- [ ] SideStore 콘솔 로그(`Documents/ConsoleLogs`)를 주기적으로
      지우는 수단 마련 (위 5번)

## 보안 메모

- 이 방식은 저장소와 CI에 Apple 인증서·비밀번호를 두지 않습니다.
  서명은 기기에서 사용자 본인 Apple ID로 이뤄집니다.
- 페어링 파일, Apple ID 비밀번호, 복구 키트 같은 비밀값은 이슈·
  로그·스크린샷에 첨부하지 마세요. 오류 로그를 공유할 때는 계정
  정보가 없는지 먼저 확인합니다.
