/// Constrói e valida URLs RTMP/RTMPS garantindo que a Stream Key nunca seja
/// vazada em logs ou mensagens de erro na interface.
abstract final class RtmpUrlBuilder {
  static final RegExp _schemeRegex = RegExp(
    r'^rtmps?://[^\s/$.?#].[^\s]*$',
    caseSensitive: false,
  );

  /// Valida se a URL base inicia com `rtmp://` ou `rtmps://` e possui host válido.
  static String? validateServerUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      return 'Informe a URL RTMP ou RTMPS do servidor.';
    }
    if (!trimmed.toLowerCase().startsWith('rtmp://') &&
        !trimmed.toLowerCase().startsWith('rtmps://')) {
      return 'A URL deve começar com rtmp:// ou rtmps://';
    }
    if (!_schemeRegex.hasMatch(trimmed)) {
      return 'Formato de URL RTMP/RTMPS inválido.';
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) {
      return 'Host do servidor RTMP/RTMPS inválido.';
    }
    if (trimmed.contains('<') || trimmed.contains('>')) {
      return 'Substitua o placeholder pela URL real do seu painel.';
    }
    return null;
  }

  /// Combina URL de ingest + Stream Key sem duplicar barras ou esquemas.
  static String buildFullEndpoint({
    required String serverUrl,
    required String streamKey,
  }) {
    final cleanUrl = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final compactKey = streamKey.replaceAll(RegExp(r'\s+'), '');
    final lowerKey = compactKey.toLowerCase();
    // Se o usuário colou a URL completa (rtmp:// ou rtmps://) no campo de chave, usa diretamente.
    if (lowerKey.startsWith('rtmp://') || lowerKey.startsWith('rtmps://')) {
      return compactKey.replaceAll(RegExp(r'/+$'), '');
    }
    final cleanKey = compactKey.replaceAll(RegExp(r'^/+'), '');
    if (cleanKey.isEmpty) {
      return cleanUrl;
    }
    if (cleanUrl.endsWith('/$cleanKey')) {
      return cleanUrl;
    }
    return '$cleanUrl/$cleanKey';
  }

  /// Mascara a Stream Key para exibição segura em diagnósticos/UI.
  static String maskEndpoint({
    required String serverUrl,
    required String streamKey,
  }) {
    final cleanUrl = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final key = streamKey.replaceAll(RegExp(r'\s+'), '');
    if (key.isEmpty) return cleanUrl;
    if (key.toLowerCase().startsWith('rtmp://') ||
        key.toLowerCase().startsWith('rtmps://')) {
      final lastSlash = key.lastIndexOf('/');
      if (lastSlash > 8 && lastSlash + 1 < key.length) {
        final base = key.substring(0, lastSlash);
        final secret = key.substring(lastSlash + 1);
        if (secret.length <= 4) return '$base/••••';
        return '$base/••••••••${secret.substring(secret.length - 4)}';
      }
      return key;
    }
    if (key.length <= 4) return '$cleanUrl/••••';
    final suffix = key.substring(key.length - 4);
    return '$cleanUrl/••••••••$suffix';
  }
}
