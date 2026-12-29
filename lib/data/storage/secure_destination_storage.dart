import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/interfaces/destination_storage.dart';
import '../../domain/models/camera_mode.dart';
import '../../domain/models/stream_config.dart';
import '../../domain/models/stream_destination.dart';
import '../../domain/models/stream_platform.dart';

/// Armazena Stream Keys criptografadas via Keystore do Android (`FlutterSecureStorage`)
/// e preferências não sensíveis de codificação/layout via `SharedPreferences`.
final class SecureDestinationStorage implements DestinationStorage {
  SecureDestinationStorage({FlutterSecureStorage? secureStorage})
    : _secureStorage =
          secureStorage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(resetOnError: true),
          );

  final FlutterSecureStorage _secureStorage;
  Future<SharedPreferences>? _prefsFuture;

  Future<SharedPreferences> get _prefs =>
      _prefsFuture ??= SharedPreferences.getInstance();

  static const String _kSelectedPlatform = 'studio.selected_platform';
  static const String _kResolution = 'studio.resolution';
  static const String _kFps = 'studio.fps';
  static const String _kBitrateKbps = 'studio.bitrate_kbps';
  static const String _kCameraMode = 'studio.camera_mode';
  static const String _kPipFrontInPip = 'studio.pip_front_in_pip';
  static const String _kPipCorner = 'studio.pip_corner';
  static const String _kPipNormX = 'studio.pip_norm_x';
  static const String _kPipNormY = 'studio.pip_norm_y';
  static const String _kPipScale = 'studio.pip_scale';
  static const String _kPipMirrorFront = 'studio.pip_mirror_front';

  static String _serverUrlKey(StreamPlatform p) => 'dest.${p.id}.server_url';
  static String _streamKeySecretKey(StreamPlatform p) =>
      'dest.${p.id}.stream_key_secret';

  @override
  Future<StreamPlatform> loadSelectedPlatform() async {
    final prefs = await _prefs;
    return StreamPlatform.fromId(prefs.getString(_kSelectedPlatform));
  }

  @override
  Future<void> saveSelectedPlatform(StreamPlatform platform) async {
    final prefs = await _prefs;
    await prefs.setString(_kSelectedPlatform, platform.id);
  }

  @override
  Future<StreamDestination> loadDestination(StreamPlatform platform) async {
    final prefs = await _prefs;
    final savedUrl = prefs.getString(_serverUrlKey(platform));
    String savedKey = '';
    try {
      savedKey =
          await _secureStorage.read(key: _streamKeySecretKey(platform)) ?? '';
    } catch (_) {
      // Em caso raro de invalidação do Keystore após reinstalação/backup,
      // limpa a chave corrompida de forma segura sem quebrar a inicialização.
      await _secureStorage.delete(key: _streamKeySecretKey(platform));
    }

    var resolvedUrl = (savedUrl != null && savedUrl.trim().isNotEmpty)
        ? savedUrl.trim()
        : platform.defaultServerUrl;

    // Migra URL antiga do YouTube sem porta :443 para o endpoint RTMPS oficial com :443.
    if (platform == StreamPlatform.youtube &&
        resolvedUrl.toLowerCase() == 'rtmps://a.rtmps.youtube.com/live2') {
      resolvedUrl = platform.defaultServerUrl;
    }

    return StreamDestination(
      id: platform.id,
      platform: platform,
      serverUrl: resolvedUrl,
      streamKey: savedKey,
    );
  }

  @override
  Future<void> saveDestination(StreamDestination destination) async {
    final prefs = await _prefs;
    await Future.wait<void>([
      prefs.setString(
        _serverUrlKey(destination.platform),
        destination.serverUrl.trim(),
      ),
      _secureStorage.write(
        key: _streamKeySecretKey(destination.platform),
        value: destination.streamKey.trim(),
      ),
    ]);
  }

  @override
  Future<StreamConfig> loadStreamConfig() async {
    final prefs = await _prefs;
    final res = StreamResolution.fromId(prefs.getString(_kResolution));
    final fps = prefs.getInt(_kFps) == 60 ? 60 : 30;
    final bitrate = prefs.getInt(_kBitrateKbps) ?? 4000;
    return StreamConfig(resolution: res, fps: fps, videoBitrateKbps: bitrate);
  }

  @override
  Future<void> saveStreamConfig(StreamConfig config) async {
    final prefs = await _prefs;
    await Future.wait<void>([
      prefs.setString(_kResolution, config.resolution.id),
      prefs.setInt(_kFps, config.fps),
      prefs.setInt(_kBitrateKbps, config.clampedBitrateKbps),
    ]);
  }

  @override
  Future<CameraMode> loadPreferredCameraMode() async {
    final prefs = await _prefs;
    return CameraMode.fromId(prefs.getString(_kCameraMode));
  }

  @override
  Future<void> savePreferredCameraMode(CameraMode mode) async {
    final prefs = await _prefs;
    await prefs.setString(_kCameraMode, mode.id);
  }

  @override
  Future<PipLayoutConfig> loadPipLayout() async {
    final prefs = await _prefs;
    final corner = PipCornerPreset.fromId(prefs.getString(_kPipCorner));
    return PipLayoutConfig(
      isFrontInPip: prefs.getBool(_kPipFrontInPip) ?? true,
      corner: corner,
      normX: prefs.getDouble(_kPipNormX) ?? corner.normX,
      normY: prefs.getDouble(_kPipNormY) ?? corner.normY,
      scale: (prefs.getDouble(_kPipScale) ?? 0.28).clamp(0.20, 0.42),
      mirrorFront: prefs.getBool(_kPipMirrorFront) ?? true,
    );
  }

  @override
  Future<void> savePipLayout(PipLayoutConfig layout) async {
    final prefs = await _prefs;
    await Future.wait<void>([
      prefs.setBool(_kPipFrontInPip, layout.isFrontInPip),
      prefs.setString(_kPipCorner, layout.corner.id),
      prefs.setDouble(_kPipNormX, layout.normX),
      prefs.setDouble(_kPipNormY, layout.normY),
      prefs.setDouble(_kPipScale, layout.scale),
      prefs.setBool(_kPipMirrorFront, layout.mirrorFront),
    ]);
  }
}
