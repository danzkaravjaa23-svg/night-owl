import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/features/dm/services/group_invites.dart';
import 'package:night_owl_ub/features/dm/widgets/group_invites_section.dart';
import 'package:night_owl_ub/features/notifications/screens/notifications_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _me = '10000000-0000-4000-8000-000000000001';
const _maker = '10000000-0000-4000-8000-000000000002';
const _group = '20000000-0000-4000-8000-000000000001';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<http.Request> requests;

  /// What the server holds: the invitations and its answer to mine.
  late List<Map<String, dynamic>> invites;
  Object? answer;
  var joined = 0;

  http.Response json(http.Request r, Object? body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          request: r, headers: {'content-type': 'application/json'});

  Map<String, dynamic> invite(
          {String name = 'Баасан гараг', String? fullName, int members = 3}) =>
      {
        'group_id': _group,
        'group_name': name,
        'inviter_id': _maker,
        'inviter_username': 'bold',
        'inviter_full_name': fullName,
        'inviter_avatar_url': null,
        'member_count': members,
        'created_at': '2026-12-19T00:00:00Z',
      };

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    requests = [];
    invites = [invite()];
    answer = 'joined';
    joined = 0;
    await Supabase.initialize(
        url: 'https://fixture.example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((r) async {
          requests.add(r);
          if (r.url.path == '/auth/v1/token') {
            final payload = base64Url
                .encode(utf8.encode(jsonEncode({
                  'sub': _me,
                  'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
                })))
                .replaceAll('=', '');
            return json(r, {
              'access_token': 'fixture.$payload.fixture',
              'refresh_token': 'fixture-refresh',
              'token_type': 'bearer',
              'expires_in': 3600,
              'user': {
                'id': _me,
                'aud': 'authenticated',
                'created_at': '2026-11-03T00:00:00Z'
              }
            });
          }
          if (r.url.path.endsWith('/notifications') && r.method == 'GET') {
            return json(r, [
              {
                'id': 'notice',
                'type': 'group_invite',
                'is_read': true,
                'message': 'bold таныг «Баасан гараг» группт урьлаа',
                'created_at': '2026-12-19T00:00:00Z',
                'profiles': {'id': _maker, 'username': 'bold'},
              }
            ]);
          }
          if (r.url.path.endsWith('/rpc/my_group_invites')) {
            return json(r, invites);
          }
          if (r.url.path.endsWith('/rpc/respond_group_invite')) {
            if (answer == null) return json(r, {'message': 'offline'}, 500);
            invites = [];
            return json(r, answer);
          }
          return json(r, null);
        }));
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-only');
    requests.clear();
  });
  tearDown(() async => Supabase.instance.dispose());

  Future<void> mount(WidgetTester tester,
      {Size size = const Size(390, 844), double scale = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(routes: [
      GoRoute(
          path: '/',
          builder: (_, __) => Scaffold(
                  body: ListView(children: [
                GroupInvitesSection(onJoined: () => joined++),
                const Text('Chats'),
              ]))),
      GoRoute(
          path: '/group/:id',
          builder: (_, s) => Scaffold(
              body: Text('Room ${s.pathParameters['id']} '
                  '${s.uri.queryParameters['name']}'))),
    ]);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      router.dispose();
    });
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp.router(
            routerConfig: router,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                    disableAnimations: true,
                    textScaler: TextScaler.linear(scale)),
                child: child!))));
    await tester.pumpAndSettle();
  }

  Map<String, dynamic> sent() => jsonDecode(requests
      .lastWhere((r) => r.url.path.endsWith('/rpc/respond_group_invite'))
      .body) as Map<String, dynamic>;

  test('a row of the server becomes an invitation', () {
    final one = GroupInvite.fromJson(invite(fullName: 'Болд Б'))!;
    expect(one.groupName, 'Баасан гараг');
    expect(one.inviterName, 'bold');
    expect(one.members, 3);
    // A random username gives way to the person's own name.
    expect(
        GroupInvite.fromJson({
          ...invite(fullName: 'Болд Б'),
          'inviter_username': 'owl5pe82a6'
        })!
            .inviterName,
        'Болд Б');
    expect(GroupInvite.fromJson({...invite(), 'group_name': ' '})!.groupName,
        'Групп');
    expect(GroupInvite.fromJson({'group_id': _group}), isNull);
    expect(GroupInvite.fromJson('x'), isNull);
  });

  test('what the maker reads after adding people', () {
    expect(addedMembersText(2, 0), 'Гишүүн нэмэгдлээ');
    expect(addedMembersText(0, 1), 'Урилга илгээлээ. Зөвшөөрвөл группт орно.');
    expect(
        addedMembersText(2, 3), '2 гишүүн нэмэгдлээ, 3 хүнд урилга илгээлээ');
    expect(addedMembersText(0, 0), 'Урилга аль хэдийн илгээгдсэн байна');
  });

  testWidgets('no invitation: nothing is shown', (tester) async {
    invites = [];
    await mount(tester);
    expect(find.text('Группийн урилга'), findsNothing);
    expect(find.text('Chats'), findsOneWidget);
  });

  testWidgets('saying yes joins the group and opens it', (tester) async {
    await mount(tester);
    expect(find.text('Группийн урилга'), findsOneWidget);
    expect(find.text('Баасан гараг'), findsOneWidget);
    expect(find.text('bold урьсан · 3 гишүүн'), findsOneWidget);
    await tester.tap(find.text('Нэгдэх'));
    await tester.pumpAndSettle();
    expect(sent(), {'p_group': _group, 'p_accept': true});
    expect(joined, 1);
    expect(find.text('Room $_group Баасан гараг'), findsOneWidget);
  });

  testWidgets('saying no takes the row away and opens nothing', (tester) async {
    answer = 'declined';
    await mount(tester);
    await tester.tap(find.byTooltip('Татгалзах'));
    await tester.pumpAndSettle();
    expect(sent(), {'p_group': _group, 'p_accept': false});
    expect(find.text('Баасан гараг'), findsNothing);
    expect(find.text('Chats'), findsOneWidget);
    expect(joined, 0);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a group that can no longer be joined says so', (tester) async {
    answer = 'unavailable';
    await mount(tester);
    await tester.tap(find.text('Нэгдэх'));
    await tester.pumpAndSettle();
    expect(
        find.text('Энэ группт нэгдэх боломжгүй болсон байна.'), findsOneWidget);
    expect(find.text('Баасан гараг'), findsNothing);
    expect(joined, 0);
  });

  testWidgets('an answer that did not arrive leaves the invitation',
      (tester) async {
    answer = null;
    await mount(tester);
    await tester.tap(find.text('Нэгдэх'));
    await tester.pumpAndSettle();
    expect(find.text('Хариу илгээж чадсангүй. Дахин оролдоно уу.'),
        findsOneWidget);
    expect(find.text('Баасан гараг'), findsOneWidget);
    // The buttons work again.
    answer = 'joined';
    await tester.tap(find.text('Нэгдэх'));
    await tester.pumpAndSettle();
    expect(find.text('Room $_group Баасан гараг'), findsOneWidget);
  });

  testWidgets('the notice of an invitation opens the chat list',
      (tester) async {
    final router = GoRouter(initialLocation: '/notifications', routes: [
      GoRoute(
          path: '/notifications',
          builder: (_, __) => const NotificationsScreen()),
      GoRoute(
          path: '/dm', builder: (_, __) => const Scaffold(body: Text('Inbox'))),
    ]);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      router.dispose();
    });
    await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('группт урьлаа', findRichText: true));
    await tester.pumpAndSettle();
    expect(find.text('Inbox'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a second tap while the answer is on its way sends nothing',
      (tester) async {
    await mount(tester);
    await tester.tap(find.text('Нэгдэх'));
    await tester.tap(find.byTooltip('Татгалзах'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(
        requests.where((r) => r.url.path.endsWith('/rpc/respond_group_invite')),
        hasLength(1));
  });

  testWidgets('a long name on a narrow phone with large text fits',
      (tester) async {
    invites = [
      invite(
          name: 'Маш урт нэртэй группийн урилга энд байна шүү найзуудаа',
          members: 128)
    ];
    await mount(tester, size: const Size(320, 568), scale: 1.6);
    expect(find.text('Нэгдэх'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
