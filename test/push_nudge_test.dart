import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/services/push_service.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/notifications/push_nudge.dart';
import 'package:night_owl_ub/features/notifications/screens/notifications_screen.dart';

const _me = '00000000-0000-4000-8000-000000000001';
const _other = '00000000-0000-4000-8000-000000000002';
const _message = 'Апп хаалттай үед мэдэгдэл ирэхгүй байна';
final _start = DateTime(2026, 12, 8, 12);
final _card = find.byKey(const ValueKey('push-nudge-card'));

int _ms(Duration fromStart) => _start.add(fromStart).millisecondsSinceEpoch;

class _FakePush extends PushChannel {
  _FakePush({this.isSupported = true, this.status$ = 'denied'})
      : super.forTesting();
  final bool isSupported;
  String? status$;
  bool grant = true;
  final calls = <String>[];

  @override
  bool get supported => isSupported;
  @override
  Future<String?> status() async => status$;
  @override
  Future<bool> request() async {
    calls.add('request');
    status$ = grant ? 'authorized' : 'denied';
    return grant;
  }

  @override
  Future<void> openSettings() async => calls.add('openSettings');
}

/// The card's clock; tests move it.
DateTime _now = _start;

Future<void> _show(WidgetTester tester, ProviderContainer container) =>
    tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
            home: Scaffold(
                body: Column(children: [
          PushNudgeCard(now: () => _now),
          const Expanded(child: Text('list')),
        ])))));

/// [known] is the permission the listener last read.
Future<ProviderContainer> _pump(WidgetTester tester,
    {Map<String, Object> prefs = const {},
    _FakePush? push,
    String? user = _me,
    String? known = 'denied'}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final container = ProviderContainer(overrides: [
    sessionUserIdProvider.overrideWith((ref) => user),
    pushChannelProvider.overrideWithValue(push ?? _FakePush()),
    pushPermissionStatusProvider.overrideWith((ref) => known),
  ]);
  addTearDown(container.dispose);
  await _show(tester, container);
  await tester.pumpAndSettle();
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    resetPushQueueForTesting();
    _now = _start;
  });

  group('visibility', () {
    for (final c in <({
      String name,
      Map<String, Object> prefs,
      bool supported,
      String? user,
      String? known,
      bool visible
    })>[
      (
        name: 'iOS permission denied',
        prefs: {},
        supported: true,
        user: _me,
        known: 'denied',
        visible: true
      ),
      (
        name: 'never asked: the permission sheet comes first',
        prefs: {},
        supported: true,
        user: _me,
        known: 'notDetermined',
        visible: false
      ),
      (
        name: 'the sheet was answered "not now"',
        prefs: {'push_prompt_v2.$_me.count': 1},
        supported: true,
        user: _me,
        known: 'notDetermined',
        visible: true
      ),
      (
        name: 'authorized',
        prefs: {'push_prompt_v2.$_me.count': 1},
        supported: true,
        user: _me,
        known: 'authorized',
        visible: false
      ),
      (
        name: 'permission not read yet',
        prefs: {'push_prompt_v2.$_me.count': 1},
        supported: true,
        user: _me,
        known: null,
        visible: false
      ),
      (
        name: 'no push on a computer',
        prefs: {},
        supported: false,
        user: _me,
        known: 'denied',
        visible: false
      ),
      (
        name: 'signed out',
        prefs: {},
        supported: true,
        user: null,
        known: 'denied',
        visible: false
      ),
      (
        name: 'the push setting is off',
        prefs: {'user_settings.$_me.push': false},
        supported: true,
        user: _me,
        known: 'denied',
        visible: false
      ),
      (
        name: 'closed less than 7 days ago',
        prefs: {
          'push_nudge_hidden_until.$_me': _ms(const Duration(minutes: 1))
        },
        supported: true,
        user: _me,
        known: 'denied',
        visible: false
      ),
      (
        name: 'closed more than 7 days ago',
        prefs: {
          'push_nudge_hidden_until.$_me': _ms(const Duration(minutes: -1))
        },
        supported: true,
        user: _me,
        known: 'denied',
        visible: true
      ),
      (
        name: "another account's answer and close do not count",
        prefs: {
          'push_prompt_v2.$_other.count': 2,
          'push_nudge_hidden_until.$_other': _ms(const Duration(days: 5))
        },
        supported: true,
        user: _me,
        known: 'notDetermined',
        visible: false
      ),
    ]) {
      testWidgets('${c.visible ? 'shown' : 'hidden'}: ${c.name}',
          (tester) async {
        // Android, which has none either, says so: below.
        if (!c.supported) {
          debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        }
        await _pump(tester,
            prefs: c.prefs,
            push: _FakePush(isSupported: c.supported),
            user: c.user,
            known: c.known);
        if (c.visible) {
          expect(_card, findsOneWidget);
          expect(find.text(_message), findsOneWidget);
          expect(find.text('Асаах'), findsOneWidget);
          expect(find.byTooltip('Хаах'), findsOneWidget);
        } else {
          expect(_card, findsNothing);
          expect(find.text(_message), findsNothing);
          expect(tester.getSize(find.byType(PushNudgeCard)), Size.zero);
        }
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      });
    }

    testWidgets('Android says what does not come, with nothing to turn on',
        (tester) async {
      await _pump(tester, push: _FakePush(isSupported: false), known: null);
      expect(find.text(pushMissingHint), findsOneWidget);
      expect(find.text('Асаах'), findsNothing);
      await tester.tap(find.byTooltip('Хаах'));
      await tester.pumpAndSettle();
      expect(_card, findsNothing);
    });

    testWidgets('fits a narrow phone at a large text size and is labelled',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final semantics = tester.ensureSemantics();
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer(overrides: [
        sessionUserIdProvider.overrideWith((ref) => _me),
        pushChannelProvider.overrideWithValue(_FakePush()),
        pushPermissionStatusProvider.overrideWith((ref) => 'denied'),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
              builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: const TextScaler.linear(1.6)),
                  child: child!),
              home:
                  const Scaffold(body: Column(children: [PushNudgeCard()])))));
      await tester.pumpAndSettle();
      expect(_card, findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'no overflow');
      expect(find.bySemanticsLabel(RegExp('Push мэдэгдэл унтраалттай')),
          findsOneWidget);
      expect(tester.getSize(find.byType(IconButton)).shortestSide,
          greaterThanOrEqualTo(44));
      expect(tester.getSize(find.widgetWithText(TextButton, 'Асаах')).height,
          greaterThanOrEqualTo(44));
      semantics.dispose();
    });
  });

  group('actions', () {
    testWidgets('"Асаах" asks iOS while it can still be asked', (tester) async {
      final push = _FakePush(status$: 'notDetermined');
      final container = await _pump(tester,
          prefs: {'push_prompt_v2.$_me.count': 1},
          push: push,
          known: 'notDetermined');
      expect(_card, findsOneWidget);
      await tester.tap(find.text('Асаах'));
      await tester.pumpAndSettle();
      expect(push.calls, ['request']);
      expect(container.read(pushPermissionStatusProvider), 'authorized');
      expect(container.read(pushSyncRequestProvider), 1,
          reason: 'the listener registers and reports the new permission');
      expect(_card, findsNothing);
    });

    testWidgets('a "no" to the iOS prompt keeps the card', (tester) async {
      final push = _FakePush(status$: 'notDetermined')..grant = false;
      final container = await _pump(tester,
          prefs: {'push_prompt_v2.$_me.count': 1},
          push: push,
          known: 'notDetermined');
      await tester.tap(find.text('Асаах'));
      await tester.pumpAndSettle();
      expect(container.read(pushPermissionStatusProvider), 'denied');
      expect(_card, findsOneWidget);
    });

    testWidgets('"Асаах" after a denial explains and opens iOS Settings',
        (tester) async {
      final push = _FakePush();
      final container = await _pump(tester, push: push);
      await tester.tap(find.text('Асаах'));
      await tester.pump();
      await tester.pump();
      expect(push.calls, ['openSettings']);
      expect(find.widgetWithText(SnackBar, pushDeniedHint), findsOneWidget);
      expect(container.read(pushPermissionStatusProvider), 'denied');
      expect(_card, findsOneWidget);
    });

    testWidgets('the close icon hides the card for 7 days', (tester) async {
      final container = await _pump(tester);
      await tester.tap(find.byTooltip('Хаах'));
      await tester.pumpAndSettle();
      expect(_card, findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('push_nudge_hidden_until.$_me'),
          _ms(const Duration(days: 7)));

      _now = _start.add(const Duration(days: 6, hours: 23));
      await _show(tester, container);
      await tester.pumpAndSettle();
      expect(_card, findsNothing);

      _now = _start.add(const Duration(days: 7, minutes: 1));
      await _show(tester, container);
      await tester.pumpAndSettle();
      expect(_card, findsOneWidget);
    });
  });

  group('NotificationsScreen', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await Supabase.initialize(
          url: 'https://fixture.example.test',
          anonKey: 'fixture-public-key',
          debug: false,
          authOptions: const FlutterAuthClientOptions(
              autoRefreshToken: false,
              detectSessionInUri: false,
              localStorage: EmptyLocalStorage()),
          httpClient: MockClient((request) async => http.Response('[]', 200,
              request: request,
              headers: {'content-type': 'application/json; charset=utf-8'})));
    });
    tearDown(() async => Supabase.instance.dispose());

    Future<void> open(WidgetTester tester, String known) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = GoRouter(routes: [
        GoRoute(path: '/', builder: (_, __) => const NotificationsScreen()),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
          overrides: [
            sessionUserIdProvider.overrideWith((ref) => _me),
            pushChannelProvider.overrideWithValue(_FakePush()),
            pushPermissionStatusProvider.overrideWith((ref) => known),
          ],
          child: MaterialApp.router(
              routerConfig: router,
              builder: (context, child) => MediaQuery(
                  data:
                      MediaQuery.of(context).copyWith(disableAnimations: true),
                  child: child!))));
      // The list keeps a loading animation running; do not wait for it.
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('shows the card between the header and the list',
        (tester) async {
      await open(tester, 'denied');
      expect(_card, findsOneWidget);
      expect(tester.getTopLeft(_card).dy,
          greaterThan(tester.getBottomLeft(find.text('Мэдэгдэл')).dy));
      expect(tester.getBottomLeft(_card).dy,
          lessThanOrEqualTo(tester.getTopLeft(find.byType(ListView)).dy));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('adds nothing when push already works', (tester) async {
      await open(tester, 'authorized');
      expect(_card, findsNothing);
      expect(tester.getSize(find.byType(PushNudgeCard)), Size.zero);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
