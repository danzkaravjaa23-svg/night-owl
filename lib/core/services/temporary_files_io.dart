import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path_provider/path_provider.dart';

/// Deletes the pictures and videos that were seen, the copies of what was
/// picked, and the files of chats.
Future<void> emptyTemporaryFiles() async {
  // Not in a test: a computer has one temporary folder for everybody.
  final android = Platform.isAndroid;
  if (!android && !Platform.isIOS) return;
  try {
    await DefaultCacheManager().emptyCache(); // its list; the files go below
  } catch (_) {
    // A picture that is on the list but gone is simply fetched again.
  }
  for (final (folder, names) in [
    // Android's holds only copies. An iPhone keeps files of its own in there.
    (
      getTemporaryDirectory,
      android ? const [''] : const ['libCachedImageData', 'nightOwlVideos']
    ),
    // Where Dart writes, and the pickers of an iPhone. On Android the engine
    // keeps files of its own in there.
    (
      () async => Directory.systemTemp,
      android ? const ['night_owl_', 'nightowl_'] : const ['']
    ),
  ]) {
    try {
      await emptyFolder(await folder(), names);
    } catch (_) {
      // No such folder: nothing to forget.
    }
  }
}

/// Deletes what lies in [folder] now and begins with one of [names]. What is
/// picked while this runs stays: the next person may already be signing in.
@visibleForTesting
Future<void> emptyFolder(Directory folder, List<String> names) async {
  final found = <FileSystemEntity>[];
  await for (final entry in folder.list(followLinks: false)) {
    final name = entry.uri.pathSegments.lastWhere((part) => part.isNotEmpty);
    if (!names.any(name.startsWith)) continue;
    found.add(entry);
    if (entry is Directory) {
      found.addAll(await entry
          .list(recursive: true, followLinks: false)
          .handleError((Object _) {})
          .toList());
    }
  }
  // Backwards: what lies in a folder goes before the folder itself.
  for (final entry in found.reversed) {
    try {
      await entry.delete();
    } catch (_) {
      // Gone already, or a folder with something new in it.
    }
  }
}
