import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What was chosen or taken before the app was closed, and for what.
typedef LostMedia = ({
  String kind,
  Map<String, Object?> note,
  List<XFile> files,
});

/// While the phone's camera or picker is in front, Android may close the app
/// for its memory; on a phone with 3 GB it often does. The picture then waits
/// in the plugin, and the page that asked for it is gone. So whoever asks
/// writes down first what was open.
///
///     await LostPick.opens(me, 'chat:$id', {'text': words});
///     try {
///       picked = await picker();
///     } finally {
///       unawaited(LostPick.answered());
///     }
abstract final class LostPick {
  static const _key = 'picking_for';

  static bool get _happens =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// The camera or the picker opens for [kind] of the account [owner]. [note]
  /// is what has to be put back: only what JSON can hold.
  static Future<void> opens(
      String owner, String kind, Map<String, Object?> note) async {
    if (!_happens) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _key,
          jsonEncode({
            'owner': owner,
            'kind': kind,
            'at': DateTime.now().millisecondsSinceEpoch,
            'note': note,
          }));
    } catch (_) {
      // The picker opens all the same.
    }
  }

  /// It answered: nothing can get lost any more.
  static Future<void> answered() async {
    if (!_happens) return;
    try {
      await (await SharedPreferences.getInstance()).remove(_key);
    } catch (_) {}
  }

  /// What was lost before this start, once; null when nothing was, or when it
  /// was for another account or an earlier day.
  static Future<LostMedia?> take(String owner) async {
    if (!_happens) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final kept = prefs.getString(_key);
      await prefs.remove(_key);
      // Asked also without a note: an old picture must not turn up later in
      // somebody else's place.
      final lost = await ImagePicker().retrieveLostData();
      if (kept == null) return null;
      final asked = jsonDecode(kept) as Map<String, dynamic>;
      final age = DateTime.now().millisecondsSinceEpoch - (asked['at'] as int);
      if (asked['owner'] != owner || age > Duration.millisecondsPerDay) {
        return null;
      }
      return (
        kind: asked['kind'] as String,
        note: (asked['note'] as Map).cast<String, Object?>(),
        files: lost.files ?? const <XFile>[],
      );
    } catch (_) {
      return null;
    }
  }
}
