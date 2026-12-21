import '../models/camera_mode.dart';
import '../models/stream_config.dart';
import '../models/stream_destination.dart';
import '../models/stream_platform.dart';

/// Contrato de persistência local (Stream Keys criptografadas + preferências de estúdio).
abstract interface class DestinationStorage {
  Future<StreamPlatform> loadSelectedPlatform();
  Future<void> saveSelectedPlatform(StreamPlatform platform);

  Future<StreamDestination> loadDestination(StreamPlatform platform);
  Future<void> saveDestination(StreamDestination destination);

  Future<StreamConfig> loadStreamConfig();
  Future<void> saveStreamConfig(StreamConfig config);

  Future<CameraMode> loadPreferredCameraMode();
  Future<void> savePreferredCameraMode(CameraMode mode);

  Future<PipLayoutConfig> loadPipLayout();
  Future<void> savePipLayout(PipLayoutConfig layout);
}
