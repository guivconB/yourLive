import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../domain/models/stream_platform.dart';
import '../../domain/models/stream_telemetry.dart';
import '../controllers/live_controller.dart';

/// HUD mínimo e de alta legibilidade sobreposto ao preview da câmera.
/// Exibe status da transmissão, cronômetro, bitrate atual, estado do microfone,
/// plataforma alvo e alertas de fallback de hardware.
class LiveHudOverlay extends StatelessWidget {
  const LiveHudOverlay({
    super.key,
    required this.controller,
    required this.onOpenSettings,
  });

  final LiveController controller;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final phase = controller.phase;
    final fallbackBanner = controller.dualFallbackBanner;
    final hwNote = controller.hardwareBannerNote;
    final errorMsg = controller.errorMessage;

    return Padding(
      padding: const EdgeInsets.all(AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Bloco esquerdo: Status + Tempo + Bitrate + Mic
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _StatusPill(
                    phase: phase,
                    reconnectAttempt: controller.reconnectAttempt,
                  ),
                  if (phase.isActiveSession)
                    ValueListenableBuilder<Duration>(
                      valueListenable: controller.elapsedNotifier,
                      builder: (context, elapsed, _) => _HudMetricPill(
                        icon: Icons.timer_outlined,
                        label: _formatDuration(elapsed),
                        monospace: true,
                      ),
                    ),
                  ValueListenableBuilder<int>(
                    valueListenable: controller.bitrateNotifier,
                    builder: (context, liveBitrateKbps, _) => _HudMetricPill(
                      icon: Icons.speed_rounded,
                      label: phase == BroadcastPhase.live
                          ? '$liveBitrateKbps kbps'
                          : '${controller.streamConfig.clampedBitrateKbps} kbps (alvo)',
                      monospace: true,
                    ),
                  ),
                  _MicIndicatorPill(
                    isMuted: controller.isMuted,
                    onTap: controller.toggleMute,
                  ),
                ],
              ),

              // Bloco direito: Destino + Formato + Botão de ajuste de tela
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _PlatformBadge(
                    platform: controller.selectedPlatform,
                    hasKey: controller.activeDestination.validate() == null,
                    onTap: onOpenSettings,
                  ),
                  _HudMetricPill(
                    icon: Icons.hd_outlined,
                    label:
                        '${controller.streamConfig.resolution.id} • ${controller.streamConfig.fps}fps • ${controller.previewWidth >= controller.previewHeight ? '16:9' : '9:16'} • ${controller.cameraMode.shortLabel}',
                  ),
                  _IconHudButton(
                    tooltip: controller.coverPreview
                        ? 'Mostrar quadro inteiro (sem corte)'
                        : 'Preencher área de visualização',
                    icon: controller.coverPreview
                        ? Icons.fullscreen_exit_rounded
                        : Icons.fullscreen_rounded,
                    onTap: controller.togglePreviewFit,
                  ),
                ],
              ),
            ],
          ),

          if (fallbackBanner != null) ...[
            const SizedBox(height: AppSpacing.xs),
            _InfoBanner(
              icon: Icons.info_outline_rounded,
              accent: AppColors.accentAmber,
              message: fallbackBanner,
              onDismiss: controller.dismissDualFallbackBanner,
            ),
          ] else if (hwNote != null && hwNote.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xs),
            _InfoBanner(
              icon: Icons.tune_rounded,
              accent: AppColors.accentCyan,
              message: hwNote,
            ),
          ],

          if (errorMsg != null && controller.hasPermissions) ...[
            const SizedBox(height: AppSpacing.xs),
            _InfoBanner(
              icon: Icons.error_outline_rounded,
              accent: AppColors.dangerRed,
              message: errorMsg,
              onDismiss: controller.clearError,
            ),
          ],
        ],
      ),
    );
  }

  static String _formatDuration(Duration d) {
    final h = d.inHours.toString().padLeft(2, '0');
    final m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }
}

class _StatusPill extends StatefulWidget {
  const _StatusPill({required this.phase, required this.reconnectAttempt});

  final BroadcastPhase phase;
  final int reconnectAttempt;

  @override
  State<_StatusPill> createState() => _StatusPillState();
}

class _StatusPillState extends State<_StatusPill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    _syncPulseState();
  }

  @override
  void didUpdateWidget(covariant _StatusPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.phase.isActiveSession != widget.phase.isActiveSession) {
      _syncPulseState();
    }
  }

  void _syncPulseState() {
    if (widget.phase.isActiveSession) {
      if (!_pulse.isAnimating) {
        _pulse.repeat(reverse: true);
      }
    } else {
      _pulse
        ..stop()
        ..reset();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (Color dotColor, Color bgColor, String text) = switch (widget.phase) {
      BroadcastPhase.live => (Colors.white, AppColors.liveRed, 'AO VIVO'),
      BroadcastPhase.connecting => (
        AppColors.accentAmber,
        AppColors.surfaceGlass,
        'CONECTANDO...',
      ),
      BroadcastPhase.reconnecting => (
        AppColors.accentAmber,
        AppColors.surfaceGlass,
        widget.reconnectAttempt > 0
            ? 'RECONECTANDO (${widget.reconnectAttempt})'
            : 'RECONECTANDO...',
      ),
      BroadcastPhase.error => (
        AppColors.dangerRed,
        AppColors.surfaceGlass,
        'ERRO',
      ),
      BroadcastPhase.stopping => (
        AppColors.textSecondary,
        AppColors.surfaceGlass,
        'ENCERRANDO...',
      ),
      BroadcastPhase.previewReady => (
        AppColors.successGreen,
        AppColors.surfaceGlass,
        'PRONTO',
      ),
      BroadcastPhase.idle => (
        AppColors.textMuted,
        AppColors.surfaceGlass,
        'INICIANDO',
      ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: widget.phase == BroadcastPhase.live
              ? Colors.white24
              : AppColors.borderSubtle,
        ),
        boxShadow: widget.phase == BroadcastPhase.live
            ? const [
                BoxShadow(
                  color: AppColors.liveRedGlow,
                  blurRadius: 16,
                  spreadRadius: 1,
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FadeTransition(
            opacity: widget.phase.isActiveSession
                ? Tween<double>(begin: 0.35, end: 1.0).animate(_pulse)
                : const AlwaysStoppedAnimation(1.0),
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: dotColor,
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            text,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
            ),
          ),
        ],
      ),
    );
  }
}

class _HudMetricPill extends StatelessWidget {
  const _HudMetricPill({
    required this.icon,
    required this.label,
    this.monospace = false,
  });

  final IconData icon;
  final String label;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surfaceGlass,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: AppColors.textSecondary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                fontFeatures: monospace
                    ? const [FontFeature.tabularFigures()]
                    : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MicIndicatorPill extends StatelessWidget {
  const _MicIndicatorPill({required this.isMuted, required this.onTap});

  final bool isMuted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: isMuted
                ? AppColors.dangerRed.withValues(alpha: 0.88)
                : AppColors.surfaceGlass,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: isMuted ? Colors.white24 : AppColors.borderSubtle,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                size: 15,
                color: isMuted ? Colors.white : AppColors.successGreen,
              ),
              const SizedBox(width: 6),
              Text(
                isMuted ? 'MUTADO' : 'MIC ON',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlatformBadge extends StatelessWidget {
  const _PlatformBadge({
    required this.platform,
    required this.hasKey,
    required this.onTap,
  });

  final StreamPlatform platform;
  final bool hasKey;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brandColor = switch (platform) {
      StreamPlatform.youtube => AppColors.youtube,
      StreamPlatform.twitch => AppColors.twitch,
      StreamPlatform.kick => AppColors.kick,
      StreamPlatform.custom => AppColors.custom,
    };

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.surfaceGlass,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: AppColors.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: brandColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                platform.label,
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                hasKey ? Icons.key_rounded : Icons.warning_amber_rounded,
                size: 14,
                color: hasKey ? AppColors.accentCyan : AppColors.accentAmber,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _IconHudButton extends StatelessWidget {
  const _IconHudButton({
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppColors.surfaceGlass,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.borderSubtle),
            ),
            child: Icon(icon, size: 16, color: AppColors.textPrimary),
          ),
        ),
      ),
    );
  }
}

class _InfoBanner extends StatelessWidget {
  const _InfoBanner({
    required this.icon,
    required this.accent,
    required this.message,
    this.onDismiss,
  });

  final IconData icon;
  final Color accent;
  final String message;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surfaceGlass,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.55)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
          if (onDismiss != null)
            IconButton(
              onPressed: onDismiss,
              visualDensity: VisualDensity.compact,
              icon: const Icon(
                Icons.close_rounded,
                size: 16,
                color: AppColors.textSecondary,
              ),
            ),
        ],
      ),
    );
  }
}
