import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../../../core/utils/phone_app.dart';
import 'story_drafts.dart';

StoryDrafts openStoryDrafts() =>
    FileStoryDrafts(getApplicationSupportDirectory);

/// Each draft is a folder: story_drafts/<owner>/<id>/ with the media, the
/// state and the cover.
class FileStoryDrafts implements StoryDrafts {
  final Future<Directory> Function() root;
  FileStoryDrafts(this.root);

  @override
  bool get supported => isPhoneApp;

  Future<Directory> _owner(String owner) async =>
      Directory('${(await root()).path}/story_drafts/$owner');

  Future<Directory> _draft(String owner, String id) async =>
      Directory('${(await _owner(owner)).path}/$id');

  @override
  Future<List<StoryDraft>> all(String owner) async {
    final folder = await _owner(owner);
    if (!await folder.exists()) return const [];
    final drafts = <StoryDraft>[];
    await for (final entry in folder.list()) {
      if (entry is! Directory) continue;
      try {
        final file = File('${entry.path}/draft.json');
        final cover = File('${entry.path}/cover');
        drafts.add(StoryDraft(
            id: entry.uri.pathSegments.lastWhere((part) => part.isNotEmpty),
            savedAt: await file.lastModified(),
            state:
                jsonDecode(await file.readAsString()) as Map<String, dynamic>,
            cover: await cover.exists() ? await cover.readAsBytes() : null));
      } catch (_) {
        // Half written when the app was closed: it cannot be opened again.
        await entry.delete(recursive: true).catchError((_) => entry);
      }
    }
    return drafts..sort((a, b) => b.savedAt.compareTo(a.savedAt));
  }

  @override
  Future<Uint8List> media(String owner, String id) async =>
      File('${(await _draft(owner, id)).path}/media').readAsBytes();

  @override
  Future<void> save(String owner, String id,
      {required Uint8List media,
      required Map<String, dynamic> state,
      Uint8List? cover}) async {
    final folder = await _draft(owner, id);
    await folder.create(recursive: true);
    // The state comes last: without it the folder is not a draft yet.
    await File('${folder.path}/media').writeAsBytes(media, flush: true);
    if (cover != null) {
      await File('${folder.path}/cover').writeAsBytes(cover, flush: true);
    }
    await File('${folder.path}/draft.json')
        .writeAsString(jsonEncode(state), flush: true);
  }

  @override
  Future<void> delete(String owner, String id) async {
    final folder = await _draft(owner, id);
    if (await folder.exists()) await folder.delete(recursive: true);
  }

  @override
  Future<void> clear(String owner) async {
    final folder = await _owner(owner);
    if (await folder.exists()) await folder.delete(recursive: true);
  }

  @override
  Future<void> discardFile(String path) async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // Already gone.
    }
  }
}
