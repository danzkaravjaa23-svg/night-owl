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
import 'package:night_owl_ub/core/services/screen_cache.dart';
import 'package:night_owl_ub/features/dm/screens/dm_list_screen.dart';
import 'package:night_owl_ub/features/instants/instants_service.dart';
import 'package:night_owl_ub/features/notifications/activity_chime.dart';

const _me = '00000000-0000-4000-8000-000000000001';
const _anna = '00000000-0000-4000-8000-000000000002';
const _bold = '00000000-0000-4000-8000-000000000003';

http.Response _reply(http.Request request, Object? body, [int status = 200]) =>
    http.Response(jsonEncode(body), status,
        request: request,
        headers: {'content-type': 'application/json; charset=utf-8'});

Future<void> _pumpDm(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(routes: [
    GoRoute(path: '/', builder: (_, __) => const DmListScreen()),
  ]);
  addTearDown(router.dispose);
  await tester.pumpWidget(ProviderScope(
      overrides: [
        instantInboxProvider.overrideWith((_) async => const []),
        myInstantsProvider.overrideWith((_) async => null),
        incomingMessagesProvider.overrideWith((_) => const Stream.empty())
      ],
      child: MaterialApp.router(
          routerConfig: router,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!))));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Set<String> archived, spam;
  late bool stateFails;
  late List<Map<String, dynamic>> archiveCalls;
  late List<Map<String, dynamic>> muteCalls;

  Map<String, dynamic> row(String id, String name, String body, int unread) => {
        'partner_id': id,
        'partner_username': name,
        'partner_avatar_url': null,
        'partner_last_seen_at': null,
        'last_body': body,
        'last_at': '2026-11-30T10:00:00Z',
        'last_sender_id': id,
        'unread_count': unread,
      };

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    archived = {_anna};
    spam = {};
    stateFails = false;
    archiveCalls = [];
    muteCalls = [];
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
            return _reply(request, [
              row(_anna, 'anna', 'secret plans', 2),
              row(_bold, 'bold', 'see you', 0),
            ]);
          }
          if (path == '/rest/v1/rpc/my_chat_state') {
            if (stateFails) return _reply(request, {'message': 'offline'}, 503);
            return _reply(request, [
              for (final id in {...archived, ...spam})
                {
                  'partner_id': id,
                  'pinned_at': null,
                  'hidden_at': null,
                  if (archived.contains(id))
                    'archived_at': '2026-12-01T00:00:00Z',
                  if (spam.contains(id)) 'spam_at': '2026-12-01T00:00:00Z',
                }
            ]);
          }
          if (path == '/rest/v1/rpc/archive_chat') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            archiveCalls.add(body);
            final id = body['p_partner'] as String;
            body['p_archived'] == true ? archived.add(id) : archived.remove(id);
            return _reply(request, null);
          }
          if (path == '/rest/v1/rpc/spam_chat') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final id = body['p_partner'] as String;
            body['p_spam'] == true ? spam.add(id) : spam.remove(id);
            return _reply(request, null);
          }
          if (path == '/rest/v1/rpc/mute_chat') {
            muteCalls.add(jsonDecode(request.body) as Map<String, dynamic>);
            return _reply(request, null);
          }
          if (path == '/rest/v1/rpc/get_relationship') {
            return _reply(request, {'dm_state': 'accepted', 'can_view': true});
          }
          return _reply(request, []);
        }));
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-password');
  });

  tearDown(() async => Supabase.instance.dispose());

  testWidgets('an archived chat stays out of the main list', (tester) async {
    await _pumpDm(tester);
    expect(find.text('bold'), findsOneWidget);
    expect(find.text('anna'), findsNothing);
    // Its unread messages do not count as new in the main list...
    expect(find.text('2 шинэ'), findsNothing);
    // ...but the archive entry shows that something waits there.
    final entry = find.byKey(const ValueKey('archived-chats'));
    expect(entry, findsOneWidget);
    // One archived chat, and one of them has unread messages.
    expect(
        find.descendant(of: entry, matching: find.text('1')), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a weak signal does not bring an archived chat back',
      (tester) async {
    await _pumpDm(tester);
    stateFails = true;
    unawaited(tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator).first)
        .onRefresh());
    await tester.pumpAndSettle();
    expect(find.text('bold'), findsOneWidget);
    expect(find.text('anna'), findsNothing);
    // Archived just now: the reload after it cannot ask the server either.
    await tester.longPress(find.text('bold'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-archive')));
    await tester.pumpAndSettle();
    expect(find.text('bold'), findsNothing);
    await tester.pumpWidget(const SizedBox());

    // Never asked with success: the list says so instead of showing them all.
    ScreenCache.clearAll();
    await _pumpDm(tester);
    expect(find.text('Ачаалж чадсангүй'), findsOneWidget);
    expect(find.text('anna'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the archive opens, and a chat can be taken back out',
      (tester) async {
    await _pumpDm(tester);
    await tester.tap(find.byKey(const ValueKey('archived-chats')));
    await tester.pumpAndSettle();
    expect(find.text('anna'), findsOneWidget);
    expect(find.text('bold'), findsNothing);
    expect(find.text('Архивласан чат'), findsOneWidget);

    await tester.longPress(find.text('anna'));
    await tester.pumpAndSettle();
    // An archived chat is not pinned; the menu offers to restore it.
    expect(find.text('Дээр pin хийх'), findsNothing);
    expect(find.text('Архиваас гаргах'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-archive')));
    await tester.pumpAndSettle();
    expect(archiveCalls, [
      {'p_partner': _anna, 'p_archived': false}
    ]);
    // Back in the main list; the empty archive closes itself.
    expect(find.text('anna'), findsOneWidget);
    expect(find.text('bold'), findsOneWidget);
    expect(find.byKey(const ValueKey('archived-chats')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a chat goes to the spam and comes back', (tester) async {
    archived = {};
    await _pumpDm(tester);
    final entry = find.byKey(const ValueKey('spam-chats'));
    expect(entry, findsNothing);
    await tester.longPress(find.text('anna'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-spam')));
    await tester.pumpAndSettle();
    expect(spam, {_anna});
    expect(find.text('anna'), findsNothing);
    expect(find.text('bold'), findsOneWidget);
    // Its two unread messages are not told, neither above nor on the entry.
    expect(find.textContaining('шинэ'), findsNothing);
    expect(
        find.descendant(of: entry, matching: find.text('1')), findsOneWidget);

    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('anna'), findsOneWidget);
    expect(find.text('bold'), findsNothing);
    await tester.longPress(find.text('anna'));
    await tester.pumpAndSettle();
    // Quiet and put away already: neither is offered once more.
    for (final gone in ['chat-archive', 'chat-mute']) {
      expect(find.byKey(ValueKey(gone)), findsNothing);
    }
    await tester.tap(find.byKey(const ValueKey('chat-spam')));
    await tester.pumpAndSettle();
    expect(spam, isEmpty);
    expect(find.text('anna'), findsOneWidget);
    expect(find.text('bold'), findsOneWidget);
    expect(entry, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('back leaves the search, then the archive, then the page',
      (tester) async {
    await _pumpDm(tester);
    final entry = find.byKey(const ValueKey('archived-chats'));
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'see you');
    await tester.pumpAndSettle();
    expect(find.text('Хайлтын илэрц'), findsOneWidget);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('Хайлтын илэрц'), findsNothing);
    expect(
        tester.widget<TextField>(find.byType(TextField).first).controller?.text,
        isEmpty);
    expect(entry, findsNothing);
    expect(find.text('anna'), findsOneWidget);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(entry, findsOneWidget);
    expect(find.text('bold'), findsOneWidget);
    // Nothing is open any more: the phone goes on with it.
    expect(await tester.binding.handlePopRoute(), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a chat is archived from its menu and leaves the list',
      (tester) async {
    await _pumpDm(tester);
    await tester.longPress(find.text('bold'));
    await tester.pumpAndSettle();
    expect(find.text('Архивлах'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-archive')));
    await tester.pumpAndSettle();
    expect(archiveCalls, [
      {'p_partner': _bold, 'p_archived': true}
    ]);
    expect(find.text('bold'), findsNothing);
    // Both chats are archived now; the entry is still the way in.
    final entry = find.byKey(const ValueKey('archived-chats'));
    expect(
        find.descendant(of: entry, matching: find.text('2')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('search finds archived chats too', (tester) async {
    await _pumpDm(tester);
    await tester.enterText(find.byType(TextField).first, 'secret');
    await tester.pumpAndSettle();
    expect(find.text('anna'), findsOneWidget);
    expect(find.text('bold'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the chat menu fits and scrolls on a short screen',
      (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const DmListScreen()),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(overrides: [
      instantInboxProvider.overrideWith((_) async => const []),
      myInstantsProvider.overrideWith((_) async => null),
      incomingMessagesProvider.overrideWith((_) => const Stream.empty())
    ], child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    final bold = find.text('bold');
    // The short screen builds rows lazily: scroll the list to the chat.
    await tester.scrollUntilVisible(bold, 120,
        scrollable: find
            .descendant(
                of: find.byType(RefreshIndicator),
                matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    await tester.longPress(bold);
    await tester.pumpAndSettle();
    // No overflow, and the last entry can be reached by scrolling.
    expect(tester.takeException(), isNull);
    final delete = find.text('Чатыг устгах');
    await tester.ensureVisible(delete);
    await tester.pumpAndSettle();
    expect(delete, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a chat is muted from its menu and shows a quiet bell',
      (tester) async {
    await _pumpDm(tester);
    expect(find.byKey(const ValueKey('chat-muted-$_bold')), findsNothing);
    await tester.longPress(find.text('bold'));
    await tester.pumpAndSettle();
    expect(find.text('Мэдэгдлийг хаах'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-mute')));
    await tester.pumpAndSettle();
    expect(muteCalls, [
      {'p_partner': _bold, 'p_muted': true}
    ]);
    // Still in the main list, now with the muted bell by the name.
    expect(find.text('bold'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-muted-$_bold')), findsOneWidget);

    await tester.longPress(find.text('bold'));
    await tester.pumpAndSettle();
    expect(find.text('Мэдэгдлийг нээх'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-mute')));
    await tester.pumpAndSettle();
    expect(muteCalls.last, {'p_partner': _bold, 'p_muted': false});
    expect(find.byKey(const ValueKey('chat-muted-$_bold')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
