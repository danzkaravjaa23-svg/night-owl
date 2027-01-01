import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/features/admin/screens/admin_records_screen.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';
import 'package:night_owl_ub/features/profile/screens/safety_list_screen.dart';
import 'package:night_owl_ub/features/profile/services/report_submission_service.dart';
import 'package:night_owl_ub/features/profile/services/safety_controls.dart';
import 'package:night_owl_ub/features/profile/widgets/block_report_sheet.dart';
import 'package:night_owl_ub/features/profile/widgets/mute_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _me = '10000000-0000-0000-0000-000000000001';
const _other = '20000000-0000-0000-0000-000000000002';

class _Session extends PublicationSession {
  @override
  String get ownerId => _me;
  @override
  String get token => 'captured-token';
  @override
  bool get isCurrent => true;
  @override
  void close() {}
}

/// Records reports; the account never changes under the form.
class _Reports extends ReportSubmissionService {
  final sent = <String>[];
  @override
  PublicationSession captureSession() => _Session();
  @override
  Stream<void> get sessionChanges => const Stream.empty();
  @override
  Future<void> submit(PublicationSession session,
      {required String targetType,
      required String targetId,
      required String reason,
      String? details}) async {
    sent.add('$targetType $targetId $reason');
  }
}

class _Controls extends SafetyControls {
  final mutes = <String, MuteState>{};
  final hidden = <String>{};
  final calls = <String>[];
  bool fail = false;

  /// Holds the answer of the server back.
  Completer<void>? hold;

  @override
  Future<List<SafetyAccount>> muted() async {
    if (fail) throw StateError('offline');
    return [
      for (final e in mutes.entries)
        SafetyAccount(id: e.key, username: 'night_owl', mute: e.value)
    ];
  }

  @override
  Future<List<SafetyAccount>> storyHidden() async =>
      [for (final id in hidden) SafetyAccount(id: id, username: 'night_owl')];

  @override
  Future<List<SafetyAccount>> blocked() async => const [];

  @override
  Future<void> setMute(String userId,
      {required bool posts, required bool stories}) async {
    calls.add('mute $userId posts=$posts stories=$stories');
    await hold?.future;
    if (fail) throw StateError('offline');
    if (posts || stories) {
      mutes[userId] = MuteState(posts: posts, stories: stories);
    } else {
      mutes.remove(userId);
    }
  }

  @override
  Future<void> setStoryHidden(String userId, {required bool hidden}) async {
    calls.add('hide $userId $hidden');
    if (fail) throw StateError('offline');
    hidden ? this.hidden.add(userId) : this.hidden.remove(userId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Controls controls;
  late _Reports reports;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    controls = _Controls();
    reports = _Reports();
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-only-anon-key',
      debug: false,
      httpClient: MockClient((request) async => http.Response('[]', 200,
          headers: {'content-type': 'application/json'}, request: request)),
      authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          detectSessionInUri: false,
          localStorage: EmptyLocalStorage()),
    );
  });
  tearDown(() async => Supabase.instance.dispose());

  Future<void> pump(WidgetTester tester, Widget home,
      {Size size = const Size(390, 1400), double text = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(ProviderScope(overrides: [
      sessionUserIdProvider.overrideWithValue(_me),
      safetyControlsProvider.overrideWithValue(controls),
      reportSubmissionServiceProvider.overrideWithValue(reports),
    ], child: MaterialApp(theme: AppTheme.dark, home: home)));
    await tester.pumpAndSettle();
  }

  Widget opener(void Function(BuildContext) open) => Scaffold(
      body: Builder(
          builder: (context) => TextButton(
              onPressed: () => open(context), child: const Text('Open'))));

  test('report reasons follow Instagram and the server accepts them', () {
    final post = reportReasonsFor('post').map((r) => r.code).toList();
    expect(post.first, 'dislike');
    expect(
        post,
        containsAll([
          'harassment',
          'self_harm',
          'violence',
          'hate',
          'restricted_goods',
          'nudity',
          'child_safety',
          'spam',
          'false_info',
          'ip',
          'other'
        ]));
    expect(post, isNot(contains('impersonation')));
    final user = reportReasonsFor('user').map((r) => r.code).toList();
    expect(user, containsAll(['impersonation', 'underage']));
    // Everything but "dislike" (never sent) is a code the server takes.
    for (final code in {...post, ...user}..remove('dislike')) {
      expect(reportReasonCodes, contains(code));
      expect(adminReportReason(code), isNotNull, reason: code);
    }
  });

  test('who is muted stays known when the server does not answer', () async {
    controls.mutes[_other] = const MuteState(posts: true);
    final container = ProviderContainer(overrides: [
      sessionUserIdProvider.overrideWithValue(_me),
      safetyControlsProvider.overrideWithValue(controls),
    ]);
    addTearDown(container.dispose);
    expect((await container.read(mutesProvider.future)).keys, [_other]);
    controls.fail = true;
    container.invalidate(mutesProvider);
    expect((await container.read(mutesProvider.future)).keys, [_other]);
  });

  testWidgets('"Надад таалагдахгүй байна" sends nothing and offers mute',
      (tester) async {
    await pump(
        tester,
        opener((context) => showReportSheet(context,
            targetType: 'post',
            targetId: 'p1',
            authorId: _other,
            authorName: 'night_owl')));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('report-reason-dislike')));
    await tester.pumpAndSettle();
    expect(find.text('Модераторт илгээх'), findsNothing);
    expect(find.byKey(const ValueKey('report-dislike-block')), findsOneWidget);
    await tester
        .ensureVisible(find.byKey(const ValueKey('report-dislike-mute')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('report-dislike-mute')));
    await tester.pumpAndSettle();
    // The mute sheet replaces the report form.
    expect(find.text('Юунд мэдээлэх вэ?'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('mute-posts')));
    await tester.pumpAndSettle();
    expect(controls.calls, ['mute $_other posts=true stories=false']);
    expect(reports.sent, isEmpty);
  });

  testWidgets('an account report can say it pretends to be someone else',
      (tester) async {
    await pump(
        tester,
        opener((context) => showReportSheet(context,
            targetType: 'user', targetId: _other, authorName: 'night_owl')));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Өөр хүний дүр эсгэж байна'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Модераторт илгээх'));
    await tester.tap(find.text('Модераторт илгээх'));
    await tester.pumpAndSettle();
    expect(reports.sent, ['user $_other impersonation']);
    expect(find.textContaining('Мэдээлэл хүлээн авлаа'), findsOneWidget);
  });

  testWidgets('a mute that fails to save switches back and says so',
      (tester) async {
    controls.fail = true;
    await pump(
        tester,
        opener((context) => showUserOptionsSheet(context,
            userId: _other, username: 'night_owl')));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('user-mute')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mute-stories')));
    await tester.pumpAndSettle();
    expect(controls.calls, ['mute $_other posts=false stories=true']);
    expect(find.text('Хадгалж чадсангүй. Дахин оролдоно уу.'), findsOneWidget);
    expect(
        tester
            .widget<SwitchListTile>(find.byKey(const ValueKey('mute-stories')))
            .value,
        isFalse);
  });

  testWidgets('the profile menu hides my story from someone and back',
      (tester) async {
    await pump(
        tester,
        opener((context) => showUserOptionsSheet(context,
            userId: _other, username: 'night_owl')));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Story-гоо энэ хүнээс нуух'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('user-hide-story')));
    await tester.pumpAndSettle();
    expect(controls.calls, ['hide $_other true']);
    expect(find.text('Таны story @night_owl-д харагдахгүй боллоо.'),
        findsOneWidget);

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Story-гоо дахин харуулах'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('user-hide-story')));
    await tester.pumpAndSettle();
    expect(controls.calls.last, 'hide $_other false');
  });

  testWidgets('Settings lists muted accounts and unmutes', (tester) async {
    controls.mutes[_other] = const MuteState(posts: true);
    await pump(tester, const SafetyListScreen(list: SafetyList.muted));
    expect(find.text('night_owl'), findsOneWidget);
    expect(find.text('Нийтлэл'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('safety-undo-$_other')));
    await tester.pumpAndSettle();
    expect(controls.calls, ['mute $_other posts=false stories=false']);
    expect(find.text('Та хэнийг ч дуугүй болгоогүй байна.'), findsOneWidget);
  });

  for (final text in [1.0, 2.0]) {
    testWidgets('a muted person can be read beside the button, text x$text',
        (tester) async {
      controls.mutes[_other] = const MuteState(posts: true);
      await pump(tester, const SafetyListScreen(list: SafetyList.muted),
          size: const Size(360, 1400), text: text);
      final name = tester.getRect(find.text('night_owl'));
      final undo =
          tester.getRect(find.byKey(const ValueKey('safety-undo-$_other')));
      expect(name.overlaps(undo), isFalse);
      // On one line, not letter under letter.
      expect(name.height, lessThan(30 * text));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the largest text on a low screen leaves the last switch in reach',
      (tester) async {
    await pump(
        tester,
        opener((context) =>
            showMuteSheet(context, userId: _other, username: 'night_owl')),
        size: const Size(360, 560),
        text: 2);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final last = find.byKey(const ValueKey('mute-stories'));
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(controls.calls, ['mute $_other posts=false stories=true']);
  });

  testWidgets('leaving before the answer does not call a change a failure',
      (tester) async {
    controls
      ..mutes[_other] = const MuteState(posts: true)
      ..hold = Completer<void>();
    await pump(
        tester,
        opener((context) => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => const SafetyListScreen(list: SafetyList.muted)))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('safety-undo-$_other')));
    await tester.pump();
    Navigator.of(tester.element(find.byType(SafetyListScreen))).pop();
    await tester.pumpAndSettle();
    controls.hold!.complete();
    await tester.pumpAndSettle();
    expect(controls.mutes, isEmpty);
    expect(find.textContaining('Хадгалж чадсангүй'), findsNothing);
  });
}
