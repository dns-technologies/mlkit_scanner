import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mlkit_scanner/mlkit_scanner.dart';

/// Launches the scanner demo.
void main() => runApp(const MyApp());

/// Demonstrates recognition and declarative camera controls.
class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) => const MaterialApp(debugShowCheckedModeBanner: false, home: _ScannerPage());
}

/// Displays the scanner preview and its controls.
class _ScannerPage extends StatefulWidget {
  const _ScannerPage();

  @override
  State<_ScannerPage> createState() => _ScannerPageState();
}

/// Keeps desired scanner settings in Flutter state.
class _ScannerPageState extends State<_ScannerPage> {
  /// User-visible recognition cooldown choices in milliseconds.
  static const _delayOptions = {'0 milliseconds': 0, '100 milliseconds': 100, '500 milliseconds': 500, '2000 milliseconds': 2000};

  /// Most recent barcode text; absent until a barcode has been recognized.
  String? _barcode;

  /// Magnification requested for the active lens.
  double _zoomRatio = 1;

  /// Whether the scanner requests barcode recognition.
  bool _scanning = false;

  /// Whether preview and recognition are paused while the camera stays warm.
  bool _cameraPaused = false;

  /// Torch state requested by the user.
  bool _flashEnabled = false;

  /// Actual torch state on iOS, independent of the requested setting.
  bool _actualFlashEnabled = false;

  /// Current recognition area; null enables recognition across the full frame.
  CropRect? _cropRect = const CropRect(scaleHeight: .7, scaleWidth: .7);

  /// Cooldown after successful barcode recognition, in milliseconds.
  int _scanDelay = 0;

  /// Cameras available for scanning.
  List<Camera> _cameras = [];

  /// Selected device before applying the lens switching policy.
  Camera? _selectedCamera;

  /// Whether a selected group can switch between lenses.
  bool _allowLensSwitching = true;

  /// Discovery or capture error retained for explicit retry.
  Object? _error;

  /// Camera whose controls are active in the preview.
  Camera? get _activeCamera => _allowLensSwitching ? _selectedCamera : _selectedCamera?.mainLens;

  @override
  void initState() {
    super.initState();
    unawaited(_loadCameras());
  }

  /// Prefers the first rear lens group, then the first individual rear camera.
  Camera? _initialCamera(List<Camera> cameras) {
    Camera? rear;
    for (final camera in cameras) {
      if (camera.position != CameraPosition.back) continue;
      if (camera.isLogical) return camera;
      rear ??= camera;
    }
    return rear;
  }

  /// Leaves the choice to the user on devices without a rear camera.
  Future<void> _loadCameras() async {
    try {
      final cameras = await MLKitUtils.getAvailableCameras();
      if (!mounted) return;
      if (cameras.isEmpty) throw StateError('No camera available');
      _cameras = cameras;
      _selectCamera(_initialCamera(cameras));
    } catch (error) {
      _handleError(error);
    }
  }

  /// Selects a camera with safe initial controls.
  void _selectCamera(Camera? camera, {bool allowLensSwitching = true}) {
    setState(() {
      _selectedCamera = camera;
      _allowLensSwitching = allowLensSwitching;
      _flashEnabled = false;
      _actualFlashEnabled = false;
      _zoomRatio = _activeCamera?.minZoomRatio ?? 1;
      _error = null;
    });
  }

  /// Available cameras grouped by direction, with the selected camera highlighted.
  Widget _cameraPicker() =>
      _CameraPicker(cameras: _cameras, selected: _selectedCamera, allowLensSwitching: _allowLensSwitching, onSelected: _selectCamera);

  /// Formats native scanner failures using their diagnostic message.
  String _describeError(Object error) {
    if (error is ScannerException) {
      return error.message ?? 'Scanner failed';
    }
    return error.toString();
  }

  /// Records the scanner failure to display until the user retries.
  void _handleError(Object error) {
    if (!mounted) return;
    setState(() => _error = error);
  }

  /// Refreshes the list in case the selected camera became unavailable.
  void _retryScanner() {
    setState(() {
      _error = null;
      _selectedCamera = null;
      _cameras = [];
    });
    unawaited(_loadCameras());
  }

  @override
  Widget build(BuildContext context) {
    final camera = _selectedCamera;
    if (camera == null) {
      final error = _error;
      return Scaffold(
        appBar: AppBar(title: const Text('Choose a camera')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child:
                error != null
                    ? _buildError(error)
                    : _cameras.isEmpty
                    ? const CircularProgressIndicator()
                    : SingleChildScrollView(child: _cameraPicker()),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('MLKit Scanner example')),
      body: LayoutBuilder(
        builder:
            (context, constraints) => Column(
              children: [
                SizedBox(height: (constraints.maxHeight * .42).clamp(0.0, 240.0), child: _buildPreview(camera)),
                Expanded(
                  child: SafeArea(top: false, child: SingleChildScrollView(padding: const EdgeInsets.all(12), child: _buildControls())),
                ),
              ],
            ),
      ),
    );
  }

  /// Renders the scanner preview with a focus hint.
  Widget _buildPreview(Camera camera) {
    return Stack(
      fit: StackFit.expand,
      children: [
        BarcodeScanner(
          zoomRatio: _zoomRatio,
          flashEnabled: _flashEnabled,
          cropRect: _cropRect,
          camera: camera,
          allowLensSwitching: _allowLensSwitching,
          cameraPaused: _cameraPaused,
          scanning: _scanning,
          scanDelay: _scanDelay,
          onScan: (code) => setState(() => _barcode = code.rawValue),
          onError: _handleError,
          onChangeFlashState: (enabled) => setState(() => _actualFlashEnabled = enabled),
        ),
        if (_activeCamera?.supportsPointFocus == true)
          const IgnorePointer(
            child: SafeArea(
              bottom: false,
              child: Align(
                alignment: Alignment.topCenter,
                child: Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('Tap to focus / Long press to lock focus', style: TextStyle(color: Colors.white)),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// Scanner error with a retry action.
  Widget _buildError(Object error) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [Text(_describeError(error)), TextButton(onPressed: _retryScanner, child: const Text('Retry scanner'))],
    ),
  );

  /// Displays scanner settings, recognition results and errors.
  Widget _buildControls() {
    final colors = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _controlPair(
          _actionButton('Start scan', Icons.qr_code_scanner_rounded, _scanning ? null : () => setState(() => _scanning = true)),
          _actionButton(
            'Cancel scan',
            Icons.stop_rounded,
            _scanning ? () => setState(() => _scanning = false) : null,
            background: colors.errorContainer,
            foreground: colors.onErrorContainer,
          ),
        ),
        const SizedBox(height: 8),
        _controlPair(
          _actionButton(
            'Pause camera',
            Icons.pause_rounded,
            _cameraPaused ? null : () => setState(() => _cameraPaused = true),
            background: colors.secondaryContainer,
            foreground: colors.onSecondaryContainer,
          ),
          _actionButton(
            'Resume camera',
            Icons.play_arrow_rounded,
            _cameraPaused ? () => setState(() => _cameraPaused = false) : null,
            background: colors.secondaryContainer,
            foreground: colors.onSecondaryContainer,
          ),
        ),
        const SizedBox(height: 8),
        if (_barcode case final barcode?)
          Padding(padding: const EdgeInsets.all(16), child: Text(barcode, style: const TextStyle(fontSize: 18))),
        if (_error case final error?) _buildError(error),
        _cameraPicker(),
        _scanSettings(_activeCamera),
      ],
    );
  }

  /// A scan or preview action with a consistent touch target and room for wrapping labels.
  Widget _actionButton(String label, IconData icon, VoidCallback? onPressed, {Color? background, Color? foreground}) => FilledButton.icon(
    onPressed: onPressed,
    icon: Icon(icon, size: 20),
    label: Text(label, textAlign: TextAlign.center),
    style: FilledButton.styleFrom(
      backgroundColor: background,
      foregroundColor: foreground,
      minimumSize: const Size(0, 48),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
  );

  /// Two related controls that share a row even on narrow screens.
  Widget _controlPair(Widget left, Widget right) =>
      Row(children: [Expanded(child: left), const SizedBox(width: 8), Expanded(child: right)]);

  /// Lighting, framing and recognition timing for the current camera.
  Widget _scanSettings(Camera? camera) => Card.filled(
    child: Column(
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            if (camera != null && camera.minZoomRatio < camera.maxZoomRatio)
              _ZoomPresets(camera: camera, value: _zoomRatio, onChanged: (ratio) => setState(() => _zoomRatio = ratio)),
            if (camera?.hasTorch == true) ...[
              FilterChip(
                avatar: Icon(_flashEnabled ? Icons.flash_on : Icons.flash_off, size: 18),
                label: Text('Flash: ${_flashEnabled ? 'on' : 'off'}'),
                selected: _flashEnabled,
                showCheckmark: false,
                onSelected: (enabled) => setState(() => _flashEnabled = enabled),
              ),
              if (defaultTargetPlatform == TargetPlatform.iOS) Text('Actual torch: $_actualFlashEnabled'),
            ],
          ],
        ),
        _controlPair(
          TextButton(
            onPressed: () => setState(() => _cropRect = _cropRect == null ? const CropRect(scaleHeight: .7, scaleWidth: .7) : null),
            child: Text(_cropRect == null ? 'Use crop' : 'Use full frame'),
          ),
          PopupMenuButton<int>(
            tooltip: 'Set scan delay',
            onSelected: (delay) => setState(() => _scanDelay = delay),
            itemBuilder: (_) => [for (final entry in _delayOptions.entries) PopupMenuItem(value: entry.value, child: Text(entry.key))],
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Text(
                'Delay: $_scanDelay ms',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// Inline lens choices that keep the preview visible during selection.
class _CameraPicker extends StatelessWidget {
  const _CameraPicker({required this.cameras, required this.selected, required this.allowLensSwitching, required this.onSelected});

  /// Standalone and logical cameras grouped by direction in the picker.
  final List<Camera> cameras;

  /// Current selection before pinning the primary lens.
  final Camera? selected;

  /// Whether the active group can switch lenses automatically.
  final bool allowLensSwitching;

  /// Requests a camera, an individual lens or a change to the group's switching policy.
  final void Function(Camera camera, {bool allowLensSwitching}) onSelected;

  /// Human-readable camera type or device identifier for unnamed lenses.
  String _label(Camera camera, {bool lens = false}) => switch (camera.type) {
    CameraType.wideAngle => 'Wide angle',
    CameraType.ultraWide => 'Ultra wide',
    CameraType.telephoto => 'Telephoto',
    CameraType.dual => 'Dual',
    CameraType.dualWide => 'Dual wide',
    CameraType.triple => 'Triple',
    CameraType.trueDepth => 'TrueDepth',
    CameraType.unknown => lens ? 'Lens ${camera.id}' : 'Camera ${camera.id}',
  };

  /// Keeps each button the same width when the selection changes.
  Widget _choice(Camera camera, ColorScheme colors, {bool lens = false}) {
    // The same physical lens can belong to several logical cameras.
    final active = identical(selected, camera);
    final foreground = active ? colors.onPrimary : colors.onSurface;
    return ChoiceChip(
      avatar: camera.isLogical ? Icon(Icons.layers_outlined, size: 18, color: foreground) : null,
      label: Text(_label(camera, lens: lens)),
      labelStyle: TextStyle(color: foreground),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      selected: active,
      selectedColor: colors.primary,
      showCheckmark: false,
      onSelected: (enabled) {
        if (enabled) onSelected(camera);
      },
    );
  }

  /// Group selector and switching policy above the group's individual lenses.
  Widget _lensGroup(Camera camera, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _choice(camera, theme.colorScheme),
            if (camera == selected)
              Expanded(
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text('Auto-switch lenses', textAlign: TextAlign.end, style: theme.textTheme.labelMedium),
                  value: allowLensSwitching,
                  onChanged: (enabled) => onSelected(camera, allowLensSwitching: enabled),
                ),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 12),
          child: Wrap(spacing: 8, children: [for (final lens in camera.lenses) _choice(lens, theme.colorScheme, lens: true)]),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final groups = <CameraPosition, List<Camera>>{};
    for (final camera in cameras) {
      (groups[camera.position] ??= []).add(camera);
    }
    return Card.filled(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final position in [CameraPosition.back, CameraPosition.front, CameraPosition.unspecified])
              if (groups[position] case final group?) ...[
                Row(
                  children: [
                    Icon(position == CameraPosition.front ? Icons.camera_front_outlined : Icons.camera_rear_outlined, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(switch (position) {
                        CameraPosition.back => 'Rear cameras',
                        CameraPosition.front => 'Front cameras',
                        CameraPosition.unspecified => 'Other cameras',
                      }, style: theme.textTheme.titleSmall),
                    ),
                  ],
                ),
                for (final camera in group)
                  if (camera.isLogical) _lensGroup(camera, theme),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final camera in group)
                      if (!camera.isLogical) _choice(camera, theme.colorScheme),
                  ],
                ),
              ],
          ],
        ),
      ),
    );
  }
}

/// Minimum, midpoint and maximum magnification of the active lens.
class _ZoomPresets extends StatelessWidget {
  const _ZoomPresets({required this.camera, required this.value, required this.onChanged});

  /// Camera whose zoom range is available.
  final Camera camera;

  /// Selected absolute magnification.
  final double value;

  /// Requests a supported magnification.
  final ValueChanged<double> onChanged;

  /// Compact display value without rounding the actual camera request.
  String _label(double ratio) => '${ratio.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}×';

  @override
  Widget build(BuildContext context) {
    final min = camera.minZoomRatio;
    final max = camera.maxZoomRatio;
    return Wrap(
      spacing: 8,
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('Zoom', style: Theme.of(context).textTheme.titleSmall),
        for (final ratio in [min, min + (max - min) / 2, max])
          ChoiceChip(
            label: Text(_label(ratio)),
            selected: ratio == value,
            showCheckmark: false,
            onSelected: (enabled) {
              if (enabled) onChanged(ratio);
            },
          ),
      ],
    );
  }
}
