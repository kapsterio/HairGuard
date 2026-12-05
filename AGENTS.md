# HairGuard — Agent Guide

HairGuard is a native macOS 14+ menu-bar app that detects hair-pulling (trichotillomania) in real time using the local webcam, CoreML hair segmentation, and Vision hand-pose detection. All processing and storage stay 100% on-device.

## Tech Stack & Constraints

- **Language / Frameworks**: Swift 5.10, SwiftUI + AppKit, AVFoundation, Vision, CoreML, CoreImage, UserNotifications, Charts.
- **Packaging**: Swift Package Manager (`Package.swift`, macOS 14+), **zero third-party dependencies**.
- **Tests**: No test target currently exists in `Package.swift`; verify changes by compiling cleanly with `swift build` (zero warnings/errors).

## Build & Run

```bash
# Fast debug compile check
swift build

# Build full release .app bundle (compiles CoreML model + ad-hoc signs)
./build.sh
open .build/release/HairGuard.app
```

> **Note**: macOS requires a proper `.app` bundle (with `Resources/Info.plist`) to grant Camera and Notification permissions. In sandboxed environments where the default Clang module cache is read-only, use:
> `CLANG_MODULE_CACHE_PATH=/tmp/hairguard-module-cache SWIFT_DRIVER_CLANG_MODULE_CACHE_PATH=/tmp/hairguard-module-cache swift build --disable-sandbox --scratch-path /tmp/hairguard-build`

## Project Layout

### Entry & Lifecycle
- `Sources/HairGuard/HairGuardApp.swift` — `@main` SwiftUI `App` (`MenuBarExtra` + `Window(id: "main")`) and `AppDelegate` (accessory activation policy, notification permission, dock/reopen handling).
- `Sources/HairGuard/AppState.swift` — Central `ObservableObject` holding monitoring state, current `GuardState`, camera denial flag, and persisted user settings (`UserDefaults.standard`). Coordinates `CameraController` and `ScreenLockObserver`.
- `Sources/HairGuard/ScreenLockObserver.swift` — Auto-pauses monitoring on screen lock and resumes on unlock (only if monitoring was active before lock).
- `Sources/HairGuard/WindowCloseObserver.swift` — AppKit window delegate bridge for aspect-ratio locking and preview lifecycle on open/minimize/close.

### Camera & Detection Pipeline
- `Sources/HairGuard/CameraController.swift` — Owns `AVCaptureSession`, frame-rate/pixel-format setup, sample-buffer throttling, and coordinates `PoseAnalyzer` + `DetectionStateMachine` + `PullScreenshotService`. Exposes `CameraOverlayState` for live overlay updates without invalidating `CameraView`.
- `Sources/HairGuard/PoseAnalyzer.swift` — Runs Vision `VNDetectHumanHandPoseRequest` (`maximumHandCount = 1`) and CoreML `HairSegmenter` (`256×256` segmentation mask). Contains `HairMask`, `HandSample`, `FrameGeometry`, and neighborhood hit-testing (`HairMask.isPointInHairZone`).
- `Sources/HairGuard/DetectionStateMachine.swift` — Debounces per-frame `HandZone` (`.none` / `.hair`) into `GuardState` (`.idle` / `.pulling`) using `pullHoldTime`, `zoneExitGrace`, and `pullAlertRepeatInterval`; emits `onPullAlert`, `onPullEnded`, and `onStateChange`.
- `Sources/HairGuard/DetectionSettings.swift` — `Sensitivity` enum (`.low` / `.medium` / `.high`) and `DetectionSettings.preset(_:)` thresholds.

### Alerts & Local Storage
- `Sources/HairGuard/AlertManager.swift` — Fires sound (`Sosumi`), screen-edge flash (`OverlayController`), and `UNUserNotificationCenter` alert with rate limiting.
- `Sources/HairGuard/OverlayController.swift` — Click-through borderless `NSWindow` at `.statusBar` level that flashes a red border around the main screen.
- `Sources/HairGuard/EventLogger.swift` — `ObservableObject` singleton storing pull episodes in `~/Library/Application Support/HairGuard/events.jsonl`.
- `Sources/HairGuard/PullScreenshotService.swift` — `ObservableObject` singleton that composites the raw camera frame with `OverlayCanvasView` via `ImageRenderer` once per pull episode, saves PNGs under `~/Library/Application Support/HairGuard/Screenshots/`, and auto-prunes files older than 14 days.

### UI
- `Sources/HairGuard/MainWindowView.swift` — Photo Booth–style dark window with 3 tabs (`实时画面` / `统计` / `截图`), center monitoring toggle button, and bottom-right `SettingsPopoverView`.
- `Sources/HairGuard/MenuBarContentView.swift` — Menu bar dropdown (start/pause, sensitivity picker, auto-save screenshots toggle, open window, quit).
- `Sources/HairGuard/CameraView.swift` & `CameraPreviewLayerView.swift` — Live `AVCaptureVideoPreviewLayer` host + `OverlayCanvasView` overlay.
- `Sources/HairGuard/OverlayCanvasView.swift` — Renders hair mask overlay, hand skeleton, fingertips, and wrist markers (shared by live preview and saved screenshots).
- `Sources/HairGuard/StatsView.swift` — Today's pull count/duration and 14-day trend chart observing `EventLogger.shared`.
- `Sources/HairGuard/ScreenshotsView.swift` — Day-grouped thumbnail grid with downsampled `ImageIO` `ThumbnailCache`, hover/context delete, "选择" batch mode, and mouse drag marquee selection (`Shift` add, `⌘` toggle).

### Resources
- `Resources/HairSegmenter.mlpackage` — CoreML hair segmentation model (compiled to `.mlmodelc` by `build.sh`; `PoseAnalyzer` also falls back to runtime compilation from `Resources/` during `swift run`).
- `Resources/Info.plist`, `Resources/AppIcon.icns`, `Resources/AppIcon.svg`.

## Key Architecture Invariants (Do Not Break)

1. **Thread Safety in `CameraController`**:
   - Frame processing, `PoseAnalyzer`, and `DetectionStateMachine` run on serial `processingQueue`.
   - Main-thread flags needed in `captureOutput` (`isPreviewActiveOnProcessingQueue`, `autoSaveScreenshotsOnProcessingQueue`) are mirrored onto `processingQueue` to avoid data races and avoid waking the main thread in background mode. Follow this same pattern for any new per-frame flags.
2. **Low-CPU Background Monitoring**:
   - `AVCaptureVideoDataOutput` is attached only while monitoring is on; preview uses `AVCaptureVideoPreviewLayer` directly.
   - Hardware sensor FPS switches between 30 FPS (preview open) and 6 FPS (background); analysis throttles between 6 FPS (active/hand recently seen) and 2.5 FPS (idle).
   - Background mode uses **Hand-First** inference: CoreML segmentation is skipped when no hand is found, and the 64 KB `HairMask` is only copied if a fingertip hits hair (otherwise sampled directly from the locked `CVPixelBuffer`).
   - Keep native uncompressed pixel formats (`420v` etc.) and CoreML `.cpuAndNeuralEngine` to avoid extra YUV→BGRA conversions and GPU wakeups.
3. **Coordinate Systems**:
   - Vision keypoints use normalized bottom-left origin (`y` up); `HairMask` / `CVPixelBuffer` use top-left row-major order (`y` down).
   - Camera preview is intentionally **unmirrored** so overlays and screenshots align with detection coordinates.
4. **Optimistic In-Memory Updates + Async Disk I/O**:
   - Both `EventLogger` and `PullScreenshotService` update `@Published` arrays immediately on the main thread and perform file writes/deletes asynchronously on their private `ioQueue`.

## Conventions

- **Language**: All user-facing UI strings are in Simplified Chinese; code identifiers and comments are in English.
- **Settings**: Persist in `AppState` via `UserDefaults.standard` (`hairguard.<key>`), and expose in both `SettingsPopoverView` (`MainWindowView.swift`) and `MenuBarContentView.swift`.
- **Keep It Minimal**: Prefer standard Apple frameworks and small, focused Swift files over adding abstractions or external packages.
