import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_owl_ub/core/services/push_service.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/notifications/push_listener.dart';

const _me = '00000000-0000-4000-8000-000000000001';
const _friend = '00000000-0000-4000-8000-000000000002';
final _token = PushToken('a' * 64, 'production');

class _FakePush extends PushChannel {
  _FakePush() : super.forTesting();
  final events$ = StreamController<PushEvent>.broadcast();
  String status$ = 'authorized';
  bool grant = true;
  String? route;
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
  @override
  Future<void> unregisterDevice() async {
    calls.add('unregisterDevice');
    lastToken = null;
  }
}

class _FakeRegistration extends PushRegistration {
  final log = <String>[];
  bool failUnregister = false;
  @override
  Future<void> register(PushToken token) async =>
      log.add('register ${token.token.substring(0, 4)}');
  @override
  Future<void> unregister(PushToken token) async {
    if (failUnregister) throw StateError('offline');
    log.add('unregister ${token.token.substring(0, 4)}');
  }
}

Future<(_FakePush, _FakeRegistration, StateController<String?>)> _pump(
    WidgetTester tester,
    {Map<String, Object> prefs = const {},
    void Function(_FakePush push)? setup}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final push = _FakePush();
  setup?.call(push);
  final registration = _FakeRegistration();
  final user = StateController<String?>(_me);
  final router = GoRouter(routes: [
    GoRoute(
        path: '/',
        builder: (_, __) => const PushNotificationsListener(
            promptDelay: Duration(milliseconds: 10),
            child: Scaffold(body: Text('home')))),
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
  await tester.pumpWidget(ProviderScope(
      overrides: [
        sessionUserIdProvider.overrideWith((ref) => ref.watch(userProvider)),
        pushChannelProvider.overrideWithValue(push),
        pushRegistrationProvider.overrideWithValue(registration),
      ],
      child: Consumer(builder: (context, ref, _) {
        // Expose the user switch to the test through the same scope.
        _userSetter = (value) => ref.read(userProvider.notifier).state = value;
        return MaterialApp.router(routerConfig: router);
      })));
  await tester.pumpAndSettle();
  return (push, registration, user);
}

void Function(String?)? _userSetter;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(resetPushQueueForTesting);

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
      'first launch shows the soft prompt once, then the iOS prompt on Allow',
      (tester) async {
    final (push, registration, _) =
        await _pump(tester, setup: (p) => p.status$ = 'notDetermined');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(find.text('Мэдэгдэл авах уу?'), findsOneWidget);
    await tester.tap(find.text('Зөвшөөрөх'));
    await tester.pumpAndSettle();
    expect(push.calls, contains('request'));
    expect(registration.log, ['register aaaa']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('push_prompted.$_me'), isTrue);
  });

  testWidgets('"Одоо биш" asks nothing more and is not repeated',
      (tester) async {
    final (push, registration, _) =
        await _pump(tester, setup: (p) => p.status$ = 'notDetermined');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Одоо биш'));
    await tester.pumpAndSettle();
    expect(push.calls, isNot(contains('request')));
    expect(registration.log, isEmpty);
  });

  testWidgets('an already-prompted account is not asked again', (tester) async {
    await _pump(tester,
        prefs: {'push_prompted.$_me': true},
        setup: (p) => p.status$ = 'notDetermined');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(find.text('Мэдэгдэл авах уу?'), findsNothing);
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
