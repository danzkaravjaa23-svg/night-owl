import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/discovery/services/discovery_service.dart';
import 'package:night_owl_ub/features/dm/widgets/message_text.dart';
import 'package:night_owl_ub/features/dm/widgets/shared_card.dart';
import 'package:night_owl_ub/features/profile/providers/follow_provider.dart';
import 'package:night_owl_ub/features/profile/utils/app_links.dart';
import 'package:night_owl_ub/features/profile/widgets/follow_button.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);
  const id = '11111111-2222-4333-8444-555555555555';

  test('a message is read as what it shares', () {
    expect(sharedIn(postChatMessage(id)), (kind: 'post', id: id));
    expect(sharedIn(profileChatMessage(id)), (kind: 'creator', id: id));
    expect(sharedIn(placeChatMessage('osm:node:1')),
        (kind: 'place', id: 'osm:node:1'));
    expect(sharedIn('see https://example.com/#/post/$id'), isNull);
    expect(sharedIn('${postLink(id)} ${postLink(id)}'), isNull);
    expect(sharedIn('hello'), isNull);

    expect(onlyShares(postChatMessage(id)), isTrue);
    expect(onlyShares(postLink(id)), isTrue);
    expect(onlyShares('look at ${postLink(id)}'), isFalse);
    expect(onlyShares('hello'), isFalse);
  });

  test('lists and quotes say what was shared, without the link', () {
    expect(shownBody(postChatMessage(id)), 'Пост хуваалцлаа');
    expect(shownBody(placeChatMessage('osm:node:1')), 'Газар хуваалцлаа');
  });

  Future<void> show(
      WidgetTester tester, String body, Future<JsonRow?> Function() row) async {
    await tester.pumpWidget(ProviderScope(
        overrides: [sharedRowProvider.overrideWith((ref, shared) => row())],
        child: MaterialApp(
            home: Scaffold(
                body: Center(
                    child: withSharedCard(body,
                        bubble: MessageText(body, isMe: false),
                        maxWidth: 300,
                        isMe: false))))));
    await tester.pump();
    await tester.pump();
  }

  testWidgets('a post shows who made it and its words, not the link',
      (tester) async {
    await show(
        tester,
        postChatMessage(id),
        () async => {
              'id': id,
              'caption': 'Tonight',
              'media_url': null,
              'media_type': 'image',
              'profiles': {'username': 'yumi_24', 'full_name': 'Yumi'}
            });
    expect(find.text('yumi_24'), findsOneWidget);
    expect(find.text('Tonight'), findsOneWidget);
    expect(find.textContaining('http', findRichText: true), findsNothing);
    expect(find.bySemanticsLabel('Хуваалцсан пост, yumi_24, Tonight'),
        findsOneWidget);
  });

  testWidgets('a place shows its name; typed words stay above the card',
      (tester) async {
    await show(tester, 'Эндээс ${placeLink('osm:node:1')}',
        () async => {'name': 'Sugar Lounge', 'address': 'Нарны зам'});
    expect(find.text('Sugar Lounge'), findsOneWidget);
    expect(find.text('Нарны зам'), findsOneWidget);
    expect(find.textContaining('Эндээс', findRichText: true), findsOneWidget);
  });

  testWidgets('gone says so; a failed load leaves the link to tap',
      (tester) async {
    await show(tester, postChatMessage(id), () async => null);
    expect(find.textContaining('танд харагдахгүй'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await show(
        tester, postChatMessage(id), () async => throw StateError('offline'));
    expect(
        find.textContaining('/#/post/$id', findRichText: true), findsOneWidget);
  });

  testWidgets('follow: offered only for people I do not follow',
      (tester) async {
    final asked = <(String, bool)>[];
    Widget page(String person) => ProviderScope(
            overrides: [
              sessionUserIdProvider.overrideWith((_) => 'me'),
              currentProfileProvider.overrideWith((_) async => null),
              followStatesProvider.overrideWith(
                  (_) async => {'friend': 'following', 'asked': 'requested'}),
              followActionProvider.overrideWithValue((id, follow) async {
                asked.add((id, follow));
                return follow ? 'following' : 'none';
              }),
            ],
            child: MaterialApp(
                home: Scaffold(body: FollowButton(person, key: Key(person)))));
    for (final person in ['me', 'friend', 'asked']) {
      await tester.pumpWidget(page(person));
      await tester.pump();
      expect(find.text('Дагах'), findsNothing, reason: person);
    }
    await tester.pumpWidget(page('new'));
    await tester.pump();
    await tester.tap(find.text('Дагах'));
    await tester.pump();
    await tester.pump();
    expect(asked, [('new', true)]);
    await tester.tap(find.text('Дагасан'));
    await tester.pump();
    await tester.pump();
    expect(asked.last, ('new', false));
    expect(find.text('Дагах'), findsOneWidget);
  });
}
