import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feed/screens/hashtag_screen.dart';
import 'package:night_owl_ub/features/feed/services/hashtags.dart';
import 'package:night_owl_ub/features/feed/widgets/tag_suggestions.dart';
import 'package:night_owl_ub/features/feed/widgets/tagged_text.dart';
import 'package:night_owl_ub/features/profile/services/people_service.dart';
import 'package:night_owl_ub/features/profile/providers/follow_provider.dart';
import 'package:night_owl_ub/features/profile/widgets/follow_button.dart';
import 'package:night_owl_ub/features/profile/widgets/suggested_people.dart';

Map<String, dynamic> _person(String id, String name, [String? full]) =>
    {'id': id, 'username': name, 'full_name': full, 'avatar_url': null};

class _People extends PeopleService {
  _People();
  final asked = <String>[];
  List<SuggestedPerson> suggested = const [];

  @override
  Future<List<PersonRow>> following(String me, {int limit = 100}) async {
    asked.add('following');
    return [_person('f1', 'friend')];
  }

  @override
  Future<List<PersonRow>> search(String query, String me,
      {int limit = 30}) async {
    asked.add('search $query');
    return [_person('p2', 'my_navch'), _person('p1', 'navch', 'Навчаа')];
  }

  @override
  Future<String?> idOf(String username) async =>
      username == 'navch' ? 'p1' : null;

  @override
  Future<List<SuggestedPerson>> suggestions(String me,
          {int limit = 12}) async =>
      suggested;
}

class _Tags extends HashtagService {
  @override
  Future<List<TagCount>> popular({String prefix = '', int limit = 12}) async =>
      [
        for (final tag in [(tag: 'party', posts: 3), (tag: 'шөнө', posts: 1)])
          if (tag.tag.startsWith(prefix)) tag
      ];

  @override
  Future<({List<Map<String, dynamic>> posts, String? next})> posts(String tag,
          {String? before}) async =>
      (
        posts: tag == 'party'
            ? [
                {'id': 'post-1', 'media_url': null}
              ]
            : const <Map<String, dynamic>>[],
        next: null
      );
}

TextEditingValue _typed(String text, [int? at]) => TextEditingValue(
    text: text, selection: TextSelection.collapsed(offset: at ?? text.length));

void main() {
  late _People people;
  final opened = <String>[];

  Future<void> pump(WidgetTester tester, Widget home,
      {List<Override> overrides = const []}) async {
    opened.clear();
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => Scaffold(body: home)),
      for (final path in ['/tag/:id', '/creator/:id', '/post/:id'])
        GoRoute(
            path: path,
            builder: (_, state) {
              opened.add(Uri.decodeComponent(state.uri.path));
              return const Scaffold();
            }),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(overrides: [
      sessionUserIdProvider.overrideWithValue('me'),
      peopleServiceProvider.overrideWithValue(people),
      hashtagServiceProvider.overrideWithValue(_Tags()),
      ...overrides,
    ], child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
  }

  setUp(() => people = _People());

  group('reading tags', () {
    test('finds hashtags in any alphabet, once, and leaves e-mails alone', () {
      expect(hashtagsIn('Өнөөдөр #Шөнө #party, #PARTY! a#b me@mail.mn'),
          ['шөнө', 'party']);
      expect([
        for (final m in tagPattern.allMatches('@uyan.gaa. me@mail.mn (@navch)'))
          m[0]
      ], [
        '@uyan.gaa',
        '@navch'
      ]);
    });

    test('knows the tag at the cursor', () {
      expect(tagBeingTyped(_typed('hi #par')),
          (start: 3, mention: false, query: 'par'));
      expect(tagBeingTyped(_typed('@')), (start: 0, mention: true, query: ''));
      expect(tagBeingTyped(_typed('hi #par there')), isNull);
      expect(tagBeingTyped(_typed('me@mail')), isNull);
      expect(tagBeingTyped(const TextEditingValue(text: '#a')), isNull);
    });

    test('completes the tag and keeps what follows', () {
      final value = completeTag(_typed('hi @na tonight', 6), '@navch');
      expect(value.text, 'hi @navch tonight');
      expect(value.selection.baseOffset, 'hi @navch '.length);
    });

    test('counts the most used first', () {
      expect(countHashtags(['#b #a', '#a', 'none', '#a #a #c']),
          [(tag: 'a', posts: 3), (tag: 'b', posts: 1), (tag: 'c', posts: 1)]);
    });
  });

  group('finding people', () {
    test('a name is found in Latin and in Cyrillic', () {
      expect(nameSearchPatterns('Уянга'), contains('%uyanga%'));
      expect(nameSearchPatterns('bold'), contains('%б_лд%'));
      expect(nameSearchPatterns('my_name').first, r'%my\_name%');
    });

    test('signs alone ask for nobody', () {
      expect(nameSearchPatterns('%_*(),'), isEmpty);
      expect(nameSearchPatterns('  '), isEmpty);
    });

    test('names that sound alike share their consonants', () {
      expect(looseSearchPattern('uyanga'), isNull); // n, g: too little
      expect(looseSearchPattern('Навчаа'), '%n%v%c%h%');
      expect(looseSearchPattern('gantullga'), '%g%n%t%l%g%');
    });

    test('suggests followers first, then shared people, never a known one', () {
      final ranked = rankSuggestions(
          followers: ['a', 'known'],
          followedByMine: ['b', 'c', 'c', 'known', 'a'],
          others: ['d', 'me', 'b'],
          skip: {'me', 'known'});
      expect([for (final p in ranked) p.id], ['a', 'c', 'b', 'd']);
      expect(ranked.first.followsMe, isTrue);
      expect(ranked[1].shared, 2);
    });
  });

  testWidgets('a tapped hashtag opens its posts, a name its profile',
      (tester) async {
    Future<void> tapTag(String tag) async {
      final paragraph = tester.widget<RichText>(find.descendant(
          of: find.byType(TaggedText), matching: find.byType(RichText)));
      paragraph.text.visitChildren((span) {
        if (span is TextSpan && span.text == tag) {
          (span.recognizer! as TapGestureRecognizer).onTap!();
          return false;
        }
        return true;
      });
      await tester.pumpAndSettle();
    }

    const text = TaggedText('With @navch and @nobody at #шөнө',
        style: TextStyle(fontSize: 14));
    await pump(tester, text);
    await tapTag('#шөнө');
    expect(opened.last, '/tag/шөнө');
    await pump(tester, text);
    await tapTag('@navch');
    expect(opened.last, '/creator/p1');
    await pump(tester, text);
    await tapTag('@nobody');
    expect(opened, isEmpty);
    expect(find.text('@nobody нэртэй хүн олдсонгүй.'), findsOneWidget);
  });

  testWidgets('a field for one name offers people without an @ too',
      (tester) async {
    final text = TextEditingController();
    addTearDown(text.dispose);
    await pump(
        tester,
        Column(children: [
          TextField(controller: text),
          TagSuggestions(controller: text, nameOnly: true),
        ]));
    Future<void> type(String value) async {
      await tester.enterText(find.byType(TextField), value);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
    }

    await type('@');
    expect(people.asked, ['following']);
    expect(find.text('@friend'), findsOneWidget);
    await type('nav');
    expect(people.asked.last, 'search nav');
    await tester.tap(find.byKey(const ValueKey('tag-suggestion-@navch')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(text.text, '@navch');
    expect(people.asked, hasLength(2)); // chosen: nothing is asked again
    expect(find.byKey(const ValueKey('tag-suggestions')), findsNothing);
  });

  testWidgets('typing offers people and hashtags, and a tap writes them',
      (tester) async {
    final text = TextEditingController();
    addTearDown(text.dispose);
    await pump(
        tester,
        Column(children: [
          TextField(controller: text),
          TagSuggestions(controller: text, maxLength: 40),
        ]));
    Future<void> type(String value) async {
      await tester.enterText(find.byType(TextField), value);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
    }

    expect(find.byKey(const ValueKey('tag-suggestions')), findsNothing);
    await type('with @');
    expect(people.asked, ['following']);
    expect(find.text('@friend'), findsOneWidget);
    await type('with @nav');
    expect(people.asked.last, 'search nav');
    // The name that starts with the letters comes before the one that has them.
    expect(tester.getTopLeft(find.text('@navch')).dx,
        lessThan(tester.getTopLeft(find.text('@my_navch')).dx));
    await tester.tap(find.byKey(const ValueKey('tag-suggestion-@navch')));
    await tester.pumpAndSettle();
    expect(text.text, 'with @navch ');
    expect(find.byKey(const ValueKey('tag-suggestions')), findsNothing);
    await type('with @navch #pa');
    expect(find.text('#party'), findsOneWidget);
    expect(find.text('3 пост'), findsOneWidget);
    await tester.tap(find.text('#party'));
    await tester.pumpAndSettle();
    expect(text.text, 'with @navch #party ');
  });

  testWidgets('a hashtag page shows its posts, or says there are none',
      (tester) async {
    await pump(tester, const HashtagScreen(tag: 'party'));
    expect(find.text('#party'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tag-post-post-1')));
    await tester.pumpAndSettle();
    expect(opened.last, '/post/post-1');
    await pump(tester, const HashtagScreen(tag: 'empty'));
    expect(find.text('Пост алга байна'), findsOneWidget);
  });

  group('suggested people', () {
    final follows = <String>[];
    Future<void> show(WidgetTester tester, String answer) {
      follows.clear();
      return pump(tester, const SingleChildScrollView(child: SuggestedPeople()),
          overrides: [
            followActionProvider.overrideWithValue((id, follow) async {
              follows.add('$id $follow');
              return follow ? answer : 'none';
            }),
            currentProfileProvider.overrideWith((_) async => null),
          ]);
    }

    testWidgets('nobody to suggest takes no room', (tester) async {
      await show(tester, 'following');
      expect(find.text('Танд санал болгох хүмүүс'), findsNothing);
    });

    testWidgets('follow, open and take away', (tester) async {
      people.suggested = [
        SuggestedPerson(_person('s1', 'one'), followsMe: true),
        SuggestedPerson(_person('s2', 'two'), shared: 2),
      ];
      await show(tester, 'requested');
      expect(find.text('Танд санал болгох хүмүүс'), findsOneWidget);
      expect(find.text('Таныг дагадаг'), findsOneWidget);
      expect(find.text('2 нийтлэг'), findsOneWidget);
      await tester.tap(find.text('Буцааж дагах'));
      await tester.pumpAndSettle();
      expect(follows, ['s1 true']);
      expect(find.text('Хүсэлттэй'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Санал болгохоос хасах').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('suggested-s2')), findsNothing);
      await tester.tap(find.text('one'));
      await tester.pumpAndSettle();
      expect(opened.last, '/creator/s1');
      expect(tester.takeException(), isNull);
    });

    testWidgets('folded and opened again, a card knows what was tapped',
        (tester) async {
      people.suggested = [SuggestedPerson(_person('s1', 'one'), shared: 2)];
      await pump(tester, const SuggestedPeople(foldable: true), overrides: [
        followActionProvider.overrideWithValue((id, follow) async => 'following'),
        currentProfileProvider.overrideWith((_) async => null),
      ]);
      await tester.tap(find.text('Дагах'));
      await tester.pumpAndSettle();
      final title = find.byKey(const ValueKey('suggested-people-title'));
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(find.text('Дагасан'), findsNothing);
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(find.text('Дагасан'), findsOneWidget);
    });

    testWidgets('a card hears of a follow on the page it opened',
        (tester) async {
      people.suggested = [SuggestedPerson(_person('s1', 'one'), shared: 2)];
      final states = <String, String>{};
      await pump(tester, const SuggestedPeople(), overrides: [
        followStatesProvider.overrideWith((_) async => {...states}),
      ]);
      expect(find.text('Дагах'), findsOneWidget);
      states['s1'] = 'following';
      ProviderScope.containerOf(tester.element(find.byType(SuggestedPeople)))
          .invalidate(followStatesProvider);
      await tester.pumpAndSettle();
      expect(find.text('Дагасан'), findsOneWidget);
    });
  });
}
