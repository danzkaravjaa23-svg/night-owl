import 'package:flutter/material.dart';
import 'dart:async';
import 'core/utils/auth_return.dart';
import 'core/services/forgotten_account.dart';
import 'core/services/screen_cache.dart';
import 'features/discovery/services/discovery_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:device_preview/device_preview.dart';

import 'core/l10n/language_provider.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/app_fonts.dart';
import 'core/theme/theme_provider.dart';
import 'core/router/app_router.dart';
import 'core/services/push_service.dart';
import 'core/services/supabase_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthChangeEvent;
import 'core/utils/host_badge_inset.dart';
import 'core/utils/media_picker_setup.dart';
import 'core/widgets/mobile_frame.dart';
import 'core/widgets/theme_reveal.dart';
import 'features/auth/providers/auth_provider.dart';
import 'features/auth/services/last_sign_in.dart';
import 'features/auth/services/waiting_code.dart';
import 'features/auth/widgets/auth_ui.dart' show closeSignInSheet;
import 'features/calls/widgets/call_layer.dart';
import 'features/post/utils/post_media.dart' show sweepPickedMedia;
import 'core/l10n/tr.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AppFonts.configure();
  // Android: галерейгаас сонгоход файл менежерийн оронд системийн photo
  // picker (зургийн grid, цомгууд) нээгдэнэ.
  useSystemPhotoPicker();

  // Status bar — transparent (dark content shown over aurora)
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
  ));

  // Portrait only
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  // Android 15 draws the app under its buttons by itself, 10 to 14 only when
  // told to. Nobody did before the first story was closed.
  if (!kIsWeb) {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  // Supabase
  await SupabaseService.initialize();
  await AuthReturn.restore();
  await LanguageNotifier.restore();
  await AuthGate.restore();

  // Push clean-up that must also run with no shell on screen: finish an
  // unregister that was offline earlier, and stop this phone receiving an
  // account's pushes whenever its session ends (also on expiry).
  unawaited(retryPendingPushUnregister());
  SupabaseService.authStream.listen((state) {
    unawaited(LastSignIn.remember(state));
    if (state.event == AuthChangeEvent.signedIn) {
      unawaited(closeSignInSheet());
      unawaited(WaitingCode.forget());
    }
    if (state.event == AuthChangeEvent.signedOut) {
      unawaited(unregisterPushDevice());
      // Nothing an account saw stays in memory after it signs out.
      ScreenCache.clearAll();
      // Nor its pictures, videos and files on the phone.
      unawaited(forgetAccount());
    }
  });

  // Утасны хүрээ дотор preview (зөвхөн веб debug; утас болон release-д унтарна).
  // Унтраах:  flutter run -d chrome --dart-define=DEVICE_PREVIEW=false
  const usePreview = kIsWeb &&
      !kReleaseMode &&
      bool.fromEnvironment('DEVICE_PREVIEW', defaultValue: true);

  runApp(
    DevicePreview(
      enabled: usePreview,
      builder: (_) => const ProviderScope(child: NightOwlApp()),
    ),
  );
}

/// The languages of the app; the first one is the one it starts in.
const nightOwlLocale = Locale('mn');
const nightOwlSupportedLocales = <Locale>[nightOwlLocale, Locale('en')];
const nightOwlLocalizationsDelegates = GlobalMaterialLocalizations.delegates;

class NightOwlApp extends ConsumerStatefulWidget {
  const NightOwlApp({super.key});

  @override
  ConsumerState<NightOwlApp> createState() => _NightOwlAppState();
}

class _NightOwlAppState extends ConsumerState<NightOwlApp> with WidgetsBindingObserver {
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();

  /// A foldable that is opened crosses the width from which MobileFrame builds
  /// another tree. Without the key a call was built anew there, and so ended.
  final _callLayerKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance
        .addPostFrameCallback((_) => unawaited(sweepPickedMedia()));
    unawaited(DiscoveryService().activity('session'));
    authCallbackError.addListener(_showAuthCallbackError);
    _showAuthCallbackError();
  }

  void _showAuthCallbackError() {
    final message = authCallbackError.value;
    if (message == null) return;
    authCallbackError.value = null;
    unawaited(closeSignInSheet()); // it would cover the message
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _messengerKey.currentState?.showSnackBar(SnackBar(
        content: Text(tr('Нэвтрэлт: {0}', [message])),
      ));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    authCallbackError.removeListener(_showAuthCallbackError);
    super.dispose();
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state){
    if(state==AppLifecycleState.resumed)unawaited(DiscoveryService().activity('session'));
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(appRouterProvider);
    final themeMode = ref.watch(themeModeProvider);
    final language = ref.watch(languageProvider);

    // A sign-in while the app is open; a start already signed in is counted
    // in initState. What belongs to an account (feed, saved, profile) watches
    // sessionUserIdProvider itself: clearing it here loaded the feed twice.
    ref.listen(authUserProvider, (prev, next) {
      final id = next.valueOrNull?.id;
      if (id != null && prev is AsyncData && prev?.valueOrNull?.id != id) {
        unawaited(DiscoveryService().activity('session'));
      }
    });

    return MaterialApp.router(
      title: 'Night Owl UB',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: _messengerKey,

      // Огноо/цаг сонгогч, хуулах/буулгах цэс зэрэг Material/Cupertino
      // системийн текст ч аппын хэлээр гарна.
      locale: Locale(language),
      supportedLocales: nightOwlSupportedLocales,
      localizationsDelegates: nightOwlLocalizationsDelegates,
      // Веб/desktop дээр утасны өргөнөөр голлуулна (MobileFrame).
      // ThemeReveal гадна талд — горим солиход хажуугийн зай ч хамт тэлнэ.
      builder: (context, child) {
        final tree = ListenableBuilder(
          listenable: router.routeInformationProvider,
          builder: (context, _) => ThemeReveal(
              child: MobileFrame(
                  wideLayout: {
                    AppRoutes.feed,
                    AppRoutes.explore,
                    AppRoutes.profile,
                    AppRoutes.map,
                    AppRoutes.reels,
                    AppRoutes.dmList
                  }.contains(router.routeInformationProvider.value.uri.path),
                  // Web дээр хостингийн badge аппын баганыг дарвал доор нь
                  // зай үлдээнэ; badge байхгүй бол зай 0 (модны бүтэц тогтмол).
                  child: HostBadgeInset(
                      // The call sits above every page (CallLayer).
                      child: DevicePreview.appBuilder(context,
                          CallLayer(
                              key: _callLayerKey,
                              child: child ?? const SizedBox.shrink()))))),
        );
        // Веб дээр statusBarColor нь <meta theme-color>-г солидог тул оролцуулахгүй
        if (kIsWeb) return tree;
        final dark = Theme.of(context).brightness == Brightness.dark;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
              .copyWith(
            statusBarColor: Colors.transparent,
            // Android 8 and 9 keep the app above their buttons. What stood
            // there by day was the ground of the window, nearly black.
            systemNavigationBarColor:
                MediaQuery.viewPaddingOf(context).bottom > 0
                    ? Colors.transparent
                    : Theme.of(context).scaffoldBackgroundColor,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarIconBrightness:
                dark ? Brightness.light : Brightness.dark,
            systemNavigationBarContrastEnforced: false,
          ),
          child: tree,
        );
      },

      // Theme
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode, // System / Light / Dark — хиртэлтийн toggle
      // Theme-ийн өөрийн 200мс шилжилтийг унтраана: өнгөний токенууд (static
      // getter) шууд солигддог тул хоёр өөр хурдтай шилжилт зөрөх байсан.
      // Шилжилтийг ThemeReveal-ийн тойрог дэлгэрэлт хийнэ.
      themeAnimationDuration: Duration.zero,

      // Router
      routerConfig: router,
    );
  }
}
