import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/features/dm/screens/dm_thread_screen.dart';

const _me = '10000000-0000-0000-0000-000000000001';
const _peer = '10000000-0000-0000-0000-000000000003';
const _message = '30000000-0000-0000-0000-000000000001';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<Map<String, dynamic>> pinCalls;
  Map<String, dynamic>? pinned;
  var mine = false;

  http.Response json(http.Request request, Object? body) =>
      http.Response(jsonEncode(body), 200,
          request: request, headers: {'content-type': 'application/json'});

  http.Response reply(http.Request request) {
    final path = request.url.path;
    if (path.endsWith('/profiles')) {
      return json(request, {'id': _peer, 'username': 'peer'});
    }
    if (path.endsWith('/get_relationship')) {
      return json(request, {'dm_state': 'accepted', 'can_view': true});
    }
    if (path.endsWith('/messages') && request.method == 'GET') {
      return json(request, [
        {
          'id': _message,
          'sender_id': mine ? _me : _peer,
          'receiver_id': mine ? _peer : _me,
          'body': 'meet at nine',
          'created_at': '2026-10-20T00:00:00Z',
        }
      ]);
    }
    if (path.endsWith('/rpc/chat_pinned_message')) {
      return json(request, pinned);
    }
    if (path.endsWith('/rpc/unsend_message')) {
      pinned = null; // the server drops the pin with the message
      return json(request, null);
    }
    if (path.endsWith('/rpc/pin_chat_message')) {
      final call = jsonDecode(request.body) as Map<String, dynamic>;
      pinCalls.add(call);
      pinned = call['p_pinned'] == true
          ? {
              'id': call['p_message'],
              'body': 'meet at nine',
              'has_photo': false
            }
          : null;
      return json(request, null);
    }
    return json(request, null);
  }

  Future<void> render(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() async => tester.pumpWidget(const SizedBox()));
    await tester.pumpWidget(const ProviderScope(
        child: MaterialApp(home: DmThreadScreen(threadId: _peer))));
    await tester.pumpAndSettle();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    pinCalls = [];
    pinned = null;
    mine = false;
    await Supabase.initialize(
        url: 'https://fixture.example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((request) async {
          if (request.url.path == '/auth/v1/token') {
            final payload = base64Url
                .encode(utf8.encode(jsonEncode({
                  'sub': _me,
                  'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
                })))
                .replaceAll('=', '');
            return json(request, {
              'access_token': 'fixture.$payload.fixture',
              'refresh_token': 'fixture-refresh',
              'token_type': 'bearer',
              'expires_in': 3600,
              'user': {
                'id': _me,
                'aud': 'authenticated',
                'created_at': '2026-10-20T00:00:00Z'
              },
            });
          }
          return reply(request);
        }));
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-password');
  });

  tearDown(() async => Supabase.instance.dispose());

  testWidgets('a message can be pinned from its menu and unpinned from the bar',
      (tester) async {
    await render(tester);
    final bar = find.byKey(const ValueKey('pinned-message-bar'));
    expect(bar, findsNothing);

    await tester.longPress(find.text('meet at nine'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pin-message')));
    await tester.pumpAndSettle();
    expect(pinCalls.single, {'p_message': _message, 'p_pinned': true});
    expect(bar, findsOneWidget);
    expect(find.text('Pin хийсэн мессеж'), findsOneWidget);

    // Tapping the bar finds the message without errors.
    await tester.tap(bar);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('Pin-ийг болиулах'));
    await tester.pumpAndSettle();
    expect(pinCalls.last, {'p_message': _message, 'p_pinned': false});
    expect(bar, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a pin made by the other person shows when the chat opens',
      (tester) async {
    pinned = {'id': _message, 'body': 'meet at nine', 'has_photo': false};
    await render(tester);
    expect(find.byKey(const ValueKey('pinned-message-bar')), findsOneWidget);
    // The offer to paste a picture needs a copied picture; none here.
    expect(find.byKey(const ValueKey('paste-photo-offer')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('unsending the pinned message removes its bar at once',
      (tester) async {
    mine = true;
    pinned = {'id': _message, 'body': 'meet at nine', 'has_photo': false};
    await render(tester);
    final bar = find.byKey(const ValueKey('pinned-message-bar'));
    expect(bar, findsOneWidget);

    await tester.longPress(find.text('meet at nine').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('unsend-message')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(bar, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
