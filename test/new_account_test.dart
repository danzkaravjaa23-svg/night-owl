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
import 'package:night_owl_ub/core/constants/app_constants.dart';
import 'package:night_owl_ub/core/constants/community_rules.dart';
import 'package:night_owl_ub/core/router/app_router.dart';
import 'package:night_owl_ub/core/router/zoom_page.dart';
import 'package:night_owl_ub/features/auth/screens/auth_landing_screen.dart';
import 'package:night_owl_ub/features/auth/screens/email_code_screen.dart';
import 'package:night_owl_ub/features/auth/screens/login_screen.dart';
import 'package:night_owl_ub/features/auth/screens/register_screen.dart';
import 'package:night_owl_ub/features/auth/screens/setup_screen.dart';
import 'package:night_owl_ub/features/auth/services/auth_provider_settings.dart';
import 'package:night_owl_ub/features/auth/services/waiting_code.dart';
import 'package:night_owl_ub/features/auth/widgets/auth_provider_options.dart';
import 'package:night_owl_ub/features/feed/screens/post_detail_screen.dart';
import 'package:night_owl_ub/features/onboarding/screens/onboarding_screen.dart';
import 'package:night_owl_ub/features/profile/screens/delete_account_screen.dart';

/// Signing up through the app's own router: the code of the mail, the intro,
/// the profile. And who does not see the intro.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const code = '24680135'; // the server may ask for more than six digits
  final requests = <http.Request>[];
  var confirmed = true;
  var tooEarly = false;
  var taken = false; // the address was confirmed somewhere else

  http.Response json(http.Request request, Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          request: request,
          headers: {'content-type': 'application/json; charset=utf-8'});
  Map<String, dynamic> user(String id, [Map<String, dynamic>? metadata]) => {
        'id': id,
        'aud': 'authenticated',
        'created_at': '2026-12-27T00:00:00Z',
        'user_metadata': metadata ??
            {
              'full_name': 'Fixture Owl',
              ...CommunityRules.acceptance(DateTime.utc(2026, 12, 27)),
            },
      };
  Map<String, dynamic> session(Map<String, dynamic> owner) {
    final payload = base64Url
        .encode(utf8.encode(jsonEncode({
          'sub': owner['id'],
          'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
        })))
        .replaceAll('=', '');
    return {
      'access_token': 'fixture.$payload.fixture',
      'refresh_token': 'fixture-refresh',
      'token_type': 'bearer',
      'expires_in': 3600,
      'user': owner,
    };
  }

  Future<http.Response> server(http.Request request) async {
    requests.add(request);
    final sent = request.body.isEmpty
        ? const <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;
    switch (request.url.path) {
      case '/auth/v1/signup':
        return tooEarly
            ? json(
                request,
                {
                  'error_code': 'over_email_send_rate_limit',
                  'msg': 'For security purposes, you can only request this '
                      'after 51 seconds.'
                },
                429)
            : json(request, {
                ...user('new-by-mail'),
                if (taken) 'identities': <Object>[],
              });
      case '/auth/v1/verify':
        return sent['token'] == code
            ? json(request, session(user('new-by-mail')))
            : json(
                request,
                {
                  'error_code': 'otp_expired',
                  'msg': 'Token has expired or is invalid'
                },
                403);
      case '/auth/v1/token':
        if (!confirmed) {
          return json(
              request,
              {'error_code': 'email_not_confirmed', 'msg': 'Email not confirmed'},
              400);
        }
        return json(
            request,
            session(sent.containsKey('id_token')
                ? user('new-by-google', const {'full_name': 'Fixture Owl'})
                : user('long-here', {
                    'setup_complete': true,
                    ...CommunityRules.acceptance(DateTime.utc(2026, 12, 1)),
                  })));
      case '/auth/v1/user':
        return json(
            request, {'error_code': 'same_password', 'msg': 'Same'}, 422);
      case '/auth/v1/logout':
        return http.Response('', 204, request: request);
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
  setUp(() async {
    confirmed = true;
    tooEarly = false;
    taken = false;
    SharedPreferences.setMockInitialValues({});
    await AuthGate.restore();
    requests.clear();
  });
  tearDown(() => Supabase.instance.client.auth.signOut());
  tearDownAll(() => Supabase.instance.dispose());

  /// Lets the fixture server answer and the pages change.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 80));
    }
  }

  Future<void> openApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(411, 891);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = MockClient((request) async => json(request, {
          'external': {'google': true, 'apple': false}
        }));
    addTearDown(settings.close);
    await tester.pumpWidget(AuthProviderSettingsScope(
        settings: AuthProviderSettings(client: settings),
        child: ProviderScope(
            child: Consumer(
                builder: (context, ref, _) => MaterialApp.router(
                    routerConfig: ref.watch(appRouterProvider))))));
    await tester.pump(const Duration(milliseconds: 1900)); // the first page
    await settle(tester);
  }

  Future<void> press(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await settle(tester);
  }

  Future<void> signUp(WidgetTester tester) async {
    await press(tester, find.text('Шинээр бүртгүүлэх'));
    for (final (i, text)
        in ['Fixture Owl', 'fixture@example.test', 'fixture-password'].indexed) {
      await tester.enterText(find.byType(TextFormField).at(i), text);
    }
    await press(
        tester, find.byKey(const ValueKey('register-community-agreement')));
    await press(tester, find.text('Бүртгэл үүсгэх'));
  }

  final field = find.byKey(const ValueKey('email-code'));
  final confirm = find.byKey(const ValueKey('email-code-confirm'));
  final again = find.byKey(const ValueKey('email-code-again'));
  Iterable<http.Request> to(String path) =>
      requests.where((r) => r.url.path == '/auth/v1/$path');

  testWidgets('by mail: the code, the intro, then the profile', (tester) async {
    await openApp(tester);
    expect(find.byType(OnboardingScreen), findsNothing,
        reason: 'the intro waits for an account');
    await signUp(tester);
    expect(find.byType(EmailCodeScreen), findsOneWidget);
    expect(find.textContaining('fixture@example.test'), findsWidgets);

    // Too short: nothing is asked of the server.
    await tester.enterText(field, '123');
    await press(tester, confirm);
    expect(find.textContaining('бүтнээр нь'), findsOneWidget);
    expect(to('verify'), isEmpty);

    await tester.enterText(field, '111111');
    await press(tester, confirm);
    expect(find.textContaining('Код буруу'), findsOneWidget);
    expect(find.byType(EmailCodeScreen), findsOneWidget);

    // As it is pasted out of a mail.
    await tester.enterText(field, ' 2468 0135 ');
    // The password goes through a client of its own.
    await http.runWithClient(
        () => press(tester, confirm), () => MockClient(server));
    expect(jsonDecode(to('verify').last.body),
        containsPair('email', 'fixture@example.test'));
    expect(jsonDecode(to('verify').last.body), containsPair('type', 'signup'));
    expect(jsonDecode(to('user').single.body),
        {'password': 'fixture-password'},
        reason: 'the password of this person counts, not an older one');

    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(find.byType(RegisterScreen), findsNothing);
    expect(find.text('Алгасах'), findsNothing);
    await press(tester, find.text('Үргэлжлүүлэх'));
    expect(find.byType(SetupScreen), findsNothing);
    await press(tester, find.text('Үргэлжлүүлэх'));
    await press(tester, find.text('Эхлэх'));
    expect(find.byType(SetupScreen), findsOneWidget);
    expect(find.byType(OnboardingScreen), findsNothing);

    // Closed before the profile was made: the intro does not come again.
    await AuthGate.restore();
    expect(authGate.needsSetup, isTrue);
    expect(authGate.needsIntro, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('by Google: the intro comes first as well', (tester) async {
    await openApp(tester);
    await tester.runAsync(() => Supabase.instance.client.auth
        .signInWithIdToken(provider: OAuthProvider.google, idToken: 'fixture'));
    await settle(tester);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(authGate.needsIntro, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a guest who signs in from a page comes back to it',
      (tester) async {
    await openApp(tester);
    final router = GoRouter.of(tester.element(find.byType(AuthLandingScreen)));
    router.go(AppRoutes.deleteAccount); // any page that a guest may see
    await settle(tester);
    router
        .push('${AppRoutes.authLanding}?next=${AppRoutes.deleteAccount}')
        .ignore();
    await settle(tester);
    expect(find.byType(AuthLandingScreen), findsOneWidget);
    // As Google and Apple do: the page itself leads nowhere.
    await tester.runAsync(() => Supabase.instance.client.auth
        .signInWithPassword(
            email: 'long@example.test', password: 'fixture-password'));
    await settle(tester);
    expect(find.byType(AuthLandingScreen), findsNothing);
    expect(find.byType(DeleteAccountScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a post opened from its tile stays when the sign-in is renewed',
      (tester) async {
    await openApp(tester);
    final router = GoRouter.of(tester.element(find.byType(AuthLandingScreen)));
    router.go(AppRoutes.deleteAccount); // a quiet page to start from
    await tester.runAsync(() => Supabase.instance.client.auth
        .signInWithPassword(
            email: 'long@example.test', password: 'fixture-password'));
    await settle(tester);
    var closed = false;
    router
        .push('/post/fixture',
            extra: const ZoomFrom(
                tile: Rect.fromLTWH(0, 200, 130, 170),
                // Stays offline: the answer to its signing is of no use.
                photo: '${AppConstants.backendUrl}/storage/v1/object/public/'
                    'posts/fixture/photo.jpg'))
        .then((_) => closed = true)
        .ignore();
    await settle(tester);
    final page = find.byType(PostDetailScreen);
    final before = tester.state(page);
    await tester
        .runAsync(() => Supabase.instance.client.auth.refreshSession());
    await settle(tester);
    expect(tester.state(page), same(before),
        reason: 'another page would have lost a half-written comment');
    router.pop();
    await settle(tester);
    expect(page, findsNothing);
    expect(closed, isTrue, reason: 'a short video under it waits for this');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('an account with a profile never sees the intro', () async {
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'long@example.test', password: 'fixture-password');
    expect(authGate.needsSetup, isFalse);
    expect(authGate.needsIntro, isFalse);
  });

  testWidgets('Back leads to the filled form, and from there to the code again',
      (tester) async {
    await openApp(tester);
    await signUp(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(EmailCodeScreen), findsNothing);
    expect(find.byType(RegisterScreen), findsOneWidget);
    expect(find.text('fixture@example.test'), findsOneWidget);
    // Within a minute the server sends no second mail: the first code counts.
    tooEarly = true;
    await press(tester, find.text('Бүртгэл үүсгэх'));
    expect(find.byType(EmailCodeScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a new code, and one asked for too early', (tester) async {
    await openApp(tester);
    await signUp(tester);
    await tester.enterText(field, '111111');
    await press(tester, again);
    expect(to('signup'), hasLength(2));
    expect(jsonDecode(to('signup').last.body),
        containsPair('email', 'fixture@example.test'));
    expect(find.textContaining('Шинэ код илгээлээ'), findsOneWidget);
    expect(find.text('111111'), findsNothing);
    tooEarly = true;
    await tester.enterText(field, '222222');
    await press(tester, again);
    ScaffoldMessenger.of(tester.element(field)).removeCurrentSnackBar();
    await settle(tester);
    expect(find.textContaining('Минутын дараа'), findsOneWidget);
    expect(find.text('222222'), findsOneWidget,
        reason: 'the code that was sent still counts');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('no new code is promised to an address that is confirmed by now',
      (tester) async {
    await openApp(tester);
    await signUp(tester);
    taken = true;
    await press(tester, again);
    expect(find.textContaining('Шинэ код илгээлээ'), findsNothing);
    expect(find.textContaining('Нэвтрэх эсвэл нууц үгээ сэргээнэ үү'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('signing in before the code was typed asks for the code',
      (tester) async {
    confirmed = false;
    await openApp(tester);
    await press(tester, find.text('Имэйлээр нэвтрэх'));
    await tester.enterText(
        find.byType(TextFormField).at(0), 'fixture@example.test');
    await tester.enterText(find.byType(TextFormField).at(1), 'fixture-password');
    await press(tester, find.widgetWithText(InkWell, 'Нэвтрэх').first);
    expect(find.byType(EmailCodeScreen), findsOneWidget);
    expect(to('signup'), isEmpty, reason: 'the first code still counts');
    await tester.enterText(field, code);
    await http.runWithClient(
        () => press(tester, confirm), () => MockClient(server));
    expect(jsonDecode(to('verify').single.body),
        containsPair('email', 'fixture@example.test'));
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  final offer = find.byKey(const ValueKey('waiting-code'));

  testWidgets('closed while the mail was read: the first page leads on',
      (tester) async {
    await openApp(tester);
    expect(offer, findsNothing);
    await signUp(tester);
    expect(find.byType(EmailCodeScreen), findsOneWidget);

    // Android closes the app, and the page for the code is gone with it.
    await tester.pumpWidget(const SizedBox());
    confirmed = false;
    await openApp(tester);
    expect(
        find.descendant(
            of: offer, matching: find.text('fixture@example.test')),
        findsOneWidget);
    await press(tester, offer);
    expect(find.byType(LoginScreen), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).at(1), 'fixture-password');
    await press(tester, find.widgetWithText(InkWell, 'Нэвтрэх').first);
    expect(jsonDecode(to('token').single.body),
        containsPair('email', 'fixture@example.test'));
    expect(find.byType(EmailCodeScreen), findsOneWidget);
    expect(to('signup'), hasLength(1), reason: 'the first code still counts');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the way on to the code can be closed', (tester) async {
    await openApp(tester);
    await signUp(tester);
    for (var page = 0; page < 2; page++) {
      await tester.binding.handlePopRoute();
      await settle(tester);
    }
    expect(find.byType(AuthLandingScreen), findsOneWidget);
    expect(offer, findsOneWidget);
    await press(tester, find.byKey(const ValueKey('waiting-code-close')));
    expect(offer, findsNothing);
    expect(await WaitingCode.address(), isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('a code that no longer works is not offered', () async {
    Future<String?> after(Duration age) {
      final sent = DateTime.now().subtract(age).millisecondsSinceEpoch;
      SharedPreferences.setMockInitialValues({
        'waiting_code': ['fixture@example.test', '$sent']
      });
      return WaitingCode.address();
    }

    expect(await after(const Duration(hours: 23)), 'fixture@example.test');
    expect(await after(const Duration(hours: 25)), isNull);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty,
        reason: 'the address does not stay on the phone');
  });

  testWidgets('a small phone, large text and the keyboard: all in reach',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 270);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!),
        home: const EmailCodeScreen(
            email: 'a.rather.long.address@example.test',
            password: 'fixture-password')));
    await tester.enterText(field, '1111111111');
    await press(tester, confirm);
    expect(find.textContaining('Код буруу'), findsOneWidget);
    await press(tester, again);
    expect(to('signup'), hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
