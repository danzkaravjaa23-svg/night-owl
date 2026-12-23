import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_owl_ub/core/providers/user_settings_provider.dart';
import 'package:night_owl_ub/core/services/push_service.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/notifications/activity_chime.dart';
import 'package:night_owl_ub/features/notifications/push_listener.dart';
import 'package:night_owl_ub/features/notifications/push_nudge.dart';

const _me = '00000000-0000-4000-8000-000000000001';
const _friend = '00000000-0000-4000-8000-000000000002';
final _token = PushToken('a' * 64, 'production');

class _FakePush extends PushChannel {
  _FakePush() : super.forTesting();
  final events$ = StreamController<PushEvent>.broadcast();
  String status$ = 'authorized';
  bool grant = true;
  String? route;
  String? build$ = '8';
  final calls = <String>[];

  @override
  bool get supported => true;
  @override
  Stream<PushEvent> get events => events$.stream;
  @override
  Future<String?> status() async {
    calls.add('status');
    return status$;
  }

  @override
  Future<bool> request() async {
    calls.add('request');
    if (grant) {
      status$ = 'authorized';
      lastToken = _token;
      events$.add(PushTokenEvent(_token));
    }
    return grant;
  }

  @override
  Future<void> register() async => calls.add('register');
  @override
  Future<PushToken?> token() async => lastToken;
  @override
  Future<String?> takeRoute() async {
    final value = route;
    route = null;
    return value != null && pushRoutePattern.hasMatch(value) ? value : null;
  }

  @override
  Future<void> openSettings() async => calls.add('openSettings');
  final badges = <int>[];
  @override
  Future<void> badge(int count) async => badges.add(count);
  @override
  Future<String?> build() async => build$;
  @override
  Future<void> unregisterDevice() async {
    calls.add('unregisterDevice');
    lastToken = null;
  }
}

class _FakeRegistration extends PushRegistration {
  final log = <String>[];
  bool failUnregister = false;
  bool failRegister = false;
  int registerAttempts = 0;
  bool failReport = false;
  int reportAttempts = 0;
  final reports = <String>[];
  @override
  Future<void> register(PushToken token) async {
    registerAttempts++;
    if (failRegister) throw StateError('offline');
    log.add('register ${token.token.substring(0, 4)}');
  }

  @override
  Future<void> unregister(PushToken token) async {
    if (failUnregister) throw StateError('offline');
    log.add('unregister ${token.token.substring(0, 4)}');
  }

  @override
  Future<void> reportState({required String permission, String? build}) async {
    reportAttempts++;
    if (failReport) throw StateError('function does not exist');
    reports.add('$permission/$build');
  }
}

/// The listener's clock; tests move it.
DateTime _now = DateTime(2026, 12, 8, 12);
late ProviderContainer _container;

/// [keepPrefs] and [registration] carry state over a simulated relaunch.
Future<(_FakePush, _FakeRegistration, StateController<String?>)> _pump(
    WidgetTester tester,
    {Map<String, Object> prefs = const {},
    bool keepPrefs = false,
    _FakeRegistration? registration,
    void Function(_FakePush push)? setup}) async {
  if (!keepPrefs) SharedPreferences.setMockInitialValues(prefs);
  final push = _FakePush();
  setup?.call(push);
  registration ??= _FakeRegistration();
  final user = StateController<String?>(_me);
  final router = GoRouter(routes: [
    GoRoute(
        path: '/',
        builder: (_, __) => PushNotificationsListener(
            promptDelay: const Duration(milliseconds: 10),
            now: () => _now,
            child: const Scaffold(body: Text('home')))),
    GoRoute(
        path: '/dm/:id',
        builder: (_, s) => Text('dm ${s.pathParameters['id']}')),
    GoRoute(
        path: '/notifications',
        builder: (_, __) => const Text('notifications page')),
  ]);
  addTearDown(router.dispose);
  addTearDown(push.events$.close);
  final userProvider = StateProvider<String?>((ref) => _me);
  final unread = StateProvider<int>((ref) => 0);
  await tester.pumpWidget(ProviderScope(
      overrides: [
        sessionUserIdProvider.overrideWith((ref) => ref.watch(userProvider)),
        pushChannelProvider.overrideWithValue(push),
        pushRegistrationProvider.overrideWithValue(registration),
        iconBadgeProvider.overrideWith((ref) => ref.watch(unread)),
      ],
      child: Consumer(builder: (context, ref, _) {
        // Expose the user switch to the test through the same scope.
        _container = ProviderScope.containerOf(context);
        _userSetter = (value) => ref.read(userProvider.notifier).state = value;
        _unreadSetter = (value) => ref.read(unread.notifier).state = value;
        return MaterialApp.router(routerConfig: router);
      })));
  await tester.pumpAndSettle();
  return (push, registration, user);
}

void Function(String?)? _userSetter;
void Function(int)? _unreadSetter;

/// Ends the "launch": the next [_pump] gets a new listener state.
Future<void> _quit(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

/// Lets the prompt delay pass and the sheet (if any) slide in.
Future<void> _settlePrompt(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pumpAndSettle();
}

Future<void> _lifecycle(WidgetTester tester, AppLifecycleState state) async {
  addTearDown(() =>
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
  tester.binding.handleAppLifecycleStateChanged(state);
  await _settlePrompt(tester);
}

PushRegistrationState get _registrationState =>
    _container.read(pushRegistrationStateProvider);

final _sheet = find.text('Мэдэгдэл авах уу?');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    resetPushQueueForTesting();
    _now = DateTime(2026, 12, 8, 12);
  });

  test('device tokens and routes are validated', () {
    expect(PushToken.fromMap({'token': 'a' * 64, 'environment': 'production'}),
        _token);
    expect(PushToken.fromMap({'token': 'xyz', 'environment': 'production'}),
        isNull);
    expect(PushToken.fromMap({'token': 'a' * 64, 'environment': 'staging'}),
        isNull);
    expect(PushToken.fromMap('nope'), isNull);
    expect(pushRoutePattern.hasMatch('/dm/$_friend'), isTrue);
    expect(pushRoutePattern.hasMatch('/notifications'), isTrue);
    for (final bad in [
      '/dm/../x',
      'https://evil.test',
      '/settings',
      '/dm/$_friend/x'
    ]) {
      expect(pushRoutePattern.hasMatch(bad), isFalse, reason: bad);
    }
  });

  testWidgets('the number on the icon follows what is unread', (tester) async {
    final (push, _, _) = await _pump(tester);
    expect(push.badges, [0]);
    _unreadSetter!(4);
    await tester.pump();
    _unreadSetter!(0);
    await tester.pump();
    expect(push.badges, [0, 4, 0]);
    // A notice wrote its own number while the app was away.
    await _lifecycle(tester, AppLifecycleState.paused);
    await _lifecycle(tester, AppLifecycleState.resumed);
    expect(push.badges, [0, 4, 0, 0]);
  });

  testWidgets(
      'authorized device registers its token once for the signed-in account',
      (tester) async {
    final (push, registration, _) =
        await _pump(tester, setup: (p) => p.lastToken = _token);
    expect(push.calls, containsAll(['status', 'register']));
    expect(registration.log, ['register aaaa']);
    push.events$.add(PushTokenEvent(_token));
    await tester.pumpAndSettle();
    expect(registration.log, ['register aaaa'],
        reason: 'same token, same user: no repeat');
  });

  testWidgets(
      'first launch shows the soft prompt, then the iOS prompt on Allow',
      (tester) async {
    final (push, registration, _) =
        await _pump(tester, setup: (p) => p.status$ = 'notDetermined');
    await _settlePrompt(tester);
    expect(_sheet, findsOneWidget);
    await tester.tap(find.text('Зөвшөөрөх'));
    await tester.pumpAndSettle();
    expect(push.calls, contains('request'));
    expect(registration.log, ['register aaaa']);
    expect(_registrationState, PushRegistrationState.registered);
    expect(_container.read(pushPermissionStatusProvider), 'authorized');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('push_prompt_v2.$_me.count'), 1);
    expect(
        prefs.getInt('push_prompt_v2.$_me.last'), _now.millisecondsSinceEpoch);
    expect(prefs.containsKey('push_prompted.$_me'), isFalse,
        reason: 'the build 7 key is no longer written');
    expect(registration.reports, ['not_determined/8', 'authorized/8']);
  });

  testWidgets('the sheet closes only through its two buttons', (tester) async {
    final (push, _, _) =
        await _pump(tester, setup: (p) => p.status$ = 'notDetermined');
    await _settlePrompt(tester);
    expect(_sheet, findsOneWidget);
    await tester.tapAt(const Offset(20, 20)); // the scrim above the sheet
    await tester.pumpAndSettle();
    expect(_sheet, findsOneWidget);
    await tester.fling(_sheet, const Offset(0, 500), 2000);
    await tester.pumpAndSettle();
    expect(_sheet, findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('push_prompt_v2.$_me.count'), isFalse);
    expect(push.calls, isNot(contains('request')));
    await tester.tap(find.text('Одоо биш'));
    await tester.pumpAndSettle();
    expect(_sheet, findsNothing);
    expect(prefs.getInt('push_prompt_v2.$_me.count'), 1);
  });

  testWidgets(
      '"Одоо биш" is asked again after 3 days and never more than 3 times',
      (tester) async {
    final start = _now;
    Future<bool> launchAndDecline(Duration after) async {
      _now = start.add(after);
      final (push, registration, _) = await _pump(tester,
          keepPrefs: true, setup: (p) => p.status$ = 'notDetermined');
      await _settlePrompt(tester);
      final asked = _sheet.evaluate().isNotEmpty;
      if (asked) {
        await tester.tap(find.text('Одоо биш'));
        await tester.pumpAndSettle();
      }
      expect(push.calls, isNot(contains('request')));
      expect(registration.log, isEmpty);
      await _quit(tester);
      return asked;
    }

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    int? count() => prefs.getInt('push_prompt_v2.$_me.count');

    expect(await launchAndDecline(Duration.zero), isTrue);
    expect(count(), 1);
    expect(await launchAndDecline(const Duration(days: 2, hours: 23)), isFalse,
        reason: 'not yet 3 days since the answer');
    expect(await launchAndDecline(const Duration(days: 3)), isTrue);
    expect(count(), 2);
    expect(await launchAndDecline(const Duration(days: 5)), isFalse);
    expect(await launchAndDecline(const Duration(days: 6)), isTrue);
    expect(count(), 3);
    expect(await launchAndDecline(const Duration(days: 60)), isFalse,
        reason: 'three asks in total');
    expect(count(), 3);
  });

  testWidgets(
      'at most one sheet per launch; a sheet that was only removed is no answer',
      (tester) async {
    await _pump(tester, setup: (p) => p.status$ = 'notDetermined');
    await _settlePrompt(tester);
    expect(_sheet, findsOneWidget);
    // The route goes away without a button (sign-out, navigation).
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    expect(_sheet, findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(
        prefs.getKeys().where((key) => key.startsWith('push_prompt')), isEmpty);

    _now = _now.add(const Duration(days: 4));
    await _lifecycle(tester, AppLifecycleState.resumed);
    expect(_sheet, findsNothing, reason: 'already shown in this launch');

    await _quit(tester);
    await _pump(tester,
        keepPrefs: true, setup: (p) => p.status$ = 'notDetermined');
    await _settlePrompt(tester);
    expect(_sheet, findsOneWidget, reason: 'nothing was answered last time');
    await tester.tap(find.text('Одоо биш'));
    await tester.pumpAndSettle();

    _now = _now.add(const Duration(days: 4));
    await _lifecycle(tester, AppLifecycleState.resumed);
    expect(_sheet, findsNothing, reason: 'due again, but not in this launch');
    expect(prefs.getInt('push_prompt_v2.$_me.count'), 1);
  });

  testWidgets('the build 7 "already prompted" flag is ignored', (tester) async {
    await _pump(tester,
        prefs: {'push_prompted.$_me': true},
        setup: (p) => p.status$ = 'notDetermined');
    await _settlePrompt(tester);
    expect(_sheet, findsOneWidget);
    await tester.tap(find.text('Одоо биш'));
    await tester.pumpAndSettle();
  });

  testWidgets('turning the push setting off unregisters this device',
      (tester) async {
    final (push, registration, _) = await _pump(tester,
        prefs: {'user_settings.$_me.push': false},
        setup: (p) => p.lastToken = _token);
    expect(registration.log, ['unregister aaaa']);
    expect(push.calls, contains('unregisterDevice'),
        reason: 'the install stops accepting pushes at once');
  });

  testWidgets('push off after a restart still unregisters the saved token',
      (tester) async {
    final (push, registration, _) = await _pump(tester, prefs: {
      'user_settings.$_me.push': false,
      'push.token': 'a' * 64,
      'push.environment': 'production',
    });
    expect(registration.log, ['unregister aaaa']);
    expect(push.calls, contains('unregisterDevice'));
  });

  testWidgets('a registered token is saved for later clean-up', (tester) async {
    await _pump(tester, setup: (p) => p.lastToken = _token);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('push.token'), 'a' * 64);
    expect(prefs.getString('push.environment'), 'production');
  });

  testWidgets(
      'a tapped notification opens its screen; unsafe routes are ignored',
      (tester) async {
    final (push, _, _) =
        await _pump(tester, setup: (p) => p.lastToken = _token);
    push.route = 'https://evil.test';
    push.events$.add(PushOpenedEvent());
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
    push.route = '/dm/$_friend';
    push.events$.add(PushOpenedEvent());
    await tester.pumpAndSettle();
    expect(find.text('dm $_friend'), findsOneWidget);
  });

  testWidgets('a route waiting from a cold start opens after the first frame',
      (tester) async {
    await _pump(tester, setup: (p) {
      p.lastToken = _token;
      p.route = '/notifications';
    });
    expect(find.text('notifications page'), findsOneWidget);
  });

  testWidgets('switching accounts registers the token for the new account',
      (tester) async {
    final (_, registration, _) =
        await _pump(tester, setup: (p) => p.lastToken = _token);
    expect(registration.log, ['register aaaa']);
    _userSetter!(_friend);
    await tester.pumpAndSettle();
    expect(registration.log, ['register aaaa', 'register aaaa']);
  });

  group('registration state', () {
    testWidgets('a failed registration is retried on a timer and recovers',
        (tester) async {
      final registration = _FakeRegistration()..failRegister = true;
      await _pump(tester,
          registration: registration, setup: (p) => p.lastToken = _token);
      expect(_registrationState, PushRegistrationState.failed);
      expect(registration.registerAttempts, 1);
      expect(registration.reports, ['register_failed/8']);

      registration.failRegister = false;
      await tester.pump(const Duration(seconds: 4));
      expect(registration.registerAttempts, 1, reason: 'first retry at 5 s');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(registration.log, ['register aaaa']);
      expect(_registrationState, PushRegistrationState.registered);
      expect(registration.reports, ['register_failed/8', 'authorized/8']);
      await tester.pump(const Duration(minutes: 10));
      expect(registration.registerAttempts, 2,
          reason: 'no retry once it works');
    });

    testWidgets(
        'retries back off 5 s, 30 s, 2 min, then wait for the next trigger',
        (tester) async {
      final registration = _FakeRegistration()..failRegister = true;
      await _pump(tester,
          registration: registration, setup: (p) => p.lastToken = _token);
      Future<int> after(Duration time) async {
        await tester.pump(time);
        await tester.pumpAndSettle();
        return registration.registerAttempts;
      }

      expect(registration.registerAttempts, 1);
      expect(await after(const Duration(seconds: 5)), 2);
      expect(await after(const Duration(seconds: 29)), 2);
      expect(await after(const Duration(seconds: 1)), 3);
      expect(await after(const Duration(seconds: 119)), 3);
      expect(await after(const Duration(seconds: 1)), 4);
      expect(await after(const Duration(minutes: 30)), 4,
          reason: 'three timed retries, then nothing until a normal trigger');
      expect(_registrationState, PushRegistrationState.failed);

      await _lifecycle(tester, AppLifecycleState.resumed);
      expect(registration.registerAttempts, 5);
      expect(await after(const Duration(seconds: 5)), 6,
          reason: 'the back-off starts over after a resume');

      await _lifecycle(tester, AppLifecycleState.paused);
      expect(await after(const Duration(minutes: 30)), 6,
          reason: 'no retries while the app is in the background');

      await _lifecycle(tester, AppLifecycleState.resumed);
      expect(registration.registerAttempts, 7);
      // Ends with a retry timer pending: dispose must cancel it.
    });

    testWidgets('an account change drops the pending retry', (tester) async {
      final registration = _FakeRegistration()..failRegister = true;
      await _pump(tester,
          registration: registration, setup: (p) => p.lastToken = _token);
      expect(_registrationState, PushRegistrationState.failed);
      _userSetter!(null);
      await tester.pumpAndSettle();
      expect(_registrationState, PushRegistrationState.unknown);
      await tester.pump(const Duration(minutes: 30));
      expect(registration.registerAttempts, 1);
    });

    testWidgets('a token error is a failed registration until a token arrives',
        (tester) async {
      final (push, registration, _) = await _pump(tester);
      expect(_registrationState, PushRegistrationState.unknown);
      push.events$.add(PushTokenErrorEvent());
      await tester.pumpAndSettle();
      expect(_registrationState, PushRegistrationState.failed);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(registration.reports, ['authorized/8', 'register_failed/8']);

      push.lastToken = _token;
      push.events$.add(PushTokenEvent(_token));
      await tester.pumpAndSettle();
      expect(registration.log, ['register aaaa']);
      expect(_registrationState, PushRegistrationState.registered);

      push.events$.add(PushTokenErrorEvent());
      await tester.pumpAndSettle();
      expect(_registrationState, PushRegistrationState.registered,
          reason: 'the token on the server still works');
    });

    testWidgets('a sync requested from Settings retries at once',
        (tester) async {
      final registration = _FakeRegistration()..failRegister = true;
      await _pump(tester,
          registration: registration, setup: (p) => p.lastToken = _token);
      expect(_registrationState, PushRegistrationState.failed);
      registration.failRegister = false;
      _container.read(pushSyncRequestProvider.notifier).state++;
      await tester.pumpAndSettle();
      expect(_registrationState, PushRegistrationState.registered);
    });

    testWidgets('turning push off forgets the registration state',
        (tester) async {
      final (_, registration, _) =
          await _pump(tester, setup: (p) => p.lastToken = _token);
      expect(_registrationState, PushRegistrationState.registered);
      unawaited(_container.read(userSettingsProvider.notifier).setPush(false));
      await tester.pumpAndSettle();
      expect(_registrationState, PushRegistrationState.unknown);
      expect(registration.log, ['register aaaa', 'unregister aaaa']);
      expect(registration.reports, ['authorized/8', 'off/8']);
    });

    test('native onTokenError becomes an event; build is digits or null',
        () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final channel = PushChannel.forTesting();
        final events = <PushEvent>[];
        final subscription = channel.events.listen(events.add);
        await messenger.handlePlatformMessage(
            'night_owl/push',
            const StandardMethodCodec()
                .encodeMethodCall(const MethodCall('onTokenError')),
            (_) {});
        await Future<void>.delayed(Duration.zero);
        expect(events.single, isA<PushTokenErrorEvent>());
        await subscription.cancel();

        Object? native = '8';
        messenger.setMockMethodCallHandler(PushChannel.channel,
            (call) async => call.method == 'build' ? native : null);
        expect(await channel.build(), '8');
        native = '1.0.0 (8)';
        expect(await channel.build(), isNull);
        native = null;
        expect(await channel.build(), isNull);
      } finally {
        messenger.setMockMethodCallHandler(PushChannel.channel, null);
        PushChannel.channel.setMethodCallHandler(null);
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('report_push_state', () {
    testWidgets('is sent once per changed value and once a day',
        (tester) async {
      final (push, registration, _) =
          await _pump(tester, setup: (p) => p.lastToken = _token);
      expect(registration.reports, ['authorized/8']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('push_state_reported.$_me'), isNotNull);

      await _lifecycle(tester, AppLifecycleState.resumed);
      _now = _now.add(const Duration(hours: 5));
      await _lifecycle(tester, AppLifecycleState.resumed);
      expect(registration.reports, ['authorized/8'],
          reason: 'same value, same day');

      _now = _now.add(const Duration(days: 1));
      await _lifecycle(tester, AppLifecycleState.resumed);
      expect(registration.reports, ['authorized/8', 'authorized/8']);

      push.status$ = 'denied';
      await _lifecycle(tester, AppLifecycleState.resumed);
      await _lifecycle(tester, AppLifecycleState.resumed);
      expect(registration.reports.sublist(2), ['denied/8']);
      expect(_container.read(pushPermissionStatusProvider), 'denied');

      // A relaunch on the same day remembers what was reported.
      await _quit(tester);
      await _pump(tester,
          keepPrefs: true,
          registration: registration,
          setup: (p) => p.status$ = 'denied');
      expect(registration.reports, hasLength(3));

      // An updated build is a new value.
      await _quit(tester);
      await _pump(tester,
          keepPrefs: true,
          registration: registration,
          setup: (p) => p
            ..status$ = 'denied'
            ..build$ = '9');
      expect(registration.reports.sublist(3), ['denied/9']);
    });

    testWidgets('a failure is silent and not retried for an hour',
        (tester) async {
      final registration = _FakeRegistration()..failReport = true;
      await _pump(tester,
          registration: registration, setup: (p) => p.lastToken = _token);
      expect(registration.reportAttempts, 1);
      expect(registration.log, ['register aaaa'],
          reason: 'registration does not depend on the report');
      expect(_registrationState, PushRegistrationState.registered);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('push_state_reported.$_me'), isFalse);

      _now = _now.add(const Duration(minutes: 59));
      await _lifecycle(tester, AppLifecycleState.resumed);
      expect(registration.reportAttempts, 1);

      registration.failReport = false;
      _now = _now.add(const Duration(minutes: 2));
      await _lifecycle(tester, AppLifecycleState.resumed);
      expect(registration.reports, ['authorized/8']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('nothing is reported where push is unsupported',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final registration = _FakeRegistration();
      await tester.pumpWidget(ProviderScope(
          overrides: [
            sessionUserIdProvider.overrideWith((ref) => _me),
            pushRegistrationProvider.overrideWithValue(registration),
          ],
          child: const MaterialApp(
              home: PushNotificationsListener(child: Text('home')))));
      await tester.pumpAndSettle();
      expect(registration.reportAttempts, 0);
      expect(registration.registerAttempts, 0);
    });
  });

  group('sign-out clean-up', () {
    test('an offline sign-out is remembered and finished on a later launch',
        () async {
      SharedPreferences.setMockInitialValues({});
      final push = _FakePush()..lastToken = _token;
      final registration = _FakeRegistration()..failUnregister = true;
      await unregisterPushDevice(channel: push, registration: registration);
      expect(push.calls, contains('unregisterDevice'));
      expect(await PushTokenStore.pending(), isTrue);
      expect((await PushTokenStore.read())?.token, 'a' * 64,
          reason: 'the token that failed is kept for the retry');

      registration.failUnregister = false;
      await retryPendingPushUnregister(
          channel: push, registration: registration);
      expect(registration.log, ['unregister aaaa']);
      expect(await PushTokenStore.pending(), isFalse);
      await push.events$.close();
    });

    test('queued work runs in call order (sign-out before the next sign-in)',
        () async {
      final order = <String>[];
      final slow = serializePush(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        order.add('unregister');
      });
      final fast = serializePush(() async => order.add('register'));
      await Future.wait([slow, fast]);
      expect(order, ['unregister', 'register']);
    });
  });
}
