import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/models/story.dart';
import 'package:night_owl_ub/models/user_profile.dart';

void main() {
  Story story(String id, Duration left) => Story.fromJson({
        'id': id,
        'user_id': 'someone',
        'media_url': 'https://example.test/$id.jpg',
        'created_at': DateTime.now()
            .add(left - const Duration(hours: 24))
            .toUtc()
            .toIso8601String(),
        'expires_at': DateTime.now().add(left).toUtc().toIso8601String(),
      });
  StoryRing ring(String user, List<Story> stories) => StoryRing(
      userId: user,
      author: UserProfile(id: user, username: user),
      stories: stories,
      hasUnseenStories: false,
      seenIds: const {'b', 'c'});

  test('stories whose day is over leave the row, the others stay', () {
    const over = Duration(minutes: -1), still = Duration(hours: 2);
    final rings = unexpiredRings([
      ring('gone', [story('a', over)]),
      ring('half', [story('b', over), story('c', still), story('e', still)]),
      ring('whole', [story('d', still)]),
    ]);
    expect(rings.map((r) => r.userId), ['half', 'whole']);
    expect(rings.first.stories.map((s) => s.id), ['c', 'e']);
    expect(rings.first.hasUnseenStories, isFalse);
    // The first one not seen, by where it stands now.
    expect(rings.first.firstNew, 1);
  });
}
