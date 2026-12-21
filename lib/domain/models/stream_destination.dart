import '../../core/utils/rtmp_url_builder.dart';
import 'stream_platform.dart';

/// Representa um destino individual de saída RTMP/RTMPS.
/// Projetado desde o MVP para suportar `List<StreamDestination>` (multistream futuro).
final class StreamDestination {
  const StreamDestination({
    required this.id,
    required this.platform,
    required this.serverUrl,
    required this.streamKey,
    this.enabled = true,
  });

  final String id;
  final StreamPlatform platform;
  final String serverUrl;
  final String streamKey;
  final bool enabled;

  String get fullEndpoint => RtmpUrlBuilder.buildFullEndpoint(
    serverUrl: serverUrl,
    streamKey: streamKey,
  );

  String get maskedEndpoint =>
      RtmpUrlBuilder.maskEndpoint(serverUrl: serverUrl, streamKey: streamKey);

  String? validate() {
    final urlError = RtmpUrlBuilder.validateServerUrl(serverUrl);
    if (urlError != null) return urlError;
    if (platform.requiresStreamKey && streamKey.trim().isEmpty) {
      return 'Informe a Stream Key para ${platform.label}.';
    }
    return null;
  }

  StreamDestination copyWith({
    String? id,
    StreamPlatform? platform,
    String? serverUrl,
    String? streamKey,
    bool? enabled,
  }) {
    return StreamDestination(
      id: id ?? this.id,
      platform: platform ?? this.platform,
      serverUrl: serverUrl ?? this.serverUrl,
      streamKey: streamKey ?? this.streamKey,
      enabled: enabled ?? this.enabled,
    );
  }
}
