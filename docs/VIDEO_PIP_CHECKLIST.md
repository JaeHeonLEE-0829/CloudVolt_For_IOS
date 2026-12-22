# 동영상 PiP 체크리스트 (고정)

영상 재생을 고칠 때마다 하나가 고쳐지면 다른 하나가 망가지는 일을 막기 위해, 사용자가
정한 네 가지 조건을 코드 불변식·시험·회귀 점검 항목과 함께 고정해 둡니다.
이 네 항목을 모두 지키지 못한 변경은 내보내지 않습니다.

> **현재 코드 기준 안내 (v1.0.18, 2026-12-22)** — v1.0.18은 v1.0.11의 `AVPlayerViewController`를 유지한 채
> 플레이어와 시스템 화면을 뷰 모델에 하나만 두었습니다. 아래 표와 각 절의 “1.0.15/1.0.16” 설명은 되돌린 시도의
> 기록이고, 지금 코드의 불변식은 바로 다음 “v1.0.18 구현” 절을 봅니다.

## v1.0.18 구현 — 지금 코드의 불변식

**영상이 바뀌던 원인(설정값은 기기에서, 경로는 코드에서 확인. 연쇄 자체를 기기에서 재현하지는 않음)**: 소유자 폰의 “끝나면” 설정이 `폴더의 다음 영상 이어서 재생`(`playNext`)이었습니다(기기 설정값으로 확인).
짧은 영상은 작은 화면이나 PiP에서 끝나는 즉시 다음 영상으로 넘어갔고, 그때 아직 살아 있던 이전 플레이어의 시간 알림이
새 항목의 `position`을 앞 영상의 끝(예: 13초)으로 덮어썼습니다. 새 영상이 6초면 열자마자 끝으로 옮겨져 다시 다음으로
넘어가는 연쇄가 가능합니다. 1.0.15·1.0.16은 `TabView`와 플레이어 수명만 바꾸고 이 경로를 그대로 두어 증상이 남을 수 있었습니다.

- 작은 화면(`isMiniPlayer`)이나 시스템 PiP(`isPictureInPictureActive`) 중에는 `playNext`여도 넘어가지 않고 멈춥니다(`playbackDidEnd`).
- 항목이 바뀌면 `resetPlaybackState()`가 화면 갱신을 기다리지 않고 바로 `streamPlayer.teardown()`을 부릅니다.
- `AVPlayer`와 `AVPlayerViewController`는 `MediaViewModel.streamPlayer`에 하나씩만 있습니다. 뷰어와 작은 화면은
  `VideoContainerController`로 번갈아 품고, 누구 차례인지는 `isMiniPlayer`가 정합니다. 뷰의 `onDisappear`에서 정리하지 않습니다.
- 뷰어로 돌아올 때 스트림 주소를 다시 받지 않습니다(`loadCurrentContent(reopensStream: false)`). 다시 받으면 재생 중인 서버가 닫힙니다.
- 저절로 재생은 항목마다 한 번뿐입니다(`startPlaybackOnce`). 멈춘 영상은 화면이나 화질을 바꿔도 멈춘 채입니다.
- `TabView`의 선택은 손가락으로 옆으로 쓴 직후의 이웃 장일 때만 받습니다(`pagerDidSelect`, `PagerSwipeMonitor`).
- 시스템 단추·PiP 창·전화로 멈추거나 재생한 것은 `AVPlayer.rateDidChangeNotification`으로 `isPlaying`에 반영합니다.
- 시스템 단추와 `ViewerTopBar`의 겹침은 `additionalSafeAreaInsets.top`으로 피합니다. 막대는 안전 영역 바로 아래 60pt 안에만 두고,
  쓸기 스트립도 동영상에서는 그 높이까지만 깝니다(1.0.18은 안전 영역을 두 번 더해 막대가 PiP 단추를 덮었고 1.0.19에서 고침).
- 재생 설정 창은 뷰어가 한 번만 띄웁니다(`PlaybackOptionsSheet`). 1.0.18에서는 영상을 연 직후 창이 저절로 닫혔고 1.0.19에서 고침.
- 시험: `VaultUITests/MediaViewModelPiPTests`.
- 기기 확인(1.0.18, iPhone, 시험용 mp4, 2026-12-22): 작은 화면으로 내려도 시간이 이어짐, 다시 키워도 같은 영상과 시간,
  앱을 나가면 PiP가 저절로 뜸, `playNext`여도 작은 화면·PiP에서 끝나면 그 자리에서 멈춤, PiP에서 돌아와도 끝난 위치와 멈춤 유지.
- 기기 확인(1.0.19, iPhone, 2026-12-22): 막대가 시스템 PiP 단추와 겹치지 않음, PiP 단추로 시작한 뒤 재생 중에 복귀해도 같은 영상과 시간,
  영상을 연 직후 연 재생 설정 창이 5초 뒤에도 열려 있음.
- 기기 확인(1.0.20, iPhone, 2026-12-22): 쓸어내리면 작은 화면으로 바뀌고 재생이 이어짐, PiP 켜기와 재생 중 복귀.
  확인하지 못함: 소유자의 실제 영상, iPad.
- 한계: MKV 등 VLC 영상은 시스템 PiP를 쓸 수 없고, 작은 화면으로 옮길 때 같은 위치에서 새로 엽니다.

---

| # | 항목 | 1.0.16 시도 당시 상태 |
| --- | --- | --- |
| 1 | 백그라운드 PiP가 될 것 | 유지 (1.0.14에서 고친 백그라운드 재생·검은 화면 수정 위에 작업) |
| 2 | 인 앱 내 PiP가 될 것 | 유지 (작은 화면 플레이어 + 시스템 PiP 컨트롤러) |
| 3 | 영상 재생 중 PiP로 내렸을 때 다른 영상으로 이동하면 안 됨 | 1.0.15에서 원인 제거 · 1.0.16에서 `TabView(.page)` 제거로 구조적 고정 |
| 4 | 영상 재생 중 PiP로 내렸을 때 영상의 타임라인이 원래 영상과 비교해 정확해야 함 | 1.0.16에서 단일 플레이어 소유로 고정 |
| 5 | 같은 동영상의 `AVPlayer`는 화면 전환에서 하나만 유지될 것 (재생성·검은 화면·0:00 초기화 금지) | 1.0.16에서 단일 소유(`MediaViewModel.streamPlayer`)·단일 표면(`VideoPlaybackHost`)으로 고정 |
| 6 | 갤러리 페이지는 현재 항목 하나만 마운트하고, 열기·복귀 때 다른 페이지를 한 프레임도 그리지 않을 것 | 1.0.16에서 `TabView(.page)` 제거·한 페이지 갤러리로 고정 |
| - | 잔버그: 재생 중 거짓 "문제가 생겼어요" 알림이 뜨지 않을 것 | 1.0.15에서 제거 |
| - | 터치로 음량을 조절할 수 있을 것 (물리 버튼 없이) | 1.0.15에서 추가 |

---

## 1. 백그라운드 PiP가 될 것

### 불변식
- 새 `AVPlayer`는 **항상** `audiovisualBackgroundPlaybackPolicy = .continuesIfPossible`로 만듭니다
  (`MediaStreamPlayer.makePlayer`). 이 설정이 빠지면 영상을 표시하는 플레이어는 백그라운드에서
  자동 일시정지됩니다.
- 재생을 준비하거나 레이어를 다시 붙일 때 `AVAudioSession`을 `.playback` / `.moviePlayback`으로
  활성화합니다(`MediaStreamPlayer.activatePlaybackAudioSession`). `Info.plist`의
  `UIBackgroundModes`에 `audio`가 있어야 합니다(`project.yml`).
- `SystemVideoPlayer.Coordinator`는 `VideoSurfaceState`로 배경 전환을 관리합니다:
  - `didEnterBackground`에서 **PiP가 떠 있지 않으면** `playerLayer.player = nil`로 영상 표면만 떼어
    오디오를 계속 재생합니다.
  - `willEnterForeground` / `didBecomeActive`에서 `playerLayer.player`를 다시 붙이고 레이아웃을
    갱신합니다(검은 화면 방지).
  - PiP가 시작・유지 중(`willStart`·`didStart`·`isPictureInPictureActive`)에는 레이어를 떼지
    않습니다.
- `AVPictureInPictureController.canStartPictureInPictureAutomaticallyFromInline`은 기본 켜짐이며
  PiP 안전 모드(`PlaybackPreferences.pipSafeMode`)에서만 끕니다.
- 1.0.21부터: 자동 PiP는 재생 설정의 "앱을 나가면 PiP로 보기"(`PlaybackPreferences.backgroundPictureInPicture`,
  기본 켬)를 따릅니다. `MediaStreamPlayer.startsPictureInPictureAutomatically`가
  `AVPlayerViewController.canStartPictureInPictureAutomaticallyFromInline`에 전합니다. PiP 안전 모드는 없습니다.
- 1.0.22부터: 앱을 나갈 때 저절로 뜬 PiP 창은 앱으로 돌아오면 닫고 원래 화면에서 잇습니다. PiP 단추로 직접 띄운 창은 그대로 둡니다.
  시스템 플레이어 화면에는 PiP를 끝내는 함수가 없어 `allowsPictureInPicturePlayback`을 잠깐 껐다 켭니다(`PictureInPictureDelegate`).
- 1.0.24부터: 화면을 채운 영상은 `canStart…FromInline`이 꺼져 있어도 시스템이 PiP를 띄웁니다(1.0.22 아이폰에서 확인). 그래서 설정을 끄면
  `allowsPictureInPicturePlayback`도 끕니다. 앱 안의 PiP 단추도 함께 사라집니다. 1.0.23처럼 앱을 나가는 순간(`willResignActive`)에만 끄면
  이미 시작된 PiP가 빈 창으로 남습니다(아이폰에서 확인). 되풀이하지 마세요.

### 시험
- `VaultCoreTests/PlaybackSessionCoreTests`
  - `testVideoSurfaceDetachesInBackgroundAndReattachesOnForeground`
  - `testVideoSurfaceKeepsPlayerAttachedWhilePiPIsActive`
  - `testVideoSurfaceReattachesWhenAutoPiPStartsAfterBackgroundDetach`
  - `testVideoSurfacePiPAndBackgroundCyclesDoNotInterleaveWrongly`
  - `testFivePiPCyclesWithExternalTicksStayOnSameItemAndTimeline`

### 회귀 점검 (실기기)
- [ ] 재생 중 홈으로 나가면 소리가 끊기지 않고 이어집니다.
- [ ] 앱으로 돌아오면 화면이 검게 남지 않고 재생이 보입니다.
- [ ] 자동 PiP가 켜진 상태에서 홈으로 나가면 PiP 창이 뜨고 레이어가 끊기지 않습니다.
- [ ] 재생 설정에서 "앱을 나가면 PiP로 보기"를 끄면 홈으로 나가도 PiP 창이 뜨지 않고 소리만 이어지며,
      다시 켜면 PiP 창이 뜹니다(1.0.21~1.0.23은 꺼도 떴음, 1.0.24에서 고침, 기기 확인 전).
- [ ] 저절로 뜬 PiP 창은 앱 아이콘으로 돌아오면 닫히고, 같은 위치에서 재생이 이어집니다. 멈춰 둔 영상은 멈춘 채입니다(1.0.22 아이폰 확인).
- [ ] PiP 단추로 띄운 창은 앱을 나갔다 돌아와도 그대로 있습니다(1.0.22 아이폰 확인).

---

## 2. 인 앱 내 PiP(작은 화면·시스템 PiP)가 될 것

### 불변식
- 아래로 쓸어 내리면 `MediaViewModel.minimize()`가 `isMiniPlayer = true`, `closeRequestCount += 1`을
  기록하고 뷰어(`fullScreenCover`)만 닫습니다. `BrowserViews` 위에 겹쳐 둔 `MiniVideoPlayer`가
  같은 `MediaViewModel`의 현재 항목을 작은 창으로 보여 줍니다.
- 뷰어 안의 PiP 단추(`VideoPlayerControls.pictureInPictureButton`)는 `VideoPictureInPicture.toggle()`로
  `AVPictureInPictureController`를 켜고 끕니다. 컨트롤러는 영상 레이어(`AVPlayerLayer`)에 붙습니다.
- PiP 창에서 원래 화면으로 되돌리면 `onRestore`가 작은 화면이면 뷰어를 다시 열고(`expand()`),
  현재 세션이 아니면 `false`를 돌려줘 거절합니다.
- `PictureInPictureSession`은 컨트롤러를 붙일 때마다 세대를 올려, 이전 컨트롤러의 늦은
  시작·종료·복귀 알림을 모두 무시합니다.

### 시험
- `VaultCoreTests/PlaybackSessionCoreTests`: `testPictureInPictureSessionFiveCyclesStayConsistent`,
  `testPictureInPictureRapidTogglesDoNotOverlapStarts`, `testPictureInPictureStaleGenerationEventsAreIgnored`
- `VaultUITests/MediaViewModelPlaybackTests.testMinimizeKeepsVideoUntilClosed`
- `VaultUITests/MediaViewModelPiPTests.testRepeatedMinimizeAndExpandCyclesKeepCurrentVideo`

### 회귀 점검 (실기기)
- [ ] 재생 중 아래로 쓸면 작은 화면이 뜨고 소리·영상이 이어집니다.
- [ ] 작은 화면을 누르면 뷰어가 다시 열리고 같은 자리에서 이어집니다.
- [ ] 작은 화면의 X로 끄면 소리도 멈춥니다.
- [ ] 뷰어의 PiP 단추로 시스템 PiP를 켜고 끌 수 있습니다.

---

## 3. 영상 재생 중 PiP로 내렸을 때 다른 영상으로 이동하면 안 됨

### 실제 원인 (1.0.15에서 제거)
갤러리 `PhotoGalleryView`는 `TabView(selection:)`의 선택 값을 `viewModel.goTo(itemID:)`에 그대로
넘겼습니다. `TabView(.page)`는 화면이 사라지거나 크기가 바뀌는 순간 **사용자가 손으로 넘기지
않았는데도** 선택 값을 이웃 페이지로 되돌려 쓰는 일이 있습니다. 작은 화면으로 내릴 때 뷰어가
닫히며 이 되돌림 값이 들어오면 `goTo`가 이를 정상 페이지 넘김으로 받아들여 항목을 바꾸고
(세션 토큰 갱신, 위치·길이 초기화, 스트림 주소 nil), 작은 화면의 플레이어가 새 영상을 처음부터
자동 재생했습니다. 실기기 1.0.14 녹화에서 영상 A → 작은 화면 → (다른 영상) → 복귀 → 내리기 →
영상 B(13초) → 내리기 → 영상 C(6초, 0:00부터)로 매번 이웃 영상으로 바뀌었습니다.

### 불변식
- **사용자의 실제 페이지 쓸기 없이는 현재 항목이 절대 바뀌지 않습니다.**
  - `PhotoGalleryView.selection`은 `TabView`가 준 선택 값을 바로 반영하지 않고
    `MediaViewModel.gallerySelectionChanged(to:now:)`로 넘깁니다.
  - 이 함수는 (1) 작은 화면 상태(`isMiniPlayer`)가 아니고, (2) `GallerySwipeGate`가 열려 있으며
    (실제 가로 쓸기가 `PagerSwipeObserver` → `GallerySwipeDetector.direction`으로 판정되어
    방향과 함께 문을 연 상태), (3) 그 방향의 **바로 이웃 페이지**일 때만 문을 소비하고 `goTo`를
    부릅니다. 문이 닫힌 선택 값 변화는 모두 버립니다.
  - `minimize()` · `expand()` · `close()` · `requestClose()` · `resetPlaybackState()`는 문을 닫고,
    작은 화면 상태에서는 `armGallerySwipe`도 받지 않습니다.
  - 문은 한 번 소비하면 닫히므로, 뒤따라오는 프레임워크 되돌림 값이 다시 항목을 바꾸지 못합니다.
- 항목 전환의 유일한 경로는 사용자 쓸기(`gallerySelectionChanged` → `goTo`), 이전/다음 단추
  (`next()` · `previous()`), 끝에서 다음 영상 재생(`playbackDidEnd` → `.playNext` → `goTo`)입니다.
  그 밖의 상태 변화는 `gallery.currentID`를 건드리지 않습니다.
- `MediaViewModel.open`·`goTo`·`next`·`previous`·`close`는 항목이 바뀔 때마다
  `playbackSession.begin(itemID:)`으로 새 세션 토큰을 발급해, 이전 항목 플레이어의 시간·길이·
  PiP 복귀·오류 콜백을 모두 걸러 냅니다(`PlaybackSessionGuard.isCurrent`).
- 화면마다 새로 만드는 `MediaStreamPlayer`는 같은 항목·주소·토큰에 묶이며, 뷰 모델은 한 번에
  하나의 **주인 플레이어**(`playbackDriver`)만 시간·상태를 알리게 받아들입니다. 다른 화면의
  플레이어는 새 플레이어가 주인이 되는 순간 소리만 멈추고 물러나며, 항목을 넘긴 뒤의 늦은
  콜백은 토큰 검사에서 거절됩니다.

### 시험
- `VaultCoreTests/GallerySwipeCoreTests`
  - `testSlowDragPastThresholdSelectsDirection` · `testShortFlickUsesVelocityWhenTranslationIsSmall` ·
    `testVerticalDiagonalAndUnknownWidthAreNotPageSwipes`
  - `testGateAcceptsOnlyArmedAdjacentNeighborOnce` · `testGateExpiresAfterValidity`
  - `testRepeatedMiniAndPiPCyclesNeverSwitchVideoWithoutUserSwipe` — 3회 이상 작은 화면·시스템 PiP
    진입·복귀를 반복하며 다음·이전·먼 페이지의 가짜 선택 값이 모두 거절되고 항목 ID·세션 토큰이
    그대로인지 검증합니다. 이어서 진짜 이웃 쓸기 한 번으로만 항목이 바뀌고, 바뀐 뒤에도 3회
    반복 전환에서 이전 세션 복귀가 거절되는지 검증합니다.
- `VaultUITests/MediaViewModelPiPTests`
  - `testGallerySelectionWithoutUserSwipeIsRejected`
  - `testRepeatedMinimizeAndExpandCyclesKeepCurrentVideo` (3회 반복)
  - `testPlaybackTokenRejectsCallbacksFromPreviousItem`

### 회귀 점검 (실기기)
- [ ] 영상 재생 중 아래로 쓸어 작은 화면으로 내렸다가 다시 키우기를 3번 반복해도 **같은 영상**입니다.
- [ ] 빼어 보기를 3번 반복해도 같은 영상입니다.
- [ ] 옆 영상으로 진짜 가로 스와이프하면 그 영상으로 정상 이동합니다.
- [ ] 작은 화면에서 다시 키울 때 이전·다음 영상으로 바뀌지 않습니다.

---

## 4. 영상 재생 중 PiP로 내렸을 때 타임라인이 원래 영상과 정확해야 함

### 불변식
- **같은 항목·화질의 스트림은 다시 만들지 않습니다.** `MediaViewModel.loadCurrentContent()`는
  `currentStreamURL != nil`이고 `loadedStreamTargetID == target.id`이면 주소를 다시 발급받지 않고
  돌아갑니다. 뷰어가 다시 나타날 때(작은 화면에서 복귀·PiP 복귀) 루프백 스트림 서버를 끊고
  새로 만들던 것이 타임라인 끊김과 거짓 오류의 원인이었습니다.
- **자동 재생은 새 항목에 한 번만** 합니다(`MediaViewModel.consumeAutoPlay`). 작은 화면↔뷰어를
  오갈 때는 사용자가 멈춰 둔 재생 상태(일시정지 포함)를 그대로 이어 갑니다.
- **화면 전환 위치 인계는 정확해야 합니다.** 새 화면의 플레이어가 주인이 될 때
  (`claimPlaybackDriver`) 이전 주인 플레이어는 `AVPlayer.currentTime()`의 실제 위치와
  `timeControlStatus` 기준 재생 여부를 `MediaViewModel.handoffPosition`·`syncPlaybackState`로
  남기고 소리만 멈춘 채 물러납니다. 새 플레이어는 그 위치로 **허용 오차 0**(`toleranceBefore: .zero,
  toleranceAfter: .zero`)으로 옮긴 뒤 재생합니다. 인계는 `playbackDidEnd`를 부르지 않아 끝 무렵에
  다음 영상으로 넘어가지 않습니다.
- 0.5초 시간 관찰은 주인 플레이어만 뷰 모델에 반영합니다(`isPlaybackDriver`·`handedOff` 검사).
- **거짓 오류 금지**: 재생 시작(길이 읽기)이 취소가 아닌 오류로 실패하면 최대 3회(0.35초·0.8초
  간격) 다시 시도하고, 그 뒤에도 지금 세션이 실패했을 때만 `reportPlaybackFailure`로 오류 창을
  띄웁니다(`PlaybackStartRetry`). `NSURLErrorCancelled`(-999)는 정상 취소로 보고 알리지 않습니다.
  `MediaViewerView`가 다시 나타나 `loadCurrentContent()`를 불러도 이미 열린 스트림을 건드리지
  않으므로, 다른 플레이어가 받던 요청이 끊겨 오류로 새는 경로가 없습니다.

### 시험
- `VaultCoreTests/PlaybackSessionCoreTests`: `testTimelineHealthRejectsInvalidOutOfRangeAndRestoreJump`,
  `testTimelineHealthAllowsLongBackgroundPiPAdvance`, `testFivePiPCyclesWithExternalTicksStayOnSameItemAndTimeline`
- `VaultCoreTests/GallerySwipeCoreTests`: `testRepeatedMiniAndPiPCyclesNeverSwitchVideoWithoutUserSwipe`
  (화면 인계 직후 위치가 연속 시간 관찰로 정상 판정되는지 포함),
  `testStartRetryRetriesTwiceThenReportsFailure`, `testStartRetryIgnoresCancellation`
- `VaultUITests/MediaViewModelPiPTests`: `testHandoffPositionRequiresCurrentTokenAndDoesNotPlayNext`,
  `testAutoPlayRunsOnlyOncePerItemNotOnSurfaceChange`, `testSameStreamIsReusedWhenViewerReappears`

### 회귀 점검 (실기기)
- [ ] 0:05 부근에서 작은 화면으로 내렸을 때 작은 화면의 시간이 원래 영상과 같습니다(0:00으로 돌아가지 않음).
- [ ] 다시 키웠을 때 시간・길이・재생 여부가 그대로입니다. 일시정지 상태였다면 일시정지로 돌아옵니다.
- [ ] 시스템 PiP에 내렸다가 복귀해도 시간이 튀지 않습니다.
- [ ] 재생 중 거짓 "문제가 생겼어요 / 이 파일을 재생하지 못했어요" 창이 뜨지 않습니다.
- [ ] 정말 재생할 수 없는 주소일 때만 오류 창이 뜹니다.

---

## 5. 같은 동영상의 플레이어·표면은 화면 전환에서 하나만 유지될 것 (1.0.16)

### 실제 원인 (1.0.15 실기기 녹화에서 제거)
`VideoPlayerView`와 `MiniVideoPlayer`가 각자 `@State private var streamPlayer = MediaStreamPlayer()`와
`VideoPictureInPicture()`를 새로 만들었습니다. 작은 화면으로 내리면 뷰어의 `VideoPlayerView`가 사라지며
`.onDisappear { streamPlayer.teardown() }`로 `AVPlayer`를 멈추고 버렸고, 나타난 작은 화면의 뷰가 같은
주소로 **새 `AVPlayer`** 를 만들어 길이를 다시 읽고 `position`으로 시크한 뒤 재생을 시작했습니다. 그
사이 미니 창은 검은 화면이었고, 길이를 읽기 전에는 타임라인이 `0:00`으로 보였습니다. 다시 키울 때도
같은 일이 반복됐습니다. 이전 플레이어의 0.5초 시간 관찰·PiP 콜백이 전환 직후 도착하며 타임라인을
흔들었습니다.

### 불변식
- **`AVPlayer`·스트림 URL·타임라인의 주인은 `MediaViewModel.streamPlayer` 하나뿐입니다.** 뷰어·작은 화면은
  `viewModel.streamPlayer`를 함께 쓰고, 뷰에 `@State streamPlayer`나 `.onDisappear { teardown() }`를 두지
  않습니다. 화면이 사라져도 플레이어를 정리하지 않습니다.
- **준비 작업의 수명은 뷰가 아니라 엔진에 묶입니다.** `MediaStreamPlayer.schedulePrepare(url:viewModel:)
  allowsFallback:)`은 같은 주소·세션의 플레이어가 이미 있으면 `isAlreadyPrepared`로 그대로 이어 쓰고,
  같은 주소·세션을 이미 준비 중이면 작업 하나만 유지합니다. 새 `AVPlayer`를 만드는 곳은 `startPlayer`
  하나뿐이며, 항목이 바뀌거나 화질 변경·복구로 주소/세대가 바뀔 때만 지난 플레이어를 정리하고 새로 만듭니다.
- **영상 표면(`AVPlayerLayer` 뷰)과 PiP 컨트롤러도 하나뿐입니다.** `VideoPlaybackHost`가 `surfaceView`와
  `pictureInPicture`를 소유하고, `SystemVideoPlayer`(뷰어·작은 화면 공통)는 자기 자리(`UIView` 컨테이너)에
  `surfaceView`를 옮겨 담기만 합니다(`claimSurface`/`updateSurface`/`releaseSurface`). 같은 표면에 같은
  플레이어를 다시 붙이지 않고 레이어를 새로 만들지 않으므로 `AVPictureInPictureController`도 전환 중 유지됩니다.
- 플레이어 정리는 `MediaViewModel.resetPlaybackState()`(항목 전환·뷰어 닫기)의 `streamPlayer.teardown()`, URL이
  `nil`이 된 준비 요청, 그리고 `releaseSurface`에서 살아 있는 플레이어가 바뀌었을 때의 `clearSurface()`가 맡습니다.
- 배경 전환(`VideoSurfaceState`)·PiP 생명 주기·복구 재연결은 `SystemVideoPlayer.Coordinator`가 아니라
  `VideoPlaybackHost`가 맡습니다(`audiovisualBackgroundPlaybackPolicy = .continuesIfPossible` 유지).

### 시험
- `VaultUITests/MediaViewModelPiPTests.testFiveMiniAndExpandCyclesKeepSameEnginePlayerItemAndTimeline`:
  이웃 영상 둘·사진이 있는 목록에서 작은 화면↔뷰어를 5회 반복하며 같은 엔진 인스턴스·플레이어 객체 ID·항목 ID·
  세션 토큰·스트림 URL·위치·길이·재생 상태가 그대로이고 정리(teardown)가 일어나지 않는지 검증합니다.
  다른 영상으로 넘어가면 그때만 새 플레이어가 만들어지는지도 검증합니다.
- `VaultCoreTests/PlaybackSessionCoreTests`: `testVideoSurfaceDetachesInBackgroundAndReattachesOnForeground`,
  `testVideoSurfaceKeepsPlayerAttachedWhilePiPIsActive`, `testFivePiPCyclesWithExternalTicksStayOnSameItemAndTimeline`

### 회귀 점검 (실기기)
- [ ] 0:05 부근에서 작은 화면으로 내리면 미니 창이 검은 화면 없이 그 위치에서 바로 이어집니다.
- [ ] 다시 키우면 같은 위치·같은 영상이고 0:00으로 돌아가지 않습니다.
- [ ] 작은 화면↔뷰어를 5회 반복해도 같은 영상·같은 시간대입니다.
- [ ] 시스템 PiP를 켠 채 작은 화면·뷰어를 오가도 PiP 창이 끊기지 않습니다.
- [ ] 앱을 배경으로 내렸다 돌아오면 검은 화면 없이 이어집니다.

---

## 6. 갤러리는 현재 페이지 하나만 마운트할 것 (1.0.16)

### 실제 원인 (1.0.15 실기기 녹화에서 제거)
`PhotoGalleryView`가 `TabView(selection:)` + `.tabViewStyle(.page)`로 모든 페이지를 `ForEach`로 만들고,
각 페이지 뒤에 `PagerSwipeObserver`를 붙여 같은 `UIScrollView`의 팬 인식기에 중복으로 감시자를 달았습니다.
`TabView(.page)`는 화면이 열리거나 `fullScreenCover`가 다시 열리거나 크기가 바뀌는 순간 내부적으로
선택 값을 첫 페이지·이웃 페이지로 되돌리거나 그 페이지를 먼저 그렸습니다. 그 결과 `IMG_9706`을 열 때
이웃 `IMG_9699`가 한 프레임 번쩍였고, 최소화·복귀를 반복하면 `IMG_9706→IMG_9697→IMG_9698→IMG_9699→
IMG_9710→IMG_9707`처럼 이웃 영상들이 연달아 튀었습니다(1.0.15 실기기 녹화).

### 불변식
- **`PhotoGalleryView`는 `TabView(.page)`을 쓰지 않습니다.** 지금 항목(`viewModel.currentItem`) 한 페이지만
  `page(item)`으로 마운트하고 `.id(item.id)`로 항목마다 새로 만듭니다. 이웃 페이지를 미리 만들지 않으므로
  이웃 페이지의 `onAppear`·썸네일 불러오기·재생 준비가 프레임워크에 의해 실행되지 않습니다.
- **좌우 페이지 넘김은 `GallerySwipeArea`(뷰어 컨테이너에 직접 답는 `UIPanGestureRecognizer`) 하나가 받습니다.**
  시작은 `GallerySwipeDetector.shouldBegin`(가로 이동이 세로보다 클 때만), 끝은 `GallerySwipeDetector.direction`으로
  판정해 `MediaViewModel.swipeGallery(_:)`로 지금 페이지의 바로 이웃 항목에만 옮깁니다. 작은 화면 상태
  (`isMiniPlayer`)·사진 확대 중(`isPhotoZoomed`)에는 인식기가 꺼져 있고 `swipeGallery`도 거절합니다.
- 세로 쓸기(동영상 닫기·위쪽 막대 꺼내기)와 확대한 사진 옮기기는 `PlayerGestures`·`ViewerChromeSwipeProbe`·
  `ZoomingImageScrollView`가 맡고, 페이지 넘김 인식기는 가로 우세 손길만 시작해 겹치지 않습니다.
- 작은 화면(`isMiniPlayer == true`)인 동안 `PhotoGalleryView`는 어떤 페이지도 그리지 않고,
  `MediaViewerView`·`MediaViewModel.armGallerySwipe`·`swipeGallery`도 작은 화면 상태를 거절합니다.
- 항목을 바꾸는 길은 사용자 가로 쓸기(`swipeGallery`), 이전/다음 단추(`next`/`previous`),
  끝에서 다음 영상 재생(`playbackDidEnd` → `.playNext` → `goTo`)뿐입니다.

### 시험
- `VaultCoreTests/GallerySwipeCoreTests.testSwipeRecognizerBeginsOnlyForHorizontalGestures`:
  가로 이동·가로 튕김은 시작하고, 세로 쓸기·미세 이동·세로 우세 대각선 튕김은 시작하지 않는지 검증합니다.
- `VaultUITests/MediaViewModelPiPTests.testSwipeGalleryMovesOnlyToAdjacentNeighborAndNeverWhileMini`:
  작은 화면 중 `swipeGallery`가 거절되고, 복귀 뒤에는 방향의 바로 이웃 한 페이지만 옮겨 가며 양 끝에서는
  멈추는지 검증합니다.
- `VaultUITests/MediaViewModelPiPTests.testSwipeGallerySkipsItemsThatAreNotGalleryPages`:
  사진·동영상이 아닌 항목(오디오 등)은 건너뛰고 이웃 갤러리 페이지로 옮겨 가는지 검증합니다.
- `VaultUITests/MediaViewModelPiPTests.testRepeatedMinimizeAndExpandCyclesKeepCurrentVideo`,
  `testGallerySelectionWithoutUserSwipeIsRejected`(기존 게이트 경로)도 계속 통과해야 합니다.

### 회귀 점검 (실기기)
- [ ] 썸네일에서 영상을 열 때 다른 영상이 한 프레임도 번쩍이지 않고 바로 그 영상으로 시작합니다.
- [ ] 작은 화면에서 다시 키우면 정확히 그 영상·그 위치로 열립니다.
- [ ] 영상·사진에서 좌우로 쓰면 바로 이웃 항목으로 넘어가고, 세로로 쓸면 닫기·막대 꺼내기가 그대로 동작합니다.
- [ ] 사진을 확대한 동안에는 좌우 쓸기가 사진을 옮기고 페이지를 넘기지 않습니다.

---

## 부록: 터치 음량 조절 (1.0.15)

- 아래쪽 유리 패널의 스피커 단추를 누르면 같은 패널 안에서 가로 음량 막대가 펼쳐집니다.
  아이콘은 음소거・음량에 따라 `speaker.slash` / `wave.1~3`으로 바뀝니다.
- 펼친 막대 왼쪽 단추로 음소거를 바로 오가고, 막대는 누르거나 끌어 조절합니다(VoiceOver 조절 동작
  포함). 손을 떼고 4초 뒤 저절로 접힙니다.
- 음량은 `AVPlayer.volume`(0...1)에 적용되며 `PlaybackPreferences.volume`으로 저장해 앱을 다시 열어도
  유지합니다. 새 항목을 열면 음소거는 풀립니다. 기기 시스템 음량은 바꾸지 않습니다.
- 시험: `VaultCoreTests/GallerySwipeCoreTests.testPlaybackPreferencesVolumeRoundTripAndLegacyDecode`,
  `VaultUITests/MediaViewModelPiPTests.testVolumeAndMutePersistAndApplyToPreferences`
