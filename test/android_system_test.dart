import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/router/app_router.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/features/auth/screens/auth_landing_screen.dart';
import 'package:night_owl_ub/features/auth/screens/login_screen.dart';
import 'package:night_owl_ub/features/auth/services/auth_provider_settings.dart';
import 'package:night_owl_ub/features/auth/widgets/auth_provider_options.dart';
import 'package:night_owl_ub/features/calls/widgets/call_layer.dart';
import 'package:night_owl_ub/main.dart' show NightOwlApp;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// The app as main.dart puts it together: the bars of the phone around it, and
/// a phone that is unfolded.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({'theme_mode': 'light'});
    await Supabase.initialize(
        url: 'https://fixture.example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((request) async =>
            http.Response('[]', 200, request: request)));
  });
  tearDown(() => AppColors.isDarkMode = true);
  tearDownAll(() => Supabase.instance.dispose());

  /// Signing in, by day: a page that leaves the bars to the app.
  Future<void> openSignIn(WidgetTester tester) async {
    tester.view.physicalSize = const Size(411, 891);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = tester.view.viewPadding = FakeViewPadding.zero;
    addTearDown(tester.view.reset);
    final settings = MockClient((request) async => http.Response(
        jsonEncode({
          'external': {'google': true, 'apple': false}
        }),
        200,
        request: request));
    addTearDown(settings.close);
    await tester.pumpWidget(AuthProviderSettingsScope(
        settings: AuthProviderSettings(client: settings),
        child: const ProviderScope(child: NightOwlApp())));
    await tester.pump(const Duration(milliseconds: 1900)); // the first page
    await tester.pump(const Duration(seconds: 1));
    GoRouter.of(tester.element(find.byType(AuthLandingScreen)))
        .go(AppRoutes.login);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(LoginScreen), findsOneWidget);
  }

  testWidgets('by day the buttons of an old phone stand on the page\'s colour',
      (tester) async {
    Color? bar() => SystemChrome.latestStyle?.systemNavigationBarColor;
    await openSignIn(tester);
    // Android 8 and 9: the app ends above them.
    expect(bar(), AppColors.bgBaseLight);
    // Later ones: it goes on under them.
    tester.view.padding =
        tester.view.viewPadding = const FakeViewPadding(bottom: 48);
    await tester.pump();
    expect(bar(), Colors.transparent);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a phone that is unfolded keeps its call', (tester) async {
    await openSignIn(tester);
    final calls = tester.state(find.byType(CallLayer));
    for (final width in [700.0, 411.0]) {
      tester.view.physicalSize = Size(width, 891);
      await tester.pump();
      expect(tester.state(find.byType(CallLayer)), same(calls),
          reason: 'anew, it would end the call that is going on');
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
