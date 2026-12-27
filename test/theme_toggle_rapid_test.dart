import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/theme_provider.dart';
import 'package:night_owl_ub/core/widgets/eclipse_theme_toggle.dart';
import 'package:night_owl_ub/core/widgets/theme_reveal.dart';
import 'package:night_owl_ub/core/widgets/theme_toggle_button.dart';

/// However fast it is tapped, the switch shows the theme of the page.
void main() {
  tearDown(() => AppColors.isDarkMode = true);

  for (final taps in [2, 3, 6, 7]) {
    for (final gap in [0, 90, 400]) {
      testWidgets('$taps taps, $gap ms apart', (tester) async {
        final saved = <String>[];
        await tester.pumpWidget(ProviderScope(
            overrides: [
              themeModeProvider.overrideWith((_) => ThemeModeNotifier(
                  readMode: () async => 'dark',
                  writeMode: (mode) async {
                    saved.add(mode);
                    return true;
                  })),
            ],
            child: Consumer(
                builder: (_, ref, __) => MaterialApp(
                    theme: ThemeData.light(),
                    darkTheme: ThemeData.dark(),
                    themeAnimationDuration: Duration.zero,
                    themeMode: ref.watch(themeModeProvider),
                    builder: (_, page) => ThemeReveal(child: page!),
                    home: const Scaffold(
                        body: Center(child: ThemeToggleButton()))))));
        await tester.pumpAndSettle();
        for (var i = 0; i < taps; i++) {
          await tester.tap(find.byType(ThemeToggleButton));
          // The picture of the screen is taken outside the test's clock.
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 15)));
          await tester.pump(Duration(milliseconds: gap));
        }
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 15)));
          await tester.pump(const Duration(milliseconds: 200));
        }
        await tester.pumpAndSettle();
        final dark = taps.isEven;
        final semantics = tester.widget<Semantics>(find
            .descendant(
                of: find.byType(EclipseThemeToggle),
                matching: find.byType(Semantics))
            .first);
        expect(semantics.properties.toggled, dark, reason: 'the switch');
        expect(
            Theme.of(tester.element(find.byType(ThemeToggleButton))).brightness,
            dark ? Brightness.dark : Brightness.light,
            reason: 'the page');
        expect(AppColors.isDarkMode, dark, reason: 'the colours');
        expect(saved.last, dark ? 'dark' : 'light', reason: 'what is kept');
        expect(tester.takeException(), isNull);
      });
    }
  }
}
