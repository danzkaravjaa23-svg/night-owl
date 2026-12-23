import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/l10n/tr.dart';
import 'package:night_owl_ub/core/router/app_router.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/widgets/night_city.dart';
import 'package:night_owl_ub/features/auth/screens/auth_landing_screen.dart';
import 'package:night_owl_ub/features/onboarding/screens/onboarding_screen.dart';
import 'package:night_owl_ub/features/onboarding/screens/splash_screen.dart';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  Future<void> pumpIntro(
      WidgetTester tester, GoRouter router, Brightness brightness) async {
    AppColors.isDarkMode = brightness == Brightness.dark;
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      AppColors.isDarkMode = true;
      router.dispose();
    });
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp.router(
            routerConfig: router,
            theme: ThemeData(brightness: brightness),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(1.5)),
                child: child!))));
    await tester.pump(const Duration(milliseconds: 350));
  }

  for (final brightness in [Brightness.dark, Brightness.light]) {
    testWidgets('beginning copy and email/register actions work in $brightness',
        (tester) async {
      final router = GoRouter(initialLocation: AppRoutes.authLanding, routes: [
        GoRoute(
            path: AppRoutes.authLanding,
            builder: (_, __) => const AuthLandingScreen()),
        GoRoute(
            path: AppRoutes.login,
            builder: (_, __) =>
                const Scaffold(body: Text('Email destination'))),
        GoRoute(
            path: AppRoutes.register,
            builder: (_, __) =>
                const Scaffold(body: Text('Register destination'))),
      ]);
      await pumpIntro(tester, router, brightness);
      expect(tester.takeException(), isNull);
      expect(find.text('Үнэгүй бүртгэл. Үнэгүй хэрэглээ.'), findsOneWidget);
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
          AppColors.bgBaseDark,
          reason: 'the night city stays dark in the day theme');
      await tester.ensureVisible(find.text('Имэйлээр нэвтрэх'));
      await tester.tap(find.text('Имэйлээр нэвтрэх'));
      await tester.pumpAndSettle();
      expect(find.text('Email destination'), findsOneWidget);
      router.go(AppRoutes.authLanding);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Шинээр бүртгүүлэх'));
      await tester.tap(find.text('Шинээр бүртгүүлэх'));
      await tester.pumpAndSettle();
      expect(find.text('Register destination'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  group('first run', () {
    late MockClient transport;
    setUp(() async {
      GoogleFonts.config.allowRuntimeFetching = false;
      // Supabase.initialize нь PKCE-д SharedPreferences ашигладаг; mock-ийг
      // эхлээд тавина (тест бүр өөрийн утгаар дахин тавина).
      SharedPreferences.setMockInitialValues({});
      // Session байхгүй — splash ямар ч сүлжээний хүсэлт илгээх ёсгүй.
      transport = MockClient((r) async =>
          throw StateError('Unexpected fixture request ${r.url}'));
      await Supabase.initialize(
        url: 'https://fixture.example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        httpClient: transport,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            authFlowType: AuthFlowType.implicit,
            localStorage: EmptyLocalStorage()),
      );
    });
    tearDown(() async {
      await Supabase.instance.dispose();
      transport.close();
    });

    GoRouter splashRouter() =>
        GoRouter(initialLocation: AppRoutes.splash, routes: [
          GoRoute(
              path: AppRoutes.splash,
              builder: (_, __) => const SplashScreen()),
          GoRoute(
              path: AppRoutes.onboarding,
              builder: (_, state) => Scaffold(
                  body: Text(
                      'Onboarding ${state.uri.queryParameters['slide']}'))),
          GoRoute(
              path: AppRoutes.authLanding,
              builder: (_, __) =>
                  const Scaffold(body: Text('Auth destination'))),
        ]);

    testWidgets('a new visitor sees the intro',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpIntro(tester, splashRouter(), Brightness.dark);
      await tester.pump(const Duration(milliseconds: 1800));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Onboarding 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a returning visitor goes on to sign in',
        (tester) async {
      SharedPreferences.setMockInitialValues({'onboarded': true});
      await pumpIntro(tester, splashRouter(), Brightness.light);
      await tester.pump(const Duration(milliseconds: 1800));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Auth destination'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('the sign-in page can be read in English', (tester) async {
    addTearDown(() => appLanguage = 'mn');
    SharedPreferences.setMockInitialValues({});
    await pumpIntro(
        tester,
        GoRouter(initialLocation: AppRoutes.authLanding, routes: [
          GoRoute(
              path: AppRoutes.authLanding,
              builder: (_, __) => const AuthLandingScreen()),
        ]),
        Brightness.dark);
    await tester.tap(find.byKey(const ValueKey('language-button')));
    await tester.pumpAndSettle();
    expect(find.text('Browse places as a guest'), findsOneWidget);
    expect(find.textContaining(RegExp('[А-Яа-я]{3}')), findsNothing);
    expect(find.text('MN'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('guest can open public places without creating an account',
      (tester) async {
    expect(AppRoutes.isPublic(AppRoutes.explore), isTrue);
    expect(AppRoutes.isPublic(AppRoutes.profile), isFalse);
    expect(AppRoutes.isPublic(AppRoutes.dmList), isFalse);
    final router = GoRouter(initialLocation: AppRoutes.authLanding, routes: [
      GoRoute(
          path: AppRoutes.authLanding,
          builder: (_, __) => const AuthLandingScreen()),
      GoRoute(
          path: AppRoutes.explore,
          builder: (_, __) => const Scaffold(body: Text('Public places'))),
    ]);
    await pumpIntro(tester, router, Brightness.light);
    final action = find.text('Бүртгэлгүйгээр газрууд үзэх');
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(find.text('Public places'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  GoRouter onboardingRouter(int slide) => GoRouter(
          initialLocation: '${AppRoutes.onboarding}?slide=$slide',
          routes: [
            GoRoute(
                path: AppRoutes.onboarding,
                builder: (_, state) => OnboardingScreen(
                    slide: int.tryParse(
                            state.uri.queryParameters['slide'] ?? '') ??
                        1)),
            GoRoute(
                path: AppRoutes.authLanding,
                builder: (_, __) =>
                    const Scaffold(body: Text('Auth destination'))),
          ]);

  const places = 'Оройн\nгазраа ол';
  const people = 'Мөчөө\nхуваалц';
  const choice = 'Сонголт\nтаных';

  testWidgets('intro explains actual features, the permissions and finishes',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await pumpIntro(tester, onboardingRouter(1), Brightness.dark);
    expect(find.text(places), findsOneWidget);
    await tester.tap(find.text('Үргэлжлүүлэх'));
    await tester.pumpAndSettle();
    expect(find.text(people), findsOneWidget);
    expect(find.text(places), findsNothing);
    await tester.tap(find.text('Үргэлжлүүлэх'));
    await tester.pumpAndSettle();
    expect(find.text(choice), findsOneWidget);
    for (final permission in ['Байршил', 'Камер, микрофон', 'Зураг']) {
      expect(find.text(permission), findsOneWidget);
    }
    expect(find.textContaining('Үгүй гэсэн ч'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Эхлэх'));
    await tester.pumpAndSettle();
    expect(
        (await SharedPreferences.getInstance()).getBool('onboarded'), isTrue);
    expect(find.text('Auth destination'), findsOneWidget);
  });

  testWidgets('intro skip remains optional and records completion',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await pumpIntro(tester, onboardingRouter(2), Brightness.light);
    expect(find.text(people), findsOneWidget);
    await tester.tap(find.text('Алгасах'));
    await tester.pumpAndSettle();
    expect(find.text('Auth destination'), findsOneWidget);
    expect(
        (await SharedPreferences.getInstance()).getBool('onboarded'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a finger turns the pages and Back returns to the one before',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    // Android 13 and newer asks the app about Back only when told so before.
    final asksUs = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
        asksUs.add(call.arguments);
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpIntro(tester, onboardingRouter(1), Brightness.dark);
    await tester.fling(find.byType(PageView), const Offset(-250, 0), 900);
    await tester.pumpAndSettle();
    expect(find.text(people), findsOneWidget);
    expect(asksUs.last, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(places), findsOneWidget);
    expect(asksUs.last, isFalse, reason: 'Back leaves the app from page 1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the signs of the city do not blink when the page turns',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await pumpIntro(tester, onboardingRouter(1), Brightness.dark);
    await tester.pumpAndSettle();
    final finger =
        await tester.startGesture(tester.getCenter(find.byType(PageView)));
    await finger.moveBy(const Offset(-30, 0));
    await finger.moveBy(const Offset(-10, 0));
    await tester.pump();
    for (final sign in ['Бар', 'Караоке', 'Клуб']) {
      final entrance = tester.widget<Opacity>(find
          .ancestor(of: find.text(sign), matching: find.byType(Opacity))
          .first);
      expect(entrance.opacity, 1, reason: sign);
    }
    await finger.up();
    await tester.pumpAndSettle();
  });

  Future<void> pumpSized(WidgetTester tester, GoRouter router,
      {required Size size,
      required double top,
      required double bottom,
      double textScale = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding(top: top, bottom: bottom);
    tester.view.viewPadding = FakeViewPadding(top: top, bottom: bottom);
    addTearDown(() {
      tester.view.reset();
      router.dispose();
    });
    await tester.pumpWidget(ProviderScope(child: MaterialApp.router(
        routerConfig: router,
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!))));
    await tester.pump(const Duration(milliseconds: 350));
  }

  testWidgets('large text scrolls above a button that never leaves the screen',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    // iPhone SE with Dynamic Type around AX1.
    await pumpSized(tester, onboardingRouter(3),
        size: const Size(375, 667), top: 20, bottom: 0, textScale: 1.65);
    final words = find.textContaining('Үгүй гэсэн ч');
    final cta = tester.getRect(find.text('Эхлэх'));
    expect(cta.bottom, lessThan(667));
    await tester.dragUntilVisible(
        find.text('Эхлэх'), find.byType(PageView), const Offset(0, -50));
    await tester.drag(find.byType(PageView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(tester.getRect(words).bottom, lessThan(cta.top));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tall phone frame keeps the words next to the button',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    // iPad Pro 12.9" portrait as MobileFrame shows it: 420 wide, full height.
    await pumpSized(tester, onboardingRouter(3),
        size: const Size(420, 1366), top: 24, bottom: 20);
    final cta = tester.getRect(find.text('Эхлэх'));
    expect(cta.bottom, greaterThan(1366 - 120));
    expect(cta.top - tester.getRect(find.textContaining('Үгүй гэсэн ч')).bottom,
        inInclusiveRange(20, 80));
    expect(tester.takeException(), isNull);
  });

  for (final slide in [0, 999]) {
    testWidgets('out-of-range intro slide $slide stays usable', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await pumpIntro(tester, onboardingRouter(slide), Brightness.light);
      expect(find.text(slide == 0 ? places : choice), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final accessibleNavigation in [false, true]) {
    testWidgets(
        'with motion switched off the sky rests and pages change at once '
        '(accessibleNavigation=$accessibleNavigation)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      NightCity.ambient = true;
      addTearDown(() => NightCity.ambient = false);
      final router = onboardingRouter(1);
      addTearDown(router.dispose);
      Widget app({required bool still}) => ProviderScope(child: MaterialApp.router(
          routerConfig: router,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  disableAnimations: still && !accessibleNavigation,
                  accessibleNavigation: still && accessibleNavigation),
              child: child!)));
      await tester.pumpWidget(app(still: false));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.binding.hasScheduledFrame, isTrue, reason: 'stars twinkle');
      await tester.pumpWidget(app(still: true));
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.tap(find.text('Үргэлжлүүлэх'));
      await tester.pump();
      await tester.pump();
      expect(find.text(people).hitTestable(), findsOneWidget);
      router.go('${AppRoutes.onboarding}?slide=3');
      await tester.pump();
      await tester.pump();
      expect(find.text(choice).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
