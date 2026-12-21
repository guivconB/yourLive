import 'dart:async';

import 'package:flutter/services.dart';

import '../../domain/interfaces/stream_output_engine.dart';
import '../../domain/models/camera_mode.dart';
import '../../domain/models/stream_config.dart';
import '../../domain/models/stream_destination.dart';
import '../../domain/models/stream_telemetry.dart';

/// Implementação Android nativa via `MethodChannel` + `EventChannel` + `TextureRegistry`,
/// conectada ao `StreamingForegroundService` (`RootEncoder 2.8.2` + compositor OpenGL Dual Camera).
final class AndroidRootEncoderEngine implements StreamOutputEngine {
  AndroidRootEncoderEngine();

  static const MethodChannel _methodChannel = MethodChannel(
    'com.yourlive.app/stream_methods',
  );
  static const EventChannel _eventChannel = EventChannel(
    'com.yourlive.app/stream_events',
  );

  Stream<EngineTelemetryEvent>? _telemetryBroadcast;

  @override
  bool get supportsMultiDestination => false;

  @override
  Stream<EngineTelemetryEvent> get telemetryStream {
    return _telemetryBroadcast ??= _eventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map(
          (event) =>
              EngineTelemetryEvent.fromMap(event as Map<Object?, Object?>),
        )
        .asBroadcastStream();
  }

  @override
  Future<bool> ensurePermissions() async {
    final granted = await _methodChannel.invokeMethod<bool>(
      'ensurePermissions',
    );
    return granted ?? false;
  }

  @override
  Future<PreviewInitResult> initializeOrUpdatePreview({
    required StreamConfig config,
    required CameraMode preferredMode,
    required PipLayoutConfig pipLayout,
    required bool isLandscape,
    required int displayRotationDegrees,
  }) async {
    final raw = await _methodChannel.invokeMapMethod<Object?, Object?>(
      'initializeOrUpdatePreview',
      {
        ...config.toMap(isLandscape: isLandscape),
        'preferredMode': preferredMode.id,
        'pipLayout': pipLayout.toMap(),
        'displayRotationDegrees': displayRotationDegrees,
      },
    );

    if (raw == null) {
      throw StateError('Falha ao inicializar engine nativa de vídeo.');
    }

    final capMap = (raw['capabilities'] as Map<Object?, Object?>?) ?? const {};
    final capabilities = DeviceCameraCapabilities.fromMap(capMap);
    final activeMode = CameraMode.fromId(raw['activeMode'] as String?);

    return PreviewInitResult(
      textureId: (raw['textureId'] as num).toInt(),
      capabilities: capabilities,
      activeMode: activeMode,
      previewWidth:
          (raw['previewWidth'] as num?)?.toInt() ??
          config.resolution.widthFor(isLandscape: isLandscape),
      previewHeight:
          (raw['previewHeight'] as num?)?.toInt() ??
          config.resolution.heightFor(isLandscape: isLandscape),
      effectiveCaptureNote: raw['effectiveCaptureNote'] as String?,
    );
  }

  @override
  Future<void> startBroadcast({
    required List<StreamDestination> destinations,
    required StreamConfig config,
    required bool isLandscape,
    required int displayRotationDegrees,
  }) async {
    final activeDestinations = destinations.where((d) => d.enabled).toList();
    if (activeDestinations.isEmpty) {
      throw ArgumentError('Nenhum destino de transmissão habilitado.');
    }
    if (!supportsMultiDestination && activeDestinations.length > 1) {
      throw UnsupportedError(
        'O engine atual suporta 1 destino ativo por vez. Ative um engine MultiStream para múltiplos destinos.',
      );
    }

    final primary = activeDestinations.first;
    await _methodChannel.invokeMethod<void>('startBroadcast', {
      'url': primary.fullEndpoint,
      'platformLabel': primary.platform.label,
      ...config.toMap(isLandscape: isLandscape),
      'displayRotationDegrees': displayRotationDegrees,
    });
  }

  @override
  Future<void> stopBroadcast() async {
    await _methodChannel.invokeMethod<void>('stopBroadcast');
  }

  @override
  Future<CameraMode> setCameraMode(CameraMode mode) async {
    final applied = await _methodChannel.invokeMethod<String>('setCameraMode', {
      'mode': mode.id,
    });
    return CameraMode.fromId(applied ?? mode.id);
  }

  @override
  Future<void> updatePipLayout(PipLayoutConfig layout) async {
    await _methodChannel.invokeMethod<void>('updatePipLayout', layout.toMap());
  }

  @override
  Future<void> setMicrophoneMuted(bool muted) async {
    await _methodChannel.invokeMethod<void>('setMicrophoneMuted', {
      'muted': muted,
    });
  }

  @override
  Future<void> updateVideoBitrateKbps(int bitrateKbps) async {
    await _methodChannel.invokeMethod<void>('updateVideoBitrate', {
      'videoBitrateBps': bitrateKbps * 1000,
    });
  }

  @override
  Future<void> setAppInBackground(bool inBackground) async {
    await _methodChannel.invokeMethod<void>('setAppInBackground', {
      'inBackground': inBackground,
    });
  }

  @override
  Future<void> setKeepScreenOn(bool enabled) async {
    await _methodChannel.invokeMethod<void>('setKeepScreenOn', {
      'enabled': enabled,
    });
  }

  @override
  Future<void> disposeEngine() async {
    await _methodChannel.invokeMethod<void>('disposeEngine');
  }
}
