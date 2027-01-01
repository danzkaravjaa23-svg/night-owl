import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// The videos of our Storage that are kept on the phone, one file each, named
/// after the object: one watched again or scrolled back to costs no data,
/// whatever its signed address is by then.
///
/// flutter_cache_manager did this before. It looks for the files it wants to
/// delete in the wrong folder, so it never deleted one.
class VideoFiles {
  final Future<Directory> Function() _temporary;
  final http.Client _line;
  final Duration _look, _wait;

  VideoFiles(
      {Future<Directory> Function() temporary = getTemporaryDirectory,
      http.Client? line,
      Duration look = const Duration(milliseconds: 700),
      Duration wait = const Duration(milliseconds: 2500)})
      : _temporary = temporary,
        _line = line ?? http.Client(),
        _look = look,
        _wait = wait;

  /// What is fetched for somebody who waits, by key: two players that show the
  /// same video share it.
  final _running = <String, Future<String?>>{};

  /// What [keep] fetches now, and the end of its queue.
  String? _later;
  Future<void> _queue = Future.value();

  int _parts = 0;
  bool _swept = false;

  Future<File> _file(String key) async => File(
      '${(await _temporary()).path}/nightOwlVideos/${key.replaceAll('/', '_')}');

  /// The copy of the video [key], or null when it is to be streamed.
  ///
  /// With [download] one that is not there yet is fetched, but only on a line
  /// that brings all of it within [_wait]; that shows after [_look]. So a quick
  /// line loads a video once, and on a slow one it starts at once and does not
  /// share the line with its own copy.
  Future<String?> copy(String url, String key, {required bool download}) async {
    final file = await _file(key);
    final kept = await file.exists();
    // What was watched last is deleted last.
    if (kept) await _quietly(file.setLastModified(DateTime.now()));
    if (!_swept) {
      _swept = true;
      unawaited(_sweep(file.parent.parent.path));
    }
    if (kept) return file.path;
    if (!download || key == _later) return null;
    return _running[key] ??= _fetch(url, file).whenComplete(() {
      // In braces: a future that is handed back here waits for itself.
      _running.remove(key);
    });
  }

  /// Fetches the copy of a video that was streamed and watched to its end, for
  /// the next time. One after the other: what is watched now needs the line.
  void keep(String url, String key) => _queue = _queue.then((_) async {
        try {
          final file = await _file(key);
          await _running[key];
          if (await file.exists()) return;
          _later = key;
          await _fetch(url, file, later: true);
        } catch (_) {
          // No folder to keep it in (tests).
        } finally {
          _later = null;
        }
      });

  /// The path of the whole file, or null. For somebody who waits (not [later])
  /// it is given up as soon as it turns out to come too slowly.
  Future<String?> _fetch(String url, File file, {bool later = false}) {
    final stop = Completer<void>();
    final since = Stopwatch();
    var got = 0, size = 0;
    void giveUp() {
      if (!stop.isCompleted) stop.complete();
    }

    final timers = [
      if (!later)
        Timer(_look, () {
          // At the pace since the answer began, will the rest be in time?
          final rest = got *
              (_wait - _look).inMicroseconds /
              math.max(1, since.elapsedMicroseconds);
          if (got == 0 || got + rest < size) giveUp();
        }),
      // A large old upload on a slow line takes minutes.
      Timer(later ? const Duration(minutes: 6) : _wait, giveUp),
    ];

    Future<String?> load() async {
      // It gets its name when it is whole: half a file is never taken for one.
      final part = File('${file.path}.${_parts++}.part');
      try {
        final answer = await _line.send(http.AbortableRequest(
            'GET', Uri.parse(url),
            abortTrigger: stop.future));
        since.start();
        size = answer.contentLength ?? 0;
        if (answer.statusCode != 200 || size == 0) {
          await answer.stream.listen(null).cancel(); // frees the connection
          return null;
        }
        await part.parent.create(recursive: true);
        final out = await part.open(mode: FileMode.write);
        try {
          await for (final bytes in answer.stream) {
            await out.writeFrom(bytes);
            got += bytes.length;
          }
          await out.flush();
        } finally {
          await out.close();
        }
        if (got != size) return null;
        await part.rename(file.path);
        return file.path;
      } catch (_) {
        return null; // Given up, offline, or no room on the phone.
      } finally {
        for (final timer in timers) {
          timer.cancel();
        }
        await _quietly(part.delete());
      }
    }

    // Given up means at once, also while the phone still tries to connect.
    return Future.any([load(), stop.future.then((_) => null)]);
  }

  /// Once per start. The second folder holds the pictures of
  /// cached_network_image, which are never deleted either.
  static Future<void> _sweep(String temporary) async {
    await thin(Directory('$temporary/nightOwlVideos'),
        unused: const Duration(days: 14), bytes: 400 << 20);
    await thin(Directory('$temporary/libCachedImageData'),
        unused: const Duration(days: 30), bytes: 250 << 20);
  }

  /// Deletes what was not used for so long, then what was longest unused beyond
  /// so many bytes, and what an app that was closed has left half written.
  @visibleForTesting
  static Future<void> thin(Directory folder,
      {required Duration unused, required int bytes}) async {
    try {
      final files = <(File, FileStat)>[];
      await for (final entry in folder.list()) {
        if (entry is File) files.add((entry, await entry.stat()));
      }
      files.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
      final now = DateTime.now();
      var sum = 0;
      for (final (file, stat) in files) {
        sum += stat.size;
        final age = now.difference(stat.modified);
        if (sum > bytes ||
            age > unused ||
            file.path.endsWith('.part') && age > const Duration(hours: 1)) {
          await _quietly(file.delete());
        }
      }
    } catch (_) {
      // No such folder yet.
    }
  }

  static Future<void> _quietly(Future<Object?> work) async {
    try {
      await work;
    } catch (_) {}
  }
}
