import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/constants/community_rules.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/app_radii.dart';
import 'package:night_owl_ub/core/widgets/gradient_button.dart';
import 'package:night_owl_ub/core/widgets/policy_links.dart';
import 'package:night_owl_ub/features/auth/screens/auth_landing_screen.dart';
import 'package:night_owl_ub/features/auth/screens/login_screen.dart';
import 'package:night_owl_ub/features/auth/screens/register_screen.dart';
import 'package:night_owl_ub/features/auth/widgets/auth_ui.dart';
import 'package:night_owl_ub/features/auth/widgets/auth_provider_options.dart';
import 'package:night_owl_ub/features/auth/services/auth_provider_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<http.Request> requests;
  Future<http.Response> Function(http.Request)? reply;
  Future<bool> Function(String)? launchReply;
  final opened = <String>[];
  const channel = MethodChannel('plugins.flutter.io/url_launcher');
  http.Response response(http.Request request, Object body,
          [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          request: request,
          headers: {'content-type': 'application/json; charset=utf-8'});
  Map<String, Object> registeredUser() => {
        'id': 'fixture-registered-user',
        'aud': 'authenticated',
        'created_at': '2026-11-03T00:00:00Z',
      };
  setUpAll(() async {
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
        httpClient: MockClient((request) async {
          requests.add(request);
          if (reply != null) return reply!(request);
          if (request.url.path.endsWith('/signup')) {
            return response(request, registeredUser());
          }
          return response(
              request, {'message': 'fixture invalid credentials'}, 400);
        }));
  });
  setUp(() {
    requests = [];
    reply = null;
    launchReply = null;
    opened.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'launch');
      final url = (call.arguments as Map)['url'] as String;
      opened.add(url);
      return launchReply?.call(url) ?? Future.value(true);
    });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    AppColors.isDarkMode = true;
  });
  tearDownAll(() => Supabase.instance.dispose());

  Future<void> render(WidgetTester tester, String route,
      {Size size = const Size(390, 900),
      double scale = 1,
      bool dark = true,
      bool googleEnabled = true,
      bool appleEnabled = true}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    AppColors.isDarkMode = dark;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final router = GoRouter(initialLocation: route, routes: [
      GoRoute(path: '/auth', builder: (_, __) => const AuthLandingScreen()),
      GoRoute(path: '/auth/login', builder: (_, __) => const LoginScreen()),
      GoRoute(
          path: '/auth/register', builder: (_, __) => const RegisterScreen()),
      GoRoute(
          path: '/auth/setup',
          builder: (_, __) => const Scaffold(body: Text('Setup destination'))),
      GoRoute(
          path: '/explore',
          builder: (_, __) =>
              const Scaffold(body: Text('Explore destination'))),
    ]);
    addTearDown(router.dispose);
    final settingsClient = MockClient((request) async => response(request, {
          'external': {'google': googleEnabled, 'apple': appleEnabled}
        }));
    addTearDown(settingsClient.close);
    await tester.pumpWidget(AuthProviderSettingsScope(
        settings: AuthProviderSettings(client: settingsClient),
        child: ProviderScope(child: MaterialApp.router(
            routerConfig: router,
            theme: ThemeData(
                brightness: dark ? Brightness.dark : Brightness.light),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                    textScaler: TextScaler.linear(scale),
                    disableAnimations: true),
                child: child!)))));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pump();
  }

  Future<void> fill(WidgetTester tester, {bool register = true}) async {
    final values = [
      if (register) 'Fixture Owl',
      'fixture@example.test',
      'fixture-password'
    ];
    for (var i = 0; i < values.length; i++) {
      final input = find.byType(TextFormField).at(i);
      await tester.ensureVisible(input);
      await tester.pumpAndSettle();
      await tester.enterText(input, values[i]);
      await tester.pump();
    }
  }

  Future<void> waitForRequest(WidgetTester tester) async {
    for (var i = 0; i < 20 && requests.isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
  }

  Finder submit() => find.byType(GradientButton).first;
  Finder google() => find.text('Google-ээр үргэлжлүүлэх');
  Finder agreement() =>
      find.byKey(const ValueKey('register-community-agreement'));
  Finder apple() => find.byType(AppleSignInButton);
  Finder googleButton() => find
      .ancestor(
          of: google(),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton))
      .first;

  for (final route in ['/auth', '/auth/login', '/auth/register']) {
    testWidgets('$route keeps email usable without disabled OAuth choices',
        (tester) async {
      await render(tester, route, googleEnabled: false, appleEnabled: false);
      expect(google(), findsNothing);
      expect(find.byType(AppleSignInButton), findsNothing);
      expect(find.byType(OrDivider), findsNothing);
      if (route == '/auth') {
        await tap(tester, find.text('Имэйлээр нэвтрэх'));
        await tester.pumpAndSettle();
        expect(find.byType(LoginScreen), findsOneWidget);
      } else {
        expect(tester.widget<GradientButton>(submit()).onPressed, isNotNull);
      }
      expect(requests, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  // Apple товч зөвхөн native iOS-д байрлана. Платформ солих тест бүр
  // override-оо биеийн төгсгөлөөс өмнө заавал буцаана.
  Future<void> onPlatform(
      TargetPlatform platform, Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  Future<void> onIOS(Future<void> Function() body) =>
      onPlatform(TargetPlatform.iOS, body);

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
        'registration requires explicit 18+ agreement and sends complete metadata once on ${platform.name}',
        (tester) async {
      await onPlatform(platform, () async {
        await render(tester, '/auth/register');
        await fill(tester);
        await tap(tester, submit());
        await tester.pumpAndSettle();
        expect(requests, isEmpty);
        expect(
            find.textContaining('Дээрх нүдийг чагталж, 18 нас хүрснээ'),
            findsOneWidget);
        await tap(tester, agreement());
        final pending = Completer<http.Response>();
        http.Request? held;
        reply = (request) {
          held = request;
          return pending.future;
        };
        final before = DateTime.now().toUtc();
        await tap(tester, submit());
        final password = tester.widget<TextField>(find.descendant(
            of: find.byType(TextFormField).last,
            matching: find.byType(TextField)));
        password.onSubmitted?.call('fixture-password');
        await tester.pump();
        await waitForRequest(tester);
        expect(requests, hasLength(1));
        expect(held!.url.path, '/auth/v1/signup');
        final body = jsonDecode(held!.body) as Map;
        expect(body['email'], 'fixture@example.test');
        final metadata = body['data'] as Map<String, dynamic>;
        expect(metadata['full_name'], 'Fixture Owl');
        expect(CommunityRules.isAccepted(metadata), isTrue);
        final accepted =
            DateTime.parse(metadata['community_rules_accepted_at'] as String);
        expect(accepted.isUtc, isTrue);
        expect(accepted.isBefore(before), isFalse);
        if (platform == TargetPlatform.iOS) {
          expect(tester.widget<AppleSignInButton>(apple()).enabled, isFalse);
        } else {
          expect(apple(), findsNothing);
        }
        expect(tester.widget<GradientButton>(submit()).onPressed, isNull);
        pending.complete(response(held!, registeredUser()));
        await tester.pumpAndSettle();
        expect(find.text('Имэйлээ шалгаарай'), findsOneWidget);
        expect(find.text('Setup destination'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    });
  }

  testWidgets('signing in and signing up swap, and Back leads to the start',
      (tester) async {
    await render(tester, '/auth');
    await tap(tester, find.text('Шинээр бүртгүүлэх'));
    await tester.pumpAndSettle();
    expect(find.byType(RegisterScreen), findsOneWidget);
    await tap(tester, find.text('Нэвтрэх'));
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
    await tap(tester, find.text('Бүртгүүлэх'));
    await tester.pumpAndSettle();
    expect(find.byType(RegisterScreen), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AuthLandingScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the confirmation mail can be sent again from both pages',
      (tester) async {
    final again = find.byKey(const ValueKey('resend-confirmation'));
    await render(tester, '/auth/register');
    await fill(tester);
    await tap(tester, agreement());
    reply = (request) async => response(request, registeredUser());
    await tap(tester, submit());
    await waitForRequest(tester);
    await tester.pumpAndSettle();
    requests.clear();
    await tap(tester, again);
    await waitForRequest(tester);
    await tester.pumpAndSettle();
    expect(requests.single.url.path, '/auth/v1/signup');
    expect((jsonDecode(requests.single.body) as Map)['email'],
        'fixture@example.test');
    expect(find.text('Захидлыг дахин илгээлээ.'), findsOneWidget);

    await render(tester, '/auth/login');
    expect(again, findsNothing);
    await fill(tester, register: false);
    reply = (request) async => request.url.path.endsWith('/token')
        ? response(request,
            {'error_code': 'email_not_confirmed', 'msg': 'Email not confirmed'},
            400)
        : response(request, registeredUser());
    requests.clear();
    await tap(tester, submit());
    await waitForRequest(tester);
    await tester.pumpAndSettle();
    requests.clear();
    await tap(tester, again);
    await waitForRequest(tester);
    await tester.pumpAndSettle();
    expect(requests.single.url.path, '/auth/v1/signup');
    expect(tester.takeException(), isNull);
  });

  testWidgets('an address that has an account is not promised a mail',
      (tester) async {
    await render(tester, '/auth/register');
    await fill(tester);
    await tap(tester, agreement());
    // What the server answers for a confirmed address, without sending mail.
    reply = (request) async =>
        response(request, {...registeredUser(), 'identities': <Object>[]});
    await tap(tester, submit());
    await waitForRequest(tester);
    await tester.pumpAndSettle();
    expect(find.text('Имэйлээ шалгаарай'), findsNothing);
    expect(find.textContaining('бүртгэлтэй байж магадгүй'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final route in ['/auth/login', '/auth/register']) {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      final ios = platform == TargetPlatform.iOS;
      testWidgets(
          '$route blocks ${ios ? 'Apple and ' : ''}Google during an email '
          'request and recovers on ${platform.name}', (tester) async {
        await onPlatform(platform, () async {
          await render(tester, route);
          expect(apple(), ios ? findsOneWidget : findsNothing);
          await fill(tester, register: route.endsWith('register'));
          if (route.endsWith('register')) await tap(tester, agreement());
          final pending = Completer<http.Response>();
          http.Request? held;
          reply = (request) {
            held = request;
            return pending.future;
          };
          await tap(tester, submit());
          if (ios) {
            expect(tester.widget<AppleSignInButton>(apple()).enabled, isFalse);
          }
          expect(tester.widget<GradientButton>(submit()).onPressed, isNull);
          final googleButton = find
              .ancestor(of: google(), matching: find.byType(TextButton))
              .first;
          expect(tester.widget<TextButton>(googleButton).onPressed, isNull);
          await waitForRequest(tester);
          expect(requests, hasLength(1));
          pending.complete(
              response(held!, {'message': 'invalid credentials'}, 400));
          await tester.pumpAndSettle();
          if (ios) {
            expect(tester.widget<AppleSignInButton>(apple()).enabled, isTrue);
          }
          expect(tester.widget<GradientButton>(submit()).onPressed, isNotNull);
          expect(tester.widget<TextButton>(googleButton).onPressed, isNotNull);
          expect(tester.takeException(), isNull);
        });
      });
    }
  }

  for (final route in ['/auth', '/auth/login', '/auth/register']) {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      final ios = platform == TargetPlatform.iOS;
      testWidgets(
          '$route disables email${ios ? ' and Apple' : ''} until Google '
          'launch completes on ${platform.name}', (tester) async {
        await onPlatform(platform, () async {
          await render(tester, route);
          expect(apple(), ios ? findsOneWidget : findsNothing);
          final pending = Completer<bool>();
          launchReply = (_) => pending.future;
          await tap(tester, google());
          for (var i = 0; i < 20 && opened.isEmpty; i++) {
            await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 5)));
            await tester.pump();
          }
          expect(opened, hasLength(1));
          expect(
              Uri.parse(opened.single).queryParameters['provider'], 'google');
          if (ios) {
            expect(tester.widget<AppleSignInButton>(apple()).enabled, isFalse);
          }
          expect(tester.widget<GradientButton>(submit()).onPressed, isNull);
          expect(requests, isEmpty);
          pending.complete(false);
          await tester.pumpAndSettle();
          if (ios) {
            expect(tester.widget<AppleSignInButton>(apple()).enabled, isTrue);
          }
          expect(tester.widget<GradientButton>(submit()).onPressed, isNotNull);
          expect(tester.takeException(), isNull);
        });
      });
    }

    testWidgets(
        '$route coordinates the Apple busy callback with its other entry points',
        (tester) async {
      await onIOS(() async {
        await render(tester, route);
        final appleButton = tester.widget<AppleSignInButton>(apple());
        expect(appleButton.onBusyChanged, isNotNull);
        appleButton.onBusyChanged!(true);
        await tester.pump();
        expect(tester.widget<GradientButton>(submit()).onPressed, isNull);
        expect(tester.widget<AppleSignInButton>(apple()).enabled, isFalse);
        if (route != '/auth') {
          final input = tester.widget<TextField>(find.descendant(
              of: find.byType(TextFormField).last,
              matching: find.byType(TextField)));
          input.onSubmitted?.call('fixture-password');
          await tester.pump();
          expect(requests, isEmpty);
        }
        appleButton.onBusyChanged!(false);
        await tester.pump();
        expect(tester.widget<GradientButton>(submit()).onPressed, isNotNull);
        expect(tester.widget<AppleSignInButton>(apple()).enabled, isTrue);
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets(
        '$route lays out no Apple button on Android while email and Google work',
        (tester) async {
      await onPlatform(TargetPlatform.android, () async {
        await render(tester, route);
        expect(apple(), findsNothing);
        expect(find.text('Apple-ээр үргэлжлүүлэх'), findsNothing);
        expect(find.byIcon(Icons.apple), findsNothing);
        expect(google(), findsOneWidget);
        expect(tester.widget<ButtonStyleButton>(googleButton()).onPressed,
            isNotNull);
        expect(tester.widget<GradientButton>(submit()).onPressed, isNotNull);
        // "ЭСВЭЛ" нь имэйл ба Google-ийг тусгаарладаг тул хэвээр үлдэнэ.
        if (route != '/auth') expect(find.text('эсвэл'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets(
        '$route shows the Apple button on iOS shaped like its Google button',
        (tester) async {
      await onIOS(() async {
        await render(tester, route);
        expect(apple(), findsOneWidget);
        expect(find.text('Apple-ээр үргэлжлүүлэх'), findsOneWidget);
        // Бүх товч pill (DS-03): landing дээрх Google ба Apple товч ч 16px
        // булантай байхаа больсон.
        expect(tester.widget<AppleSignInButton>(apple()).borderRadius,
            AppRadii.pill);
        final googleShape = tester
            .widget<Material>(find
                .descendant(of: googleButton(), matching: find.byType(Material))
                .first)
            .shape;
        expect(googleShape, isA<StadiumBorder>());
        final appleButton =
            find.descendant(of: apple(), matching: find.byType(OutlinedButton));
        expect(tester.getSize(appleButton).height,
            tester.getSize(googleButton()).height);
        expect(tester.takeException(), isNull);
      });
    });
  }

  for (final route in ['/auth', '/auth/login', '/auth/register']) {
    testWidgets('$route on iPhone offers Google and Apple together',
        (tester) async {
      await onIOS(() async {
        await render(tester, route, googleEnabled: true, appleEnabled: true);
        await tester.pumpAndSettle();
        expect(google(), findsOneWidget);
        expect(apple(), findsOneWidget);
        expect(tester.getRect(google()).bottom,
            lessThanOrEqualTo(tester.getRect(apple()).top));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    });
  }

  test('Apple sign-in is offered only on native iOS', () {
    try {
      for (final platform in TargetPlatform.values) {
        debugDefaultTargetPlatformOverride = platform;
        expect(AppleSignInButton.isAvailable, platform == TargetPlatform.iOS,
            reason: platform.name);
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
      'Apple button respects external disable and reports a single pending operation',
      (tester) async {
    final pending = Completer<void>();
    final busy = <bool>[];
    var calls = 0;
    Widget screen(bool enabled) => ProviderScope(child: MaterialApp(
        home: Scaffold(
            body: AppleSignInButton(
                enabled: enabled,
                onBusyChanged: busy.add,
                onSignIn: () {
                  calls++;
                  return pending.future;
                }))));
    await tester.pumpWidget(screen(false));
    expect(tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
        isNull);
    await tester.pumpWidget(screen(true));
    await tester.tap(find.byType(OutlinedButton));
    await tester.tap(find.byType(OutlinedButton));
    await tester.pump();
    expect(calls, 1);
    expect(busy, [true]);
    pending.complete();
    await tester.pumpAndSettle();
    expect(busy, [true, false]);
    expect(tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
        isNotNull);
  });

  // DS-01: auth-ийн алдааны хайрцаг горимын danger өнгөтэй — Day-д хуучин
  // #FF4566 нь 2.9:1 байсан.
  for (final dark in [true, false]) {
    testWidgets(
        'auth error box uses the ${dark ? 'night' : 'day'} danger colour',
        (tester) async {
      AppColors.isDarkMode = dark;
      await tester.pumpWidget(const ProviderScope(child: MaterialApp(
          home: Scaffold(body: AuthErrorBox('Fixture алдаа')))));
      final danger = dark ? AppColors.dangerDark : AppColors.dangerLight;
      expect(tester.widget<Text>(find.text('Fixture алдаа')).style?.color,
          danger);
      expect(tester.widget<Icon>(find.byIcon(Icons.error_outline)).color,
          danger);
      expect(tester.takeException(), isNull);
    });
  }

  for (final dark in [true, false]) {
    for (final route in ['/auth/login', '/auth/register']) {
      for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
        final ios = platform == TargetPlatform.iOS;
        testWidgets(
            '$route fits 320x480 at 1.5x in ${dark ? 'night' : 'day'} on '
            '${platform.name} with reachable controls', (tester) async {
          await onPlatform(platform, () async {
            await render(tester, route,
                size: const Size(320, 480), scale: 1.5, dark: dark);
            expect(tester.takeException(), isNull);
            // Хамгийн доод нэвтрэх товч: iOS-д Apple, бусад платформд Google.
            final lastEntry = ios ? apple() : googleButton();
            await tester.ensureVisible(lastEntry);
            await tester.pumpAndSettle();
            expect(lastEntry.hitTestable(), findsOneWidget);
            if (!ios) expect(apple(), findsNothing);
            if (route.endsWith('register')) {
              final heading = find.text('Night Owl-д нэгдээрэй');
              expect(tester.getRect(heading).left, greaterThanOrEqualTo(20));
              expect(tester.getRect(heading).right, lessThanOrEqualTo(300));
              expect(tester.widget<Text>(heading).textAlign, TextAlign.center);
              for (final policy in [AppPolicy.terms, AppPolicy.privacy]) {
                await tap(tester, find.text(policy.title));
                await tester.pumpAndSettle();
                expect(opened.last, policy.uri.toString());
              }
              final checkbox = find.descendant(
                  of: agreement(), matching: find.byType(Checkbox));
              await tester.ensureVisible(checkbox);
              await tester.pumpAndSettle();
              expect(checkbox.hitTestable(), findsOneWidget);
              await tester.tap(checkbox);
              await tester.pump();
              expect(
                  tester.widget<CheckboxListTile>(agreement()).value, isTrue);
            }
            expect(tester.takeException(), isNull);
          });
        });
      }
    }
  }
}
