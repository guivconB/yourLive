/// Modos de operação de captura de câmera.
enum CameraMode {
  /// Ambas as câmeras simultâneas compostas via OpenGL ES (Fundo + Janela PiP).
  dualPip(id: 'dual', label: 'Dual (PiP)', shortLabel: 'DUAL'),

  /// Somente câmera traseira principal.
  backOnly(id: 'back', label: 'Só Traseira', shortLabel: 'TRASEIRA'),

  /// Somente câmera frontal.
  frontOnly(id: 'front', label: 'Só Frontal', shortLabel: 'FRONTAL');

  const CameraMode({
    required this.id,
    required this.label,
    required this.shortLabel,
  });

  final String id;
  final String label;
  final String shortLabel;

  static CameraMode fromId(String? id) {
    return CameraMode.values.firstWhere(
      (m) => m.id == id,
      orElse: () => CameraMode.dualPip,
    );
  }
}

/// Presets dos 4 cantos + posição livre (arrastável) para a janela Picture-in-Picture.
/// Coordenadas normalizadas (0.0 a 1.0) representam a posição do canto superior-esquerdo
/// da janela PiP dentro da margem útil, sincronizadas direto no compositor OpenGL.
enum PipCornerPreset {
  topLeft(id: 'top_left', label: 'Sup. Esq.', normX: 0.04, normY: 0.06),
  topRight(id: 'top_right', label: 'Sup. Dir.', normX: 0.68, normY: 0.06),
  bottomLeft(id: 'bottom_left', label: 'Inf. Esq.', normX: 0.04, normY: 0.64),
  bottomRight(id: 'bottom_right', label: 'Inf. Dir.', normX: 0.68, normY: 0.64),
  custom(id: 'custom', label: 'Livre', normX: 0.68, normY: 0.64);

  const PipCornerPreset({
    required this.id,
    required this.label,
    required this.normX,
    required this.normY,
  });

  final String id;
  final String label;
  final double normX;
  final double normY;

  static PipCornerPreset fromId(String? id) {
    return PipCornerPreset.values.firstWhere(
      (c) => c.id == id,
      orElse: () => PipCornerPreset.bottomRight,
    );
  }
}

/// Estado completo da composição Picture-in-Picture enviado ao OpenGL nativo.
final class PipLayoutConfig {
  const PipLayoutConfig({
    this.isFrontInPip = true,
    this.corner = PipCornerPreset.bottomRight,
    this.normX = 0.68,
    this.normY = 0.64,
    this.scale = 0.28,
    this.mirrorFront = true,
  });

  /// Quando `true`: câmera traseira em tela cheia + frontal na janelinha PiP.
  /// Quando `false`: câmera frontal em tela cheia + traseira na janelinha PiP.
  final bool isFrontInPip;
  final PipCornerPreset corner;

  /// Posição normalizada (0.0..1.0) da janela PiP no frame de saída.
  final double normX;
  final double normY;

  /// Escala relativa da largura da janela PiP (0.20..0.42 do frame).
  final double scale;

  /// Espelha horizontalmente a câmera frontal para movimentos naturais.
  final bool mirrorFront;

  Map<String, Object> toMap() => {
    'isFrontInPip': isFrontInPip,
    'corner': corner.id,
    'normX': normX,
    'normY': normY,
    'scale': scale,
    'mirrorFront': mirrorFront,
  };

  PipLayoutConfig copyWith({
    bool? isFrontInPip,
    PipCornerPreset? corner,
    double? normX,
    double? normY,
    double? scale,
    bool? mirrorFront,
  }) {
    return PipLayoutConfig(
      isFrontInPip: isFrontInPip ?? this.isFrontInPip,
      corner: corner ?? this.corner,
      normX: normX ?? this.normX,
      normY: normY ?? this.normY,
      scale: scale ?? this.scale,
      mirrorFront: mirrorFront ?? this.mirrorFront,
    );
  }
}

/// Capacidades reais de hardware detectadas via `CameraManager.getConcurrentCameraIds()`.
final class DeviceCameraCapabilities {
  const DeviceCameraCapabilities({
    required this.hasBackCamera,
    required this.hasFrontCamera,
    required this.supportsConcurrentCameras,
    this.backCameraId,
    this.frontCameraId,
    this.maxConcurrentWidth = 1280,
    this.maxConcurrentHeight = 720,
    this.maxConcurrentFps = 30,
    this.fallbackReason,
  });

  const DeviceCameraCapabilities.unknown()
    : hasBackCamera = true,
      hasFrontCamera = true,
      supportsConcurrentCameras = false,
      backCameraId = null,
      frontCameraId = null,
      maxConcurrentWidth = 1280,
      maxConcurrentHeight = 720,
      maxConcurrentFps = 30,
      fallbackReason = null;

  final bool hasBackCamera;
  final bool hasFrontCamera;
  final bool supportsConcurrentCameras;
  final String? backCameraId;
  final String? frontCameraId;
  final int maxConcurrentWidth;
  final int maxConcurrentHeight;
  final int maxConcurrentFps;
  final String? fallbackReason;

  bool get canSwitchSingleCamera => hasBackCamera && hasFrontCamera;

  factory DeviceCameraCapabilities.fromMap(Map<Object?, Object?> map) {
    return DeviceCameraCapabilities(
      hasBackCamera: map['hasBackCamera'] as bool? ?? true,
      hasFrontCamera: map['hasFrontCamera'] as bool? ?? false,
      supportsConcurrentCameras:
          map['supportsConcurrentCameras'] as bool? ?? false,
      backCameraId: map['backCameraId'] as String?,
      frontCameraId: map['frontCameraId'] as String?,
      maxConcurrentWidth: (map['maxConcurrentWidth'] as num?)?.toInt() ?? 1280,
      maxConcurrentHeight: (map['maxConcurrentHeight'] as num?)?.toInt() ?? 720,
      maxConcurrentFps: (map['maxConcurrentFps'] as num?)?.toInt() ?? 30,
      fallbackReason: map['fallbackReason'] as String?,
    );
  }
}
