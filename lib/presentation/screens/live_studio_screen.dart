import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/responsive_layout.dart';
import '../controllers/live_controller.dart';
import '../widgets/camera_preview_surface.dart';
import '../widgets/live_hud_overlay.dart';
import '../widgets/settings_sheet.dart';
import '../widgets/studio_controls_bar.dart';

/// Tela principal adaptativa do estúdio de live (Android 17 / One UI 9):
/// - Adapta-se automaticamente a Galaxy S25 FE e Galaxy Tab S10 Lite em retrato,
///   paisagem, Split-Screen e Samsung DeX sem travar orientação.
class LiveStudioScreen extends StatefulWidget {
  const LiveStudioScreen({super.key, required this.controller});

  final LiveController controller;

  @override
  State<LiveStudioScreen> createState() => _LiveStudioScreenState();
}

class _LiveStudioScreenState extends State<LiveStudioScreen>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final size = MediaQuery.sizeOf(context);
      widget.controller.initialize(isLandscape: size.width > size.height);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    widget.controller.syncDisplayGeometry(
      isLandscape: size.width > size.height,
    );
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final view = View.maybeOf(context);
    if (view == null || view.devicePixelRatio <= 0) return;
    final logicalSize = view.physicalSize / view.devicePixelRatio;
    widget.controller.syncDisplayGeometry(
      isLandscape: logicalSize.width > logicalSize.height,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.controller.onAppLifecycleChanged(state);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _handleStartOrStop() async {
    final ctrl = widget.controller;
    if (ctrl.isLiveOrConnecting) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppColors.surfaceElevated,
          title: const Text('Encerrar transmissão ao vivo?'),
          content: Text(
            'Sua live em ${ctrl.selectedPlatform.label} será finalizada imediatamente.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Continuar ao vivo'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.dangerRed,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Encerrar Live'),
            ),
          ],
        ),
      );
      if (confirm == true) {
        await ctrl.stopLive();
      }
      return;
    }

    final validationError = await ctrl.startLive();
    if (validationError != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(validationError),
          action: SnackBarAction(
            label: 'Configurar Key',
            textColor: AppColors.accentCyan,
            onPressed: () =>
                SettingsSheet.showAdaptive(context, controller: ctrl),
          ),
        ),
      );
    }
  }

  void _openSettings() {
    SettingsSheet.showAdaptive(context, controller: widget.controller);
  }

  @override
  Widget build(BuildContext context) {
    final metrics = AdaptiveMetrics.of(context);

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final previewStack = Stack(
          fit: StackFit.expand,
          children: [
            CameraPreviewSurface(controller: widget.controller),
            SafeArea(
              bottom: false,
              right: !metrics.useSideControlDeck,
              child: Align(
                alignment: Alignment.topCenter,
                child: LiveHudOverlay(
                  controller: widget.controller,
                  onOpenSettings: _openSettings,
                ),
              ),
            ),
          ],
        );

        return Scaffold(
          backgroundColor: AppColors.canvas,
          body: metrics.useSideControlDeck
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: previewStack),
                    StudioControlsBar(
                      controller: widget.controller,
                      isSideDeck: true,
                      onStartOrStopPressed: _handleStartOrStop,
                      onOpenSettings: _openSettings,
                    ),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: previewStack),
                    StudioControlsBar(
                      controller: widget.controller,
                      isSideDeck: false,
                      onStartOrStopPressed: _handleStartOrStop,
                      onOpenSettings: _openSettings,
                    ),
                  ],
                ),
        );
      },
    );
  }
}
