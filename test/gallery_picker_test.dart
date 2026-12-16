import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as image;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:night_owl_ub/core/services/device_gallery.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/app_fonts.dart';
import 'package:night_owl_ub/core/widgets/gallery_picker.dart';
import 'package:night_owl_ub/features/feed/screens/create_story_screen.dart';
import 'package:night_owl_ub/features/post/screens/create_post_screen.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';

final _jpeg =
    Uint8List.fromList(image.encodeJpg(image.Image(width: 8, height: 8)));

GalleryItem _photo(int i) =>
    GalleryItem(id: 'p$i', mime: 'image/jpeg', bytes: 1000, modified: i);
GalleryItem _video(int i,
        {int seconds = 12, int mb = 8, String mime = 'video/mp4'}) =>
    GalleryItem(
        id: 'v$i',
        isVideo: true,
        mime: mime,
        duration: Duration(seconds: seconds),
        bytes: mb * 1024 * 1024,
        modified: i);

/// A phone's gallery held in a list, newest first.
class _Phone extends DeviceGallery {
  _Phone(this.media);
  List<GalleryItem> media;
  GalleryAccess now = GalleryAccess.full;

  /// What the permission dialog answers; null leaves [now] as it is.
  GalleryAccess? answer;
  final albumList = <GalleryAlbum>[];
  final asked = <String>[];
  final copied = <String>[];
  final broken = <String>{};
  String folder = '';

  @override
  bool get possible => true;
  @override
  Future<GalleryAccess> access() async {
    asked.add('access');
    return now;
  }

  @override
  Future<GalleryAccess> request() async {
    asked.add('request');
    return now = answer ?? now;
  }

  @override
  Future<void> openSettings() async => asked.add('settings');
  @override
  Future<List<GalleryAlbum>> albums(GalleryKind kind) async => albumList;
  @override
  Future<List<GalleryItem>> items(GalleryKind kind,
      {String? album, int offset = 0, int limit = 120}) async {
    asked.add('items ${kind.name} $album $offset+$limit');
    return [
      for (final item in media)
        if (kind == GalleryKind.all ||
            item.isVideo == (kind == GalleryKind.videos))
          if (album == null || item.id.startsWith(album)) item
    ].skip(offset).take(limit).toList();
  }

  @override
  Future<Uint8List?> thumbnail(GalleryItem item,
          {required int width, required int height}) async =>
      _jpeg;
  @override
  Future<String> file(GalleryItem item, {int maxSide = 1440}) async {
    if (broken.contains(item.id)) throw PlatformException(code: 'gallery');
    copied.add('${item.id}@$maxSide');
    final path = '$folder/${item.id}.${item.isVideo ? 'mp4' : 'jpg'}';
    // In a widget test only the synchronous file calls finish.
    File(path).writeAsBytesSync(_jpeg);
    return path;
  }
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
  final _session = _Session();
  @override
  PublicationSession captureSession() => _session;
}

/// The phone's own picker.
class _SystemPicker extends ImagePickerPlatform {
  final calls = <String>[];
  List<XFile> files = [];
  @override
  Future<List<XFile>> getMedia({required MediaOptions options}) async {
    calls.add('media ${options.allowMultiple ? options.limit : 'one'}');
    return files;
  }

  @override
  Future<XFile?> getVideo(
      {required ImageSource source,
      CameraDevice preferredCameraDevice = CameraDevice.rear,
      Duration? maxDuration}) async {
    calls.add('video');
    return files.firstOrNull;
  }

  @override
  Future<XFile?> getImageFromSource(
      {required ImageSource source,
      ImagePickerOptions options = const ImagePickerOptions()}) async {
    calls.add('image ${source.name}');
    return files.firstOrNull;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppFonts.configure();
  late Directory temp;
  late _SystemPicker system;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('nightowl-gallery-test-');
    ImagePickerPlatform.instance = system = _SystemPicker();
  });
  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } on FileSystemException {
      // A failed test can still hold a file open.
    }
  });

  group('the phone channel', () {
    final calls = <MethodCall>[];
    Object? answer;
    void mock() =>
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(DeviceGallery.channel, (call) async {
          calls.add(call);
          if (answer is Exception) throw answer! as Exception;
          return answer;
        });
    setUp(() {
      calls.clear();
      answer = null;
      mock();
    });
    tearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(DeviceGallery.channel, null));

    test('reads access, items and albums', () async {
      const gallery = DeviceGallery();
      for (final access in [
        GalleryAccess.full,
        GalleryAccess.limited,
        GalleryAccess.denied,
        GalleryAccess.blocked
      ]) {
        answer = access.name;
        expect(await gallery.request(), access);
      }

      answer = [
        {
          'id': '42',
          'video': true,
          'mime': 'VIDEO/MP4',
          'ms': 61500,
          'bytes': 5000000000,
          'modified': 1765700000
        },
        {'id': '7', 'video': false, 'mime': 'image/heic', 'ms': 0}
      ];
      final items = await gallery.items(GalleryKind.all, offset: 120, limit: 2);
      expect(calls.last.arguments,
          {'kind': 'all', 'album': null, 'offset': 120, 'limit': 2});
      expect(items.first.isVideo, isTrue);
      expect(items.first.mime, 'video/mp4');
      expect(items.first.duration, const Duration(milliseconds: 61500));
      expect(items.first.bytes, 5000000000);
      expect(items.last.bytes, 0);

      answer = [
        {
          'id': '-17',
          'name': 'Camera',
          'count': 9,
          'cover': {'id': '7', 'video': false}
        }
      ];
      final album = (await gallery.albums(GalleryKind.images)).single;
      expect((album.title, album.count, album.cover.id), ('Камер', 9, '7'));

      answer = {'path': '/cache/gallery/7.jpg', 'video': false};
      expect(
          await gallery.file(items.last, maxSide: 1920), '/cache/gallery/7.jpg');
      expect(calls.last.arguments, {'id': '7', 'video': false, 'maxSide': 1920});
    });

    test('a phone build without the channel has no gallery inside the app',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(DeviceGallery.channel, (call) async {
        throw MissingPluginException();
      });
      expect(await const DeviceGallery().access(), GalleryAccess.unavailable);
      answer = PlatformException(code: 'gallery');
      mock();
      expect(await const DeviceGallery().access(), GalleryAccess.denied);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(const DeviceGallery().possible, isFalse);
      calls.clear();
      expect(await const DeviceGallery().request(), GalleryAccess.unavailable);
      expect(calls, isEmpty);
      debugDefaultTargetPlatformOverride = null;
    });

    test('a video says why it cannot be used', () {
      expect(_photo(1).videoProblem(maxMb: 0), isNull);
      expect(_video(1).videoProblem(maxMb: 50), isNull);
      expect(_video(1, mb: 120).videoProblem(maxMb: 50),
          'Энэ видео 120MB байна. 50MB хүртэл видео сонгоно уу.');
      expect(_video(1, mb: 120).videoProblem(), isNull);
      expect(_video(1, seconds: 61).videoProblem(maxLength: const Duration(minutes: 1)),
          contains('60 секундээс богино'));
      expect(_video(1, mime: 'video/x-matroska').videoProblem(),
          contains('MP4, MOV, WebM'));
    });

    test('the length on a video tile', () {
      String length(int ms) => galleryDuration(Duration(milliseconds: ms));
      expect([400, 7000, 59600, 750000, 3723000].map(length),
          ['0:01', '0:07', '1:00', '12:30', '1:02:03']);
    });
  });

  void screen(WidgetTester tester, {bool dark = true}) {
    AppColors.isDarkMode = dark;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.reset();
      AppColors.isDarkMode = true;
    });
  }

  group('the picker', () {
    final picked = <List<String>>[];
    var fellBack = 0;
    var unavailable = 0;
    setUp(() {
      picked.clear();
      fellBack = unavailable = 0;
    });

    Future<void> show(WidgetTester tester, _Phone phone,
        {int maxItems = 10,
        int maxVideos = 5,
        VoidCallback? onCamera,
        String? Function(GalleryItem)? problem}) async {
      screen(tester);
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: Scaffold(
              body: GalleryPicker(
            gallery: phone,
            maxItems: maxItems,
            maxVideos: maxVideos,
            onCamera: onCamera,
            problem: problem,
            onPicked: (items) async =>
                picked.add([for (final item in items) item.id]),
            onSystemPicker: () => fellBack++,
            onUnavailable: () => unavailable++,
          ))));
      await tester.pumpAndSettle();
    }

    Finder tile(String id) => find.byKey(ValueKey('gallery-$id'));

    testWidgets('asks for the permission by itself, then shows the photos',
        (tester) async {
      final phone = _Phone([_photo(1), _video(2, seconds: 75)])
        ..now = GalleryAccess.denied
        ..answer = GalleryAccess.full;
      await show(tester, phone);
      expect(phone.asked, ['access', 'request', 'items all null 0+120']);
      expect(tile('p1'), findsOneWidget);
      expect(find.text('1:15'), findsOneWidget);
      expect(find.text('Сүүлийн үеийнх'), findsOneWidget);
    });

    testWidgets('several: taps number the tiles; "Дараах" hands them over',
        (tester) async {
      await show(tester, _Phone([for (var i = 0; i < 12; i++) _photo(i)]));
      expect(find.byKey(const ValueKey('gallery-next')), findsNothing);
      for (final id in ['p3', 'p0', 'p5']) {
        await tester.tap(tile(id));
        await tester.pump();
      }
      Finder number(String id, String n) =>
          find.descendant(of: tile(id), matching: find.text(n));
      expect(number('p3', '1'), findsOneWidget);
      expect(number('p5', '3'), findsOneWidget);

      // Taking one back moves the others up.
      await tester.tap(tile('p3'));
      await tester.pump();
      expect(number('p0', '1'), findsOneWidget);
      expect(number('p5', '2'), findsOneWidget);
      await tester.tap(find.text('Дараах (2)'));
      await tester.pumpAndSettle();
      expect(picked, [
        ['p0', 'p5']
      ]);
    });

    testWidgets('keeps to the limits and says why', (tester) async {
      await show(
          tester, _Phone([_photo(1), _photo(2), _video(3), _video(4, mb: 99)]),
          maxItems: 2,
          maxVideos: 1,
          problem: (item) => item.videoProblem(maxMb: 50));
      await tester.tap(tile('v4'));
      await tester.pumpAndSettle();
      expect(find.textContaining('99MB'), findsOneWidget);
      await tester.tap(tile('p1'));
      await tester.tap(tile('v3'));
      await tester.tap(tile('p2'));
      await tester.pumpAndSettle();
      expect(find.text('2 хүртэл файл сонгоно.'), findsOneWidget);
      expect(find.text('Дараах (2)'), findsOneWidget);
    });

    testWidgets('one: a tap chooses at once; the camera comes first',
        (tester) async {
      var camera = 0;
      await show(tester, _Phone([_photo(1), _photo(2)]),
          maxItems: 1, onCamera: () => camera++);
      await tester.tap(tile('p2'));
      await tester.pumpAndSettle();
      expect(picked, [
        ['p2']
      ]);
      await tester.tap(find.byKey(const ValueKey('gallery-camera')));
      expect(camera, 1);
      expect(
          tester.getTopLeft(find.byKey(const ValueKey('gallery-camera'))).dx, 0);
    });

    testWidgets('refused: explains, asks again, or uses the phone\'s picker',
        (tester) async {
      final phone = _Phone([_photo(1)])..now = GalleryAccess.denied;
      await show(tester, phone);
      expect(find.text('Зөвшөөрөх'), findsOneWidget);
      await tester.tap(find.text('Утасны сонгогчоор сонгох'));
      expect(fellBack, 1);

      phone.answer = GalleryAccess.full;
      await tester.tap(find.text('Зөвшөөрөх'));
      await tester.pumpAndSettle();
      expect(tile('p1'), findsOneWidget);
    });

    testWidgets(
        'blocked: the button opens the settings; coming back shows the photos',
        (tester) async {
      final phone = _Phone([_photo(1)])
        ..now = GalleryAccess.denied
        ..answer = GalleryAccess.blocked;
      await show(tester, phone);
      await tester.tap(find.text('Тохиргоо нээх'));
      await tester.pump();
      expect(phone.asked.last, 'settings');

      // Nothing was allowed there: the same page stays.
      phone.now = GalleryAccess.denied;
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Тохиргоо нээх'), findsOneWidget);

      phone.now = GalleryAccess.full;
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(tile('p1'), findsOneWidget);
    });

    testWidgets('asked twice without a dialog, the button opens the settings',
        (tester) async {
      final phone = _Phone([])..now = GalleryAccess.denied;
      await show(tester, phone);
      phone.answer = GalleryAccess.blocked;
      await tester.tap(find.text('Зөвшөөрөх'));
      await tester.pumpAndSettle();
      expect(phone.asked.last, 'settings');
      expect(find.text('Тохиргоо нээх'), findsOneWidget);
    });

    testWidgets('limited access shows the allowed photos and can add more',
        (tester) async {
      final phone = _Phone([_photo(1)])..now = GalleryAccess.limited;
      await show(tester, phone);
      expect(find.textContaining('Зөвхөн таны зөвшөөрсөн'), findsOneWidget);
      expect(phone.asked, isNot(contains('request')));
      await tester.tap(tile('p1'));
      await tester.pump();

      // The person swaps the allowed photo for another one.
      phone.media = [_photo(2)];
      await tester.tap(find.text('Нэмж сонгох'));
      await tester.pumpAndSettle();
      expect(tile('p2'), findsOneWidget);
      expect(find.byKey(const ValueKey('gallery-next')), findsNothing,
          reason: 'the photo that was chosen is no longer allowed');
      await tester.tap(find.text('Бүгдийг харуулах'));
      expect(phone.asked.last, 'settings');
    });

    testWidgets('older photos load while scrolling, each once', (tester) async {
      final phone = _Phone([for (var i = 0; i < 300; i++) _photo(i)]);
      await show(tester, phone);
      expect(phone.asked.where((call) => call.startsWith('items')),
          ['items all null 0+120']);
      // A photo taken meanwhile moves every page by one.
      phone.media = [_photo(999), ...phone.media];
      await tester.scrollUntilVisible(tile('p299'), 600,
          scrollable: find.byType(Scrollable).first, maxScrolls: 200);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull,
          reason: 'a photo shown twice would repeat a key');
      expect(
          phone.asked.where((call) => call.startsWith('items')).length, 3);
    });

    testWidgets('an album narrows the grid; its menu opens the phone\'s picker',
        (tester) async {
      final phone = _Phone([_photo(1), _video(2)])
        ..albumList.addAll([
          GalleryAlbum(id: 'v', name: 'Screenshots', count: 1, cover: _video(2)),
          GalleryAlbum(id: 'p', name: 'Instagram', count: 1, cover: _photo(1)),
        ]);
      await show(tester, phone);
      await tester.tap(tile('p1'));
      await tester.tap(find.byKey(const ValueKey('gallery-album')));
      await tester.pumpAndSettle();
      expect(find.text('Instagram'), findsOneWidget);
      await tester.tap(find.text('Дэлгэцийн зураг'));
      await tester.pumpAndSettle();
      expect(tile('v2'), findsOneWidget);
      expect(tile('p1'), findsNothing);
      expect(find.text('Дараах (1)'), findsOneWidget,
          reason: 'a choice in another album is kept');

      await tester.tap(find.byKey(const ValueKey('gallery-album')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Өөр газраас сонгох'));
      await tester.pumpAndSettle();
      expect(fellBack, 1);
    });

    testWidgets('no gallery on this device is reported, not shown as empty',
        (tester) async {
      await show(tester, _Phone([])..now = GalleryAccess.unavailable);
      expect(unavailable, 1);
      await tester.pumpWidget(const SizedBox());
      await show(tester, _Phone([]));
      expect(find.text('Зураг, бичлэг алга байна'), findsOneWidget);
    });
  });

  group('the create screens', () {
    Future<void> open(WidgetTester tester, Widget composer) async {
      screen(tester);
      final router = GoRouter(initialLocation: '/feed', routes: [
        GoRoute(
            path: '/feed', builder: (_, __) => const Scaffold(body: Text('Feed'))),
        GoRoute(path: '/compose', builder: (_, __) => composer),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(
          ProviderScope(child: MaterialApp.router(routerConfig: router)));
      unawaited(router.push('/compose'));
      await tester.pumpAndSettle();
    }

    Finder tile(String id) => find.byKey(ValueKey('gallery-$id'));
    Future<void> back(WidgetTester tester) async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    testWidgets('a new post opens on the phone\'s photos and takes several',
        (tester) async {
      final phone = _Phone([for (var i = 0; i < 20; i++) _photo(i)])
        ..folder = temp.path
        ..broken.add('p2');
      await open(tester,
          CreatePostScreen(publicationService: _Publisher(), gallery: phone));
      expect(find.text('Шинэ пост'), findsOneWidget);
      expect(tile('p0'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Хуваалцах'), findsNothing);
      expect(system.calls, isEmpty);

      for (final id in ['p4', 'p2', 'p1']) {
        await tester.tap(tile(id));
      }
      await tester.pump();
      await tester.tap(find.text('Дараах (3)'));
      await tester.pumpAndSettle();
      expect(phone.copied, ['p4@1440', 'p1@1440']);
      expect(find.text('Хуваалцах (2)'), findsOneWidget);
      expect(find.text('1 файлыг уншиж чадсангүй.'), findsOneWidget);
      expect(tile('p0'), findsNothing);

      // "+" adds to them; back returns to the draft without a question.
      await tester.tap(find.byKey(const ValueKey('post-add-media')));
      await tester.pumpAndSettle();
      expect(find.text('Зураг, видео нэмэх'), findsOneWidget);
      expect(find.text('Бичвэр'), findsNothing);
      await back(tester);
      expect(find.text('Хуваалцах (2)'), findsOneWidget);
      expect(find.text('Нооргоос гарах уу?'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('post-add-media')));
      await tester.pumpAndSettle();
      for (var i = 5; i < 14; i++) {
        await tester.tap(tile('p$i'));
      }
      await tester.pumpAndSettle();
      expect(find.text('8 хүртэл файл сонгоно.'), findsOneWidget);
      await tester.tap(find.text('Дараах (8)'));
      await tester.pumpAndSettle();
      expect(find.text('Хуваалцах (10)'), findsOneWidget);
      expect(find.byKey(const ValueKey('post-add-media')), findsNothing);
    });

    testWidgets('"Бичвэр" goes to the words; an empty screen just closes',
        (tester) async {
      final phone = _Phone([_photo(0)])..folder = temp.path;
      await open(tester,
          CreatePostScreen(publicationService: _Publisher(), gallery: phone));
      await tester.tap(find.text('Бичвэр'));
      await tester.pumpAndSettle();
      expect(tester.testTextInput.hasAnyClients, isTrue,
          reason: 'the caption has the keyboard');
      tester.testTextInput.enterText('Өнөө шөнө');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('text-post-card')), findsOneWidget);

      // A photo instead of the coloured card; the words stay.
      await tester.ensureVisible(
          find.byKey(const ValueKey('text-post-pick-media')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('text-post-pick-media')));
      await tester.pumpAndSettle();
      await tester.tap(tile('p0'));
      await tester.pump();
      await tester.tap(find.text('Дараах (1)'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('text-post-card')), findsNothing);
      expect(find.text('Өнөө шөнө'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());

      await open(tester,
          CreatePostScreen(publicationService: _Publisher(), gallery: phone));
      await back(tester);
      expect(find.text('Feed'), findsOneWidget);
    });

    testWidgets('without permission a post still uses the phone\'s picker',
        (tester) async {
      final path = '${temp.path}/cloud.jpg';
      File(path).writeAsBytesSync(_jpeg);
      system.files = [XFile(path)];
      await open(
          tester,
          CreatePostScreen(
              publicationService: _Publisher(),
              gallery: _Phone([])..now = GalleryAccess.denied));
      await tester.tap(find.text('Утасны сонгогчоор сонгох'));
      await tester.pumpAndSettle();
      expect(system.calls, ['media 10']);
      expect(find.byKey(const ValueKey('post-publish')).hitTestable(),
          findsOneWidget);
      expect(find.byKey(const ValueKey('post-add-media')), findsOneWidget);
    });

    testWidgets('a reel shows only videos, and a tap takes one',
        (tester) async {
      // The phone makes a video smaller before it is uploaded, so one over
      // the server's 50MB may be chosen too.
      final phone = _Phone([_photo(0), _video(1, mb: 80), _video(2, mb: 480)])
        ..folder = temp.path;
      await open(
          tester,
          CreatePostScreen(
              videoOnly: true,
              publicationService: _Publisher(),
              gallery: phone));
      expect(tile('p0'), findsNothing);
      await tester.tap(tile('v2'));
      await tester.pumpAndSettle();
      expect(phone.copied, isEmpty);
      expect(find.textContaining('480MB'), findsOneWidget);
      await tester.tap(tile('v1'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(seconds: 16));
      await tester.pumpAndSettle();
      expect(phone.copied, ['v1@1440']);
      expect(find.text('Reel хуваалцах'), findsOneWidget);
    });

    testWidgets('a story opens on the phone\'s photos; a tap opens the editor',
        (tester) async {
      final phone = _Phone([_photo(0), _video(1, seconds: 90)])
        ..folder = temp.path;
      await open(tester,
          CreateStoryScreen(publicationService: _Publisher(), gallery: phone));
      expect(find.text('Зургийн сан'), findsNothing);
      expect(find.byKey(const ValueKey('gallery-camera')), findsOneWidget);
      await tester.tap(tile('v1'));
      await tester.pumpAndSettle();
      expect(find.textContaining('60 секундээс богино'), findsOneWidget);

      await tester.tap(tile('p0'));
      // Reading the file and checking the picture are real work.
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump();
      }
      expect(phone.copied, ['p0@1920']);
      expect(find.text('Story-д хуваалцах'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a story without permission keeps its three buttons',
        (tester) async {
      await open(
          tester,
          CreateStoryScreen(
              publicationService: _Publisher(),
              gallery: _Phone([])..now = GalleryAccess.denied));
      for (final label in ['Зөвшөөрөх', 'Зургийн сан', 'Камер', 'Видео сан']) {
        expect(find.text(label), findsOneWidget);
      }
      await tester.tap(find.text('Зургийн сан'));
      await tester.pumpAndSettle();
      expect(system.calls, ['image gallery']);
    });

    testWidgets('where the app has no gallery the old screens are there',
        (tester) async {
      _Phone none() => _Phone([])..now = GalleryAccess.unavailable;
      await open(tester,
          CreateStoryScreen(publicationService: _Publisher(), gallery: none()));
      expect(find.text('Зургийн сан'), findsOneWidget);
      expect(find.text('Зөвшөөрөх'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await open(tester,
          CreatePostScreen(publicationService: _Publisher(), gallery: none()));
      await tester.tap(find.text('Зураг, видео сонгох (10 хүртэл)'));
      await tester.pumpAndSettle();
      expect(system.calls, ['media 10']);
    });
  });
}
