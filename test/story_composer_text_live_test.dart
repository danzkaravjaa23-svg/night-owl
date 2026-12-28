import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:night_owl_ub/core/router/app_router.dart';
import 'package:night_owl_ub/core/theme/app_fonts.dart';
import 'package:night_owl_ub/features/feed/screens/create_story_screen.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';

class _Session extends PublicationSession {
  @override
  String get ownerId => '10000000-0000-0000-0000-000000000001';
  @override
  String get token => 'captured-token';
  @override
  bool get isCurrent => true;
  @override
  void close() {}
}

/// Records the uploaded picture and the story row; the save then fails so
/// the composer stays open.
class _Publisher extends ContentPublicationService {
  final uploads = <Uint8List>[];
  final rows = <Map<String, dynamic>>[];
  int? longSide;
  @override
  PublicationSession captureSession() => _Session();
  @override
  Future<Uint8List> prepareStoryImage(Uint8List bytes,
      {int maxDim = 1440}) async {
    longSide = maxDim;
    return bytes;
  }

  @override
  Future<String> uploadStory(PublicationSession session, Uint8List bytes,
      {required String path, required String contentType}) async {
    uploads.add(bytes);
    return 'https://fixture.test/$path';
  }

  @override
  Future<String?> publish(PublicationSession session, String table,
      Map<String, dynamic> row) async {
    rows.add(jsonDecode(jsonEncode(row)) as Map<String, dynamic>);
    throw const PublicationFailure('fixture publish error');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppFonts.configure();
  late _Publisher publisher;
  setUp(() => publisher = _Publisher());

  /// Pictures are painted, encoded and read off the test clock.
  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(done(), isTrue);
  }

  /// Width and height, from the header of a PNG.
  List<int> sizeOf(Uint8List png) {
    final header = ByteData.sublistView(png);
    return [header.getUint32(16), header.getUint32(20)];
  }

  Uint8List background(WidgetTester tester) => (tester
          .widget<Image>(find.descendant(
              of: find.byType(InteractiveViewer),
              matching: find.byType(Image)))
          .image as MemoryImage)
      .bytes;

  Future<void> startTextStory(WidgetTester tester) async {
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            home: CreateStoryScreen(
                publicationService: publisher,
                imagePicker: () async => null))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Текст'));
    // The words are asked for at once.
    await waitFor(tester, () => find.byType(TextField).evaluate().isNotEmpty);
    await tester.pumpAndSettle();
  }

  Future<void> share(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('story-share')));
    await tester.pump();
  }

  testWidgets('"Текст" opens the editor and the words share as a picture',
      (tester) async {
    await startTextStory(tester);
    await tester.enterText(find.byType(TextField), 'Өнөө орой уулзъя');
    await tester.tap(find.text('Болсон'));
    await tester.pumpAndSettle();
    expect(find.text('Өнөө орой уулзъя'), findsOneWidget);

    // A whole story picture.
    final first = background(tester);
    expect(sizeOf(first), [1080, 1920]);
    await tester.tap(find.byTooltip('Дэвсгэр солих'));
    await waitFor(tester, () => !identical(background(tester), first));
    await tester.pumpAndSettle();
    expect(find.text('Өнөө орой уулзъя'), findsOneWidget);

    await share(tester);
    await waitFor(tester, () => publisher.rows.isNotEmpty);
    await tester.pumpAndSettle();
    final row = publisher.rows.single;
    expect(row['media_type'], 'image');
    // The words are drawn into the uploaded picture, not sent beside it.
    expect(row['caption'], isNull);
    expect(publisher.uploads.single, isNot(same(background(tester))));
    // As sharp as the screen shows it, and not made smaller after that.
    expect(sizeOf(publisher.uploads.single), [1080, 1920]);
    expect(publisher.longSide, 1920);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a poll is sent beside the picture, not drawn into it',
      (tester) async {
    await startTextStory(tester);
    await tester.enterText(find.byType(TextField), 'Өнөө орой');
    await tester.tap(find.text('Болсон'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('story-poll-tool')));
    await tester.pumpAndSettle();
    final done = find.byKey(const ValueKey('story-poll-done'));
    await tester.tap(done); // no question yet
    await tester.pumpAndSettle();
    expect(done, findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey('story-poll-question')), 'Гарах уу?');
    await tester.enterText(
        find.byKey(const ValueKey('story-poll-second')), 'Маргааш');
    await tester.pump();
    await tester.tap(done);
    await tester.pumpAndSettle();
    final card = find.text('Гарах уу?');
    final before = tester.getCenter(card);
    await tester.drag(card, const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(tester.getCenter(card).dy, lessThan(before.dy - 40));
    // The picture is taken of a boundary that the photo is in and it is not.
    int boundaries(Finder of) => find
        .ancestor(
            of: of,
            matching: find.byWidgetPredicate(
                (w) => w is RepaintBoundary && w.key is GlobalKey))
        .evaluate()
        .length;
    expect(boundaries(card), boundaries(find.byType(InteractiveViewer)) - 1);

    await share(tester);
    await waitFor(tester, () => publisher.rows.isNotEmpty);
    await tester.pumpAndSettle();
    final poll = publisher.rows.single['poll'] as Map;
    expect(poll['q'], 'Гарах уу?');
    expect(poll['o'], ['Тийм', 'Маргааш']);
    expect(poll['y'], lessThan(0.6));
    expect(poll.containsKey('t'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a words-only story without words is not shared',
      (tester) async {
    await startTextStory(tester);
    await tester.tap(find.text('Болсон'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Дэвсгэр солих'), findsOneWidget);
    await share(tester);
    expect(find.text('Эхлээд текст бичнэ үү.'), findsOneWidget);
    expect(publisher.uploads, isEmpty);
    expect(publisher.rows, isEmpty);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('"Live" opens the go-live screen', (tester) async {
    final router = GoRouter(initialLocation: AppRoutes.createStory, routes: [
      GoRoute(
          path: AppRoutes.createStory,
          builder: (_, __) => CreateStoryScreen(
              publicationService: publisher, imagePicker: () async => null)),
      GoRoute(
          path: AppRoutes.goLive,
          builder: (_, __) => const Scaffold(body: Text('go live fixture'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Live'));
    await tester.pumpAndSettle();
    expect(find.text('go live fixture'), findsOneWidget);
  });
}
