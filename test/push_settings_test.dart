import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/services/push_service.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/notifications/push_nudge.dart';
import 'package:night_owl_ub/features/profile/screens/settings_screen.dart';
import 'package:night_owl_ub/models/user_profile.dart';

const _me = '00000000-0000-4000-8000-000000000001';
const _testId = '00000000-0000-4000-8000-0000000000aa';
const _pushRow = 'Push мэдэгдэл';
const _testRow = 'Туршилтын мэдэгдэл илгээх';
const _registered = 'Энэ утас бүртгэгдсэн';
const _failed = 'Бүртгэж чадсангүй. Дарж дахин оролдоно уу.';
const _unavailable = 'Одоогоор шалгах боломжгүй байна.';

class _FakePush extends PushChannel {
  _FakePush(this.status$, {this.supported = true}) : super.forTesting();
  String status$;
  final calls = <String>[];

  @override
  final bool supported;
  @override
  Future<String?> status() async => status$;
  @override
  Future<bool> request() async {
    calls.add('request');
    status$ = 'authorized';
    return true;
  }

  @override
  Future<void> openSettings() async => calls.add('openSettings');
}

/// Answers of the two test-push RPCs; anything that is not a map throws.
class _FakeRegistration extends PushRegistration {
  Object request = {'ok': true, 'id': _testId, 'devices': 1};

  /// One per poll; the last one repeats.
  List<Object> results = [
    {'state': 'pending', 'results': []}
  ];
  int requests = 0;
  final polls = <String>[];

  Map<String, dynamic> _answer(Object value) => value is Map<String, dynamic>
      ? value
      : throw StateError('function does not exist');

  @override
  Future<Map<String, dynamic>> requestTest() async {
    requests++;
    return _answer(request);
  }

  @override
  Future<Map<String, dynamic>> testResult(String id) async {
    polls.add(id);
    return _answer(results.length > 1 ? results.removeAt(0) : results.first);
  }
}

Map<String, dynamic> _result(String state,
        [List<Map<String, dynamic>> results = const []]) =>
    {'state': state, 'results': results};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    resetPushQueueForTesting();
  });

  Future<
          ({
            ProviderContainer container,
            _FakePush push,
            _FakeRegistration registration
          })>
      render(WidgetTester tester,
          {String status = 'authorized',
          bool supported = true,
          Map<String, Object> prefs = const {}}) async {
    SharedPreferences.setMockInitialValues({'theme_mode': 'dark', ...prefs});
    // Tall enough to lay out every row without scrolling.
    tester.view.physicalSize = const Size(390, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => AppColors.isDarkMode = true);
    final push = _FakePush(status, supported: supported);
    final registration = _FakeRegistration();
    const user = User(
        id: _me,
        appMetadata: {},
        userMetadata: {'full_name': 'Fixture person'},
        aud: 'authenticated',
        createdAt: '2026-11-03T00:00:00Z');
    final container = ProviderContainer(overrides: [
      sessionUserIdProvider.overrideWith((ref) => _me),
      authUserProvider.overrideWith((ref) => Stream.value(user)),
      currentProfileProvider.overrideWith((ref) async =>
          UserProfile(id: _me, username: 'fixture', name: 'Fixture person')),
      pushChannelProvider.overrideWithValue(push),
      pushRegistrationProvider.overrideWithValue(registration),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
            theme: ThemeData(brightness: Brightness.dark),
            home: const SettingsScreen())));
    await tester.pumpAndSettle();
    return (container: container, push: push, registration: registration);
  }

  bool switchOn(WidgetTester tester) {
    final row = find
        .ancestor(of: find.text(_pushRow), matching: find.byType(Row))
        .first;
    return tester
        .widget<Semantics>(find.descendant(
            of: row,
            matching: find.byWidgetPredicate((widget) =>
                widget is Semantics && widget.properties.toggled != null)))
        .properties
        .toggled!;
  }

  /// Taps the test row and lets the request answer.
  Future<void> startTest(WidgetTester tester) async {
    await tester.tap(find.text(_testRow));
    await tester.pump();
  }

  /// One poll per second while the test push is running.
  Future<void> polls(WidgetTester tester, int count) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump();
  }

  Finder toast(String message) => find.widgetWithText(SnackBar, message);

  testWidgets('without push, Android says that nothing comes when closed',
      (tester) async {
    await render(tester, supported: false);
    expect(find.text(_pushRow), findsOneWidget);
    expect(find.text(pushMissingHint), findsOneWidget);
    expect(find.text(_testRow), findsNothing);
  });

  group('registration status line', () {
    testWidgets('says nothing while unknown, then registered', (tester) async {
      final fixture = await render(tester);
      expect(switchOn(tester), isTrue);
      expect(find.text(_registered), findsNothing);
      expect(find.text(_failed), findsNothing);

      fixture.container.read(pushRegistrationStateProvider.notifier).state =
          PushRegistrationState.registered;
      await tester.pumpAndSettle();
      expect(find.text(_registered), findsOneWidget);
      expect(find.text(_failed), findsNothing);
      // Under the push row, above the test row.
      final line = tester.getRect(find.text(_registered));
      expect(line.top, greaterThan(tester.getRect(find.text(_pushRow)).bottom));
      expect(line.bottom, lessThan(tester.getRect(find.text(_testRow)).top));
      await tester.tap(find.text(_registered));
      await tester.pump();
      expect(fixture.container.read(pushSyncRequestProvider), 0,
          reason: 'only a failed registration is tappable');
      expect(tester.takeException(), isNull);
    });

    testWidgets('a failed registration asks the listener to sync on tap',
        (tester) async {
      final fixture = await render(tester);
      fixture.container.read(pushRegistrationStateProvider.notifier).state =
          PushRegistrationState.failed;
      await tester.pumpAndSettle();
      expect(find.text(_failed), findsOneWidget);
      expect(find.text(_registered), findsNothing);
      await tester.tap(find.text(_failed));
      await tester.pump();
      expect(fixture.container.read(pushSyncRequestProvider), 1);
      expect(tester.takeException(), isNull);
    });

    for (final off in ['iOS permission denied', 'push setting off']) {
      testWidgets('is hidden with the switch off: $off', (tester) async {
        final fixture = off == 'push setting off'
            ? await render(tester, prefs: {'user_settings.$_me.push': false})
            : await render(tester, status: 'denied');
        fixture.container.read(pushRegistrationStateProvider.notifier).state =
            PushRegistrationState.registered;
        await tester.pumpAndSettle();
        expect(switchOn(tester), isFalse);
        expect(find.text(_registered), findsNothing);
        expect(find.text(_testRow), findsNothing);
      });
    }
  });

  group('the switch turns push on through the shared helper', () {
    testWidgets('asks iOS while it can still be asked', (tester) async {
      final fixture = await render(tester, status: 'notDetermined');
      expect(switchOn(tester), isFalse);
      await tester.tap(find.text(_pushRow));
      await tester.pumpAndSettle();
      expect(fixture.push.calls, ['request']);
      expect(switchOn(tester), isTrue);
      expect(
          fixture.container.read(pushPermissionStatusProvider), 'authorized');
      expect(find.text(_testRow), findsOneWidget);
    });

    testWidgets('after a denial explains and opens iOS Settings',
        (tester) async {
      final fixture = await render(tester, status: 'denied');
      await tester.tap(find.text(_pushRow));
      await tester.pump();
      await tester.pump();
      expect(fixture.push.calls, ['openSettings']);
      expect(toast(pushDeniedHint), findsOneWidget);
      expect(switchOn(tester), isFalse);
    });
  });

  group('test push', () {
    testWidgets('accepted by Apple after a few polls', (tester) async {
      final fixture = await render(tester);
      fixture.registration.results = [
        _result('pending'),
        _result('pending'),
        _result('accepted', [
          {'status': 200, 'reason': null}
        ]),
      ];
      await startTest(tester);
      expect(fixture.registration.requests, 1);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      // The row is disabled while the test runs.
      await tester.tap(find.text(_testRow), warnIfMissed: false);
      await tester.pump();
      expect(fixture.registration.requests, 1);

      await polls(tester, 2);
      expect(find.byType(SnackBar), findsNothing);
      await polls(tester, 1);
      expect(fixture.registration.polls, [_testId, _testId, _testId]);
      expect(toast('Apple хүлээн авлаа. Мэдэгдэл хэдхэн секундэд ирнэ.'),
          findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      // Finished: the row works again and no poll is left running.
      await tester.pump(const Duration(seconds: 30));
      expect(fixture.registration.polls, hasLength(3));
      await tester.tap(find.text(_testRow));
      await tester.pump();
      expect(fixture.registration.requests, 2);
    });

    testWidgets('failed: shows the first reason Apple gave', (tester) async {
      final fixture = await render(tester);
      fixture.registration.results = [
        _result('failed', [
          {'status': 400, 'reason': null},
          {'status': 410, 'reason': 'Unregistered'}
        ]),
      ];
      await startTest(tester);
      await polls(tester, 1);
      expect(toast('Илгээж чадсангүй (Unregistered).'), findsOneWidget);
    });

    testWidgets('failed without a reason: shows the status code',
        (tester) async {
      final fixture = await render(tester);
      fixture.registration.results = [
        _result('failed', [
          {'status': 403, 'reason': null}
        ]),
      ];
      await startTest(tester);
      await polls(tester, 1);
      expect(toast('Илгээж чадсангүй (403).'), findsOneWidget);
    });

    for (final (reason, message) in [
      (
        'no_device',
        'Энэ утас бүртгэгдээгүй байна. '
            'Push мэдэгдлийг унтраагаад дахин асаана уу.'
      ),
      ('rate_limited', 'Түр хүлээгээд дахин оролдоно уу.'),
      ('disabled', 'Push одоогоор идэвхгүй байна.'),
      ('something_new', _unavailable),
    ]) {
      testWidgets('refused: $reason', (tester) async {
        final fixture = await render(tester);
        fixture.registration.request = {'ok': false, 'reason': reason};
        await startTest(tester);
        await tester.pump();
        expect(toast(message), findsOneWidget);
        await tester.pump(const Duration(seconds: 30));
        expect(fixture.registration.polls, isEmpty);
        expect(find.byType(CircularProgressIndicator), findsNothing);
      });
    }

    testWidgets('still pending after 12 seconds', (tester) async {
      final fixture = await render(tester);
      await startTest(tester);
      await polls(tester, 11);
      expect(find.byType(SnackBar), findsNothing);
      await polls(tester, 1);
      expect(fixture.registration.polls, hasLength(12));
      expect(toast('Хариу хүлээгдэж байна. Мэдэгдэл ирэх эсэхийг харна уу.'),
          findsOneWidget);
      await tester.pump(const Duration(seconds: 30));
      expect(fixture.registration.polls, hasLength(12));
    });

    testWidgets('an error on the request is one calm message', (tester) async {
      final fixture = await render(tester);
      fixture.registration.request = 'missing rpc';
      await startTest(tester);
      await tester.pump();
      expect(toast(_unavailable), findsOneWidget);
      expect(fixture.registration.polls, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an error while polling is the same message', (tester) async {
      final fixture = await render(tester);
      fixture.registration.results = [_result('pending'), 'missing rpc'];
      await startTest(tester);
      await polls(tester, 2);
      expect(toast(_unavailable), findsOneWidget);
      await tester.pump(const Duration(seconds: 30));
      expect(fixture.registration.polls, hasLength(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('leaving the screen stops the polling', (tester) async {
      final fixture = await render(tester);
      await startTest(tester);
      await polls(tester, 2);
      expect(fixture.registration.polls, hasLength(2));
      // A poll timer is pending here; disposing the screen must cancel it.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
      expect(fixture.registration.polls, hasLength(2));
      expect(tester.takeException(), isNull);
    });
  });
}
