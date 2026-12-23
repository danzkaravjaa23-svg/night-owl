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
const _incomingKey = ValueKey('dm-request-incoming');
const _outgoingKey = ValueKey('dm-request-outgoing');

http.Response _reply(http.Request request, Object? body, [int status = 200]) =>
    http.Response(jsonEncode(body), status,
        request: request,
        headers: {'content-type': 'application/json; charset=utf-8'});

Future<void> _pumpDm(WidgetTester tester,
    {Size size = const Size(390, 1000), double textScale = 1}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(routes: [
    GoRoute(path: '/', builder: (_, __) => const DmListScreen()),
  ]);
  addTearDown(router.dispose);
  // The list listens for live messages; no fixture opens a realtime stream.
  await tester.pumpWidget(ProviderScope(
      overrides: [
        instantInboxProvider.overrideWith((_) async => const []),
        myInstantsProvider.overrideWith((_) async => null),
        incomingMessagesProvider.overrideWith((_) => const Stream.empty())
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
  late List<Map<String, dynamic>> pendingRows;
  late String dmState;
  late bool failRequests;
  late List<String> relationshipTargets;
  late String username;
  late List<String> violations;
  late List<String> requestFilters;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    pendingRows = [];
    dmState = 'incoming';
    failRequests = false;
    relationshipTargets = [];
    username = 'fixture_friend';
    violations = [];
    requestFilters = [];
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
              {
                'partner_id': _partner,
                'partner_username': username,
                'partner_avatar_url': null,
                'partner_last_seen_at': null,
                'last_body': 'Сайн уу',
                'last_at': '2026-11-30T10:00:00Z',
                'last_sender_id': _partner,
                'unread_count': 1,
              }
            ]);
          }
          // Read with every load, like the chat state.
          if (path == '/rest/v1/rpc/my_chat_state' ||
              path == '/rest/v1/rpc/my_group_invites') {
            return _reply(request, const <Object>[]);
          }
          if (path == '/rest/v1/rpc/get_relationship') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            relationshipTargets.add(body['p_target'] as String);
            return _reply(request, {
              'following': false,
              'requested': false,
              'private': false,
              'can_view': true,
              'blocked': false,
              'dm_state': dmState,
            });
          }
          if (request.method != 'GET') {
            // Recorded, not thrown: the code under test swallows errors.
            violations.add('${request.method} $path');
            return _reply(request, {'message': 'read-only fixture'}, 405);
          }
          if (path == '/rest/v1/dm_requests') {
            requestFilters.add(request.url.queryParameters['or'] ?? '');
            return failRequests
                ? _reply(request, {'code': '500', 'message': 'Fixture'}, 500)
                : _reply(request, pendingRows);
          }
          return _reply(request, []);
        }));
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-password');
  });

  tearDown(() async => Supabase.instance.dispose());

  testWidgets('incoming request shows a "Хүсэлт" chip from get_relationship',
      (tester) async {
    pendingRows = [
      {'requester_id': _partner, 'target_id': _me, 'status': 'pending'}
    ];
    await _pumpDm(tester);
    expect(find.text('Сайн уу'), findsOneWidget);
    expect(find.byKey(_incomingKey), findsOneWidget);
    expect(find.text('Хүсэлт'), findsOneWidget);
    expect(find.byKey(_outgoingKey), findsNothing);
    expect(relationshipTargets, [_partner]);
    expect(requestFilters.single, contains('requester_id.eq.$_me'));
    expect(requestFilters.single, contains('target_id.eq.$_me'));
    expect(requestFilters.single, contains(_partner));
    expect(tester.takeException(), isNull);
    expect(violations, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('outgoing request shows "Хүлээгдэж буй"', (tester) async {
    pendingRows = [
      {'requester_id': _me, 'target_id': _partner, 'status': 'pending'}
    ];
    dmState = 'requested';
    await _pumpDm(tester);
    expect(find.byKey(_outgoingKey), findsOneWidget);
    expect(find.text('Хүлээгдэж буй'), findsOneWidget);
    expect(find.byKey(_incomingKey), findsNothing);
    expect(violations, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('no pending row means no relationship call and no chip',
      (tester) async {
    await _pumpDm(tester);
    expect(find.text('Сайн уу'), findsOneWidget);
    expect(relationshipTargets, isEmpty);
    expect(find.byKey(_incomingKey), findsNothing);
    expect(find.byKey(_outgoingKey), findsNothing);
    expect(violations, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a pending row the server already treats as accepted has no chip',
      (tester) async {
    pendingRows = [
      {'requester_id': _partner, 'target_id': _me, 'status': 'pending'}
    ];
    dmState = 'accepted'; // e.g. I follow the sender, so no approval is needed
    await _pumpDm(tester);
    expect(relationshipTargets, [_partner]);
    expect(find.byKey(_incomingKey), findsNothing);
    expect(violations, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('request lookup failure keeps the conversation without a chip',
      (tester) async {
    failRequests = true;
    await _pumpDm(tester);
    expect(find.text('Сайн уу'), findsOneWidget);
    expect(find.text('Ачаалж чадсангүй'), findsNothing);
    expect(find.byKey(_incomingKey), findsNothing);
    expect(tester.takeException(), isNull);
    expect(violations, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('chip disappears on refresh after the request is accepted',
      (tester) async {
    pendingRows = [
      {'requester_id': _partner, 'target_id': _me, 'status': 'pending'}
    ];
    await _pumpDm(tester);
    expect(find.byKey(_incomingKey), findsOneWidget);
    pendingRows = [];
    unawaited(tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator).first)
        .onRefresh());
    await tester.pumpAndSettle();
    expect(find.byKey(_incomingKey), findsNothing);
    expect(find.text('Сайн уу'), findsOneWidget);
    expect(violations, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  for (final incoming in [true, false]) {
    testWidgets(
        'long name keeps room next to the ${incoming ? 'incoming' : 'outgoing'} chip at 320px and 2x text',
        (tester) async {
      pendingRows = [
        incoming
            ? {'requester_id': _partner, 'target_id': _me, 'status': 'pending'}
            : {'requester_id': _me, 'target_id': _partner, 'status': 'pending'}
      ];
      dmState = incoming ? 'incoming' : 'requested';
      username = 'a_very_long_fixture_username_for_small_phones';
      await _pumpDm(tester, size: const Size(320, 900), textScale: 2);
      final chip = find.byKey(incoming ? _incomingKey : _outgoingKey);
      expect(chip, findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'no RenderFlex overflow');
      final name = tester.getRect(find.text(username));
      final chipRect = tester.getRect(chip);
      expect(name.width, greaterThanOrEqualTo(60),
          reason: 'the partner name must stay readable');
      expect(chipRect.left, greaterThanOrEqualTo(name.right));
      expect(chipRect.right, lessThanOrEqualTo(320 - 20));
      expect(violations, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
      'declined outgoing request still reads as waiting, like the thread',
      (tester) async {
    pendingRows = [
      {'requester_id': _me, 'target_id': _partner, 'status': 'declined'}
    ];
    dmState = 'requested'; // get_relationship keeps the sender waiting
    await _pumpDm(tester);
    expect(relationshipTargets, [_partner]);
    expect(find.byKey(_outgoingKey), findsOneWidget);
    expect(violations, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a declined incoming request needs no check and shows no chip',
      (tester) async {
    pendingRows = [
      {'requester_id': _partner, 'target_id': _me, 'status': 'declined'}
    ];
    await _pumpDm(tester);
    expect(relationshipTargets, isEmpty);
    expect(find.byKey(_incomingKey), findsNothing);
    expect(violations, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a failed refresh keeps the chip that was already shown',
      (tester) async {
    pendingRows = [
      {'requester_id': _partner, 'target_id': _me, 'status': 'pending'}
    ];
    await _pumpDm(tester);
    expect(find.byKey(_incomingKey), findsOneWidget);
    failRequests = true;
    unawaited(tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator).first)
        .onRefresh());
    await tester.pumpAndSettle();
    expect(find.text('Сайн уу'), findsOneWidget);
    expect(find.byKey(_incomingKey), findsOneWidget);
    expect(violations, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('screen readers hear the request and unread state once',
      (tester) async {
    final semantics = tester.ensureSemantics();
    pendingRows = [
      {'requester_id': _partner, 'target_id': _me, 'status': 'pending'}
    ];
    await _pumpDm(tester);
    expect(
        find.bySemanticsLabel(RegExp(
            '^Мессежийн хүсэлт, таны зөвшөөрлийг хүлээж байна, уншаагүй')),
        findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'(^|\n)Хүсэлт($|\n)')), findsNothing);
    semantics.dispose();
    expect(violations, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
