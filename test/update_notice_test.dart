import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/widgets/update_notice.dart';

Widget _app(
        {required int? installed, required int? latest, List<Uri>? opened}) =>
    ProviderScope(
        overrides: [
          installedBuildProvider.overrideWith((_) async => installed),
          appReleaseProvider.overrideWith((_) async => latest == null
              ? null
              : (build: latest, url: Uri.parse('itms-beta://'))),
        ],
        child: MaterialApp(
            home: UpdateNotice(
                open: (uri) async {
                  opened?.add(uri);
                  return true;
                },
                child: const Scaffold(body: Text('app')))));

void main() {
  testWidgets('a newer build shows the bar, opens the link and can be closed',
      (tester) async {
    final opened = <Uri>[];
    await tester.pumpWidget(_app(installed: 11, latest: 12, opened: opened));
    await tester.pumpAndSettle();
    expect(find.text('Шинэ хувилбар 12 гарлаа'), findsOneWidget);
    expect(find.text('app'), findsOneWidget);

    await tester.tap(find.text('Шинэчлэх'));
    await tester.pumpAndSettle();
    expect(opened, [Uri.parse('itms-beta://')]);

    await tester.tap(find.byTooltip('Хаах'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Шинэ хувилбар'), findsNothing);
    expect(find.text('app'), findsOneWidget);
  });

  testWidgets('the current build, an older row or no answer shows nothing',
      (tester) async {
    for (final (installed, latest) in [
      (12, 12),
      (13, 12),
      (12, null),
      (null, 12)
    ]) {
      await tester.pumpWidget(_app(installed: installed, latest: latest));
      await tester.pumpAndSettle();
      expect(find.textContaining('Шинэ хувилбар'), findsNothing,
          reason: '$installed/$latest');
      await tester.pumpWidget(const SizedBox());
    }
  });
}
