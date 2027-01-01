import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/map/providers/venue_provider.dart';
import 'package:night_owl_ub/features/map/services/place_reviews.dart';
import 'package:night_owl_ub/features/map/widgets/place_reviews_sheet.dart';
import 'package:night_owl_ub/models/venue.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _me = '11111111-1111-4111-8111-111111111111';
const _other = '22222222-2222-4222-8222-222222222222';
const _place = (id: 'osm:node:4242');

PlaceReview _review(String id, String user,
        {int rating = 4, String comment = 'Сайхан', List<String>? photos}) =>
    PlaceReview(
        id: id,
        userId: user,
        rating: rating,
        comment: comment,
        photos: photos ?? const [],
        createdAt: DateTime.now().subtract(const Duration(hours: 2)),
        username: user == _me ? 'me' : 'anna');

class _FakeService implements PlaceReviewService {
  List<PlaceReview> stored;
  String status = 'approved';

  /// Holds the answer about a review that has arrived.
  Completer<void>? answer;
  final saves = <Map<String, Object?>>[];
  final deleted = <String>[];
  _FakeService(this.stored);

  @override
  SupabaseClient get client => throw UnimplementedError();

  @override
  Future<PlaceReviews> load(PlaceKey place,
          {List<String> refs = const []}) async =>
      PlaceReviews(stored);

  @override
  Future<String> save(PlaceKey place,
      {PlaceReview? existing,
      required int rating,
      required String comment,
      List<String> keptPhotos = const [],
      List<Uint8List> newPhotos = const []}) async {
    saves.add({
      'place': place.id,
      'existing': existing?.id,
      'rating': rating,
      'comment': comment,
      'kept': keptPhotos.length,
      'new': newPhotos.length,
    });
    stored = [
      _review(existing?.id ?? 'mine', _me, rating: rating, comment: comment),
      ...stored.where((r) => r.userId != _me),
    ];
    await answer?.future;
    return status;
  }

  @override
  Future<void> delete(PlaceReview review) async {
    deleted.add(review.id);
    stored = stored.where((r) => r.id != review.id).toList();
  }
}

Map<String, dynamic> _session() {
  final payload = base64Url
      .encode(utf8.encode(jsonEncode({
        'sub': _me,
        'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
      })))
      .replaceAll('=', '');
  return {
    'access_token': 'fixture.$payload.fixture',
    'refresh_token': 'fixture-refresh',
    'token_type': 'bearer',
    'expires_in': 3600,
    'expires_at': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
    'user': {
      'id': _me,
      'aud': 'authenticated',
      'created_at': '2026-12-01T00:00:00Z'
    },
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a map place is reviewed by its reference, a venue by its id', () {
    expect(placeColumn((id: 'osm:node:123')), 'place_ref');
    expect(placeColumn((id: 'osm:way:9')), 'place_ref');
    expect(
        placeColumn((id: '33333333-3333-4333-8333-333333333333')), 'venue_id');
  });

  test('saving uploads the photos to my folder and names the place', () async {
    final requests = <http.Request>[];
    final client = SupabaseClient('https://example.test', 'test-only-key',
        httpClient: MockClient((request) async {
      requests.add(request);
      final path = request.url.path;
      if (path.startsWith('/storage/v1/object/posts/')) {
        return http.Response(jsonEncode({'Key': 'posts/x'}), 200,
            headers: {'content-type': 'application/json'}, request: request);
      }
      if (path == '/rest/v1/venue_reviews') {
        return http.Response(
            jsonEncode({'id': 'r1', 'moderation_status': 'approved'}), 201,
            headers: {'content-type': 'application/json'}, request: request);
      }
      return http.Response('{}', 404, request: request);
    }), authOptions: const AuthClientOptions(autoRefreshToken: false));
    await client.auth.recoverSession(jsonEncode(_session()));
    final previous = prepareReviewPhoto;
    prepareReviewPhoto = (bytes) async => bytes;
    addTearDown(() => prepareReviewPhoto = previous);

    final status = await PlaceReviewService(client)
        .save(_place, rating: 5, comment: '  Гоё хөгжимтэй  ', newPhotos: [
      Uint8List.fromList([1, 2, 3])
    ]);
    expect(status, 'approved');
    final upload = requests
        .firstWhere((r) => r.url.path.startsWith('/storage/v1/object/posts/'));
    expect(
        upload.url.path,
        matches(RegExp(
            '^/storage/v1/object/posts/$_me/review_[a-z0-9]+_0\\.jpg\$')));
    final insert = requests.firstWhere(
        (r) => r.url.path == '/rest/v1/venue_reviews' && r.method == 'POST');
    final row = jsonDecode(insert.body) as Map;
    expect(row['place_ref'], 'osm:node:4242');
    expect(row.containsKey('venue_id'), isFalse);
    expect(row['user_id'], _me);
    expect(row['rating'], 5);
    expect(row['comment'], 'Гоё хөгжимтэй');
    expect(row['photos'], hasLength(1));
    expect(
        row['photos'][0],
        startsWith(
            'https://example.test/storage/v1/object/public/posts/$_me/review_'));
    client.dispose();
  });

  test('a review that arrived without an answer is changed, not refused',
      () async {
    final requests = <http.Request>[];
    final client = SupabaseClient('https://example.test', 'test-only-key',
        httpClient: MockClient((request) async {
      requests.add(request);
      final first = request.method == 'POST';
      return http.Response(
          jsonEncode(first
              ? {'code': '23505', 'message': 'duplicate key value'}
              : {'id': 'r1', 'moderation_status': 'pending'}),
          first ? 409 : 200,
          headers: {'content-type': 'application/json'},
          request: request);
    }), authOptions: const AuthClientOptions(autoRefreshToken: false));
    addTearDown(client.dispose);
    await client.auth.recoverSession(jsonEncode(_session()));
    expect(
        await PlaceReviewService(client)
            .save(_place, rating: 4, comment: 'Дахин'),
        'pending');
    final sent = requests
        .where((r) => r.url.path == '/rest/v1/venue_reviews')
        .toList();
    expect(sent.map((r) => r.method), ['POST', 'PATCH']);
    expect(
        sent.last.url.queryParameters,
        allOf(containsPair('place_ref', 'eq.osm:node:4242'),
            containsPair('user_id', 'eq.$_me')));
    expect((jsonDecode(sent.last.body) as Map)['comment'], 'Дахин');
  });

  test('a registered place keeps the reviews of its map record', () async {
    const venueId = '33333333-3333-4333-8333-333333333333';
    final asked = <Uri>[];
    final client = SupabaseClient('https://example.test', 'test-only-key',
        httpClient: MockClient((request) async {
      asked.add(request.url);
      return http.Response('[]', 200,
          headers: {'content-type': 'application/json'}, request: request);
    }), authOptions: const AuthClientOptions(autoRefreshToken: false));
    addTearDown(client.dispose);
    final container = ProviderContainer(overrides: [
      sessionUserIdProvider.overrideWithValue(_me),
      placeReviewServiceProvider.overrideWithValue(PlaceReviewService(client)),
      venuesProvider.overrideWith((_) async => [
            Venue(
                id: venueId,
                name: 'Fat Cat Jazz Club',
                type: 'jazz',
                catalogAliases: const ['osm:node:4242'],
                createdAt: DateTime(2026))
          ]),
    ]);
    addTearDown(container.dispose);
    await container.read(venuesProvider.future);
    final reviews = placeReviewsProvider((id: venueId));
    addTearDown(container.listen(reviews, (_, __) {}).close);
    await container.read(reviews.future);
    expect(asked.single.queryParameters['or'],
        '(venue_id.eq."$venueId",place_ref.eq."osm:node:4242")');
    // An old link to the map record leads to the same reviews.
    expect(container.read(placeRefsProvider('osm:node:4242')),
        ['osm:node:4242', venueId]);
  });

  Future<_FakeService> open(
      WidgetTester tester, List<PlaceReview> stored) async {
    final service = _FakeService(stored);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(_me),
          placeReviewServiceProvider.overrideWithValue(service),
          venuesProvider.overrideWith((_) async => <Venue>[]),
        ],
        child: MaterialApp(
            home: Builder(
                builder: (context) => Scaffold(
                    body: Center(
                        child: TextButton(
                            onPressed: () => showPlaceReviews(context,
                                place: _place, name: 'Sugar Lounge'),
                            child: const Text('Open'))))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    return service;
  }

  testWidgets('reading reviews and writing one with a photo', (tester) async {
    final previous = pickReviewPhotos;
    pickReviewPhotos = ({required bool camera, required int limit}) async =>
        [Uint8List.fromList(_png)];
    addTearDown(() => pickReviewPhotos = previous);
    final service = await open(tester, [_review('r1', _other)]);
    expect(find.text('anna'), findsOneWidget);
    expect(find.text('Сайхан'), findsOneWidget);
    expect(find.text('4.0 · 1 сэтгэгдэл'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('place-review-write')));
    await tester.pumpAndSettle();
    // Stars first: the button waits for them.
    expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('review-submit')))
            .onPressed,
        isNull);
    await tester.tap(find.byKey(const ValueKey('review-star-5')));
    await tester.enterText(
        find.byKey(const ValueKey('review-text')), 'Хөгжим гоё');
    await tester.tap(find.byKey(const ValueKey('review-add-photo')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('review-photo-new-0')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('review-submit')));
    await tester.pumpAndSettle();
    expect(service.saves.single, {
      'place': 'osm:node:4242',
      'existing': null,
      'rating': 5,
      'comment': 'Хөгжим гоё',
      'kept': 0,
      'new': 1,
    });
    expect(find.text('Сэтгэгдэл нийтлэгдлээ.'), findsOneWidget);
    // Said in the window: a snack bar would lie under it.
    expect(find.byType(SnackBar), findsNothing);
    // Back on the list, with mine on it and the button to change it.
    expect(find.text('Хөгжим гоё'), findsOneWidget);
    expect(find.text('Миний сэтгэгдлийг засах'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  final write = find.byKey(const ValueKey('place-review-write'));
  final composer = find.byType(PlaceReviewComposer);
  final leave = find.byKey(const ValueKey('leave-confirm'));

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  testWidgets('back asks before something written is lost', (tester) async {
    await open(tester, []);
    await tester.tap(write);
    await tester.pumpAndSettle();
    await back(tester);
    expect(composer, findsNothing, reason: 'nothing is written yet');

    await tester.tap(write);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('review-text')), 'Хөгжим гоё');
    await tester.pump();
    await back(tester);
    expect(leave, findsOneWidget);
    await tester.tap(find.text('Үргэлжлүүлэх'));
    await tester.pumpAndSettle();
    expect(find.text('Хөгжим гоё'), findsOneWidget);
    await back(tester);
    await tester.tap(leave);
    await tester.pumpAndSettle();
    expect(composer, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('back waits for a review on its way; the list is asked again '
      'though no answer came', (tester) async {
    final service = await open(tester, []);
    final answer = service.answer = Completer<void>();
    await tester.tap(write);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('review-star-4')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('review-submit')));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));
    expect(composer, findsOneWidget);
    expect(leave, findsNothing);

    answer.completeError(TimeoutException('fixture'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Хадгалж чадсангүй'), findsOneWidget);
    await back(tester);
    await tester.tap(leave);
    await tester.pumpAndSettle();
    expect(find.text('Миний сэтгэгдлийг засах'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a second tap does not open the photos twice', (tester) async {
    final previous = pickReviewPhotos;
    addTearDown(() => pickReviewPhotos = previous);
    final window = Completer<List<Uint8List>>();
    var opened = 0;
    pickReviewPhotos = ({required bool camera, required int limit}) {
      opened++;
      return window.future;
    };
    await open(tester, []);
    await tester.tap(write);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('review-add-photo')));
    await tester.tap(find.byKey(const ValueKey('review-take-photo')));
    expect(opened, 1);
    window.complete([Uint8List.fromList(_png)]);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('review-photo-new-0')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a review that waits for a moderator is not called published',
      (tester) async {
    final service = await open(tester, []);
    service.status = 'pending';
    await tester.tap(find.byKey(const ValueKey('place-review-write')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('review-star-4')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('review-submit')));
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byType(BottomSheet),
            matching: find.textContaining('Шалгалтад илгээлээ')),
        findsOneWidget);
    expect(find.text('Сэтгэгдэл нийтлэгдлээ.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a review that a moderator refused never looks published',
      (tester) async {
    final service = await open(tester, [
      PlaceReview(
          id: 'mine',
          userId: _me,
          rating: 2,
          comment: 'Утас 88110000',
          photos: const [],
          createdAt: DateTime.now(),
          username: 'me',
          moderationStatus: 'rejected')
    ]);
    final refused = find.textContaining('Зөвшөөрөөгүй');
    expect(refused, findsOneWidget);
    service.status = 'rejected'; // saved without a change
    await tester.tap(find.byKey(const ValueKey('place-review-write')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('review-submit')));
    await tester.pumpAndSettle();
    expect(refused, findsWidgets);
    expect(find.text('Сэтгэгдэл нийтлэгдлээ.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a chosen photo is taken off again by the mark in its corner',
      (tester) async {
    final previous = pickReviewPhotos;
    pickReviewPhotos = ({required bool camera, required int limit}) async =>
        [Uint8List.fromList(_png)];
    addTearDown(() => pickReviewPhotos = previous);
    await open(tester, [_review('r1', _other)]);
    await tester.tap(find.byKey(const ValueKey('place-review-write')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('review-add-photo')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('review-photo-new-0')), findsOneWidget);
    // As large as a finger, and named for a screen reader.
    final remove = find.bySemanticsLabel('Зургийг хасах');
    expect(tester.getSize(remove), const Size(44, 44));
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('review-photo-new-0')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without photos is fine too, and my review can be deleted',
      (tester) async {
    final service =
        await open(tester, [_review('mine', _me, rating: 3, comment: 'Дунд')]);
    await tester.tap(find.byKey(const ValueKey('place-review-write')));
    await tester.pumpAndSettle();
    // Opened with my review filled in.
    expect(find.text('Дунд'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('place-review-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('place-review-delete-confirm')));
    await tester.pumpAndSettle();
    expect(service.deleted, ['mine']);
    expect(find.text('Сэтгэгдлийг устгалаа.'), findsOneWidget);
    expect(find.textContaining('анхны сэтгэгдлийг'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a review of someone else can be reported, not edited',
      (tester) async {
    await open(tester, [_review('r1', _other)]);
    expect(find.byTooltip('Мэдэгдэх'), findsOneWidget);
    expect(find.byTooltip('Засах'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

// 1x1 transparent PNG.
const _png = <int>[
  137,
  80,
  78,
  71,
  13,
  10,
  26,
  10,
  0,
  0,
  0,
  13,
  73,
  72,
  68,
  82,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  1,
  8,
  6,
  0,
  0,
  0,
  31,
  21,
  196,
  137,
  0,
  0,
  0,
  13,
  73,
  68,
  65,
  84,
  120,
  156,
  99,
  248,
  255,
  255,
  63,
  0,
  5,
  254,
  2,
  254,
  167,
  53,
  129,
  132,
  0,
  0,
  0,
  0,
  73,
  69,
  78,
  68,
  174,
  66,
  96,
  130
];
