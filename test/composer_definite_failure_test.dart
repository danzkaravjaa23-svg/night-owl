import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as image;
import 'package:night_owl_ub/core/widgets/gradient_button.dart';
import 'package:night_owl_ub/core/theme/app_fonts.dart';
import 'package:night_owl_ub/features/discovery/services/discovery_service.dart';
import 'package:night_owl_ub/features/feed/screens/create_story_screen.dart';
import 'package:night_owl_ub/features/post/screens/create_post_screen.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';
import 'package:night_owl_ub/features/post/utils/post_media.dart';

const _owner = '10000000-0000-0000-0000-000000000001';
const _venue = '10000000-0000-0000-0000-000000000002';
const _refused = 'Нийтэлж чадсангүй. Ноорог хэвээр байна.';
const _unanswered = 'Нийтлэгдсэн байж болно. Дахин шалгана уу.';

class _Session extends PublicationSession {
  @override
  String get ownerId => _owner;
  @override
  String get token => 'captured-token';
  @override
  bool get isCurrent => true;
  @override
  void close() {}
}

/// Records what the composers send; [failure] is what the save answers.
class _Publisher extends ContentPublicationService {
  final Uint8List imageBytes;
  final rows = <Map<String, dynamic>>[];
  int uploads = 0;
  Object? failure;

  /// The upload that breaks on the way, by its number.
  int? broken;
  _Publisher(this.imageBytes);

  @override
  PublicationSession captureSession() => _Session();
  @override
  Future<Object> preparePostImage(PickedMediaFile media) async => imageBytes;
  @override
  Future<Uint8List?> preparePostThumbnail(
          PickedMediaFile media, Object blob) async =>
      null;
  @override
  Future<Uint8List> prepareStoryImage(Uint8List bytes,
          {int maxDim = 1440}) async =>
      bytes;
  @override
  Future<String> uploadPost(PublicationSession session, Object blob,
      {required String path,
      required String contentType,
      void Function(double)? onProgress}) async {
    if (++uploads == broken) throw const PublicationFailure(_refused);
    return 'https://fixture.test/$path';
  }

  @override
  Future<String> uploadStory(PublicationSession session, Uint8List bytes,
      {required String path, required String contentType}) async {
    uploads++;
    return 'https://fixture.test/$path';
  }

  @override
  Future<String?> publish(PublicationSession session, String table,
      Map<String, dynamic> row) async {
    rows.add(jsonDecode(jsonEncode(row)) as Map<String, dynamic>);
    if (failure != null) throw failure!;
    return 'approved';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppFonts.configure();
  final png =
      Uint8List.fromList(image.encodePng(image.Image(width: 8, height: 8)));

  late Directory temp;
  late PickedMediaFile media;
  late _Publisher publisher;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('nightowl-refused-test-');
    final path = '${temp.path}/photo.png';
    await File(path).writeAsBytes(png);
    media = PickedMediaFile(null, path, false);
    publisher = _Publisher(png);
  });
  tearDown(() async {
    await temp.delete(recursive: true);
  });

  Future<List<JsonRow>> venues(
          {required String query,
          required int offset,
          required int limit}) async =>
      [
        {'ref': _venue, 'venue_id': _venue, 'name': 'Community газар'}
      ];

  Future<void> pump(WidgetTester tester, Widget composer) async {
    final router = GoRouter(initialLocation: '/compose', routes: [
      GoRoute(path: '/compose', builder: (_, __) => composer),
      GoRoute(
          path: '/feed',
          builder: (_, __) => const Scaffold(body: Text('Feed fixture'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
  }

  Future<void> pumpPost(WidgetTester tester) async {
    await pump(
        tester,
        CreatePostScreen(
            publicationService: publisher,
            mediaPicker: ({bool multiple = true, int? limit, bool imagesOnly = false}) async => [media]));
    await tester.tap(find.text('Зураг, видео сонгох (10 хүртэл)'));
    await tester.pumpAndSettle();
  }

  Future<void> pumpStory(WidgetTester tester) async {
    await pump(
        tester,
        CreateStoryScreen(
            publicationService: publisher,
            imagePicker: () async => png,
            venueLoader: venues));
    await tester.tap(find.text('Зургийн сан'));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
  }

  // The error banner pushes the caption out of the lazy list's built range.
  Future<TextField> caption(WidgetTester tester) async {
    await tester.scrollUntilVisible(find.byType(TextField), 100,
        scrollable: find.byType(Scrollable).first);
    return tester.widget<TextField>(find.byType(TextField));
  }

  /// Whether the place of the story can be changed.
  bool? storyLocation(WidgetTester tester) => tester
      .widgetList<Semantics>(find.descendant(
          of: find.byKey(const ValueKey('story-location-picker')),
          matching: find.byType(Semantics)))
      .map((s) => s.properties.enabled)
      .nonNulls
      .first;

  testWidgets('a refused post is editable again and publishes as a new row',
      (tester) async {
    publisher.failure = PublicationRejected();
    await pumpPost(tester);
    // The caption sits under the preview: scroll it into view first.
    final captionField = find.byType(TextField, skipOffstage: false).first;
    await tester.ensureVisible(captionField);
    await tester.pumpAndSettle();
    await tester.enterText(captionField, 'refused caption');
    await tester.tap(find.byKey(const ValueKey('post-publish')));
    await tester.pumpAndSettle();

    expect(find.text(_refused), findsOneWidget);
    expect(find.text('Дахин шалгах'), findsNothing);
    expect(find.widgetWithText(GradientButton, 'Хуваалцах'), findsOneWidget);
    expect((await caption(tester)).enabled, isTrue);

    await tester.enterText(find.byType(TextField).first, 'fixed caption');
    publisher.failure = null;
    await tester.tap(find.byKey(const ValueKey('post-publish')));
    await tester.pumpAndSettle();

    expect(publisher.rows, hasLength(2));
    expect(publisher.rows[0]['caption'], 'refused caption');
    expect(publisher.rows[1]['caption'], 'fixed caption');
    expect(publisher.rows[1]['id'], isNot(publisher.rows[0]['id']));
    expect(publisher.uploads, 2);
    expect(find.text('Feed fixture'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('after a break in the network only the rest is sent',
      (tester) async {
    publisher.broken = 2;
    await pump(
        tester,
        CreatePostScreen(
            publicationService: publisher,
            mediaPicker: (
                    {bool multiple = true,
                    int? limit,
                    bool imagesOnly = false}) async =>
                [
                  for (var i = 0; i < 3; i++)
                    PickedMediaFile(null, media.previewUrl, false)
                ]));
    await tester.tap(find.text('Зураг, видео сонгох (10 хүртэл)'));
    await tester.pumpAndSettle();
    final share = find.byKey(const ValueKey('post-publish'));
    await tester.tap(share);
    await tester.pumpAndSettle();
    expect(publisher.uploads, 2);
    expect(publisher.rows, isEmpty);

    await tester.tap(share);
    await tester.pumpAndSettle();
    expect(publisher.uploads, 4);
    final urls = publisher.rows.single['media_urls'] as List;
    expect([for (final url in urls) '$url'.split('_').last],
        ['0.jpg', '1.jpg', '2.jpg']);
    // The server takes no name twice, and the broken one may be there.
    expect('${urls[1]}'.split('_').first, isNot('${urls[0]}'.split('_').first));
    expect(find.text('Feed fixture'), findsOneWidget);
  });

  testWidgets('a refusal after an unanswered post attempt keeps the same row',
      (tester) async {
    publisher.failure = const PublicationFailure(_unanswered);
    await pumpPost(tester);
    await tester.tap(find.byKey(const ValueKey('post-publish')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(GradientButton, 'Дахин шалгах'), findsOneWidget);

    // The first insert may have committed, so this refusal proves nothing.
    publisher.failure = PublicationRejected();
    await tester.tap(find.widgetWithText(GradientButton, 'Дахин шалгах'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(GradientButton, 'Дахин шалгах'), findsOneWidget);
    expect(find.text(_unanswered), findsOneWidget);
    expect(find.text(_refused), findsNothing);
    expect((await caption(tester)).enabled, isFalse);
    expect(publisher.rows, hasLength(2));
    expect(publisher.rows[1], publisher.rows[0]);
    expect(publisher.uploads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a refused story is editable again and publishes as a new row',
      (tester) async {
    publisher.failure = PublicationRejected();
    await pumpStory(tester);
    await tester.tap(find.byKey(const ValueKey('story-share')));
    await tester.pumpAndSettle();

    expect(find.text(_refused), findsOneWidget);
    expect(find.text('Дахин шалгах'), findsNothing);
    expect(find.byKey(const ValueKey('story-share')), findsOneWidget);
    expect(storyLocation(tester), isTrue);

    await tester.tap(find.byKey(const ValueKey('story-location-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Community газар'));
    await tester.pumpAndSettle();
    publisher.failure = null;
    await tester.tap(find.byKey(const ValueKey('story-share')));
    await tester.pumpAndSettle();

    expect(publisher.rows, hasLength(2));
    expect(publisher.rows[0].containsKey('venue_ref'), isFalse);
    expect(publisher.rows[1]['venue_ref'], _venue);
    expect(publisher.rows[1]['id'], isNot(publisher.rows[0]['id']));
    expect(publisher.uploads, 2);
    expect(find.text('Feed fixture'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a refusal after an unanswered story attempt keeps the same row',
      (tester) async {
    publisher.failure = const PublicationFailure(_unanswered);
    await pumpStory(tester);
    await tester.tap(find.byKey(const ValueKey('story-share')));
    await tester.pumpAndSettle();
    expect(find.text('Дахин шалгах'), findsOneWidget);

    publisher.failure = PublicationRejected();
    await tester.tap(find.text('Дахин шалгах'));
    await tester.pumpAndSettle();

    expect(find.text('Дахин шалгах'), findsOneWidget);
    expect(find.text(_unanswered), findsOneWidget);
    expect(find.text(_refused), findsNothing);
    expect(storyLocation(tester), isFalse);
    expect(publisher.rows, hasLength(2));
    expect(publisher.rows[1], publisher.rows[0]);
    expect(publisher.uploads, 1);
    expect(tester.takeException(), isNull);
  });
}
