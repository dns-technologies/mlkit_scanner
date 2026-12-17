## Unreleased

See [Migration from the controller API](README.md#migration-from-the-controller-api) for migration from 0.6.0.

- Add per-scanner `fps` (30 by default) and `resolution` (1280×720 by default) for preview and recognition. Set `previewEnabled: false` to scan with overlays and focus on a black background.
- Stop the camera when both preview and recognition are disabled. Retain scanner resources until capture release.
- Keep camera selection per capture. Set `allowLensSwitching` to `false` to pin the main lens of a camera group on Android and iOS. Individual lenses stay fixed.
- Expose frame rate targets per camera and lens through `Camera.fpsRanges` and `Camera.supportedFpsFor(resolution)`. The example updates its FPS controls when the camera, lens or resolution changes.
- Expose torch, point focus and zoom capabilities on `Camera`. Without point focus, the scanner disables focus gestures and animations. Enabling an unavailable torch returns `FlashUnsupported` while scanning continues.
- Add `onSettingsStart` and `onSettingsResult` for initial capture and later settings changes. Independent controls continue after a rejection. Each `CameraSettingFailure` carries the requested and accepted values.
- Add `BarcodeScanner.maskBuilder`, `BarcodeScanner.visorBuilder` and `BarcodeScanner.focusBuilder` to customize the dimming mask, recognition guide and focus feedback independently. Return `const SizedBox.shrink()` to hide a layer while preserving recognition and focus gestures.
- Custom focus widgets receive the focus point, requested mode and gesture sequence number. Only the default `ScannerFocus` widget runs the pulse and lock animations.
- Add `BarcodeScanner.selectBarcode` to choose one of the decoded barcodes in a frame. The default delivers the first match to `onScan`.
- Expose normalized `Barcode.boundingBox` when ML Kit provides bounds on Android and iOS.
- **Breaking:** Reserve `onError` for critical scanner failures. Handle rejected or adjusted controls in `onSettingsResult`. Application callback and preview retention errors go to Flutter.
- **Breaking:** Remove `BarcodeScanner.onChangeFlashState`. Use `flashEnabled` to control the torch on Android and iOS.
- **Breaking:** Make `BarcodeScanner` declarative with `zoomRatio`, `flashEnabled`, `cropRect`, `camera`, `cameraPaused`, `scanning` and `scanDelay`. Update properties through Flutter state instead of controller commands.
- **Breaking:** Remove the public `BarcodeScannerController`, `BarcodeScannerInitializeCallback`, `initialArguments`, `ScannerParameters`, `AndroidScannerParameters`, `IosScannerParameters`, `onScannerInitialized` and `onCameraInitializeError`. Pass settings directly to the widget and receive critical failures through `onError(Object)`.
- **Breaking:** Replace normalized linear zoom (`setZoom`, range 0–1) with absolute `zoomRatio` (`1.0` is the default magnification). Supported ratios depend on the selected camera.
- **Breaking:** Apply `scanDelay` in milliseconds after successful recognition on both platforms; attempts without a barcode use a fixed 1-second cooldown. Remove the initial scan delay and frame-count-based sampling.
- **Breaking:** Require Flutter 3.29, Dart 3.7 and iOS 12.0 or newer.
- **Breaking:** `BarcodeScanner.camera` is required. Replace `IosCamera`, `IosCameraPosition` and `IosCameraType` with `Camera`, `CameraPosition` and `CameraType`. On Android and iOS, `MLKitUtils.getAvailableCameras()` lists standalone and logical cameras. Select individual lenses through `camera.lenses`.
- Add `BarcodeScanner.barcodeFormats` to select formats per widget on Android and iOS. The default enables all formats.
- Replace the Android CameraView backend with CameraX 1.4.2.
- Replace per-widget native Platform Views with one shared Flutter camera texture per engine; render crop and animated focus overlays in Flutter, including reduced-motion support.
- Unify focus-overlay dimensions, easing and timing on Android and iOS; retain immediate feedback when animations are disabled.
- Retain independent settings for each scanner and apply the latest desired state after pending operations. Batch changed zoom, flash and crop settings into one native call.
- Keep recognition disabled by default (`scanning: false`). Set `cropRect` to `null` to restore the full preview.
- **Breaking:** Replace `CropRect` scales and center offsets with fractional edge insets. Use `CropRect.all`, `CropRect.symmetric`, `CropRect.only` or `CropRect.fromLTRB`. See the [migration guide](README.md#migration-from-the-controller-api) for conversion formulas.
- Add `CameraException` with descriptive messages and native stack traces. Deliver initialization, capture and control errors outside build, suppress stale errors after disposal, and use a new `ValueKey` for explicit retries in the example.
- **Breaking:** Pass the required `code` argument when constructing a `ScannerException` subtype directly. `ScannerException.fromPlatformException` forwards the original platform code.
- Map all native failures to `ScannerException` subtypes on Android and iOS, including methods returning values. Preserve unknown codes in `UnknownScannerException`, expose diagnostics through `message` and `stacktrace` without a separate native cause API, and retain known iOS error categories during camera controls and startup.
- Validate settings independently and keep the last accepted value for each invalid field.
- Keep the camera session alive beneath dropdowns and dialogs while suspending recognition; transfer ownership when a modal contains another scanner.
- Add `MLKitUtils.cameraShutdownDelay` (300 ms by default) for disposing scanner resources after capture release. A new capture cancels shutdown. Backgrounding the app stops camera work immediately.
- Keep a new paused scanner idle until resume, even when it replaces a scanner with a live camera.
- Freeze the last visible frame on `cameraPaused` and stop both streaming and recognition. Retain scanner resources throughout the pause and apply the latest settings on resume.
- Keep the last painted frame visible during manual pause and camera or resolution changes. Wait for pending copies before replacing or disposing of camera outputs.
- Discard stale snapshots when a scanner takes ownership again and wait for a fresh frame before showing the preview.
- Fix capture, release and pause/resume races, including cancelled captures waiting for hardware shutdown; reject late scan and torch events from previous owners.
- Fix excessive portrait preview magnification on Android and align crop and focus coordinates with the visible preview, including rotation and front-camera mirroring.
- Preserve Android camera permission requests across Activity recreation and complete pending requests on final detach.
- Reuse Android frame-conversion buffers, skip conversion while analysis is paused or throttled, and defer analyzer cleanup until in-flight recognition finishes without blocking disposal.

## 0.6.0

[fix]

- Update Google ML Kit dependencies to support 16KB page alignment

## 0.5.4

[feature]

- Availability use Scanner with global key.
- Gradle 8 migration

## 0.5.3

[fix]

- Fix iOS scan throttling.

## 0.5.2

[fix]

- Fix Android camera pauses after reinitialization.

## 0.5.1

[fix]

- Update dependency versions.

## 0.5.0

[feature]

- Add scanned barcode info.
- Add ability to initialize the scanner with parameters (zoom, cropRect and camera (Ios)).

[fix]

- Fix lock animation when layout changing.
- Fix cropRect initialization.

## 0.4.0

[feature]

- Add the ability to get available cameras on iOS and choice which one to use.

## 0.3.6

[fix]

- Improve camera selection on devices with multiple cameras (iOS).
- Make controller in initialization callback non-nullable.

## 0.3.5

[fix]

- Fix auto resume camera after manually pause (Android).
- Fix lateinit property center has not been initialized at CenterFocusView.lockMovementAnimation (Android).

## 0.3.4

[fix]

- Fix unit tests
- Migration to using targetPlatform instead of Platform.is
- Fix issues with NativeView disappearing on rebuild or hotreload

## 0.3.3

[fix]

- Fix "smart cast to 'String' is impossible, because 'it.message' is a property that has open or custom getter" in MISingleBarcodeAnalyzer.kt
- Fix camera focus on ios
- Fix example xcode asked to sign scanner assets for each build problem

## 0.3.2

[fix]

- Added null check in tryAnalyzeInputImage

## 0.3.1

[fix]

- Now center of the camera focus view depends on offsets

## 0.3.0

* support Flutter 3.0

## 0.2.0

* Migrate from AndroidView to PlatformViewLink

New Features

* resize CameraPreview widget at runtime
* change crop area at runtime

## 0.1.0

* Initial Release
* MLkit Barcode Scanning Vision API.
