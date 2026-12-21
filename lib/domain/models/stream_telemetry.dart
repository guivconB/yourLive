/// Estados do ciclo de vida da transmissão RTMP/RTMPS.
enum BroadcastPhase {
  idle(label: 'Iniciando câmera'),
  previewReady(label: 'Pronto'),
  connecting(label: 'Conectando'),
  live(label: 'Ao Vivo'),
  reconnecting(label: 'Reconectando'),
  stopping(label: 'Encerrando'),
  error(label: 'Erro');

  const BroadcastPhase({required this.label});

  final String label;

  bool get isActiveSession =>
      this == BroadcastPhase.connecting ||
      this == BroadcastPhase.live ||
      this == BroadcastPhase.reconnecting;
}

/// Eventos enviados pela camada nativa Kotlin (RootEncoder + ForegroundService) via EventChannel.
final class EngineTelemetryEvent {
  const EngineTelemetryEvent({
    required this.type,
    this.phase,
    this.bitrateBps,
    this.message,
    this.reconnectAttempt,
    this.isMuted,
    this.activeCameraMode,
    this.effectiveCaptureNote,
  });

  final String type;
  final BroadcastPhase? phase;
  final int? bitrateBps;
  final String? message;
  final int? reconnectAttempt;
  final bool? isMuted;
  final String? activeCameraMode;
  final String? effectiveCaptureNote;

  factory EngineTelemetryEvent.fromMap(Map<Object?, Object?> map) {
    final type = map['type'] as String? ?? 'unknown';
    final phaseStr = map['phase'] as String?;
    final phase = switch (phaseStr) {
      'idle' => BroadcastPhase.idle,
      'previewReady' => BroadcastPhase.previewReady,
      'connecting' => BroadcastPhase.connecting,
      'live' => BroadcastPhase.live,
      'reconnecting' => BroadcastPhase.reconnecting,
      'stopping' => BroadcastPhase.stopping,
      'error' => BroadcastPhase.error,
      _ => null,
    };
    return EngineTelemetryEvent(
      type: type,
      phase: phase,
      bitrateBps: (map['bitrateBps'] as num?)?.toInt(),
      message: map['message'] as String?,
      reconnectAttempt: (map['reconnectAttempt'] as num?)?.toInt(),
      isMuted: map['isMuted'] as bool?,
      activeCameraMode: map['activeCameraMode'] as String?,
      effectiveCaptureNote: map['effectiveCaptureNote'] as String?,
    );
  }
}
