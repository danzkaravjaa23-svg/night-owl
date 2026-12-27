import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/features/feed/services/reel_taste.dart';
import 'package:shared_preferences/shared_preferences.dart';

final now = DateTime.utc(2026, 12, 27, 22);

Map<String, dynamic> reel(String id, String author,
        {int likes = 0,
        int comments = 0,
        int days = 1,
        String? place,
        List<String>? interests}) =>
    {
      'id': id,
      'user_id': author,
      'likes_count': likes,
      'comments_count': comments,
      'created_at': now.subtract(Duration(days: days)).toIso8601String(),
      'venue_ref': place,
      'profiles': {'username': author, 'interests': interests},
    };

List<String> order(List<Map<String, dynamic>> reels,
        {ReelTaste taste = const ReelTaste(),
        Map<String, ReelWatch> watched = const {}}) =>
    [
      for (final r in rankReels(reels,
          me: 'me', taste: taste, watched: watched, now: now))
        r['id'] as String
    ];

ReelWatch watch(String author, ReelMark mark, {int hoursAgo = 1}) =>
    (author: author, mark: mark, at: now.subtract(Duration(hours: hoursAgo)));

void main() {
  test('for somebody new: what others like, and what is new', () {
    expect(
        order([
          reel('quiet', 'a'),
          reel('liked', 'b', likes: 9, comments: 2),
          reel('old', 'c', days: 60),
        ]),
        ['liked', 'quiet', 'old']);
  });

  test('my likes, follows, places and interests move a video up', () {
    for (final taste in const [
      ReelTaste(authors: {'b': 3}),
      ReelTaste(following: {'b'}),
      ReelTaste(places: {'club': 4}),
      ReelTaste(interests: {'techno'}),
    ]) {
      expect(
          order([
            reel('other', 'a'),
            reel('mine', 'b', place: 'club', interests: ['techno', 'jazz']),
          ], taste: taste),
          ['mine', 'other']);
    }
  });

  test('watching through counts for an author, leaving at once against', () {
    final reels = [reel('left', 'a'), reel('plain', 'b'), reel('kept', 'c')];
    expect(
        order(reels, watched: {
          'before-1': watch('a', ReelMark.skipped),
          'before-2': watch('c', ReelMark.through),
        }),
        ['kept', 'plain', 'left']);
    expect(order(reels, watched: {'before': watch('c', ReelMark.refused)}).last,
        'kept');
  });

  test('watched ones come after new ones, the longest ago first', () {
    expect(
        order([
          reel('today', 'a', likes: 50),
          reel('yesterday', 'b'),
          reel('new', 'c', days: 40),
        ], watched: {
          'today': watch('a', ReelMark.through),
          'yesterday': watch('b', ReelMark.through, hoursAgo: 26),
        }),
        ['new', 'yesterday', 'today']);
  });

  test('two of one person are kept apart while there is another', () {
    expect(
        order([
          reel('a1', 'a', likes: 9),
          reel('a2', 'a', likes: 8),
          reel('a3', 'a', likes: 7),
          reel('b1', 'b'),
        ]),
        ['a1', 'b1', 'a2', 'a3']);
  });

  test('my own is last unless it was just posted; muted people are not shown',
      () {
    final reels = [
      reel('mine', 'me', likes: 99),
      reel('muted', 'm', likes: 99),
      reel('other', 'a'),
    ];
    const taste = ReelTaste(muted: {'m'});
    expect(order(reels, taste: taste), ['other', 'mine']);
    expect(order([reel('posted', 'me', days: 0), ...reels], taste: taste),
        ['posted', 'other', 'mine']);
  });

  test('the server row becomes a taste; a post out of sight is left out', () {
    final taste = ReelTaste.fromJson({
      'interests': ['techno'],
      'likes': [
        {
          'posts': {'user_id': 'a', 'venue_ref': 'club'}
        },
        {'posts': null},
      ],
      'comments': [
        {
          'posts': {'user_id': 'a', 'venue_ref': null}
        }
      ],
      'saved_posts': [
        {
          'posts': {'user_id': 'b', 'venue_ref': 'club'}
        }
      ],
      'follows': [
        {'following_id': 'c'}
      ],
      'user_mutes': [
        {'muted_id': 'd', 'mute_posts': true},
        {'muted_id': 'e', 'mute_posts': false},
      ],
    });
    expect(taste.authors, {'a': 3, 'b': 2});
    expect(taste.places, {'club': 3});
    expect(taste.following, {'c'});
    expect(taste.muted, {'d'});
    expect(taste.interests, {'techno'});
    expect(ReelTaste.fromJson({}).authors, isEmpty);
  });

  test('the history keeps the strongest mark, the newest 300 and one account',
      () async {
    SharedPreferences.setMockInitialValues({});
    await Future.wait([
      ReelHistory.add('me', 'one', 'a', ReelMark.through),
      ReelHistory.add('me', 'two', 'b', ReelMark.skipped),
    ]);
    await ReelHistory.add('me', 'one', 'a', ReelMark.skipped);
    var all = await ReelHistory.of('me');
    expect(all['one']!.mark, ReelMark.through);
    expect(all['two']!.author, 'b');
    expect(await ReelHistory.of('other'), isEmpty);

    for (var i = 0; i < 300; i++) {
      await ReelHistory.add('me', 'n$i', 'a', ReelMark.part);
    }
    all = await ReelHistory.of('me');
    expect(all, hasLength(300));
    expect(all.containsKey('two'), isFalse);
    expect(all.containsKey('n299'), isTrue);
  });
}
