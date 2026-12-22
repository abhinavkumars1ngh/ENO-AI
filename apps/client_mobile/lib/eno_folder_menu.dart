import 'dart:ui';
import 'package:flutter/material.dart';

class EnoFolderItem {
  const EnoFolderItem({
    required this.label,
    required this.icon,
    required this.tint,
    required this.onTap,
    this.enabled = true,
  });

  final String label;
  final IconData icon;
  final Color tint;
  final VoidCallback onTap;
  final bool enabled;
}

/// Opens a compact, frosted OneUI-inspired 3x3 floating folder popup anchored
/// near the top-right of the screen — never eating the whole screen.
Future<void> showEnoFolderPopup(
  BuildContext context, {
  required String title,
  required List<EnoFolderItem> items,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close ENO folder',
    barrierColor: Colors.black.withValues(alpha: 0.24),
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (ctx, _, _) {
      final cs = Theme.of(ctx).colorScheme;
      final isDark = Theme.of(ctx).brightness == Brightness.dark;
      final topInset = MediaQuery.of(ctx).padding.top;
      return Stack(
        children: [
          Positioned(
            top: topInset + 56,
            right: 14,
            width: 288,
            child: Material(
              color: Colors.transparent,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(28),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                    decoration: BoxDecoration(
                      color: isDark
                          ? cs.surfaceContainer.withValues(alpha: 0.88)
                          : cs.surface.withValues(alpha: 0.94),
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(
                        color: cs.outlineVariant.withValues(alpha: 0.55),
                        width: 0.9,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.14),
                          blurRadius: 28,
                          offset: const Offset(0, 12),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                title,
                                style: Theme.of(ctx).textTheme.titleMedium
                                    ?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.2,
                                    ),
                              ),
                            ),
                            InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: () => Navigator.of(ctx).pop(),
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 18,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: items.length,
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 3,
                                mainAxisSpacing: 14,
                                crossAxisSpacing: 12,
                                childAspectRatio: 0.86,
                              ),
                          itemBuilder: (_, idx) {
                            final item = items[idx];
                            final tileBg = isDark
                                ? item.tint.withValues(alpha: 0.22)
                                : item.tint.withValues(alpha: 0.16);
                            final iconColor = isDark
                                ? Color.lerp(item.tint, Colors.white, 0.35)!
                                : Color.lerp(item.tint, Colors.black, 0.22)!;
                            return Opacity(
                              opacity: item.enabled ? 1.0 : 0.4,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(20),
                                onTap: item.enabled
                                    ? () {
                                        Navigator.of(ctx).pop();
                                        item.onTap();
                                      }
                                    : null,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 56,
                                      height: 56,
                                      decoration: BoxDecoration(
                                        color: tileBg,
                                        borderRadius: BorderRadius.circular(18),
                                        border: Border.all(
                                          color: item.tint.withValues(alpha: 0.28),
                                          width: 0.8,
                                        ),
                                      ),
                                      child: Icon(
                                        item.icon,
                                        size: 25,
                                        color: iconColor,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      item.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: Theme.of(ctx).textTheme.labelSmall
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 11,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
    transitionBuilder: (_, anim, _, child) {
      final curved = CurvedAnimation(
        parent: anim,
        curve: Curves.easeOutBack,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.86, end: 1.0).animate(curved),
          alignment: Alignment.topRight,
          child: child,
        ),
      );
    },
  );
}
