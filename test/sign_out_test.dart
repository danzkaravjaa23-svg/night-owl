import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/router/app_router.dart';
import 'package:night_owl_ub/core/services/supabase_service.dart';
import 'package:night_owl_ub/core/utils/auth_return.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/profile/screens/settings_screen.dart';
import 'package:night_owl_ub/models/user_profile.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('only somebody whose session ended is brought back to their page', () {
    addTearDown(() => AuthReturn.leaving = false);
    final profile = Uri.parse('/profile');
    expect(AppRoutes.guestRedirect(Uri.parse('/explore')), isNull);
    expect(AppRoutes.guestRedirect(profile), '/auth?next=%2Fprofile');
    AuthReturn.leaving = true;
    expect(AppRoutes.guestRedirect(profile), '/auth');
  });

  testWidgets('signing out without a network ends on the sign-in page',
      (tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      await Supabase.initialize(
          url: 'https://fixture.example.test',
          anonKey: 'fixture-public-key',
          debug: false,
          httpClient: MockClient((_) async => throw http.ClientException('off')),
          authOptions: const FlutterAuthClientOptions(
              autoRefreshToken: false,
              detectSessionInUri: false,
              localStorage: EmptyLocalStorage()));
      final claims = base64Url
          .encode(utf8.encode(jsonEncode({
            'sub': 'me',
            'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600
          })))
          .replaceAll('=', '');
      await Supabase.instance.client.auth.setInitialSession(jsonEncode({
        'access_token': 'x.$claims.x',
        'refresh_token': 'r',
        'expires_in': 3600,
        'token_type': 'bearer',
        'user': {
          'id': 'me',
          'aud': 'authenticated',
          'created_at': '2026-12-23T00:00:00Z'
        }
      }));
    });
    addTearDown(() => Supabase.instance.dispose());
    // The key could not be renewed: somebody who is signed in is not told
    // that a sign-in link is bad.
    await tester.runAsync(() async {
      final events = SupabaseService.authStream.listen((_) {});
      Supabase.instance.client.auth
          // ignore: invalid_use_of_internal_member
          .notifyException(AuthRetryableFetchException());
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await events.cancel();
    });
    expect(authCallbackError.value, isNull);
    final router = GoRouter(initialLocation: '/settings', routes: [
      GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
      GoRoute(
          path: '/auth',
          builder: (_, __) => const Scaffold(body: Text('Sign-in page'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(overrides: [
      sessionUserIdProvider.overrideWith((ref) => 'me'),
      authUserProvider.overrideWith((ref) => const Stream.empty()),
      currentProfileProvider.overrideWith(
          (ref) async => UserProfile(id: 'me', username: 'me')),
    ], child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Гарах'));
    await tester.tap(find.text('Гарах'));
    await tester.pump();
    for (var i = 0; i < 20 && find.text('Sign-in page').evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('Sign-in page'), findsOneWidget);
    expect(find.textContaining('Гарч чадсангүй'), findsNothing);
    expect(AuthReturn.leaving, isFalse);
  });
}
