import 'dart:async';
import 'dart:convert';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as image;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart'
    show ImagePickerPlatform, MediaOptions;
import 'package:night_owl_ub/core/services/screen_awake.dart';
import 'package:night_owl_ub/core/theme/app_fonts.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feed/screens/create_story_screen.dart';
import 'package:night_owl_ub/features/feed/services/close_friends.dart';
import 'package:night_owl_ub/features/profile/screens/close_friends_screen.dart';
import 'package:night_owl_ub/features/feed/services/story_drafts.dart';
import 'package:night_owl_ub/features/feed/services/story_drafts_io.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';
import 'package:night_owl_ub/features/profile/services/people_service.dart';

const _me = '10000000-0000-0000-0000-000000000001';
final _jpeg =
    Uint8List.fromList(image.encodeJpg(image.Image(width: 8, height: 8)));

class _Session extends PublicationSession {
  @override
  String get ownerId => _me;
  @override
  String get token => 'captured-token';
  @override
  bool get isCurrent => true;
  @override
  void close() {}
}

class _Publisher extends ContentPublicationService {
  final _session = _Session();
  final rows = <Map<String, dynamic>>[];
  @override
  PublicationSession captureSession() => _session;
  @override
  Future<String> uploadStory(PublicationSession session, Uint8List bytes,
          {required String path, required String contentType}) async =>
      'https://example.test/$path';
  @override
  Future<String?> publish(PublicationSession session, String table,
      Map<String, dynamic> row) async {
    rows.add(row);
    return 'active';
  }
}

/// A phone's camera: writes down what it was asked and "takes" [folder]/shot.
class _Camera extends CameraPlatform {
  _Camera(this.folder);
  final Directory folder;
  final log = <String>[];

  /// The code of the error the camera answers with, by whether sound is asked.
  String? Function(bool sound) refuse = (_) => null;
  int _next = 0;

  @override
  Future<List<CameraDescription>> availableCameras() async => const [
        CameraDescription(
            name: 'back',
            lensDirection: CameraLensDirection.back,
            sensorOrientation: 90),
        CameraDescription(
            name: 'front',
            lensDirection: CameraLensDirection.front,
            sensorOrientation: 90),
      ];
  @override
  Future<int> createCameraWithSettings(
      CameraDescription description, MediaSettings settings) async {
    log.add('open ${description.name} sound=${settings.enableAudio}');
    if (refuse(settings.enableAudio) case final code?) {
      throw PlatformException(code: code);
    }
    return ++_next;
  }

  @override
  Future<void> initializeCamera(int cameraId,
      {ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown}) async {}
  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) =>
      Stream.value(CameraInitializedEvent(
          cameraId, 1920, 1080, ExposureMode.auto, true, FocusMode.auto, true));
  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) =>
      StreamController<CameraErrorEvent>.broadcast().stream;
  @override
  Stream<CameraClosingEvent> onCameraClosing(int cameraId) =>
      StreamController<CameraClosingEvent>.broadcast().stream;
  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() =>
      StreamController<DeviceOrientationChangedEvent>.broadcast().stream;
  @override
  Future<void> lockCaptureOrientation(
      int cameraId, DeviceOrientation orientation) async {}
  @override
  Future<double> getMaxZoomLevel(int cameraId) async => 4;
  @override
  Future<void> setZoomLevel(int cameraId, double zoom) async =>
      log.add('zoom ${zoom.toStringAsFixed(1)}');
  @override
  Future<void> setFlashMode(int cameraId, FlashMode mode) async {
    log.add('flash ${mode.name}');
    // As an iPhone: the front camera has none.
    if (log.lastWhere((line) => line.startsWith('open')).contains('front')) {
      throw PlatformException(code: 'setFlashModeFailed');
    }
  }

  @override
  Future<XFile> takePicture(int cameraId) async {
    log.add('photo');
    return XFile(shot('shot.jpg'));
  }

  @override
  Future<void> prepareForVideoRecording() async {}
  @override
  Future<void> startVideoCapturing(VideoCaptureOptions options) async =>
      log.add('record');
  @override
  Future<XFile> stopVideoRecording(int cameraId) async {
    log.add('stop');
    return XFile(shot('shot.mp4'));
  }

  @override
  Widget buildPreview(int cameraId) =>
      const ColoredBox(key: ValueKey('camera-picture'), color: Colors.teal);
  @override
  Future<void> dispose(int cameraId) async => log.add('close');

  String shot(String name) {
    final path = '${folder.path}/$name';
    File(path).writeAsBytesSync(_jpeg);
    return path;
  }
}

/// The phone's own picker, still open until [chosen].
class _Picker extends ImagePickerPlatform {
  final chosen = Completer<List<XFile>>();
  @override
  Future<List<XFile>> getMedia({required MediaOptions options}) =>
      chosen.future;
}

/// Drafts in memory: the files are tested on their own.
class _Drafts implements StoryDrafts {
  final kept = <String, StoryDraft>{};
  final media$ = <String, Uint8List>{};
  final discarded = <String>[];
  @override
  bool get supported => true;
  @override
  Future<List<StoryDraft>> all(String owner) async => kept.values.toList();
  @override
  Future<Uint8List> media(String owner, String id) async => media$[id]!;
  @override
  Future<void> save(String owner, String id,
      {required Uint8List media,
      required Map<String, dynamic> state,
      Uint8List? cover}) async {
    media$[id] = media;
    kept[id] = StoryDraft(
        id: id,
        savedAt: DateTime(2026, 12, 23, 21, 5),
        // As it comes back from the file.
        state: jsonDecode(jsonEncode(state)) as Map<String, dynamic>,
        cover: cover);
  }

  @override
  Future<void> delete(String owner, String id) async => kept.remove(id);
  @override
  Future<void> clear(String owner) async => kept.clear();
  @override
  Future<void> discardFile(String path) async => discarded.add(path);
}

class _Awake extends ScreenAwake {
  final log = <String>[];
  @override
  void hold() => log.add('hold');
  @override
  void release() => log.add('release');
}

class _Friends extends CloseFriendsService {
  final list = <PersonRow>[];
  Completer<void>? hold;
  @override
  Future<List<PersonRow>> all() async {
    await hold?.future;
    return [...list];
  }

  @override
  Future<void> set(String id, {required bool on}) async => on
      ? list.add({'id': id, 'username': id})
      : list.removeWhere((person) => person['id'] == id);
}

class _People extends PeopleService {
  @override
  Future<List<PersonRow>> following(String me, {int limit = 100}) async => [
        {'id': 'uyangaa', 'username': 'uyangaa'}
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppFonts.configure();
  late Directory folder;
  late _Camera camera;
  late _Drafts drafts;
  late _Friends friends;
  late _Publisher publisher;
  late _Awake awake;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('nightowl-story-camera-');
    CameraPlatform.instance = camera = _Camera(folder);
    drafts = _Drafts();
    friends = _Friends();
    publisher = _Publisher();
    awake = _Awake();
  });
  tearDown(() {
    try {
      folder.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows can still hold a picture that was just shown.
    }
  });

  Finder key(String name) => find.byKey(ValueKey(name));

  /// Reading a file and checking a picture are real work.
  Future<void> work(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  /// What takes more steps than one [work].
  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 20 && !done(); i++) {
      await work(tester);
    }
    expect(done(), isTrue);
  }

  Future<GoRouter> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(initialLocation: '/feed', routes: [
      GoRoute(
          path: '/feed',
          builder: (_, __) => const Scaffold(body: Text('Feed'))),
      GoRoute(
          path: '/create',
          builder: (_, __) => CreateStoryScreen(publicationService: publisher)),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(overrides: [
      sessionUserIdProvider.overrideWithValue(_me),
      storyDraftsProvider.overrideWithValue(drafts),
      screenAwakeProvider.overrideWithValue(awake),
      closeFriendsServiceProvider.overrideWithValue(friends),
      peopleServiceProvider.overrideWithValue(_People()),
    ], child: MaterialApp.router(routerConfig: router)));
    unawaited(router.push('/create'));
    await work(tester);
    addTearDown(() => tester.pumpWidget(const SizedBox()));
    return router;
  }

  final editor = find.byKey(const ValueKey('story-share'));

  Future<void> share(WidgetTester tester) async {
    await tester.tap(editor);
    // The picture is drawn at full size and written as a JPEG.
    await until(tester, () => publisher.rows.isNotEmpty);
    await work(tester);
  }

  /// The app goes behind another one, or comes back.
  void behind(WidgetTester tester, bool away) {
    for (final state in away
        ? const [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
          ]
        : const [
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  Future<void> record(WidgetTester tester) async {
    await tester.tap(key('story-mode-video'));
    await tester.pump();
    await tester.tap(key('story-shutter'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(key('story-camera-time'), findsOneWidget);
  }

  List<String> last(int n) => camera.log.sublist(camera.log.length - n);

  group('the camera', () {
    testWidgets('is there at once; a tap takes a photo with its filter',
        (tester) async {
      await open(tester);
      expect(camera.log, ['open back sound=true', 'flash off']);
      expect(key('camera-picture'), findsOneWidget);
      expect(find.text('Зураг авах'), findsNothing); // no question first

      await tester.tap(key('story-camera-filters'));
      await tester.pump();
      await tester.tap(find.text('Mono'));
      await tester.pump();
      await tester.tap(key('story-shutter'));
      await work(tester);
      expect(camera.log, contains('photo'));
      expect(editor, findsOneWidget);
      // The camera's own file is not left on the phone, and the camera is off.
      expect(drafts.discarded.single, endsWith('shot.jpg'));
      expect(camera.log.last, 'close');
      // The editor starts with the filter the photo was seen with.
      expect(find.byType(ColorFiltered), findsWidgets);
    });

    testWidgets('a hold records until it is let go', (tester) async {
      await open(tester);
      final hold =
          await tester.startGesture(tester.getCenter(key('story-shutter')));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 200));
      expect(camera.log.last, 'record');
      expect(awake.log, ['hold']); // the phone must not lock meanwhile
      expect(key('story-camera-time'), findsOneWidget);
      // Nothing else can be opened meanwhile.
      expect(key('story-camera-live'), findsNothing);
      await hold.up();
      await tester.pump();
      expect(camera.log, contains('stop'));
      expect(awake.log, ['hold']);
      // Also until the video is ready.
      await until(tester, () => awake.log.length == 2);
      expect(awake.log, ['hold', 'release']);
    });

    testWidgets('leaving the app ends a recording and keeps it',
        (tester) async {
      await open(tester);
      await record(tester);
      behind(tester, true);
      await tester.pump();
      expect(last(2), ['stop', 'close']);
      expect(awake.log, ['hold', 'release']);
      // Made ready once the app is back.
      expect(drafts.discarded, isEmpty);
      behind(tester, false);
      await until(tester, () => drafts.discarded.isNotEmpty);
      expect(drafts.discarded.single, endsWith('shot.mp4'));
      expect(awake.log, ['hold', 'release']);
    });

    for (final back in [false, true]) {
      testWidgets('${back ? 'back' : 'X'} in a recording ends it and keeps it',
          (tester) async {
        await open(tester);
        await record(tester);
        if (back) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(find.byTooltip('Хаах').first);
        }
        await until(tester, () => drafts.discarded.isNotEmpty);
        expect(camera.log, contains('stop'));
        // Handed over, as after the red button.
        expect(drafts.discarded.single, endsWith('shot.mp4'));
        expect(find.byType(CreateStoryScreen), findsOneWidget);
      });
    }

    // On Android a recording outlives its camera and keeps the microphone.
    testWidgets('a page that goes in a recording ends it before the camera',
        (tester) async {
      final router = await open(tester);
      await record(tester);
      router.go('/feed');
      await work(tester);
      expect(last(2), ['stop', 'close']);
      expect(awake.log, ['hold', 'release']);
      expect(find.byType(CreateStoryScreen), findsNothing);
    });

    testWidgets('while what was chosen is made ready, X and back say so',
        (tester) async {
      final picker = _Picker();
      ImagePickerPlatform.instance = picker;
      await open(tester);
      await tester.tap(key('story-camera-gallery'));
      await tester.pump();
      final wait = find.textContaining('дуусахыг хүлээнэ үү');
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(wait, findsOneWidget);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(wait, findsNothing);
      await tester.tap(find.byTooltip('Хаах').first, warnIfMissed: false);
      await tester.pump();
      expect(wait, findsOneWidget);
      expect(find.byType(CreateStoryScreen), findsOneWidget);
      picker.chosen.complete(const []);
      await work(tester);
    });

    testWidgets('in a recording the flash button is a light', (tester) async {
      await open(tester);
      await record(tester);
      await tester.tap(find.byTooltip('Флаш асаах'));
      await tester.pump();
      expect(camera.log.last, 'flash torch');
      await tester.tap(find.byTooltip('Флаш унтраах'));
      await tester.pump();
      expect(camera.log.last, 'flash off');
    });

    testWidgets('says that what was chosen from the phone is being prepared',
        (tester) async {
      final picker = _Picker();
      ImagePickerPlatform.instance = picker;
      await open(tester);
      expect(find.text('Бэлдэж байна…'), findsNothing);
      await tester.tap(key('story-camera-gallery'));
      await tester.pump();
      expect(find.text('Бэлдэж байна…'), findsOneWidget);
      picker.chosen.complete(const []);
      await work(tester);
      expect(find.text('Бэлдэж байна…'), findsNothing);
    });

    testWidgets('turns to the front one and is closed behind the app',
        (tester) async {
      await open(tester);
      await tester.tap(key('story-camera-flip'));
      await work(tester);
      expect(camera.log, [
        'open back sound=true',
        'flash off',
        'close',
        'open front sound=true',
        'flash off',
      ]);
      behind(tester, true);
      await tester.pump();
      expect(camera.log.last, 'close');
      behind(tester, false);
      await work(tester);
      expect(last(2), ['open front sound=true', 'flash off']);
    });

    testWidgets('the front camera opens with the flash left on',
        (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Флаш асаах'));
      await tester.pump();
      expect(camera.log.last, 'flash always');
      await tester.tap(key('story-camera-flip'));
      await work(tester);
      // Its button is not there, so it does not fire.
      expect(camera.log.last, 'flash off');
      expect(key('camera-picture'), findsOneWidget);
      expect(find.text('Зураг, видео'), findsNothing); // not the fallback
      await tester.tap(key('story-camera-flip'));
      await work(tester);
      expect(camera.log.last, 'flash always');
    });

    testWidgets('works without the microphone', (tester) async {
      camera.refuse = (sound) => sound ? 'AudioAccessDenied' : null;
      await open(tester);
      expect(
          camera.log,
          containsAllInOrder(
              ['open back sound=true', 'open back sound=false']));
      expect(key('camera-picture'), findsOneWidget);
      await record(tester);
      expect(find.text('Микрофоны зөвшөөрөлгүй тул бичлэг дуугүй.'),
          findsOneWidget);
      await tester.pump(const Duration(milliseconds: 750));
      // The bar with the way to the settings stands above the button.
      expect(
          tester.getRect(find.text('Тохиргоо')).bottom,
          lessThan(tester.getTopLeft(key('story-shutter')).dy));
    });

    testWidgets('refused: says where to allow it and offers the rest',
        (tester) async {
      camera.refuse = (_) => 'CameraAccessDenied';
      await open(tester);
      expect(find.textContaining('Камерын зөвшөөрөл хаалттай'), findsOneWidget);
      expect(find.text('Тохиргоо нээх'), findsOneWidget);
      expect(find.text('Зураг, видео'), findsOneWidget);
      expect(find.text('Live'), findsOneWidget);
    });
  });

  group('a draft', () {
    /// A story of words, ready to be shared.
    Future<GoRouter> words(WidgetTester tester) async {
      final router = await open(tester);
      await tester.tap(key('story-camera-text'));
      await work(tester);
      if (find.text('Болсон').evaluate().isNotEmpty) {
        await tester.enterText(find.byType(TextField).first, 'Өнөө орой');
        await tester.tap(find.text('Болсон'));
        await work(tester);
      }
      expect(editor, findsOneWidget);
      return router;
    }

    testWidgets('is kept when leaving, opened again and gone once shared',
        (tester) async {
      await words(tester);
      await tester.tap(find.byTooltip('Хаах').first);
      await work(tester);
      expect(find.text('Ноорогт хадгалах уу?'), findsOneWidget);
      await tester.tap(key('story-save-draft'));
      await work(tester);
      await work(tester);
      expect(drafts.kept, hasLength(1));
      final saved = drafts.kept.values.single;
      expect(saved.state['textCard'], isNotNull);
      expect(find.byType(CreateStoryScreen), findsNothing);

      final router = GoRouter.of(tester.element(find.text('Feed')));
      unawaited(router.push('/create'));
      await work(tester);
      await tester.tap(key('story-camera-drafts'));
      await work(tester);
      expect(find.text('12/23 21:05'), findsOneWidget);
      await tester.tap(key('story-draft-${saved.id}'));
      await work(tester);
      expect(editor, findsOneWidget);
      await share(tester);
      expect(publisher.rows, hasLength(1));
      expect(drafts.kept, isEmpty);
    });

    testWidgets('is not kept when thrown away: the camera is there again',
        (tester) async {
      Future<void> throwAway() async {
        await tester.tap(find.byTooltip('Хаах').first);
        await work(tester);
        await tester.tap(key('story-discard'));
        await work(tester);
        expect(editor, findsNothing);
        expect(key('camera-picture'), findsOneWidget);
      }

      await words(tester);
      await throwAway();
      expect(drafts.kept, isEmpty);
      // Nothing of it is in the next story.
      await tester.tap(key('story-camera-text'));
      final field = find.byType(TextField);
      await until(tester, () => field.evaluate().isNotEmpty);
      expect(tester.widget<TextField>(field.first).controller!.text, isEmpty);
      await tester.tap(find.text('Болсон'));
      await work(tester);
      await throwAway();
      // X on the camera closes the page.
      await tester.tap(find.byTooltip('Хаах').first);
      await work(tester);
      expect(find.byType(CreateStoryScreen), findsNothing);
    });

    testWidgets('for close friends only: chosen, and an empty list is refused',
        (tester) async {
      await words(tester);
      // Nobody is on the list yet: it is opened first, nothing is shared.
      await tester.tap(key('story-share-friends'));
      await work(tester);
      expect(publisher.rows, isEmpty);
      await tester.tap(key('close-friend-uyangaa'));
      await work(tester);
      await tester.tap(find.byTooltip('Буцах').first);
      await work(tester);
      expect(friends.list, hasLength(1));
      await tester.tap(key('story-share-friends'));
      await until(tester, () => publisher.rows.isNotEmpty);
      await work(tester);
      expect(publisher.rows.single['close_friends'], true);
    });

    testWidgets('an empty list of close friends shares with who is chosen on it',
        (tester) async {
      await words(tester);
      await tester.tap(key('story-share-friends'));
      await work(tester);
      final share = key('close-friends-done');
      expect(find.descendant(of: share, matching: find.text('Хуваалцах')),
          findsOneWidget);
      await tester.tap(share); // to nobody
      await work(tester);
      expect(find.byType(CloseFriendsScreen), findsOneWidget);
      await tester.tap(key('close-friend-uyangaa'));
      await work(tester);
      await tester.tap(share);
      await until(tester, () => publisher.rows.isNotEmpty);
      await work(tester);
      expect(publisher.rows.single['close_friends'], true);
      expect(find.byType(CreateStoryScreen), findsNothing);
    });

    testWidgets('held down, the button of the close friends opens their list',
        (tester) async {
      await words(tester);
      friends.list.add({'id': 'uyangaa', 'username': 'uyangaa'});
      await tester.longPress(key('story-share-friends'));
      await work(tester);
      expect(find.byType(CloseFriendsScreen), findsOneWidget);
      await tester.tap(find.text('Болсон'));
      await work(tester);
      // Back in the editor: nothing was shared.
      expect(find.byType(CloseFriendsScreen), findsNothing);
      expect(editor, findsOneWidget);
      expect(publisher.rows, isEmpty);
    });

    testWidgets('waits for the list of close friends, and nothing else begins',
        (tester) async {
      await words(tester);
      friends.list.add({'id': 'uyangaa', 'username': 'uyangaa'});
      friends.hold = Completer();
      await tester.tap(key('story-share-friends'));
      await tester.pump();
      // Words written now would not be in the picture.
      await tester.tap(find.byIcon(Icons.text_fields_rounded),
          warnIfMissed: false);
      await tester.tap(editor, warnIfMissed: false);
      await work(tester);
      expect(find.byType(TextField), findsNothing);
      expect(publisher.rows, isEmpty);
      friends.hold!.complete();
      await until(tester, () => publisher.rows.isNotEmpty);
      await work(tester);
      expect(publisher.rows.single['close_friends'], true);
    });

    testWidgets('the arrow opens an empty list of close friends once',
        (tester) async {
      await words(tester);
      await tester.tap(key('story-audience'));
      await work(tester);
      await tester.tap(key('story-audience-close'));
      await work(tester);
      expect(find.byType(CloseFriendsScreen), findsOneWidget);
      await tester.tap(find.byTooltip('Буцах').first);
      await work(tester);
      expect(find.byType(CloseFriendsScreen), findsNothing);
      expect(editor, findsOneWidget);
      expect(publisher.rows, isEmpty);
    });

    testWidgets('back leaves the drawing and the filters before the story',
        (tester) async {
      await words(tester);
      final draw = find.byTooltip('Зурах');
      await tester.ensureVisible(draw);
      await tester.tap(draw);
      await work(tester);
      expect(draw, findsNothing);
      await tester.binding.handlePopRoute();
      await work(tester);
      expect(draw, findsOneWidget);

      final filters = find.byTooltip('Filter');
      await tester.ensureVisible(filters);
      await tester.tap(filters);
      await work(tester);
      expect(find.text('Mono'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await work(tester);
      expect(find.text('Mono'), findsNothing);

      expect(find.text('Ноорогт хадгалах уу?'), findsNothing);
      await tester.binding.handlePopRoute();
      await work(tester);
      expect(find.text('Ноорогт хадгалах уу?'), findsOneWidget);
    });
  });

  test('drafts are files of one account, and a half written one is dropped',
      () async {
    final files = FileStoryDrafts(() async => folder);
    await files.save('a', 'one',
        media: _jpeg, state: {'text': 'нэг'}, cover: _jpeg);
    await files.save('a', 'two', media: _jpeg, state: {'text': 'хоёр'});
    await files.save('b', 'three', media: _jpeg, state: {});
    Directory('${folder.path}/story_drafts/a/half').createSync();
    final mine = await files.all('a');
    expect(mine.map((draft) => draft.id), unorderedEquals(['one', 'two']));
    expect(mine.firstWhere((draft) => draft.id == 'one').cover, _jpeg);
    expect(await files.media('a', 'one'), _jpeg);
    expect(
        Directory('${folder.path}/story_drafts/a/half').existsSync(), isFalse);
    await files.save('a', 'one', media: _jpeg, state: {'text': 'дахин'});
    expect(
        (await files.all('a'))
            .firstWhere((draft) => draft.id == 'one')
            .state['text'],
        'дахин');
    await files.delete('a', 'two');
    await files.clear('a');
    expect(await files.all('a'), isEmpty);
    expect(await files.all('b'), hasLength(1));
  });
}
