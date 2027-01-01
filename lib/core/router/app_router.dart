import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/cupertino.dart' show CupertinoPage;
import 'dart:async';

import 'package:flutter/material.dart';
import '../constants/community_rules.dart';
import '../utils/auth_return.dart';
import '../utils/lost_pick.dart' show LostMedia;
import '../../features/discovery/screens/discovery_screen.dart';
import '../../features/discovery/screens/place_screen.dart';
import '../../features/discovery/screens/collections_screen.dart';
import '../../features/discovery/screens/privacy_screen.dart';
import '../../features/discovery/screens/pilot_screen.dart';
import '../../features/discovery/screens/review_place_screen.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/onboarding/screens/splash_screen.dart';
import '../../features/onboarding/screens/onboarding_screen.dart';
import '../../features/auth/screens/auth_landing_screen.dart';
import '../../features/auth/screens/login_screen.dart';
import '../../features/auth/screens/register_screen.dart';
import '../../features/auth/screens/setup_screen.dart';
import '../../features/auth/screens/forgot_password_screen.dart';
import '../../features/auth/screens/reset_password_screen.dart';
import '../services/supabase_service.dart'
    show pendingPasswordRecovery, SupabaseService;
import '../../features/shell/main_shell.dart';
import '../theme/app_colors.dart';
import '../widgets/empty_state.dart';
import '../widgets/gradient_button.dart';
import '../../features/feed/screens/feed_screen.dart';
import '../../features/feed/screens/post_detail_screen.dart';
import '../../features/feed/services/post_story_card.dart' show StoryShareDraft;
import '../../features/feed/screens/creator_screen.dart';
import '../../features/feed/screens/hashtag_screen.dart';
import '../../features/map/screens/explore_screen.dart';
import '../../features/post/screens/create_post_screen.dart';
import '../../features/notifications/screens/notifications_screen.dart';
import '../../features/dm/screens/dm_list_screen.dart';
import '../../features/dm/screens/dm_thread_screen.dart';
import '../../features/dm/screens/group_thread_screen.dart';
import '../../features/profile/screens/profile_screen.dart';
import '../../features/profile/screens/follow_list_screen.dart';
import '../../features/profile/screens/settings_screen.dart';
import '../../features/profile/screens/delete_account_screen.dart';
import '../../features/profile/screens/change_password_screen.dart';
import '../../features/profile/screens/business_screen.dart';
import '../../features/profile/screens/venue_edit_screen.dart';
import '../../features/map/screens/venue_reviews_screen.dart';
import '../../features/search/screens/search_screen.dart';
import '../../features/feed/screens/saved_posts_screen.dart';
import '../../features/feed/screens/saved_collection_screen.dart';
import '../../features/admin/screens/admin_reports_screen.dart';
import '../../features/admin/screens/admin_panel_screen.dart';
import '../../features/admin/screens/admin_featured_events_screen.dart';
import '../../features/admin/screens/admin_featured_venues_screen.dart';
import '../../features/admin/screens/admin_users_screen.dart';
import '../../features/admin/screens/admin_audit_screen.dart';
import '../../features/admin/screens/admin_content_screen.dart';
import '../../features/admin/widgets/admin_gate.dart';
import '../../features/auth/screens/second_step_screen.dart';
import '../../features/auth/screens/two_step_screen.dart';
import '../../features/auth/services/second_step.dart';
import '../../features/profile/screens/invite_screen.dart';
import '../../features/feathers/screens/feathers_screen.dart';
import '../../features/feathers/screens/venue_code_screen.dart';
import '../../features/admin/screens/admin_feathers_screen.dart';
import '../../features/live/screens/go_live_entry.dart';
import '../widgets/dark_system_ui.dart';
import '../widgets/app_motion.dart';
import '../widgets/tab_stack.dart';
import '../../features/live/screens/live_pager.dart';
import '../../features/feed/screens/create_story_screen.dart';
import '../../features/feed/screens/reels_screen.dart';
import '../../features/feed/screens/create_reel_screen.dart';
import '../../features/events/screens/create_event_screen.dart';
import 'keyboard_observer.dart';
import '../l10n/tr.dart';
import 'zoom_page.dart';

// ─── Route names ───
abstract class AppRoutes {
  static const splash = '/';
  static const onboarding = '/onboarding';
  static const authLanding = '/auth';
  static const login = '/auth/login';
  static const register = '/auth/register';
  static const setup = '/auth/setup';
  // Бүртгэлтэй хэрэглэгч профайлаа засах — /auth/setup-г router бүрэн
  // хэрэглэгчдэд feed рүү буцаадаг тул тусдаа зам хэрэгтэй.
  static const editProfile = '/profile/edit';
  static const forgotPassword = '/auth/forgot-password';
  static const resetPassword = '/auth/reset';
  static const feed = '/feed';
  static const postDetail = '/post/:id';
  static const creator = '/creator/:id';
  static const hashtag = '/tag/:tag';
  static const qpay = '/qpay/:id';
  static const map = '/map';
  static const explore = '/explore';
  static const createPost = '/post/create';
  static const notifications = '/notifications';
  static const dmList = '/dm';
  static const dmThread = '/dm/:id';
  static const groupThread = '/group/:id';
  static const profile = '/profile';
  static const follows = '/follows/:id';
  static const settings = '/settings';
  static const changePassword = '/settings/password';
  static const deleteAccount = '/settings/delete-account';
  static const business = '/business';
  static const affiliateUnlock = '/affiliate/unlock';
  static const affiliate = '/affiliate';
  static const invite = '/invite';

  /// "Өд", the points of Night Owl.
  static const feathers = '/feathers';
  static String featherCode(String venueRef) =>
      '/feathers/code/${Uri.encodeComponent(venueRef)}';
  static const goLive = '/live/go';
  static const liveView = '/live/view/:id';
  static const createStory = '/story/create';
  static const reels = '/reels';
  static const createReel = '/reels/create';
  static const createEvent = '/event/create';
  static const venueEdit = '/venue/edit';
  static const venueReviews = '/venue/reviews/:id';
  static const search = '/search';
  static const saved = '/saved';
  static const savedCollection = '/saved/:collectionId';
  static const secondStep = '/second-step';
  static const adminPanel = '/admin';
  static const twoStep = '/admin/two-step';
  static const adminFeaturedEvents = '/admin/featured-events';
  static const adminFeaturedVenues = '/admin/featured-venues';
  static const adminFeathers = '/admin/feathers';
  static const adminReports = '/admin/reports';
  static const adminUsers = '/admin/users';
  static const adminAudit = '/admin/audit';
  static const adminContent = '/admin/content';

  /// Old payment/referral links continue to work in the free release.
  /// Discard payment query parameters; never create a purchase/entitlement.
  static String? freeReleaseDestination(Uri uri) {
    final parts = uri.pathSegments;
    if (parts.length == 2 && parts.first == 'qpay') {
      if (parts[1].isEmpty) return feed;
      return '/post/${Uri.encodeComponent(parts[1])}';
    }
    if (uri.path == '/qpay') return feed;
    if (uri.path == affiliate || uri.path == affiliateUnlock) return invite;
    return null;
  }

  // Нэвтрэлт шаардахгүй routes
  static const _publicRoutes = {
    splash,
    authLanding,
    login,
    register,
    setup,
    forgotPassword,
    resetPassword,
    // Venue discovery uses public catalog rows; actions requiring an account
    // still route through the normal authenticated destinations.
    explore,
    // The completion page remains visible after local sign-out; the service
    // still requires the authenticated owner before any deletion request.
    deleteAccount,
  };

  /// Where somebody without an account is sent: to sign in, and from there
  /// back to the page they asked for, unless they just signed out by hand.
  static String? guestRedirect(Uri uri) {
    if (isPublic(uri.path)) return null;
    if (AuthReturn.leaving) return authLanding;
    return Uri(path: authLanding, queryParameters: {'next': uri.toString()})
        .toString();
  }

  static bool isPublic(String location) =>
      _publicRoutes.contains(location) ||
      location == '/discovery' ||
      (RegExp(r'^/(creator|post|place|collections)/[^/]+$')
              .hasMatch(location) &&
          location != '/post/create');
}

final _rootKey = GlobalKey<NavigatorState>(debugLabel: 'root');

// ─── Гөлгөр шилжилтүүд ───

/// Таб хоорондын шилжилт — зөөлөн fade + бага зэрэг томрох (Material fade-through)
CustomTransitionPage<void> _fadePage(
        BuildContext context, GoRouterState state, Widget child) =>
    CustomTransitionPage(
      key: state.pageKey,
      child: child,
      transitionDuration: AppMotion.duration(context, AppMotion.enter),
      reverseTransitionDuration: AppMotion.duration(context, AppMotion.exit),
      transitionsBuilder: (_, anim, __, child) =>
          AppRouteTransition(animation: anim, child: child),
    );

/// Дэлгэрэнгүй дэлгэц — баруунаас гулсаж орох (iOS-маяг) + fade
/// Detail pages. On iPhone they use the native page, so a swipe from the
/// left edge goes back (no need to press the back arrow).
Page<void> _slidePage(
        BuildContext context, GoRouterState state, Widget child) =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS
        ? CupertinoPage<void>(key: state.pageKey, child: child)
        : _customSlidePage(context, state, child);

CustomTransitionPage<void> _customSlidePage(
        BuildContext context, GoRouterState state, Widget child) =>
    CustomTransitionPage(
      key: state.pageKey,
      child: child,
      transitionDuration: AppMotion.duration(context, AppMotion.enter),
      reverseTransitionDuration: AppMotion.duration(context, AppMotion.exit),
      transitionsBuilder: (_, anim, __, child) => AppRouteTransition(
          animation: anim, style: AppTransitionStyle.detail, child: child),
    );

/// Үүсгэх дэлгэц — доороос гулсаж гарч ирнэ (sheet-маяг)
CustomTransitionPage<void> _sheetPage(
        BuildContext context, GoRouterState state, Widget child) =>
    CustomTransitionPage(
      key: state.pageKey,
      child: child,
      transitionDuration: AppMotion.duration(context, AppMotion.enter),
      reverseTransitionDuration: AppMotion.duration(context, AppMotion.exit),
      transitionsBuilder: (_, anim, __, child) => AppRouteTransition(
          animation: anim, style: AppTransitionStyle.sheet, child: child),
    );

/// Pages with nothing for somebody who is signed in.
const _signedOutPages = {
  AppRoutes.splash,
  AppRoutes.onboarding,
  AppRoutes.authLanding,
  AppRoutes.login,
  AppRoutes.register,
  AppRoutes.forgotPassword,
};

final appRouterProvider = Provider<GoRouter>((ref) {
  late final GoRouter router;
  // A guest opens the sign-in page on top of a place or a post, and after a
  // sign-in go_router asks the redirect only about the page underneath.
  void leaveSignIn() {
    final pages = router.routerDelegate.currentConfiguration;
    if (SupabaseService.currentUser != null &&
        pages.isNotEmpty &&
        !_signedOutPages.contains(pages.uri.path) &&
        _signedOutPages.contains(pages.last.matchedLocation)) {
      router.go(AuthReturn.destination);
    }
  }

  authGate.addListener(leaveSignIn);
  ref.onDispose(() => authGate.removeListener(leaveSignIn));
  return router = GoRouter(
    observers: [adminRouteObserver, KeyboardDismissObserver()],
    navigatorKey: _rootKey,
    initialLocation: AppRoutes.splash,
    debugLogDiagnostics: false,

    // ─── Auth redirect — бусад social апп шиг ───
    //  • нэвтрээгүй + хамгаалагдсан зам → authLanding
    //  • шинэ бүртгэл (имэйл, Google, Apple) → танилцуулга → setup
    //  • нэвтэрсэн + бүрэн → auth/splash дэлгэц дээр саатуулахгүй, feed рүү
    redirect: (context, state) {
      final loggedIn = Supabase.instance.client.auth.currentUser != null;
      final loc = state.uri.path; // ?code=... гэх мэт query-г үл тоомсорло
      if (loc.startsWith('/auth')) {
        AuthReturn.remember(state.uri.queryParameters['next']);
      }
      if (!loggedIn) {
        return AppRoutes.guestRedirect(state.uri);
      }
      // The code of the authenticator app, before anything else: the server
      // changes no password without it either.
      if (authGate.needsSecondStep) {
        return loc == AppRoutes.secondStep ? null : AppRoutes.secondStep;
      }
      // Нэвтэрсэн + нууц үг сэргээх горимд — шинэ нууц үгийн дэлгэц
      if (authGate.recovery) {
        return loc == AppRoutes.resetPassword ? null : AppRoutes.resetPassword;
      }
      // Нэвтэрсэн — профайлаа дуусгаагүй бол заавал танилцуулга, setup
      if (authGate.needsSetup) {
        final next =
            authGate.needsIntro ? AppRoutes.onboarding : AppRoutes.setup;
        return loc == next || loc == AppRoutes.deleteAccount ? null : next;
      }
      // Бүрэн — нэвтрэлт/splash/setup дээр байвал апп руу
      if (_signedOutPages.contains(loc) ||
          loc == AppRoutes.setup ||
          loc == AppRoutes.secondStep) {
        return AuthReturn.destination;
      }
      if (AuthReturn.hasDestination &&
          state.uri.toString() == AuthReturn.destination) {
        AuthReturn.clear();
      }
      return null;
    },

    refreshListenable: authGate,

    routes: [
      GoRoute(
          path: '/discovery',
          pageBuilder: (ctx, s) => _slidePage(ctx, s, const DiscoveryScreen())),
      GoRoute(
          path: '/place/:ref',
          pageBuilder: (ctx, s) => _slidePage(
              ctx, s, PlaceScreen(venueRef: s.pathParameters['ref']!))),
      GoRoute(
          path: '/collections/:id',
          pageBuilder: (ctx, s) => _slidePage(
              ctx,
              s,
              CollectionsScreen(
                  userId: s.pathParameters['id']!,
                  collectionId: s.uri.queryParameters['list']))),
      GoRoute(
          path: '/privacy',
          pageBuilder: (ctx, s) => _slidePage(ctx, s, const PrivacyScreen())),
      GoRoute(
          path: AppRoutes.secondStep,
          pageBuilder: (ctx, s) => _fadePage(ctx, s, const SecondStepScreen())),
      GoRoute(
          path: AppRoutes.twoStep,
          pageBuilder: (ctx, s) => _slidePage(ctx, s, const TwoStepScreen())),
      GoRoute(
          path: '/admin/pilot',
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const AdminGate(child: PilotScreen()))),
      GoRoute(
          path: '/admin/place-review/:ref',
          pageBuilder: (ctx, s) => _slidePage(
              ctx,
              s,
              AdminGate(
                  child:
                      ReviewPlaceScreen(venueRef: s.pathParameters['ref']!)))),
      GoRoute(
          path: '/place-review/:ref',
          pageBuilder: (ctx, s) => _slidePage(
              ctx,
              s,
              AdminGate(
                  child:
                      ReviewPlaceScreen(venueRef: s.pathParameters['ref']!)))),
      // ── Onboarding ──
      GoRoute(
          path: AppRoutes.splash,
          pageBuilder: (ctx, s) =>
              _fadePage(ctx, s, const DarkSystemUi(child: SplashScreen()))),
      GoRoute(
        path: AppRoutes.onboarding,
        pageBuilder: (ctx, state) {
          final slide =
              int.tryParse(state.uri.queryParameters['slide'] ?? '1') ?? 1;
          return _fadePage(ctx, state, OnboardingScreen(slide: slide));
        },
      ),

      // ── Auth ──
      GoRoute(
          path: AppRoutes.authLanding,
          pageBuilder: (ctx, s) =>
              _fadePage(ctx, s, const AuthLandingScreen())),
      GoRoute(
          path: AppRoutes.login,
          pageBuilder: (ctx, s) => _slidePage(
              ctx,
              s,
              LoginScreen(
                  address: s.extra is String ? s.extra as String : null))),
      GoRoute(
          path: AppRoutes.register,
          pageBuilder: (ctx, s) => _slidePage(ctx, s, const RegisterScreen())),
      GoRoute(
          path: AppRoutes.setup,
          pageBuilder: (ctx, s) => _slidePage(ctx, s, const SetupScreen())),
      GoRoute(
          path: AppRoutes.editProfile,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const SetupScreen(forceEdit: true))),
      GoRoute(
          path: AppRoutes.forgotPassword,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const ForgotPasswordScreen())),
      GoRoute(
          path: AppRoutes.resetPassword,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const ResetPasswordScreen())),

      // ── Main shell (bottom nav) ──
      // Every tab keeps its own page alive (TabStack): switching tabs shows
      // the other tab as it was left instead of building and loading it
      // again. Tabs are built the first time they are opened.
      StatefulShellRoute(
        builder: (ctx, state, shell) => MainShell(child: shell),
        navigatorContainerBuilder: (ctx, shell, children) =>
            TabStack(
                index: shell.currentIndex,
                // Short videos lie on the feed's tab and are pulled up and
                // down, not aside.
                onSwipe: GoRouterState.of(ctx).uri.path == AppRoutes.reels
                    ? null
                    : shell.goBranch,
                children: children),
        branches: [
          StatefulShellBranch(observers: [
            KeyboardDismissObserver()
          ], routes: [
            GoRoute(
                path: AppRoutes.feed,
                pageBuilder: (ctx, s) => _fadePage(ctx, s, const FeedScreen())),
            GoRoute(
                path: AppRoutes.reels,
                // Opened on top of the feed tab: on iPhone a swipe from the
                // edge goes back, as on every other page with a back arrow.
                pageBuilder: (ctx, s) => _slidePage(ctx, s,
                    ReelsScreen(initialReelId: s.uri.queryParameters['id']))),
          ]),
          StatefulShellBranch(observers: [
            KeyboardDismissObserver()
          ], routes: [
            GoRoute(
                path: AppRoutes.explore,
                pageBuilder: (ctx, s) =>
                    _fadePage(ctx, s, const ExploreScreen())),
          ]),
          StatefulShellBranch(observers: [
            KeyboardDismissObserver()
          ], routes: [
            GoRoute(
                path: AppRoutes.dmList,
                pageBuilder: (ctx, s) =>
                    _fadePage(ctx, s, const DmListScreen())),
          ]),
          StatefulShellBranch(observers: [
            KeyboardDismissObserver()
          ], routes: [
            GoRoute(
                path: AppRoutes.profile,
                pageBuilder: (ctx, s) =>
                    _fadePage(ctx, s, const ProfileScreen())),
          ]),
        ],
      ),

      // ── Full-screen overlays ──
      // Мэдэгдэл — feed-ийн хонхноос push хийдэг тул shell-ийн ГАДНА:
      // доод док харагдахгүй, буцах сум бүхий энгийн дэлгэц болно
      GoRoute(
          path: AppRoutes.notifications,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const NotificationsScreen())),
      GoRoute(path: AppRoutes.map, redirect: (_, __) => AppRoutes.explore),
      GoRoute(
          path: AppRoutes.createPost,
          pageBuilder: (ctx, s) => _sheetPage(ctx, s,
              CreatePostScreen(
                  lost: s.extra is LostMedia ? s.extra as LostMedia : null))),
      GoRoute(
          path: AppRoutes.postDetail,
          pageBuilder: (ctx, s) {
            final id = s.pathParameters['id'] ?? '';
            // Out of the tile that was tapped, when there was one.
            return switch (s.extra) {
              final ZoomFrom from => ZoomPage(
                  key: s.pageKey,
                  from: from,
                  photoTop: PostDetailScreen.photoTop,
                  child: PostDetailScreen(postId: id, photo: from.photo)),
              _ => _slidePage(ctx, s, PostDetailScreen(postId: id)),
            };
          }),
      GoRoute(
          path: AppRoutes.creator,
          pageBuilder: (ctx, s) => _slidePage(
              ctx, s, CreatorScreen(creatorId: s.pathParameters['id'] ?? ''))),
      GoRoute(
          path: '/qpay',
          redirect: (_, s) => AppRoutes.freeReleaseDestination(s.uri)),
      GoRoute(
          path: AppRoutes.qpay,
          redirect: (_, s) => AppRoutes.freeReleaseDestination(s.uri)),
      GoRoute(
          path: AppRoutes.dmThread,
          pageBuilder: (ctx, s) => _slidePage(
              ctx,
              s,
              DmThreadScreen(
                  threadId: s.pathParameters['id'] ?? '',
                  replyNote: s.uri.queryParameters['note']))),
      GoRoute(
          path: AppRoutes.groupThread,
          pageBuilder: (ctx, s) => _slidePage(
              ctx,
              s,
              GroupThreadScreen(
                  groupId: s.pathParameters['id'] ?? '',
                  groupName: s.uri.queryParameters['name']))),
      GoRoute(
          path: AppRoutes.hashtag,
          pageBuilder: (ctx, s) => _slidePage(
              ctx, s, HashtagScreen(tag: s.pathParameters['tag'] ?? ''))),
      GoRoute(
          path: AppRoutes.follows,
          pageBuilder: (ctx, s) => _slidePage(
              ctx,
              s,
              FollowListScreen(
                  userId: s.pathParameters['id'] ?? '',
                  showFollowers: s.uri.queryParameters['tab'] != 'following'))),
      GoRoute(
          path: AppRoutes.settings,
          pageBuilder: (ctx, s) => _slidePage(ctx, s, const SettingsScreen())),
      GoRoute(
          path: AppRoutes.changePassword,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const ChangePasswordScreen())),
      GoRoute(
          path: AppRoutes.deleteAccount,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const DeleteAccountScreen())),
      GoRoute(
          path: AppRoutes.business,
          pageBuilder: (ctx, s) => _slidePage(ctx, s, const BusinessScreen())),
      GoRoute(
          path: AppRoutes.affiliateUnlock,
          redirect: (_, s) => AppRoutes.freeReleaseDestination(s.uri)),
      GoRoute(
          path: AppRoutes.affiliate,
          redirect: (_, s) => AppRoutes.freeReleaseDestination(s.uri)),
      GoRoute(
          path: AppRoutes.invite,
          pageBuilder: (ctx, s) => _slidePage(ctx, s, const InviteScreen())),
      GoRoute(
          path: AppRoutes.feathers,
          pageBuilder: (ctx, s) => _slidePage(ctx, s, const FeathersScreen())),
      GoRoute(
          path: '${AppRoutes.feathers}/code/:ref',
          pageBuilder: (ctx, s) => _slidePage(
              ctx, s, VenueCodeScreen(venueRef: s.pathParameters['ref']!))),
      GoRoute(
          path: AppRoutes.goLive,
          pageBuilder: (ctx, s) => _sheetPage(
              ctx, s, const DarkSystemUi(child: GoLiveScreen()))),
      GoRoute(
          path: AppRoutes.liveView,
          // HTML5 video platform view — transition-гүй нээнэ
          pageBuilder: (ctx, s) => NoTransitionPage(
              key: s.pageKey,
              child: DarkSystemUi(
                  child: LivePager(liveId: s.pathParameters['id'] ?? '')))),
      GoRoute(
          path: AppRoutes.createStory,
          pageBuilder: (ctx, s) {
            final shared =
                s.extra is StoryShareDraft ? s.extra as StoryShareDraft : null;
            return _sheetPage(
                ctx,
                s,
                DarkSystemUi(
                    child: CreateStoryScreen(
                        initialImage: shared?.image,
                        sharedPostId: shared?.postId)));
          }),
      GoRoute(
          path: AppRoutes.createReel,
          pageBuilder: (ctx, s) => _sheetPage(ctx, s,
              CreateReelScreen(
                  lost: s.extra is LostMedia ? s.extra as LostMedia : null))),
      GoRoute(
          path: AppRoutes.createEvent,
          pageBuilder: (ctx, s) =>
              _sheetPage(ctx, s, const CreateEventScreen())),
      GoRoute(
          path: AppRoutes.venueEdit,
          pageBuilder: (ctx, s) => _slidePage(
              ctx,
              s,
              VenueEditScreen(
                  venueId: s.uri.queryParameters['id'],
                  createNew: s.uri.queryParameters['new'] == '1'))),
      GoRoute(
          path: AppRoutes.venueReviews,
          pageBuilder: (ctx, s) => _slidePage(ctx, s,
              VenueDetailScreen(venueId: s.pathParameters['id'] ?? ''))),
      GoRoute(
          path: AppRoutes.search,
          pageBuilder: (ctx, s) => _slidePage(
              ctx,
              s,
              SearchScreen(
                  typing: s.uri.queryParameters['typing'] == '1'))),
      GoRoute(
          path: AppRoutes.saved,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const SavedPostsScreen())),
      GoRoute(
          path: AppRoutes.savedCollection,
          pageBuilder: (ctx, s) => _slidePage(
              ctx,
              s,
              SavedCollectionScreen(
                  key: ValueKey(s.pathParameters['collectionId']),
                  collectionId: s.pathParameters['collectionId'] ?? ''))),
      GoRoute(
          path: AppRoutes.adminFeaturedEvents,
          pageBuilder: (ctx, s) => _slidePage(
              ctx, s, const AdminGate(child: AdminFeaturedEventsScreen()))),
      GoRoute(
          path: AppRoutes.adminFeaturedVenues,
          pageBuilder: (ctx, s) => _slidePage(
              ctx, s, const AdminGate(child: AdminFeaturedVenuesScreen()))),
      GoRoute(
          path: AppRoutes.adminFeathers,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const AdminFeathersScreen())),
      GoRoute(
          path: AppRoutes.adminPanel,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const AdminGate(child: AdminPanelScreen()))),
      GoRoute(
          path: AppRoutes.adminReports,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const AdminGate(child: AdminReportsScreen()))),
      GoRoute(
          path: AppRoutes.adminUsers,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const AdminGate(child: AdminUsersScreen()))),
      GoRoute(
          path: AppRoutes.adminAudit,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const AdminGate(child: AdminAuditScreen()))),
      GoRoute(
          path: AppRoutes.adminContent,
          pageBuilder: (ctx, s) =>
              _slidePage(ctx, s, const AdminGate(child: AdminContentScreen()))),
    ],

    // ── 404 — аппын өнгө/хэлбэрт нийцсэн хоосон төлөв ──
    errorBuilder: (context, state) => Scaffold(
      backgroundColor: AppColors.bgBase,
      body: SafeArea(
        child: EmptyState(
          icon: Icons.explore_off_rounded,
          title: tr('Хуудас олдсонгүй'),
          subtitle: tr('Хайсан хуудас устсан эсвэл холбоос буруу байна.'),
          action: GradientButton(
            label: tr('Нүүр рүү буцах'),
            size: GradientButtonSize.md,
            fullWidth: false,
            onPressed: () => context.go(AppRoutes.feed),
          ),
        ),
      ),
    ),
  );
});

/// Supabase auth state → GoRouter refresh
/// Нэвтрэлтийн төлөв + "профайлаа дуусгасан эсэх"-ийг router-т дамжуулна.
/// Global singleton — signIn болмогц GoRouter redirect дахин ажиллаж,
/// шинэ хэрэглэгчийг танилцуулга, setup руу, бүртгэлтэйг feed рүү аваачна.
final authGate = AuthGate();

class AuthGate extends ChangeNotifier {
  /// Нууц үг сэргээх горим — token_hash холбоос (pendingPasswordRecovery)
  /// эсвэл passwordRecovery event-ээр асна; нууц үг солимогц унтарна.
  bool recovery = pendingPasswordRecovery;
  late final StreamSubscription<AuthState> _authSubscription;

  /// What the redirect asks of the account, as the router was told it last.
  (String?, Object?, bool, bool)? _told;

  AuthGate({Stream<AuthState>? authStream}) {
    _authSubscription = (authStream ?? SupabaseService.authStream).listen((s) {
      if (s.event == AuthChangeEvent.passwordRecovery) recovery = true;
      if (s.event == AuthChangeEvent.signedIn ||
          s.event == AuthChangeEvent.signedOut) {
        _clearRecovery();
      }
      final user = s.session?.user;
      final now = (
        user?.id,
        user?.userMetadata?['setup_complete'],
        CommunityRules.isAccepted(user?.userMetadata),
        SecondStep.waitsFor(s.session),
      );
      // The sign-in renews itself every hour, which changes nothing here. Asked
      // again all the same, the router forgets what its pages were opened
      // with, and whoever opened one waits for its end for ever.
      final news = now != _told ||
          const {
            AuthChangeEvent.signedIn,
            AuthChangeEvent.signedOut,
            AuthChangeEvent.passwordRecovery
          }.contains(s.event);
      _told = now;
      if (news) notifyListeners();
    }, onError: (Object _, StackTrace __) {
      // A transient auth transport error is not a new login or logout.
      // The default guarded stream reports it; preserve routing state here.
    });
  }

  /// Whether this sign-in still waits for the code of the authenticator app.
  bool get needsSecondStep =>
      SecondStep.waitsFor(Supabase.instance.client.auth.currentSession);

  void _clearRecovery() {
    recovery = false;
    pendingPasswordRecovery = false;
  }

  @override
  void dispose() {
    unawaited(_authSubscription.cancel());
    super.dispose();
  }

  /// Нууц үг амжилттай солигдлоо — recovery горимоос гарна
  void finishRecovery() {
    _clearRecovery();
    notifyListeners();
  }

  /// Хэрэглэгч профайлаа дуусгаагүй (setup хийгээгүй) эсэх — СИНХРОН.
  /// Дохио нь auth user-ийн metadata дахь `setup_complete` — зөвхөн
  /// setup._save л тавьдаг тул presence/follow зэрэг бусад UPDATE
  /// үүнд нөлөөлөхгүй (updated_at-ийн адил найдваргүй биш). DB дуудлагагүй.
  bool get needsSetup {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return false;
    return user.userMetadata?['setup_complete'] != true ||
        !CommunityRules.isAccepted(user.userMetadata);
  }

  /// The account that went through the intro on this phone.
  static String? _introSeenBy;
  static const _introKey = 'intro_seen_by';

  /// Before the first page: the redirect cannot wait for the storage.
  static Future<void> restore() async {
    try {
      _introSeenBy = (await SharedPreferences.getInstance()).getString(_introKey);
    } catch (_) {}
  }

  /// Only a new account sees the intro, once, before it makes its profile.
  bool get needsIntro {
    final user = SupabaseService.currentUser;
    return user != null &&
        user.userMetadata?['setup_complete'] != true &&
        user.id != _introSeenBy;
  }

  static Future<void> finishIntro() async {
    final id = _introSeenBy = SupabaseService.currentUser?.id;
    if (id == null) return;
    try {
      await (await SharedPreferences.getInstance()).setString(_introKey, id);
    } catch (_) {
      // It shows once more after the app was closed.
    }
  }

  /// setup._save дараа шууд redirect-ийг сэргээхэд (metadata аль хэдийн шинэчлэгдсэн)
  void refresh() => notifyListeners();
}
