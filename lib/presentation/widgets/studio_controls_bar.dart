import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../domain/models/camera_mode.dart';
import '../controllers/live_controller.dart';

/// Painel de controles adaptativo do estúdio:
/// - Modo Horizontal (`isSideDeck == false`): barra inferior compacta para smartphones/tablets em retrato.
/// - Modo Vertical (`isSideDeck == true`): Studio Deck lateral para smartphones em paisagem e Galaxy Tab S10 Lite.
class StudioControlsBar extends StatelessWidget {
  const StudioControlsBar({
    super.key,
    required this.controller,
    required this.isSideDeck,
    required this.onStartOrStopPressed,
    required this.onOpenSettings,
  });

  final LiveController controller;
  final bool isSideDeck;
  final VoidCallback onStartOrStopPressed;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    if (isSideDeck) {
      return Container(
        width: 304,
        decoration: const BoxDecoration(
          color: AppColors.surface,
          border: Border(left: BorderSide(color: AppColors.borderSubtle)),
        ),
        child: SafeArea(
          left: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'CONTROLE DE ESTÚDIO',
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.1,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                _CameraModeSelector(controller: controller),
                const SizedBox(height: AppSpacing.sm),
                _CameraContextualTools(controller: controller, compact: false),
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: _ActionTileButton(
                        icon: controller.isMuted
                            ? Icons.mic_off_rounded
                            : Icons.mic_rounded,
                        label: controller.isMuted ? 'Desmutar' : 'Mutar Mic',
                        activeColor: controller.isMuted
                            ? AppColors.dangerRed
                            : null,
                        onTap: controller.toggleMute,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: _ActionTileButton(
                        icon: Icons.tune_rounded,
                        label: 'Ajustes & Key',
                        onTap: onOpenSettings,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                _PrimaryLiveButton(
                  controller: controller,
                  onPressed: onStartOrStopPressed,
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Barra inferior ergonômica para modo retrato / janela compacta
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.borderSubtle)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.sm,
            AppSpacing.sm,
            AppSpacing.sm,
            AppSpacing.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _CameraModeSelector(controller: controller),
              const SizedBox(height: AppSpacing.xs),
              _CameraContextualTools(controller: controller, compact: true),
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  _RoundIconAction(
                    tooltip: controller.isMuted
                        ? 'Ativar microfone'
                        : 'Silenciar microfone',
                    icon: controller.isMuted
                        ? Icons.mic_off_rounded
                        : Icons.mic_rounded,
                    backgroundColor: controller.isMuted
                        ? AppColors.dangerRed
                        : AppColors.surfaceElevated,
                    iconColor: Colors.white,
                    onTap: controller.toggleMute,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: _PrimaryLiveButton(
                      controller: controller,
                      onPressed: onStartOrStopPressed,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  _RoundIconAction(
                    tooltip: 'Destinos RTMP, Stream Key e Qualidade',
                    icon: Icons.tune_rounded,
                    backgroundColor: AppColors.surfaceElevated,
                    iconColor: AppColors.textPrimary,
                    onTap: onOpenSettings,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CameraModeSelector extends StatelessWidget {
  const _CameraModeSelector({required this.controller});

  final LiveController controller;

  @override
  Widget build(BuildContext context) {
    final dualSupported = controller.capabilities.supportsConcurrentCameras;

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.canvas,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.borderSubtle),
      ),
      child: Row(
        children: [
          for (final mode in CameraMode.values)
            Expanded(
              child: _ModeSegment(
                mode: mode,
                selected: controller.cameraMode == mode,
                enabled: mode != CameraMode.dualPip || dualSupported,
                onTap: () {
                  if (mode == CameraMode.dualPip && !dualSupported) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          controller.capabilities.fallbackReason ?? 'Este aparelho não suporta abrir as duas câmeras simultaneamente.',
                        ),
                      ),
                    );
                    return;
                  }
                  controller.selectCameraMode(mode);
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _ModeSegment extends StatelessWidget {
  const _ModeSegment({
    required this.mode,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final CameraMode mode;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeInOut,
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: BoxDecoration(
          color: selected ? AppColors.surfaceElevated : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: selected
              ? Border.all(color: AppColors.accentCyan.withValues(alpha: 0.65))
              : null,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (!enabled) ...[
              const Icon(
                Icons.block_rounded,
                size: 13,
                color: AppColors.textMuted,
              ),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                mode.label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: !enabled
                      ? AppColors.textMuted
                      : (selected
                            ? AppColors.textPrimary
                            : AppColors.textSecondary),
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Ferramentas rápidas contextuais:
/// - Modo Dual (PiP): botão Inverter (Fundo <-> PiP) + seletor rápido dos 4 cantos.
/// - Modo Câmera Única: botão rápido de Hot-Swap Frontal <-> Traseira sem derrubar a live.
class _CameraContextualTools extends StatelessWidget {
  const _CameraContextualTools({
    required this.controller,
    required this.compact,
  });

  final LiveController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (controller.cameraMode == CameraMode.dualPip) {
      return ValueListenableBuilder<PipLayoutConfig>(
        valueListenable: controller.pipLayoutNotifier,
        builder: (context, pip, _) {
          final swapDesc = pip.isFrontInPip
              ? 'Fundo: Traseira • PiP: Frontal'
              : 'Fundo: Frontal • PiP: Traseira';

          final cornerButtons = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _CornerChip(
                icon: Icons.north_west_rounded,
                tooltip: 'Canto superior esquerdo',
                selected: pip.corner == PipCornerPreset.topLeft,
                onTap: () =>
                    controller.selectPipCorner(PipCornerPreset.topLeft),
              ),
              const SizedBox(width: 4),
              _CornerChip(
                icon: Icons.north_east_rounded,
                tooltip: 'Canto superior direito',
                selected: pip.corner == PipCornerPreset.topRight,
                onTap: () =>
                    controller.selectPipCorner(PipCornerPreset.topRight),
              ),
              const SizedBox(width: 4),
              _CornerChip(
                icon: Icons.south_west_rounded,
                tooltip: 'Canto inferior esquerdo',
                selected: pip.corner == PipCornerPreset.bottomLeft,
                onTap: () =>
                    controller.selectPipCorner(PipCornerPreset.bottomLeft),
              ),
              const SizedBox(width: 4),
              _CornerChip(
                icon: Icons.south_east_rounded,
                tooltip: 'Canto inferior direito',
                selected: pip.corner == PipCornerPreset.bottomRight,
                onTap: () =>
                    controller.selectPipCorner(PipCornerPreset.bottomRight),
              ),
            ],
          );

          if (compact) {
            return Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: controller.swapPipCameras,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.textPrimary,
                      side: const BorderSide(color: AppColors.borderSubtle),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    icon: const Icon(
                      Icons.swap_vert_rounded,
                      size: 18,
                      color: AppColors.accentCyan,
                    ),
                    label: Text(
                      'Inverter (${pip.isFrontInPip ? "Frontal no PiP" : "Traseira no PiP"})',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                cornerButtons,
              ],
            );
          }

          return Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  swapDesc,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                OutlinedButton.icon(
                  onPressed: controller.swapPipCameras,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.textPrimary,
                    side: const BorderSide(color: AppColors.accentCyan),
                  ),
                  icon: const Icon(Icons.flip_camera_android_rounded, size: 18),
                  label: const Text('Inverter Fundo ↔ PiP'),
                ),
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xs,
                  children: [
                    const Text(
                      'Posição PiP:',
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                    cornerButtons,
                  ],
                ),
              ],
            ),
          );
        },
      );
    }

    // Modo câmera única: botão rápido de Hot-Swap Frontal <-> Traseira
    final nextCameraLabel = controller.cameraMode == CameraMode.backOnly
        ? 'Alternar para Frontal (Hot-Swap)'
        : 'Alternar para Traseira (Hot-Swap)';

    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: controller.capabilities.canSwitchSingleCamera
            ? controller.toggleSingleCamera
            : null,
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.textPrimary,
          side: const BorderSide(color: AppColors.borderSubtle),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        icon: const Icon(
          Icons.cameraswitch_rounded,
          size: 18,
          color: AppColors.accentCyan,
        ),
        label: Text(
          nextCameraLabel,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}

class _CornerChip extends StatelessWidget {
  const _CornerChip({
    required this.icon,
    required this.tooltip,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: selected
                ? AppColors.accentCyan.withValues(alpha: 0.20)
                : AppColors.canvas,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? AppColors.accentCyan : AppColors.borderSubtle,
            ),
          ),
          child: Icon(
            icon,
            size: 16,
            color: selected ? AppColors.accentCyan : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _PrimaryLiveButton extends StatelessWidget {
  const _PrimaryLiveButton({required this.controller, required this.onPressed});

  final LiveController controller;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final active = controller.isLiveOrConnecting;

    return SizedBox(
      height: 50,
      child: FilledButton.icon(
        onPressed: controller.isBusy ? null : onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: active
              ? AppColors.surfaceElevated
              : AppColors.liveRed,
          foregroundColor: Colors.white,
          side: active
              ? const BorderSide(color: AppColors.liveRed, width: 1.5)
              : null,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        icon: Icon(
          active ? Icons.stop_circle_rounded : Icons.sensors_rounded,
          color: active ? AppColors.liveRed : Colors.white,
        ),
        label: Text(
          active ? 'Encerrar Live' : 'Iniciar Live',
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.3,
          ),
        ),
      ),
    );
  }
}

class _RoundIconAction extends StatelessWidget {
  const _RoundIconAction({
    required this.tooltip,
    required this.icon,
    required this.backgroundColor,
    required this.iconColor,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final Color backgroundColor;
  final Color iconColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.borderSubtle),
            ),
            child: Icon(icon, color: iconColor, size: 22),
          ),
        ),
      ),
    );
  }
}

class _ActionTileButton extends StatelessWidget {
  const _ActionTileButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.activeColor,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? activeColor;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: activeColor ?? AppColors.surfaceElevated,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.borderSubtle),
          ),
          child: Column(
            children: [
              Icon(icon, size: 20, color: Colors.white),
              const SizedBox(height: 4),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
