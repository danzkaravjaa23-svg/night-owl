import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image/image.dart' as img;
import 'package:night_owl_ub/core/constants/stickers.dart';
import 'package:night_owl_ub/core/widgets/photo_edit_screen.dart';
import 'package:night_owl_ub/core/widgets/photo_editor.dart';
import 'package:night_owl_ub/features/post/screens/create_post_screen.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';
import 'package:night_owl_ub/features/post/utils/post_media.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart' show XFile;

/// A plain green 400x200 picture.
Uint8List _green() {
  final picture = img.Image(width: 400, height: 200);
  img.fill(picture, color: img.ColorRgb8(0, 160, 0));
  return img.encodePng(picture);
}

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

class _Publisher extends ContentPublicationService {
  @override
  PublicationSession captureSession() => _Session();
}

void main() {
  setUp(() => GoogleFonts.config.allowRuntimeFetching = false);

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  /// Pictures are decoded and encoded off the test clock.
  Future<void> settle(WidgetTester tester, [int ms = 500]) async {
    await tester
        .runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  group('editing a photo', () {
    Uint8List? result;
    Future<void> open(WidgetTester tester, Uint8List photo) async {
      phone(tester);
      result = null;
      await tester.pumpWidget(MaterialApp(
          home: Builder(
              builder: (context) => Center(
                  child: ElevatedButton(
                      onPressed: () async =>
                          result = await editPhoto(context, photo),
                      child: const Text('open'))))));
      await tester.tap(find.text('open'));
      await tester.pump();
      await settle(tester);
    }

    Future<img.Image> done(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('photo-edit-done')));
      await tester.pump();
      await settle(tester, 800);
      return img.decodeImage(result!)!;
    }

    testWidgets('nothing changed gives the same photo back', (tester) async {
      final photo = _green();
      await open(tester, photo);
      await done(tester);
      expect(result, same(photo));
    });

    testWidgets('a line is drawn where the finger went', (tester) async {
      await open(tester, _green());
      final frame = tester.getRect(find.byType(InteractiveViewer));
      await tester.tap(find.byKey(const ValueKey('photo-draw')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('photo-pen-2')));
      await tester.tap(find.byKey(const ValueKey('photo-ink-1'))); // black
      await tester.pump();
      // The tools row is as tall as before: the crop did not start over.
      expect(tester.getRect(find.byType(InteractiveViewer)), frame);
      // Along the middle of the left half.
      final gesture =
          await tester.startGesture(Offset(frame.left + 20, frame.center.dy));
      for (var i = 1; i <= 10; i++) {
        await gesture.moveBy(Offset(frame.width * 0.04, 0));
      }
      await gesture.up();
      await tester.pump();
      final out = await done(tester);
      expect((out.width, out.height), (400, 200));
      expect(out.getPixel(100, 100).g, lessThan(60), reason: 'on the line');
      expect(out.getPixel(300, 100).g, greaterThan(120), reason: 'beside it');
      expect(out.getPixel(100, 20).g, greaterThan(120), reason: 'above it');
    });

    testWidgets('undo takes the last line away', (tester) async {
      final photo = _green();
      await open(tester, photo);
      await tester.tap(find.byKey(const ValueKey('photo-draw')));
      await tester.pump();
      await tester.dragFrom(tester.getCenter(find.byType(InteractiveViewer)),
          const Offset(60, 0));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('photo-undo')));
      await tester.pump();
      await done(tester);
      expect(result, same(photo));
    });

    testWidgets('a colour look changes the whole picture', (tester) async {
      await open(tester, _green());
      await tester.tap(find.byKey(const ValueKey('photo-filter')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('photo-filter-1'))); // mono
      await tester.pump();
      final out = await done(tester);
      final pixel = out.getPixel(200, 100);
      expect((pixel.r - pixel.g).abs(), lessThan(8));
      expect((pixel.b - pixel.g).abs(), lessThan(8));
    });

    testWidgets('words are put in the middle, moved and taken away',
        (tester) async {
      await open(tester, _green());
      await tester.tap(find.byKey(const ValueKey('photo-words')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('photo-words-field')), 'MMMMMM');
      await tester.tap(find.byKey(const ValueKey('photo-words-add')));
      await tester.pumpAndSettle();
      final slider = find.byKey(const ValueKey('photo-item-size'));
      expect(slider, findsOneWidget, reason: 'the new words are selected');
      await tester.drag(slider, const Offset(40, 0));
      await tester.pump();
      // Dragged to the right half.
      final frame = tester.getRect(find.byType(InteractiveViewer));
      await tester.timedDragFrom(frame.center, Offset(frame.width * 0.2, 0),
          const Duration(milliseconds: 300));
      await tester.pump();
      final edit = tester
          .widget<PhotoEditorCanvas>(find.byType(PhotoEditorCanvas))
          .controller;
      expect(edit.items.single.center.dx, greaterThan(240));
      expect(edit.items.single.center.dy, closeTo(100, 8));
      final out = await done(tester);
      var white = 0;
      for (final pixel in out) {
        if (pixel.r > 200 && pixel.g > 200) white++;
      }
      expect(white, greaterThan(200), reason: 'white letters are on it');
    });

    testWidgets('back ends the drawing, then asks before the work is lost',
        (tester) async {
      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      final editor = find.byType(PhotoEditScreen);
      await open(tester, _green());
      await back();
      expect(editor, findsNothing, reason: 'nothing was done yet');

      await open(tester, _green());
      await tester.tap(find.byKey(const ValueKey('photo-draw')));
      await tester.pump();
      await tester.dragFrom(tester.getCenter(find.byType(InteractiveViewer)),
          const Offset(60, 0));
      await back();
      expect(editor, findsOneWidget);
      expect(find.byKey(const ValueKey('photo-undo')), findsNothing);
      await back();
      await tester.tap(find.text('Үргэлжлүүлэх'));
      await tester.pumpAndSettle();
      expect(editor, findsOneWidget);
      // X asks the same.
      await tester.tap(find.byTooltip('Болих'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('leave-confirm')));
      await tester.pumpAndSettle();
      expect(editor, findsNothing);
      expect(result, isNull);
    });

    testWidgets('the keyboard for the words leaves the crop as it was',
        (tester) async {
      // The app draws under the buttons of the phone, as on Android 15.
      tester.view
        ..viewPadding = const FakeViewPadding(bottom: 48)
        ..padding = const FakeViewPadding(bottom: 48);
      addTearDown(tester.view.reset);
      await open(tester, img.encodePng(img.Image(width: 100, height: 400)));
      final frame = tester.getRect(find.byType(InteractiveViewer));
      tester.view
        ..viewInsets = const FakeViewPadding(bottom: 320)
        ..padding = FakeViewPadding.zero;
      await tester.pump();
      expect(tester.getRect(find.byType(InteractiveViewer)), frame);
    });

    test('a photo that was never on the screen is given back as it is',
        () async {
      final photo = _green();
      final edit = PhotoEditorController(photo);
      final decoded = Completer<void>();
      edit.addListener(decoded.complete);
      await decoded.future;
      expect(edit.editable, isTrue);
      expect(await edit.render(), same(photo));
      edit.dispose();
    });

    testWidgets('an owl sticker can be added and removed', (tester) async {
      final photo = _green();
      await open(tester, photo);
      await tester.tap(find.byKey(const ValueKey('photo-sticker')));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(ValueKey('photo-sticker-${kOwlStickers.first}')));
      await tester.pump();
      await settle(tester, 700);
      final edit = tester
          .widget<PhotoEditorCanvas>(find.byType(PhotoEditorCanvas))
          .controller;
      expect(edit.items.single.sticker, isNotNull);
      await tester.tap(find.byKey(const ValueKey('photo-item-remove')));
      await tester.pump();
      expect(edit.items, isEmpty);
      await done(tester);
      expect(result, same(photo));
    });
  });

  group('a new post', () {
    late Directory folder;
    setUp(() => folder = Directory.systemTemp.createTempSync('camera_test'));
    tearDown(() {
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows can still hold a picture that was just shown.
        if (!Platform.isWindows) rethrow;
      }
    });

    testWidgets('takes a photo straight from the camera', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      phone(tester);
      final asked = <bool>[];
      final path = '${folder.path}/taken.png';
      File(path).writeAsBytesSync(_green());
      await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
              home: CreatePostScreen(
                  publicationService: _Publisher(),
                  mediaPicker: (
                          {bool multiple = true,
                          int? limit,
                          bool imagesOnly = false}) async =>
                      const [],
                  camera: ({required bool video}) async {
                    asked.add(video);
                    return video
                        ? const []
                        : [PickedMediaFile(XFile(path), path, false)];
                  }))));
      await tester.pump();
      // Backing out of the camera changes nothing.
      await tester.tap(find.byKey(const ValueKey('post-record-video')));
      await tester.pumpAndSettle();
      expect(asked, [true]);
      expect(find.byKey(const ValueKey('post-edit-photo')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('post-take-photo')));
      await tester.pump();
      await settle(tester, 100);
      expect(asked, [true, false]);
      expect(find.byKey(const ValueKey('post-edit-photo')), findsOneWidget);
      expect(find.byKey(const ValueKey('post-add-camera')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
