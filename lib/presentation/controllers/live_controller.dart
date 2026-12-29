import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../core/utils/rtmp_url_builder.dart';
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
  LiveController({
    required this._engine,
    required this._storage,
    Stopwatch? liveStopwatch,
  }) : _liveStopwatch = liveStopwatch ?? Stopwatch();

  final StreamOutputEngine _engine;
  final DestinationStorage _storage;

  /// Notifiers granulares para métricas de alta frequência (1Hz relógio/bitrate e 60Hz PiP),
  /// evitando rebuild global do `Scaffold` a cada segundo ou toque de arraste.
  final ValueNotifier<Duration> elapsedNotifier = ValueNotifier<Duration>(
    Duration.zero,
  );
  final ValueNotifier<int> bitrateNotifier = ValueNotifier<int>(0);
  final ValueNotifier<PipLayoutConfig> pipLayoutNotifier =
      ValueNotifier<PipLayoutConfig>(const PipLayoutConfig());

  StreamSubscription<EngineTelemetryEvent>? _telemetrySub;
  final Stopwatch _liveStopwatch;
  final Stopwatch _pipEngineThrottleWatch = Stopwatch();
  final Stopwatch _bitrateEngineThrottleWatch = Stopwatch();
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

  DeviceCameraCapabilities _capabilities =
      const DeviceCameraCapabilities.unknown();
  CameraMode _cameraMode = CameraMode.dualPip;
  StreamConfig _streamConfig = const StreamConfig();
  int _lastSentEngineBitrateKbps = 4000;

  StreamPlatform _selectedPlatform = StreamPlatform.youtube;
  final Map<StreamPlatform, StreamDestination> _destinations = {};

  BroadcastPhase _phase = BroadcastPhase.idle;
  bool _isMuted = false;
  int _reconnectAttempt = 0;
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
  PipLayoutConfig get pipLayout => pipLayoutNotifier.value;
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
  int get currentBitrateKbps => bitrateNotifier.value;
  int get reconnectAttempt => _reconnectAttempt;
  Duration get liveElapsed => elapsedNotifier.value;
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

  Future<void> initialize({required bool isLandscape}) async {
    if (_initialized) return;
    _lastKnownLandscape = isLandscape;

    // 1. Carrega preferências e chaves criptografadas de todas as plataformas em paralelo
    late final List<StreamDestination> loadedDestinations;
    late final CameraMode preferredMode;

    await Future.wait<void>([
      _storage.loadSelectedPlatform().then((v) => _selectedPlatform = v),
      Future.wait([
        for (final platform in StreamPlatform.values)
          _storage.loadDestination(platform),
      ]).then((v) => loadedDestinations = v),
      _storage.loadStreamConfig().then((v) {
        _streamConfig = v;
        _lastSentEngineBitrateKbps = v.clampedBitrateKbps;
      }),
      _storage.loadPreferredCameraMode().then((v) => preferredMode = v),
      _storage.loadPipLayout().then((v) => pipLayoutNotifier.value = v),
    ]);

    for (final dest in loadedDestinations) {
      _destinations[dest.platform] = dest;
    }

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
      );
    } else {
      _phase = BroadcastPhase.error;
      _errorMessage =
          'Permissões de Câmera e Microfone são obrigatórias para iniciar o estúdio.';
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
        );
      } else {
        _phase = BroadcastPhase.error;
        _errorMessage =
            'Conceda acesso à Câmera e ao Microfone nas configurações do sistema.';
      }
    } finally {
      _isBusy = false;
      _safeNotify();
    }
  }

  /// Sincroniza geometria da janela (retrato, paisagem, Split-Screen / DeX).
  /// Durante uma live ativa, a UI se adapta livremente mas a geometria H.264 permanece fixa.
  void syncDisplayGeometry({required bool isLandscape}) {
    if (!_initialized || !_hasPermissions) {
      _lastKnownLandscape = isLandscape;
      return;
    }

    if (isLandscape == _lastKnownLandscape) return;
    _lastKnownLandscape = isLandscape;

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
      );
    });
  }

  Future<void> _configurePreviewInternal({
    required CameraMode preferredMode,
    required bool isLandscape,
  }) async {
    try {
      final result = await _engine.initializeOrUpdatePreview(
        config: _streamConfig,
        preferredMode: preferredMode,
        pipLayout: pipLayout,
        isLandscape: isLandscape,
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
    final next = pipLayout.copyWith(isFrontInPip: !pipLayout.isFrontInPip);
    _setPipLayout(next);
    await _engine.updatePipLayout(next);
    await _storage.savePipLayout(next);
  }

  Future<void> selectPipCorner(PipCornerPreset preset) async {
    if (preset == PipCornerPreset.custom) return;
    final next = pipLayout.copyWith(
      corner: preset,
      normX: preset.normX,
      normY: preset.normY,
    );
    _setPipLayout(next);
    await _engine.updatePipLayout(next);
    await _storage.savePipLayout(next);
  }

  /// Move a janelinha PiP livremente pelo toque no preview sem rebuild global do `Scaffold`.
  void dragPipByNormalizedDelta(double deltaNormX, double deltaNormY) {
    final current = pipLayout;
    final maxX = (1.0 - current.scale - 0.02).clamp(0.1, 0.9);
    final maxY = (1.0 - current.scale - 0.02).clamp(0.1, 0.9);
    final nextX = (current.normX + deltaNormX).clamp(0.02, maxX);
    final nextY = (current.normY + deltaNormY).clamp(0.02, maxY);

    final next = current.copyWith(
      corner: PipCornerPreset.custom,
      normX: nextX,
      normY: nextY,
    );
    _setPipLayout(next);
    unawaited(_engine.updatePipLayout(next));
  }

  Future<void> commitPipDrag() async {
    final latest = pipLayout;
    await _engine.updatePipLayout(latest);
    await _storage.savePipLayout(latest);
  }

  Future<void> updatePipScale(double scale, {bool persist = true}) async {
    final current = pipLayout;
    final clamped = scale.clamp(0.20, 0.42);
    final maxX = (1.0 - clamped - 0.02).clamp(0.1, 0.9);
    final maxY = (1.0 - clamped - 0.02).clamp(0.1, 0.9);
    final next = current.copyWith(
      scale: clamped,
      normX: current.normX.clamp(0.02, maxX),
      normY: current.normY.clamp(0.02, maxY),
    );
    _setPipLayout(next);

    if (!persist) {
      if (!_pipEngineThrottleWatch.isRunning ||
          _pipEngineThrottleWatch.elapsedMilliseconds >= 24) {
        _pipEngineThrottleWatch
          ..reset()
          ..start();
        unawaited(_engine.updatePipLayout(next));
      }
      return;
    }

    _pipEngineThrottleWatch.stop();
    await _engine.updatePipLayout(next);
    await _storage.savePipLayout(next);
  }

  Future<void> toggleMirrorFront(bool value) async {
    final next = pipLayout.copyWith(mirrorFront: value);
    _setPipLayout(next);
    await _engine.updatePipLayout(next);
    await _storage.savePipLayout(next);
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

  Future<void> updateStreamConfig(
    StreamConfig newConfig, {
    bool persist = true,
  }) async {
    final formatChanged =
        newConfig.resolution != _streamConfig.resolution ||
        newConfig.fps != _streamConfig.fps;
    final targetBitrate = newConfig.clampedBitrateKbps;

    _streamConfig = newConfig;
    if (persist) {
      await _storage.saveStreamConfig(newConfig);
    }

    if (isLiveOrConnecting) {
      if (targetBitrate != _lastSentEngineBitrateKbps) {
        if (persist) {
          _bitrateEngineThrottleWatch.stop();
          _lastSentEngineBitrateKbps = targetBitrate;
          await _engine.updateVideoBitrateKbps(targetBitrate);
        } else if (!_bitrateEngineThrottleWatch.isRunning ||
            _bitrateEngineThrottleWatch.elapsedMilliseconds >= 60) {
          _bitrateEngineThrottleWatch
            ..reset()
            ..start();
          _lastSentEngineBitrateKbps = targetBitrate;
          unawaited(_engine.updateVideoBitrateKbps(targetBitrate));
        }
      }
      _safeNotify();
      return;
    }

    _lastSentEngineBitrateKbps = targetBitrate;
    if (persist && formatChanged && _hasPermissions) {
      await _configurePreviewInternal(
        preferredMode: _cameraMode,
        isLandscape: _lastKnownLandscape,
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
    _setBitrateKbps(0);
    _lastSentEngineBitrateKbps = _streamConfig.clampedBitrateKbps;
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
        );
      }

      await _engine.setKeepScreenOn(true);
      await _engine.startBroadcast(
        destinations: [dest],
        config: _streamConfig,
        isLandscape: _lastKnownLandscape,
      );
      return null;
    } catch (e) {
      final rawDetail = switch (e) {
        PlatformException(:final message, :final code) =>
          (message != null && message.trim().isNotEmpty) ? message : code,
        ArgumentError(:final message) => '${message ?? e}',
        UnsupportedError(:final message) => message ?? '$e',
        StateError(:final message) => message,
        _ => '$e',
      };
      final sanitized = RtmpUrlBuilder.sanitizeErrorText(
        rawDetail,
        serverUrl: dest.serverUrl,
        streamKey: dest.streamKey,
      );
      _phase = BroadcastPhase.error;
      _errorMessage = sanitized.isEmpty
          ? 'Não foi possível iniciar a transmissão.'
          : 'Não foi possível iniciar a transmissão: $sanitized';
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
      _setBitrateKbps(0);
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
          _setElapsed(_liveStopwatch.elapsed);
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
    if (_disposed) return;
    var structuralStateChanged = false;

    if (event.phase != null) {
      final prevPhase = _phase;
      final nextPhase = event.phase!;
      if (nextPhase != prevPhase) {
        _phase = nextPhase;
        structuralStateChanged = true;
      }

      if (_phase == BroadcastPhase.live && prevPhase != BroadcastPhase.live) {
        if (!_liveStopwatch.isRunning) {
          _liveStopwatch
            ..reset()
            ..start();
        }
        _startLiveClock();
        if (_reconnectAttempt != 0) {
          _reconnectAttempt = 0;
          structuralStateChanged = true;
        }
        if (_errorMessage != null) {
          _errorMessage = null;
          structuralStateChanged = true;
        }
      } else if (_phase == BroadcastPhase.previewReady ||
          _phase == BroadcastPhase.error ||
          _phase == BroadcastPhase.idle) {
        _stopLiveClock();
        if (_phase == BroadcastPhase.previewReady) {
          _setBitrateKbps(0);
          if (_errorMessage != null) {
            _errorMessage = null;
            structuralStateChanged = true;
          }
        }
      }
    }

    if (event.bitrateBps != null) {
      _setBitrateKbps((event.bitrateBps! / 1000).round());
    }

    if (event.reconnectAttempt != null &&
        event.reconnectAttempt != _reconnectAttempt) {
      _reconnectAttempt = event.reconnectAttempt!;
      structuralStateChanged = true;
    }

    if (event.isMuted != null && event.isMuted != _isMuted) {
      _isMuted = event.isMuted!;
      structuralStateChanged = true;
    }

    if (event.activeCameraMode != null) {
      final nextMode = CameraMode.fromId(event.activeCameraMode);
      if (nextMode != _cameraMode) {
        _cameraMode = nextMode;
        structuralStateChanged = true;
      }
    }

    if (event.effectiveCaptureNote != null) {
      final nextNote = event.effectiveCaptureNote!.isEmpty
          ? null
          : event.effectiveCaptureNote;
      if (nextNote != _hardwareBannerNote) {
        _hardwareBannerNote = nextNote;
        structuralStateChanged = true;
      }
    }

    if (event.message != null && event.message!.isNotEmpty) {
      if ((_phase == BroadcastPhase.error ||
              _phase == BroadcastPhase.reconnecting) &&
          _errorMessage != event.message) {
        _errorMessage = event.message;
        structuralStateChanged = true;
      }
    }

    if (structuralStateChanged) {
      _safeNotify();
    }
  }

  void _startLiveClock() {
    _clockTimer?.cancel();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed) return;
      _setElapsed(_liveStopwatch.elapsed);
    });
  }

  void _stopLiveClock() {
    _clockTimer?.cancel();
    _clockTimer = null;
    _liveStopwatch
      ..stop()
      ..reset();
    _setElapsed(Duration.zero);
  }

  void _setElapsed(Duration value) {
    if (!_disposed) {
      elapsedNotifier.value = value;
    }
  }

  void _setBitrateKbps(int value) {
    if (!_disposed) {
      bitrateNotifier.value = value;
    }
  }

  void _setPipLayout(PipLayoutConfig value) {
    if (!_disposed) {
      pipLayoutNotifier.value = value;
    }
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
    elapsedNotifier.dispose();
    bitrateNotifier.dispose();
    pipLayoutNotifier.dispose();
    unawaited(_engine.setKeepScreenOn(false));
    unawaited(_engine.disposeEngine());
    super.dispose();
  }
}
