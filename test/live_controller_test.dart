import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:your_live/core/utils/rtmp_url_builder.dart';
import 'package:your_live/domain/interfaces/destination_storage.dart';
import 'package:your_live/domain/interfaces/stream_output_engine.dart';
import 'package:your_live/domain/models/camera_mode.dart';
import 'package:your_live/domain/models/stream_config.dart';
import 'package:your_live/domain/models/stream_destination.dart';
import 'package:your_live/domain/models/stream_platform.dart';
import 'package:your_live/domain/models/stream_telemetry.dart';
import 'package:your_live/presentation/controllers/live_controller.dart';

final class ControllableFakeEngine implements StreamOutputEngine {
  ControllableFakeEngine({
    this.supportsDual = true,
    this.autoEmitLiveOnStart = false,
  });

  final bool supportsDual;
  final bool autoEmitLiveOnStart;
  Object? startBroadcastError;

  final StreamController<EngineTelemetryEvent> telemetryController =
      StreamController<EngineTelemetryEvent>.broadcast();

  CameraMode currentMode = CameraMode.dualPip;
  PipLayoutConfig lastPipLayout = const PipLayoutConfig();
  bool muted = false;
  int previewInitCalls = 0;
  final List<int> updatedBitratesKbps = <int>[];

  @override
  bool get supportsMultiDestination => false;

  @override
  Stream<EngineTelemetryEvent> get telemetryStream =>
      telemetryController.stream;

  @override
  Future<bool> ensurePermissions() async => true;

  @override
  Future<PreviewInitResult> initializeOrUpdatePreview({
    required StreamConfig config,
    required CameraMode preferredMode,
    required PipLayoutConfig pipLayout,
    required bool isLandscape,
  }) async {
    previewInitCalls += 1;
    currentMode = (!supportsDual && preferredMode == CameraMode.dualPip)
        ? CameraMode.backOnly
        : preferredMode;
    lastPipLayout = pipLayout;
    return PreviewInitResult(
      textureId: 7,
      capabilities: DeviceCameraCapabilities(
        hasBackCamera: true,
        hasFrontCamera: true,
        supportsConcurrentCameras: supportsDual,
      ),
      activeMode: currentMode,
      previewWidth: config.resolution.widthFor(isLandscape: isLandscape),
      previewHeight: config.resolution.heightFor(isLandscape: isLandscape),
    );
  }

  @override
  Future<void> startBroadcast({
    required List<StreamDestination> destinations,
    required StreamConfig config,
    required bool isLandscape,
  }) async {
    if (startBroadcastError != null) {
      throw startBroadcastError!;
    }
    if (autoEmitLiveOnStart) {
      telemetryController.add(
        const EngineTelemetryEvent(
          type: 'status',
          phase: BroadcastPhase.live,
          bitrateBps: 4000000,
        ),
      );
    }
  }

  @override
  Future<void> stopBroadcast() async {
    telemetryController.add(
      const EngineTelemetryEvent(
        type: 'status',
        phase: BroadcastPhase.previewReady,
      ),
    );
  }

  @override
  Future<CameraMode> setCameraMode(CameraMode mode) async {
    currentMode = mode;
    return mode;
  }

  @override
  Future<void> updatePipLayout(PipLayoutConfig layout) async {
    lastPipLayout = layout;
  }

  @override
  Future<void> setMicrophoneMuted(bool value) async {
    muted = value;
  }

  @override
  Future<void> updateVideoBitrateKbps(int bitrateKbps) async {
    updatedBitratesKbps.add(bitrateKbps);
  }

  @override
  Future<void> setAppInBackground(bool inBackground) async {}

  @override
  Future<void> setKeepScreenOn(bool enabled) async {}

  @override
  Future<void> disposeEngine() async {
    await telemetryController.close();
  }
}

final class SpyDestinationStorage implements DestinationStorage {
  StreamPlatform selectedPlatform = StreamPlatform.youtube;
  StreamConfig config = const StreamConfig();
  CameraMode preferredMode = CameraMode.dualPip;
  PipLayoutConfig pip = const PipLayoutConfig();

  int saveDestinationCalls = 0;
  int saveStreamConfigCalls = 0;
  int savePipLayoutCalls = 0;

  final Map<StreamPlatform, StreamDestination> destinations = {
    for (final p in StreamPlatform.values)
      p: StreamDestination(
        id: p.id,
        platform: p,
        serverUrl: p.defaultServerUrl,
        streamKey: p == StreamPlatform.youtube ? 'yt-private-key-9876' : '',
      ),
  };

  @override
  Future<StreamDestination> loadDestination(StreamPlatform platform) async =>
      destinations[platform]!;

  @override
  Future<PipLayoutConfig> loadPipLayout() async => pip;

  @override
  Future<CameraMode> loadPreferredCameraMode() async => preferredMode;

  @override
  Future<StreamPlatform> loadSelectedPlatform() async => selectedPlatform;

  @override
  Future<StreamConfig> loadStreamConfig() async => config;

  @override
  Future<void> saveDestination(StreamDestination destination) async {
    saveDestinationCalls += 1;
    destinations[destination.platform] = destination;
  }

  @override
  Future<void> savePipLayout(PipLayoutConfig layout) async {
    savePipLayoutCalls += 1;
    pip = layout;
  }

  @override
  Future<void> savePreferredCameraMode(CameraMode mode) async {
    preferredMode = mode;
  }

  @override
  Future<void> saveSelectedPlatform(StreamPlatform platform) async {
    selectedPlatform = platform;
  }

  @override
  Future<void> saveStreamConfig(StreamConfig value) async {
    saveStreamConfigCalls += 1;
    config = value;
  }
}

final class _FakeStopwatch extends Stopwatch {
  bool _running = false;
  Duration _elapsed = Duration.zero;

  void advance(Duration delta) {
    if (_running) {
      _elapsed += delta;
    }
  }

  @override
  bool get isRunning => _running;

  @override
  Duration get elapsed => _elapsed;

  @override
  void start() => _running = true;

  @override
  void stop() => _running = false;

  @override
  void reset() => _elapsed = Duration.zero;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LiveController P0 Stabilization', () {
    test(
      'fluxo de reconexão (connecting -> reconnecting -> live) e falha terminal',
      () async {
        final engine = ControllableFakeEngine();
        final storage = SpyDestinationStorage();
        final controller = LiveController(engine: engine, storage: storage);
        addTearDown(controller.dispose);

        await controller.initialize(isLandscape: true);
        expect(controller.phase, BroadcastPhase.previewReady);

        final err = await controller.startLive();
        expect(err, isNull);
        expect(controller.phase, BroadcastPhase.connecting);

        // Queda transitória -> reconnecting (tentativa 1)
        engine.telemetryController.add(
          const EngineTelemetryEvent(
            type: 'status',
            phase: BroadcastPhase.reconnecting,
            reconnectAttempt: 1,
            message: 'Reconectando (1/5): Network unreachable',
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(controller.phase, BroadcastPhase.reconnecting);
        expect(controller.reconnectAttempt, 1);
        expect(controller.errorMessage, contains('Reconectando (1/5)'));

        // Reconexão bem-sucedida -> live (zera tentativas e limpa mensagem de erro)
        engine.telemetryController.add(
          const EngineTelemetryEvent(
            type: 'status',
            phase: BroadcastPhase.live,
            reconnectAttempt: 0,
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(controller.phase, BroadcastPhase.live);
        expect(controller.reconnectAttempt, 0);
        expect(controller.errorMessage, isNull);

        // Falha terminal após esgotar tentativas -> error
        engine.telemetryController.add(
          const EngineTelemetryEvent(
            type: 'status',
            phase: BroadcastPhase.error,
            message: 'Falha na conexão RTMP/RTMPS: Connection timed out',
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(controller.phase, BroadcastPhase.error);
        expect(controller.errorMessage, contains('Connection timed out'));
        expect(controller.liveElapsed, Duration.zero);
      },
    );

    test('onAuthError encerra sessão e exibe erro de autenticação', () async {
      final engine = ControllableFakeEngine();
      final storage = SpyDestinationStorage();
      final controller = LiveController(engine: engine, storage: storage);
      addTearDown(controller.dispose);

      await controller.initialize(isLandscape: true);
      await controller.startLive();

      engine.telemetryController.add(
        const EngineTelemetryEvent(
          type: 'status',
          phase: BroadcastPhase.error,
          message:
              'Erro de autenticação RTMP/RTMPS: verifique sua Stream Key.',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(controller.phase, BroadcastPhase.error);
      expect(controller.isLiveOrConnecting, isFalse);
      expect(controller.errorMessage, contains('verifique sua Stream Key'));
    });

    test(
      'startLive propaga PlatformException útil e sanitiza Stream Key privada',
      () async {
        final engine = ControllableFakeEngine()
          ..startBroadcastError = PlatformException(
            code: 'STREAM_ENGINE_ERROR',
            message:
                'Falha TLS em rtmps://a.rtmps.youtube.com:443/live2/yt-private-key-9876 (key=yt-private-key-9876)',
          );
        final storage = SpyDestinationStorage();
        final controller = LiveController(engine: engine, storage: storage);
        addTearDown(controller.dispose);

        await controller.initialize(isLandscape: true);
        final returnedError = await controller.startLive();

        expect(controller.phase, BroadcastPhase.error);
        expect(returnedError, isNotNull);
        expect(returnedError, contains('Falha TLS'));
        expect(returnedError!.contains('yt-private-key-9876'), isFalse);
        expect(controller.errorMessage!.contains('yt-private-key-9876'), isFalse);
      },
    );

    test('RtmpUrlBuilder.sanitizeErrorText mascara chaves inline e URLs', () {
      final cleaned = RtmpUrlBuilder.sanitizeErrorText(
        'Exception: Socket closed for rtmps://a.rtmps.youtube.com:443/live2/super-secret-9999',
        serverUrl: 'rtmps://a.rtmps.youtube.com:443/live2',
        streamKey: 'super-secret-9999',
      );
      expect(cleaned.contains('super-secret-9999'), isFalse);
      expect(cleaned, contains('••••9999'));
    });

    test('mute sincronizado entre ação local e evento nativo de áudio', () async {
      final engine = ControllableFakeEngine();
      final storage = SpyDestinationStorage();
      final controller = LiveController(engine: engine, storage: storage);
      addTearDown(controller.dispose);

      await controller.initialize(isLandscape: true);
      expect(controller.isMuted, isFalse);

      await controller.toggleMute();
      expect(controller.isMuted, isTrue);
      expect(engine.muted, isTrue);

      // Confirmação / alteração originada na camada nativa
      engine.telemetryController.add(
        const EngineTelemetryEvent(type: 'audio', isMuted: false),
      );
      await Future<void>.delayed(Duration.zero);

      expect(controller.isMuted, isFalse);
    });

    test(
      'bitrate on-the-fly atualiza engine na live e só persiste quando persist=true',
      () async {
        final engine = ControllableFakeEngine(autoEmitLiveOnStart: true);
        final storage = SpyDestinationStorage();
        final controller = LiveController(engine: engine, storage: storage);
        addTearDown(controller.dispose);

        await controller.initialize(isLandscape: true);
        await controller.startLive();
        await Future<void>.delayed(Duration.zero);
        expect(controller.phase, BroadcastPhase.live);

        await controller.updateStreamConfig(
          controller.streamConfig.copyWith(videoBitrateKbps: 5000),
          persist: false,
        );
        expect(storage.saveStreamConfigCalls, 0);
        expect(engine.updatedBitratesKbps, contains(5000));

        await controller.updateStreamConfig(
          controller.streamConfig.copyWith(videoBitrateKbps: 5500),
          persist: true,
        );
        expect(storage.saveStreamConfigCalls, 1);
        expect(storage.config.clampedBitrateKbps, 5500);
        expect(engine.updatedBitratesKbps.last, 5500);
      },
    );

    test(
      'fallback dinâmico de hardware respeita modo front em vez de back hardcoded',
      () async {
        final engine = ControllableFakeEngine();
        final storage = SpyDestinationStorage();
        final controller = LiveController(engine: engine, storage: storage);
        addTearDown(controller.dispose);

        await controller.initialize(isLandscape: true);
        expect(controller.cameraMode, CameraMode.dualPip);

        engine.telemetryController.add(
          const EngineTelemetryEvent(
            type: 'hardware_warning',
            activeCameraMode: 'front',
            effectiveCaptureNote:
                'Câmera traseira desconectada; mantendo frontal ativa.',
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(controller.cameraMode, CameraMode.frontOnly);
        expect(
          controller.hardwareBannerNote,
          'Câmera traseira desconectada; mantendo frontal ativa.',
        );
      },
    );

    testWidgets(
      'ValueNotifiers granulares (bitrate, elapsed e pipLayout) não disparam notifyListeners global',
      (tester) async {
        final engine = ControllableFakeEngine(autoEmitLiveOnStart: true);
        final storage = SpyDestinationStorage();
        final fakeStopwatch = _FakeStopwatch();
        final controller = LiveController(
          engine: engine,
          storage: storage,
          liveStopwatch: fakeStopwatch,
        );
        addTearDown(controller.dispose);

        await controller.initialize(isLandscape: true);
        await controller.startLive();
        await tester.pump();
        expect(controller.phase, BroadcastPhase.live);

        var globalNotifications = 0;
        controller.addListener(() {
          globalNotifications += 1;
        });

        // 1. Eventos de bitrate a 1Hz
        engine.telemetryController.add(
          const EngineTelemetryEvent(type: 'bitrate', bitrateBps: 4650000),
        );
        await tester.pump();
        expect(controller.bitrateNotifier.value, 4650);
        expect(globalNotifications, 0);

        // 2. Tick do cronômetro da live (elapsedNotifier)
        fakeStopwatch.advance(const Duration(seconds: 2));
        await tester.pump(const Duration(seconds: 2));
        expect(controller.elapsedNotifier.value, const Duration(seconds: 2));
        expect(globalNotifications, 0);

        // 3. Arraste 60Hz do PiP e preview de escala PiP
        controller.dragPipByNormalizedDelta(-0.08, -0.05);
        await controller.updatePipScale(0.34, persist: false);
        expect(controller.pipLayoutNotifier.value.corner, PipCornerPreset.custom);
        expect(controller.pipLayoutNotifier.value.scale, closeTo(0.34, 0.001));
        expect(storage.savePipLayoutCalls, 0);
        expect(globalNotifications, 0);
      },
    );
  });
}
