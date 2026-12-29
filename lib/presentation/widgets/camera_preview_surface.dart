import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../domain/models/camera_mode.dart';
import '../controllers/live_controller.dart';

/// Superfície responsiva do preview OpenGL (`Texture`) sem distorção em retrato/paisagem,
/// incluindo manipulação tátil direta da janela PiP (arrastar + inverter rápido).
class CameraPreviewSurface extends StatelessWidget {
  const CameraPreviewSurface({super.key, required this.controller});

  final LiveController controller;

  @override
  Widget build(BuildContext context) {
    final textureId = controller.textureId;

    if (!controller.hasPermissions) {
      return _PermissionPromptView(controller: controller);
    }

    if (textureId == null) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: AppColors.accentCyan),
            SizedBox(height: AppSpacing.sm),
            Text(
              'Preparando pipeline OpenGL e câmeras...',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final aspect = controller.previewAspectRatio;
        final fit = controller.coverPreview ? BoxFit.cover : BoxFit.contain;

        // Calcula o retângulo exato do frame renderizado na tela para mapear
        // o arraste tátil da janelinha PiP 1:1 com o compositor OpenGL.
        final viewW = constraints.maxWidth;
        final viewH = constraints.maxHeight;
        double frameW;
        double frameH;
        if (controller.coverPreview) {
          if (viewW / viewH > aspect) {
            frameW = viewW;
            frameH = viewW / aspect;
          } else {
            frameH = viewH;
            frameW = viewH * aspect;
          }
        } else {
          if (viewW / viewH > aspect) {
            frameH = viewH;
            frameW = viewH * aspect;
          } else {
            frameW = viewW;
            frameH = viewW / aspect;
          }
        }
        final offsetX = (viewW - frameW) / 2;
        final offsetY = (viewH - frameH) / 2;

        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(
                color: Colors.black,
                child: FittedBox(
                  fit: fit,
                  child: SizedBox(
                    width: controller.previewWidth.toDouble(),
                    height: controller.previewHeight.toDouble(),
                    child: Texture(textureId: textureId),
                  ),
                ),
              ),

              // Guia interativa sutil sobre a janela PiP no modo Dual Camera:
              // isolada em ValueListenableBuilder para arraste 60Hz sem rebuild da Texture/Scaffold.
              if (controller.cameraMode == CameraMode.dualPip &&
                  frameW > 0 &&
                  frameH > 0)
                ValueListenableBuilder<PipLayoutConfig>(
                  valueListenable: controller.pipLayoutNotifier,
                  builder: (context, pip, _) {
                    final pipW = frameW * pip.scale;
                    final pipH = frameH * pip.scale;
                    final pipLeft = offsetX + (pip.normX * frameW);
                    final pipTop = offsetY + (pip.normY * frameH);

                    return Positioned(
                      left: pipLeft,
                      top: pipTop,
                      width: pipW,
                      height: pipH,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onDoubleTap: controller.swapPipCameras,
                        onPanUpdate: (details) {
                          controller.dragPipByNormalizedDelta(
                            details.delta.dx / frameW,
                            details.delta.dy / frameH,
                          );
                        },
                        onPanEnd: (_) => controller.commitPipDrag(),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.18),
                              width: 1,
                            ),
                          ),
                          child: Align(
                            alignment: Alignment.topRight,
                            child: Padding(
                              padding: const EdgeInsets.all(6),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.55),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.drag_indicator_rounded,
                                        size: 12,
                                        color: Colors.white70,
                                      ),
                                      const SizedBox(width: 2),
                                      Text(
                                        pip.isFrontInPip ? 'FRONT' : 'REAR',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 9,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: 0.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        );
      },
    );
  }
}

class _PermissionPromptView extends StatelessWidget {
  const _PermissionPromptView({required this.controller});

  final LiveController controller;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    decoration: const BoxDecoration(
                      color: Color(0x2226D0CE),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.videocam_rounded,
                      size: 36,
                      color: AppColors.accentCyan,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  const Text(
                    'Acesso à Câmera e Microfone',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    controller.errorMessage ?? 'Para transmitir ao vivo em YouTube, Twitch ou Kick, conceda permissão de câmera e microfone.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  FilledButton.icon(
                    onPressed: controller.isBusy
                        ? null
                        : controller.retryPermissionsAndInit,
                    icon: const Icon(Icons.check_circle_outline_rounded),
                    label: const Text('Conceder Permissões'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
