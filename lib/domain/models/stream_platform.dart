/// Plataformas suportadas nativamente no MVP com presets de ingest RTMP/RTMPS.
enum StreamPlatform {
  youtube(
    id: 'youtube',
    label: 'YouTube',
    defaultServerUrl: 'rtmps://a.rtmps.youtube.com:443/live2',
    alternateRtmpUrl: 'rtmp://a.rtmp.youtube.com/live2',
    requiresStreamKey: true,
    editableServerUrl: true,
    helperText:
        'YouTube Studio → Criar → Transmitir ao vivo → Copie a Chave de Transmissão. '
        'Usa RTMPS na porta 443 por padrão (ou toque em RTMP 1935 abaixo). '
        'Deixe o painel "Transmitir ao vivo" aberto ou com Início Automático ativado.',
  ),
  twitch(
    id: 'twitch',
    label: 'Twitch',
    defaultServerUrl: 'rtmps://ingest.global-contribute.live-video.net:443/app',
    alternateRtmpUrl: 'rtmp://live.twitch.tv/app',
    requiresStreamKey: true,
    editableServerUrl: true,
    helperText: 'Painel de Controle do Criador → Configurações → Transmissão → Chave de transmissão principal.',
  ),
  kick(
    id: 'kick',
    label: 'Kick',
    defaultServerUrl:
        'rtmps://fa723fc1b171.global-contribute.live-video.net:443/app',
    alternateRtmpUrl: null,
    requiresStreamKey: true,
    editableServerUrl: true,
    helperText: 'Kick usa RTMPS (porta 443). Cole a "Stream URL" exata e a "Stream Key" de Painel → Configurações → Stream Key.',
  ),
  custom(
    id: 'custom',
    label: 'Customizado',
    defaultServerUrl: 'rtmps://',
    alternateRtmpUrl: 'rtmp://',
    requiresStreamKey: false,
    editableServerUrl: true,
    helperText: 'Informe qualquer servidor RTMP ou RTMPS compatível. A Stream Key é opcional caso já esteja embutida na URL.',
  );

  const StreamPlatform({
    required this.id,
    required this.label,
    required this.defaultServerUrl,
    required this.alternateRtmpUrl,
    required this.requiresStreamKey,
    required this.editableServerUrl,
    required this.helperText,
  });

  final String id;
  final String label;
  final String defaultServerUrl;
  final String? alternateRtmpUrl;
  final bool requiresStreamKey;
  final bool editableServerUrl;
  final String helperText;

  static StreamPlatform fromId(String? id) {
    return StreamPlatform.values.firstWhere(
      (p) => p.id == id,
      orElse: () => StreamPlatform.youtube,
    );
  }
}
