/// Constrói e valida URLs RTMP/RTMPS garantindo que a Stream Key nunca seja
/// vazada em logs ou mensagens de erro na interface.
abstract final class RtmpUrlBuilder {
  static final RegExp _schemeRegex = RegExp(
    r'^rtmps?://[^\s/$.?#].[^\s]*$',
    caseSensitive: false,
  );
  static final RegExp _inlineEndpointSecretRegex = RegExp(
    r'(rtmps?://[^/\s]+/[^/\s]+/)([^\s"' "'" r']+)',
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

  /// Sanitiza mensagens de exceção para exibição na UI, removendo qualquer ocorrência
  /// da URL completa ou da Stream Key privada.
  static String sanitizeErrorText(
    String rawError, {
    required String serverUrl,
    required String streamKey,
    int maxLength = 180,
  }) {
    var cleaned = rawError.trim();
    if (cleaned.isEmpty) return '';

    for (final prefix in const [
      'Exception: ',
      'Bad state: ',
      'Invalid argument(s): ',
      'Unsupported operation: ',
    ]) {
      if (cleaned.startsWith(prefix)) {
        cleaned = cleaned.substring(prefix.length).trim();
      }
    }

    final full = buildFullEndpoint(serverUrl: serverUrl, streamKey: streamKey);
    final masked = maskEndpoint(serverUrl: serverUrl, streamKey: streamKey);
    if (full.isNotEmpty && streamKey.trim().isNotEmpty) {
      cleaned = cleaned.replaceAll(
        RegExp(RegExp.escape(full), caseSensitive: false),
        masked,
      );
    }

    final trimmedKey = streamKey.trim();
    final compactKey = streamKey.replaceAll(RegExp(r'\s+'), '');
    for (final secret in {trimmedKey, compactKey}) {
      if (secret.isEmpty) continue;
      cleaned = cleaned.replaceAll('/$secret', '/••••');
      if (secret.length >= 4) {
        cleaned = cleaned.replaceAll(secret, '••••••••');
      }
    }

    cleaned = cleaned.replaceAllMapped(_inlineEndpointSecretRegex, (match) {
      final base = match.group(1)!;
      final token = match.group(2)!;
      if (token.contains('••••') || token == '***') {
        return match.group(0)!;
      }
      return '$base••••';
    });

    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.length > maxLength) {
      return '${cleaned.substring(0, maxLength - 1)}…';
    }
    return cleaned;
  }
}
