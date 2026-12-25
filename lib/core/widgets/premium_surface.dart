import 'package:flutter/material.dart';
import '../theme/app_colors.dart';

/// A stationary pool of violet light. No blur layers or perpetual tickers.
class NightOwlAtmosphere extends StatelessWidget {
  final Widget child;
  const NightOwlAtmosphere({super.key, required this.child});

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(-.85, -1),
            radius: 1.5,
            colors: [
              AppColors.accentStart
                  .withValues(alpha: AppColors.isDarkMode ? .13 : .055),
              AppColors.bgBase.withValues(alpha: 0),
            ],
          ),
        ),
        child: child,
      );
}

/// Shared satin surfaces: a faint gradient and soft depth, no rim.
abstract class PremiumSurface {
  static BoxDecoration card({double radius = 24}) => BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: AppColors.isDarkMode
              ? const [Color(0xFF1B1C2E), Color(0xFF121625)]
              : const [Color(0xFFFFFFFF), Color(0xFFFAF9FD)],
        ),
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: Colors.black
                .withValues(alpha: AppColors.isDarkMode ? .19 : .045),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      );
}
