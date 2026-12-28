import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/features/admin/providers/admin_console_provider.dart';
import 'package:night_owl_ub/features/admin/screens/admin_panel_screen.dart';
import 'package:night_owl_ub/features/admin/screens/admin_users_screen.dart';
import 'package:night_owl_ub/features/admin/screens/admin_reports_screen.dart';
import 'package:night_owl_ub/features/admin/screens/admin_audit_screen.dart';
import 'package:night_owl_ub/features/admin/screens/admin_content_screen.dart';
import 'package:night_owl_ub/features/admin/services/admin_console_service.dart';
import 'package:night_owl_ub/features/admin/widgets/admin_gate.dart';
import 'package:night_owl_ub/features/auth/services/second_step.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_attachment_tiles.dart';
import 'package:night_owl_ub/features/dm/widgets/voice_message.dart';
import 'admin_console_fixture.dart';

class _Step extends SecondStep {
  @override
  final bool on;
  const _Step(this.on);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AdminConsoleFixtureService service;
  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    service = AdminConsoleFixtureService();
  });
  Future<void> render(WidgetTester tester, Widget screen,
      {double width = 390,
      double scale = 1,
      bool dark = true,
      bool twoStep = false}) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => AppColors.isDarkMode = true);
    AppColors.isDarkMode = dark;
    await tester.pumpWidget(ProviderScope(
        overrides: [
          adminConsoleServiceProvider.overrideWithValue(service),
          secondStepProvider.overrideWithValue(_Step(twoStep)),
        ],
        child: MaterialApp(
            navigatorObservers: [adminRouteObserver],
            theme: dark ? AppTheme.dark : AppTheme.light,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!),
            home: screen)));
    await tester.pump();
  }

  Future<void> openReportAction(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Удирдах үйлдлүүд').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Шийдвэрлэсэн гэж тэмдэглэх'));
    await tester.pumpAndSettle();
  }

  testWidgets('server denied gate never mounts users or issues list requests',
      (tester) async {
    service.summaryFailure = const AdminConsoleFailure('denied');
    await render(tester, const AdminUsersScreen());
    await tester.pumpAndSettle();
    expect(find.text('Хандах эрхгүй'), findsOneWidget);
    expect(service.summaryCalls, 1);
    expect(service.requests, isEmpty);
    expect(find.byType(TextField), findsNothing);
  });
  testWidgets(
      'returning from a page hides cached admin child until fresh server authorization',
      (tester) async {
    final protected = AdminGate(child: Builder(builder: (context) {
      return Scaffold(
          body: TextButton(
              onPressed: () {
                Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (context) {
                  return Scaffold(
                      body: TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('Return')));
                }));
              },
              child: const Text('Authorized admin details')));
    }));
    await render(tester, protected);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Authorized admin details'));
    await tester.pumpAndSettle();
    service.summaryPending = Completer<AdminConsoleSummary>();
    await tester.tap(find.text('Return'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(service.summaryCalls, 2);
    expect(find.text('Authorized admin details'), findsNothing);
    expect(find.text('Серверээс эрхийг шалгаж байна…'), findsOneWidget);
    service.summaryPending!.completeError(const AdminConsoleFailure('denied'));
    await tester.pumpAndSettle();
    expect(find.text('Хандах эрхгүй'), findsOneWidget);
    expect(find.text('Authorized admin details'), findsNothing);
  });
  testWidgets(
      'pending authorization mounts no report child until server result',
      (tester) async {
    service.summaryPending = Completer<AdminConsoleSummary>();
    await render(tester, const AdminReportsScreen());
    expect(service.requests, isEmpty);
    expect(find.text('Залилан, луйвар эсвэл спам'), findsNothing);
    service.summaryPending!
        .complete(const AdminConsoleSummary(adminFixtureOwner, {}));
    await tester.pumpAndSettle();
    expect(service.requests.single.kind, 'reports');
    expect(find.text('Залилан, луйвар эсвэл спам'), findsOneWidget);
  });
  testWidgets('the dashboard asks for the second step until it is on',
      (tester) async {
    final off = find.byKey(const ValueKey('admin-two-step-off'));
    await render(tester, const AdminPanelScreen());
    await tester.pumpAndSettle();
    expect(off, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await render(tester, const AdminPanelScreen(), twoStep: true);
    await tester.pumpAndSettle();
    expect(off, findsNothing);
    await tester.scrollUntilVisible(find.text('2 шатлалт нэвтрэлт'), 80);
  });
  testWidgets('missing migration shows recovery instead of an empty dashboard',
      (tester) async {
    service.summaryFailure = const AdminConsoleFailure('unavailable');
    await render(tester, const AdminPanelScreen());
    await tester.pumpAndSettle();
    expect(find.textContaining('хараахан суулгагдаагүй'), findsOneWidget);
    expect(find.text('Хамт олноо хамгаалъя'), findsNothing);
    service.summaryFailure = null;
    await tester.tap(find.text('Дахин оролдох'));
    await tester.pumpAndSettle();
    expect(service.summaryCalls, 2);
    expect(find.text('Хамт олноо хамгаалъя'), findsOneWidget);
  });
  testWidgets(
      'reason is required and rejected action remains visible without optimistic success',
      (tester) async {
    service.actionFailure = const AdminConsoleFailure('conflict');
    await render(tester, const AdminReportsScreen());
    await tester.pumpAndSettle();
    await openReportAction(tester);
    await tester.tap(find.text('Баталгаажуулах'));
    await tester.pumpAndSettle();
    expect(service.actions, isEmpty);
    expect(find.textContaining('3–1000'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Контентыг шалгасан');
    await tester.tap(find.text('Баталгаажуулах'));
    await tester.pumpAndSettle();
    expect(service.actions, hasLength(1));
    expect(find.textContaining('Мэдээлэл өөрчлөгдсөн'), findsOneWidget);
    expect(service.rows['reports']!.first['status'], 'pending');
    expect(find.text('Үйлдлийг хадгалж, аудитын түүхэнд бүртгэлээ.'),
        findsNothing);
  });
  testWidgets(
      'pending action is disabled and success is shown only after receipt',
      (tester) async {
    service.actionPending = Completer<void>();
    await render(tester, const AdminReportsScreen());
    await tester.pumpAndSettle();
    await openReportAction(tester);
    await tester.enterText(find.byType(TextField), 'Контентыг шалгасан');
    await tester.tap(find.text('Баталгаажуулах'));
    await tester.pump();
    expect(service.rows['reports']!.first['status'], 'pending');
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Хадгалж байна…'))
            .onPressed,
        isNull);
    service.actionPending!.complete();
    await tester.pumpAndSettle();
    expect(service.rows['reports']!.first['status'], 'resolved');
    expect(find.text('Залилан, луйвар эсвэл спам'), findsNothing);
    expect(find.text('Үйлдлийг хадгалж, аудитын түүхэнд бүртгэлээ.'),
        findsOneWidget);
  });
  testWidgets(
      'account change removes report data and open confirmation before a late completion',
      (tester) async {
    service.actionPending = Completer<void>();
    await render(tester, const AdminReportsScreen());
    await tester.pumpAndSettle();
    await openReportAction(tester);
    await tester.enterText(find.byType(TextField), 'Контентыг шалгасан');
    await tester.tap(find.text('Баталгаажуулах'));
    await tester.pump();
    service.currentSession!
        .invalidate(const AdminConsoleFailure('session_changed'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Залилан, луйвар эсвэл спам'), findsNothing);
    expect(find.textContaining('Нэвтрэх бүртгэл өөрчлөгдлөө'), findsOneWidget);
    service.actionPending!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Үйлдлийг хадгалж, аудитын түүхэнд бүртгэлээ.'),
        findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'uncertain action warns against retry and disables repeat submission',
      (tester) async {
    service.actionFailure = const AdminConsoleFailure('action_uncertain');
    await render(tester, const AdminReportsScreen());
    await tester.pumpAndSettle();
    await openReportAction(tester);
    await tester.enterText(find.byType(TextField), 'Контентыг шалгасан');
    await tester.tap(find.text('Баталгаажуулах'));
    await tester.pumpAndSettle();
    expect(find.textContaining('хадгалагдсан байж болно'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Баталгаажуулах'))
            .onPressed,
        isNull);
    expect(service.actions, hasLength(1));
  });
  testWidgets(
      'records title shows once and destructive actions use danger colours',
      (tester) async {
    await render(tester, const AdminReportsScreen());
    await tester.pumpAndSettle();
    // DS-06: the header carries the page title; the intro does not repeat it.
    expect(find.text('Мэдээллүүд'), findsOneWidget);
    expect(find.byTooltip('Буцах'), findsOneWidget);
    await tester.tap(find.byTooltip('Удирдах үйлдлүүд').first);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text('Нийтлэлийг устгах')).style?.color,
        AppColors.danger);
    await tester.tap(find.text('Нийтлэлийг устгах'));
    await tester.pumpAndSettle();
    // DS-03: a destructive confirmation is white on the danger fill.
    final style = tester
        .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Баталгаажуулах'))
        .style;
    expect(style?.backgroundColor?.resolve(<WidgetState>{}),
        AppColors.dangerFill);
    expect(style?.foregroundColor?.resolve(<WidgetState>{}), Colors.white);
    await tester.tap(find.text('Болих'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(service.actions, isEmpty);
  });
  for (final dark in [true, false]) {
    for (final entry in const [
      ('dashboard', AdminPanelScreen()),
      ('users', AdminUsersScreen()),
      ('reports', AdminReportsScreen()),
      ('audit', AdminAuditScreen()),
      ('content', AdminContentScreen()),
    ]) {
      testWidgets(
          '${entry.$1} remains readable at 320px large text in ${dark ? 'night' : 'day'}',
          (tester) async {
        await render(tester, entry.$2, width: 320, scale: 1.5, dark: dark);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(service.summaryCalls, 1);
        await tester.drag(find.byType(ListView).first, const Offset(0, -500));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
      'review requires full-review affirmation and a reason, then submits once',
      (tester) async {
    service.actionPending = Completer<void>();
    await render(tester, const AdminContentScreen());
    await tester.pumpAndSettle();
    expect(find.textContaining('Шалгах шинэ нийтлэл'), findsOneWidget);
    await tester.ensureVisible(find.text('Шалгаад зөвшөөрөх'));
    await tester.tap(find.text('Шалгаад зөвшөөрөх'));
    await tester.pumpAndSettle();
    final confirm = find.widgetWithText(FilledButton, 'Баталгаажуулах');
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    await tester.enterText(
        find.byType(TextField), 'Бүх медиа болон текстийг бүрэн шалгасан');
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.tap(confirm);
    await tester.pump();
    expect(service.reviewDecisions, hasLength(1));
    expect(service.reviewDecisions.single['version'],
        service.reviewItems.single['review_version']);
    service.actionPending!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Шалгаад зөвшөөрөх'), findsNothing);
    expect(
        find.text('Шийдвэр болон аудитын баримтыг хадгаллаа.'), findsOneWidget);
  });

  testWidgets(
      'review uncertainty retains the submitted content and requires refresh',
      (tester) async {
    service.actionFailure = const AdminConsoleFailure('action_uncertain');
    await render(tester, const AdminContentScreen());
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Татгалзах'));
    await tester.tap(find.text('Татгалзах'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byType(TextField), 'Хамтын орчны дүрэмд нийцээгүй');
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Баталгаажуулах'));
    await tester.pumpAndSettle();
    expect(service.reviewDecisions, hasLength(1));
    expect(service.reviewItems.single['status'], 'pending');
    expect(find.textContaining('Шалгах шинэ нийтлэл'), findsOneWidget);
    expect(find.text('Дахин шалгах шаардлагатай'), findsOneWidget);
  });

  testWidgets(
      'session invalidation removes review data and closes its decision dialog',
      (tester) async {
    await render(tester, const AdminContentScreen());
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Шалгаад зөвшөөрөх'));
    await tester.tap(find.text('Шалгаад зөвшөөрөх'));
    await tester.pumpAndSettle();
    service.currentSession!
        .invalidate(const AdminConsoleFailure('session_changed'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Шалгах шинэ нийтлэл'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(service.reviewDecisions, isEmpty);
  });

  group('a reported chat message', () {
    // The address of the file comes from the storage client.
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await Supabase.initialize(
          url: 'https://fixture.example.test',
          anonKey: 'fixture-public-key',
          debug: false,
          authOptions: const FlutterAuthClientOptions(
              autoRefreshToken: false,
              detectSessionInUri: false,
              localStorage: EmptyLocalStorage()));
    });
    tearDown(() async => Supabase.instance.dispose());

    for (final (words, path, tile) in [
      ('🎤 Дуут мессеж · 0:12', 'user-2/1.m4a', VoiceMessageTile),
      ('📎 гэрээ.pdf', 'user-2/2.pdf', FileMessageTile),
    ]) {
      testWidgets('$path is no broken picture for the moderator',
          (tester) async {
        service.rows['reports'] = [
          {
            ...service.rows['reports']!.first,
            'target_type': 'group_message',
            'target_excerpt': words,
            'target_chat_media': path,
          }
        ];
        await render(tester, const AdminReportsScreen());
        await tester.pumpAndSettle();
        expect(find.byType(tile), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('records controller', () {
    late AdminFixtureSession session;
    late AdminRecordsController records;
    setUp(() {
      session = AdminFixtureSession();
      records = AdminRecordsController(
          AdminConsoleAccess(service, session,
              const AdminConsoleSummary(adminFixtureOwner, {})),
          kind: 'users');
    });
    tearDown(() {
      records.dispose();
      session.close();
    });
    test('failed next page retains rows and retries the same offset', () async {
      var failNext = true;
      service.recordHandler = (_, __, ___, offset) async {
        if (offset == 0) {
          return const AdminConsolePage(items: [
            {'id': 'first'}
          ], hasMore: true);
        }
        if (failNext) throw const AdminConsoleFailure('network');
        return const AdminConsolePage(items: [
          {'id': 'second'}
        ], hasMore: false);
      };
      await records.refresh();
      await records.loadMore();
      expect(records.items.single['id'], 'first');
      expect(records.error?.code, 'network');
      expect(records.hasMore, isTrue);
      failNext = false;
      await records.loadMore();
      expect(records.items.map((row) => row['id']), ['first', 'second']);
      expect(service.requests.map((request) => request.offset), [0, 1, 1]);
      expect(records.hasMore, isFalse);
    });
    test(
        'new search ignores older response and scope change clears visible data',
        () async {
      final old = Completer<AdminConsolePage>();
      final current = Completer<AdminConsolePage>();
      service.recordHandler =
          (_, search, __, ___) => search == 'old' ? old.future : current.future;
      final oldLoad = records.refresh(query: 'old');
      final newLoad = records.refresh(query: 'new');
      current.complete(const AdminConsolePage(items: [
        {'id': 'new'}
      ], hasMore: false));
      await newLoad;
      old.complete(const AdminConsolePage(items: [
        {'id': 'old'}
      ], hasMore: true));
      await oldLoad;
      expect(records.items.single['id'], 'new');
      session.invalidate(const AdminConsoleFailure('session_changed'));
      await Future<void>.delayed(Duration.zero);
      expect(records.items, isEmpty);
      expect(records.error?.code, 'session_changed');
    });
  });
}
