> **언제 읽나**: hover/클릭 미리보기의 등장·전환·dismiss 동작이나 키보드 네비를 만질 때. 이 인터랙션 모델은 load-bearing — 잘못 건드리면 "다른 앱에 타이핑 불가" freeze 나 좀비 프리뷰가 재발한다.

# 미리보기 인터랙션 모델 (preview-ux)

설계 이력: `docs/superpowers/specs/2026-06-04-preview-ux-design.md`. 이 문서는 현재 동작의 living reference.

## hover 게이팅 (`pollMousePosition` → `processHoverEvent`, `AppDelegate.swift`)

미리보기를 띄울지 결정하는 게이트들:

- **속도 게이트** (`HoverSampler.velocityThreshold`, 1200pt/s). 직전 틱과의 실제 시간차로 속도를 판정한다. 빠르게 가로지르는 동안에는 앱을 바꾸지 않는다. Dock에 멈춘 첫 틱은 좌표가 같아도 한 번 더 판정한다. 이 확인을 빼면 아이콘에 빠르게 도착한 뒤 마우스를 다시 움직여야 미리보기가 뜬다.
- **첫 hover 준비**. `scheduleHover` 는 아이콘에 머문 지 0.2초가 되면 화면 기록 권한, 현재 PID와 제외 설정을 확인한다. 조건이 맞으면 보이는 창의 썸네일만 준비한다. 아이콘을 떠나거나 다른 앱으로 전환하면 작업을 취소하고 준비한 이미지를 버린다.
- **첫 표시**. 처음 예약한 시각에서 0.5초 뒤에 커서 아래 앱과 창 목록을 다시 확인한다. 준비가 늦어져도 이 시각을 미루지 않는다. 먼저 클릭해서 패널이 열리면 준비 중인 작업을 이어 쓸 수 있다. 일반 클릭으로 통과하면 다음 폴링에서 남은 준비 작업을 취소한다.
- **브라우징 중 전환은 즉시** — 패널이 이미 떠 있으면(`wasVisible`) dwell 없이 `handleHoverPreview(reuse:true)` 로 내용만 교체. 속도 게이트가 이미 빠른 패스를 막았으므로, 즉시 전환은 의도적인 settle 이동에만 발동 → Windows 식 snappy 감각.

### 폴링 active 게이트 (잔상 미리보기 방지)

`needsActive = inDock || previewIsVisible || hoverTimer != nil`.

세 번째 항이 핵심: **dwell 이 예약된 동안엔 패널이 안 보여도 폴링을 active(15Hz)로 유지**한다. 이게 없으면, 미리보기가 뜨기 *전*에 커서가 Dock 을 벗어났을 때 `needsActive` 가 false 가 되어 `processHoverEvent` 가 스킵되고 → 예약된 dwell 타이머가 취소되지 않아 → **이미 떠난 앱의 미리보기가 뒤늦게 떠서 잔상으로 남는다**(커서가 Dock 밖에 멈춰 있으면 "마우스 안 움직임" 조기 return 에 걸려 leave-dismiss 도 안 돈다). active 유지로 leave 를 즉시 감지해 `hoverTimer` 를 취소한다. (2026-06 / v1.5.22 수정.)

## dismiss 모델

`processHoverEvent` 의 "Dock·패널 밖" 분기(`!inDock || dockApp == nil`)에서:

- **위로 오버슈트 → 즉시·무애니메이션 dismiss** — 커서가 패널 상단(`previewPanel.frame.maxY`)보다 위로 가면 `dismissPanel(animated: false)` 로 fade 없이 바로 닫는다. 패널을 뚫고 위로 지나친 건 "확실히 떠남" 신호. (2026-06 / v1.5.22 추가.)
- **옆/아래로 빠짐 → 0.3s 지연 dismiss** — Dock↔패널 사이 gap 을 건너 패널로 진입하는 정상 경로라 유예가 필요. `hoverDismissTimer`(0.3s) 예약, 발화 시 커서가 패널 안에 들어왔으면 취소.
- 정상 접근(Dock→패널)은 패널 **아래쪽**(`frame.minY` 밑 gap)을 지나므로 위 오버슈트 조건(`>= maxY`)엔 안 걸린다.

좌표 비교는 `cocoaLoc` 과 `previewPanel.frame` 둘 다 동일한 global Cocoa 좌표(primary 높이 round-trip)라 멀티모니터 규칙을 지킨다([architecture.md](architecture.md) 좌표계 함정).

## hover 프리뷰는 키보드를 잡지 않는다 (load-bearing)

`PreviewPanel.showPreview(grabsKeyboard:)` 는 **클릭**(`showPreviewForWindows(interactive:true)`)일 때만 `makeKey()`. hover 프리뷰는 non-key.

> hover 가 key 를 잡으면 사용자가 다른 앱에 타이핑을 못 하는 freeze 가 재발한다. **이 구분을 없애지 말 것.** 그래서 키보드 네비(←→/Enter/Esc, `navState.selectedIndex`)는 클릭으로 띄운 프리뷰에만 동작한다.

`PreviewContentView.highlightedID` 가 테두리와 오버레이 대상을 함께 결정한다. 방향키를 쓰면 키보드 선택을 우선하고, 마우스가 카드에 들어오면 그 창으로 전환한다. 뒤늦은 이탈 이벤트는 현재 마우스가 가리키던 창과 일치할 때만 반영한다.

## 좀비 프리뷰 방지 3중

1. `PreviewPanel` 이 자기 `NSWindowDelegate` 로서 `windowDidResignKey`(클릭 프리뷰가 포커스를 잃으면 닫음).
2. `AppDelegate` 의 `didActivateApplicationNotification` 옵저버(`appDidActivate`) — Cmd-Tab·앱 전환 시 hover·click 공통으로 닫음.
3. `isDismissing` 가드 — `orderOut` 이 유발하는 재진입 `resignKey` 를 차단.

## 앱 전환은 패널 재사용

다른 Dock 앱으로 hover 가 옮겨가면 dismiss+재페이드 없이 `showPreview(reuse:)` 로 `rootView` 만 교체.

> 함정: **fade-out 중인 패널은 재사용하지 않는다**(`isReusing = reuse && isPresenting`). `isPresenting` 은 닫기 시작하는 순간 false가 되어 썸네일 작업도 취소된다. 애니메이션 dismiss(0.12s) 동안에도 `isVisible` 은 true 라서, 그 사이 재사용하면 alpha 가 0 으로 끝나 보이지 않는 패널이 클릭을 가로챈다. 이 경우엔 패널을 새로 표시한다. 클릭은 처음부터 불투명하게 표시하고 호버에만 페이드인을 적용한다.

> 함정: 늦게 도착한 썸네일은 `updateThumbnails` 가 **창 ID 로 병합**한다. 목록을 통째로 교체하면 그 사이 다른 앱으로 넘어간 패널이 이전 앱 내용으로 덮이거나 닫은 카드가 되살아난다.

> 함정: `NSHostingView.fittingSize` 는 rootView 교체 직후 한 runloop 늦으므로, reframe 을 `DispatchQueue.main.async`(+`isVisible`/`dismissGeneration` 가드)로 미룬다. 이 지연을 없애면 첫 프레임이 잘못된 크기로 뜬다.

## 카드 표시와 캡처 순서

화면에 보이는 순서는 저장된 창 순서를 따른다. `PreviewPanel.captureOrder` 는 화면 가장자리에서 패널이 밀리는 거리까지 감안해 Dock 아이콘의 가로 위치를 구한다. 카드 중심이 스크롤 영역 안에 있으면 아이콘과 가까운 순서대로 캡처하고, 나머지는 원래 순서대로 이어서 캡처한다. 마우스나 방향키로 다른 창을 선택하면 확대 이미지와 해당 카드가 대기 중인 다른 작업보다 앞선다.

## 패널 크기: 화면 폭에 맞춘다

`NSHostingView` 는 창을 **콘텐츠 크기로 다시 맞춘다**. 그래서 `setFrame` 에 다른 크기를 줘도 소용없고(예전 800×500 상한은 실제로 적용된 적이 없다), 패널 위치는 `fittingSize` 그대로 계산해야 가운데 정렬·화면 clamp 가 맞는다.

패널의 크기는 포인트로 계산한다. `PreviewPanel.previewMetrics` 가 Dock 아이콘이 있는 화면의 `visibleFrame` 에서 양쪽 `dockGap` 을 빼고, `PreviewMetrics.fittedThumbnailSize` 가 그 폭에 들어가는 가장 큰 크기를 구한다. 3840×2160 화면이 2배 배율이면 배치에 쓰는 폭은 1920pt다.

카드를 80pt까지 줄여도 한 줄이 넘치면 `PreviewMetrics.scrollWidth` 가 패널 안쪽 폭을 반환한다. 이때만 가로 스크롤을 켜고, 클릭 프리뷰에서 방향키로 선택한 카드가 보이도록 스크롤한다. 다른 앱으로 바꾸면 스크롤 위치를 초기화한다. 카드를 닫아서 남은 창이 전부 들어가면 스크롤을 없앤다.

썸네일 높이가 65pt 미만이면 닫기 버튼의 확대 효과를 끄고 버튼 간격과 여백을 줄인다. 기존 간격에서는 80pt 폭 카드의 닫기와 왼쪽 정렬 버튼이 세로로 8pt 겹친다.

> 함정: 이 축소가 없으면 창 많은 앱의 카드가 화면 밖으로 나가 선택할 수 없다(창 12개가 2708pt 폭, x 949~3657 로 뜨던 실측). 카드 패딩·간격을 바꾸면 `PreviewMetrics` 한 곳만 고친다. `scripts/e2e.swift` 의 `Layout` 은 그 복사본이라 같이 맞춘다.

## Dock 을 벗어나면 `lastHoveredBundleID` 를 지운다

카드 선택(`onSelect`), Esc(`onDismiss`), 통과시키는 클릭은 프리뷰를 닫으면서 `lastHoveredBundleID` 를 **일부러 남긴다**. 커서가 아직 그 아이콘 위에 있을 때 프리뷰가 바로 되살아나지 않게 하려는 것이다.

문제는 그 뒤다. 커서가 Dock 밖이고 프리뷰도 dwell 도 없으면 `needsActive` 가 false 라 `processHoverEvent` 가 안 돌고, 값이 영영 안 지워져 **그 앱은 다른 아이콘을 한 번 거치기 전까지 hover 프리뷰가 안 뜬다**. 그래서 `pollMousePosition` 이 `needsActive == false` 인 틱에서 직접 `nil` 로 지운다. 이 분기를 `if needsActive { … }` 로 되돌리지 말 것.

## 검증

자동: `make e2e`([verification.md](verification.md)). 아래는 손으로 볼 때의 목록이다.


- 창 ≥2 앱에 0.5s 안에 잠깐 올렸다 Dock 밖으로 빼기 → 잔상 미리보기 안 뜸.
- 미리보기 떠 있을 때 커서를 패널 **위로** → 잔상·fade 없이 즉시 사라짐.
- Dock→패널 정상 진입(아래 gap 통과) → 안 꺼지고 붙음. 옆/아래로 빼면 ~0.3s 뒤 부드럽게 사라짐.
- hover 프리뷰가 떠 있어도 다른 앱에 타이핑 가능(키 안 뺏김).
- Cmd-Tab 으로 앱 전환 시 떠 있던 프리뷰가 닫힘.
