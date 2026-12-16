> **언제 읽나**: `WindowManager` 의 창 활성화/닫기/스냅/캡처를 만지거나, 백신 false-positive·Gatekeeper 문의에 답할 때. 여기가 시스템에서 가장 fragile 한 코어다.

# 창 제어용 private API와 ScreenCaptureKit

`WindowManager` 는 특정 창을 찾아 전면에 올리기 위해 private 심볼을 `dlopen`·`dlsym`·`@_silgen_name` 으로 연결한다. 이미지 캡처는 `WindowCapture` 에서 공개 API인 ScreenCaptureKit을 쓴다.

## 런타임 로드 심볼

| 심볼 | 출처 | 용도 |
|---|---|---|
| `_SLPSSetFrontProcessWithOptions` | SkyLight (PrivateFramework, `dlopen`+`dlsym`) | **창의 프로세스를 전면화**(opts `0x200` = `.userGenerated`). full-screen Space 전환까지 처리. |
| `SLPSPostEventRecordTo` | SkyLight (`dlsym`, **underscore 없음**) | **특정 창을 key(키보드 포커스)로 전환** — `makeKeyWindow`. 위 `_SLPSSetFront…` 는 프로세스만 올리고 멀티창 앱에선 그 창을 key 로 안 만든다(올라오지만 포커스 안 잡힘). Hammerspoon/AltTab 의 byte-record 2개 트릭. **커서 이동·보이는 마우스 이벤트 없음**(no-cursor 원칙 준수). |
| `_AXUIElementGetWindow` | ApplicationServices (`dlsym(dlopen(nil))`) | `AXUIElement` ↔ `CGWindowID` **100% 정확 매칭**. 대상 창 특정에 필수 |
| `GetProcessForPID` | `@_silgen_name` | pid → `ProcessSerialNumber`(SLPS 호출에 필요) |

로드 패턴(예시):
```swift
private let skylight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
private let _slpsSetFront: SLPSSetFrontFn? = {
    guard let h = skylight, let sym = dlsym(h, "_SLPSSetFrontProcessWithOptions") else { return nil }
    return unsafeBitCast(sym, to: SLPSSetFrontFn.self)
}()
```
모두 옵셔널 — 심볼을 못 찾으면 `nil` 로 떨어지고 공개 API fallback(예: `NSRunningApplication.activate()`)을 탄다.

## 창 동작별 구현

- **활성화** — AltTab 의 완전한 시퀀스: `_SLPSSetFrontProcessWithOptions`(PSN + `CGWindowID`, opts `0x200`) → `makeKeyWindow`(`SLPSPostEventRecordTo` 2회로 그 창을 key 로) → AX raise. **`makeKeyWindow` 가 핵심** — 빠지면 창은 올라오나 키보드 포커스가 안 잡힌다(과거 회귀). SkyLight 심볼이 없으면 공개 API fallback(AX raise + `kAXMain`/`kAXFocusedWindow` + `NSRunningApplication.activate()`). AX 매칭은 `_AXUIElementGetWindow`(100% 정확)·title·position+size 순.
- **닫기** — AX close 버튼의 `kAXPressAction`.
- **스냅** — AX `kAXPosition`/`kAXSize` 직접 설정(`SnapPosition` left/right/fill).
## 창 enumeration 교차 필터

`windowsForApp(pid:)` 의 핵심 트릭:

1. `CGWindowListCopyWindowInfo` 로 layer 0, alpha>0, 화면상 창 목록을 얻고,
2. 그 `CGWindowID` 들을 **AX `kAXWindowsAttribute`(subrole `AXStandardWindow`) 집합과 교차**시켜,
3. helper/overlay(Chrome 번역 바, 툴팁, 팝오버 등)를 걸러낸다.

`_AXUIElementGetWindow` 가 AX 창 ↔ `CGWindowID` 를 정확히 이어주기에 이 교차가 가능하다. CGWindow 목록만으로는 standard 창과 overlay 를 못 가른다.

## 단일 창 캡처

최소 실행 버전은 macOS 14다. `SCShareableContent` 에서 화면에 있는 창을 한 번 조회해 `CGWindowID` 로 찾는다. `SCScreenshotManager.captureImage` 에 창 하나의 필터와 `SCStreamConfiguration` 을 넘긴다. 포인터와 창 그림자는 제외한다.

화면과 전혀 겹치지 않는 창은 목록에 있어도 캡처에 실패할 수 있다. 이때는 해당 카드의 자리 표시자를 유지한다. 성능 검사에서는 테스트 창을 화면 가장자리에 최소 1pt 겹치게 하고 실제 결과의 크기와 픽셀을 함께 확인한다.

## 백신 false-positive / Gatekeeper — 의도된 것

system-wide `CGEventTap`(→ [event-tap-safety.md](event-tap-safety.md)) + private SkyLight API + **Apple Developer ID 미서명(self-signed)** 조합이 휴리스틱 스캐너를 자극한다.

> **이건 정상이며 의도된 트레이드오프다.** private API 를 "고치려고" 들어내면 그게 곧 단일 창 활성화/정확 매칭 기능의 상실이다. 대응은 코드 변경이 아니라 README 의 whitelist/build-from-source 안내, cask 의 `xattr -dr com.apple.quarantine`(`postflight_steps`) + 첫 실행 caveats 다. 배포 맥락은 [release.md](release.md) 함정 ③.
