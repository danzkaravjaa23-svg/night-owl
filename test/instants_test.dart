import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/core/widgets/app_avatar.dart';
import 'package:night_owl_ub/core/widgets/dark_system_ui.dart';
import 'package:night_owl_ub/features/instants/instants_row.dart';
import 'package:night_owl_ub/features/instants/instants_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthClientOptions, SupabaseClient;

// 1x1 transparent PNG.
final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');

class _FakeService implements InstantsService {
  final sent = <Uint8List>[];
  final opened = <String>[];
  final Map<String, InstantPhoto?> photos;
  Object? sendError, openError;

  /// What an answer waits for.
  Completer<void>? hold;

  /// Null is a server that does not know my_instants_summary yet.
  MyInstants? mineNow;
  _FakeService({this.photos = const {}, this.mineNow});

  @override
  Future<MyInstants?> mine() async => mineNow;

  @override
  Future<void> send(Uint8List bytes, {String mime = 'image/jpeg'}) async {
    await hold?.future;
    if (sendError != null) throw sendError!;
    sent.add(bytes);
  }

  @override
  Future<InstantPhoto?> open(String id) async {
    await hold?.future;
    if (openError != null) throw openError!;
    opened.add(id);
    return photos[id];
  }

  List<InstantSender> inboxNow = const [];
  Object? inboxError;

  @override
  Future<List<InstantSender>> inbox() async {
    if (inboxError != null) throw inboxError!;
    return inboxNow;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

InstantPreview _preview(String id, String user, int minutesAgo) =>
    InstantPreview(
        id: id,
        userId: user,
        username: user,
        createdAt: DateTime.now().subtract(Duration(minutes: minutesAgo)));

Widget _app(_FakeService service, List<InstantSender> senders,
        {Future<Uint8List?> Function()? takePhoto,
        Future<Uint8List?> Function()? pickPhoto}) =>
    ProviderScope(
      overrides: [
        instantsServiceProvider.overrideWithValue(service),
        instantInboxProvider.overrideWith((ref) async => senders),
        sessionUserIdProvider.overrideWith((ref) => 'me'),
      ],
      child: MaterialApp(
        home: Scaffold(
            body: InstantsRow(takePhoto: takePhoto, pickPhoto: pickPhoto)),
      ),
    );

void main() {
  test('a reload that fails keeps the instants already shown', () async {
    final service = _FakeService()
      ..inboxNow = [
        InstantSender(
            userId: 'bat', username: 'bat', instants: [_preview('1', 'bat', 2)])
      ];
    final container = ProviderContainer(overrides: [
      instantsServiceProvider.overrideWithValue(service),
      sessionUserIdProvider.overrideWith((ref) => 'me'),
    ]);
    addTearDown(container.dispose);
    container.listen(instantInboxProvider, (_, __) {});
    await container.read(instantInboxProvider.future);
    service.inboxError = Exception('offline');
    container.invalidate(instantInboxProvider);
    await expectLater(
        container.read(instantInboxProvider.future), throwsException);
    expect(container.read(instantInboxProvider).valueOrNull?.single.userId,
        'bat');
  });

  testWidgets('shows the camera bubble and one bubble per sender with a count',
      (tester) async {
    final service = _FakeService();
    await tester.pumpWidget(_app(service, [
      InstantSender(
          userId: 'bat',
          username: 'bat',
          instants: [_preview('1', 'bat', 9), _preview('2', 'bat', 3)]),
      InstantSender(
          userId: 'saraa',
          username: 'saraa',
          instants: [_preview('3', 'saraa', 1)]),
    ]));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('instant-camera')), findsOneWidget);
    expect(find.text('Яг Одоо'), findsOneWidget);
    expect(find.byKey(const ValueKey('instant-from-bat')), findsOneWidget);
    expect(find.byKey(const ValueKey('instant-from-saraa')), findsOneWidget);
    expect(find.text('2'), findsOneWidget, reason: 'bat has two waiting');
    expect(find.bySemanticsLabel('bat-ийн 2 шинэ Яг Одоо'), findsOneWidget);
  });

  testWidgets('camera photo is previewed and only sent after "Илгээх"',
      (tester) async {
    final service = _FakeService();
    var shots = 0;
    await tester.pumpWidget(_app(service, const [], takePhoto: () async {
      shots++;
      return _png;
    }));
    await tester.tap(find.byKey(const ValueKey('instant-camera')));
    await tester.pumpAndSettle();
    expect(find.text('Илгээх'), findsOneWidget);
    await tester.tap(find.text('Дахин авах'));
    await tester.pumpAndSettle();
    expect(service.sent, isEmpty, reason: 'retake sends nothing');
    // The camera was opened again and its photo is here.
    expect(shots, 2);
    await tester.tap(find.byKey(const ValueKey('instant-send')));
    await tester.pumpAndSettle();
    expect(service.sent, hasLength(1));
    expect(find.textContaining('Яг Одоо илгээгдлээ'), findsOneWidget);
  });

  testWidgets('a photo that did not send is still there to be sent',
      (tester) async {
    final service = _FakeService()
      ..hold = Completer<void>()
      ..sendError = const InstantSendException('Сүлжээ удаан байна.');
    await tester
        .pumpWidget(_app(service, const [], takePhoto: () async => _png));
    await tester.tap(find.byKey(const ValueKey('instant-camera')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('instant-send')));
    await tester.pump();
    expect(find.text('Илгээж байна…'), findsOneWidget);
    service.hold!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Сүлжээ удаан байна.'), findsOneWidget);

    service.sendError = null;
    await tester.tap(find.byKey(const ValueKey('instant-send')));
    await tester.pumpAndSettle();
    expect(service.sent, [_png]);
    expect(find.byKey(const ValueKey('instant-send')), findsNothing);
    expect(find.textContaining('Яг Одоо илгээгдлээ'), findsOneWidget);
  });

  testWidgets('on a small phone with large text the photo makes room',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final photo = img.encodePng(img.Image(width: 300, height: 400));
    await tester.pumpWidget(
        _app(_FakeService(), const [], takePhoto: () async => photo));
    final row = tester.element(find.byType(InstantsRow));
    await tester.runAsync(() => precacheImage(MemoryImage(photo), row));
    await tester.tap(find.byKey(const ValueKey('instant-camera')));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(Image).last).height, greaterThan(50));
    expect(tester.getRect(find.byKey(const ValueKey('instant-send'))).bottom,
        lessThanOrEqualTo(640));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a photo has time by its size to be sent', (tester) async {
    // Its helper isolate does not run on the clock of the test.
    final client = (await tester.runAsync(() async => SupabaseClient(
        'https://example.test', 'fixture-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          await Future<void>.delayed(const Duration(seconds: 90));
          return http.Response('null', 200, request: request);
        }))))!;
    addTearDown(client.dispose);
    var sent = false;
    unawaited(InstantsService(client)
        .send(Uint8List(300000))
        .then((_) => sent = true));
    await tester.pump(const Duration(seconds: 91));
    expect(sent, isTrue);
  });

  test('a grainy photo is made smaller instead of being refused', () async {
    final grain = math.Random(3);
    final dark = img.Image(width: 1080, height: 1440);
    for (final pixel in dark) {
      pixel.r = pixel.g = pixel.b = 40 + grain.nextInt(60);
    }
    final photo = img.encodeJpg(dark, quality: 95);
    expect(photo.length, greaterThan(700000));
    int? sent;
    final client = SupabaseClient('https://example.test', 'fixture-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          sent = base64Decode(
                  (jsonDecode(request.body) as Map)['p_image'] as String)
              .length;
          return http.Response('null', 200, request: request);
        }));
    addTearDown(client.dispose);
    await InstantsService(client).send(photo);
    expect(sent, lessThanOrEqualTo(700000));
  });

  testWidgets('a photo that may have arrived is not offered to be sent again',
      (tester) async {
    final service = _FakeService()
      ..sendError = const InstantSendException('Баталж чадсангүй', unsure: true);
    await tester
        .pumpWidget(_app(service, const [], takePhoto: () async => _png));
    await tester.tap(find.byKey(const ValueKey('instant-camera')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('instant-send')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('instant-send')), findsNothing);
    expect(find.text('Баталж чадсангүй'), findsOneWidget);
  });

  testWidgets('pulled away while the photo goes, only the sheet is closed',
      (tester) async {
    final service = _FakeService()..hold = Completer<void>();
    await tester
        .pumpWidget(_app(service, const [], takePhoto: () async => _png));
    await tester.tap(find.byKey(const ValueKey('instant-camera')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('instant-send')));
    await tester.pump();
    final height = tester.getSize(find.byType(BottomSheet)).height;
    await tester.drag(find.byType(BottomSheet), Offset(0, height * .7),
        warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20)); // still sliding away
    expect(find.textContaining('24 цагийн дараа'), findsOneWidget);
    service.hold!.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('24 цагийн дараа'), findsNothing);
    expect(find.byKey(const ValueKey('instant-camera')), findsOneWidget);
    expect(find.textContaining('Яг Одоо илгээгдлээ'), findsOneWidget);
  });

  testWidgets('a photo that did not open says so and can be opened again',
      (tester) async {
    final service = _FakeService(photos: {
      'a': InstantPhoto(
          id: 'a', userId: 'bat', bytes: _png, createdAt: DateTime.now()),
    })
      ..hold = Completer<void>()
      ..openError = Exception('offline');
    await tester.pumpWidget(_app(service, [
      InstantSender(
          userId: 'bat', username: 'bat', instants: [_preview('a', 'bat', 5)])
    ]));
    await tester.pumpAndSettle();
    final from = find.byKey(const ValueKey('instant-from-bat'));
    final waiting = find.descendant(
        of: from, matching: find.byType(CircularProgressIndicator));
    expect(waiting, findsNothing);
    await tester.tap(from);
    await tester.pump();
    expect(waiting, findsOneWidget);
    service.hold!.complete();
    await tester.pumpAndSettle();
    expect(waiting, findsNothing);
    expect(find.text('Зургийг нээж чадсангүй. Дахин оролдоно уу.'),
        findsOneWidget);

    service.openError = null;
    await tester.tap(from);
    await tester.pumpAndSettle();
    expect(find.byType(InstantViewer), findsOneWidget);
  });

  testWidgets('without a camera the photo can come from the library',
      (tester) async {
    final service = _FakeService();
    await tester.pumpWidget(_app(service, const [],
        takePhoto: () async => throw Exception('no camera'),
        pickPhoto: () async => _png));
    await tester.tap(find.byKey(const ValueKey('instant-camera')));
    await tester.pumpAndSettle();
    expect(find.text('Камер нээгдсэнгүй'), findsOneWidget);
    await tester.tap(find.text('Цомгоос сонгох'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('instant-send')));
    await tester.pumpAndSettle();
    expect(service.sent, hasLength(1));
  });

  testWidgets('opens a sender\'s instants oldest first, skipping gone ones',
      (tester) async {
    final service = _FakeService(photos: {
      'a': InstantPhoto(
          id: 'a', userId: 'bat', bytes: _png, createdAt: DateTime.now()),
      'b': null, // already opened elsewhere or expired
      'c': InstantPhoto(
          id: 'c', userId: 'bat', bytes: _png, createdAt: DateTime.now()),
    });
    await tester.pumpWidget(_app(service, [
      InstantSender(userId: 'bat', username: 'bat', instants: [
        _preview('a', 'bat', 30),
        _preview('b', 'bat', 20),
        _preview('c', 'bat', 10),
      ]),
    ]));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('instant-from-bat')));
    await tester.pumpAndSettle();
    expect(find.byType(InstantViewer), findsOneWidget);
    expect(find.textContaining('нэг удаа харагдана'), findsOneWidget);
    await tester.tapAt(const Offset(200, 400)); // next
    await tester.pumpAndSettle();
    expect(find.byType(InstantViewer), findsOneWidget);
    await tester.tap(find.byTooltip('Хаах'));
    await tester.pumpAndSettle();
    expect(find.byType(InstantViewer), findsNothing);
    expect(service.opened, ['a', 'b', 'c']);
  });

  testWidgets('the picture fills the page and the name stands at its top',
      (tester) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: InstantViewer(
            photo: InstantPhoto(
                id: 'a', userId: 'bat', bytes: _png, createdAt: DateTime.now()),
            sender: const InstantSender(
                userId: 'bat', username: 'bat', instants: []))));
    await tester.pumpAndSettle();
    final page = tester.getSize(find.byType(InstantViewer));
    expect(tester.getCenter(find.byType(Image).first).dy, page.height / 2);
    // The clock is white on it by day too.
    expect(find.byType(DarkSystemUi), findsOneWidget);
    for (final part in [
      find.byType(AppAvatar),
      find.text('bat'),
      find.byTooltip('Хаах')
    ]) {
      expect(tester.getCenter(part).dy, lessThan(70));
    }
  });

  testWidgets('closing stops before the remaining instants are opened',
      (tester) async {
    final service = _FakeService(photos: {
      'a': InstantPhoto(
          id: 'a', userId: 'bat', bytes: _png, createdAt: DateTime.now()),
      'b': InstantPhoto(
          id: 'b', userId: 'bat', bytes: _png, createdAt: DateTime.now()),
    });
    await tester.pumpWidget(_app(service, [
      InstantSender(userId: 'bat', username: 'bat', instants: [
        _preview('a', 'bat', 30),
        _preview('b', 'bat', 20),
      ]),
    ]));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('instant-from-bat')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Хаах'));
    await tester.pumpAndSettle();
    expect(service.opened, ['a'], reason: 'b stays unopened for later');
    // The reload after it still lists "a" here, as a failed one would: the
    // row leaves it out, and the next tap opens only "b".
    expect(find.text('2'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('instant-from-bat')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Хаах'));
    await tester.pumpAndSettle();
    expect(service.opened, ['a', 'b']);
    expect(find.byKey(const ValueKey('instant-from-bat')), findsNothing);
  });

  testWidgets('the first time it says who sees the photo, and where',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final service = _FakeService(mineNow: const MyInstants(friends: 7));
    await tester
        .pumpWidget(_app(service, const [], takePhoto: () async => _png));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('instant-mine')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('instant-camera')));
    await tester.pumpAndSettle();
    expect(find.textContaining('7 найзад'), findsOneWidget);
    expect(find.textContaining('дээд эгнээнээс'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('instant-intro-go')));
    await tester.pumpAndSettle();
    expect(find.textContaining('7 найз тань'), findsOneWidget);
    // The second time the camera opens at once.
    await tester.tap(find.text('Дахин авах'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('instant-intro-go')), findsNothing);
    expect(find.byKey(const ValueKey('instant-send')), findsOneWidget);
  });

  testWidgets('with no friends to receive it the camera is not opened',
      (tester) async {
    SharedPreferences.setMockInitialValues({'instant_intro_seen': true});
    var shots = 0;
    final service = _FakeService(mineNow: const MyInstants(friends: 0));
    await tester.pumpWidget(_app(service, const [], takePhoto: () async {
      shots++;
      return _png;
    }));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('instant-camera')));
    await tester.pumpAndSettle();
    expect(find.textContaining('хэнд ч очихгүй'), findsOneWidget);
    await tester.tap(find.text('Ойлголоо'));
    await tester.pumpAndSettle();
    expect(shots, 0);
  });

  testWidgets('my own photo stays in the row with how many have seen it',
      (tester) async {
    final at = DateTime.now().subtract(const Duration(minutes: 5));
    final service = _FakeService(
        photos: {
          'm1': InstantPhoto(id: 'm1', userId: 'me', bytes: _png, createdAt: at)
        },
        mineNow: MyInstants(
            friends: 7, sent: [(id: 'm1', createdAt: at, views: 3)]));
    await tester.pumpWidget(_app(service, const []));
    await tester.pumpAndSettle();
    expect(find.text('Таны зураг'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('instant-mine')));
    await tester.pumpAndSettle();
    expect(find.textContaining('3 хүн үзсэн'), findsOneWidget);
    await tester.tap(find.byTooltip('Хаах'));
    await tester.pumpAndSettle();
    expect(find.byType(InstantViewer), findsNothing);
  });

  test('rows from the server are parsed defensively', () {
    expect(MyInstants.fromJson(null), isNull);
    final mine = MyInstants.fromJson({
      'friends': 2,
      'sent': [
        {'id': 'a', 'created_at': '2026-12-16T10:00:00Z', 'views': 1},
        {'id': 'b', 'created_at': null},
        'nonsense',
      ]
    })!;
    expect((mine.friends, mine.sent.length, mine.sent.single.views), (2, 1, 1));
    expect(InstantPreview.fromRow({'id': 1}), isNull);
    final p = InstantPreview.fromRow({
      'id': 'x',
      'user_id': 'u',
      'username': '  ',
      'avatar_url': null,
      'created_at': '2026-12-09T10:00:00Z',
    })!;
    expect([p.id, p.userId, p.username], ['x', 'u', 'Найз']);
  });
}
