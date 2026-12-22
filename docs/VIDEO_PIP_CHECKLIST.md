# 동영상 PiP 체크리스트 (고정)

영상 재생을 고칠 때마다 하나가 고쳐지면 다른 하나가 망가지는 일을 막기 위해, 사용자가
정한 네 가지 조건을 코드 불변식·시험·회귀 점검 항목과 함께 고정해 둡니다.
이 네 항목을 모두 지키지 못한 변경은 내보내지 않습니다.

| # | 항목 | 지금 상태 (1.0.15) |
| --- | --- | --- |
| 1 | 백그라운드 PiP가 될 것 | 유지 (1.0.14에서 고친 백그라운드 재생·검은 화면 수정 위에 작업) |
| 2 | 인 앱 내 PiP가 될 것 | 유지 (작은 화면 플레이어 + 시스템 PiP 컨트롤러) |
| 3 | 영상 재생 중 PiP로 내렸을 때 다른 영상으로 이동하면 안 됨 | 1.0.15에서 원인 제거 · 고정 |
| 4 | 영상 재생 중 PiP로 내렸을 때 영상의 타임라인이 원래 영상과 비교해 정확해야 함 | 1.0.15에서 정확 인계로 고정 |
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

## 부록: 터치 음량 조절 (1.0.15)

- 아래쪽 유리 패널의 스피커 단추를 누르면 같은 패널 안에서 가로 음량 막대가 펼쳐집니다.
  아이콘은 음소거・음량에 따라 `speaker.slash` / `wave.1~3`으로 바뀝니다.
- 펼친 막대 왼쪽 단추로 음소거를 바로 오가고, 막대는 누르거나 끌어 조절합니다(VoiceOver 조절 동작
  포함). 손을 떼고 4초 뒤 저절로 접힙니다.
- 음량은 `AVPlayer.volume`(0...1)에 적용되며 `PlaybackPreferences.volume`으로 저장해 앱을 다시 열어도
  유지합니다. 새 항목을 열면 음소거는 풀립니다. 기기 시스템 음량은 바꾸지 않습니다.
- 시험: `VaultCoreTests/GallerySwipeCoreTests.testPlaybackPreferencesVolumeRoundTripAndLegacyDecode`,
  `VaultUITests/MediaViewModelPiPTests.testVolumeAndMutePersistAndApplyToPreferences`
