import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

enum EnoThemePreset {
  system('system', 'System', 'Follows Android light & dark', Icons.brightness_auto_outlined),
  warmIvory('warm_ivory', 'Warm Ivory', 'Soft cream & deep forest green', Icons.wb_sunny_outlined),
  forestDark('forest_dark', 'Forest Dark', 'Calm obsidian green & sage', Icons.dark_mode_outlined),
  oledMidnight('oled_midnight', 'OLED Midnight', 'Pure black for AMOLED screens', Icons.nights_stay_outlined),
  warmEspresso('warm_espresso', 'Warm Espresso', 'Cozy dark cocoa & muted gold', Icons.coffee_outlined);

  const EnoThemePreset(this.id, this.label, this.subtitle, this.icon);
  final String id;
  final String label;
  final String subtitle;
  final IconData icon;

  static EnoThemePreset fromId(String? id) {
    for (final p in values) {
      if (p.id == id) return p;
    }
    return EnoThemePreset.system;
  }
}

class EnoThemeController {
  EnoThemeController._();
  static final EnoThemeController instance = EnoThemeController._();

  static const _storageKey = 'eno_theme_preset_v1';
  static const _storage = FlutterSecureStorage();

  final ValueNotifier<EnoThemePreset> preset = ValueNotifier(EnoThemePreset.system);
  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final saved = await _storage.read(key: _storageKey);
      if (saved != null && saved.isNotEmpty) {
        preset.value = EnoThemePreset.fromId(saved);
      }
    } catch (_) {}
  }

  Future<void> setPreset(EnoThemePreset next) async {
    preset.value = next;
    try {
      await _storage.write(key: _storageKey, value: next.id);
    } catch (_) {}
  }

  ThemeMode get themeMode {
    switch (preset.value) {
      case EnoThemePreset.system:
        return ThemeMode.system;
      case EnoThemePreset.warmIvory:
        return ThemeMode.light;
      case EnoThemePreset.forestDark:
      case EnoThemePreset.oledMidnight:
      case EnoThemePreset.warmEspresso:
        return ThemeMode.dark;
    }
  }

  ThemeData buildLightTheme() {
    final cs = ColorScheme.fromSeed(
      seedColor: const Color(0xFF24483C),
      brightness: Brightness.light,
    ).copyWith(
      primary: const Color(0xFF24483C),
      secondary: const Color(0xFF805334),
      tertiary: const Color(0xFFC89B3C),
      surface: const Color(0xFFFAF6ED),
      surfaceContainerLow: const Color(0xFFF5F0E4),
      surfaceContainer: const Color(0xFFF0E9DA),
      surfaceContainerHighest: const Color(0xFFE8DFCD),
      outlineVariant: const Color(0xFFD6CCB9),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: cs,
      scaffoldBackgroundColor: const Color(0xFFFAF6ED),
      appBarTheme: AppBarTheme(
        backgroundColor: const Color(0xFFFAF6ED),
        foregroundColor: cs.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Color(0xFFFAF6ED),
        surfaceTintColor: Colors.transparent,
      ),
      dividerTheme: DividerThemeData(
        color: cs.outlineVariant.withValues(alpha: 0.6),
        thickness: 0.8,
      ),
    );
  }

  ThemeData buildDarkTheme() {
    switch (preset.value) {
      case EnoThemePreset.oledMidnight:
        final cs = ColorScheme.fromSeed(
          seedColor: const Color(0xFF83C1B5),
          brightness: Brightness.dark,
        ).copyWith(
          primary: const Color(0xFF93D5C8),
          secondary: const Color(0xFFE5B84E),
          surface: const Color(0xFF000000),
          surfaceContainerLow: const Color(0xFF0B0C0E),
          surfaceContainer: const Color(0xFF111316),
          surfaceContainerHighest: const Color(0xFF191C20),
          outlineVariant: const Color(0xFF262A30),
        );
        return ThemeData(
          useMaterial3: true,
          colorScheme: cs,
          scaffoldBackgroundColor: const Color(0xFF000000),
          appBarTheme: const AppBarTheme(
            backgroundColor: Color(0xFF000000),
            elevation: 0,
            scrolledUnderElevation: 0,
          ),
          bottomSheetTheme: const BottomSheetThemeData(
            backgroundColor: Color(0xFF0B0C0E),
            surfaceTintColor: Colors.transparent,
          ),
        );
      case EnoThemePreset.warmEspresso:
        final cs = ColorScheme.fromSeed(
          seedColor: const Color(0xFFE5B84E),
          brightness: Brightness.dark,
        ).copyWith(
          primary: const Color(0xFFE5B84E),
          secondary: const Color(0xFFC49A6C),
          surface: const Color(0xFF16120F),
          surfaceContainerLow: const Color(0xFF1E1914),
          surfaceContainer: const Color(0xFF261F19),
          surfaceContainerHighest: const Color(0xFF302720),
          outlineVariant: const Color(0xFF3E332A),
        );
        return ThemeData(
          useMaterial3: true,
          colorScheme: cs,
          scaffoldBackgroundColor: const Color(0xFF16120F),
          appBarTheme: const AppBarTheme(
            backgroundColor: Color(0xFF16120F),
            elevation: 0,
            scrolledUnderElevation: 0,
          ),
          bottomSheetTheme: const BottomSheetThemeData(
            backgroundColor: Color(0xFF1E1914),
            surfaceTintColor: Colors.transparent,
          ),
        );
      case EnoThemePreset.system:
      case EnoThemePreset.warmIvory:
      case EnoThemePreset.forestDark:
        final cs = ColorScheme.fromSeed(
          seedColor: const Color(0xFF83C1B5),
          brightness: Brightness.dark,
        ).copyWith(
          primary: const Color(0xFF83C1B5),
          secondary: const Color(0xFFE5B84E),
          surface: const Color(0xFF101513),
          surfaceContainerLow: const Color(0xFF151C19),
          surfaceContainer: const Color(0xFF1A231F),
          surfaceContainerHighest: const Color(0xFF222D28),
          outlineVariant: const Color(0xFF2D3B35),
        );
        return ThemeData(
          useMaterial3: true,
          colorScheme: cs,
          scaffoldBackgroundColor: const Color(0xFF101513),
          appBarTheme: const AppBarTheme(
            backgroundColor: Color(0xFF101513),
            elevation: 0,
            scrolledUnderElevation: 0,
          ),
          bottomSheetTheme: const BottomSheetThemeData(
            backgroundColor: Color(0xFF151C19),
            surfaceTintColor: Colors.transparent,
          ),
        );
    }
  }
}

/// Minimalist bottom sheet to switch ENO's app-wide theme preset.
Future<void> showEnoThemePickerSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (ctx) {
      return ValueListenableBuilder<EnoThemePreset>(
        valueListenable: EnoThemeController.instance.preset,
        builder: (ctx, current, _) {
          final cs = Theme.of(ctx).colorScheme;
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Appearance',
                  style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Choose a calm theme for ENO across chat, calendar, and fitness.',
                  style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 14),
                for (final p in EnoThemePreset.values) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () {
                        unawaited(EnoThemeController.instance.setPreset(p));
                        Navigator.of(ctx).pop();
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: current == p
                              ? cs.primaryContainer.withValues(alpha: 0.45)
                              : cs.surfaceContainer,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: current == p
                                ? cs.primary
                                : cs.outlineVariant.withValues(alpha: 0.5),
                            width: current == p ? 1.4 : 0.8,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              p.icon,
                              size: 20,
                              color: current == p ? cs.primary : cs.onSurfaceVariant,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    p.label,
                                    style: Theme.of(ctx).textTheme.titleSmall
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                  Text(
                                    p.subtitle,
                                    style: Theme.of(ctx).textTheme.bodySmall
                                        ?.copyWith(color: cs.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                            if (current == p)
                              Icon(Icons.check_circle, size: 20, color: cs.primary),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      );
    },
  );
}
