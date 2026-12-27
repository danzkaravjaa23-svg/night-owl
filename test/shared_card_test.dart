import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/discovery/services/discovery_service.dart';
import 'package:night_owl_ub/features/dm/widgets/message_text.dart';
import 'package:night_owl_ub/features/dm/widgets/shared_card.dart';
import 'package:night_owl_ub/features/profile/providers/follow_provider.dart';
import 'package:night_owl_ub/features/profile/services/block_report_service.dart';
import 'package:night_owl_ub/features/profile/utils/app_links.dart';
import 'package:night_owl_ub/features/profile/widgets/follow_button.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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
    // Copied, pasted and written on.
    expect(shownBody('${postChatMessage(id)} заавал'),
        'Пост хуваалцлаа: заавал');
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
    // Asked for again it stays as small: the chat does not jump.
    await show(tester, postChatMessage(id), () => Completer<JsonRow?>().future);
    expect(find.textContaining('танд харагдахгүй'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await show(
        tester, postChatMessage(id), () async => throw StateError('offline'));
    expect(
        find.textContaining('/#/post/$id', findRichText: true), findsOneWidget);
  });

  test('what was not for me to see is asked for again, what came is kept',
      () async {
    SharedPreferences.setMockInitialValues({});
    final rows = <Object>[];
    var asked = 0;
    await Supabase.initialize(
        url: 'https://fixture.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((request) async {
          asked++;
          return http.Response(jsonEncode(rows), 200,
              headers: {'content-type': 'application/json'}, request: request);
        }));
    addTearDown(Supabase.instance.dispose);
    final container = ProviderContainer(
        overrides: [sessionUserIdProvider.overrideWith((_) => 'me')]);
    addTearDown(container.dispose);
    final post = sharedRowProvider((kind: 'post', id: id));
    // A card comes into view, and leaves it.
    Future<JsonRow?> look() async {
      final card = container.listen(post, (_, __) {});
      final row = await container.read(post.future);
      card.close();
      await container.pump();
      return row;
    }

    expect(await look(), isNull);
    rows.add({'id': id});
    expect(await look(), {'id': id});
    expect(await look(), {'id': id});
    expect(asked, 2);
  });

  testWidgets('follow: offered only for people I do not follow',
      (tester) async {
    final asked = <(String, bool)>[];
    final states = {'friend': 'following', 'asked': 'requested'};
    var opened = 0;
    Completer<void>? held;
    Widget page(String person) => ProviderScope(
            overrides: [
              sessionUserIdProvider.overrideWith((_) => 'me'),
              currentProfileProvider.overrideWith((_) async => null),
              blockedIdsProvider.overrideWith((_) async => {'blocked'}),
              followStatesProvider.overrideWith((_) async => {...states}),
              followActionProvider.overrideWithValue((id, follow) async {
                asked.add((id, follow));
                await held?.future;
                follow ? states[id] = 'following' : states.remove(id);
                return states[id] ?? 'none';
              }),
            ],
            child: MaterialApp(
                home: Scaffold(
                    // A row that opens the person, as in the search.
                    body: InkWell(
                        onTap: () => opened++,
                        child: FollowButton(person, key: Key(person))))));
    for (final person in ['me', 'friend', 'asked', 'blocked']) {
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

    // A second tap while the first one waits does not open the person.
    held = Completer<void>();
    await tester.tap(find.byType(FollowButton));
    await tester.pump();
    await tester.tap(find.byType(FollowButton));
    await tester.pump();
    held.complete();
    await tester.pump();
    await tester.pump();
    expect(asked, hasLength(3));
    expect(opened, 0);
    expect(find.text('Дагасан'), findsOneWidget);

    // Unfollowed meanwhile on the person's own page.
    states.remove('new');
    ProviderScope.containerOf(tester.element(find.byType(FollowButton)))
        .invalidate(followStatesProvider);
    await tester.pumpAndSettle();
    expect(find.text('Дагах'), findsOneWidget);
  });
}
