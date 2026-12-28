import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/constants/community_rules.dart';
import 'package:night_owl_ub/core/router/app_router.dart';
import 'package:night_owl_ub/features/auth/screens/auth_landing_screen.dart';
import 'package:night_owl_ub/features/auth/screens/second_step_screen.dart';
import 'package:night_owl_ub/features/auth/screens/two_step_screen.dart';
import 'package:night_owl_ub/features/auth/services/second_step.dart';
import 'package:night_owl_ub/features/feed/screens/feed_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Map<String, dynamic> _factor(String id, {String status = 'verified'}) => {
      'id': id,
      'friendly_name': id,
      'factor_type': 'totp',
      'status': status,
      'created_at': '2026-12-28T00:00:00Z',
      'updated_at': '2026-12-28T00:00:00Z',
    };

Map<String, dynamic> _user(List<Map<String, dynamic>> factors) => {
      'id': 'the-admin',
      'aud': 'authenticated',
      'created_at': '2026-11-07T00:00:00Z',
      'factors': factors,
      'user_metadata': {
        'setup_complete': true,
        ...CommunityRules.acceptance(DateTime.utc(2026, 12, 1)),
      },
    };

Map<String, dynamic> _session(String aal, List<Map<String, dynamic>> factors) {
  final payload = base64Url
      .encode(utf8.encode(jsonEncode({
        'sub': 'the-admin',
        'aal': aal,
        'amr': [
          {'method': 'password', 'timestamp': 1}
        ],
        'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
      })))
      .replaceAll('=', '');
  return {
    'access_token': 'fixture.$payload.fixture',
    'refresh_token': 'fixture-refresh',
    'token_type': 'bearer',
    'expires_in': 3600,
    'user': _user(factors),
  };
}

/// An authenticator without a server.
class _Step extends SecondStep {
  final factors = <Factor>[];
  final removed = <String>[];
  var begun = 0;
  @override
  Future<List<Factor>> phones() async => [...factors];
  @override
  Future<({String id, String secret, String uri})> begin() async => (
        id: 'phone-${++begun}',
        secret: 'SECRET$begun',
        uri: 'otpauth://totp/x?secret=SECRET$begun'
      );
  @override
  Future<void> confirm(String id, String code) async {
    if (code != '123456') {
      throw const AuthException('wrong', code: 'mfa_verification_failed');
    }
    factors.add(Factor.fromJson(_factor(id)));
  }

  @override
  Future<void> remove(String id) async {
    removed.add(id);
    factors.removeWhere((factor) => factor.id == id);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final verified = <String>[]; // which phone was asked
  final both = [_factor('old-phone'), _factor('new-phone')];

  http.Response json(http.Request request, Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          request: request,
          headers: {'content-type': 'application/json; charset=utf-8'});

  Future<http.Response> server(http.Request request) async {
    final path = request.url.path;
    if (path == '/auth/v1/token') return json(request, _session('aal1', both));
    if (path == '/auth/v1/logout') {
      return http.Response('', 204, request: request);
    }
    if (path.endsWith('/challenge')) {
      return json(request, {'id': 'challenge', 'expires_at': 1900000000});
    }
    if (path.endsWith('/verify')) {
      verified.add(path.split('/')[4]);
      return (jsonDecode(request.body) as Map)['code'] == '654321' &&
              path.contains('new-phone')
          ? json(request, _session('aal2', both))
          : json(
              request,
              {'error_code': 'mfa_verification_failed', 'msg': 'Invalid TOTP'},
              422);
    }
    return json(request, []);
  }

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
        url: 'https://fixture.example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient(server));
  });
  setUp(() {
    verified.clear();
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => Supabase.instance.client.auth.signOut());
  tearDownAll(() => Supabase.instance.dispose());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 80));
    }
  }

  test('a sign-in waits only while a phone is in use and the code is missing',
      () {
    Session? of(String aal, List<Map<String, dynamic>> factors) =>
        Session.fromJson(_session(aal, factors));
    expect(SecondStep.waitsFor(null), isFalse);
    expect(SecondStep.waitsFor(of('aal1', [])), isFalse);
    expect(
        SecondStep.waitsFor(
            of('aal1', [_factor('begun', status: 'unverified')])),
        isFalse);
    expect(SecondStep.waitsFor(of('aal1', both)), isTrue);
    expect(SecondStep.waitsFor(of('aal2', both)), isFalse);
  });

  test('the router hears that the code was given', () async {
    final events = StreamController<AuthState>.broadcast(sync: true);
    final gate = AuthGate(authStream: events.stream);
    addTearDown(gate.dispose);
    addTearDown(events.close);
    var news = 0;
    gate.addListener(() => news++);
    void say(AuthChangeEvent event, String aal) =>
        events.add(AuthState(event, Session.fromJson(_session(aal, both))));
    say(AuthChangeEvent.initialSession, 'aal1');
    expect(news, 1);
    say(AuthChangeEvent.tokenRefreshed, 'aal1');
    expect(news, 1);
    say(AuthChangeEvent.mfaChallengeVerified, 'aal2');
    expect(news, 2);
  });

  testWidgets('nothing of the app opens before the code', (tester) async {
    tester.view.physicalSize = const Size(411, 891);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => Supabase.instance.client.auth
        .signInWithPassword(email: 'admin@example.test', password: 'fixture'));
    await tester.pumpWidget(ProviderScope(
        child: Consumer(
            builder: (context, ref, _) => MaterialApp.router(
                routerConfig: ref.watch(appRouterProvider)))));
    await tester.pump(const Duration(milliseconds: 1900));
    await settle(tester);
    expect(find.byType(SecondStepScreen), findsOneWidget);
    // Nor by a link.
    final router =
        ProviderScope.containerOf(tester.element(find.byType(SecondStepScreen)))
            .read(appRouterProvider);
    router.go(AppRoutes.adminPanel);
    await settle(tester);
    expect(find.byType(SecondStepScreen), findsOneWidget);

    final field = find.byKey(const ValueKey('second-step-code'));
    Future<void> give(String code) async {
      await tester.enterText(field, code);
      await tester.tap(find.byKey(const ValueKey('second-step-pass')));
      await settle(tester);
    }

    await give('123');
    expect(find.textContaining('бүтнээр нь'), findsOneWidget);
    expect(verified, isEmpty);
    await give('111111');
    expect(find.textContaining('Код буруу'), findsOneWidget);
    expect(verified, ['old-phone', 'new-phone'],
        reason: 'the code may be of either phone');
    await give('654321');
    expect(find.byType(SecondStepScreen), findsNothing);
    expect(find.byType(FeedScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('without the phone one can go back to the sign-in',
      (tester) async {
    await tester.runAsync(() => Supabase.instance.client.auth
        .signInWithPassword(email: 'admin@example.test', password: 'fixture'));
    await tester.pumpWidget(ProviderScope(
        child: Consumer(
            builder: (context, ref, _) => MaterialApp.router(
                routerConfig: ref.watch(appRouterProvider)))));
    await tester.pump(const Duration(milliseconds: 1900));
    await settle(tester);
    final leave = find.byKey(const ValueKey('second-step-leave'));
    await tester.ensureVisible(leave);
    await tester.tap(leave);
    await settle(tester);
    expect(Supabase.instance.client.auth.currentUser, isNull);
    expect(find.byType(AuthLandingScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('it is switched on, a second phone added, and off again',
      (tester) async {
    tester.view.physicalSize = const Size(360, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final step = _Step();
    await tester.pumpWidget(ProviderScope(
        overrides: [secondStepProvider.overrideWithValue(step)],
        child: const MaterialApp(home: TwoStepScreen())));
    await tester.pumpAndSettle();
    expect(find.text('Унтраалттай'), findsOneWidget);

    Future<void> add(String code) async {
      await tester.enterText(find.byKey(const ValueKey('two-step-code')), code);
      await tester
          .ensureVisible(find.byKey(const ValueKey('two-step-confirm')));
      await tester.tap(find.byKey(const ValueKey('two-step-confirm')));
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byKey(const ValueKey('two-step-add')));
    await tester.pumpAndSettle();
    expect(find.text('SECRET1'), findsOneWidget);
    await add('000000');
    expect(find.textContaining('Код буруу'), findsOneWidget);
    expect(step.factors, isEmpty);
    await add('123456');
    expect(find.text('Асаалттай'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('two-step-add')));
    await tester.pumpAndSettle();
    await add('123456');
    expect(find.byKey(const ValueKey('two-step-phone-1')), findsOneWidget);

    for (final left in [1, 0]) {
      await tester.tap(find.byKey(const ValueKey('two-step-phone-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('two-step-remove-confirm')));
      await tester.pumpAndSettle();
      expect(step.factors, hasLength(left));
    }
    expect(find.text('Унтраалттай'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
