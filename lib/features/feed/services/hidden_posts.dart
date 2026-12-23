import 'package:shared_preferences/shared_preferences.dart';

/// Posts a person took out of the feed as not interesting.
/// shortcut: the newest 500, on this phone; a table when they must follow the
/// account to another one.
abstract final class HiddenPosts {
  static String _key(String userId) => 'hidden_posts.$userId';

  static Future<Set<String>> of(String userId) async =>
      ((await SharedPreferences.getInstance()).getStringList(_key(userId)) ??
              const [])
          .toSet();

  static Future<void> set(String userId, String postId,
      {required bool hidden}) async {
    final ids = (await of(userId)).toList()..remove(postId);
    if (hidden) ids.add(postId);
    await (await SharedPreferences.getInstance()).setStringList(
        _key(userId), ids.length > 500 ? ids.sublist(ids.length - 500) : ids);
  }
}
