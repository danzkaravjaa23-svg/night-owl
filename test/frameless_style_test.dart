// The interface draws no frames around its controls (tester note of
// 2026-12-13: "the square frames look crude, and there are too many").
// An element is told apart by its tone and a soft shadow; an outline means
// focus, a selection or an error.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/app_radii.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/core/widgets/glass_icon_button.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/dm/widgets/search_field.dart';
import 'package:night_owl_ub/features/instants/instants_row.dart';
import 'package:night_owl_ub/features/instants/instants_service.dart';

BoxDecoration _animatedDecoration(WidgetTester tester, Finder within) => tester
    .widget<AnimatedContainer>(find
        .descendant(of: within, matching: find.byType(AnimatedContainer))
        .first)
    .decoration! as BoxDecoration;

void main() {
  setUp(() => GoogleFonts.config.allowRuntimeFetching = false);

  test('the corner scale is one step rounder', () {
    expect([AppRadii.sm, AppRadii.md, AppRadii.lg, AppRadii.xl],
        [10.0, 16.0, 24.0, 32.0]);
  });

  for (final (name, theme) in [
    ('light', AppTheme.light),
    ('dark', AppTheme.dark)
  ]) {
    test('$name theme: cards, fields, chips, menus and dialogs have no frame',
        () {
      expect((theme.cardTheme.shape! as RoundedRectangleBorder).side,
          BorderSide.none);
      final input = theme.inputDecorationTheme;
      expect((input.enabledBorder! as OutlineInputBorder).borderSide,
          BorderSide.none);
      expect((input.focusedBorder! as OutlineInputBorder).borderSide.width,
          greaterThan(1),
          reason: 'the focus ring stays');
      expect(theme.chipTheme.side, BorderSide.none);
      expect((theme.popupMenuTheme.shape! as RoundedRectangleBorder).side,
          BorderSide.none);
      final dialog = theme.dialogTheme.shape! as RoundedRectangleBorder;
      expect(dialog.side, BorderSide.none);
      expect(dialog.borderRadius, AppRadii.xlR);
      expect((theme.snackBarTheme.shape! as RoundedRectangleBorder).side,
          BorderSide.none);
    });
  }

  testWidgets('search field: a capsule whose only outline is the focus ring',
      (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
            body: Padding(
                padding: const EdgeInsets.all(20),
                child: SearchField(controller: controller, hint: 'Хайх')))));
    final field = find.byType(SearchField);
    final idle = _animatedDecoration(tester, field);
    expect(idle.borderRadius, AppRadii.pillR);
    expect((idle.border! as Border).top.color, Colors.transparent);
    final before = tester.getTopLeft(find.byType(TextField));

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    final focused = (_animatedDecoration(tester, field).border! as Border).top;
    expect(focused.color.a, greaterThan(0.5));
    expect(focused.width, (idle.border! as Border).top.width,
        reason: 'the ring must not push the text');
    expect(tester.getTopLeft(find.byType(TextField)), before);
  });

  testWidgets('round icon button: a flat disc without a rim', (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
            body: Center(
                child: GlassIconButton(
                    icon: Icons.search, tooltip: 'Хайх', onTap: () {})))));
    final disc = _animatedDecoration(tester, find.byType(GlassIconButton));
    expect(disc.gradient, isNull);
    expect(disc.color, AppColors.control);
    expect((disc.border! as Border).top.color, Colors.transparent);
  });

  testWidgets('instants join another rail as bottom-aligned cells',
      (tester) async {
    await tester.pumpWidget(ProviderScope(
        overrides: [
          instantInboxProvider
              .overrideWith((ref) async => const <InstantSender>[]),
          sessionUserIdProvider.overrideWith((ref) => 'me'),
        ],
        child: MaterialApp(
            theme: AppTheme.light,
            home: Scaffold(
                body: SizedBox(
                    height: 170,
                    child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: const [InstantsRow(inline: true)]))))));
    await tester.pumpAndSettle();
    final camera = find.byKey(const ValueKey('instant-camera'));
    expect(camera, findsOneWidget);
    final rail = tester.getRect(find.byType(InstantsRow));
    final cell = tester.getRect(camera);
    expect(rail.height, 170);
    expect(cell.height, lessThan(110), reason: 'as tall as its content');
    expect(cell.bottom, rail.bottom, reason: 'sits on the rail bottom');
    expect(tester.takeException(), isNull);
  });

  test('plain hairline frames do not come back', () {
    // A frame in the hairline colour around a filled box is the old look.
    // What is left on purpose: the two "pick a member" check rings and the
    // thin ring that parts a pale avatar from the page.
    final frame = RegExp(
        r'Border\.all\(\s*color:\s*AppColors\s*\.\s*(?:dyn)?[hH]airline2?(?:Dark|Light)?\b');
    final found = <String>{
      for (final file in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart')))
        if (frame.hasMatch(file.readAsStringSync()))
          file.path.replaceAll('\\', '/'),
    };
    expect(found, {
      'lib/features/dm/screens/group_thread_screen.dart',
      'lib/features/dm/widgets/create_group_sheet.dart',
      'lib/features/feed/screens/feed_screen.dart',
    });
  });
}
