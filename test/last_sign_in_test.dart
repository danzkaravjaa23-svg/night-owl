import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/features/auth/services/auth_provider_settings.dart';
import 'package:night_owl_ub/features/auth/services/last_sign_in.dart';
import 'package:night_owl_ub/features/auth/widgets/auth_provider_options.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

AuthState _state(AuthChangeEvent event, {List<String> ways = const []}) =>
    AuthState(
        event,
        Session(
            accessToken: 'token',
            tokenType: 'bearer',
            user: User(
                id: 'a',
                appMetadata: {'providers': ways},
                userMetadata: const {},
                aud: 'authenticated',
                createdAt: '2026-12-24T00:00:00Z')));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('an attempt counts only once a session came', () async {
    await LastSignIn.trying('google');
    expect(await LastSignIn.read(), isNull);
    await LastSignIn.remember(const AuthState(AuthChangeEvent.signedOut, null));
    expect(await LastSignIn.read(), isNull);
    await LastSignIn.trying('apple'); // Google was closed, Apple worked.
    await LastSignIn.remember(_state(AuthChangeEvent.signedIn));
    expect(await LastSignIn.read(), 'apple');
    await LastSignIn.trying('google'); // Closed again: Apple stays.
    await LastSignIn.remember(_state(AuthChangeEvent.tokenRefreshed));
    expect(await LastSignIn.read(), 'apple');
  });

  test('someone signed in from before is known only with one way in', () async {
    await LastSignIn.remember(
        _state(AuthChangeEvent.initialSession, ways: ['email', 'google']));
    expect(await LastSignIn.read(), isNull);
    await LastSignIn.remember(
        _state(AuthChangeEvent.initialSession, ways: ['google']));
    expect(await LastSignIn.read(), 'google');
    await LastSignIn.remember(
        _state(AuthChangeEvent.initialSession, ways: ['apple']));
    expect(await LastSignIn.read(), 'google');
  });

  for (final (last, button) in [
    ('google', 'Google'),
    ('apple', 'Apple'),
    ('email', null),
    (null, null)
  ]) {
    testWidgets('the mark is on the right button: $last', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final semantics = tester.ensureSemantics();
      try {
        SharedPreferences.setMockInitialValues(
            {if (last != null) 'last_sign_in': last});
        final client = MockClient((_) async =>
            http.Response('{"external":{"google":true,"apple":true}}', 200));
        addTearDown(client.close);
        final tapped = <String>[];
        Widget option(String name) => OutlinedButton(
            onPressed: () => tapped.add(name), child: Text(name));
        await tester.pumpWidget(AuthProviderSettingsScope(
            settings: AuthProviderSettings(client: client),
            child: MaterialApp(
                home: Scaffold(
                    body: AuthProviderOptions(
                        googleButton: option('Google'),
                        appleButton: option('Apple'))))));
        await tester.pumpAndSettle();
        final mark = find.text('Сүүлд ашигласан');
        expect(mark, button == null ? findsNothing : findsOneWidget);
        for (final name in ['Google', 'Apple']) {
          // A screen reader says both with the button.
          expect(tester.getSemantics(find.text(name)).getSemanticsData().label,
              name == button ? 'Сүүлд ашигласан\n$name' : name);
        }
        if (button != null) {
          // Never in the way of a finger.
          await tester.tapAt(tester.getBottomLeft(mark) + const Offset(2, -1));
          expect(tapped, [button]);
        }
      } finally {
        semantics.dispose();
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
