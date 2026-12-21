import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/features/instants/instants_service.dart';
import 'package:night_owl_ub/features/dm/screens/dm_list_screen.dart';
import 'package:night_owl_ub/features/notifications/activity_chime.dart';

const _me = '00000000-0000-4000-8000-000000000001';
const _partner = '00000000-0000-4000-8000-000000000002';
const _group = '00000000-0000-4000-8000-000000000003';

typedef _Rows = List<Map<String, dynamic>>;

Map<String, dynamic> _conversation(String body) => {
      'partner_id': _partner,
      'partner_username': 'fixture_friend',
      'partner_avatar_url': null,
      'partner_last_seen_at': null,
      'last_body': body,
      'last_at': '2026-12-08T00:00:00Z',
      'last_sender_id': _partner,
      'unread_count': 1,
    };

/// Incoming message rows, newest first, as the live stream delivers them.
_Rows _rows(List<String> ids, {Set<String> read = const {}}) => [
      for (final id in ids)
        {
          'id': id,
          'sender_id': _partner,
          'receiver_id': _me,
          'body': 'Fixture message $id',
          'is_read': read.contains(id),
        },
    ];

http.Response _reply(http.Request request, Object? body, [int status = 200]) =>
    http.Response(jsonEncode(body), status,
        request: request,
        headers: {'content-type': 'application/json; charset=utf-8'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var conversationRequests = 0;
  var inboxRequests = 0;
  var hasGroup = false;
  Completer<void>? gate; // Holds the conversation response while set.
  late List<Map<String, dynamic>> conversations;
  late List<String> writes;
  // The provider's current stream; a resubscribe replaces it.
  late StreamController<_Rows> incoming;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    conversationRequests = 0;
    inboxRequests = 0;
    hasGroup = false;
    gate = null;
    conversations = [_conversation('First message')];
    writes = [];
    await Supabase.initialize(
        url: 'https://fixture.example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((request) async {
          final path = request.url.path;
          if (path == '/auth/v1/token') {
            final payload = base64Url
                .encode(utf8.encode(jsonEncode({
                  'sub': _me,
                  'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
                })))
                .replaceAll('=', '');
            return _reply(request, {
              'access_token': 'fixture.$payload.fixture',
              'refresh_token': 'fixture-refresh',
              'token_type': 'bearer',
              'expires_in': 3600,
              'user': {
                'id': _me,
                'aud': 'authenticated',
                'created_at': '2026-12-08T00:00:00Z'
              },
            });
          }
          // Read with every load, like the chat state.
          if (path == '/rest/v1/rpc/my_chat_state' ||
              path == '/rest/v1/rpc/my_group_invites') {
            return _reply(request, const <Object>[]);
          }
          if (path == '/rest/v1/rpc/dm_conversations') {
            conversationRequests++;
            final reply = _reply(request, conversations);
            await gate?.future;
            return reply;
          }
          // A live reload only reads.
          if (request.method != 'GET') writes.add('${request.method} $path');
          if (path == '/rest/v1/group_members' && hasGroup) {
            return _reply(request, [
              {
                'group_id': _group,
                'group_chats': {
                  'id': _group,
                  'name': 'Fixture group',
                  'created_by': _me,
                  'created_at': '2026-12-08T00:00:00Z'
                },
              }
            ]);
          }
          if (path == '/rest/v1/group_messages') {
            return _reply(request, {
              'body': 'Fixture group message',
              'created_at': '2026-12-08T00:00:00Z'
            });
          }
          return _reply(request, []);
        }));
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-password');
  });

  tearDown(() async {
    expect(writes, isEmpty);
    await Supabase.instance.dispose();
  });

  /// Renders the app with the Messages list at `/dm`. Like the signed-in
  /// shell (tab badge), a widget above the router keeps the stream alive.
  Future<GoRouter> pumpApp(WidgetTester tester,
      {String initialLocation = '/dm'}) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(initialLocation: initialLocation, routes: [
      GoRoute(
          path: '/', builder: (_, __) => const Scaffold(body: Text('Feed'))),
      GoRoute(path: '/dm', builder: (_, __) => const DmListScreen()),
      GoRoute(
          path: '/dm/:id',
          builder: (_, __) => const Scaffold(body: Text('Thread'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          instantInboxProvider.overrideWith((_) async {
            inboxRequests++;
            return const [];
          }),
          myInstantsProvider.overrideWith((_) async => null),
          incomingMessagesProvider.overrideWith((ref) {
            final controller = StreamController<_Rows>();
            ref.onDispose(controller.close);
            incoming = controller;
            return controller.stream;
          }),
        ],
        child: Consumer(
            builder: (context, ref, child) {
              ref.watch(incomingMessagesProvider);
              return child!;
            },
            child: MaterialApp.router(
                routerConfig: router,
                builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(disableAnimations: true),
                    child: child!)))));
    await tester.pumpAndSettle();
    return router;
  }

  /// Delivers [rows] to the listeners without moving the clock.
  Future<void> emit(WidgetTester tester, _Rows rows) async {
    incoming.add(rows);
    await tester.pump();
  }

  /// Moves the clock past the debounce and lets a started reload finish.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
  }

  void background(WidgetTester tester) {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  void foreground(WidgetTester tester) {
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  testWidgets(
      'The first snapshot is a baseline; a new message reloads once, debounced',
      (tester) async {
    await pumpApp(tester);
    expect(find.text('First message'), findsOneWidget);
    expect(conversationRequests, 1);

    await emit(tester, _rows(['m1']));
    await settle(tester);
    expect(conversationRequests, 1,
        reason: 'the first snapshot must not load on top of initState');

    conversations = [_conversation('Second message')];
    await emit(tester, _rows(['m2', 'm1']));
    await tester.pump(const Duration(milliseconds: 499));
    expect(conversationRequests, 1, reason: 'still inside the debounce');
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(conversationRequests, 2);
    expect(find.text('Second message'), findsOneWidget);

    // A burst restarts the debounce and ends in a single reload.
    conversations = [_conversation('Fourth message')];
    await emit(tester, _rows(['m3', 'm2', 'm1']));
    await tester.pump(const Duration(milliseconds: 300));
    await emit(tester, _rows(['m4', 'm3', 'm2', 'm1']));
    await tester.pump(const Duration(milliseconds: 300));
    expect(conversationRequests, 2);
    await settle(tester);
    expect(conversationRequests, 3);
    expect(find.text('Fourth message'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(conversationRequests, 3);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Identical re-emissions, a resubscribe and an error do not reload; '
      'a read update does', (tester) async {
    await pumpApp(tester);
    await emit(tester, _rows(['m2', 'm1']));
    await settle(tester);
    expect(conversationRequests, 1);

    // The same rows again (fresh list), and an unrelated column update.
    await emit(tester, _rows(['m2', 'm1']));
    await emit(tester, [
      for (final row in _rows(['m2', 'm1'])) {...row, 'body': 'Edited'},
    ]);
    await settle(tester);
    expect(conversationRequests, 1);

    // The provider's resubscribe: reloading, then the same rows on a new
    // stream.
    final container =
        ProviderScope.containerOf(tester.element(find.byType(DmListScreen)));
    final before = incoming;
    container.invalidate(incomingMessagesProvider);
    expect(container.read(incomingMessagesProvider).isLoading, isTrue);
    expect(incoming, isNot(same(before)));
    await settle(tester);
    await emit(tester, _rows(['m2', 'm1']));
    await settle(tester);
    expect(conversationRequests, 1);

    // A stream error keeps the last rows; recovering with them is not news.
    incoming.addError(StateError('Fixture realtime failure'));
    await tester.pump();
    expect(container.read(incomingMessagesProvider).hasError, isTrue);
    await settle(tester);
    await emit(tester, _rows(['m2', 'm1']));
    await settle(tester);
    expect(conversationRequests, 1);

    // Read elsewhere: the unread rows changed, so the list refreshes.
    await emit(tester, _rows(['m2', 'm1'], read: {'m2'}));
    await settle(tester);
    expect(conversationRequests, 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('An emission during a load in flight runs one trailing reload',
      (tester) async {
    await pumpApp(tester);
    await emit(tester, _rows(['m1']));
    await settle(tester);
    expect(conversationRequests, 1);

    final held = gate = Completer<void>();
    await emit(tester, _rows(['m2', 'm1']));
    await tester.pump(const Duration(milliseconds: 500));
    expect(conversationRequests, 2, reason: 'the live reload is in flight');

    // Two more messages arrive while that reload waits for the server.
    await emit(tester, _rows(['m3', 'm2', 'm1']));
    await tester.pump(const Duration(milliseconds: 500));
    await emit(tester, _rows(['m4', 'm3', 'm2', 'm1']));
    await tester.pump(const Duration(seconds: 2));
    expect(conversationRequests, 2, reason: 'never two loads at once');
    expect(find.text('First message'), findsOneWidget);

    conversations = [_conversation('Trailing message')];
    gate = null;
    held.complete();
    await tester.pumpAndSettle();
    expect(conversationRequests, 3, reason: 'exactly one trailing reload');
    expect(find.text('Trailing message'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(conversationRequests, 3);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Resume reloads the list, groups included', (tester) async {
    addTearDown(() => tester.binding
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    await pumpApp(tester);
    expect(conversationRequests, 1);
    expect(find.text('Fixture group'), findsNothing);

    // Group messages never reach the live stream.
    hasGroup = true;
    background(tester);
    expect(conversationRequests, 1);
    foreground(tester);
    await tester.pumpAndSettle();
    expect(conversationRequests, 2);
    expect(find.text('Fixture group'), findsOneWidget);

    // A resume during a load in flight waits for it, then reloads once.
    final held = gate = Completer<void>();
    background(tester);
    foreground(tester);
    await tester.pump();
    expect(conversationRequests, 3);
    background(tester);
    foreground(tester);
    background(tester);
    foreground(tester);
    await tester.pump();
    expect(conversationRequests, 3);
    gate = null;
    held.complete();
    await tester.pumpAndSettle();
    expect(conversationRequests, 4);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(conversationRequests, 4);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Showing the list again asks for the Яг Одоо photos again',
      (tester) async {
    final router = await pumpApp(tester);
    expect(conversationRequests, 1);
    expect(inboxRequests, 1);

    // A page opened over the list, then closed.
    router.push('/dm/$_partner');
    await tester.pumpAndSettle();
    expect(find.text('Thread'), findsOneWidget);
    expect(inboxRequests, 1);
    router.pop();
    await tester.pumpAndSettle();
    expect(conversationRequests, 2);
    expect(inboxRequests, 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('A list opened on a live stream reloads on the next new message',
      (tester) async {
    final router = await pumpApp(tester, initialLocation: '/');
    // The stream already has rows before the Messages tab opens.
    await emit(tester, _rows(['m1']));
    expect(conversationRequests, 0);

    router.go('/dm');
    await tester.pumpAndSettle();
    await settle(tester);
    expect(conversationRequests, 1,
        reason: 'rows already there are covered by the first load');

    conversations = [_conversation('Second message')];
    await emit(tester, _rows(['m2', 'm1']));
    await settle(tester);
    expect(conversationRequests, 2,
        reason: 'the first emission after opening is a real new message');
    expect(find.text('Second message'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'A list opened during a resubscribe takes its snapshot as baseline',
      (tester) async {
    final router = await pumpApp(tester, initialLocation: '/');
    await emit(tester, _rows(['m1']));
    final container =
        ProviderScope.containerOf(tester.element(find.text('Feed')));
    // Resubscribing: the provider still carries the rows from before.
    container.invalidate(incomingMessagesProvider);
    final reloading = container.read(incomingMessagesProvider);
    expect(reloading.isLoading && reloading.hasValue, isTrue);

    router.go('/dm');
    await tester.pumpAndSettle();
    expect(conversationRequests, 1);
    await emit(tester, _rows(['m2', 'm1']));
    await settle(tester);
    expect(conversationRequests, 1,
        reason: 'stale rows kept through a resubscribe are not a baseline');

    await emit(tester, _rows(['m3', 'm2', 'm1']));
    await settle(tester);
    expect(conversationRequests, 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Closing a thread during a live reload in flight reloads once more',
      (tester) async {
    final router = await pumpApp(tester);
    await emit(tester, _rows(['m1']));
    await settle(tester);
    await tester.tap(find.text('fixture_friend'));
    await tester.pumpAndSettle();
    expect(find.text('Thread'), findsOneWidget);
    expect(conversationRequests, 1);

    // A message arrives under the thread; its reload waits for the server.
    final held = gate = Completer<void>();
    await emit(tester, _rows(['m2', 'm1']));
    await tester.pump(const Duration(milliseconds: 500));
    expect(conversationRequests, 2);

    // The thread closes (it may have sent or read messages meanwhile).
    router.pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(conversationRequests, 2, reason: 'never two loads at once');
    conversations = [_conversation('After the thread')];
    gate = null;
    held.complete();
    await tester.pumpAndSettle();
    expect(conversationRequests, 3,
        reason: 'the reload in flight predates what the thread changed');
    expect(find.text('After the thread'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Disposing the list cancels a pending live reload',
      (tester) async {
    await pumpApp(tester);
    await emit(tester, _rows(['m1']));
    await settle(tester);
    await emit(tester, _rows(['m2', 'm1']));
    await tester.pump(const Duration(milliseconds: 200));

    // The clock stays inside the debounce: the test binding fails a test
    // that ends with a timer still pending.
    await tester.pumpWidget(const SizedBox());
    expect(conversationRequests, 1);
    expect(tester.takeException(), isNull);
  });
}
