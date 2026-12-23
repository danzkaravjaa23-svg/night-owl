// The switches for push notices by kind: what is saved, and what a refusal
// leaves behind.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/widgets/settings_rows.dart';
import 'package:night_owl_ub/features/notifications/notice_kinds_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _me = '10000000-0000-0000-0000-000000000001';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<Map<String, dynamic>> saved;
  var refuse = false;

  http.Response json(http.Request r, Object? body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          request: r, headers: {'content-type': 'application/json'});

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    saved = [];
    refuse = false;
    await Supabase.initialize(
        url: 'https://fixture.example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((r) async {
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
          if (r.method == 'GET') {
            return json(r, {
              'off': ['like']
            });
          }
          if (refuse) return json(r, {'message': 'offline'}, 500);
          saved.add(jsonDecode(r.body) as Map<String, dynamic>);
          return json(r, null, 201);
        }));
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-only');
  });
  tearDown(() async => Supabase.instance.dispose());

  testWidgets('kinds are switched one by one; a refusal is said and undone',
      (tester) async {
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: NoticeKindsSheet())));
    await tester.pumpAndSettle();
    bool on(String kind) => tester
        .widget<SettingsSwitch>(find.descendant(
            of: find.byKey(ValueKey('notice-$kind')),
            matching: find.byType(SettingsSwitch)))
        .value;
    expect(on('like'), isFalse);
    expect(on('comment'), isTrue);

    await tester.tap(find.byKey(const ValueKey('notice-comment')));
    await tester.pumpAndSettle();
    expect(on('comment'), isFalse);
    expect(saved.single['user_id'], _me);
    expect(saved.single['off'], unorderedEquals(['like', 'comment', 'mention']));

    refuse = true;
    await tester.tap(find.byKey(const ValueKey('notice-like')));
    await tester.pumpAndSettle();
    expect(on('like'), isFalse);
    expect(find.text('Тохиргоо хадгалж чадсангүй'), findsOneWidget);
  });
}
