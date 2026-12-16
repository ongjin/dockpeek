> **언제 읽나**: 클릭/hover → 미리보기 흐름을 따라가거나, 새 단계를 끼우거나, 좌표/캐싱 동작을 디버깅할 때. 이 파이프라인은 여러 파일에 걸쳐 있어 한 파일만 봐선 안 잡힌다.

# Architecture — 클릭/hover → 미리보기 파이프라인

핵심은 "전역 클릭을 가로채 Dock 클릭인지 판별하고, 해당 앱의 창들을 모아 미리보기를 띄우는" 파이프라인이다. 오케스트레이터는 `AppDelegate`(`eventTapManager(_:didDetectClickAt:)`).

## 진입점 / 구동 모델

SwiftUI `App` 라이프사이클이 아니라 **수동 `NSApplication` 구동**이다 — `@main struct DockPeekMain`(`DockPeekApp.swift`)이 `NSApplication.shared` 에 `AppDelegate` 를 직접 물린다. 패널/오버레이는 AppKit `NSPanel`/`NSWindow`, 그 안 콘텐츠만 `NSHostingView` 로 SwiftUI.

메뉴바 전용(`LSUIElement`). activation policy 는 평소 `.accessory`(Dock 아이콘 없음), 설정/About 창 띄울 때만 `.regular` 로 올렸다가 닫히면 `restoreAccessoryPolicyIfNeeded()` 로 복귀.

## 클릭 → 미리보기 흐름

1. **`EventTapManager`** — `cgSessionEventTap` 으로 `leftMouseDown` 만 잡는다. C 콜백(`eventTapCallback`)이 권한·tap-disabled 를 점검한 뒤 delegate(`AppDelegate`)로 클릭 좌표 전달. delegate 가 `true` 를 반환하면 **이벤트를 삼켜** Dock 기본 동작(앱 전환)을 막는다. (안전장치는 [event-tap-safety.md](event-tap-safety.md).)
2. **`AppDelegate`** — ① debounce(0.3s) → ② `isPointInDockArea()` **빠른 기하 판정**(AX 호출 없이 `screen.frame` vs `visibleFrame` gap 으로 Dock 영역인지) → ③ `DockAXInspector.appAtPoint()` AX hit-test → ④ `WindowManager.windowsForApp()` 로 창 개수 확인 → **창 ≥ 2 개면 클릭을 삼키고** `PreviewPanel` 표시, 1 개 이하면 통과시켜 Dock 기본 동작 유지.
3. **`DockAXInspector`** — `com.apple.dock` 의 `AXUIElement` 에 `AXUIElementCopyElementAtPosition` 으로 hit-test → 부모로 올라가며 `AXDockItem` 찾고 `AXApplicationDockItem` 인지 확인 → `kAXURLAttribute` 에서 bundle ID, 거기서 `NSRunningApplication` → pid 해석(이름/AX 속성 fallback). **Dock 재시작 자가 복구**: Dock 은 재시작되면 PID 가 바뀌어 옛 AX 참조가 죽는다. `appAtPoint` 가 매번 `dockApp.isTerminated` 를 확인해 참조를 다시 잡는다(`NSWorkspace` 실행 알림은 Dock 같은 accessory 프로세스엔 안 온다 — 알림 기반으로 바꾸지 말 것).
4. **`WindowManager`** — 시스템에서 가장 fragile 하고 핵심. 창 enumeration·활성화·캡처. 상세는 [private-apis.md](private-apis.md).
5. **`PreviewPanel`** (non-activating `NSPanel`, `.borderless + .nonactivatingPanel`, level `.popUpMenu`)가 `PreviewContentView`(SwiftUI 썸네일 그리드)를 호스팅. 키보드 네비(←→/Enter/Esc)는 panel 의 local event monitor 가 처리 — **클릭으로 띄운 프리뷰만** key. 콜백 5종(`onSelect`/`onClose`/`onSnap`/`onDismiss`/`onHoverWindow`)으로 `AppDelegate` 와 통신. 인터랙션 모델 상세는 [preview-ux.md](preview-ux.md).
6. **`HighlightOverlay`** 는 선택한 카드의 썸네일을 실제 창 위치에 먼저 보여 준다. `WindowManager.captureFullImage` 는 대기 중인 썸네일보다 우선해 원본을 가져온다. 다른 카드로 옮기거나 오버레이를 닫으면 이전 요청을 취소한다. 같은 창으로 돌아와도 예전 이미지가 덮어쓰지 않도록 요청의 동일성과 창 ID를 모두 확인한다. 원본은 캐시하지 않는다.

## Hover 경로 (event tap 과 별개)

`AppDelegate` 가 adaptive `DispatchSourceTimer`(`.main` 큐)로 `NSEvent.mouseLocation` 을 폴링한다(`pollMousePosition`). idle 4Hz(`idlePollInterval` 0.25s), Dock 근처/패널 표시 중/dwell 예약 중엔 ~15Hz(`activePollInterval` 0.066s)로 가속. `HoverSampler` 는 빠르게 이동해 Dock 위에 멈춘 첫 틱에 한 번 더 확인한다. 이후 커서와 Dock 영역이 그대로면 처리를 건너뛴다. hover 로도 클릭 없이 미리보기를 띄울 수 있다. idle 틱에는 leeway(주기의 20%)를 줘 시스템이 wakeup 을 묶게 하고, active 틱은 leeway 0 으로 정밀하게 둔다. **디스플레이가 꺼지면**(`screensDidSleep`) 5s 주기(`asleepPollInterval`)로 늦추되 타이머를 멈추진 않는다 — 각 틱이 `CGDisplayIsAsleep` 을 직접 확인하므로 wake 알림을 놓쳐도 수 초 안에 복귀한다. 게이팅/dismiss 규칙은 [preview-ux.md](preview-ux.md).

## 좌표계 함정 (전반에 깔림)

CG(좌상단 원점) vs Cocoa(좌하단 원점) 변환이 도처에 있는데, **항상 primary screen 높이**(`NSScreen.screens.first?.frame.height`)로 뒤집어야 한다 — CG 원점이 primary 의 좌상단이기 때문. **screen 별 높이로 변환하면 멀티 디스플레이에서 깨진다.** `AppDelegate`/`PreviewPanel`/`HighlightOverlay`/`WindowManager` 모두 이 규칙을 따른다.

## 캐싱 레이어 (성능 핵심)

| 위치 | 캐시 | TTL |
|---|---|---|
| `WindowManager` | thumbnailCache에 창마다 축소본 하나와 렌더링한 포인트 크기 및 화면 배율을 보관 | 5s (패널 열려있으면 10s, `isPreviewVisible`) |
| `WindowManager` | windowListCache는 모든 pid가 공유하는 스냅샷 하나만 유지하고 조회 옵션이 바뀌면 교체 | 0.5s |
| `WindowManager` | axWindowIDsCache (pid 별) | 1s |
| `AppDelegate` | cachedDockRect | 화면 파라미터 변경 시 갱신(`screenDidChange` → `updateCachedDockRect`). Dock 재시작 자체는 알림이 오지 않지만, Dock 위치·크기가 바뀌면 visibleFrame 이 바뀌어 이 경로를 탄다 |
| `AppDelegate` | adaptive poll interval + "마우스 안 움직이면 skip" | — |

**캐시 purge**: `WindowManager` 의 세 캐시는 프리뷰가 숨겨진 채 `cacheTTL`(5s) 동안 창 조회가 없으면 전부 비운다(`scheduleCachePurge` — `isPreviewVisible` 이 false 로 바뀔 때와 `windowsForApp` 호출마다 기한 갱신). idle 상태에선 캡처가 메모리에 남지 않는다.

`PreviewPanel.previewMetrics` 는 Dock 아이콘이 있는 화면의 `visibleFrame` 폭과 `backingScaleFactor` 를 함께 사용한다. 200pt 카드는 1배에서 최대 200px, 2배에서 최대 400px로 렌더링한다. 저장한 카드의 폭과 배율이 모두 요청값 이상이면 재사용한다. 창이 늘어 카드가 작아지면 새 창만 캡처하면 된다. 더 큰 카드나 높은 배율이 필요한 경우는 다시 캡처한다.

아이콘에 머물러 첫 호버가 예약되면 이미 화면 기록 권한이 있는 경우에만 `SCShareableContent` 목록 조회를 시작한다. 이 단계에서는 이미지를 읽지 않는다. `WindowManager` 는 조회를 시작한 지 0.5초 이내인 결과를 가져와 `WindowCapture` 에 넘긴다. 대상 창의 ID, 소유 PID, 크기가 현재 목록과 모두 일치해야 재사용한다. 조회가 실패했거나 대상이 바뀌면 두 캡처 작업이 새 조회를 공유한다. 창마다 `SCContentFilter(desktopIndependentWindow:)` 로 대상을 지정한다. 썸네일은 표시할 픽셀 크기, 오버레이는 창의 포인트 크기에 맞춘 1배 이미지로 요청한다.

`WindowManager.startCaptures` 는 메인 스레드에서 다음 작업을 고르고, 캡처는 비동기로 실행한다. 대기 중인 오버레이가 우선이며 전체 동시 실행은 두 건까지다. 취소된 작업도 실제로 반환할 때까지 실행 건수에 포함한다. 새 목록이 전부 캐시에 있어도 `loadThumbnails` 에 빈 목록을 넘겨 이전 요청을 취소한다.

첫 호버 대기 중에는 `ThumbnailBatch` 가 결과를 임시로 보관한다. `.preparation` 조회는 창 순서를 저장하지 않고 조회한 CG·AX 목록을 버린다. 실제 패널을 열 때 캡처할 창 ID 집합, 카드 폭, 배율이 같으면 우선순위가 바뀌어도 `present` 가 준비된 이미지를 첫 프레임과 캐시에 넘기고 나머지 캡처를 이어간다. 요청이 바뀌면 기존 결과는 버린다.

패널이 열리면 `ThumbnailBatch` 가 완성된 이미지를 메인 스레드로 바로 보낸다. `PreviewPanel` 은 아직 표시 중인 창의 `WindowInfo.thumbnail` 만 바꾸고, `ThumbnailView` 가 그 변경을 관찰한다. 이미지가 도착할 때마다 SwiftUI 루트 뷰를 교체하면 스크롤과 키보드 선택까지 다시 계산하게 된다. 취소하거나 마지막 결과를 처리하면 전달 콜백을 해제한다.

> 함정: 캐시에 창 원본 캡처를 넣거나 창 목록을 pid 별로 보관하면 안 된다. 예전 구현이 그랬고, 33일 가동 인스턴스에서 딕셔너리 23,544개(21MB) + 원본 비트맵 약 46MB 가 상주했다.

`windowOrderByBundle` 는 창 순서를 bundle ID 별로 UserDefaults 에 영속화해 미리보기 카드 순서를 안정화(앱 재시작 시 새 `CGWindowID` 라 자연 리셋).

## 창 enumeration 의 핵심 트릭

기본 미리보기는 `CGWindowListCopyWindowInfo` 에 `.optionOnScreenOnly` 를 지정한다. `includeMinimized` 를 켜면 `.optionAll` 로 조회한다. layer 0, alpha>0인 후보가 있을 때만 **AX `kAXWindowsAttribute`(subrole `AXStandardWindow`)와 교차 필터**한다 — Chrome 번역 바, 툴팁, 팝오버 같은 helper/overlay 창을 걸러내기 위함. 상세는 [private-apis.md](private-apis.md).

## Dock anchor (완전히 독립된 서브시스템)

`DockAnchorManager`("Dock" 설정 탭) — event tap 도 손쉬운 사용 권한도 안 쓴다. `com.apple.dock` 의 미문서화 키 `allow-display-switching=false`(커서가 다른 디스플레이로 넘어갈 때 Dock 따라가는 내부 경로를 막음) + `orientation` 을 `CFPreferences` 로 쓰고 `killall Dock` 으로 재적용(값이 실제로 바뀔 때만 — idempotent). **"zero cursor interference" 가 이 기능의 설계 원칙** — 예전 CGEventTap/커서 기반 구현을 이 preference 토글 방식으로 갈아엎은 결과다.

## 보조 유틸

- **`UpdateChecker`** — GitHub Releases 폴링 → in-app self-update. 실행 시 1회 + 실행 중 6시간마다(`AppDelegate.updatePollTimer`, 조용히 메뉴 ● 표시만) 확인. 상세는 [release.md](release.md).
- **`DiagnosticChecker`** — 권한/event tap/Dock AX/화면 정보 진단 텍스트(설정에서 복사).
- **`L10n`** — 직접 만든 en/ko dict(`.strings`/`.lproj` 아님). 새 문자열은 두 dict 모두에 추가.
- **`AppState`** — `@AppStorage` 설정 보관.
