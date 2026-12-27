import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/shell/main_shell.dart';
import 'package:night_owl_ub/models/user_profile.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// "+" offers a new place to an admin and to nobody else.
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    await Supabase.initialize(
        url: 'https://fixture.example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((r) async => http.Response('[]', 200,
            request: r, headers: {'content-type': 'application/json'})));
  });
  tearDown(() => Supabase.instance.dispose());

  for (final (who, admin, banned) in [
    ('an admin', true, false),
    ('somebody else', false, false),
    ('a banned admin', true, true),
  ]) {
    testWidgets('$who opens "+"', (tester) async {
      tester.view.physicalSize = const Size(390, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final router = GoRouter(initialLocation: '/feed', routes: [
        ShellRoute(builder: (_, __, child) => MainShell(child: child), routes: [
          GoRoute(path: '/feed', builder: (_, __) => const Scaffold()),
        ]),
        GoRoute(
            path: '/venue/edit',
            builder: (_, s) => Scaffold(body: Text('${s.uri}'))),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(overrides: [
        sessionUserIdProvider.overrideWithValue('me'),
        currentProfileProvider.overrideWith((_) async =>
            UserProfile(id: 'me', isAdmin: admin, isBanned: banned)),
      ], child: MaterialApp.router(routerConfig: router)));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Шинээр үүсгэх'));
      await tester.pumpAndSettle();
      expect(find.text('Эвент'), findsOneWidget);
      final place = find.text('Газар');
      if (admin && !banned) {
        await tester.tap(place);
        await tester.pumpAndSettle();
        expect(find.text('/venue/edit?new=1'), findsOneWidget);
      } else {
        expect(place, findsNothing);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
