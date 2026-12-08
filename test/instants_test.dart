import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/features/instants/instants_row.dart';
import 'package:night_owl_ub/features/instants/instants_service.dart';

// 1x1 transparent PNG.
final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');

class _FakeService implements InstantsService {
  final sent = <Uint8List>[];
  final opened = <String>[];
  final Map<String, InstantPhoto?> photos;
  Object? sendError;
  _FakeService({this.photos = const {}});

  @override
  Future<void> send(Uint8List bytes, {String mime = 'image/jpeg'}) async {
    if (sendError != null) throw sendError!;
    sent.add(bytes);
  }

  @override
  Future<InstantPhoto?> open(String id) async {
    opened.add(id);
    return photos[id];
  }

  @override
  Future<List<InstantSender>> inbox() async => const [];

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
      ],
      child: MaterialApp(
        home: Scaffold(
            body: InstantsRow(takePhoto: takePhoto, pickPhoto: pickPhoto)),
      ),
    );

void main() {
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
    await tester
        .pumpWidget(_app(service, const [], takePhoto: () async => _png));
    await tester.tap(find.byKey(const ValueKey('instant-camera')));
    await tester.pumpAndSettle();
    expect(find.text('Илгээх'), findsOneWidget);
    await tester.tap(find.text('Дахин авах'));
    await tester.pumpAndSettle();
    expect(service.sent, isEmpty, reason: 'retake sends nothing');

    await tester.tap(find.byKey(const ValueKey('instant-camera')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('instant-send')));
    await tester.pumpAndSettle();
    expect(service.sent, hasLength(1));
    expect(find.textContaining('Яг Одоо илгээгдлээ'), findsOneWidget);
  });

  testWidgets('a send error is explained', (tester) async {
    final service = _FakeService()
      ..sendError =
          const InstantSendException('Өнөөдөр хэт олон Яг Одоо илгээлээ.');
    await tester
        .pumpWidget(_app(service, const [], takePhoto: () async => _png));
    await tester.tap(find.byKey(const ValueKey('instant-camera')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('instant-send')));
    await tester.pumpAndSettle();
    expect(find.text('Өнөөдөр хэт олон Яг Одоо илгээлээ.'), findsOneWidget);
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
  });

  test('rows from the server are parsed defensively', () {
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
