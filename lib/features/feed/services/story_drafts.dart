import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'story_drafts_stub.dart' if (dart.library.io) 'story_drafts_io.dart';

/// An unpublished story kept on this phone.
class StoryDraft {
  final String id;
  final DateTime savedAt;

  /// What the editor had on it (CreateStoryScreen writes and reads it).
  final Map<String, dynamic> state;

  /// A small picture of it; null when none could be made.
  final Uint8List? cover;
  const StoryDraft(
      {required this.id,
      required this.savedAt,
      required this.state,
      this.cover});
}

/// Drafts of stories. They stay on the phone, apart for every account, and
/// never reach the server. Not on the web.
abstract class StoryDrafts {
  /// A video may be 50 MB, so only so many are kept.
  static const most = 20;

  bool get supported;

  /// The newest first.
  Future<List<StoryDraft>> all(String owner);
  Future<Uint8List> media(String owner, String id);

  /// Keeps a draft in the place of the one with the same [id].
  Future<void> save(String owner, String id,
      {required Uint8List media,
      required Map<String, dynamic> state,
      Uint8List? cover});
  Future<void> delete(String owner, String id);

  /// Everything of [owner], once their account is gone.
  Future<void> clear(String owner);

  /// Deletes a photo or video the camera left behind once it was read.
  Future<void> discardFile(String path);
}

/// Replaced in tests.
final storyDraftsProvider = Provider<StoryDrafts>((_) => openStoryDrafts());
