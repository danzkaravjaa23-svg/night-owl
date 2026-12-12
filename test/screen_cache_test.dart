import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/services/screen_cache.dart';

void main() {
  test('keys belong to one account and one social state', () {
    expect(ScreenCache.key(null, 'post'), isNull, reason: 'signed out');
    expect(
        ScreenCache.key('me', 'post'), isNot(ScreenCache.key('you', 'post')));
    // A follow, block or privacy change makes older entries unreachable.
    expect(ScreenCache.key('me', 'post', 1),
        isNot(ScreenCache.key('me', 'post', 2)));
  });

  test('the least recently used entry is dropped past the capacity', () {
    final cache = ScreenCache<int>(capacity: 2);
    cache.put('a', 1);
    cache.put('b', 2);
    expect(cache.get('a'), 1); // now the most recent
    cache.put('c', 3);
    expect(cache.get('b'), isNull);
    expect(cache.get('a'), 1);
    expect(cache.get('c'), 3);
    expect(cache.length, 2);
  });

  test('a signed-out key stores nothing; sign-out empties every cache', () {
    final posts = ScreenCache<String>();
    final chats = ScreenCache<String>();
    posts.put(null, 'x');
    expect(posts.length, 0);
    posts.put('me|0|p', 'post');
    chats.put('me|0|c', 'chat');
    ScreenCache.clearAll();
    expect(posts.get('me|0|p'), isNull);
    expect(chats.get('me|0|c'), isNull);
  });
}
