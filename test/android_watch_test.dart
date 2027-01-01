// What people watch on a phone: the copies of videos that are kept on it.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:night_owl_ub/core/widgets/video_view_files.dart';

/// A server at the end of a line: each answer announces 1000 bytes, and what
/// is added to [bodies] has come.
class _Line extends http.BaseClient {
  final asked = <String>[];
  final bodies = <StreamController<List<int>>>[];
  int status = 200;

  /// Comes with the answer itself.
  int atOnce = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    asked.add(request.url.pathSegments.last);
    final body = StreamController<List<int>>();
    if (atOnce > 0) body.add(List.filled(atOnce, 7));
    bodies.add(body);
    // As the phone's own client does with a request that is given up.
    unawaited((request as http.Abortable).abortTrigger!.then((_) {
      if (body.isClosed) return;
      body
        ..addError(http.RequestAbortedException())
        ..close();
    }));
    return http.StreamedResponse(body.stream, status, contentLength: 1000);
  }

  void deliver(int which, int bytes) => bodies[which]
    ..add(List.filled(bytes, 7))
    ..close();
}

void main() {
  late Directory phone;
  late _Line line;
  setUp(() async {
    phone = await Directory.systemTemp.createTemp('night_owl_watch');
    line = _Line();
  });
  tearDown(() async {
    try {
      await phone.delete(recursive: true);
    } catch (_) {}
  });

  /// [patience] in milliseconds: how long somebody waits for a whole video.
  VideoFiles files(int patience) => VideoFiles(
      temporary: () async => phone,
      line: line,
      look: Duration(milliseconds: patience ~/ 2),
      wait: Duration(milliseconds: patience));
  Future<String?> ask(VideoFiles files, String name, {bool download = true}) =>
      files.copy('https://media.test/$name', 'posts/me/$name',
          download: download);

  List<String> kept() {
    final folder = Directory('${phone.path}/nightOwlVideos');
    if (!folder.existsSync()) return const [];
    return [for (final file in folder.listSync()) file.uri.pathSegments.last]
      ..sort();
  }

  /// Files take a moment on any computer.
  Future<void> until(bool Function() what) async {
    for (var i = 0; i < 2000 && !what(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  test('on a quick line a video is fetched once, for two players at once',
      () async {
    final store = files(20000);
    final first = ask(store, 'a.mp4'), second = ask(store, 'a.mp4');
    await until(() => line.bodies.isNotEmpty);
    line.deliver(0, 1000);
    final path = await first;
    expect(await second, path);
    expect(File(path!).lengthSync(), 1000);
    expect(kept(), ['posts_me_a.mp4']);
    expect(await ask(store, 'a.mp4'), path);
    expect(await ask(store, 'a.mp4', download: false), path);
    expect(await ask(store, 'b.mp4', download: false), isNull);
    expect(line.asked, ['a.mp4'], reason: 'a still picture fetches nothing');
  });

  test('on a slow line it is given up soon, and nothing of it stays',
      () async {
    line.atOnce = 10;
    expect(await ask(files(10), 'a.mp4'), isNull);
    await until(() => line.bodies.single.isClosed && kept().isEmpty);
    expect(line.bodies.single.isClosed, isTrue,
        reason: 'the video that is streamed needs the line');
    expect(kept(), isEmpty);
  });

  test('half a file is not taken for a video, nor is an error', () async {
    final store = files(20000);
    final half = ask(store, 'a.mp4');
    await until(() => line.bodies.isNotEmpty);
    line.deliver(0, 999);
    expect(await half, isNull);
    line.status = 404;
    expect(await ask(store, 'b.mp4'), isNull);
    expect(kept(), isEmpty);
  });

  test('what was seen through is fetched without haste, one after the other',
      () async {
    final store = files(10)
      ..keep('https://media.test/a.mp4', 'posts/me/a.mp4')
      ..keep('https://media.test/b.mp4', 'posts/me/b.mp4');
    await until(() => line.bodies.isNotEmpty);
    // Opened again meanwhile, it is streamed at once and not fetched twice.
    expect(await ask(store, 'a.mp4'), isNull);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(line.asked, ['a.mp4']);
    line.deliver(0, 1000);
    await until(() => line.bodies.length == 2);
    line.deliver(1, 1000);
    await until(() => kept().contains('posts_me_b.mp4'));
    expect(kept(), ['posts_me_a.mp4', 'posts_me_b.mp4']);
    expect(line.asked, ['a.mp4', 'b.mp4']);
  });

  test('old files go, then what was longest unused beyond the limit', () async {
    final now = DateTime.now();
    Future<void> put(String name, Duration age) async {
      final file = File('${phone.path}/$name');
      await file.writeAsBytes(List.filled(100, 7));
      await file.setLastModified(now.subtract(age));
    }

    await put('today.mp4', const Duration(minutes: 1));
    await put('yesterday.mp4', const Duration(days: 1));
    await put('last week.mp4', const Duration(days: 7));
    await put('last month.mp4', const Duration(days: 30));
    await put('half.mp4.0.part', const Duration(hours: 2));
    await VideoFiles.thin(phone, unused: const Duration(days: 14), bytes: 350);
    expect(
        [for (final file in phone.listSync()) file.uri.pathSegments.last]
          ..sort(),
        ['today.mp4', 'yesterday.mp4']);
    // Without the folder there is nothing to do, and nothing breaks.
    await VideoFiles.thin(Directory('${phone.path}/none'),
        unused: const Duration(days: 14), bytes: 350);
  });
}
