import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:night_owl_ub/core/l10n/tr.dart';
import 'package:night_owl_ub/core/utils/chat_links.dart';
import 'package:night_owl_ub/core/widgets/policy_links.dart';
import 'package:night_owl_ub/core/widgets/policy_screen.dart';

/// The pages of the site, read inside the app.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final policy in AppPolicy.values) {
    test('${policy.file}: the app shows every word and knows every link', () {
      final html = File('web/${policy.file}').readAsStringSync();
      final page = html.substring(
          html.indexOf('<article>') + 9, html.indexOf('</article>'));
      expect(
          {
            for (final m in RegExp('</?([a-z0-9]+)').allMatches(page)) m[1]
          }.difference({
            'h1', 'h2', 'p', 'ul', 'ol', 'li', 'strong', 'a', 'code', 'section' //
          }),
          isEmpty,
          reason: 'PolicyScreen does not know this tag');
      expect(page, isNot(contains('&')), reason: 'it would be shown as it is');
      String words(String text) => text
          .replaceAll(RegExp('<[^>]*>'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      final lines = readPolicy(html);
      expect(words([for (final line in lines) line.text].join(' ')),
          words(page));
      expect(lines.where((line) => line.tag == 'h1').length,
          page.contains('id="en"') ? 2 : 1,
          reason: 'the second title begins the English part');
      for (final m in RegExp('href="([^"]*)"').allMatches(page)) {
        final link = m[1]!;
        expect(
            link == '#en' ||
                link.startsWith('./#/') ||
                RegExp('^(mailto|tel|https):').hasMatch(link) ||
                AppPolicy.values.any((page) => link.startsWith(page.file)),
            isTrue,
            reason: link);
      }
    });
  }

  Future<GoRouter> show(WidgetTester tester, Widget home,
      {double scale = 1, Size size = const Size(390, 844)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => home),
      GoRoute(
          path: '/settings/delete-account',
          builder: (_, __) => const Scaffold(body: Text('delete here'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(
        routerConfig: router,
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!)));
    await tester.pumpAndSettle();
    return router;
  }

  testWidgets('terms and privacy open inside the app and go back',
      (tester) async {
    await show(tester,
        const Scaffold(body: Padding(padding: EdgeInsets.all(20), child: PolicyLinks())),
        scale: 2, size: const Size(320, 900));
    for (final (policy, words) in [
      (AppPolicy.terms, 'Нас, бүртгэл, зөвшөөрөл'),
      (AppPolicy.privacy, 'Та ямар мэдээлэл өгдөг вэ?')
    ]) {
      final button = find.widgetWithText(TextButton, policy.title);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
      expect(tester.getRect(button).right, lessThanOrEqualTo(320));
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(PolicyScreen), findsOneWidget);
      expect(find.textContaining(words, findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute(); // Android's back
      await tester.pumpAndSettle();
      expect(find.byType(PolicyScreen), findsNothing);
    }
  });

  testWidgets('its links: another page, the English part, a mail, the app',
      (tester) async {
    final outside = <Uri>[];
    final before = openExternalLink;
    openExternalLink = (uri) async {
      outside.add(uri);
      return false; // no mail app
    };
    addTearDown(() => openExternalLink = before);
    Future<void> tap(String words) async {
      final text = find.textRange.ofSubstring(words).first;
      await tester.ensureVisible(
          find.textContaining(words, findRichText: true).first);
      await tester.pumpAndSettle();
      await tester.tapOnText(text);
      await tester.pumpAndSettle();
    }

    ScrollPosition page() =>
        tester.state<ScrollableState>(find.byType(Scrollable).last).position;
    await show(tester, const PolicyScreen(AppPolicy.privacy));
    expect(page().pixels, 0);
    await tap('English version');
    final title = find.text('Night Owl UB privacy policy', findRichText: true);
    expect(tester.getTopLeft(title).dy, inInclusiveRange(56, 120));

    await tap('Юу устаж, юу үлдэх вэ');
    expect(find.text('Бүртгэл устгах'), findsOneWidget);
    await tap('вэб хувилбарын устгах хэсгийг');
    expect(find.text('delete here'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tap('osokhe@gmail.com');
    expect(outside.single.scheme, 'mailto');
    expect(find.text('Холбоосыг нээж чадсангүй'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('somebody who uses the app in English starts at the English part',
      (tester) async {
    appLanguage = 'en';
    addTearDown(() => appLanguage = 'mn');
    await show(tester, const PolicyScreen(AppPolicy.privacy));
    expect(find.text('Privacy policy'), findsOneWidget);
    expect(
        tester
            .getTopLeft(
                find.text('Night Owl UB privacy policy', findRichText: true))
            .dy,
        inInclusiveRange(56, 120));
    await tester.pumpWidget(const SizedBox());
  });
}
