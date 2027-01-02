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
import 'package:night_owl_ub/features/dm/services/group_states.dart';
import 'package:night_owl_ub/features/instants/instants_service.dart';
import 'package:night_owl_ub/features/dm/screens/dm_list_screen.dart';
import 'package:night_owl_ub/features/notifications/activity_chime.dart';

const _me = '00000000-0000-4000-8000-000000000001';
const _partner = '00000000-0000-4000-8000-000000000002';
const _group = '00000000-0000-4000-8000-000000000003';

Map<String, dynamic> _conversation(String body) => {
      'partner_id': _partner,
      'partner_username': 'fixture_friend',
      'partner_avatar_url': null,
      'partner_last_seen_at': null,
      'last_body': body,
      'last_at': '2026-10-05T00:00:00Z',
      'last_sender_id': _partner,
      'unread_count': 2,
    };

http.Response _reply(http.Request request, Object? body, [int status = 200]) =>
    http.Response(jsonEncode(body), status,
        request: request,
        headers: {'content-type': 'application/json; charset=utf-8'});

Future<void> _pumpDm(WidgetTester tester,
    {Stream<Map<String, GroupState>> groups = const Stream.empty(),
    Size size = const Size(390, 1000),
    double textScale = 1,
    List<GoRoute> more = const []}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(routes: [
    GoRoute(path: '/', builder: (_, __) => const DmListScreen()),
    GoRoute(
        path: '/search',
        builder: (_, __) =>
            const Scaffold(body: Text('Fixture people search'))),
    ...more,
  ]);
  addTearDown(router.dispose);
  // The list listens for live messages; no fixture opens a realtime stream.
  await tester.pumpWidget(ProviderScope(
      overrides: [
        instantInboxProvider.overrideWith((_) async => const []),
        myInstantsProvider.overrideWith((_) async => null),
        incomingMessagesProvider.overrideWith((_) => const Stream.empty()),
        groupStatesProvider.overrideWith((_) => groups)
      ],
      child: MaterialApp.router(
          routerConfig: router,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  disableAnimations: true,
                  textScaler: TextScaler.linear(textScale)),
              child: child!))));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var failConversations = false;
  var silent = false; // the server never answers
  var hasGroup = false;
  final spamCalls = <Map>[];
  var conversationRequests = 0;
  late List<Map<String, dynamic>> conversations;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    failConversations = false;
    silent = false;
    hasGroup = false;
    conversationRequests = 0;
    conversations = [];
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
                'created_at': '2026-10-05T00:00:00Z'
              },
            });
          }
          if (path == '/rest/v1/rpc/dm_conversations') {
            conversationRequests++;
            if (silent) await Completer<void>().future;
            return failConversations
                ? _reply(request,
                    {'code': '42501', 'message': 'Fixture unavailable'}, 403)
                : _reply(request, conversations);
          }
          // Read with every load; without it the load has failed.
          if (path == '/rest/v1/rpc/my_chat_state') {
            return _reply(request, const <Object>[]);
          }
          if (path == '/rest/v1/rpc/spam_group') {
            spamCalls.add(jsonDecode(request.body) as Map);
            return _reply(request, null);
          }
          expect(request.method, 'GET',
              reason: 'Message state fixtures must never send or change data');
          if (path == '/rest/v1/group_members' && hasGroup) {
            return _reply(request, [
              {
                'group_id': _group,
                'group_chats': {
                  'id': _group,
                  'name': 'Fixture group',
                  'created_by': _me,
                  'created_at': '2026-10-05T00:00:00Z'
                },
              }
            ]);
          }
          if (path == '/rest/v1/group_messages') {
            return _reply(request, {
              'body': 'Fixture group message',
              'created_at': '2026-10-05T00:00:00Z'
            });
          }
          return _reply(request, []);
        }));
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-password');
  });

  tearDown(() async => Supabase.instance.dispose());

  testWidgets('Initial failure has one error and retry, without a snackbar',
      (tester) async {
    failConversations = true;
    await _pumpDm(tester, size: const Size(320, 640), textScale: 1.5);
    expect(find.text('Ачаалж чадсангүй'), findsOneWidget);
    expect(find.text('Дахин оролдох'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(conversationRequests, 1);
    expect(tester.takeException(), isNull);

    failConversations = false;
    await tester.ensureVisible(find.text('Дахин оролдох'));
    await tester.pumpAndSettle();
    expect(find.text('Дахин оролдох').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Дахин оролдох'));
    await tester.pumpAndSettle();
    expect(conversationRequests, 2);
    expect(find.text('Ачаалж чадсангүй'), findsNothing);
    expect(find.text('Мессеж алга байна'), findsOneWidget);
    expect(find.text('Хүн хайх'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Failed refresh retains conversations, groups and unread state',
      (tester) async {
    conversations = [_conversation('Previous conversation')];
    hasGroup = true;
    await _pumpDm(tester);
    expect(find.text('Previous conversation'), findsOneWidget);
    expect(find.text('Fixture group'), findsOneWidget);
    expect(find.text('1 шинэ'), findsOneWidget);

    failConversations = true;
    unawaited(tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator).first)
        .onRefresh());
    await tester.pumpAndSettle();
    expect(find.text('Previous conversation'), findsOneWidget);
    expect(find.text('Fixture group'), findsOneWidget);
    expect(find.text('1 шинэ'), findsOneWidget);
    expect(find.text('Шинэчилж чадсангүй'), findsOneWidget);
    expect(find.text('Дахин оролдох'), findsOneWidget);
    expect(find.text('Ачаалж чадсангүй'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);

    failConversations = false;
    conversations = [_conversation('Refreshed conversation')];
    await tester.tap(find.text('Дахин оролдох'));
    await tester.pumpAndSettle();
    expect(find.text('Refreshed conversation'), findsOneWidget);
    expect(find.text('Шинэчилж чадсангүй'), findsNothing);
    expect(conversationRequests, 3);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('An answer that never comes does not hold back the next load',
      (tester) async {
    conversations = [_conversation('Previous conversation')];
    await _pumpDm(tester);
    silent = true;
    unawaited(tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator).first)
        .onRefresh());
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(find.text('Previous conversation'), findsOneWidget);
    expect(find.text('Шинэчилж чадсангүй'), findsOneWidget);
    silent = false;
    conversations = [_conversation('Refreshed conversation')];
    await tester.tap(find.text('Дахин оролдох'));
    await tester.pumpAndSettle();
    expect(find.text('Refreshed conversation'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('A group goes to the spam and comes back', (tester) async {
    hasGroup = true;
    spamCalls.clear();
    final states = StreamController<Map<String, GroupState>>();
    addTearDown(states.close);
    await _pumpDm(tester, groups: states.stream);
    Future<void> press() async {
      await tester.longPress(find.text('Fixture group'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-spam')));
      await tester.pumpAndSettle();
    }

    await press();
    states.add({_group: (unread: 3, muted: true, spam: true)});
    await tester.pumpAndSettle();
    expect(find.text('Fixture group'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('spam-chats')));
    await tester.pumpAndSettle();
    expect(find.text('Fixture group'), findsOneWidget);
    await press();
    states.add({_group: (unread: 3, muted: false, spam: false)});
    await tester.pumpAndSettle();
    expect(find.text('Fixture group'), findsOneWidget);
    expect(find.byKey(const ValueKey('spam-chats')), findsNothing);
    expect(spamCalls, [
      {'p_group': _group, 'p_spam': true},
      {'p_group': _group, 'p_spam': false}
    ]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('A group opens once however fast it is tapped', (tester) async {
    hasGroup = true;
    final states = StreamController<Map<String, GroupState>>();
    addTearDown(states.close);
    await _pumpDm(tester, groups: states.stream, more: [
      GoRoute(
          path: '/group/:id',
          builder: (context, __) => Scaffold(
              body: TextButton(
                  onPressed: () => context.pop(),
                  child: const Text('Fixture group page')))),
    ]);
    // Somebody wrote there: the row says how many.
    states.add({_group: (unread: 3, muted: false, spam: false)});
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('group-unread-$_group')), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.byIcon(Icons.notifications_off_outlined), findsNothing);
    states.add({_group: (unread: 0, muted: true, spam: false)});
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('group-unread-$_group')), findsNothing);
    expect(find.byIcon(Icons.notifications_off_outlined), findsOneWidget);

    final pages = find.text('Fixture group page', skipOffstage: false);
    await tester.tap(find.text('Fixture group'));
    await tester.tap(find.text('Fixture group'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(pages, findsOneWidget);

    // Back in the list the row answers again.
    await tester.tap(find.text('Fixture group page'));
    await tester.pumpAndSettle();
    expect(pages, findsNothing);
    await tester.tap(find.text('Fixture group'));
    await tester.pumpAndSettle();
    expect(pages, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('A long list builds only the rows near the screen',
      (tester) async {
    // Twenty-four chats: about 1800 px of rows on a 1000 px screen. (Kept
    // under 10 KB of JSON: larger replies are decoded off the test clock.)
    String id(int i) =>
        '00000000-0000-4000-8000-0000000001${i.toString().padLeft(2, '0')}';
    conversations = [
      for (var i = 0; i < 24; i++)
        {
          ..._conversation('Message $i'),
          'partner_id': id(i),
          'last_sender_id': id(i),
          'partner_username': 'friend_$i',
          'unread_count': 0,
        }
    ];
    await _pumpDm(tester);
    expect(find.text('Message 0'), findsOneWidget);
    expect(find.text('Message 23', skipOffstage: false), findsNothing);
    // The last one is built once it is scrolled to.
    await tester.drag(find.text('Message 3'), const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(find.text('Message 23'), findsOneWidget);
    expect(find.text('Message 0', skipOffstage: false), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Unmatched search can clear its query and restore conversations',
      (tester) async {
    conversations = [_conversation('Previous conversation')];
    await _pumpDm(tester);
    await tester.enterText(find.byType(TextField).first, 'unmatched query');
    // Everybody else is looked through before "nothing found" is said.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('Тохирох мессеж олдсонгүй'), findsOneWidget);
    expect(find.text('Мессеж алга байна'), findsNothing);
    await tester.ensureVisible(find.text('Хайлтыг цэвэрлэх'));
    await tester.pumpAndSettle();
    expect(find.text('Хайлтыг цэвэрлэх').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Хайлтыг цэвэрлэх'));
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextField>(find.byType(TextField).first).controller?.text,
        isEmpty);
    expect(find.text('Previous conversation'), findsOneWidget);
    expect(conversationRequests, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Empty conversations lead to the actual people-search route',
      (tester) async {
    await _pumpDm(tester);
    await tester.ensureVisible(find.text('Хүн хайх'));
    await tester.pumpAndSettle();
    expect(find.text('Хүн хайх').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Хүн хайх'));
    await tester.pumpAndSettle();
    expect(find.text('Fixture people search'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
