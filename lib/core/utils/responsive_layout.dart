import 'package:flutter/widgets.dart';

/// Classes de janela alinhadas às diretrizes WindowSizeClass do Android 17 (API 37)
/// para adaptação fluida entre Galaxy S25 FE, Galaxy Tab S10 Lite, Split-Screen e DeX.
enum WindowWidthClass {
  /// Smartphones em retrato (< 600dp)
  compact,

  /// Smartphones grandes em paisagem ou tablets em retrato/split-screen (600..839dp)
  medium,

  /// Tablets em paisagem / DeX (>= 840dp)
  expanded,
}

final class AdaptiveMetrics {
  const AdaptiveMetrics({
    required this.size,
    required this.widthClass,
    required this.isLandscape,
  });

  final Size size;
  final WindowWidthClass widthClass;
  final bool isLandscape;

  /// Usa painel lateral (Studio Deck) quando há largura suficiente em paisagem ou tablet.
  bool get useSideControlDeck =>
      widthClass == WindowWidthClass.expanded ||
      (isLandscape && size.width >= 680);

  /// Tablets em retrato (ex.: Tab S10 Lite em pé) têm largura >= 600dp mas altura maior.
  bool get isTablet => size.shortestSide >= 600;

  static AdaptiveMetrics of(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final width = size.width;
    final widthClass = switch (width) {
      < 600 => WindowWidthClass.compact,
      < 840 => WindowWidthClass.medium,
      _ => WindowWidthClass.expanded,
    };
    return AdaptiveMetrics(
      size: size,
      widthClass: widthClass,
      isLandscape: size.width > size.height,
    );
  }
}
