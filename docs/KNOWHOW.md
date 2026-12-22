# CloudVault iOS 실전 노하우 — AVPlayerViewController 교체(v1.0.12~v1.0.16)와 v1.0.11 롤백에서 얻은 교훈

이 문서는 2026-12-22 `v1.0.17` 롤백과 함께, `v1.0.12`~`v1.0.16`에서 `AVPlayerViewController`를
걷어내고 자체 `AVPlayerLayer`·PiP·조절 막대를 구현하며 얻은 **실전 노하우와 실패 교훈**을
정리한 기록입니다. 나중에 같은 영역에 다시 도전할 때 그대로 재사용할 수 있도록, 잘 동작했던
기술 자산과 위험한 함정·안티패턴을 코드 수준에서 남깁니다.

- **v1.0.18에서 찾은 원인**: 영상이 바뀌던 것은 “다음 영상 이어서 재생” 설정과 이전 플레이어의 늦은 시간 알림 때문으로 봅니다(설정값과 코드 경로는 확인, 기기 재현은 안 함).
  지금 구조는 [docs/VIDEO_PIP_CHECKLIST.md](VIDEO_PIP_CHECKLIST.md)의 “v1.0.18 구현”을 보세요. 구조를 바꾸기 전에
  **기기에 저장된 설정값부터 확인**하는 것이 이 일의 교훈입니다.
- **롤백 당시 기준 코드(v1.0.17)**: `v1.0.11` 커밋 `8fee067`(`8fee0674aef1287acab96b0c22293c29b62ae477`)과
  `Packages/`·`Apps/`가 바이트 단위로 동일합니다(버전 번호만 `1.0.17`/빌드 `108`로 상향).
- **함께 보는 문서**: [docs/VIDEO_PIP_CHECKLIST.md](VIDEO_PIP_CHECKLIST.md) — 백그라운드 PiP,
  인앱 내 PiP, PiP 중 다른 영상 이동 방지, 타임라인 정확성의 고정 체크리스트.
- **원칙**: 이 문서의 내용은 “실기기에서 확인된 사실”과 “코드·시험으로 확인한 사실”을 구분해
  적었습니다. Linux 개발 환경에는 Xcode/시뮬레이터가 없어 `VaultUI`(UIKit/SwiftUI/AVKit)는
  문법 검사(`swiftc -parse`)·macOS 빌드까지만 검증되고, 최종 동작은 사용자의 실기기 녹화로
  확인했습니다.

---

## 0. 한눈에 — 무엇이 왜 롤백됐나

- `v1.0.11`(`8fee067`)은 `SystemVideoPlayer`가 **`AVPlayerViewController`** 를 그대로 씁니다.
  PiP·백그라운드 재생·타임라인·기본 제어 UI를 시스템 컨트롤러가 알아서 관리하므로 이 영역이
  안정적이었고, 남은 문제는 **시스템 기본 상단 컨트롤(X·PiP·AirPlay·음소거)이 뷰어의 위쪽
  막대(`ViewerTopBar`)와 같은 자리에 겹치는 것** 하나였습니다(`IMG_0712.jpg`, 가로 회전·탭 시).
- `v1.0.12`에서 그 겹침을 없애려고 `AVPlayerViewController`를 버리고 **`AVPlayerLayer` +
  직접 만든 `VideoPlayerControls` + `AVPictureInPictureController(playerLayer:)`** 로 교체했습니다.
  겹침은 사라졌지만, 시스템 컨트롤러가 암묵적으로 보장하던 PiP 복귀·타임라인 인계·백그라운드
  재생·화면 전환 시 플레이어 수명을 손으로 다시 구현해야 했고, 이후 다섯 번의 수정
  (`v1.0.13`~`v1.0.16`)에서 **하나를 고칠 때마다 다른 하나가 망가지는 연쇄 회귀**가 이어졌습니다.
- `v1.0.16` 실기기 확인에서도 사용자가 **“아.. 역시 똑같습니다 롤백 부탁드립니다”** 라고 해,
  `v1.0.17`에서 히스토리를 지우지 않고(force-push 금지) `8fee067` 파일 트리를 복원한 **새 커밋**으로
  되돌렸습니다. 이 문서는 그 시도의 성과·교훈을 버리지 않기 위해 남기는 기록입니다.

---

## 1. `v1.0.12` ~ `v1.0.16` 타임라인과 연쇄 회귀 패턴

### 1.1 버전별 경과

| 버전 | 커밋 | 바꾼 것 | 실기기에서 드러난 결과 |
| --- | --- | --- | --- |
| **1.0.11** | `8fee067` | 상단 바 대각선 쓸기 허용·페이지 넘김 차단, 숨긴 막대 복귀 손잡이 | **롤백 기준.** 유일한 문제는 `AVPlayerViewController` 기본 컨트롤과 위쪽 막대 겹침 |
| **1.0.12** | `4e170a5` | `AVPlayerViewController` → `VideoPlayerLayerView`(`AVPlayerLayer`) + `VideoPlayerControls`, PiP·AirPlay·배속·음소거 통합, 가로 안전 영역 | 겹침 해결. 그러나 ① 조절 막대 디자인 저하(밋밋한 검은 박스) ② **PiP 중/복귀 시 싱크 밀림·점프**(1.0.11에는 없던 회귀) ③ 사진 앱 저장 확인 창·진행 중 취소 없음 |
| **1.0.13** | `64728ec` (+`afde4a4`·`8bda618`·`e327520`) | `AVPictureInPictureControllerDelegate`의 시작·실패·종료·**restore** 모두 구현, PiP 중 `timeControlStatus` 반영, `.moviePlayback`·`defaultRate`, 유리 재질 조절 막대, 사진 앱 저장 확인·진행률·취소(`CancellationError` 구분) | ① PiP를 세 번 이상 이어 가면(가끔 두 번 만에) **다른 영상 재생·타임라인 어긋남** ② **백그라운드에서 소리 끊김** ③ 백그라운드 복귀 후 **검은 화면**(소리만) |
| **1.0.14** | `1c0dfc9` | `PlaybackSessionCore` 세대 토큰(itemID+generation) 가드, `PlaybackHealthEvaluator` 자가 복구, 사용자용 플랜 B(“재생 문제 복구”·“PiP 안전 모드”), `audiovisualBackgroundPlaybackPolicy = .continuesIfPossible`, 배경에서 레이어 분리·복귀 시 재연결 | ① 인앱 PiP(작은 화면)로 내리면 **다른 영상으로 바뀜**(A 13초 → B → C 0:00) ② 재생 중 거짓 **“문제가 생겼어요 / 이 파일을 재생하지 못했어요”** ③ 물리 버튼 없이 **터치 음량 조절 불가** |
| **1.0.15** | `1b5d21a` | `GallerySwipeCore`(`GallerySwipeDetector`·`GallerySwipeGate`), 같은 스트림 재사용(`loadedStreamTargetID`), 주인 플레이어(`playbackDriver`) 위치 인계(허용 오차 0), 자동 재생 1회(`consumeAutoPlay`), `PlaybackStartRetry`·`-999` 무시, 터치 음량 막대, 고정 체크리스트 문서 | ① 썸네일에서 열 때 이웃 영상이 **한 프레임 번쩍임** ② 미니 창으로 내렸다 복귀하면 **0:00 초기화**·내리는 동안 미니 창 **검은 화면** ③ 미니↔복귀 반복 시 **이웃 영상이 연달아 튐**, 끝엔 컨트롤 없이 멈춘 화면 |
| **1.0.16** | `bc93ff7` | 단일 플레이어 소유(`MediaViewModel.streamPlayer`), 단일 표면·PiP 호스트(`VideoPlaybackHost`), `TabView(.page)` 제거한 **한 페이지 갤러리** + `GallerySwipeArea` 자체 팬 인식기 | 실기기에서 여전히 같은 증상 보고 → **롤백 결정** |
| **1.0.17** | (본 커밋) | `8fee067` 트리 복원(새 커밋, force-push 없음), 버전만 `1.0.17`(빌드 `108`), `docs/KNOWHOW.md`·`docs/VIDEO_PIP_CHECKLIST.md` 유지 | 기준 코드 `v1.0.11` 상태로 복귀 |

### 1.2 왜 “연쇄 회귀”가 났나 — 패턴 분석

1. **시스템 컨트롤러가 암묵적으로 해 주던 일을 하나씩 수동 재구현했다.**
   `AVPlayerViewController`는 PiP 세션 시작·종료·복귀(`restoreUserInterfaceForPictureInPictureStop`),
   백그라운드 정책, 플레이어/레이어 수명, 타임라인 동기화, 제어 UI 겹침 회피를 한 몸으로
   처리합니다. `AVPlayerLayer`로 바꾸는 순간 이 보장이 전부 사라져, 1.0.12에서 제어 UI만 바꿨는데도
   PiP 싱크(1.0.13) → 세대 오염(1.0.14) → 화면 인계·스트림 재발급(1.0.15) → 플레이어 소유권·페이지
   선행 렌더(1.0.16)가 차례로 드러났습니다.
2. **두 번째 진실 원천이 계속 생겼다.**
   - 뷰어와 미니 창이 각자 `AVPlayer`·`AVPictureInPictureController`를 만들고 `.onDisappear`에서
     `teardown()` 하는 구조(1.0.14~15) → 화면 전환마다 새 플레이어가 생기고 이전 플레이어 콜백이
     겹쳤습니다.
   - `TabView(.page)`의 `selection` 바인딩 setter를 `goTo`에 직결(1.0.11~14) → 프레임워크가 손가락
     쓸기 없이 선택 값을 되돌려 쓰는 것이 “정상 페이지 넘김”으로 들어왔습니다.
   - 화면이 다시 나타날 때마다 루프백 스트림 서버를 재발급 → 같은 스트림에 새 플레이어가 붙고
     옛 플레이어의 길이 읽기가 취소되며 거짓 오류가 났습니다.
3. **검증 피드백 루프가 “실기기 녹화 1회”뿐이었다.**
   Linux 환경에서는 `VaultUI`(UIKit/SwiftUI/AVKit)를 실제로 빌드·실행할 수 없어(문법 검사만 가능)
   PiP·백그라운드·제스처 타이밍은 macOS 빌드 성공 후 **사용자가 실기기에서 녹화해 알려 줄 때만**
   확인됐습니다. 하루에 버전이 5번 나간 것도 이 때문이며, 프레임 단위 타이밍 버그는 단위 시험·
   시뮬레이터(있더라도)에 잘 안 잡힙니다.
4. **비용 대비 이득이 뒤집혔다.**
   되돌린 상태(v1.0.11)의 결함은 “기본 상단 컨트롤과 위쪽 막대가 겹친다” 하나인데, 교체로 새로
   만든 위험은 PiP·백그라운드 재생·타임라인 정확성·영상 이동(사용자가 정한 네 가지 핵심 조건)이라
   훨씬 치명적이었습니다. **핵심 조건을 지키지 못한 변경은 내보내지 않는다**가 이 회차의 결론입니다.

---

## 2. 나중에 재도전할 때 재사용할 수 있는 기술 자산

> 아래 항목 중 `PlaybackCacheStore`·`AVURLAsset` 사전 검사·VLCKit 폴백·상단 바 제스처는
> **v1.0.11(`8fee067`) 코드에도 그대로 들어 있어 v1.0.17에서도 동작합니다.** 나머지
> `AVPlayerLayer` 직접 제어/PiP/음량/저장 취소는 롤백으로 코드에서 빠졌으니 재도전 때 이 문서를
> 참고해 다시 구현하세요.

### 2.1 백그라운드 재생 — `AVPlayer.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible`

- `AVPlayerViewController`를 쓰지 않고 `AVPlayerLayer`로 직접 그리면, 새로 만든 모든 `AVPlayer`에
  **`audiovisualBackgroundPlaybackPolicy = .continuesIfPossible`** 를 명시해야 합니다
  (`MediaStreamPlayer.makePlayer`). 기본값 `.automatic`은 영상을 표시하는 플레이어를 백그라운드에서
  자동 일시정지시켜, 1.0.13 실기기에서 “백그라운드로 보내면 소리가 이어지지 않음” 증상이 났습니다.
- 재생 준비·레이어 재연결 때 `AVAudioSession`을 `.playback` 카테고리 + `.moviePlayback` 모드로
  활성화합니다(`MediaStreamPlayer.activatePlaybackAudioSession`). `project.yml`의
  `UIBackgroundModes`에 `audio`(현재 `processing`, `audio`)가 있어야 합니다.
- 새 플레이어에 `defaultRate = effectiveRate`(재생 속도 유지)와
  `automaticallyWaitsToMinimizeStalling = true`를 넣습니다. PiP에서 재생을 다시 시작할 때
  `defaultRate`가 맞지 않으면 고른 배속이 풀립니다.
- 0.5초 시간 관찰은 `timeControlStatus`를 기준으로 `isPlaying`을 동기화해야 PiP 창의 재생/일시정지와
  뷰 모델 상태가 어긋나지 않습니다(`syncPlaybackState(isPlaying:)`는 `seekCount`를 올리지 않음).

### 2.2 백그라운드 복귀 검은 화면 방지 — 레이어 분리·재연결 상태 기계

1.0.13 실기기에서 “소리는 들리는데 돌아오면 화면이 검게 남는” 증상의 원인은, 배경에서
`AVPlayerLayer`의 영상 표면이 회수되거나 플레이어가 분리된 뒤 포그라운드로 와도
`playerLayer.player`를 다시 붙이는 경로가 없었던 것입니다(1.0.12는 화질 변경 등으로 플레이어가
바뀔 때만 `updateUIView`에서 다시 붙였음). 1.0.14에서 아래 **`VideoSurfaceState` 상태 기계**로
고쳤고, 단위 시험으로 고정해 두었습니다.

- **`didEnterBackground`**(또는 `willResignActive`): PiP가 떠 있지 않으면
  `playerLayer.player = nil`로 **영상 표면만** 떼어 냅니다. `AVPlayer`는 그대로 두어 오디오가
  계속 재생됩니다.
- **`willEnterForeground` / `didBecomeActive`**: `playerLayer.player = player`로 다시 붙이고
  레이아웃을 갱신합니다. `didBecomeActive`에서는 기대 상태와 다르게 레이어가 비어 있으면 한 번 더
  붙입니다.
- **PiP 활성 중(`willStart`·`didStart`·`isPictureInPictureActive`)에는 레이어를 떼지 않습니다.**
  배경 알림이 먼저 와서 떼어 둔 상태에서 **자동 PiP가 시작(`willStart`)되면 즉시 레이어를 다시 붙입니다.**
  배경 중 PiP가 끝나면 다시 떼고, 사용자의 복구 요청은 상태와 무관하게 레이어·PiP 연결을 새로 맞춥니다.
- 시험 이름(재도전 시 그대로 쓸 기준): `PlaybackSessionCoreTests`
  `testVideoSurfaceDetachesInBackgroundAndReattachesOnForeground`,
  `testVideoSurfaceKeepsPlayerAttachedWhilePiPIsActive`,
  `testVideoSurfaceReattachesWhenAutoPiPStartsAfterBackgroundDetach`,
  `testVideoSurfacePiPAndBackgroundCyclesDoNotInterleaveWrongly`,
  `testFivePiPCyclesWithExternalTicksStayOnSameItemAndTimeline`.

### 2.3 재생 캐시·스트리밍 — 2차 디스크 캐시 + HEAD/TAIL 선조회 + AVURLAsset 사전 검사 후 VLCKit 폴백

> 이 항목은 v1.0.4~v1.0.5에서 들어와 v1.0.11에 있고, v1.0.17에도 그대로 남아 있습니다.

- **메모리 1차 + 디스크 2차 캐시**: `PlaybackCacheStore`(기본 10GB·1일)를 스트리밍 블록 캐시의
  2차 계층으로 연결. 1차는 메모리 LRU 64MB, 2차는 디스크라 앱을 다시 켜도 한 번 본 블록은 Drive에
  다시 요청하지 않습니다.
  - 블록 키는 `itemID#blockIndex`, 파일 이름은 기존처럼 `entry-<SHA-256>.blk` 해시라 항목 ID가
    파일 이름에 드러나지 않습니다. 디스크 블록은 캐시 폴더의 항목 파일로 저장되어 기존 만료·용량
    상한(LRU)·`prune`·`clear`·`status`와 설정 화면의 사용량·비우기 버튼이 그대로 맞물립니다.
  - 블록을 하나 쓸 때마다 폴더를 다시 훑지 않도록 **사용량 추정치**를 두고, 상한을 넘을 때만 정리합니다.
  - 디스크 캐시 읽기·쓰기 실패는 재생을 막지 않고 Drive·메모리 경로로 이어집니다. 설정 화면 비우기와
    로그아웃 때 디스크·메모리 블록을 모두 비웁니다(비우기 중 취소된 선조회가 방금 비운 캐시를 다시
    채우지 않도록 `removeAllCachedBlocks()`가 세대를 올리고 선조회를 취소).
- **첫/끝 블록(HEAD/TAIL) 선조회**: 파일 크기를 안 첫 읽기(`BlockCachingMediaDataProvider.readPlainRange`)에서
  **HEAD 2블록 + TAIL 1블록을 동시에** 선조회합니다. 작은 탐침(`bytes=0-1`) 뒤 파일 끝의 `moov` 목차를
  곧바로 읽어도 블록이 이미 오거나 도착해 있어 왕복을 더 기다리지 않습니다.
  `prewarm`·`prepareForThumbnail`도 같은 선조회 작업을 공유해 중복 요청하지 않습니다.
- **미리 받기 폭·병렬성**: 미리 받기 폭을 1MB 블록 4개에서 **8블록(8MB)** 으로 넓혔고,
  1MB 이상 스트리밍 읽기는 바로 앞 블록이 캐시에 없어도 미리 받기를 시작합니다(작은 탐침·목차 읽기는
  건너뜀). 여러 블록에 걸친 읽기는 블록을 하나씩 기다리지 않고 동시에 받습니다. Drive 클라이언트는
  `URLSession.shared`(호스트당 연결 4개) 대신 `DriveHTTPSession`(연결 한도 8, 디스크 응답 캐시 없음)을
  씁니다. 큰 `.mov`가 느린 이유는 캐시 버그가 아니라 `moov`가 파일 끝에 있는 컨테이너 구조 차이일 수
  있습니다(faststart `.mp4`와 비교).
- **AVURLAsset 영상 트랙 사전 검사 → VLCKit 폴백**: 재생 전에 `SystemVideoProbe`가 `AVURLAsset`의
  트랙 정보를 읽어 `SystemVideoCapability`로 판정합니다. **`AVAsset.isPlayable`만 보면 안 되고**,
  영상 트랙이 있고 트랙별 `isPlayable`·`isDecodable`·`naturalSize`가 유효한지 확인해야 합니다.
  영상을 그릴 수 없으면(VP9·AV1·10비트 H.264, `hev1`로 표시된 HEVC 등) `MediaViewModel`에 기록해
  VLCKit 화면으로 넘깁니다. 판정 결과는 항목 ID별로 기억해 다시 열 때는 바로 VLC로 엽니다.
  대표 장면 썸네일도 AVFoundation이 프레임을 못 뽑으면 VLCKit으로 뽑습니다. 판정을 읽지 못한 경우
  (취소·연결 오류)는 시스템 플레이어로 엽니다.
  - VLCKit 3.x 함정: 멈추기 전에 해제하면 assert로 죽을 수 있고, 여는 중에 `pause()`를 부르면 재생이
    끝나며, 기본 로그에 재생 주소가 남습니다. `VLCVideoEngine`이 셋 다 막습니다.
- 시험: `PlaybackCacheBlockTests`, `BlockCacheAndThumbnailTests`, `ReadAheadMediaDataProviderTests` 등.

### 2.4 거짓 “문제가 생겼어요” 오류 방지

1.0.14~1.0.15에서 재생 중 “문제가 생겼어요 / 이 파일을 재생하지 못했어요” 창이 거짓으로 뜬 원인과
대책입니다.

- **루프백 스트림 서버를 불필요하게 재발급하지 말 것**: 뷰어가 다시 나타날 때 `loadCurrentContent()`가
  `actions.streamURL`을 다시 불러 스트림 서버를 끊고 새로 만들던 것이 타임라인 끊김과 거짓 오류의
  씨앗이었습니다. `currentStreamURL != nil && loadedStreamTargetID == target.id`이면 **그대로 돌아와**
  이미 열린 스트림을 재사용합니다(화질 변경 등 새 대상일 때만 새로 발급). 다른 플레이어가 받던 길이
  읽기가 전환 중 취소되어 오류로 새는 경로가 사라집니다.
- **취소(`NSURLErrorCancelled`, -999)는 오류가 아니라 정상 취소**: 오류 알림을 띄우지 않습니다.
- **재시도 뒤에도 지금 세션·지금 주인일 때만 오류 표시**: `PlaybackStartRetry`로 재생 시작(길이 읽기)
  실패를 0.35초·0.8초 간격으로 **최대 2회 재시도(총 3번 시도)** 한 뒤, 토큰·주인 플레이어 검사를
  통과한 현재 세션·현재 주인일 때만 `reportPlaybackFailure`를 부릅니다.
- **오류 경로의 세대 검사**: `open`·`goTo`·`next`·`previous`·`close`와 화질/주소 변경 때마다
  `PlaybackSessionToken`(itemID+generation)을 새로 발급하고, 0.5초 시간 관찰·길이 보고·재생 상태·PiP
  복귀·오류 보고가 모두 `PlaybackSessionGuard.isCurrent`와 `AVPlayerItem.asset` 주소를 대조합니다.
  다른 화면의 플레이어는 새 플레이어가 주인이 되는 순간 소리만 멈추고 물러납니다.
- 시험: `GallerySwipeCoreTests.testStartRetryRetriesTwiceThenReportsFailure`,
  `testStartRetryIgnoresCancellation`, `MediaViewModelPiPTests.testPlaybackTokenRejectsCallbacksFromPreviousItem`.

### 2.5 터치 음량 조절 UX — `AVPlayer.volume` + 유리 패널 내 가로 슬라이더

물리 버튼 없이(아이패드 키보드/케이스 등) 음량을 조절할 수 있게 v1.0.15에서 만든 UI입니다.

- **상태**: `PlaybackPreferences.volume`(0...1, 예전 저장값 없으면 1)을 `UserDefaults`에 저장.
  `MediaViewModel`에 `volume`·`isMuted`·`setVolume(_:persist:)`·`commitVolume()`·`toggleMute()`·`setMuted(_:)`를
  두고, 새로 만든 `AVPlayer`마다 `volume`·`isMuted`를 적용합니다(`MediaStreamPlayer.applyAudio`,
  `makePlayer`). 드래그 중에는 `persist: false`로 즉시 반영하고 손을 떼면 저장합니다. 다른 항목을
  열면 음소거는 풀립니다. **기기 시스템 음량은 바꾸지 않습니다.**
- **UI**: `VideoPlayerControls`의 아래 `.ultraThinMaterial` 패널에서 스피커 단추(아이콘은 음소거·음량에
  따라 `speaker.slash` / `wave.1~3`)를 누르면 같은 패널 안에서 가로 음량 막대가 펼쳐집니다.
  왼쪽 단추로 음소거를 바로 오가고, 막대는 누르거나 끌어 조절(VoiceOver 조절 동작 포함), 손을 떼고
  **4초 뒤 저절로 접힙니다**. 재생 위치 막대와 같은 모양·재질을 씁니다.
- 시험: `GallerySwipeCoreTests.testPlaybackPreferencesVolumeRoundTripAndLegacyDecode`,
  `MediaViewModelPiPTests.testVolumeAndMutePersistAndApplyToPreferences` (롤백으로 코드 제거됨 — 재도전 때 부활).

### 2.6 사진 앱 저장 전 확인 창 + 진행 중 취소 + `CancellationError` 구분

v1.0.13에서 “묻지 않고 바로 복호화·복사하며 진행 중에 멈출 방법이 없음”을 고친 흐름입니다.

- **확인 창**: 상단 바·내비게이션 막대의 “사진 앱에 저장”은 바로 실행하지 않고 **“사진 앱에 저장할까요?”**
  확인 창을 띄웁니다. 파일 이름·크기, 복호화·복사 안내를 보여 주고 “사진 앱에 저장”/“취소”를 묻습니다.
  취소하면 아무 작업도 시작하지 않습니다.
- **진행률·취소 배너**: 저장 중 화면 위쪽에 `saveProgress`(0...1)와 **취소** 단추가 있는 배너를
  보여 줍니다. 취소하면 `MediaViewModel.cancelSaveToPhotos()`가 작업을 취소하고, 사진 보관함에
  넘기기 전에 `Task.checkCancellation()`으로 중단하며(앱 계층 `saveItemToPhotos`·`writePlainFile`·
  `readChunk`), 복호화한 임시 파일을 즉시 지우고 `CancellationError`로 알립니다.
- **결과 구분**: `MediaActions.saveToPhotos`가 진행률 콜백(`onProgress: 0...1`)을 받도록 바꾸고,
  `MediaViewModel`에 `saveProgress`·`saveOutcome`(`PhotoSaveOutcome`: `saved`/`cancelled`/`failed`)·
  `startSaveToPhotos()`·`cancelSaveToPhotos()`를 둡니다. 뷰는 `saveOutcome` 변화로 “저장했어요”/
  “저장을 취소했어요”를 구분해 띄우고, 실패는 기존 오류 알림으로 보여 줍니다. **어댑터가 취소를
  알린 경우도 `.cancelled`로 구분**합니다(`e327520`).
- 시험: `VaultUITests/MediaViewModelSaveTests`(진행률·성공, 진행 중 취소가 `.cancelled`로 끝나고 오류
  문구가 남지 않음, 어댑터 취소 전달).

### 2.7 참고 — 유리 재질 조절 막대 디자인(1.0.13, 호평받은 부분)

방향 1(`AVPlayerViewController` 기본 컨트롤 다시 켜기)은 공개 API로 기본 컨트롤의 X 닫기·상단 단추를
개별로 숨길 수 없어 겹침이 되살아나고, 위쪽 막대를 동영상에서 통째로 빼면 화질·재생 설정·사진 앱
저장·공유·내려받기·항목 정보 같은 앱 동작을 쓸 길이 사라지며, 플레이어 프레임을 줄이면 전체 화면
영상이 작아져 부자연스러워 쓸 수 없었습니다. 그래서 방향 2(직접 조절 막대)를 유지하되 디자인을
시스템 플레이어에 가깝게 다듬었습니다:

- 화면 전체를 덮던 검은 반투명 판 대신 **위아래 가장자리만 부드럽게 어둡히는 그라데이션**.
- 가운데 재생/일시정지는 76pt 재질 원형 단추, 10초 건너뛰기는 54pt 원형 단추(얇은 테두리·부드러운 그림자).
- 아래쪽은 `.ultraThinMaterial` 둥근 패널 하나에 재생 위치 막대(진행 채움·원형 손잡이, 막대 어디를
  눌러도 이동, VoiceOver 조절 동작)와 지난/남은 시간·배속·음소거·AirPlay(`AVRoutePickerView`,
  `prioritizesVideoDevices = true`)·PiP 단추를 모았습니다.
- PiP가 떠 있을 때의 “화면 속 화면에서 재생 중” 안내도 같은 재질 캡슐.
- 가로(`verticalSizeClass == .compact`)에서는 좌우 64pt·아래 44pt, 세로에서는 좌우 20pt·아래 96pt를
  비우고, `ViewerTopBar`에는 `proxy.safeAreaInsets` 좌우 값을 더해 다이나믹 아일랜드·베젤 쪽에 단추가
  걸치지 않게 했습니다.

---

## 3. 확인된 위험 함정 / 안티패턴

### 3.1 `TabView(.page)` + `fullScreenCover` — 손가락 쓸기 없는 가짜 `selection` 변경과 page 0 플래시

- **증상 ①(가짜 선택 값)**: `PhotoGalleryView`의 `TabView(selection:)` 바인딩 setter가 선택 값을 그대로
  `MediaViewModel.goTo(itemID:)`에 넘기면, `TabView(.page)`가 화면이 사라지거나 크기가 바뀌는 순간
  (**`fullScreenCover`가 닫히는 최소화 순간**) 사용자가 손으로 넘기지 않았는데도 선택 값을 이웃 페이지로
  되돌려 씁니다. 그 값이 `goTo`로 들어가 항목을 바꾸고(세션 토큰 갱신·위치/길이 초기화·스트림 주소 nil),
  미니 플레이어가 새 영상을 0:00부터 자동 재생했습니다(1.0.14 실기기 녹화: A → 미니 → B(13초) → C(6초, 0:00)).
- **증상 ②(page 0/이웃 플래시)**: `TabView(.page)`는 `ForEach`로 모든 페이지를 미리 만들고,
  `fullScreenCover`가 열리거나 다시 열리거나 크기가 바뀔 때 선택 값을 첫 페이지·이웃 페이지로 되돌리거나
  그 페이지를 먼저 그립니다. 그 결과 `IMG_9706`을 열 때 이웃 `IMG_9699`가 한 프레임 번쩍였고, 최소화·복귀를
  반복하면 `IMG_9706→IMG_9697→IMG_9698→IMG_9699→IMG_9710→IMG_9707`처럼 이웃 영상이 연달아 튀었습니다.
- **게이트(1.0.15)만으로는 부족했다**: `GallerySwipeGate`로 “진짜 쓸기 방향의 바로 이웃 한 번만” 허용하는
  방식은 가짜 선택 값 일부를 막았지만, `TabView`가 페이지를 먼저 그리는 것과 내부 스크롤 위치는 막지
  못했습니다. 구조적 해결(1.0.16)은 **`TabView(.page)`를 아예 쓰지 않기** — 현재 항목 한 페이지만
  `.id(item.id)`로 마운트하고, 좌우 넘김은 `GallerySwipeArea`(뷰어 컨테이너에 직접 다는
  `UIPanGestureRecognizer`)가 `GallerySwipeDetector.shouldBegin`(가로 우세일 때만)·`direction`으로
  판정해 `swipeGallery`로 바로 이웃 항목에만 옮기는 것이었습니다. 다만 이 대규모 갤러리 교체도 실기기
  검증 없이 들어가 전체 롤백으로 이어졌습니다.
- **교훈**: `TabView(selection:)`의 setter를 항목 이동에 직결하지 마세요. `fullScreenCover`·최소화·
  회전·크기 변화가 있는 화면에서는 `TabView(.page)`의 선택 값이 사용자 입력의 신뢰할 수 있는 원천이
  아닙니다.

### 3.2 뷰어(`VideoPlayerView`)와 미니 창(`MiniVideoPlayer`)이 각자 `AVPlayer`·`AVPictureInPictureController`를 생성/파괴

- 1.0.14~1.0.15의 구조: 두 뷰가 각각 `@State private var streamPlayer = MediaStreamPlayer()`와
  `@State private var pictureInPicture = VideoPictureInPicture()`를 소유하고,
  `mediaStreamPlayback`의 `.onDisappear { streamPlayer.teardown() }`가 화면이 사라질 때 `AVPlayer`를
  멈추고 버렸습니다.
- 그 결과: 미니 창이 같은 주소로 **새 `AVPlayer`** 를 만들어 길이를 다시 읽고 `position`으로 시크하는 동안
  **검은 화면**, 길이를 읽기 전 **`0:00` 표시**, 다시 키울 때 같은 일 반복, 이전 플레이어의 0.5초 시간
  관찰·PiP 콜백이 전환 직후 도착하며 타임라인을 흔들었습니다. PiP를 반복하면 이전 영상의 복귀
  콜백·정지 콜백이 새 세션에 섞여 다른 영상으로 바뀌거나 타임라인이 어긋났습니다.
- **안티패턴**:
  - 뷰가 `AVPlayer`·PiP 컨트롤러를 소유하고 `onDisappear`에서 `teardown()`.
  - 인스턴스마다 별개인 `generation`만으로 콜백을 구분(세대는 항목·세션 단위로 뷰 모델이 발급해야 함).
  - `attach`에서 이전 컨트롤러의 `delegate`를 끊지 않고 교체, 연속 누르기에서 `startPictureInPicture()` 요청 겹침.
  - PiP 복귀(`restoreUserInterfaceForPictureInPictureStop`)를 `isPlayable` 같은 현재 상태만 보고 승낙.
- **올바른 방향(1.0.16에서 시도)**: `AVPlayer`·스트림 URL·타임라인의 주인은 `MediaViewModel.streamPlayer`
  하나, 표면(`AVPlayerLayer`)·PiP 컨트롤러·배경 전환 상태의 주인은 `VideoPlaybackHost` 하나로 두고,
  뷰어·미니 창은 자신의 `UIView` 컨테이너에 표면을 옮겨 담기만 합니다(`claimSurface`/`updateSurface`/
  `releaseSurface`). 준비 작업은 뷰의 `.task`가 아니라 엔진 수명(`schedulePrepare`)에 묶고, `teardown()`은
  항목 전환·뷰어 닫기·화질/주소 변경 같은 `resetPlaybackState()`에서만 부릅니다. 화면 전환 때는 이전
  주인이 `AVPlayer.currentTime()`·`timeControlStatus`를 남기고 소리만 멈추며, 새 플레이어는
  `toleranceBefore`/`toleranceAfter = .zero`로 그 위치로 옮깁니다. 자동 재생은 항목당 한 번만
  (`consumeAutoPlay`). **이 설계 자체는 실기기에서 재검증되지 않았으므로, 재도전 시에는 먼저 작은
  단위로 실기기 확인을 받으세요.**

### 3.3 상단 바 제스처 — SwiftUI `.gesture()`는 UIKit 본문 위 터치를 못 받음

- **원인**: SwiftUI 제스처 호스트 뷰에 단 인식기는 사진·동영상 본문이 `TabView(.page)` 스크롤 뷰,
  `ZoomingImageScrollView`(`UIScrollView`), `AVPlayerViewController`, VLC `UIView`처럼 UIKit 뷰로
  그려지면 그 위로 들어온 손길을 받지 못합니다(`UIGestureRecognizerRepresentable`의 `shouldReceive`가
  불리지 않음). `UIWindow`에 다는 방식은 베젤 문제로 실패했습니다.
- **v1.0.10~1.0.11에서 실제로 동작한 패턴**(v1.0.17에도 포함):
  1. `ViewerTopBar` 자체에 `.highPriorityGesture(DragGesture(minimumDistance: 12))` +
     `.contentShape(Rectangle())` — 막대 위(단추 포함)에서 위로 쓸면 다른 것에 막히지 않고 숨김.
  2. 막대 주변 투명 스트립(`topBarSwipeStrip`) — 막대 아래 여백에서 시작한 위로 쓸기·빈 곳 탭을 받음
     (사진 확대 중에는 `allowsHitTesting(false)`).
  3. **`ViewerChromeSwipeProbe: UIViewRepresentable`** — 표지 뷰에서 창 직전까지 올라간 가장 바깥
     조상(뷰어 컨테이너)을 찾아 `UIPanGestureRecognizer`를 직접 답니다. 컨테이너는 `TabView` 페이지·
     확대 스크롤 뷰·`AVPlayerViewController`·VLC 화면을 모두 품는 실제 UIKit 조상이라 본문 터치도 받습니다.
     `shouldBeRequiredToFailBy`로 다른 팬보다 먼저 보고, `cancelsTouchesInView = false`로 단추·탭을 막지
     않으며, 방향이 가로이거나 현재 상태와 반대면 즉시 양보합니다.
  4. **`TabView(.page)` 스크롤 뷰 팬에 `require(toFail: 바 인식기)`** — `shouldReceive`와 레이아웃·표시
     갱신 때마다 컨테이너 안 `UIScrollView.panGestureRecognizer`를 다시 훑어(뒤늦게 생긴 스크롤 뷰 포함)
     묶습니다. `ZoomingImageScrollView`는 타입으로 구분해 제외하고, 스크롤 뷰 팬과는 동시 인식을 허용하지
     않습니다.
  5. **대각선 허용**: 엄격한 세로 우세(1.2배) 대신 `diagonalRatio` 0.65(막대·손잡이 `barSwipe`는 0.6,
     `barMinimumDistance` 12pt). 숨김은 `dy < -12`, 꺼냄은 20pt부터. 보이는 막대의 위쪽 영역은 세로
     159pt·가로 100pt까지 확대.
- **베젤 함정**: 폰 바깥 베젤에서 시작하는 손가락은 OS가 알림 센터로 가로챕니다(앱이 막을 수 없음).
  그래서 막대가 숨겨진 동안 상태 표시줄 바로 아래 가운데(`safeAreaTop + 6pt`)에 아주 작고 은은한 반투명
  알약 손잡이(보이는 모양 36x4pt, 탭 영역 96x44pt)를 두고, 탭하거나 아래로 쓸면 막대가 돌아오게 하고,
  꺼내기 시작 영역도 “상태 표시줄 아래 ~ 화면 위쪽 절반(세로 59~437pt, 가로 24~196.5pt)” 안쪽으로
  넓혔습니다. **베젤을 막으려 하지 말고 베젤 없이 닿는 손잡이·영역을 설계하세요.**
- **주의**: v1.0.17은 다시 `TabView(.page)` 갤러리입니다. 위 4번(`require(toFail:)`) 연결은 한 페이지
  갤러리로 바꾸면 대상 스크롤 뷰가 사라지므로, 갤러리 구조를 바꿀 때 제스처 계층도 함께 재검증해야
  합니다.

### 3.4 실기기 검증(Xcode·시뮬레이터 부재) 없는 대규모 교체의 위험

- 이 환경에서는 `VaultCore`·`VaultMedia`만 Linux에서 테스트되고, `VaultUI`(UIKit/SwiftUI/AVKit)와
  `VaultUITests` 실제 타깃은 `swiftc -parse` 문법 검사까지만 가능합니다. 실제 컴파일은 macOS
  `release-ipa.yml` 아카이브에서, 실제 AVKit 동작은 **사용자 실기기 녹화**에서만 확인됩니다.
- `AVPlayerViewController` 없이 자체 PiP·미니 창을 유지하는 것은 PiP 생명주기·백그라운드 정책·타임라인
  인계·제어 UI를 전부 직접 책임지는 대규모 교체입니다. 단위 시험(가상 플레이어 스텁)과 Linux 스텁
  패키지 시험은 논리를 지켜 주지만, AVKit 내부 타이밍·프레임 드롭·`AVPlayerLayer` 프레임 공급 중단
  같은 것은 잡지 못합니다.
- **권장**:
  1. 핵심 조건(백그라운드 PiP, 인앱 PiP, PiP 중 다른 영상 이동 금지, 타임라인 정확성)을 모두 지키는지
     **한 버전·한 변경 단위로 실기기 확인**을 받으며 나아가세요. 여러 수정을 한 버전에 묶으면 원인
    분리가 어려워집니다.
  2. 가능하면 `AVPlayerViewController`를 유지하는 최소 변경(예: 겹침만 다루는 방법)을 먼저 검토하세요.
  3. 자체 구현을 하려면 이 문서 2장의 자산과 3장의 함정을 출발점으로 삼고, 1.0.16의 단일 플레이어·
    한 페이지 갤러리 구조를 처음부터 채택하세요(그 상태를 거쳐 가며 고치지 말 것).
  4. `docs/VIDEO_PIP_CHECKLIST.md`의 불변식과 실기기 회귀 점검을 매 배포 전에 확인하세요.

---

## 4. 배포/CI 운영 노하우

### 4.1 사용자 규칙 — 원격 `ci.yml` 완료 대기 생략

- 2026-12-21 10:13 사용자 지시: “cl검사를 매~번 하는게 솔직히 병목만 만든다고 생각됩니다 제가 요청할때만
  해주세요”. 그 뒤 iOS 작업은 **로컬 테스트·린트만 확인하고 바로 푸시·`release-ipa.yml`만 확인**합니다.
  `ci.yml` 완료는 기다리지 않습니다(요청이 있을 때만 확인).
- 로컬 검증 순서: ① `VaultCore` 단위 테스트(Linux Swift 6.0.3) ② (필요 시) `VaultUI` `MediaViewModel`
  계열 Linux 스텁 시험 ③ 변경 Swift 파일 `swiftc -parse` ④ `swiftformat --lint .` ⑤
  `swiftlint lint --strict --no-cache`.

### 4.2 `release-ipa.yml` — 태그 푸시·버전·러너 재시도

- `v*` 태그를 푸시하면 `release-ipa.yml`이 실행됩니다. `reuse` 잡이 먼저 같은 tree(`git rev-parse HEAD^{tree}`)
  와 같은 버전으로 성공한 PR 빌드(`CloudVault-release-files` 아티팩트)를 찾으면 그대로 재사용하고,
  없으면 `build` 잡이 `macos-26`에서 서명 없는 `.ipa`를 새로 빌드합니다(타임아웃 45분).
- **버전**: 태그에서 `VERSION`(예: `1.0.17`)을 읽어 `xcodebuild archive`에
  `MARKETING_VERSION="$APP_VERSION"`, `CURRENT_PROJECT_VERSION="$APP_BUILD"`를 넘깁니다. 이때
  `APP_BUILD`는 **워크플로 실행 번호(`github.run_number`)** 이므로 `project.yml`의
  `CURRENT_PROJECT_VERSION`은 로컬 빌드·표시용입니다. 그래도 기존 규칙대로 버전마다 1씩 올려
  왔습니다(`1.0.11`=102, `1.0.12`=103, …, `1.0.16`=107, `1.0.17`=108).
- **러너 자동 취소 대응**: `macos-26` 러너 배정 대기를 15분 넘기면 잡이 자동 취소되는 일이 있습니다
  (`v0.2.3`·`v1.0.16` 1차 시도). 이때 **`gh run rerun --failed <run-id>`로 1회 재시도**하면 성공했습니다
  (v1.0.16은 attempt 2에서 성공). `gh run watch`/`gh run view`로 빌드 상태를 확인하고, 잡이 cancelled면
  실패 로그가 없다고 당황하지 말고 재실행하세요.
- **게시 확인**: Actions 성공만으로 끝내지 말고 다음을 확인합니다.
  - GitHub Release에 `CloudVault-<버전>.ipa`와 `sidestore-source.json`이 붙었는지, 릴리즈 노트의 SHA-256·커밋.
  - `https://github.com/<owner>/<repo>/releases/latest/download/sidestore-source.json`이 새 버전을 가리키는지,
    `downloadURL`·`size`가 실제 자산과 맞는지(SideStore 업데이트 카드가 이 내용을 봅니다).
  - IPA 크기·빌드 번호(게시된 IPA 본문의 `CFBundleVersion`은 workflow 실행 번호임).

```bash
git push origin main
git tag -a v1.0.17 -m "CloudVault 1.0.17 (v1.0.11 롤백)"
git push origin v1.0.17
gh run list --workflow release-ipa.yml -L 5
gh run view <run-id>
gh run rerun --failed <run-id>    # macos-26 러너 대기 15분 취소 시 1회
gh release view v1.0.17
curl -fsSL https://github.com/JaeHeonLEE-0829/CloudVolt_For_IOS/releases/latest/download/sidestore-source.json
```

### 4.3 도구 버전 고정과 Linux 검증 환경

- `swiftformat 0.64.8`, `swiftlint 0.65.1`, `XcodeGen 2.49.1`로 버전을 고정(`scripts/install-tools.sh`).
  Linux에서는 `swiftformat_linux`·`swiftlint` 바이너리로 `swiftformat --lint .`와
  `swiftlint lint --strict --no-cache`를 돌립니다(위반 0 기준; `--strict`라 경고도 실패).
- Linux 개발 환경에는 Swift 6.0.3 툴체인이 `/workspace/.swift-toolchain`에 있고, compat 라이브러리·
  sysroot·`swiftc` 래퍼를 통해 `Packages/VaultCore`에서 `swift test`를 돌립니다. `VaultUI`는 UIKit이
  없어 그대로는 못 빌드하므로, `MediaViewModel` 계열 시험(`MediaViewModelPiPTests`·`MediaViewModelTests`·
  `QualityTests`·`QualityPolicyTests`)을 **Linux 스텁 패키지**로 빌드·실행해 검증했습니다(롤백 전
  기준 37개). 롤백된 v1.0.17 기준 `VaultCore` 시험 수는 295개입니다(1.0.12~16에서 추가한
  `PlaybackSessionCoreTests`·`GallerySwipeCoreTests`는 롤백으로 제거됨).
- GitHub Actions의 `ci.yml`은 건드리지 않았고, 릴리즈는 `release-ipa.yml`만 씁니다. `ci.yml`의 macOS
  테스트 로그는 원할 때만 확인합니다(롤백 전 v1.0.16에서 macOS CI `xcodebuild test` 통과 여부를 확인한
  적이 있습니다).

### 4.4 롤백 절차 — force-push 없이 이전 코드 트리 복원

```bash
git fetch origin --tags
git checkout 8fee067 -- .                       # v1.0.11 파일 트리를 작업 트리로 복원
git rm <8fee067에 없는 v1.0.12~16 신규 파일들>    # 예: GallerySwipeCore.swift, PlaybackSessionCore.swift, ...
# project.yml 버전만 1.0.17/108로 상향, 유지할 문서(docs/KNOWHOW.md·docs/VIDEO_PIP_CHECKLIST.md)만 남김
git diff --stat 8fee067 -- Packages/ Apps/      # 비어 있어야 함(바이트 단위 동일)
git commit -m "revert: v1.0.11(8fee067)으로 롤백 (1.0.17)"
git tag -a v1.0.17 -m "CloudVault 1.0.17 (v1.0.11 롤백)"
git push origin main v1.0.17
```

- `docs/DEVELOPMENT_NOTES.md`는 `8fee067` 상태로 되돌리고, v1.0.12~16의 기록은 이 `docs/KNOWHOW.md`로
  옮겼습니다. `docs/VIDEO_PIP_CHECKLIST.md`는 다음 재도전을 위한 고정 체크리스트로 남겼습니다.

---

## 5. 다음 재도전을 위한 출발점 요약

1. **절대 조건**(사용자가 정한 것): ① 백그라운드 PiP ② 인앱 PiP(미니 창·시스템 PiP) ③ 재생 중 PiP로
   내렸을 때 다른 영상으로 이동 금지 ④ 타임라인이 원래 영상과 정확히 같을 것. 하나라도 지키지 못하면
   내보내지 않습니다.
2. **재사용 자산**: `audiovisualBackgroundPlaybackPolicy = .continuesIfPossible` + `.moviePlayback` /
   배경에서 레이어 분리·복귀 재연결(`VideoSurfaceState`) / `PlaybackCacheStore` 2차 디스크 캐시 +
   HEAD·TAIL 선조회(이미 v1.0.17에 있음) / `SystemVideoProbe` AVURLAsset 트랙 검사 → VLCKit 폴백(이미
   v1.0.17에 있음) / 스트림 재사용·`-999` 무시·`PlaybackStartRetry`(재도전 시) / `AVPlayer.volume` +
   유리 패널 음량 막대 / 사진 앱 저장 확인·진행 중 취소·`CancellationError` 구분 / 유리 재질 조절 막대 디자인.
3. **피할 함정**: `TabView(.page)` + `fullScreenCover` 선택 값 오염·page 0 플래시 / 뷰별 `AVPlayer`·
   `AVPictureInPictureController` 생성·`onDisappear teardown` / SwiftUI `.gesture()`로 UIKit 본문 터치
   받기 / 베젤 시작에 의존한 제스처 / 실기기 검증 없는 대규모 교체.

---

## 6. 1.0.18~1.0.20에서 얻은 것 (2026-12-22)

### 6.1 화면
- **시트 상태 하나를 단추 두 개에 묶지 않습니다.** 재생 설정 창이 저절로 닫힌 원인입니다. 창은 뷰어가 한 번만 띄웁니다(`PlaybackOptionsSheet`).
- 안전 영역을 두 번 더하면 위쪽 막대가 시스템 PiP 단추를 덮습니다. 막대 높이를 바꾸면 기기에서 PiP 단추가 눌리는지 봅니다.
- 선택 중에 길게 누른 메뉴는 선택한 전체에 적용하고 개수를 표시합니다("2개 삭제").
- 아직 읽지 않은 폴더를 "파일 없음"으로 표시하지 않습니다(`NameIndex+FileCount.swift`).

### 6.2 전송
- **이어 올리기**(`TransferUploadResume.swift`): 올릴 사본 옆 `.resume` 파일에 세션과 헤더(nonce)를 둡니다. 이름·위치·크기·수정 시각이
  하나라도 다르면 새 nonce로 처음부터 올립니다. **다른 내용을 같은 nonce로 암호화하면 안 됩니다.** 세션 주소는 자격 증명이므로 로그에 남기지 않습니다.
- 내려받은 위치는 문서 폴더 기준 상대 경로로 저장합니다. 앱 컨테이너의 절대 경로는 바뀔 수 있습니다.
- 로그아웃은 빈 대기열을 먼저 저장한 뒤 전송을 멈춥니다(`TransferEngine+Discard.swift`). 공유 시트에서 보냈지만 아직 대기열에 들어오지 않은 파일은 남습니다.

### 6.3 파일 앱
- 덮어쓸 때 같은 Drive 파일의 내용을 바꿉니다. 새 파일로 올리면 식별자가 바뀌어 열어 둔 문서를 놓칩니다.
  옛 내용은 마지막 조각을 보내기 직전에 휴지통에 사본으로 남깁니다. 마지막 조각을 다시 보내면 사본이 하나 더 생길 수 있습니다.
- 다른 기기와 동시에 고치면 마지막 저장이 남습니다.
- 앱에서 보관함을 바꾸면 `FilesAppSignal.send()`로 작업 집합에 알립니다. 복제형 확장은 작업 집합 알림만 받습니다.

### 6.4 압축·휴지통·백업
- ZIP은 압축률이 아니라 실제로 풀린 바이트(합계 2GB), 남은 공간, 항목 10,000개로 판단합니다. 로그 파일처럼 정상인데 압축률이 높은 파일이 많습니다.
- 휴지통은 개수 제한 없이 읽고, 다 비우지 못하면 남은 개수를 알립니다.
- 설정·즐겨찾기 스냅샷은 하루 한 번, 새 빌드 첫 실행, 되돌리기 직전에 만들고 14개를 둡니다. 되돌려도 켜져 있는 앱 잠금은 끄지 않습니다.
  전송 목록과 동영상 화질 정책은 들어 있지 않습니다.

### 6.5 기기 시험 방법과 결과
- 직접 만든 파일만 전용 폴더에 올려 시험하고, 끝나면 그 폴더만 지웁니다. 화면을 찍을 때 다른 파일 이름이 보이지 않게 합니다.
- `pymobiledevice3`의 HID 누르기와 끌기가 모두 됩니다. 길게 누르기는 거의 움직이지 않는 1.4초 끌기로 합니다.
  목록이 바뀌면 좌표도 바뀌므로 **단계마다 화면을 확인**합니다. 마지막 화면만 보면 중간 실패를 놓칩니다.
- 올린 내용은 `rclone hashsum sha256 --download`로 원본과 비교합니다.
- 1.0.20 iPhone 확인: 쓸어내려 작은 화면으로, PiP 켜기와 재생 중 복원, 2개 선택 삭제, 압축률 약 1,000배 ZIP 풀기(SHA-256 일치),
  업로드 중 강제 종료 뒤 완료(이어 올렸는지 처음부터 올렸는지는 구분 못 함), 새 빌드 스냅샷 생성.
- **확인하지 못함**: iPad, 파일 앱, 로그아웃 창, 스냅샷 되돌리기.

### 6.6 배포
- 4.1의 지시는 그대로입니다. 다만 1.0.19·1.0.20은 전수 점검 릴리즈라 macOS 시험 결과를 보고 태그했습니다.
  1.0.20의 태그 커밋(`1ea3c3a`)은 시험은 통과했고 SwiftLint 2건으로 CI가 실패했으며, `8d32c7a`에서 고쳤습니다.
- main에 푸시하면 앞 커밋의 CI가 취소됩니다. macOS 러너 대기가 15분을 넘어도 취소되며, `gh run rerun --failed <run-id>`로 다시 돌립니다.
- SwiftLint는 클래스 본문 250줄 제한과 쓰지 않는 `disable`도 오류로 봅니다.

## 7. 1.0.21 — 롤백으로 빠졌던 세 가지를 지금 구조에 되살림 (2026-12-22)

1.0.17 롤백이 1.0.12~1.0.16의 기능까지 지웠고, 1.0.18~1.0.20은 재생기·PiP 소유 구조만 다시 만들었습니다.
1.0.21은 빠진 기능을 단일 `MediaStreamPlayer` 구조 위에 다시 넣었습니다. 옛 재생 화면은 되살리지 않았습니다.

### 7.1 되살린 것
- **사진 앱 저장 확인·진행률·취소**(2.6과 같은 흐름): `startSaveToPhotos()`·`cancelSaveToPhotos()`·`saveOutcome`.
  확인 창과 안내 창은 `ViewerNoticeAlerts`, 진행률 배너는 `MediaViews+TopBar.swift`에 있습니다. 앱 계층 세 파일은 v1.0.16 그대로입니다.
- **앱을 나가면 PiP로 보기 켜고 끄기**: `PlaybackPreferences.backgroundPictureInPicture`(기본 켬, 기억함) →
  `MediaStreamPlayer.startsPictureInPictureAutomatically` → `canStartPictureInPictureAutomaticallyFromInline`.
  재생 설정 창에 있습니다. 끄면 소리만 이어집니다. VLC로 여는 영상은 시스템 PiP가 없습니다.
- **재생 시작 재시도**(2.4): `PlaybackStartRetry`로 길이 읽기를 0.35초·0.8초 뒤 두 번 더 시도하고, 취소(-999)는 알리지 않습니다.
- **배속 유지**: `AVPlayer.defaultRate`를 맞춰 시스템 재생 단추나 PiP 창에서 다시 재생해도 고른 배속을 따릅니다.
- 되살리지 않은 것: 앱이 그리는 조절 막대, 터치 음량 막대, "재생 문제 복구" 단추. 시스템 플레이어가 대신합니다.

### 7.2 스트레스 시험에서 찾은 것
- 저장을 시작한 바로 그 순간에 뷰어를 닫거나 공유를 누르면 저장이 시작되지 않고 결과도 오지 않았습니다.
  `startSaveToPhotos()`가 항목을 잡고 `isSavingToPhotos`를 곧바로 켜도록 고쳤습니다.
- Linux에서 컴파일하지 못하는 파일(`MediaStreamPlayer.swift` 등)은 쓰는 모듈의 `import`를 눈으로 확인합니다.
  `PlaybackStartRetry`를 쓰면서 `import VaultCore`가 빠져 있었습니다.
- 기다리는 시험 도우미는 제한 시간이 지난 뒤에도 조건을 한 번 더 봅니다. 시험 기기가 2초 넘게 멈추면 거짓 실패가 납니다
  (빌드 3개를 함께 돌리는 동안 30번 중 2번).

### 7.3 Linux에서 돌린 방법
- 실제 `MediaViewModel*.swift`·`AppParallelRead.swift`와 사진 내보내기 함수에 AVKit·SwiftUI 대역만 붙여 한 패키지로 빌드했습니다.
- 한 번에 저장·취소·닫기·공유를 섞은 3,000회, 작은 화면 전환 2,000회, PiP 설정 20,000회, 복사 취소 400회, 내보내기 취소 300회,
  설정 해석 100,000회, 재시도 판정 200,000회를 돌리고 시드를 바꿔 되풀이했습니다. 실제 4MB 조각과 스레드 검사기로도 돌렸습니다.
- 스레드 검사기는 WSL에서 `setarch $(uname -m) -R`로 주소 무작위화를 꺼야 시작합니다.
- 확인한 것: 저장은 한 번에 하나만 돌고, 취소한 뒤 복호화한 파일이 남지 않고, 스트림을 다시 열지 않습니다.
- **확인하지 못함**: SwiftUI·AVKit 화면(확인 창, 배너 위치, 자동 PiP)은 기기에서만 볼 수 있습니다.

### 7.4 알려진 빈틈
- 앱이 백그라운드에서 멈췄다 돌아온 뒤 스트림 주소를 바로 다시 받지는 않습니다(`LoopbackStreamServer.rebind()`를 부르는 곳이 없음).
  아이폰에서 80~100초 멈췄다 돌아온 것은 이어서 재생됐습니다. 끊겼더라도 7.5의 처리로 다시 엽니다.

### 7.5 1.0.20 아이폰 스트레스 시험에서 찾아 고친 것
- **VLC 영상(AVI·MKV·WMV 등)이 도중에 끊기면 다음 영상으로 넘어감**: VLC는 끊긴 스트림도 "끝남"으로 알립니다.
  `FallbackPlaybackTracker`가 끝까지 10초(또는 5%) 넘게 남았으면 실패로 보고, 위치를 지키며 안내합니다.
- **시스템 플레이어 영상(MP4·MOV)이 도중에 끊기면 말없이 멈춤**: `failedToPlayToEndTimeNotification`과
  `PlaybackStallDetector`(45초 동안 받은 구간이 늘지 않음)로 알아채 주소를 새로 받아 한 번 다시 열고, 또 끊기면 안내합니다.
- **VLC 재생 막대가 만지는 도중에 사라짐**: 뷰어의 10초 타이머가 막대를 만지는 것을 몰랐습니다. VLC 영상은 `VLCPlayerControls`만 셉니다.
- **검색·즐겨찾기로 이동하면 찾은 항목이 안 보임**: 불러온 뒤에 올라온 파일은 목록에 없었습니다. 없으면 그 폴더를 다시 불러옵니다.
- 끊김을 기기에서 만드는 방법: 재생 중인 **시험 파일**을 `rclone copyto --ignore-times`로 작은 파일로 덮어씁니다.
  휴지통에 넣은 파일은 계속 받아지고, 개발자 도구의 네트워크 조건(100% 손실)은 이 앱에 듣지 않습니다.
