import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../domain/interfaces/destination_storage.dart';
import '../../domain/interfaces/stream_output_engine.dart';
import '../../domain/models/camera_mode.dart';
import '../../domain/models/stream_config.dart';
import '../../domain/models/stream_destination.dart';
import '../../domain/models/stream_platform.dart';
import '../../domain/models/stream_telemetry.dart';

/// Controlador central do estúdio de transmissão (`ChangeNotifier` limpo e testável).
/// Orquestra permissões, preview Dual/Single Camera, persistência segura e ciclo RTMP/RTMPS.
final class LiveController extends ChangeNotifier {
  LiveController({required this._engine, required this._storage});

  final StreamOutputEngine _engine;
  final DestinationStorage _storage;

  StreamSubscription<EngineTelemetryEvent>? _telemetrySub;
  final Stopwatch _liveStopwatch = Stopwatch();
  Timer? _clockTimer;
  Timer? _geometryDebounce;

  bool _initialized = false;
  bool _disposed = false;
  bool _hasPermissions = false;
  bool _isBusy = false;

  int? _textureId;
  int _previewWidth = 1280;
  int _previewHeight = 720;
  bool _lastKnownLandscape = true;
  int _lastDisplayRotationDegrees = 0;

  DeviceCameraCapabilities _capabilities =
      const DeviceCameraCapabilities.unknown();
  CameraMode _cameraMode = CameraMode.dualPip;
  PipLayoutConfig _pipLayout = const PipLayoutConfig();
  StreamConfig _streamConfig = const StreamConfig();

  StreamPlatform _selectedPlatform = StreamPlatform.youtube;
  final Map<StreamPlatform, StreamDestination> _destinations = {};

  BroadcastPhase _phase = BroadcastPhase.idle;
  bool _isMuted = false;
  int _currentBitrateKbps = 0;
  int _reconnectAttempt = 0;
  Duration _liveElapsed = Duration.zero;
  String? _errorMessage;
  String? _hardwareBannerNote;
  bool _dismissedDualFallbackBanner = false;
  bool _coverPreview = false;

  // Getters públicos imutáveis para a UI
  bool get isInitialized => _initialized;
  bool get hasPermissions => _hasPermissions;
  bool get isBusy => _isBusy;
  int? get textureId => _textureId;
  int get previewWidth => _previewWidth;
  int get previewHeight => _previewHeight;
  double get previewAspectRatio =>
      _previewHeight == 0 ? (16 / 9) : (_previewWidth / _previewHeight);

  DeviceCameraCapabilities get capabilities => _capabilities;
  CameraMode get cameraMode => _cameraMode;
  PipLayoutConfig get pipLayout => _pipLayout;
  StreamConfig get streamConfig => _streamConfig;
  StreamPlatform get selectedPlatform => _selectedPlatform;
  StreamDestination get activeDestination =>
      _destinations[_selectedPlatform] ??
      StreamDestination(
        id: _selectedPlatform.id,
        platform: _selectedPlatform,
        serverUrl: _selectedPlatform.defaultServerUrl,
        streamKey: '',
      );

  BroadcastPhase get phase => _phase;
  bool get isLiveOrConnecting => _phase.isActiveSession;
  bool get isMuted => _isMuted;
  int get currentBitrateKbps => _currentBitrateKbps;
  int get reconnectAttempt => _reconnectAttempt;
  Duration get liveElapsed => _liveElapsed;
  String? get errorMessage => _errorMessage;
  String? get hardwareBannerNote => _hardwareBannerNote;
  bool get coverPreview => _coverPreview;

  /// Exibe aviso de fallback caso o hardware não suporte Dual Camera concorrente.
  String? get dualFallbackBanner {
    if (_dismissedDualFallbackBanner) return null;
    if (_capabilities.supportsConcurrentCameras) return null;
    return _capabilities.fallbackReason ??
        'Este dispositivo não expõe suporte a câmeras simultâneas na API Camera2. '
            'Modo câmera única ativo com troca ao vivo.';
  }

  Future<void> initialize({
    required bool isLandscape,
    required int displayRotationDegrees,
  }) async {
    if (_initialized) return;
    _lastKnownLandscape = isLandscape;
    _lastDisplayRotationDegrees = displayRotationDegrees;

    // 1. Carrega preferências e chaves criptografadas de todas as plataformas
    _selectedPlatform = await _storage.loadSelectedPlatform();
    for (final platform in StreamPlatform.values) {
      _destinations[platform] = await _storage.loadDestination(platform);
    }
    _streamConfig = await _storage.loadStreamConfig();
    final preferredMode = await _storage.loadPreferredCameraMode();
    _pipLayout = await _storage.loadPipLayout();

    // 2. Assina eventos de telemetria nativos (RootEncoder + ForegroundService)
    _telemetrySub = _engine.telemetryStream.listen(_onEngineEvent);

    // 3. Mantém tela ativa (WakeLock de janela) enquanto o estúdio estiver aberto
    await _engine.setKeepScreenOn(true);

    // 4. Solicita permissões e inicializa câmera + OpenGL Texture
    _hasPermissions = await _engine.ensurePermissions();
    if (_hasPermissions) {
      await _configurePreviewInternal(
        preferredMode: preferredMode,
        isLandscape: isLandscape,
        displayRotationDegrees: displayRotationDegrees,
      );
    } else {
      _phase = BroadcastPhase.error;
      _errorMessage = 'Permissões de Câmera e Microfone são obrigatórias para iniciar o estúdio.';
    }

    _initialized = true;
    _safeNotify();
  }

  Future<void> retryPermissionsAndInit() async {
    _isBusy = true;
    _errorMessage = null;
    _safeNotify();
    try {
      _hasPermissions = await _engine.ensurePermissions();
      if (_hasPermissions) {
        final preferredMode = await _storage.loadPreferredCameraMode();
        await _configurePreviewInternal(
          preferredMode: preferredMode,
          isLandscape: _lastKnownLandscape,
          displayRotationDegrees: _lastDisplayRotationDegrees,
        );
      } else {
        _phase = BroadcastPhase.error;
        _errorMessage = 'Conceda acesso à Câmera e ao Microfone nas configurações do sistema.';
      }
    } finally {
      _isBusy = false;
      _safeNotify();
    }
  }

  /// Sincroniza rotação/geometria da janela (retrato, paisagem, Split-Screen / DeX).
  /// Durante uma live ativa, a UI se adapta livremente mas a geometria H.264 permanece fixa.
  void syncDisplayGeometry({
    required bool isLandscape,
    required int displayRotationDegrees,
  }) {
    if (!_initialized || !_hasPermissions) {
      _lastKnownLandscape = isLandscape;
      _lastDisplayRotationDegrees = displayRotationDegrees;
      return;
    }

    final changed =
        isLandscape != _lastKnownLandscape ||
        displayRotationDegrees != _lastDisplayRotationDegrees;
    if (!changed) return;

    _lastKnownLandscape = isLandscape;
    _lastDisplayRotationDegrees = displayRotationDegrees;

    if (isLiveOrConnecting) {
      // Durante a live, o compositor OpenGL já lê a rotação do display a cada frame
      // sem precisar recriar a superfície EGL de preview (evita piscada/queda de FPS).
      return;
    }

    _geometryDebounce?.cancel();
    _geometryDebounce = Timer(const Duration(milliseconds: 160), () {
      if (_disposed || isLiveOrConnecting) return;
      _configurePreviewInternal(
        preferredMode: _cameraMode,
        isLandscape: _lastKnownLandscape,
        displayRotationDegrees: _lastDisplayRotationDegrees,
      );
    });
  }

  Future<void> _configurePreviewInternal({
    required CameraMode preferredMode,
    required bool isLandscape,
    required int displayRotationDegrees,
  }) async {
    try {
      final result = await _engine.initializeOrUpdatePreview(
        config: _streamConfig,
        preferredMode: preferredMode,
        pipLayout: _pipLayout,
        isLandscape: isLandscape,
        displayRotationDegrees: displayRotationDegrees,
      );
      _textureId = result.textureId;
      _capabilities = result.capabilities;
      _cameraMode = result.activeMode;
      _previewWidth = result.previewWidth;
      _previewHeight = result.previewHeight;
      _hardwareBannerNote = result.effectiveCaptureNote;
      if (!isLiveOrConnecting) {
        _phase = BroadcastPhase.previewReady;
        _errorMessage = null;
      }
      _safeNotify();
    } catch (e) {
      _phase = BroadcastPhase.error;
      _errorMessage = 'Falha ao abrir câmera: $e';
      _safeNotify();
    }
  }

  Future<void> selectCameraMode(CameraMode targetMode) async {
    if (!_hasPermissions || _cameraMode == targetMode) return;
    if (targetMode == CameraMode.dualPip &&
        !_capabilities.supportsConcurrentCameras) {
      _dismissedDualFallbackBanner = false;
      _safeNotify();
      return;
    }

    final applied = await _engine.setCameraMode(targetMode);
    _cameraMode = applied;
    await _storage.savePreferredCameraMode(applied);
    _safeNotify();
  }

  /// Hot-swap rápido entre câmera frontal e traseira no modo câmera única.
  Future<void> toggleSingleCamera() async {
    if (_cameraMode == CameraMode.dualPip) {
      await swapPipCameras();
      return;
    }
    final next = _cameraMode == CameraMode.backOnly
        ? CameraMode.frontOnly
        : CameraMode.backOnly;
    await selectCameraMode(next);
  }

  /// Inverte instantaneamente qual câmera fica no fundo e qual fica no PiP (0ms via OpenGL).
  Future<void> swapPipCameras() async {
    _pipLayout = _pipLayout.copyWith(isFrontInPip: !_pipLayout.isFrontInPip);
    _safeNotify();
    await _engine.updatePipLayout(_pipLayout);
    await _storage.savePipLayout(_pipLayout);
  }

  Future<void> selectPipCorner(PipCornerPreset preset) async {
    if (preset == PipCornerPreset.custom) return;
    _pipLayout = _pipLayout.copyWith(
      corner: preset,
      normX: preset.normX,
      normY: preset.normY,
    );
    _safeNotify();
    await _engine.updatePipLayout(_pipLayout);
    await _storage.savePipLayout(_pipLayout);
  }

  /// Move a janelinha PiP livremente pelo toque no preview e reflete na saída H.264 em tempo real.
  void dragPipByNormalizedDelta(double deltaNormX, double deltaNormY) {
    final maxX = (1.0 - _pipLayout.scale - 0.02).clamp(0.1, 0.9);
    final maxY = (1.0 - _pipLayout.scale - 0.02).clamp(0.1, 0.9);
    final nextX = (_pipLayout.normX + deltaNormX).clamp(0.02, maxX);
    final nextY = (_pipLayout.normY + deltaNormY).clamp(0.02, maxY);

    _pipLayout = _pipLayout.copyWith(
      corner: PipCornerPreset.custom,
      normX: nextX,
      normY: nextY,
    );
    _safeNotify();
    unawaited(_engine.updatePipLayout(_pipLayout));
  }

  Future<void> commitPipDrag() async {
    await _storage.savePipLayout(_pipLayout);
  }

  Future<void> updatePipScale(double scale) async {
    final clamped = scale.clamp(0.20, 0.42);
    final maxX = (1.0 - clamped - 0.02).clamp(0.1, 0.9);
    final maxY = (1.0 - clamped - 0.02).clamp(0.1, 0.9);
    _pipLayout = _pipLayout.copyWith(
      scale: clamped,
      normX: _pipLayout.normX.clamp(0.02, maxX),
      normY: _pipLayout.normY.clamp(0.02, maxY),
    );
    _safeNotify();
    await _engine.updatePipLayout(_pipLayout);
    await _storage.savePipLayout(_pipLayout);
  }

  Future<void> toggleMirrorFront(bool value) async {
    _pipLayout = _pipLayout.copyWith(mirrorFront: value);
    _safeNotify();
    await _engine.updatePipLayout(_pipLayout);
    await _storage.savePipLayout(_pipLayout);
  }

  void togglePreviewFit() {
    _coverPreview = !_coverPreview;
    _safeNotify();
  }

  void dismissDualFallbackBanner() {
    _dismissedDualFallbackBanner = true;
    _safeNotify();
  }

  Future<void> toggleMute() async {
    final next = !_isMuted;
    _isMuted = next;
    _safeNotify();
    await _engine.setMicrophoneMuted(next);
  }

  Future<void> selectPlatform(StreamPlatform platform) async {
    if (_selectedPlatform == platform) return;
    _selectedPlatform = platform;
    await _storage.saveSelectedPlatform(platform);
    _safeNotify();
  }

  Future<void> saveDestinationDetails({
    required StreamPlatform platform,
    required String serverUrl,
    required String streamKey,
  }) async {
    final updated = StreamDestination(
      id: platform.id,
      platform: platform,
      serverUrl: serverUrl.trim(),
      streamKey: streamKey.trim(),
    );
    _destinations[platform] = updated;
    if (_selectedPlatform != platform) {
      _selectedPlatform = platform;
      await _storage.saveSelectedPlatform(platform);
    }
    await _storage.saveDestination(updated);
    _safeNotify();
  }

  StreamDestination destinationFor(StreamPlatform platform) {
    return _destinations[platform] ??
        StreamDestination(
          id: platform.id,
          platform: platform,
          serverUrl: platform.defaultServerUrl,
          streamKey: '',
        );
  }

  Future<void> updateStreamConfig(StreamConfig newConfig) async {
    final bitrateChanged =
        newConfig.clampedBitrateKbps != _streamConfig.clampedBitrateKbps;
    final formatChanged =
        newConfig.resolution != _streamConfig.resolution ||
        newConfig.fps != _streamConfig.fps;

    _streamConfig = newConfig;
    await _storage.saveStreamConfig(newConfig);

    if (isLiveOrConnecting) {
      if (bitrateChanged) {
        await _engine.updateVideoBitrateKbps(newConfig.clampedBitrateKbps);
      }
      _safeNotify();
      return;
    }

    if (formatChanged && _hasPermissions) {
      await _configurePreviewInternal(
        preferredMode: _cameraMode,
        isLandscape: _lastKnownLandscape,
        displayRotationDegrees: _lastDisplayRotationDegrees,
      );
    } else {
      _safeNotify();
    }
  }

  /// Valida destino e inicia a transmissão ao vivo em `StreamingForegroundService`.
  Future<String?> startLive() async {
    if (isLiveOrConnecting || _isBusy) return null;
    if (!_hasPermissions) {
      await retryPermissionsAndInit();
      if (!_hasPermissions) return _errorMessage;
    }

    final dest = activeDestination;
    final validationError = dest.validate();
    if (validationError != null) {
      return validationError;
    }

    _isBusy = true;
    _errorMessage = null;
    _phase = BroadcastPhase.connecting;
    _reconnectAttempt = 0;
    _currentBitrateKbps = 0;
    _safeNotify();

    try {
      // Se o usuário girou o aparelho e tocou em "Iniciar Live" antes do debounce terminar,
      // garante que o preview e a resolução do encoder estejam alinhados com a orientação atual.
      if (_geometryDebounce?.isActive == true ||
          (_previewWidth >= _previewHeight) != _lastKnownLandscape) {
        _geometryDebounce?.cancel();
        await _configurePreviewInternal(
          preferredMode: _cameraMode,
          isLandscape: _lastKnownLandscape,
          displayRotationDegrees: _lastDisplayRotationDegrees,
        );
      }

      await _engine.setKeepScreenOn(true);
      await _engine.startBroadcast(
        destinations: [dest],
        config: _streamConfig,
        isLandscape: _lastKnownLandscape,
        displayRotationDegrees: _lastDisplayRotationDegrees,
      );
      return null;
    } catch (e) {
      _phase = BroadcastPhase.error;
      _errorMessage = 'Não foi possível iniciar a transmissão.';
      return _errorMessage;
    } finally {
      _isBusy = false;
      _safeNotify();
    }
  }

  Future<void> stopLive() async {
    if (_isBusy) return;
    _isBusy = true;
    _phase = BroadcastPhase.stopping;
    _stopLiveClock();
    _safeNotify();
    try {
      await _engine.stopBroadcast();
      _phase = BroadcastPhase.previewReady;
      _currentBitrateKbps = 0;
      _reconnectAttempt = 0;
    } finally {
      _isBusy = false;
      _safeNotify();
    }
  }

  void clearError() {
    _errorMessage = null;
    if (_phase == BroadcastPhase.error && _hasPermissions) {
      _phase = BroadcastPhase.previewReady;
    }
    _safeNotify();
  }

  Future<void> onAppLifecycleChanged(AppLifecycleState state) async {
    switch (state) {
      case AppLifecycleState.resumed:
        await _engine.setAppInBackground(false);
        await _engine.setKeepScreenOn(true);
        if (_liveStopwatch.isRunning) {
          _liveElapsed = _liveStopwatch.elapsed;
          _safeNotify();
        }
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        await _engine.setAppInBackground(true);
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  void _onEngineEvent(EngineTelemetryEvent event) {
    if (event.phase != null) {
      final prevPhase = _phase;
      _phase = event.phase!;
      if (_phase == BroadcastPhase.live && prevPhase != BroadcastPhase.live) {
        if (!_liveStopwatch.isRunning) {
          _liveStopwatch
            ..reset()
            ..start();
        }
        _startLiveClock();
        _reconnectAttempt = 0;
        _errorMessage = null;
      } else if (_phase == BroadcastPhase.previewReady ||
          _phase == BroadcastPhase.error ||
          _phase == BroadcastPhase.idle) {
        _stopLiveClock();
        if (_phase == BroadcastPhase.previewReady) {
          _currentBitrateKbps = 0;
          _errorMessage = null;
        }
      }
    }

    if (event.bitrateBps != null) {
      _currentBitrateKbps = (event.bitrateBps! / 1000).round();
    }
    if (event.reconnectAttempt != null) {
      _reconnectAttempt = event.reconnectAttempt!;
    }
    if (event.isMuted != null) {
      _isMuted = event.isMuted!;
    }
    if (event.activeCameraMode != null) {
      _cameraMode = CameraMode.fromId(event.activeCameraMode);
    }
    if (event.effectiveCaptureNote != null) {
      _hardwareBannerNote = event.effectiveCaptureNote!.isEmpty
          ? null
          : event.effectiveCaptureNote;
    }
    if (event.message != null && event.message!.isNotEmpty) {
      if (_phase == BroadcastPhase.error ||
          _phase == BroadcastPhase.reconnecting) {
        _errorMessage = event.message;
      }
    }
    _safeNotify();
  }

  void _startLiveClock() {
    _clockTimer?.cancel();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed) return;
      _liveElapsed = _liveStopwatch.elapsed;
      _safeNotify();
    });
  }

  void _stopLiveClock() {
    _clockTimer?.cancel();
    _clockTimer = null;
    _liveStopwatch
      ..stop()
      ..reset();
    _liveElapsed = Duration.zero;
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _geometryDebounce?.cancel();
    _clockTimer?.cancel();
    _telemetrySub?.cancel();
    unawaited(_engine.setKeepScreenOn(false));
    unawaited(_engine.disposeEngine());
    super.dispose();
  }
}
