import 'package:night_owl_ub/features/profile/services/report_submission_service.dart';
import 'package:night_owl_ub/features/profile/services/safety_controls.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/app_icons.dart';
import 'package:night_owl_ub/features/feed/providers/reels_provider.dart';
import 'package:night_owl_ub/features/feed/providers/saved_provider.dart';
import 'package:night_owl_ub/features/feed/screens/reels_screen.dart';
import 'package:night_owl_ub/features/feed/services/hidden_posts.dart';
import 'package:night_owl_ub/features/feed/services/post_story_card.dart';
import 'package:night_owl_ub/features/feed/services/reel_taste.dart';
import 'package:night_owl_ub/models/post.dart';
import 'package:night_owl_ub/features/feed/widgets/story_video.dart';
import 'package:night_owl_ub/features/discovery/services/discovery_service.dart';

Map<String, dynamic> _authSession(String me) {
  final payload = base64Url
      .encode(utf8.encode(jsonEncode({
        'sub': me,
        'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
      })))
      .replaceAll('=', '');
  return {
    'access_token': 'fixture.$payload.fixture',
    'refresh_token': 'fixture-refresh',
    'token_type': 'bearer',
    'expires_in': 3600,
    'user': {
      'id': me,
      'aud': 'authenticated',
      'created_at': '2026-10-05T00:00:00Z'
    },
  };
}

/// Records the post handed to "Story-доо нэмэх" instead of drawing it.
class _StoryShare extends PostStoryShare {
  final posts = <Post>[];
  @override
  Future<Uint8List?> prepare(Post post) async {
    posts.add(post);
    return Uint8List.fromList([1, 2, 3]);
  }
}

Map<String, dynamic> _reel(String id) => {
      'id': id,
      'user_id': 'author-$id',
      'media_url': 'https://media.test/$id.mp4',
      'media_type': 'video',
      'caption': 'Caption for $id',
      'profiles': {'username': 'venue_$id'},
      'likes_count': 3,
      'comments_count': 1,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Future<http.Response> Function(http.Request) reply;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    reply = (request) async => http.Response('[]', 200,
        headers: {'content-type': 'application/json'}, request: request);
    await Supabase.initialize(
        url: 'https://example.test',
        anonKey: 'test-only-key',
        debug: false,
        httpClient: MockClient((request) => reply(request)),
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false, localStorage: EmptyLocalStorage()));
  });
  tearDown(() async => Supabase.instance.dispose());

  Future<GoRouter> render(WidgetTester tester,
      {String selected = 'clip-2',
      Future<List<Map<String, dynamic>>> Function()? following,
      Future<List<Map<String, dynamic>>> Function()? all,
      Set<String> saved = const {},
      Set<String> muted = const {},
      Size size = const Size(390, 900),
      double textScale = 1,
      Brightness brightness = Brightness.dark,
      Widget? coveredPage,
      bool fromHome = false,
      PostStoryShare? storyShare}) async {
    AppColors.isDarkMode = brightness == Brightness.dark;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      AppColors.isDarkMode = true;
    });
    final reels = selected.isEmpty ? '/reels' : '/reels?id=$selected';
    final router =
        GoRouter(initialLocation: fromHome ? '/home' : reels, routes: [
      GoRoute(
          path: '/home',
          builder: (_, __) => const Scaffold(body: Text('Home screen'))),
      GoRoute(
          path: '/reels',
          builder: (_, state) =>
              ReelsScreen(initialReelId: state.uri.queryParameters['id'])),
      GoRoute(
          path: '/search',
          builder: (_, __) =>
              coveredPage ?? const Scaffold(body: Text('Covered screen'))),
      GoRoute(
          path: '/reels/create',
          builder: (_, __) => const Scaffold(body: Text('Create screen'))),
      GoRoute(
          path: '/story/create',
          builder: (_, state) => Scaffold(
              body: Text('Story composer '
                  '${(state.extra as StoryShareDraft?)?.postId}'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          reportSubmissionServiceProvider.overrideWithValue(
              ReportSubmissionService(
                  client: Supabase.instance.client,
                  httpClient: MockClient((request) => reply(request)))),
          reelsProvider.overrideWith((_) =>
              all?.call() ??
              Future.value(List.generate(3, (i) => _reel('clip-$i')))),
          followingReelsProvider.overrideWith((_) =>
              following?.call() ?? Future.value([_reel('followed-old')])),
          savedPostIdsProvider.overrideWith((_) async => saved),
          mutesProvider.overrideWith((_) async =>
              {for (final id in muted) id: const MuteState(posts: true)}),
          if (storyShare != null)
            postStoryShareProvider.overrideWithValue(storyShare),
        ],
        child: MaterialApp.router(
            routerConfig: router,
            theme: ThemeData(brightness: brightness),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!))));
    if (fromHome) {
      await tester.pump();
      unawaited(router.push(reels));
    }
    // The selected page jumps after the async data frame; don't settle an
    // intentionally animated video screen's music-disc ticker.
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    return router;
  }

  List<StoryVideoView> players(WidgetTester tester) => tester
      .widgetList<StoryVideoView>(
          find.byType(StoryVideoView, skipOffstage: false))
      .toList();

  testWidgets('pending optional metadata does not block content and can retry',
      (tester) async {
    final pending = Completer<http.Response>();
    var hold = true;
    reply = (request) async {
      if (request.url.path == '/auth/v1/token') {
        return http.Response(jsonEncode(_authSession('viewer')), 200,
            headers: {'content-type': 'application/json'}, request: request);
      }
      if (hold &&
          (request.url.path == '/rest/v1/follows' ||
              request.url.path == '/rest/v1/likes')) {
        return pending.future;
      }
      return http.Response('[]', 200,
          headers: {'content-type': 'application/json'}, request: request);
    };
    await Supabase.instance.client.auth
        .signInWithPassword(email: 'fixture@example.test', password: 'fixture');
    await render(tester);
    expect(find.text('Caption for clip-2').hitTestable(), findsOneWidget);
    expect(players(tester).where((video) => video.active), hasLength(1));
    await tester.pump(const Duration(seconds: 11));
    expect(find.byTooltip('Үйлдлүүдийг дахин ачаалах'), findsOneWidget);
    hold = false;
    await tester.tap(find.byTooltip('Үйлдлүүдийг дахин ачаалах'));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(find.byTooltip('Үйлдлүүдийг дахин ачаалах'), findsNothing);
    pending.complete(http.Response('[]', 200,
        headers: {'content-type': 'application/json'}));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  for (final activation in [
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.space
  ]) {
    testWidgets('rail actions expose names and support ${activation.keyLabel}',
        (tester) async {
      final semantics = tester.ensureSemantics();

      await render(tester);
      final action = find.bySemanticsLabel('Бусад үйлдэл').hitTestable();
      expect(action, findsOneWidget);
      // Traverse actual keyboard focus until the More action owns it.
      for (var i = 0;
          i < 30 &&
              !Focus.of(tester
                      .element(find.byIcon(AppIcons.more).hitTestable()))
                  .hasFocus;
          i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(
          Focus.of(tester.element(find.byIcon(AppIcons.more).hitTestable()))
              .hasFocus,
          isTrue);
      await tester.sendKeyEvent(activation);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Мэдэгдэх'), findsOneWidget);
      semantics.dispose();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }

  for (final denied in [false, true]) {
    testWidgets(
        'old like completion denied=$denied cannot change the next account',
        (tester) async {
      final pending = Completer<http.Response>();
      var account = 'account-a';
      var writes = 0;
      reply = (request) async {
        if (request.url.path == '/auth/v1/token') {
          return http.Response(jsonEncode(_authSession(account)), 200,
              headers: {'content-type': 'application/json'}, request: request);
        }
        if (request.url.path == '/rest/v1/likes' && request.method != 'GET') {
          writes++;
          if (writes == 1) return pending.future;
        }
        return http.Response('[]', 200,
            headers: {'content-type': 'application/json'}, request: request);
      };
      await Supabase.instance.client.auth.signInWithPassword(
          email: 'fixture@example.test', password: 'fixture');
      await render(tester);
      final container =
          ProviderScope.containerOf(tester.element(find.byType(ReelsScreen)));
      await tester.tap(find.byIcon(AppIcons.like).hitTestable());
      await tester.pump();
      expect(writes, 1);
      account = 'account-b';
      await Supabase.instance.client.auth
          .signInWithPassword(email: 'other@example.test', password: 'fixture');
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(container.read(sessionUserIdProvider), 'account-b');
      await tester.tap(find.byIcon(AppIcons.like).hitTestable());
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      expect(writes, 2,
          reason: 'The old account must not lock the next account action.');
      pending.complete(http.Response(
          denied ? '{"code":"42501","message":"Denied"}' : '[]',
          denied ? 403 : 200,
          headers: {'content-type': 'application/json'}));
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      expect(find.byIcon(AppIcons.likeActive).hitTestable(), findsOneWidget);
      expect(find.text('4').hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }

  for (final brightness in [Brightness.dark, Brightness.light]) {
    testWidgets(
        'Reels empty and error states scroll at 320px and 2x text in $brightness',
        (tester) async {
      var fail = true;
      await render(tester,
          selected: '',
          size: const Size(320, 480),
          textScale: 2,
          brightness: brightness, all: () async {
        if (fail) throw StateError('fixture unavailable');
        return [];
      });
      expect(tester.takeException(), isNull);
      expect(find.text('Ачаалж чадсангүй'), findsOneWidget);
      final retry = find.text('Дахин оролдох');
      await tester.ensureVisible(retry);
      fail = false;
      await tester.tap(retry);
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Контент алга байна'), findsOneWidget);
      expect(find.text('Discovery'), findsNothing);
      await tester.ensureVisible(find.text('Дахин ачаалах'));
      expect(find.text('Дахин ачаалах').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    testWidgets('Reels controls fit 320px with 1.5x text in $brightness',
        (tester) async {
      await render(tester,
          size: const Size(320, 720), textScale: 1.5, brightness: brightness);
      expect(tester.takeException(), isNull);
      expect(find.text('Танд').hitTestable(), findsOneWidget);
      expect(find.text('Дагадаг').hitTestable(), findsOneWidget);
      expect(tester.getSize(find.byTooltip('Хайх')).height,
          greaterThanOrEqualTo(44));
      await tester.tap(find.byIcon(Icons.volume_off_rounded));
      await tester.pump();
      expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
      await tester.tap(find.byIcon(AppIcons.search));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Covered screen'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }

  testWidgets(
      'Following shows its server results without injecting a shared ID',
      (tester) async {
    await render(tester);
    await tester.tap(find.text('Дагадаг'));
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(players(tester).where((video) => video.active).single.url,
        'https://media.test/followed-old.mp4');
    expect(find.text('Caption for followed-old').hitTestable(), findsOneWidget);
    expect(players(tester).any((video) => video.url.endsWith('clip-2.mp4')),
        isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a late Following response cannot replace the For You tab',
      (tester) async {
    final pending = Completer<List<Map<String, dynamic>>>();
    await render(tester, following: () => pending.future);
    await tester.tap(find.text('Дагадаг'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(players(tester), isEmpty);
    await tester.tap(find.text('Танд'));
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    pending.complete([_reel('late-followed')]);
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(players(tester).where((video) => video.active).single.url,
        'https://media.test/clip-2.mp4');
    expect(
        players(tester).any((video) => video.url.endsWith('late-followed.mp4')),
        isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('Following retry keeps its tab and never shows unrelated clips',
      (tester) async {
    var attempts = 0;
    await render(tester, following: () async {
      if (++attempts == 1) throw StateError('Offline');
      return [_reel('retried-followed')];
    });
    await tester.tap(find.text('Дагадаг'));
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Ачаалж чадсангүй'), findsOneWidget);
    expect(players(tester), isEmpty);
    await tester.tap(find.text('Дахин оролдох'));
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(attempts, 2);
    expect(players(tester).where((video) => video.active).single.url,
        'https://media.test/retried-followed.mp4');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('returning after a privacy change rechecks cached reels',
      (tester) async {
    var restricted = false;
    var loads = 0;
    await render(tester, all: () async {
      loads++;
      return restricted ? [] : List.generate(3, (i) => _reel('clip-$i'));
    },
        coveredPage: Consumer(
            builder: (context, ref, _) => Scaffold(
                  body: TextButton(
                      onPressed: () {
                        restricted = true;
                        ref.read(socialVersionProvider.notifier).state++;
                        context.pop();
                      },
                      child: const Text('Fixture privacy change')),
                )));
    await tester.tap(find.byIcon(AppIcons.search));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Fixture privacy change'));
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(loads, 2);
    expect(players(tester), isEmpty);
    expect(find.text('Энэ бичлэг устгагдсан эсвэл харах боломжгүй байна.'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  for (final denied in [false, true]) {
    testWidgets('Reel report reaches the server and preserves denial=$denied',
        (tester) async {
      final reported = <Map<String, dynamic>>[];
      final submitted = Completer<http.Response>();
      http.Request? reportRequest;
      reply = (request) async {
        if (request.url.path == '/auth/v1/token') {
          return http.Response(jsonEncode(_authSession('fixture-viewer')), 200,
              headers: {'content-type': 'application/json'}, request: request);
        }
        if (request.url.path == '/rest/v1/rpc/report_ugc') {
          reportRequest = request;
          reported
              .add(Map<String, dynamic>.from(jsonDecode(request.body) as Map));
          return submitted.future;
        }
        return http.Response('[]', 200,
            headers: {'content-type': 'application/json'}, request: request);
      };
      await Supabase.instance.client.auth.signInWithPassword(
          email: 'fixture@example.test', password: 'fixture-password');
      await render(tester);
      await tester.tap(find.byIcon(AppIcons.more).hitTestable());
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(players(tester).every((video) => !video.active), isTrue);
      await tester.tap(find.text('Мэдэгдэх'));
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Юунд мэдээлэх вэ?'), findsOneWidget);
      expect(reported, isEmpty);
      await tester.ensureVisible(find.text('Залилан, луйвар эсвэл спам'));
      await tester.pump();
      await tester.tap(find.text('Залилан, луйвар эсвэл спам'));
      await tester.pump();
      await tester.ensureVisible(find.text('Модераторт илгээх'));
      await tester.tap(find.text('Модераторт илгээх'));
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(reported, [
        {
          'p_target_type': 'post',
          'p_target_id': 'clip-2',
          'p_reason': 'spam',
          'p_details': null,
        }
      ]);
      expect(find.textContaining('Мэдээлэл хүлээн авлаа'), findsNothing);
      submitted.complete(denied
          ? http.Response('{"code":"42501","message":"Denied"}', 403,
              headers: {'content-type': 'application/json'},
              request: reportRequest)
          : http.Response(
              jsonEncode('20000000-0000-4000-8000-000000000001'), 200,
              request: reportRequest));
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      // Observe the two-second receipt toast before it expires.
      expect(find.textContaining('PostgrestException'), findsNothing);
      expect(find.textContaining('Мэдэгдлийг хүлээн авлаа'), findsNothing);
      if (denied) {
        expect(find.textContaining('Энэ үйлдлийг хийх эрхгүй'), findsOneWidget);
      } else {
        expect(find.textContaining('Мэдээлэл хүлээн авлаа'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }

  for (final initiallySaved in [false, true]) {
    for (final denied in [false, true]) {
      testWidgets(
          'Reel save initially=$initiallySaved denied=$denied guards duplicate taps',
          (tester) async {
        final saved = {if (initiallySaved) 'clip-2'};
        final pending = Completer<http.Response>();
        http.Request? heldRequest;
        var writes = 0;
        reply = (request) async {
          if (request.url.path == '/auth/v1/token') {
            return http.Response(
                jsonEncode(_authSession('fixture-viewer')), 200,
                headers: {'content-type': 'application/json'},
                request: request);
          }
          if (request.url.path == '/rest/v1/saved_posts' &&
              request.method != 'GET') {
            writes++;
            heldRequest = request;
            final response = await pending.future;
            if (!denied) {
              initiallySaved ? saved.remove('clip-2') : saved.add('clip-2');
            }
            return response;
          }
          return http.Response('[]', 200,
              headers: {'content-type': 'application/json'}, request: request);
        };
        await Supabase.instance.client.auth.signInWithPassword(
            email: 'fixture@example.test', password: 'fixture-password');
        await render(tester, saved: saved);
        await tester.tap(find
            .byIcon(initiallySaved ? AppIcons.saveActive : AppIcons.save)
            .hitTestable());
        for (var frame = 0; frame < 5; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.tap(find
            .byIcon(initiallySaved ? AppIcons.save : AppIcons.saveActive)
            .hitTestable());
        await tester.pump();
        expect(writes, 1);
        expect(heldRequest!.method, initiallySaved ? 'DELETE' : 'POST');
        if (initiallySaved) {
          expect(heldRequest!.url.queryParameters['post_id'], 'eq.clip-2');
          expect(
              heldRequest!.url.queryParameters['user_id'], 'eq.fixture-viewer');
        } else {
          expect(jsonDecode(heldRequest!.body),
              {'user_id': 'fixture-viewer', 'post_id': 'clip-2'});
        }
        expect(find.text('Хадгаллаа'), findsNothing);
        pending.complete(denied
            ? http.Response('{"code":"42501","message":"Denied"}', 403,
                headers: {'content-type': 'application/json'},
                request: heldRequest)
            : http.Response('', 204, request: heldRequest));
        for (var frame = 0; frame < 5; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final expectedSaved = denied ? initiallySaved : !initiallySaved;
        expect(
            find
                .byIcon(expectedSaved ? AppIcons.saveActive : AppIcons.save)
                .hitTestable(),
            findsOneWidget);
        if (denied) {
          expect(find.text('Хадгаллаа'), findsNothing);
          expect(
              find.text(initiallySaved
                  ? 'Хадгалснаа хасаж чадсангүй'
                  : 'Хадгалж чадсангүй. Дахин оролдоно уу'),
              findsOneWidget);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      });
    }
  }

  testWidgets(
      'selected preview ID is the visible playing page, not the first reel',
      (tester) async {
    await render(tester);
    expect(tester.takeException(), isNull);
    // The tapped one is on top; what is recommended follows it.
    expect(tester.widget<PageView>(find.byType(PageView)).controller?.page, 0);
    expect(
        players(tester)
            .where((video) => video.active)
            .map((video) => video.url),
        ['https://media.test/clip-2.mp4']);
    expect(find.text('Caption for clip-2').hitTestable(), findsOneWidget);
    expect(find.text('Caption for clip-0').hitTestable(), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
      'backgrounding and a covered route pause the active video then resume it',
      (tester) async {
    final router = await render(tester);
    expect(players(tester).where((video) => video.active), hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(players(tester).every((video) => !video.active), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(players(tester).where((video) => video.active).single.url,
        'https://media.test/clip-2.mp4');

    // This invokes the viewer's own navigation, including its immediate pause
    // before the route transition has finished.
    await tester.tap(find.byIcon(AppIcons.search));
    await tester.pump();
    expect(players(tester), isNotEmpty);
    expect(players(tester).every((video) => !video.active), isTrue);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Covered screen'), findsOneWidget);
    expect(players(tester).every((video) => !video.active), isTrue);
    router.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(players(tester).where((video) => video.active).single.url,
        'https://media.test/clip-2.mp4');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a reel stopped by hand stays so after the notification shade',
      (tester) async {
    await render(tester);
    StoryVideoView front() =>
        players(tester).where((video) => video.active).single;
    await tester.tapAt(const Offset(200, 450)); // the first one is for sound
    await tester.pump();
    await tester.tapAt(const Offset(200, 450));
    await tester.pump();
    expect(front().paused!.value, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(players(tester).every((video) => !video.active), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(front().paused!.value, isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('holding a reel plays it at 2x; the menu keeps a chosen speed',
      (tester) async {
    await render(tester);
    StoryVideoView active() =>
        players(tester).where((video) => video.active).single;
    expect(active().speed?.value, 1);
    expect(find.byKey(const ValueKey('video-speed-pill')), findsNothing);

    final gesture = await tester.startGesture(const Offset(200, 450));
    await tester.pump(const Duration(milliseconds: 700));
    expect(active().speed?.value, 2);
    expect(find.byKey(const ValueKey('video-speed-pill')), findsOneWidget);
    await gesture.up();
    await tester.pump();
    expect(active().speed?.value, 1);
    expect(find.byKey(const ValueKey('video-speed-pill')), findsNothing);
    // Letting go is not a tap: the reel did not pause.
    expect(find.byIcon(Icons.pause_rounded), findsNothing);

    // "..." → 1.5x holds for this reel and the next ones.
    await tester.tap(find.byIcon(AppIcons.more).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('reel-speed-1.5')));
    await tester.pump();
    // Close the menu (the reel waits while it is open).
    await tester.tapAt(const Offset(200, 80));
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(active().speed?.value, 1.5);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('"Танд" puts watched videos last and remembers how one was left',
      (tester) async {
    reply = (request) async => http.Response(
        request.url.path == '/auth/v1/token'
            ? jsonEncode(_authSession('viewer'))
            : request.url.path == '/rest/v1/profiles'
                ? jsonEncode([
                    {
                      'likes': [
                        {
                          'posts': {'user_id': 'author-clip-2'}
                        }
                      ]
                    }
                  ])
                : '[]',
        200,
        headers: {'content-type': 'application/json'},
        request: request);
    await Supabase.instance.client.auth
        .signInWithPassword(email: 'fixture@example.test', password: 'fixture');
    await ReelHistory.add('viewer', 'clip-0', 'author-clip-0', ReelMark.part);
    await render(tester, selected: '');
    // clip-2 is by somebody whose post was liked; clip-0 was watched before.
    List<String> order() => [
          for (final i in [0, 1, 2])
            ((tester.widget<PageView>(find.byType(PageView)).childrenDelegate
                            as SliverChildBuilderDelegate)
                        .builder(tester.element(find.byType(PageView)), i)!
                    .key as ValueKey<String>)
                .value
        ];
    expect(order(), ['reel-clip-2', 'reel-clip-1', 'reel-clip-0']);

    players(tester).firstWhere((video) => video.active).progress!.value = .95;
    tester
        .widget<PageView>(find.byType(PageView))
        .controller!
        .jumpToPage(1);
    await tester.pump();
    players(tester).firstWhere((video) => video.active).progress!.value = .1;
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    final marks = (await ReelHistory.of('viewer'))
        .map((id, watch) => MapEntry(id, watch.mark));
    expect(marks, {
      'clip-0': ReelMark.part,
      'clip-2': ReelMark.through,
      'clip-1': ReelMark.skipped,
    });
  });

  testWidgets('"Сонирхолгүй" takes the video away and can be taken back',
      (tester) async {
    reply = (request) async => http.Response(
        request.url.path == '/auth/v1/token'
            ? jsonEncode(_authSession('viewer'))
            : '[]',
        200,
        headers: {'content-type': 'application/json'},
        request: request);
    await Supabase.instance.client.auth
        .signInWithPassword(email: 'fixture@example.test', password: 'fixture');
    await render(tester);
    Future<void> frames() async {
      for (var frame = 0; frame < 6; frame++) {
        await tester.pump(const Duration(milliseconds: 150));
      }
    }

    String playing() =>
        players(tester).where((video) => video.active).single.url;
    expect(playing(), 'https://media.test/clip-2.mp4');
    await tester.tap(find.byIcon(AppIcons.more).hitTestable());
    await frames();
    await tester.tap(find.byKey(const ValueKey('reel-refuse')));
    await frames();
    expect(playing(), 'https://media.test/clip-0.mp4');
    expect(await HiddenPosts.of('viewer'), {'clip-2'});
    expect((await ReelHistory.of('viewer'))['clip-2']!.mark, ReelMark.refused);
    // The notice goes by itself although it has a button.
    expect(tester.widget<SnackBar>(find.byType(SnackBar)).persist, isFalse);

    await tester.tap(find.text('Буцаах'));
    await frames();
    expect(playing(), 'https://media.test/clip-2.mp4');
    expect(await HiddenPosts.of('viewer'), isEmpty);
    expect(await ReelHistory.of('viewer'), isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  Future<void> frames(WidgetTester tester) async {
    for (var frame = 0; frame < 6; frame++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
  }

  String playing(WidgetTester tester) =>
      players(tester).where((video) => video.active).single.url;

  /// [held] answers one kind of question later.
  Future<void> signIn({Future<String>? Function(String path)? held}) {
    reply = (request) async => http.Response(
        await held?.call(request.url.path) ??
            (request.url.path == '/auth/v1/token'
                ? jsonEncode(_authSession('viewer'))
                : '[]'),
        200,
        headers: {'content-type': 'application/json'},
        request: request);
    return Supabase.instance.client.auth
        .signInWithPassword(email: 'fixture@example.test', password: 'fixture');
  }

  testWidgets('only the first opening waits for what I like', (tester) async {
    final answer = Completer<String>();
    var asked = 0;
    await signIn(held: (path) {
      if (path != '/rest/v1/profiles') return null;
      asked++;
      return answer.future;
    });
    final router = await render(tester, fromHome: true);
    expect(players(tester), isEmpty);
    answer.complete('[]');
    await frames(tester);
    expect(playing(tester), 'https://media.test/clip-2.mp4');
    router.pop();
    await frames(tester);
    unawaited(router.push('/reels?id=clip-1'));
    await frames(tester);
    expect(playing(tester), 'https://media.test/clip-1.mp4');
    expect(asked, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a tapped video that was refused does not come back with the tab',
      (tester) async {
    await signIn();
    await render(tester);
    expect(playing(tester), 'https://media.test/clip-2.mp4');
    await tester.tap(find.byIcon(AppIcons.more).hitTestable());
    await frames(tester);
    await tester.tap(find.byKey(const ValueKey('reel-refuse')));
    await frames(tester);
    await tester.tap(find.text('Дагадаг'));
    await frames(tester);
    await tester.tap(find.text('Танд'));
    await frames(tester);
    expect(playing(tester), isNot(contains('clip-2')));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
      'blocked from the report window, the author of the tapped video is gone '
      'and the others go on', (tester) async {
    await signIn();
    var blocked = false;
    var loads = 0;
    await render(tester, all: () async {
      loads++;
      return [_reel('clip-0'), if (!blocked) _reel('clip-2')];
    });
    expect(playing(tester), 'https://media.test/clip-2.mp4');
    // The answer may come while the menu is open again.
    await tester.tap(find.byIcon(AppIcons.more).hitTestable());
    await frames(tester);
    blocked = true;
    ProviderScope.containerOf(tester.element(find.byType(ReelsScreen)))
        .read(socialVersionProvider.notifier)
        .state++;
    await frames(tester);
    await tester.tapAt(const Offset(200, 80));
    await frames(tester);
    expect(loads, 2);
    expect(playing(tester), 'https://media.test/clip-0.mp4');
    expect(find.text('Ачаалж чадсангүй'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a video posted from Reels is what Reels goes on with',
      (tester) async {
    await signIn();
    final router = await render(tester,
        selected: '', all: () async => [_reel('clip-0'), _reel('new')]);
    await tester.tap(find.byIcon(AppIcons.add));
    await frames(tester);
    expect(find.text('Create screen'), findsOneWidget);
    router.go('/reels?id=new'); // as the composer leaves
    await frames(tester);
    expect(playing(tester), 'https://media.test/new.mp4');
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('leaving the composer without a video keeps the place',
      (tester) async {
    await signIn();
    var loads = 0;
    final router = await render(tester, selected: '', all: () async {
      loads++;
      return List.generate(3, (i) => _reel('clip-$i'));
    });
    tester.widget<PageView>(find.byType(PageView)).controller!.jumpToPage(1);
    await tester.pump();
    await tester.tap(find.byIcon(AppIcons.add));
    await frames(tester);
    router.pop();
    await frames(tester);
    expect(playing(tester), 'https://media.test/clip-1.mp4');
    expect(loads, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('"Дагах" and "Дагадаг" right after it bring the list',
      (tester) async {
    final followed = Completer<String>();
    final lists = <Completer<List<Map<String, dynamic>>>>[];
    await signIn(
        held: (path) =>
            path == '/rest/v1/rpc/set_follow' ? followed.future : null);
    await render(tester, following: () {
      lists.add(Completer());
      return lists.last.future;
    });
    await tester.tap(find.text('Дагах').hitTestable());
    await tester.pump();
    await tester.tap(find.text('Дагадаг'));
    await frames(tester);
    expect(lists, hasLength(1));
    followed.complete('"following"');
    await frames(tester);
    expect(lists, hasLength(2), reason: 'the first one was thrown away');
    lists.last.complete([_reel('followed')]);
    await frames(tester);
    expect(playing(tester), 'https://media.test/followed.mp4');
    lists.first.complete([]);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('"Дагах" stays when whom I follow is answered after it',
      (tester) async {
    final before = Completer<String>();
    await signIn(
        held: (path) => switch (path) {
              '/rest/v1/follows' => before.future,
              '/rest/v1/rpc/set_follow' => Future.value('"following"'),
              _ => null,
            });
    await render(tester);
    await tester.tap(find.text('Дагах').hitTestable());
    await frames(tester);
    before.complete('[{"following_id":"somebody"}]');
    await frames(tester);
    expect(find.text('Дагах').hitTestable(), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('an opening after one that failed asks again', (tester) async {
    var fail = true, loads = 0;
    final router = await render(tester, fromHome: true, selected: '',
        all: () async {
      loads++;
      if (fail) throw StateError('offline');
      return [_reel('clip-0')];
    });
    expect(find.text('Ачаалж чадсангүй'), findsOneWidget);
    router.pop();
    await frames(tester);
    fail = false;
    unawaited(router.push('/reels'));
    await frames(tester);
    expect(playing(tester), 'https://media.test/clip-0.mp4');
    expect(loads, 2);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a video that was deleted on its own page is gone here too',
      (tester) async {
    var deleted = false;
    await render(tester,
        all: () async => [_reel('clip-0'), if (!deleted) _reel('clip-2')],
        coveredPage: Consumer(
            builder: (context, ref, _) => Scaffold(
                    body: TextButton(
                  onPressed: () {
                    deleted = true;
                    ref.read(postsVersionProvider.notifier).state++;
                    context.pop();
                  },
                  child: const Text('Fixture delete'),
                ))));
    expect(playing(tester), 'https://media.test/clip-2.mp4');
    await tester.tap(find.byIcon(AppIcons.search));
    await frames(tester);
    await tester.tap(find.text('Fixture delete'));
    await frames(tester);
    expect(playing(tester), 'https://media.test/clip-0.mp4');
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('muted people are in neither tab', (tester) async {
    await signIn();
    await render(tester,
        selected: '',
        muted: {'author-clip-0', 'author-muted'},
        following: () async => [_reel('muted'), _reel('followed')]);
    expect(playing(tester), 'https://media.test/clip-1.mp4');
    await tester.tap(find.text('Дагадаг'));
    await frames(tester);
    expect(playing(tester), 'https://media.test/followed.mp4');
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('"Буцаах" takes back the one that was hidden last',
      (tester) async {
    await signIn();
    await render(tester);
    for (final id in ['clip-2', 'clip-0']) {
      // Without the dock the first notice lies over the second one's button.
      tester
          .widget<TextButton>(find.descendant(
              of: find.byKey(ValueKey('reel-$id')),
              matching: find.widgetWithIcon(TextButton, AppIcons.more)))
          .onPressed!();
      await frames(tester);
      await tester.tap(find.byKey(const ValueKey('reel-refuse')));
      await frames(tester);
    }
    expect(await HiddenPosts.of('viewer'), {'clip-2', 'clip-0'});
    await tester.tap(find.text('Буцаах'));
    await frames(tester);
    expect(await HiddenPosts.of('viewer'), {'clip-2'});
    expect(playing(tester), 'https://media.test/clip-0.mp4');
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a sign-in that renews itself does not lose what I like',
      (tester) async {
    final likes = Completer<String>();
    await signIn(
        held: (path) => path == '/rest/v1/likes' ? likes.future : null);
    await render(tester);
    await Supabase.instance.client.auth.refreshSession();
    likes.complete('[{"post_id":"clip-2"}]');
    await frames(tester);
    expect(find.byIcon(AppIcons.likeActive).hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a follow request to a private account says it was sent',
      (tester) async {
    final asked = <String>[];
    reply = (request) async {
      if (request.url.path == '/auth/v1/token') {
        return http.Response(jsonEncode(_authSession('viewer')), 200,
            headers: {'content-type': 'application/json'}, request: request);
      }
      if (request.url.path == '/rest/v1/rpc/set_follow') {
        asked.add(request.body);
        return http.Response('"requested"', 200,
            headers: {'content-type': 'application/json'}, request: request);
      }
      return http.Response('[]', 200,
          headers: {'content-type': 'application/json'}, request: request);
    };
    await Supabase.instance.client.auth
        .signInWithPassword(email: 'fixture@example.test', password: 'fixture');
    await render(tester);

    await tester.tap(find.text('Дагах').hitTestable());
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(jsonDecode(asked.single),
        {'p_target': 'author-clip-2', 'p_follow': true});
    // Not followed yet, so the button is back; the notice says why.
    expect(find.text('Дагах').hitTestable(), findsOneWidget);
    expect(find.text('Дагах хүсэлт илгээлээ'), findsOneWidget);
    expect(
        ProviderScope.containerOf(tester.element(find.byType(ReelsScreen)),
                listen: false)
            .read(socialVersionProvider),
        0,
        reason: 'the feed underneath keeps its place');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
      'the sound line moves only when it does not fit, and asks for no '
      'frames when it is still', (tester) async {
    Map<String, dynamic> named(String name) => {
          ..._reel('clip-2'),
          'profiles': {'username': name}
        };
    const long = 'a_venue_with_a_name_far_too_long_for_one_line_of_a_reel';

    // Paused, so that the disc is still: what is left is the page's own
    // tickers, with or without one for the sound line.
    Future<int> tickers(String name) async {
      await render(tester, all: () async => [named(name)]);
      await tester.tapAt(const Offset(200, 450));
      await tester.pump(const Duration(seconds: 2));
      final count = tester.binding.transientCallbackCount;
      expect(find.text('@$name · эх дуу'), findsNWidgets(name == long ? 2 : 1),
          reason: 'a line too long follows itself in a loop');
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      return count;
    }

    final still = await tickers('short');
    final moving = await tickers(long);
    expect(moving, still + 1, reason: 'a line that fits asks for no frames');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long press on the like count lists who liked the reel',
      (tester) async {
    final asked = <Uri>[];
    reply = (request) async {
      final likers = request.url.path == '/rest/v1/likes' &&
          request.url.queryParameters.containsKey('post_id') &&
          (request.url.queryParameters['select'] ?? '').contains('profiles');
      if (likers) asked.add(request.url);
      return http.Response(
          jsonEncode(likers
              ? [
                  {
                    'user_id': 'u1',
                    'profiles': {'id': 'u1', 'username': 'bolor'}
                  }
                ]
              : []),
          200,
          headers: {'content-type': 'application/json'},
          request: request);
    };
    await render(tester);
    expect(players(tester).where((video) => video.active), hasLength(1));
    await tester.longPress(find.bySemanticsLabel('Таалагдах, 3').hitTestable());
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Лайк дарсан хүмүүс'), findsOneWidget);
    expect(find.text('bolor'), findsOneWidget);
    expect(asked.single.queryParameters['post_id'], 'eq.clip-2');
    expect(players(tester).where((video) => video.active), isEmpty,
        reason: 'the video waits behind the list');

    await tester.tap(find.byTooltip('Хаах').last);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('bolor'), findsNothing);
    expect(players(tester).where((video) => video.active), hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('"Story-доо нэмэх" in the menu makes a story of the reel',
      (tester) async {
    final share = _StoryShare();
    await render(tester, storyShare: share);
    await tester.tap(find.byIcon(AppIcons.more).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('reel-share-to-story')));
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(share.posts.single.id, 'clip-2');
    // The author comes along for the card even though the row has no id.
    expect(share.posts.single.author?.username, 'venue_clip-2');
    expect(share.posts.single.author?.id, 'author-clip-2');
    expect(find.text('Story composer clip-2'), findsOneWidget);
    // The reel under the composer is paused.
    expect(players(tester).where((video) => video.active), isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a swipe to the right anywhere on a reel goes back',
      (tester) async {
    await render(tester, fromHome: true);
    expect(find.text('Caption for clip-2').hitTestable(), findsOneWidget);
    expect(find.text('Home screen').hitTestable(), findsNothing);

    // A short, slow sideways drag slides the reel and lets it settle back.
    await tester.timedDragFrom(const Offset(200, 450), const Offset(60, 0),
        const Duration(milliseconds: 900));
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ReelsScreen), findsOneWidget);
    expect(find.text('Home screen').hitTestable(), findsNothing);

    // An upward swipe still moves to another reel, not back.
    await tester.dragFrom(const Offset(200, 600), const Offset(0, -400));
    for (var frame = 0; frame < 6; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ReelsScreen), findsOneWidget);
    expect(find.text('Home screen').hitTestable(), findsNothing);

    // A long swipe to the right from the middle of the video goes back.
    await tester.dragFrom(const Offset(120, 450), const Offset(220, 0));
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ReelsScreen), findsNothing);
    expect(find.text('Home screen').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('selected clip outside the current list is fetched and shown',
      (tester) async {
    final requested = <String?>[];
    reply = (request) async {
      requested.add(request.url.queryParameters['id']);
      return http.Response(jsonEncode([_reel('older-clip')]), 200,
          headers: {'content-type': 'application/json'}, request: request);
    };
    await render(tester, selected: 'older-clip');
    expect(requested, contains('eq.older-clip'));
    expect(players(tester).where((video) => video.active).single.url,
        'https://media.test/older-clip.mp4');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
      'unavailable selected clip never silently plays a different video',
      (tester) async {
    await render(tester, selected: 'deleted-clip');
    expect(find.text('Энэ бичлэг устгагдсан эсвэл харах боломжгүй байна.'),
        findsOneWidget);
    expect(players(tester), isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('delete remains removed after pending optional metadata finishes',
      (tester) async {
    const me = 'author-clip-2';
    final pendingFollows = Completer<http.Response>();
    http.Request? heldRequest;
    var holdRefresh = false;
    var deleted = false;
    reply = (request) async {
      dynamic body = [];
      if (request.url.path == '/auth/v1/token') {
        body = _authSession(me);
      } else if (request.url.path == '/rest/v1/venues') {
        body = [
          {'id': 'owned-venue'}
        ];
      } else if (request.url.path == '/rest/v1/follows' && holdRefresh) {
        heldRequest = request;
        return pendingFollows.future;
      } else if (request.url.path == '/rest/v1/posts' &&
          request.method == 'DELETE') {
        expect(request.url.queryParameters['id'], 'eq.clip-2');
        expect(request.url.queryParameters['user_id'], 'eq.$me');
        deleted = true;
        body = [
          {'id': 'clip-2'}
        ];
      }
      return http.Response(jsonEncode(body), 200,
          headers: {'content-type': 'application/json'}, request: request);
    };
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-password');
    final router = await render(tester);
    expect(players(tester).where((video) => video.active).single.url,
        'https://media.test/clip-2.mp4');
    await tester.tap(find.byIcon(AppIcons.add));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Create screen'), findsOneWidget);
    holdRefresh = true;
    router.pop();
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(heldRequest, isNotNull,
        reason: 'What is known of the videos is asked for again.');
    expect(players(tester).where((video) => video.active), hasLength(1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Create screen'), findsNothing);
    // Deleting stands in the menu, not on the video.
    expect(find.byIcon(Icons.delete_outline), findsNothing);
    await tester.tap(find.byIcon(AppIcons.more).hitTestable());
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Мэдэгдэх'), findsNothing); // my own
    await tester.tap(find.byKey(const ValueKey('reel-delete')));
    for (var frame = 0; frame < 6; frame++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.tap(find.widgetWithText(FilledButton, 'Устгах'));
    for (var frame = 0; frame < 3; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(deleted, isTrue);
    expect(tester.widget<PageView>(find.byType(PageView)).controller?.page, 0);
    pendingFollows.complete(http.Response('[]', 200,
        headers: {'content-type': 'application/json'}, request: heldRequest));
    for (var frame = 0; frame < 3; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(players(tester).any((video) => video.url.endsWith('/clip-2.mp4')),
        isFalse);
    expect(players(tester).where((video) => video.active).single.url,
        'https://media.test/clip-0.mp4',
        reason:
            'Invalidating a refresh must also release covered/loading state.');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
