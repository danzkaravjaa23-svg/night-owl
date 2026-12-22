import 'dart:typed_data';

import 'story_drafts.dart';

StoryDrafts openStoryDrafts() => _NoDrafts();

/// The web keeps no drafts.
class _NoDrafts implements StoryDrafts {
  @override
  bool get supported => false;
  @override
  Future<List<StoryDraft>> all(String owner) async => const [];
  @override
  Future<Uint8List> media(String owner, String id) =>
      throw UnsupportedError('drafts');
  @override
  Future<void> save(String owner, String id,
          {required Uint8List media,
          required Map<String, dynamic> state,
          Uint8List? cover}) =>
      throw UnsupportedError('drafts');
  @override
  Future<void> delete(String owner, String id) async {}
  @override
  Future<void> clear(String owner) async {}
  @override
  Future<void> discardFile(String path) async {}
}
