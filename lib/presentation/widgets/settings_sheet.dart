import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../domain/models/camera_mode.dart';
import '../../domain/models/stream_config.dart';
import '../../domain/models/stream_platform.dart';
import '../controllers/live_controller.dart';

/// Painel de configurações de destino RTMP/RTMPS (YouTube, Twitch, Kick, Customizado),
/// Stream Key criptografada e parâmetros de vídeo (Resolução, FPS, Bitrate, PiP).
class SettingsSheet extends StatefulWidget {
  const SettingsSheet({
    super.key,
    required this.controller,
    this.scrollController,
  });

  static const Duration destinationSaveDebounceDuration = Duration(
    milliseconds: 400,
  );

  final LiveController controller;
  final ScrollController? scrollController;

  static Future<void> showAdaptive(
    BuildContext context, {
    required LiveController controller,
  }) {
    final width = MediaQuery.sizeOf(context).width;
    if (width >= 700) {
      return showDialog<void>(
        context: context,
        builder: (_) => Dialog(
          backgroundColor: AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: AppColors.borderSubtle),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 680),
            child: SettingsSheet(controller: controller),
          ),
        ),
      );
    }

    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.86,
          minChildSize: 0.55,
          maxChildSize: 0.96,
          builder: (_, scrollController) => SettingsSheet(
            controller: controller,
            scrollController: scrollController,
          ),
        ),
      ),
    );
  }

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  late StreamPlatform _platform;
  late final TextEditingController _urlController;
  late final TextEditingController _keyController;
  Timer? _destinationSaveDebounce;
  bool _hasPendingDestinationEdits = false;
  bool _obscureKey = true;

  @override
  void initState() {
    super.initState();
    _platform = widget.controller.selectedPlatform;
    final dest = widget.controller.destinationFor(_platform);
    _urlController = TextEditingController(text: dest.serverUrl);
    _keyController = TextEditingController(text: dest.streamKey);
  }

  @override
  void dispose() {
    _destinationSaveDebounce?.cancel();
    if (_hasPendingDestinationEdits) {
      _hasPendingDestinationEdits = false;
      final ctrl = widget.controller;
      final platform = _platform;
      final serverUrl = _urlController.text;
      final streamKey = _keyController.text;
      unawaited(
        ctrl.saveDestinationDetails(
          platform: platform,
          serverUrl: serverUrl,
          streamKey: streamKey,
        ),
      );
    }
    _urlController.dispose();
    _keyController.dispose();
    super.dispose();
  }

  void _scheduleDestinationSave() {
    _hasPendingDestinationEdits = true;
    _destinationSaveDebounce?.cancel();
    _destinationSaveDebounce = Timer(
      SettingsSheet.destinationSaveDebounceDuration,
      () {
        unawaited(_flushDestinationEdits());
      },
    );
  }

  Future<void> _flushDestinationEdits({bool force = false}) async {
    _destinationSaveDebounce?.cancel();
    _destinationSaveDebounce = null;
    if (!force && !_hasPendingDestinationEdits) return;
    _hasPendingDestinationEdits = false;
    await widget.controller.saveDestinationDetails(
      platform: _platform,
      serverUrl: _urlController.text,
      streamKey: _keyController.text,
    );
  }

  Future<void> _switchPlatform(StreamPlatform next) async {
    if (next == _platform) return;
    // Flush imediato do rascunho atual antes de trocar de aba
    await _flushDestinationEdits();
    await widget.controller.selectPlatform(next);
    if (!mounted) return;
    final dest = widget.controller.destinationFor(next);
    setState(() {
      _platform = next;
      _urlController.text = dest.serverUrl;
      _keyController.text = dest.streamKey;
    });
  }

  Future<void> _pasteKeyFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text != null && text.isNotEmpty) {
      _keyController.text = text;
      await _flushDestinationEdits(force: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          unawaited(_flushDestinationEdits());
        }
      },
      child: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final cfg = widget.controller.streamConfig;
          final isLive = widget.controller.isLiveOrConnecting;

          return Column(
            children: [
              // Cabeçalho
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.sm,
                  AppSpacing.sm,
                  AppSpacing.xs,
                ),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Destino RTMP & Qualidade',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () async {
                        await _flushDestinationEdits();
                        if (context.mounted) Navigator.of(context).pop();
                      },
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(color: AppColors.borderSubtle, height: 1),

              Expanded(
                child: ListView(
                  controller: widget.scrollController,
                  padding: const EdgeInsets.all(AppSpacing.md),
                  children: [
                    // 1. Seletor de Plataforma
                    const _SectionHeader(
                      title: '1. Plataforma de Destino',
                      subtitle:
                          'Chaves salvas localmente com criptografia Android Keystore.',
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Wrap(
                      spacing: AppSpacing.xs,
                      runSpacing: AppSpacing.xs,
                      children: [
                        for (final p in StreamPlatform.values)
                          _PlatformChoiceChip(
                            platform: p,
                            selected: _platform == p,
                            enabled: !isLive,
                            onSelected: () => _switchPlatform(p),
                          ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.sm),

                    // Dica da plataforma
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceElevated,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.borderSubtle),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.lock_outline_rounded,
                            size: 16,
                            color: AppColors.accentCyan,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _platform.helperText,
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 12,
                                height: 1.45,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),

                    // Campo Server URL + botões rápidos RTMPS/RTMP padrão
                    TextField(
                      controller: _urlController,
                      enabled: !isLive,
                      keyboardType: TextInputType.url,
                      onChanged: (_) => _scheduleDestinationSave(),
                      decoration: InputDecoration(
                        labelText: 'URL do Servidor (RTMP / RTMPS)',
                        suffixIcon: _platform != StreamPlatform.custom
                            ? IconButton(
                                tooltip: 'Restaurar URL padrão da plataforma',
                                onPressed: isLive
                                    ? null
                                    : () {
                                        _urlController.text =
                                            _platform.defaultServerUrl;
                                        unawaited(
                                          _flushDestinationEdits(force: true),
                                        );
                                      },
                                icon: const Icon(Icons.restart_alt_rounded),
                              )
                            : null,
                      ),
                    ),
                    if (_platform.alternateRtmpUrl != null && !isLive) ...[
                      const SizedBox(height: AppSpacing.xs),
                      Wrap(
                        spacing: AppSpacing.xs,
                        children: [
                          ActionChip(
                            label: const Text('Usar RTMPS (443 seguro)'),
                            onPressed: () {
                              _urlController.text = _platform.defaultServerUrl;
                              unawaited(_flushDestinationEdits(force: true));
                            },
                          ),
                          ActionChip(
                            label: const Text('Usar RTMP (1935 padrão)'),
                            onPressed: () {
                              _urlController.text = _platform.alternateRtmpUrl!;
                              unawaited(_flushDestinationEdits(force: true));
                            },
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: AppSpacing.sm),

                    // Campo Stream Key Seguro
                    TextField(
                      controller: _keyController,
                      enabled: !isLive,
                      obscureText: _obscureKey,
                      enableSuggestions: false,
                      autocorrect: false,
                      onChanged: (_) => _scheduleDestinationSave(),
                      decoration: InputDecoration(
                        labelText: _platform.requiresStreamKey
                            ? 'Stream Key (${_platform.label})'
                            : 'Stream Key (Opcional)',
                        hintText: 'Cole sua chave privada de transmissão',
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Colar da área de transferência',
                              onPressed: isLive ? null : _pasteKeyFromClipboard,
                              icon: const Icon(Icons.content_paste_rounded),
                            ),
                            IconButton(
                              tooltip: _obscureKey
                                  ? 'Mostrar chave'
                                  : 'Ocultar chave',
                              onPressed: () =>
                                  setState(() => _obscureKey = !_obscureKey),
                              icon: Icon(
                                _obscureKey
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: AppSpacing.md),

                    // 2. Codificação de Vídeo
                    _SectionHeader(
                      title: '2. Qualidade da Transmissão (H.264 + AAC)',
                      subtitle: isLive
                          ? 'Resolução e FPS ficam travados durante a live. O bitrate pode ser ajustado ao vivo.'
                          : 'Ajuste resolução, taxa de quadros e bitrate de acordo com sua conexão.',
                    ),
                    const SizedBox(height: AppSpacing.sm),

                    // Resolução + FPS lado a lado
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Resolução',
                                style: TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 6),
                              SegmentedButton<StreamResolution>(
                                showSelectedIcon: false,
                                segments: const [
                                  ButtonSegment(
                                    value: StreamResolution.p720,
                                    label: Text('720p'),
                                  ),
                                  ButtonSegment(
                                    value: StreamResolution.p1080,
                                    label: Text('1080p'),
                                  ),
                                ],
                                selected: {cfg.resolution},
                                onSelectionChanged: isLive
                                    ? null
                                    : (sel) =>
                                          widget.controller.updateStreamConfig(
                                            cfg.copyWith(resolution: sel.first),
                                          ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Taxa de Quadros',
                                style: TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 6),
                              SegmentedButton<int>(
                                showSelectedIcon: false,
                                segments: const [
                                  ButtonSegment(
                                    value: 30,
                                    label: Text('30 FPS'),
                                  ),
                                  ButtonSegment(
                                    value: 60,
                                    label: Text('60 FPS'),
                                  ),
                                ],
                                selected: {cfg.fps},
                                onSelectionChanged: isLive
                                    ? null
                                    : (sel) =>
                                          widget.controller.updateStreamConfig(
                                            cfg.copyWith(fps: sel.first),
                                          ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.sm),

                    // Bitrate Slider (2500 - 6000 kbps): persiste apenas no onChangeEnd
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Bitrate de Vídeo',
                          style: TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          '${cfg.clampedBitrateKbps} kbps',
                          style: const TextStyle(
                            color: AppColors.accentCyan,
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      value: cfg.clampedBitrateKbps.toDouble(),
                      min: StreamConfig.minBitrateKbps.toDouble(),
                      max: StreamConfig.maxBitrateKbps.toDouble(),
                      divisions: 14,
                      activeColor: AppColors.accentCyan,
                      label: '${cfg.clampedBitrateKbps} kbps',
                      onChanged: (val) {
                        unawaited(
                          widget.controller.updateStreamConfig(
                            cfg.copyWith(videoBitrateKbps: val.round()),
                            persist: false,
                          ),
                        );
                      },
                      onChangeEnd: (val) {
                        unawaited(
                          widget.controller.updateStreamConfig(
                            cfg.copyWith(videoBitrateKbps: val.round()),
                            persist: true,
                          ),
                        );
                      },
                    ),
                    Wrap(
                      spacing: AppSpacing.xs,
                      children: [
                        for (final preset in const [2500, 3500, 4500, 6000])
                          ChoiceChip(
                            label: Text('$preset kbps'),
                            selected: cfg.clampedBitrateKbps == preset,
                            onSelected: (_) =>
                                widget.controller.updateStreamConfig(
                                  cfg.copyWith(videoBitrateKbps: preset),
                                ),
                          ),
                      ],
                    ),

                    const SizedBox(height: AppSpacing.md),

                    // 3. Ajustes Dual Camera / PiP (escutando pipLayoutNotifier)
                    const _SectionHeader(
                      title: '3. Composição Dual Camera (PiP)',
                      subtitle:
                          'Você também pode arrastar a janelinha diretamente sobre o preview.',
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    ValueListenableBuilder<PipLayoutConfig>(
                      valueListenable: widget.controller.pipLayoutNotifier,
                      builder: (context, pip, _) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (widget.controller.cameraMode ==
                                CameraMode.dualPip) ...[
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text(
                                    'Tamanho da Janela PiP',
                                    style: TextStyle(
                                      color: AppColors.textSecondary,
                                      fontSize: 12,
                                    ),
                                  ),
                                  Text(
                                    '${(pip.scale * 100).round()}%',
                                    style: const TextStyle(
                                      color: AppColors.textPrimary,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                              Slider(
                                value: pip.scale,
                                min: 0.20,
                                max: 0.42,
                                divisions: 11,
                                activeColor: AppColors.accentCyan,
                                onChanged: (val) {
                                  unawaited(
                                    widget.controller.updatePipScale(
                                      val,
                                      persist: false,
                                    ),
                                  );
                                },
                                onChangeEnd: (val) {
                                  unawaited(
                                    widget.controller.updatePipScale(
                                      val,
                                      persist: true,
                                    ),
                                  );
                                },
                              ),
                            ],
                            SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                'Espelhar câmera frontal',
                                style: TextStyle(fontSize: 14),
                              ),
                              subtitle: const Text(
                                'Mantém movimentos naturais ao enquadrar seu rosto.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                              value: pip.mirrorFront,
                              activeTrackColor: AppColors.accentCyan,
                              onChanged: widget.controller.toggleMirrorFront,
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),

              // Rodapé
              Container(
                padding: const EdgeInsets.all(AppSpacing.sm),
                decoration: const BoxDecoration(
                  border: Border(
                    top: BorderSide(color: AppColors.borderSubtle),
                  ),
                ),
                child: SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: FilledButton(
                    onPressed: () async {
                      await _flushDestinationEdits();
                      if (context.mounted) Navigator.of(context).pop();
                    },
                    child: const Text(
                      'Salvar e Voltar ao Estúdio',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: AppColors.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
        ),
      ],
    );
  }
}

class _PlatformChoiceChip extends StatelessWidget {
  const _PlatformChoiceChip({
    required this.platform,
    required this.selected,
    required this.enabled,
    required this.onSelected,
  });

  final StreamPlatform platform;
  final bool selected;
  final bool enabled;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    final accent = switch (platform) {
      StreamPlatform.youtube => AppColors.youtube,
      StreamPlatform.twitch => AppColors.twitch,
      StreamPlatform.kick => AppColors.kick,
      StreamPlatform.custom => AppColors.custom,
    };

    return ChoiceChip(
      selected: selected,
      onSelected: enabled ? (_) => onSelected() : null,
      avatar: Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
      ),
      label: Text(platform.label),
    );
  }
}
