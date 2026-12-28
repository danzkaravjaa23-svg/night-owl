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
import 'package:night_owl_ub/core/theme/app_spacing.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/events/providers/event_provider.dart';
import 'package:night_owl_ub/features/feed/providers/saved_provider.dart';
import 'package:night_owl_ub/features/feed/providers/stories_provider.dart';
import 'package:night_owl_ub/features/feed/screens/feed_screen.dart';
import 'package:night_owl_ub/features/notifications/providers/notification_provider.dart';
import 'package:night_owl_ub/core/widgets/tonight_card.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/app_icons.dart';
import 'package:night_owl_ub/core/widgets/app_header.dart';
import 'package:night_owl_ub/features/feed/providers/feed_provider.dart';
import 'package:night_owl_ub/models/post.dart';

class _FollowingFixture extends FeedNotifier {
  _FollowingFixture() : super(followingOnly: true);
  @override
  Future<void> loadFeed({bool refresh = false}) async {
    state = AsyncValue.data([
      Post.fromJson({
        'id': 'post-beta',
        'user_id': 'beta',
        'caption': 'fixture caption beta',
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'profiles': {'id': 'beta', 'username': 'fixture_beta'}
      })
    ]);
  }
}

class _EmptyFollowingFixture extends FeedNotifier {
  _EmptyFollowingFixture() : super(followingOnly: true);
  @override
  Future<void> loadFeed({bool refresh = false}) async {
    hasMore.value = false;
    state = const AsyncValue.data([]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-only-anon-key',
      debug: false,
      httpClient: MockClient((request) async {
        final rows = request.url.path.endsWith('/posts')
            ? [
                for (final author in ['alpha', 'beta'])
                  {
                    'id': 'post-$author',
                    'user_id': author,
                    'caption': 'fixture caption $author',
                    'created_at': DateTime.now().toUtc().toIso8601String(),
                    'likes_count': 12345,
                    'comments_count': 23456,
                    'profiles': {'id': author, 'username': 'fixture_$author'},
                  },
              ]
            : [];
        return http.Response(jsonEncode(rows), 200,
            headers: {'content-type': 'application/json'}, request: request);
      }),
      authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false, localStorage: EmptyLocalStorage()),
    );
  });
  tearDown(() async => Supabase.instance.dispose());

  Future<GoRouter> render(WidgetTester tester, double width,
      {Brightness brightness = Brightness.dark,
      bool emptyFollowing = false,
      int unread = 0}) async {
    AppColors.isDarkMode = brightness == Brightness.dark;
    addTearDown(() => AppColors.isDarkMode = true);
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(initialLocation: '/feed', routes: [
      GoRoute(path: '/feed', builder: (_, __) => const FeedScreen()),
      for (final path in ['/reels', '/notifications', '/dm', '/story/create'])
        GoRoute(
            path: path,
            builder: (_, __) => Scaffold(body: Text('destination $path'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(null),
          currentProfileProvider.overrideWith((_) async => null),
          storiesProvider.overrideWith((_) async => []),
          savedPostIdsProvider.overrideWith((_) async => {}),
          feedFollowingIdsProvider.overrideWith((_) async => {'beta'}),
          followingFeedProvider.overrideWith((_) =>
              emptyFollowing ? _EmptyFollowingFixture() : _FollowingFixture()),
          upcomingEventsProvider.overrideWith((_) async => []),
          unreadNotifCountProvider.overrideWithValue(unread),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          theme: ThemeData(brightness: brightness),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.5)),
              child: child!),
        )));
    await tester.pumpAndSettle();
    return router;
  }

  for (final brightness in Brightness.values) {
    for (final width in [320.0, 420.0]) {
      testWidgets(
          'Social at $width in $brightness supports following filter with large text',
          (tester) async {
        await render(tester, width, brightness: brightness);
        expect(
            tester
                .widget<Scaffold>(find.byType(Scaffold).first)
                .backgroundColor,
            brightness == Brightness.dark
                ? AppColors.bgBaseDark
                : AppColors.bgBaseLight);
        expect(tester.takeException(), isNull);
        expect(find.byType(TonightCard), findsNothing);
        expect(find.text('Таны story'), findsOneWidget);
        expect(find.textContaining('fixture caption alpha', findRichText: true),
            findsWidgets);
        // The title is the filter, in one row with Reels.
        final title = find.byKey(const ValueKey('feed-title'));
        expect(tester.widget<Text>(title).data, 'Нийтлэл');
        expect(
            (tester.getCenter(title).dy -
                    tester.getCenter(find.byTooltip('Богино видео')).dy)
                .abs(),
            lessThan(6));
        expect(tester.getRect(title).right,
            lessThan(tester.getRect(find.byTooltip('Богино видео')).left));
        // Search is a field of its own, above everything else.
        expect(tester.getRect(find.byKey(const ValueKey('feed-search'))).bottom,
            lessThan(tester.getRect(find.text('Таны story')).top));
        await tester.tap(find.byTooltip('Нийтлэлийн шүүлтүүр'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Дагаж буй'));
        await tester.pumpAndSettle();
        expect(tester.widget<Text>(title).data, 'Дагаж буй');
        expect(tester.getRect(title).right,
            lessThan(tester.getRect(find.byTooltip('Богино видео')).left));
        expect(find.textContaining('fixture caption alpha', findRichText: true),
            findsNothing);
        expect(find.textContaining('fixture caption beta', findRichText: true),
            findsWidgets);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('Нийтлэлийн шүүлтүүр'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Эвентүүд'));
        await tester.pumpAndSettle();
        expect(find.text('Удахгүй болох эвент одоогоор алга.'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('empty following view offers a direct return to all posts',
      (tester) async {
    await render(tester, 320, emptyFollowing: true);
    await tester.tap(find.byTooltip('Нийтлэлийн шүүлтүүр'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Дагаж буй'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Бүх нийтлэл үзэх'));
    await tester.tap(find.text('Бүх нийтлэл үзэх'));
    await tester.pumpAndSettle();
    expect(find.textContaining('fixture caption alpha', findRichText: true),
        findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Story add, Reels and notifications retain working navigation',
      (tester) async {
    final router = await render(tester, 320);
    await tester.tap(find.byTooltip('Мэдэгдэл'));
    await tester.pumpAndSettle();
    expect(find.text('destination /notifications'), findsOneWidget);
    router.go('/feed');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.add));
    await tester.pumpAndSettle();
    expect(find.text('destination /story/create'), findsOneWidget);
    router.go('/feed');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Богино видео'));
    await tester.pumpAndSettle();
    expect(find.text('destination /reels'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Header bell badge announces unread notifications',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await render(tester, 320, unread: 3);
    // AppHeader-ийн GlassIconButton: тоо нь шошгонд, tooltip тоогүй хэвээр.
    expect(find.bySemanticsLabel('Мэдэгдэл, 3 шинэ'), findsOneWidget);
    expect(find.byTooltip('Мэдэгдэл'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    semantics.dispose();
  });

  testWidgets('the top bar leaves on the way down and is back on the way up',
      (tester) async {
    await render(tester, 320);
    tester.view.physicalSize = const Size(320, 480); // something to scroll
    await tester.pumpAndSettle();
    double bar() => tester.getSize(find.byKey(const ValueKey('feed-bar'))).height;
    final feed = find.byType(CustomScrollView).first;
    expect(bar(), AppHeader.height);
    await tester.drag(feed, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(bar(), 0);
    await tester.drag(feed, const Offset(0, 60));
    await tester.pumpAndSettle();
    expect(bar(), AppHeader.height);

    // Too short to scroll all at once, as after a block.
    await tester.drag(feed, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(bar(), 0);
    tester.view.physicalSize = const Size(320, 4000);
    await tester.pumpAndSettle();
    expect(bar(), AppHeader.height);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('without animations the top bar stays: the posts would jump',
      (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await render(tester, 320);
    tester.view.physicalSize = const Size(320, 480);
    await tester.pumpAndSettle();
    await tester.drag(
        find.byType(CustomScrollView).first, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const ValueKey('feed-bar'))).height,
        AppHeader.height);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('posts follow each other with a narrow 8 px gap',
      (tester) async {
    await render(tester, 420);
    // Instagram-style posts have no card frame: the gap is between one
    // post's content (its Column) and the next one's, 8 px below plus the
    // 2 px above the next author row.
    Rect content(String id) => tester.getRect(find
        .descendant(of: find.byKey(ValueKey(id)), matching: find.byType(Column))
        .first);
    final posts = [content('post-alpha'), content('post-beta')]
      ..sort((a, b) => a.top.compareTo(b.top));
    expect(posts[1].top - posts[0].bottom,
        moreOrLessEquals(AppSpacing.x2 + 2, epsilon: 0.5));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
