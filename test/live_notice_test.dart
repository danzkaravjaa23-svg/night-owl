import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/features/notifications/screens/notifications_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _me = '10000000-0000-4000-8000-000000000001';
const _host = '10000000-0000-4000-8000-000000000002';
const _live = '40000000-0000-4000-8000-000000000004';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<http.Request> requests;

  /// What active_lives answers for the host; null: the server fails.
  List<Map<String, dynamic>>? lives;
  late Map<String, dynamic> host;

  http.Response json(http.Request r, Object? body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          request: r,
          headers: {'content-type': 'application/json; charset=utf-8'});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    requests = [];
    lives = [];
    host = {'id': _host, 'username': 'bold'};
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
                'type': 'live',
                'is_read': true,
                'message': '${host['username']} live эхлүүллээ',
                'created_at': '2026-12-21T00:00:00Z',
                'profiles': host,
              }
            ]);
          }
          if (r.url.path.endsWith('/rpc/active_lives')) {
            return lives == null
                ? json(r, {'message': 'offline'}, 500)
                : json(r, lives);
          }
          return json(r, null);
        }));
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-only');
    requests.clear();
  });
  tearDown(() async => Supabase.instance.dispose());

  /// Opens the notices and taps the one that the host went live.
  Future<void> tapNotice(WidgetTester tester) async {
    final router = GoRouter(initialLocation: '/notifications', routes: [
      GoRoute(
          path: '/notifications',
          builder: (_, __) => const NotificationsScreen()),
      GoRoute(
          path: '/live/view/:id',
          builder: (_, s) =>
              Scaffold(body: Text('Live ${s.pathParameters['id']}'))),
      GoRoute(
          path: '/creator/:id',
          builder: (_, s) =>
              Scaffold(body: Text('Profile ${s.pathParameters['id']}'))),
    ]);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      router.dispose();
    });
    await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.sensors_rounded), findsOneWidget);
    await tester.tap(find.textContaining('live эхлүүллээ', findRichText: true));
    await tester.pumpAndSettle();
  }

  testWidgets('the notice opens the live while it is on', (tester) async {
    lives = [
      {
        'id': _live,
        'user_id': _host,
        'username': 'bold',
        'avatar_url': null,
        'viewer_count': 3,
        'started_at': '2026-12-21T00:00:00Z',
      }
    ];
    await tapNotice(tester);
    expect(find.text('Live $_live'), findsOneWidget);
    // Only the host's live is asked for.
    expect(
        jsonDecode(requests
            .singleWhere((r) => r.url.path.endsWith('/rpc/active_lives'))
            .body),
        {'p_user': _host});
  });

  testWidgets('somebody without a username goes by their own name',
      (tester) async {
    host = {'id': _host, 'username': 'sr6rbkd4yk', 'full_name': 'Bold'};
    await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: NotificationsScreen())));
    await tester.pumpAndSettle();
    expect(find.text('Bold live эхлүүллээ'), findsOneWidget);
    expect(
        requests
            .firstWhere((r) => r.url.path.endsWith('/notifications'))
            .url
            .queryParameters['select'],
        contains('full_name'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a live that is over opens the profile instead', (tester) async {
    await tapNotice(tester);
    expect(find.text('Profile $_host'), findsOneWidget);
  });

  testWidgets('no answer: it says so and the notice stays', (tester) async {
    lives = null;
    await tapNotice(tester);
    expect(find.text('Live-ийг нээж чадсангүй — дахин оролдоно уу'),
        findsOneWidget);
    expect(find.textContaining('live эхлүүллээ', findRichText: true),
        findsOneWidget);
    expect(find.textContaining('Profile'), findsNothing);
  });
}
