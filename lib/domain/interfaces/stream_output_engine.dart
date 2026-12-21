import '../models/camera_mode.dart';
import '../models/stream_config.dart';
import '../models/stream_destination.dart';
import '../models/stream_telemetry.dart';

/// Resultado da inicialização do preview nativo (GPU Texture + capacidades de hardware).
final class PreviewInitResult {
  const PreviewInitResult({
    required this.textureId,
    required this.capabilities,
    required this.activeMode,
    required this.previewWidth,
    required this.previewHeight,
    this.effectiveCaptureNote,
  });

  final int textureId;
  final DeviceCameraCapabilities capabilities;
  final CameraMode activeMode;
  final int previewWidth;
  final int previewHeight;
  final String? effectiveCaptureNote;
}

/// Contrato desacoplado da camada de saída de vídeo/áudio.
///
/// Projetado para permitir substituição transparente entre:
/// - `AndroidRootEncoderEngine` (MVP: single RTMP/RTMPS via RootEncoder `GenericStream`)
/// - Futuro `AndroidMultiStreamEngine` (RootEncoder `MultiStream` para YouTube + Twitch + Kick simultâneos)
/// - Futuro `ExternalRelayStreamEngine` (envio único para servidor relay externo)
abstract interface class StreamOutputEngine {
  /// Stream reativa de eventos da camada nativa (status, bitrate real, reconexões, erros).
  Stream<EngineTelemetryEvent> get telemetryStream;

  /// Indica se esta implementação aceita múltiplos destinos simultâneos.
  bool get supportsMultiDestination;

  /// Solicita permissões nativas obrigatórias (`CAMERA`, `RECORD_AUDIO`, `POST_NOTIFICATIONS`).
  Future<bool> ensurePermissions();

  /// Inicializa ou reconfigura o pipeline de captura e retorna o `textureId` da GPU para o Flutter.
  Future<PreviewInitResult> initializeOrUpdatePreview({
    required StreamConfig config,
    required CameraMode preferredMode,
    required PipLayoutConfig pipLayout,
    required bool isLandscape,
    required int displayRotationDegrees,
  });

  /// Inicia a transmissão ao vivo (promove o `StreamingForegroundService` com `camera|microphone` + WakeLock).
  /// Recebe `List<StreamDestination>` desde já para compatibilidade direta com multistream futuro.
  Future<void> startBroadcast({
    required List<StreamDestination> destinations,
    required StreamConfig config,
    required bool isLandscape,
    required int displayRotationDegrees,
  });

  /// Encerra a transmissão ao vivo e rebaixa o Foreground Service mantendo o preview local ativo.
  Future<void> stopBroadcast();

  /// Alterna o modo de câmera (`dualPip`, `backOnly`, `frontOnly`) ao vivo (hot-swap sem derrubar o RTMP).
  Future<CameraMode> setCameraMode(CameraMode mode);

  /// Atualiza layout do Picture-in-Picture em tempo real no compositor OpenGL (inverter, canto, posição livre, escala).
  Future<void> updatePipLayout(PipLayoutConfig layout);

  /// Ativa ou desativa mute do microfone sem interromper a trilha AAC.
  Future<void> setMicrophoneMuted(bool muted);

  /// Ajusta o bitrate de vídeo H.264 em tempo real durante a transmissão.
  Future<void> updateVideoBitrateKbps(int bitrateKbps);

  /// Notifica mudança de visibilidade do app para manter a stream viva em background/tela bloqueada.
  Future<void> setAppInBackground(bool inBackground);

  /// Mantém ou libera a flag de tela acesa (`FLAG_KEEP_SCREEN_ON`).
  Future<void> setKeepScreenOn(bool enabled);

  /// Libera recursos nativos quando o app é encerrado por completo.
  Future<void> disposeEngine();
}
