/// What a screen showed the last time it was open, kept in memory only.
/// Opening the screen again shows that at once while the fresh copy loads,
/// instead of a loading page on every visit (chat, a person's profile, a
/// post, notifications).
///
/// Keys carry the signed-in account's id, the least recently used entries
/// are dropped past [capacity], and everything is emptied on sign-out
/// ([clearAll]). Nothing is written to disk.
class ScreenCache<T> {
  static final _all = <ScreenCache<Object?>>[];

  final int capacity;
  final _entries = <String, T>{};

  ScreenCache({this.capacity = 30}) {
    _all.add(this);
  }

  /// The key of [id] as seen by account [me]; null when signed out.
  ///
  /// [version] is the app's social version (it changes on a follow, a block
  /// or a privacy change): what was seen before such a change is never
  /// shown again from memory, because it may no longer be visible.
  static String? key(String? me, String id, [int version = 0]) =>
      me == null ? null : '$me|$version|$id';

  T? get(String? key) {
    if (key == null || !_entries.containsKey(key)) return null;
    final value = _entries.remove(key) as T;
    _entries[key] = value; // most recently used last
    return value;
  }

  void put(String? key, T value) {
    if (key == null) return;
    _entries.remove(key);
    _entries[key] = value;
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first);
    }
  }

  void remove(String? key) => _entries.remove(key);

  void clear() => _entries.clear();

  int get length => _entries.length;

  /// Empties every cache (an account signed out).
  static void clearAll() {
    for (final cache in _all) {
      cache.clear();
    }
  }
}
