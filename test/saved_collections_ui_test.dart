import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/constants/app_constants.dart';
import 'package:night_owl_ub/core/services/media_access.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/app_icons.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/core/widgets/network_video.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feed/providers/saved_provider.dart';
import 'package:night_owl_ub/features/feed/screens/saved_collection_screen.dart';
import 'package:night_owl_ub/features/feed/services/saved_collections_service.dart';
import 'package:night_owl_ub/features/feed/widgets/saved_collections_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// In-memory collections with the service's public API.
class _FakeCollections implements SavedCollectionsService {
  final collections = <SavedCollection>[];
  final members = <String, List<String>>{}; // collection id -> post ids
  final saved = <String>{};
  final calls = <String>[];
  Object? failNext;
  var _ids = 0;

  void _maybeFail() {
    final failure = failNext;
    failNext = null;
    if (failure != null) throw failure;
  }

  SavedCollection seed(String name, {List<String> posts = const []}) {
    final c = SavedCollection(
        id: 'c${++_ids}',
        name: name,
        postCount: posts.length,
        updatedAt: DateTime(2026, 11, 29, 12, _ids),
        coverPostIds: posts.take(4).toList());
    collections.insert(0, c);
    members[c.id] = [...posts];
    saved.addAll(posts);
    return c;
  }

  SavedCollection _fresh(SavedCollection c) => c.copyWith(
      postCount: members[c.id]!.length,
      coverPostIds: members[c.id]!.reversed.take(4).toList());

  @override
  Future<List<SavedCollection>> list() async {
    calls.add('list');
    _maybeFail();
    return [for (final c in collections) _fresh(c)];
  }

  @override
  Future<SavedCollection> create(String name) async {
    calls.add('create $name');
    _maybeFail();
    return seed(name);
  }

  @override
  Future<void> rename(String id, String name) async {
    calls.add('rename $id $name');
    _maybeFail();
    final i = collections.indexWhere((c) => c.id == id);
    collections[i] = collections[i].copyWith(name: name);
  }

  @override
  Future<void> delete(String id) async {
    calls.add('delete $id');
    _maybeFail();
    collections.removeWhere((c) => c.id == id);
    members.remove(id);
  }

  bool failMembers = false;

  @override
  Future<Set<String>> collectionIdsForPost(String postId) async {
    if (failMembers) throw const SavedCollectionsFailure('network');
    return {
      for (final entry in members.entries)
        if (entry.value.contains(postId)) entry.key
    };
  }

  @override
  Future<void> addPost(String collectionId, String postId) async {
    calls.add('add $collectionId $postId');
    _maybeFail();
    saved.add(postId);
    members[collectionId]!.add(postId);
  }

  @override
  Future<void> removePost(String collectionId, String postId) async {
    calls.add('remove $collectionId $postId');
    _maybeFail();
    members[collectionId]!.remove(postId);
  }

  @override
  Future<({List<String> postIds, DateTime? nextBefore})> postIds(
          String collectionId,
          {DateTime? before,
          int limit = 30}) async =>
      (postIds: members[collectionId]!.reversed.toList(), nextBefore: null);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<Override> _overrides(_FakeCollections fake, {bool unavailable = false}) => [
      sessionUserIdProvider.overrideWithValue('me'),
      savedCollectionsServiceProvider.overrideWithValue(fake),
      savedCollectionsProvider.overrideWith((ref) async => unavailable
          ? const SavedCollectionsUnavailableState()
          : SavedCollectionsAvailable(await fake.list())),
      postCollectionIdsProvider
          .overrideWith((ref, postId) => fake.collectionIdsForPost(postId)),
      savedPostIdsProvider.overrideWith((ref) async => {...fake.saved}),
      savedPostThumbsProvider
          .overrideWith((ref, key) async => const <String, String>{}),
    ];

Future<void> _pumpSheet(WidgetTester tester, _FakeCollections fake,
    {bool unavailable = false,
    double width = 390,
    double scale = 1,
    bool dark = true}) async {
  AppColors.isDarkMode = dark;
  addTearDown(() => AppColors.isDarkMode = true);
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(ProviderScope(
    overrides: _overrides(fake, unavailable: unavailable),
    child: MaterialApp(
      theme: dark ? AppTheme.dark : AppTheme.light,
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => showSaveToCollectionSheet(context, postId: 'p9'),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => GoogleFonts.config.allowRuntimeFetching = false);

  group('validateCollectionName', () {
    test('trims, rejects empty and over-long names', () {
      expect(validateCollectionName('  Амралт  '), isNull);
      expect(validateCollectionName('   '), isNotNull);
      expect(validateCollectionName('а' * savedCollectionNameMax), isNull);
      expect(validateCollectionName('а' * (savedCollectionNameMax + 1)),
          isNotNull);
    });
  });

  group('save to collection sheet', () {
    testWidgets('lists collections and checks the ones holding the post',
        (tester) async {
      final fake = _FakeCollections()
        ..seed('Кофе шопууд')
        ..seed('Амралтын өдөр', posts: ['p9']);
      await _pumpSheet(tester, fake);
      expect(find.text('Цуглуулгад хадгалах'), findsOneWidget);
      expect(find.text('Шинэ цуглуулга'), findsOneWidget);
      expect(find.text('Кофе шопууд'), findsOneWidget);
      expect(find.text('Амралтын өдөр'), findsOneWidget);
      expect(find.byIcon(AppIcons.selected), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tap adds the post, a second tap removes it',
        (tester) async {
      final fake = _FakeCollections();
      final coffee = fake.seed('Кофе шопууд');
      await _pumpSheet(tester, fake);
      await tester.tap(find.byKey(ValueKey('collection-${coffee.id}')));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('add ${coffee.id} p9'));
      expect(fake.saved, contains('p9'), reason: 'adding also saves');
      expect(find.byIcon(AppIcons.selected), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('collection-${coffee.id}')));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('remove ${coffee.id} p9'));
      expect(find.byIcon(AppIcons.selected), findsNothing);
      expect(fake.saved, contains('p9'), reason: 'removing keeps the save');
    });

    testWidgets('a failed add rolls back and explains inside the sheet',
        (tester) async {
      final fake = _FakeCollections();
      final coffee = fake.seed('Кофе шопууд');
      await _pumpSheet(tester, fake);
      fake.failNext = const SavedCollectionsFailure('network');
      await tester.tap(find.byKey(ValueKey('collection-${coffee.id}')));
      await tester.pumpAndSettle();
      expect(find.byIcon(AppIcons.selected), findsNothing);
      expect(find.text(const SavedCollectionsFailure('network').message),
          findsOneWidget);
      expect(find.text('Цуглуулгад хадгалах'), findsOneWidget);
    });

    testWidgets('new collection: named, created and the post added',
        (tester) async {
      final fake = _FakeCollections()..seed('Кофе шопууд');
      await _pumpSheet(tester, fake);
      await tester.tap(find.byKey(const ValueKey('collection-new')));
      await tester.pumpAndSettle();
      // An empty name is refused in the naming sheet.
      await tester.tap(find.text('Үүсгэх'));
      await tester.pumpAndSettle();
      expect(find.text(validateCollectionName('')!), findsOneWidget);
      // A name already in use (any letter case) is refused too.
      await tester.enterText(
          find.byKey(const ValueKey('collection-name')), 'кофе ШОПУУД');
      await tester.tap(find.text('Үүсгэх'));
      await tester.pumpAndSettle();
      expect(find.text(const SavedCollectionsFailure('duplicate').message),
          findsOneWidget);
      expect(fake.calls.where((c) => c.startsWith('create')), isEmpty);
      await tester.enterText(
          find.byKey(const ValueKey('collection-name')), '  Амралт  ');
      await tester.tap(find.text('Үүсгэх'));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('create Амралт'));
      final created = fake.collections.first;
      expect(fake.calls, contains('add ${created.id} p9'));
      // Back in the picker, the new collection is listed and checked.
      expect(find.byKey(const ValueKey('collection-name')), findsNothing);
      expect(find.text('Амралт'), findsOneWidget);
      expect(find.byIcon(AppIcons.selected), findsOneWidget);
    });

    testWidgets('memberships that fail to load can be retried',
        (tester) async {
      final fake = _FakeCollections()..seed('Кофе шопууд');
      fake.failMembers = true;
      await _pumpSheet(tester, fake);
      expect(find.text('Дахин оролдох'), findsOneWidget);
      expect(find.text('Кофе шопууд'), findsNothing);
      fake.failMembers = false;
      await tester.tap(find.text('Дахин оролдох'));
      await tester.pumpAndSettle();
      expect(find.text('Кофе шопууд'), findsOneWidget);
    });

    testWidgets('server without the update says so', (tester) async {
      await _pumpSheet(tester, _FakeCollections(), unavailable: true);
      expect(find.text(savedCollectionsUnavailableText), findsOneWidget);
      expect(find.text('Шинэ цуглуулга'), findsNothing);
    });

    for (final dark in [true, false]) {
      testWidgets(
          'fits 320 px with 1.5x text (${dark ? 'Night' : 'Day'})',
          (tester) async {
        final fake = _FakeCollections()
          ..seed('Нэлээн урт нэртэй хотын шөнийн цуглуулга энэ')
          ..seed('Кофе', posts: ['p9']);
        await _pumpSheet(tester, fake, width: 320, scale: 1.5, dark: dark);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('after a save', () {
    Future<void> pumpSnack(WidgetTester tester,
        {required bool available}) async {
      await tester.pumpWidget(ProviderScope(
        overrides:
            _overrides(_FakeCollections()..seed('Кофе'), unavailable: !available),
        child: MaterialApp(
          theme: AppTheme.dark,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Center(
                child: TextButton(
                    onPressed: () => showSavedSnack(context, ref, 'p9'),
                    child: const Text('save')),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('save'));
      await tester.pump();
      await tester.pumpAndSettle();
    }

    testWidgets('offers collections, then goes away by itself',
        (tester) async {
      await pumpSnack(tester, available: true);
      expect(find.text('Хадгаллаа'), findsOneWidget);
      expect(find.text('Цуглуулгад нэмэх'), findsOneWidget);
      // A SnackBar with an action would stay forever unless told not to.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('Хадгаллаа'), findsNothing);
    });

    testWidgets('the action opens the collection sheet', (tester) async {
      await pumpSnack(tester, available: true);
      await tester.tap(find.text('Цуглуулгад нэмэх'));
      await tester.pumpAndSettle();
      expect(find.text('Цуглуулгад хадгалах'), findsOneWidget);
      expect(find.text('Кофе'), findsOneWidget);
    });

    testWidgets('no collection action before the server update',
        (tester) async {
      await pumpSnack(tester, available: false);
      expect(find.text('Хадгаллаа'), findsOneWidget);
      expect(find.text('Цуглуулгад нэмэх'), findsNothing);
    });
  });

  group('collections strip', () {
    testWidgets('shows collections and opens one', (tester) async {
      final fake = _FakeCollections()
        ..seed('Кофе шопууд', posts: ['p1', 'p2'])
        ..seed('Амралт');
      String? opened;
      final router = GoRouter(routes: [
        GoRoute(
            path: '/',
            builder: (_, __) => const Scaffold(
                body: SingleChildScrollView(child: SavedCollectionsStrip()))),
        GoRoute(
            path: '/saved/:collectionId',
            builder: (_, s) {
              opened = s.pathParameters['collectionId'];
              return const Scaffold(body: Text('collection page'));
            }),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
          overrides: _overrides(fake),
          child: MaterialApp.router(
              theme: AppTheme.dark, routerConfig: router)));
      await tester.pumpAndSettle();
      expect(find.text('Цуглуулгууд'), findsOneWidget);
      expect(find.text('Шинэ цуглуулга'), findsOneWidget);
      expect(find.text('2 пост'), findsOneWidget);
      await tester.tap(find.text('Кофе шопууд'));
      await tester.pumpAndSettle();
      expect(find.text('collection page'), findsOneWidget);
      expect(opened, fake.collections.last.id);
    });

    testWidgets('hidden until the server supports collections',
        (tester) async {
      await tester.pumpWidget(ProviderScope(
          overrides: _overrides(_FakeCollections(), unavailable: true),
          child: const MaterialApp(
              home: Scaffold(body: SavedCollectionsStrip()))));
      await tester.pumpAndSettle();
      expect(find.text('Цуглуулгууд'), findsNothing);
    });
  });

  group('collection screen', () {
    String? media;
    setUp(() async {
      media = null;
      SharedPreferences.setMockInitialValues({});
      await Supabase.initialize(
        url: 'https://example.test',
        anonKey: 'test-only-anon-key',
        debug: false,
        httpClient: MockClient((request) async {
          final rows = request.url.path.endsWith('/posts')
              ? [
                  for (final id in ['p1', 'p2'])
                    {'id': id, 'media_url': media},
                ]
              : [];
          return http.Response(jsonEncode(rows), 200,
              headers: {'content-type': 'application/json'},
              request: request);
        }),
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false, localStorage: EmptyLocalStorage()),
      );
    });
    tearDown(() async => Supabase.instance.dispose());

    Future<GoRouter> pumpScreen(
        WidgetTester tester, _FakeCollections fake, String id,
        {List<Override> overrides = const []}) async {
      final router = GoRouter(initialLocation: '/saved/$id', routes: [
        GoRoute(
            path: '/saved',
            builder: (_, __) => const Scaffold(body: Text('all saved'))),
        GoRoute(
            path: '/saved/:collectionId',
            builder: (_, s) => SavedCollectionScreen(
                collectionId: s.pathParameters['collectionId']!)),
        GoRoute(
            path: '/post/:id',
            builder: (_, s) => Text('post ${s.pathParameters['id']}')),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
          overrides: [..._overrides(fake), ...overrides],
          child:
              MaterialApp.router(theme: AppTheme.dark, routerConfig: router)));
      await tester.pumpAndSettle();
      return router;
    }

    testWidgets('a saved video shows its small picture, and needs no player',
        (tester) async {
      media = '${AppConstants.backendUrl}/storage/v1/object/public/posts/'
          '11111111-2222-4333-8444-555555555555/'
          'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee_0.mp4';
      final asked = <String>[];
      final fake = _FakeCollections();
      final coffee = fake.seed('Кофе шопууд', posts: ['p1', 'p2']);
      await pumpScreen(tester, fake, coffee.id, overrides: [
        authorizedMediaSignerProvider.overrideWithValue((url) {
          asked.add(url);
          return Completer<String>().future;
        }),
      ]);
      expect(asked, hasLength(2));
      expect(asked, everyElement(endsWith('_0.mp4.thumb.jpg')));
      expect(find.byType(NetworkVideo), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('shows the posts with the name and count', (tester) async {
      final fake = _FakeCollections();
      final coffee = fake.seed('Кофе шопууд', posts: ['p1', 'p2']);
      await pumpScreen(tester, fake, coffee.id);
      expect(find.text('Кофе шопууд'), findsOneWidget);
      expect(find.text('2 пост'), findsOneWidget);
      expect(find.bySemanticsLabel('Пост'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('empty collection explains how to add posts',
        (tester) async {
      final fake = _FakeCollections();
      final empty = fake.seed('Хоосон');
      await pumpScreen(tester, fake, empty.id);
      expect(find.text('Цуглуулга хоосон'), findsOneWidget);
    });

    testWidgets('rename and delete from the actions sheet', (tester) async {
      final fake = _FakeCollections();
      final coffee = fake.seed('Кофе шопууд', posts: ['p1']);
      await pumpScreen(tester, fake, coffee.id);
      await tester.tap(find.byTooltip('Цуглуулгын үйлдэл'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Нэр солих'));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('collection-name')), 'Кофе');
      await tester.tap(find.text('Хадгалах'));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('rename ${coffee.id} Кофе'));
      expect(find.text('Кофе'), findsOneWidget);

      await tester.tap(find.byTooltip('Цуглуулгын үйлдэл'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Цуглуулгыг устгах'));
      await tester.pumpAndSettle();
      expect(find.text('Цуглуулгыг устгах уу?'), findsOneWidget);
      await tester.tap(find.text('Устгах'));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('delete ${coffee.id}'));
      expect(find.text('all saved'), findsOneWidget);
    });

    testWidgets('long press removes a post from the collection only',
        (tester) async {
      final fake = _FakeCollections();
      final coffee = fake.seed('Кофе шопууд', posts: ['p1', 'p2']);
      await pumpScreen(tester, fake, coffee.id);
      await tester.longPress(find.bySemanticsLabel('Пост').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Цуглуулгаас хасах'));
      await tester.pumpAndSettle();
      expect(fake.calls.where((c) => c.startsWith('remove')), hasLength(1));
      expect(fake.saved, containsAll(['p1', 'p2']));
    });
  });
}
