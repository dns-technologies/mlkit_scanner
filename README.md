# MLKit Scanner

A Flutter barcode scanner for Android and iOS, using Google ML Kit with CameraX
on Android and AVFoundation on iOS. Scanner widgets share one camera texture per
Flutter engine and retain independent settings.

This package exposes barcode recognition. It does not expose text, face or object
recognition, or support web and desktop platforms.

## Features

- Camera preview with Flutter crop and focus overlays.
- Barcode recognition within a configurable area.
- Declarative zoom, torch, pause and recognition controls.
- Tap to focus and long press to lock focus.
- Per-scanner camera selection on Android and iOS.

## Installation

Requires Flutter 3.29 / Dart 3.7 or newer. Add `mlkit_scanner` to your
`pubspec.yaml` dependencies.

For migration from 0.6.0, see [Migration from the controller API](#migration-from-the-controller-api).

### iOS

Requires iOS 12.0 or newer. Add a camera usage description to
`ios/Runner/Info.plist`:

```xml
<key>NSCameraUsageDescription</key>
<string>Scan barcodes with the camera.</string>
```

Set your application's iOS deployment target to at least 12.0 as well.
The scanner requests camera permission when it starts. If permission was denied,
the user must grant it in system settings before retrying.

### Android

Set the minimum Android SDK version to 21 or higher in
`android/app/build.gradle`:

```groovy
minSdkVersion 21
```

The plugin compiles against Android SDK 34 and targets Java 17. Use a compatible
Android build toolchain. Its manifest declares the camera permission, and the
plugin requests runtime permission when capture starts.

## Declarative usage

Keep desired settings in your Flutter state and pass them to `BarcodeScanner`.
Both `camera` and `onScan` are required. Rebuilding the same widget updates
its configuration.

This example lets the user choose a camera, starts recognition with
`scanning: true` and offers a retry if the scanner fails.

```dart
import 'package:flutter/material.dart';
import 'package:mlkit_scanner/mlkit_scanner.dart';

/// Starts the scanner sample.
void main() => runApp(MaterialApp(home: CameraPicker()));

/// Lists selectable cameras before opening the scanner.
class CameraPicker extends StatelessWidget {
  CameraPicker({super.key});

  final _cameras = MLKitUtils.getAvailableCameras();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: FutureBuilder<List<Camera>>(
        future: _cameras,
        builder: (context, snapshot) {
          if (snapshot.hasError) return Text('${snapshot.error}');
          final cameras = snapshot.data;
          if (cameras == null) return const CircularProgressIndicator();
          if (cameras.isEmpty) return const Text('No camera available');
          return ListView(
            children: [
              for (final camera in cameras)
                ListTile(
                  title: Text('${camera.position.name} · ${camera.id}'),
                  subtitle: Text(camera.isLogical ? 'Camera group' : 'Standalone camera'),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ScannerPage(camera: camera),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
}

/// Demonstrates desired-state scanner controls.
class ScannerPage extends StatefulWidget {
  /// Creates the sample page.
  const ScannerPage({required this.camera, super.key});

  /// Camera selected for scanning.
  final Camera camera;

  /// Owns desired settings and the most recent result.
  @override
  State<ScannerPage> createState() => _ScannerPageState();
}

/// Retains scanner settings across ordinary rebuilds.
class _ScannerPageState extends State<ScannerPage> {
  /// Whether preview and recognition are paused.
  bool _paused = false;

  /// Whether the user requests barcode recognition.
  bool _scanning = true;

  /// Latest recognized barcode text.
  String _value = 'Scan a barcode';

  /// Original error, including structured camera failures.
  Object? _error;

  /// Number of explicit retries, used to replace only the scanner after an error.
  int _retryCount = 0;

  /// Receives errors outside build, so updating UI state is safe.
  void _onError(Object error) => setState(() => _error = error);

  /// Recreates this scanner without replacing the surrounding page.
  void _retry() => setState(() {
        _error = null;
        _retryCount++;
      });

  /// Builds the preview and state-driven controls.
  @override
  Widget build(BuildContext context) {
    final error = _error;
    final message = error is ScannerException
        ? error.message ?? 'Scanner failed'
        : error?.toString();
    return Scaffold(
      appBar: AppBar(title: const Text('Barcode scanner')),
      body: Column(
        children: [
          SizedBox(
            height: 240,
            child: BarcodeScanner(
              key: ValueKey(_retryCount),
              camera: widget.camera,
              zoomRatio: 1,
              flashEnabled: false,
              cropRect: const CropRect.symmetric(horizontal: .1, vertical: .25),
              cameraPaused: _paused,
              scanning: _scanning,
              scanDelay: 100,
              onScan: (barcode) => setState(() => _value = barcode.rawValue),
              onError: _onError,
            ),
          ),
          Text(_value),
          if (message != null) ...[
            Text(message),
            TextButton(onPressed: _retry, child: const Text('Retry scanner')),
          ],
          TextButton(
            onPressed: () => setState(() => _paused = !_paused),
            child: Text(_paused ? 'Resume camera' : 'Pause camera'),
          ),
          TextButton(
            onPressed: () => setState(() => _scanning = !_scanning),
            child: Text(_scanning ? 'Stop scanning' : 'Start scanning'),
          ),
        ],
      ),
    );
  }
}
```

Give the preview bounded dimensions, for example with `SizedBox` or `Expanded`
inside a bounded `Column`. Customize the three visual layers independently with
`maskBuilder`, `visorBuilder` and `focusBuilder`.

### Settings and defaults

| Property | Default | Behavior |
| --- | --- | --- |
| `zoomRatio` | `1.0` | Absolute magnification; supported ratios depend on the camera. |
| `flashEnabled` | `false` | Desired torch state. |
| `cropRect` | `null` | Full visible preview; passing `null` again resets the crop. |
| `maskBuilder` | `ScannerMask.new` | Dims the preview outside the recognition area. |
| `visorBuilder` | `ScannerVisor.new` | Green corners while scanning, grey otherwise. |
| `focusBuilder` | `ScannerFocus.new` | Focus pulse and lock indicator. |
| `camera` | Required | Standalone camera, logical camera or individual lens selected by the app. |
| `allowLensSwitching` | `true` | Let a camera group choose the active lens. Set to `false` to use its main lens. |
| `fps` | `30` | Target camera frames per second. Must be a positive integer. |
| `resolution` | `CameraResolution.hd` | Target sensor dimensions for analysis and preview. |
| `previewEnabled` | `true` | Set to `false` for a black background with the scanner overlay and focus gestures. |
| `cameraPaused` | `false` | Freezes the last visible frame and stops streaming and recognition. Keeps scanner resources until capture release. |
| `scanning` | `false` | Enables barcode recognition when the scanner can capture. |
| `barcodeFormats` | `const {}` | Set of formats to recognize. An empty set enables all supported formats. |
| `selectBarcode` | `(barcodes) => barcodes.first` | Chooses one barcode per frame. |
| `scanDelay` | `0` | Milliseconds of cooldown after a successful recognition. |
| `onSettingsStart` | `null` | Called when the scanner starts applying settings. |
| `onSettingsResult` | `null` | Receives an immutable list of adjustments and rejections. An empty list means success. |
| `onError` | `null` | Handles critical failures such as denied camera access or a lost session. |
| `key` | `null` | Change the key to start a new scanner with the current settings. |

Each scanner can request its own camera settings. For example, to scan with
lower frame rate and no live preview, use

```dart
BarcodeScanner(
  camera: camera,
  scanning: true,
  fps: 15,
  resolution: const CameraResolution.custom(width: 960, height: 540),
  previewEnabled: false,
  onScan: onScan,
)
```

Choose `CameraResolution.sd` (640×480), `.hd` (1280×720), `.fullHd` (1920×1080)
or supply positive pixel dimensions before display rotation. The camera chooses
supported sizes and the closest available frame rate or range. Android may
negotiate different actual sizes for preview and analysis. The camera frame
rate is independent of ML Kit processing time and `scanDelay`.

Changing only `fps` keeps the current preview texture and recognition subscription.
Some devices may briefly interrupt frame delivery when switching capture formats.
Switching cameras or changing `resolution` reconfigures the camera outputs.
A visible scanner keeps its last painted frame until the replacement stream
delivers its first frame.

With `previewEnabled: false`, the native camera stops sending preview frames
to Flutter and discards the last preview frame. When you enable preview again,
the background stays black until a fresh frame is available. Recognition and
focus still use `cropRect` while `scanning` is true.

When both `previewEnabled` and `scanning` are false, the scanner waits to open
the camera or stops an existing stream. The current owner retains the scanner
and analyzer beyond `cameraShutdownDelay`. Focus gestures are disabled until
either option is enabled again. The camera then resumes with the latest
settings. Releasing the capture starts the normal shutdown timer.

A valid `zoomRatio` is finite, positive and within the selected camera's
`minZoomRatio` and `maxZoomRatio`. The native camera also checks its current limits.

`scanDelay` must be an integer from `0` to `2147483647`. Crop insets must be finite
and leave a positive width and height. Invalid fields keep their last accepted
value or use a safe initial value. Independent changes can still take effect.

A scanner displays its preview without recognizing barcodes until `scanning` is
`true`. Set `scanning: false` to stop recognition while keeping the preview active.
Set `cameraPaused: true` to freeze the preview and stop the camera stream.
When streaming resumes, the scanner reuses compatible camera settings and
applies any changes. The device still needs time to reopen and deliver
a fresh frame. Recognition
requires both `scanning: true` and `cameraPaused: false`.
`scanDelay: 0` removes the successful-result cooldown. After an attempt without
a barcode, both platforms schedule the next attempt **1000 ms after completion**.
On Android, a scene change can trigger one extra attempt after at least 150 ms.
If that attempt finds no barcode, the original deadline stays in place.
Starting or resuming recognition, including after a camera handoff, discards the
previous cooldown. The first available frame can be analyzed as soon as any
in-flight analysis finishes. Analysis duration and frame availability also affect
the interval between results, so `scanDelay` is not a fixed scan rate. Changing
`scanDelay` during an active scan affects future successful-result cooldowns.

FPS, zoom, flash and crop changes from the same widget update share a native
`updateCameraSettings` call containing only changed fields. The scanner tries
each independent control and collects the results before notifying the app.

On Android, if the device closes and reopens during a capture, recognition
waits for the last confirmed zoom and torch settings and a focus reset.
If restoration fails, the scanner releases the capture and reports the error
through `onError`.

### Camera selection

Call `await MLKitUtils.getAvailableCameras()` before building the scanner.
The list contains standalone cameras and logical camera groups. Each group's
physical lenses appear only in `camera.lenses`. Pass the camera itself or
one of its lenses to `BarcodeScanner(camera: ...)`. If the list is empty,
show a camera unavailable message.

To restore a saved selection, match both `id` and `isLogical`. A group and a
physical lens can share an ID. If the saved camera is missing, ask the user
to choose another one.

```dart
Future<Camera?> restoreCamera(String id, bool isLogical) async {
  final cameras = await MLKitUtils.getAvailableCameras();
  final choices = cameras.expand((camera) => [camera, ...camera.lenses]);
  return choices.where((c) => c.id == id && c.isLogical == isLogical).firstOrNull;
}
```

Each scanner keeps its own selection. An individual lens stays fixed. A group
can switch lenses automatically unless `allowLensSwitching` is false. In that case
the scanner opens `camera.mainLens`. On Android the main lens is estimated by
comparing fields of view, with a stable ID order when optical data is missing.

Check `hasTorch`, `supportsPointFocus`, `minZoomRatio` and `maxZoomRatio`
on the selected camera or the pinned lens. The [example](example/lib/main.dart)
opens the first rear camera with `isLogical == true`, falling back to the first
standalone rear camera. The picker shows the lenses of each group separately.
If there are no rear cameras, it waits for a manual selection.

Use `camera.fpsRanges` to inspect the available intervals or
`camera.supportedFpsFor(CameraResolution.hd)` to list frame rate targets
for a specific resolution.
An empty list means the device did not report any targets. On Android each
target is the upper bound of a supported exposure range. Lenses controlled
through a logical camera share its frame rate settings. On iOS the list
includes integer targets for the closest available frame sizes.
Actual frame rates can vary with the hardware and lighting.

When `supportsPointFocus` is false, the scanner disables focus gestures and
animations. Taps and long presses do not trigger `onError`.

Show the flash control only when the active camera or lens has `hasTorch: true`.
Requesting `flashEnabled: true` on a camera without a torch returns
`FlashUnsupported` with `actual == false` in `onSettingsResult`. Recognition continues.

A black cover hides missing, starting or stopped camera output until the
native stream is live. A live shared texture appears immediately during capture
handoff, without waiting for settings or recognition; zoom changes may be visible.

### Recognition area and focus

`CropRect` uses the same edge order as Flutter's `EdgeInsets`. Left and right
insets are fractions of the visible preview width. Top and bottom insets are
fractions of its height. Each inset defaults to zero.

| Crop | Recognition area |
| --- | --- |
| `const CropRect()` or `null` | Full preview |
| `const CropRect.all(.15)` | Centered 70% of the width and height |
| `const CropRect.symmetric(horizontal: .1, vertical: .25)` | Centered 80% of the width and 50% of the height |
| `const CropRect.only(bottom: .5)` | Top half |
| `const CropRect.fromLTRB(.2, .25, 0, .25)` | Rightmost 80% of the width and middle 50% of the height |

Each pair of opposite insets must add up to less than `1`. Negative insets
extend the area beyond the preview. Recognition uses the visible intersection.
An empty intersection produces no result.

The three builders have defaults and reject `null`. Return `const SizedBox.shrink()`
from any builder to hide its layer. Recognition and focus gestures stay active.

```dart
BarcodeScanner(
  camera: camera,
  scanning: true,
  onScan: (barcode) => debugPrint(barcode.rawValue),
  maskBuilder: (_) => const SizedBox.shrink(),
  visorBuilder: (_) => const SizedBox.shrink(),
  focusBuilder: (_) => const SizedBox.shrink(),
)
```

`maskBuilder` fills the preview behind the visor and focus indicators. It
receives the visible recognition rectangle in logical pixels relative to the
preview's top-left corner, or `Rect.zero` if the crop is fully outside the
preview. To change the dimming color or opacity, reuse `ScannerMask`.

```dart
BarcodeScanner(
  camera: camera,
  scanning: true,
  onScan: (barcode) => debugPrint(barcode.rawValue),
  cropRect: const CropRect.symmetric(horizontal: .1, vertical: .25),
  maskBuilder: (area) => ScannerMask(area, color: Colors.black54),
)
```

Custom masks only affect appearance. The scanner still uses `cropRect` for
recognition, visor placement and focus.

The widget returned by `visorBuilder` fills the visible part of the recognition
area. For example, `Center` places a crosshair at the center of the opening even
when the crop is offset.

```dart
BarcodeScanner(
  camera: camera,
  scanning: true,
  onScan: (barcode) => debugPrint(barcode.rawValue),
  cropRect: const CropRect.only(left: .2, top: .25, bottom: .25),
  visorBuilder: (scanning) => Center(
    child: Icon(Icons.add, color: scanning ? Colors.green : Colors.grey),
  ),
)
```

To keep the default corners alongside a custom guide, include
`ScannerVisor(scanning)` in a `Stack`. The scanner skips the builder when the
opening is empty and ignores pointer events on the guide so focus gestures still
work. The guide can paint beyond its bounds. Wrap it in `ClipRect` for strict clipping.

The preview uses centered `BoxFit.cover`, including rotation and front-camera
mirroring. Tap anywhere on the scanner to request continuous autofocus at the
**crop center**, or long press to request locked focus there. The touch position
does not select the focus point. Focus depends on camera capabilities and is
available only to the current camera owner while the camera is running.

The default `ScannerFocus` widget pulses a circle at the focus point. A long
press also reveals a lock that moves to the upper-left corner over 800 ms.
Tapping restores autofocus and fades out the lock. With reduced motion enabled,
the lock appears or disappears immediately.

A custom `focusBuilder` controls its own layout, lifetime of indicators and
animations. Its widget fills the preview above the visor, ignores pointer events
and stays mounted while focus gestures are available. For example, this label
stays at the bottom of the preview without a lock icon or animation.

```dart
BarcodeScanner(
  camera: camera,
  scanning: true,
  onScan: (barcode) => debugPrint(barcode.rawValue),
  focusBuilder: (focus) => Align(
    alignment: Alignment.bottomCenter,
    child: Text(
      focus.locked ? 'Focus locked' : 'Autofocus',
      style: const TextStyle(color: Colors.white),
    ),
  ),
)
```

`ScannerFocusDetails.locked` reflects the last requested focus mode. Use
`center` to position an indicator beside the focus point in logical pixels
relative to the preview's top-left corner. To restart a custom animation on
every gesture, watch `requestId` in `didUpdateWidget`. It starts at zero and
increments even for repeated gestures. It resets when focus becomes unavailable.

### Barcode results

`onScan` receives one selected `Barcode` with `rawValue` (a non-null string),
nullable `displayValue`, `format`, `valueType` and nullable `boundingBox`.
Results without a raw value are skipped.
The same barcode can be delivered repeatedly. Set `scanning: false` after accepting
a result or deduplicate values in your application.

Supported formats are Code 128, Code 39, Code 93, Codabar, Data Matrix, EAN-13,
EAN-8, ITF, QR Code, UPC-A, UPC-E, PDF417 and Aztec. Each widget retains its own
`barcodeFormats` when the camera switches between scanners. To recognize only
QR codes and EAN-13, use the following widget.

```dart
BarcodeScanner(
  camera: camera,
  scanning: true,
  barcodeFormats: const {BarcodeFormat.qrCode, BarcodeFormat.ean13},
  onScan: (barcode) => debugPrint(barcode.rawValue),
)
```

Rebuild with an empty set to restore all formats. `BarcodeFormat.unknown` and
`BarcodeValueType.unknown` represent unrecognized native classification codes.
Including `BarcodeFormat.unknown` in the filter returns `InvalidBarcodeFormats` in `onSettingsResult`.

### Choosing between nearby barcodes

`selectBarcode` receives a nonempty, read-only `List<Barcode>` of all decoded
matches in one frame after `barcodeFormats` filtering. The order comes from
ML Kit and can change between frames. The selector must return one `Barcode`
for `onScan`, even when the list contains a single match. If omitted, it
returns the first barcode.

For example, prefer a Code 128 inventory label matching a pattern, fall back
to EAN-13, then use the first barcode if neither matches.

```dart
final inventory = RegExp(r'^SKU-[0-9]{6}$');

BarcodeScanner(
  camera: camera,
  scanning: true,
  barcodeFormats: const {BarcodeFormat.code128, BarcodeFormat.ean13},
  selectBarcode: (codes) {
    for (final code in codes) {
      if (code.format == BarcodeFormat.code128 && inventory.hasMatch(code.rawValue)) {
        return code;
      }
    }
    return codes.firstWhere((code) => code.format == BarcodeFormat.ean13, orElse: () => codes.first);
  },
  onScan: (code) => debugPrint(code.rawValue),
)
```

For aiming, `boundingBox` is a `Rect?` relative to the upright image analyzed
by ML Kit, after cropping. The top left is `(0, 0)` and the bottom right is
`(1, 1)`. Bounds may extend past the edges. To select the barcode nearest the
center, pass the following function as `selectBarcode`. It returns the first
barcode when no candidate has bounds.

```dart
Barcode nearestToCenter(List<Barcode> codes) {
  var nearest = codes.first;
  var distance = double.infinity;
  for (final code in codes) {
    final center = code.boundingBox?.center;
    if (center == null) continue;
    final d = (center - const Offset(0.5, 0.5)).distanceSquared;
    if (d < distance) {
      distance = d;
      nearest = code;
    }
  }
  return nearest;
}
```

### Applying settings

Use the optional `onSettingsStart` and `onSettingsResult` callbacks to show
progress during capture and subsequent updates. Both run outside build.
Changes that arrive before the current batch finishes share one pair of
callbacks. The result reflects the latest request. Focus gestures, preview
resizes and unchanged rebuilds do not start a batch.

```dart
BarcodeScanner(
  camera: camera,
  zoomRatio: _zoom,
  flashEnabled: _flash,
  onScan: _onScan,
  onSettingsStart: () => setState(() => _loading = true),
  onSettingsResult: (failures) => setState(() {
    _loading = false;
    for (final failure in failures) {
      switch (failure) {
        case FlashUnsupported(:final actual) || FlashRejected(:final actual):
          _flash = actual;
        case ZoomOutOfRange(:final actual) || ZoomRejected(:final actual):
          _zoom = actual;
        default:
          break;
      }
    }
  }),
  onError: _onError,
)
```

An empty result means all requested changes succeeded. Each rejected or adjusted
field has a `CameraSettingFailure<T>` with `requested`, `actual` and optional
device diagnostics in `message`. Use `actual` to restore just that control.
Rebuilding with the accepted values does not send the same commands again.

| Result | Type of `requested` and `actual` |
| --- | --- |
| `FlashUnsupported`, `FlashRejected` | `bool` |
| `ZoomOutOfRange`, `ZoomRejected` | `double` |
| `FpsUnsupported` | `int` (target rate) |
| `ResolutionUnsupported` | `CameraResolution` (sensor dimensions) |
| `InvalidCropRect` | `CropRect` |
| `InvalidScanDelay` | `int` (milliseconds) |
| `InvalidBarcodeFormats` | `Set<BarcodeFormat>` |

If ownership changes or a critical failure prevents confirmation, the pending
batch ends with `SettingsInterrupted`. Clear the loading indicator and leave
the controls alone. Disposed widgets receive no further callbacks. Settings
that require a stopped camera to resume are applied when it next captures.

### Error handling

`onError` receives critical failures such as denied permissions, failed camera
startup, loss of a session or an operation that leaves the camera state unknown.
Recoverable settings failures go exclusively to `onSettingsResult`.
Errors in application callbacks such as `selectBarcode` and failures to retain
a preview image use Flutter's error handler.

The platform channel maps native exceptions to `ScannerException`, which
extends `PlatformException`. The table includes low-level control exceptions.
The widget handles recoverable control failures before they reach `onError`.

| Native code | Dart exception | Meaning |
| --- | --- | --- |
| `1` | `CameraInitializationException` | Camera initialization failed. |
| `2` | `CameraPermissionException` | Camera permission denied. |
| `3` | `CameraNotInitializedException` | Camera is not initialized. |
| `4` | `FlashUnavailableException` | Camera has no usable flash. |
| `5` | `InvalidArgumentsException` | Missing or invalid native arguments. |
| `6` | `ZoomUnavailableException` | Camera does not support zoom. |
| `7` or unrecognized | `UnknownScannerException` | Unexpected native failure. |
| `8` | `CameraSessionDisposedException` | Camera session was disposed. |
| `9` | `CameraException` | Camera operation failed. |
| `10` | `FocusUnavailableException` | Point focus is unavailable. |

Match exception types instead of messages. `UnknownScannerException` retains the
original code, including codes introduced by a newer native implementation.
All types expose `message` and the native `stacktrace` directly. Camera messages
include the failed operation and the underlying SDK description when available.
Native class names and camera-state codes are not exposed as separate fields.
On iOS, the stack records where the failure was captured or reported.
Without `onError`, errors are reported through `FlutterError.reportError`.
Asynchronous disposal failures also use Flutter's error handler.
If cleanup also fails after a startup error, the scanner reports the startup
error to the caller and logs the cleanup failure separately.

Recognition attempts that find no barcode and native per-frame recognition errors
do not invoke `onError`; they use the unsuccessful-attempt cooldown.

Error callbacks run outside build and may safely call `setState`. Disposed
scanners ignore late errors. To retry, pass `key: ValueKey(_retryCount)` and
increment the counter when the user requests a retry. Flutter replaces the
scanner and clears its saved preview. Keep the key stable or omit it for
ordinary settings changes so the current capture can apply just the changes.

To retry a rejected control, restore its accepted value and request a new
value on a later update. A transient session failure can be retried on the
next camera capture.

### Migration from the controller API

Replace `initialArguments` and controller commands with widget properties backed
by application state. `BarcodeScannerController` is internal and is no longer
exported or exposed by `BarcodeScanner`. Use `setState` or your existing state
management solution to change settings.

When upgrading from 0.6.0 to 0.7.0, replace the previous API as follows:

| Previous API in 0.6.0 | Replacement in 0.7.0 |
| --- | --- |
| `initialArguments: AndroidScannerParameters(...)` | Pass `zoomRatio` and `cropRect` directly. |
| `initialArguments: IosScannerParameters(...)` | Pass `zoomRatio`, `cropRect` and `camera` directly. |
| `ScannerParameters.cropRect` / `setCropArea(rect)` | Pass fractional edge insets to `cropRect`. Use `null` for the full visible preview. |
| `AndroidScannerParameters.zoom`, `IosScannerParameters.zoom` / `setZoom(value)` | `zoomRatio: ratio`; convert the zoom scale as described below. |
| `IosScannerParameters.camera` / `setIosCamera(position: ..., type: ...)` | Pass the selected `Camera` to the required `BarcodeScanner.camera` parameter. |
| `toggleFlash()` | Toggle your boolean state and pass `flashEnabled: enabled`. |
| `onChangeFlashState` | Remove the callback. The scanner no longer reports observed torch state. |
| `pauseCamera()` / `resumeCamera()` | Set `cameraPaused` to `true` / `false`. |
| `startScan(delay)` | Set `scanning: true` and `scanDelay: delay`. |
| `cancelScan()` | Set `scanning: false`. |
| `setDelay(milliseconds)` | Update `scanDelay`. |
| `onScannerInitialized(controller)` | Remove it; provide desired settings from the first build. |
| `onCameraInitializeError` | Use `onError: (Object error) { ... }`. |

To preserve an existing crop, convert its scale and center offsets to insets.
Use zero for any omitted offset and one for any omitted scale.

```dart
final crop = CropRect.only(
  left: (1 - scaleWidth + offsetX) / 2,
  top: (1 - scaleHeight + offsetY) / 2,
  right: (1 - scaleWidth - offsetX) / 2,
  bottom: (1 - scaleHeight - offsetY) / 2,
);
```

The public `BarcodeScannerController`, `BarcodeScannerInitializeCallback`,
`ScannerParameters`, `AndroidScannerParameters` and `IosScannerParameters` are
removed. The `CameraInitilizeError` typedef from `widgets/camera_preview.dart` is
also removed. Remove imports of the deleted parameter files and use
`package:mlkit_scanner/mlkit_scanner.dart` for the public scanner API.

Use [the settings callbacks](#applying-settings) to track the initial capture
and later updates. Updates made while an operation is pending are coalesced, so
intermediate values may never reach the hardware. Recognition remains disabled
until you request it with `scanning: true`.

The old `setZoom(value)` and initialization `zoom` used normalized values from `0`
to `1`. `zoomRatio` now expresses absolute magnification. Do not copy normalized
values directly: `0` is invalid, and `0.5` requests a ratio of `0.5`, not halfway
through the zoom range. Start with `1.0` or choose supported absolute ratios.
On iOS, the old implementation used
`min(1 + value * 5, camera.maxAvailableVideoZoomFactor)`. Android followed the
previous backend's scale; there is no universal conversion for both platforms.

Review [Settings and defaults](#settings-and-defaults) for validation and timing
changes. `scanDelay` no longer imposes an initial delay or controls attempts without
a barcode. Use `scanning: false` to postpone recognition. Use
[Error handling](#error-handling) to migrate typed callbacks and startup retry.
Manual pause now stops the stream and retains scanner resources. See
[Navigation and resource lifetime](#navigation-and-resource-lifetime) for details.

If you imported `widgets/camera_preview.dart` directly, its previous standalone
camera lifecycle is removed. `CameraPreview` now renders supplied texture metadata;
it does not initialize or own the camera. Use
`BarcodeScanner(camera: camera, scanning: false, onScan: ...)` for a managed preview without recognition.

Direct integrations with `platform/ml_kit_channel.dart` also require changes.
`capture` requires a `camera` entry in its configuration. `MlKitChannel` is now final, and capture, event and preview contracts use ownership
handles and subscriptions. Dart assigns preview IDs and distributes each native
preview event to the active listeners. Raw `subscribePreview` calls now send
`subscriptionId` and receive a snapshot with `description`. Rebuild the native
plugin together with the Dart package. Prefer the exported widget and `MLKitUtils` APIs.
Replace `MLKitUtils.getIosAvailableCameras()` with `MLKitUtils.getAvailableCameras()`
on Android and iOS.

## Navigation and resource lifetime

Multiple `BarcodeScanner` widgets can stay mounted, including on the same route.
They share one camera session per Flutter engine. **The last accepted capture
request determines which scanner owns the camera.** Only that scanner controls
the camera and receives recognition results. The previous owner keeps its last
preview frame when available.

Each widget retains its own zoom, torch, crop, camera and recognition settings.
If two scanners are visible side by side, changing settings on either one can
transfer ownership. Removing the owner starts the grace period. Another scanner
must request capture to take over, for example when its route becomes current
again. It can reuse the live stream while its settings are being applied.

For tabs that stay mounted, enable `TickerMode` only on the selected tab.
Selecting a tab lets its scanner request capture automatically with its latest
settings. Keep the widget keys stable. Setting `scanning: false` disables
recognition but still allows the widget to request the camera.

```dart
TickerMode(
  enabled: selectedIndex == index,
  child: BarcodeScanner(camera: camera, scanning: true, onScan: onScan),
)
```

Opening a dropdown, dialog or modal bottom sheet above the scanner suspends
recognition while keeping its camera session and live preview. Closing the modal
resumes recognition with the latest settings. If a scanner in the modal takes
ownership, the page scanner requests capture again when its route becomes current.
An opaque page hiding the scanner releases its capture and starts the grace period.
Backgrounding the app stops camera work immediately.

Automatic modal tracking follows the scanner's nearest `Navigator`. With nested
navigators, open the modal on that navigator (`useRootNavigator: false`), or
control `scanning` explicitly while a modal on an outer navigator is displayed.

Updates made while an operation is pending are coalesced, and the latest settings
are applied after it completes. Native capture leases and scan subscriptions
prevent late results from a previous capture reaching a new owner.

By default, the Flutter runtime disposes camera, analyzer and texture resources
**300 ms after the owner releases its capture**. During a handoff, an active
stream can keep running without recognition. A new capture cancels pending
shutdown. Captures arriving during disposal wait for it to finish and acquire
fresh resources.

Configure the app-wide grace period before creating scanner widgets:

```dart
MLKitUtils.cameraShutdownDelay = const Duration(milliseconds: 500);
```

`Duration.zero` disables the grace period; negative values throw `ArgumentError`.
Changes apply to the next scheduled shutdown and do not reschedule a pending timer.

Manual pause retains a separate preview image, stops native frame delivery and
recognition, and rejects late results. The widget keeps ownership of the scanner,
analyzer and texture throughout the pause, even with `Duration.zero`. Resuming
restarts the stream with the latest settings. The saved image stays visible
until the stream is ready. Hiding or removing the owner can still release its
capture and start the shutdown timer.

A scanner created with `cameraPaused: true` displays a black cover and waits
for resume, even if another scanner is still using the camera. This also applies
when changing the key. Returning to a paused scanner keeps its own frozen
image visible and waits until resume before requesting the camera again.

A scanner can keep its own snapshot while another route takes over. When it
requests capture again, it drops that snapshot and waits for a fresh frame.
This also applies after changing camera settings on a different screen.
Turning preview off discards the frame immediately.

If the scanner has not painted a frame yet, the preview stays black until one
arrives. Image retention failures go to Flutter's error handler. Switching
outputs and releasing resources wait for pending copies. The widget releases
its saved image when the replacement stream is ready or the widget is disposed.

Cold startup, camera switching, permission dialogs and renderer behavior still
take time. Capture completion does not measure Flutter's first rendered frame.
Measure visual latency and transitions on target devices.

## Contributing

Contributions are welcome.

Follow the [test guidelines](docs/test-guidelines.md): one test file per source
file, with a named outer group and entity/behavior groups inside it.

Follow the [code style guidelines](docs/code-style-guidelines.md) for declaration
order, Effective Dart and the commands for Dart, Kotlin and Swift lint checks.

Follow the [comment guidelines](docs/comment-guidelines.md): comments describe an
entity's own purpose and contract without assuming how unrelated components use it.
