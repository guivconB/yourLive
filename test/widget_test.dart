import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:your_live/app.dart';
import 'package:your_live/core/utils/rtmp_url_builder.dart';
import 'package:your_live/domain/interfaces/destination_storage.dart';
import 'package:your_live/domain/interfaces/stream_output_engine.dart';
import 'package:your_live/domain/models/camera_mode.dart';
import 'package:your_live/domain/models/stream_config.dart';
import 'package:your_live/domain/models/stream_destination.dart';
import 'package:your_live/domain/models/stream_platform.dart';
import 'package:your_live/domain/models/stream_telemetry.dart';
import 'package:your_live/presentation/widgets/settings_sheet.dart';

final class FakeStreamEngine implements StreamOutputEngine {
  FakeStreamEngine({this.supportsDual = true});

  final bool supportsDual;
  final StreamController<EngineTelemetryEvent> telemetryController =
      StreamController<EngineTelemetryEvent>.broadcast();

  CameraMode currentMode = CameraMode.dualPip;
  PipLayoutConfig lastPipLayout = const PipLayoutConfig();
  bool muted = false;
  int previewInitCalls = 0;
  bool? lastBroadcastLandscape;
  int? lastBroadcastWidth;
  int? lastBroadcastHeight;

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
      textureId: 1,
      capabilities: DeviceCameraCapabilities(
        hasBackCamera: true,
        hasFrontCamera: true,
        supportsConcurrentCameras: supportsDual,
        fallbackReason: supportsDual
            ? null
            : 'Hardware sem suporte a câmera concorrente.',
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
    lastBroadcastLandscape = isLandscape;
    lastBroadcastWidth = config.resolution.widthFor(isLandscape: isLandscape);
    lastBroadcastHeight = config.resolution.heightFor(isLandscape: isLandscape);
    telemetryController.add(
      const EngineTelemetryEvent(
        type: 'status',
        phase: BroadcastPhase.live,
        bitrateBps: 4100000,
      ),
    );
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
  Future<void> updateVideoBitrateKbps(int bitrateKbps) async {}

  @override
  Future<void> setAppInBackground(bool inBackground) async {}

  @override
  Future<void> setKeepScreenOn(bool enabled) async {}

  @override
  Future<void> disposeEngine() async {
    await telemetryController.close();
  }
}

final class InMemoryDestinationStorage implements DestinationStorage {
  StreamPlatform selectedPlatform = StreamPlatform.youtube;
  StreamConfig config = const StreamConfig();
  CameraMode preferredMode = CameraMode.dualPip;
  PipLayoutConfig pip = const PipLayoutConfig();
  int saveDestinationCalls = 0;

  final Map<StreamPlatform, StreamDestination> destinations = {
    for (final p in StreamPlatform.values)
      p: StreamDestination(
        id: p.id,
        platform: p,
        serverUrl: p.defaultServerUrl,
        streamKey: p == StreamPlatform.youtube
            ? 'mock-youtube-stream-key-0000'
            : '',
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
    config = value;
  }
}

void main() {
  group('RtmpUrlBuilder', () {
    test('combina URL RTMPS e Stream Key e mascara segredo', () {
      const url = 'rtmps://a.rtmps.youtube.com/live2/';
      const key = 'abcd-1234-efgh-5678';

      expect(RtmpUrlBuilder.validateServerUrl(url), isNull);
      expect(
        RtmpUrlBuilder.buildFullEndpoint(serverUrl: url, streamKey: key),
        'rtmps://a.rtmps.youtube.com/live2/abcd-1234-efgh-5678',
      );
      expect(
        RtmpUrlBuilder.maskEndpoint(serverUrl: url, streamKey: key),
        'rtmps://a.rtmps.youtube.com/live2/••••••••5678',
      );
    });

    test('rejeita esquemas inválidos', () {
      expect(
        RtmpUrlBuilder.validateServerUrl('https://youtube.com/live'),
        isNotNull,
      );
    });

    test(
      'usa RTMPS porta 443 como padrão no YouTube e limpa espaços/URL duplicada na chave',
      () {
        expect(
          StreamPlatform.youtube.defaultServerUrl,
          'rtmps://a.rtmps.youtube.com:443/live2',
        );
        expect(
          RtmpUrlBuilder.buildFullEndpoint(
            serverUrl: StreamPlatform.youtube.defaultServerUrl,
            streamKey: ' abcd-1234 \n efgh-5678 ',
          ),
          'rtmps://a.rtmps.youtube.com:443/live2/abcd-1234efgh-5678',
        );
        expect(
          RtmpUrlBuilder.buildFullEndpoint(
            serverUrl: StreamPlatform.youtube.defaultServerUrl,
            streamKey:
                'rtmps://a.rtmps.youtube.com:443/live2/abcd-1234-efgh-5678',
          ),
          'rtmps://a.rtmps.youtube.com:443/live2/abcd-1234-efgh-5678',
        );
      },
    );
  });

  testWidgets('Modo Dual PiP permite inverter câmeras e iniciar live', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final engine = FakeStreamEngine(supportsDual: true);
    final storage = InMemoryDestinationStorage();

    await tester.pumpWidget(YourLiveApp(engine: engine, storage: storage));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('CONTROLE DE ESTÚDIO'), findsOneWidget);
    expect(find.text('Dual (PiP)'), findsOneWidget);
    expect(engine.lastPipLayout.isFrontInPip, isTrue);

    await tester.tap(find.text('Inverter Fundo ↔ PiP'));
    await tester.pump();
    expect(engine.lastPipLayout.isFrontInPip, isFalse);

    await tester.tap(find.text('Iniciar Live'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('AO VIVO'), findsOneWidget);
    expect(find.text('4100 kbps'), findsOneWidget);
  });

  testWidgets('Fallback gracioso quando hardware não suporta Dual Camera', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final engine = FakeStreamEngine(supportsDual: false);
    final storage = InMemoryDestinationStorage();

    await tester.pumpWidget(YourLiveApp(engine: engine, storage: storage));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.text('Hardware sem suporte a câmera concorrente.'),
      findsOneWidget,
    );
    expect(find.text('Alternar para Frontal (Hot-Swap)'), findsOneWidget);
  });

  testWidgets(
    'Adapta retrato e paisagem na live e evita recriar preview ao vivo',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final engine = FakeStreamEngine(supportsDual: true);
      final storage = InMemoryDestinationStorage();

      await tester.pumpWidget(YourLiveApp(engine: engine, storage: storage));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.textContaining('9:16'), findsOneWidget);

      // Simula girar o aparelho para paisagem (deitado)
      tester.view.physicalSize = const Size(844, 390);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));

      expect(find.textContaining('16:9'), findsOneWidget);

      final startLiveFinder = find.text('Iniciar Live');
      await tester.ensureVisible(startLiveFinder);
      await tester.pump();
      await tester.tap(startLiveFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(engine.lastBroadcastLandscape, isTrue);
      expect(engine.lastBroadcastWidth, 1280);
      expect(engine.lastBroadcastHeight, 720);

      // Girar durante a live não deve recriar a superfície EGL de preview
      final callsBeforeRotate = engine.previewInitCalls;
      tester.view.physicalSize = const Size(390, 844);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(engine.previewInitCalls, callsBeforeRotate);
    },
  );

  group('SettingsSheet P0 Stabilization', () {
    testWidgets(
      'anexa scrollController da DraggableScrollableSheet e aplica debounce + flush na Stream Key',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final engine = FakeStreamEngine(supportsDual: true);
        final storage = InMemoryDestinationStorage();

        await tester.pumpWidget(YourLiveApp(engine: engine, storage: storage));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Abre a bottom sheet compacta (< 700dp -> DraggableScrollableSheet)
        await tester.tap(
          find.byTooltip('Destinos RTMP, Stream Key e Qualidade'),
        );
        await tester.pumpAndSettle();

        final sheet = tester.widget<SettingsSheet>(find.byType(SettingsSheet));
        final listView = tester.widget<ListView>(
          find.descendant(
            of: find.byType(SettingsSheet),
            matching: find.byType(ListView),
          ),
        );
        expect(sheet.scrollController, isNotNull);
        expect(listView.controller, same(sheet.scrollController));
        expect(sheet.scrollController!.hasClients, isTrue);

        final settingsScrollable = find
            .descendant(
              of: find.byType(SettingsSheet),
              matching: find.byType(Scrollable),
            )
            .first;

        // Digitação rápida não deve gravar no Keystore a cada tecla antes de 400ms
        final keyField = find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              w.decoration?.labelText == 'Stream Key (YouTube)',
        );
        await tester.scrollUntilVisible(
          keyField,
          120,
          scrollable: settingsScrollable,
        );
        await tester.enterText(keyField, 'yt-step-1');
        await tester.pump(const Duration(milliseconds: 120));
        await tester.enterText(keyField, 'yt-step-2');
        await tester.pump(const Duration(milliseconds: 120));
        expect(storage.saveDestinationCalls, 0);

        // Após os 400ms de debounce, grava uma única vez
        await tester.pump(const Duration(milliseconds: 410));
        expect(storage.saveDestinationCalls, 1);
        expect(
          storage.destinations[StreamPlatform.youtube]!.streamKey,
          'yt-step-2',
        );

        // Flush imediato ao trocar de plataforma antes do debounce expirar
        await tester.enterText(keyField, 'yt-before-switch');
        await tester.pump(const Duration(milliseconds: 100));
        expect(storage.saveDestinationCalls, 1);

        final twitchChip = find.widgetWithText(ChoiceChip, 'Twitch');
        await tester.scrollUntilVisible(
          twitchChip,
          -120,
          scrollable: settingsScrollable,
        );
        await tester.tap(twitchChip);
        await tester.pumpAndSettle();
        expect(storage.saveDestinationCalls, 2);
        expect(
          storage.destinations[StreamPlatform.youtube]!.streamKey,
          'yt-before-switch',
        );

        // Flush imediato ao fechar o modal antes do debounce expirar
        final twitchKeyField = find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              w.decoration?.labelText == 'Stream Key (Twitch)',
        );
        await tester.scrollUntilVisible(
          twitchKeyField,
          120,
          scrollable: settingsScrollable,
        );
        await tester.enterText(twitchKeyField, 'twitch-key-on-close');
        await tester.pump(const Duration(milliseconds: 80));
        expect(storage.saveDestinationCalls, 2);

        await tester.tap(find.byIcon(Icons.close_rounded));
        await tester.pumpAndSettle();
        expect(storage.saveDestinationCalls, 3);
        expect(
          storage.destinations[StreamPlatform.twitch]!.streamKey,
          'twitch-key-on-close',
        );
      },
    );
  });
}
