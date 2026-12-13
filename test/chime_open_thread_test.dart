import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_owl_ub/core/services/notification_sound.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/dm/services/chat_mutes.dart';
import 'package:night_owl_ub/features/notifications/activity_chime.dart';
import 'package:night_owl_ub/features/notifications/providers/notification_provider.dart';

const _partner = '00000000-0000-4000-8000-000000000002';
const _other = '00000000-0000-4000-8000-000000000003';

class _CountingSound extends NotificationSound {
  int chimes = 0;
  @override
  Future<bool> chime({bool message = false}) async {
    chimes++;
    return true;
  }
}

class _MuteApi extends ChatMuteApi {
  final Set<String> muted;
  const _MuteApi(this.muted);
  @override
  Future<Set<String>> load() async => muted;
}

/// The app's shape: tabs inside a shell that hosts the chime listener, and
/// full-screen routes (a thread, a profile) pushed above the shell.
GoRouter _router({String initialLocation = '/dm'}) =>
    GoRouter(initialLocation: initialLocation, routes: [
      ShellRoute(
          builder: (_, __, child) => ActivityChimeListener(child: child),
          routes: [
            GoRoute(
                path: '/feed',
                builder: (_, __) => const Scaffold(body: Text('Feed'))),
            GoRoute(
                path: '/dm',
                builder: (_, __) => const Scaffold(body: Text('Inbox'))),
          ]),
      GoRoute(
          path: '/dm/:id',
          builder: (_, state) =>
              Scaffold(body: Text('Thread ${state.pathParameters['id']}'))),
      GoRoute(
          path: '/creator/:id',
          builder: (_, __) => const Scaffold(body: Text('Creator'))),
    ]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<
          (
            GoRouter,
            StreamController<List<Map<String, dynamic>>>,
            _CountingSound
          )>
      pump(WidgetTester tester,
          {String initialLocation = '/dm',
          Set<String> muted = const {}}) async {
    SharedPreferences.setMockInitialValues({});
    final router = _router(initialLocation: initialLocation);
    addTearDown(router.dispose);
    final incoming = StreamController<List<Map<String, dynamic>>>();
    addTearDown(incoming.close);
    final sound = _CountingSound();
    await tester.pumpWidget(ProviderScope(overrides: [
      sessionUserIdProvider.overrideWithValue('me'),
      notificationsProvider.overrideWith((_) => const Stream.empty()),
      incomingMessagesProvider.overrideWith((_) => incoming.stream),
      notificationSoundProvider.overrideWithValue(sound),
      chatMuteApiProvider.overrideWithValue(_MuteApi(muted)),
    ], child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle(); // settings load from preferences
    return (router, incoming, sound);
  }

  testWidgets('a pushed thread is the open thread although the uri stays',
      (tester) async {
    final (router, _, _) = await pump(tester);
    expect(openThreadPartnerId(router), isNull, reason: 'the list, no thread');

    unawaited(router.push('/dm/$_partner'));
    await tester.pumpAndSettle();
    expect(find.text('Thread $_partner'), findsOneWidget);
    // go_router keeps the base tab's uri under a pushed route.
    expect(router.routerDelegate.currentConfiguration.uri.path, '/dm');
    expect(openThreadPartnerId(router), _partner);
    expect(openThreadPartnerId(router), isNot(_other));

    // A screen pushed above the thread hides it.
    unawaited(router.push('/creator/$_other'));
    await tester.pumpAndSettle();
    expect(openThreadPartnerId(router), isNull);
    router.pop();
    await tester.pumpAndSettle();
    expect(openThreadPartnerId(router), _partner);

    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('Inbox'), findsOneWidget);
    expect(openThreadPartnerId(router), isNull);

    // A note reply opens the thread with a query.
    unawaited(router.push('/dm/$_other?note=hello'));
    await tester.pumpAndSettle();
    expect(openThreadPartnerId(router), _other);
    router.pop();
    await tester.pumpAndSettle();

    // From another tab, and by a direct location (deep link).
    router.go('/feed');
    await tester.pumpAndSettle();
    expect(openThreadPartnerId(router), isNull);
    unawaited(router.push('/dm/$_partner'));
    await tester.pumpAndSettle();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/feed');
    expect(openThreadPartnerId(router), _partner);
    router.go('/dm/$_other');
    await tester.pumpAndSettle();
    expect(openThreadPartnerId(router), _other);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no route matched yet, or an unknown location, is no thread',
      (tester) async {
    final router = _router();
    addTearDown(router.dispose);
    expect(router.routerDelegate.currentConfiguration.isEmpty, isTrue);
    expect(openThreadPartnerId(router), isNull);

    await tester.pumpWidget(ProviderScope(overrides: [
      sessionUserIdProvider.overrideWithValue(null),
      notificationsProvider.overrideWith((_) => const Stream.empty()),
      incomingMessagesProvider.overrideWith((_) => const Stream.empty()),
    ], child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    router.go('/missing/$_partner');
    await tester.pumpAndSettle();
    expect(openThreadPartnerId(router), isNull);
    unawaited(router.push('/dm/not-a-user-id'));
    await tester.pumpAndSettle();
    expect(openThreadPartnerId(router), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the listener stays silent only for the thread in front',
      (tester) async {
    final (router, incoming, sound) = await pump(tester);
    var next = 0;
    Future<void> message(String senderId) async {
      incoming.add([
        {'id': 'm${next++}', 'sender_id': senderId}
      ]);
      await tester.pumpAndSettle();
    }

    await message(_partner); // baseline
    expect(sound.chimes, 0);
    await message(_partner);
    expect(sound.chimes, 1, reason: 'on the list a new message chimes');

    unawaited(router.push('/dm/$_partner'));
    await tester.pumpAndSettle();
    await message(_partner);
    expect(sound.chimes, 1, reason: 'the open thread already shows it');
    await message(_other);
    expect(sound.chimes, 2, reason: 'another partner still chimes');

    router.pop();
    await tester.pumpAndSettle();
    await message(_partner);
    expect(sound.chimes, 3, reason: 'back on the list it chimes again');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a muted chat never chimes; other chats still do',
      (tester) async {
    final (_, incoming, sound) = await pump(tester, muted: {_partner});
    var next = 0;
    Future<void> message(String senderId) async {
      incoming.add([
        {'id': 'm${next++}', 'sender_id': senderId}
      ]);
      await tester.pumpAndSettle();
    }

    await message(_other); // baseline
    await message(_partner);
    expect(sound.chimes, 0, reason: 'the chat is muted');
    await message(_other);
    expect(sound.chimes, 1);
    await message(_partner);
    expect(sound.chimes, 1);
    expect(tester.takeException(), isNull);
  });
}
