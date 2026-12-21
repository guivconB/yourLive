/// Resoluções suportadas no MVP.
enum StreamResolution {
  p720(id: '720p', label: '720p HD', longSide: 1280, shortSide: 720),
  p1080(id: '1080p', label: '1080p Full HD', longSide: 1920, shortSide: 1080);

  const StreamResolution({
    required this.id,
    required this.label,
    required this.longSide,
    required this.shortSide,
  });

  final String id;
  final String label;
  final int longSide;
  final int shortSide;

  int widthFor({required bool isLandscape}) =>
      isLandscape ? longSide : shortSide;

  int heightFor({required bool isLandscape}) =>
      isLandscape ? shortSide : longSide;

  static StreamResolution fromId(String? id) {
    return StreamResolution.values.firstWhere(
      (r) => r.id == id,
      orElse: () => StreamResolution.p720,
    );
  }
}

/// Parâmetros de codificação de vídeo H.264 e áudio AAC.
final class StreamConfig {
  const StreamConfig({
    this.resolution = StreamResolution.p720,
    this.fps = 30,
    this.videoBitrateKbps = 4000,
    this.audioBitrateKbps = 128,
    this.audioSampleRate = 44100,
    this.stereo = true,
  });

  static const int minBitrateKbps = 2500;
  static const int maxBitrateKbps = 6000;

  final StreamResolution resolution;
  final int fps; // 30 ou 60
  final int videoBitrateKbps; // 2500..6000 kbps
  final int audioBitrateKbps;
  final int audioSampleRate;
  final bool stereo;

  int get clampedBitrateKbps =>
      videoBitrateKbps.clamp(minBitrateKbps, maxBitrateKbps);

  Map<String, Object> toMap({required bool isLandscape}) => {
    'width': resolution.widthFor(isLandscape: isLandscape),
    'height': resolution.heightFor(isLandscape: isLandscape),
    'fps': fps,
    'videoBitrateBps': clampedBitrateKbps * 1000,
    'audioBitrateBps': audioBitrateKbps * 1000,
    'audioSampleRate': audioSampleRate,
    'stereo': stereo,
    'isLandscape': isLandscape,
  };

  StreamConfig copyWith({
    StreamResolution? resolution,
    int? fps,
    int? videoBitrateKbps,
    int? audioBitrateKbps,
    int? audioSampleRate,
    bool? stereo,
  }) {
    return StreamConfig(
      resolution: resolution ?? this.resolution,
      fps: fps ?? this.fps,
      videoBitrateKbps: (videoBitrateKbps ?? this.videoBitrateKbps).clamp(
        minBitrateKbps,
        maxBitrateKbps,
      ),
      audioBitrateKbps: audioBitrateKbps ?? this.audioBitrateKbps,
      audioSampleRate: audioSampleRate ?? this.audioSampleRate,
      stereo: stereo ?? this.stereo,
    );
  }
}
