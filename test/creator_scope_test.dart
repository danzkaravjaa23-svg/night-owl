import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/share/app_share.dart';
import 'package:night_owl_ub/core/share/share_chats.dart';
import 'package:night_owl_ub/core/theme/app_fonts.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/discovery/services/discovery_service.dart';
import 'package:night_owl_ub/features/feed/screens/creator_screen.dart';
import 'package:night_owl_ub/features/profile/utils/app_links.dart';

const _owner = '10000000-0000-0000-0000-000000000001';
const _creator = '10000000-0000-0000-0000-000000000002';
const _friend = '10000000-0000-0000-0000-000000000003';
const _post = '20000000-0000-4000-8000-000000000001';
final _viewer = StateProvider<String?>((ref) => _owner);

/// The share sheet's chats; keeps what was sent to whom.
class _Chats extends ShareChats {
  final sent = <String, String>{};

  @override
  Future<List<ShareChat>> recent() async =>
      const [ShareChat(id: _friend, name: 'friend_fixture')];

  @override
  Future<void> send(String partnerId, String message) async {
    sent[partnerId] = message;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppFonts.configure();
  var readable = true;
  var posted = true;
  var username = 'creator_fixture';
  Completer<http.Response>? oldPage;
  var capturePage = false;
  late ProviderContainer container;
  late _Chats chats;
  http.Response response(Object data) => http.Response(jsonEncode(data), 200,
      headers: {'content-type': 'application/json'});
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
        url: 'https://fixture.test',
        anonKey: 'public-fixture-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((request) async {
          final raw = await (() async {
            final path = request.url.path;
            if (path == '/rest/v1/profiles') {
              return response([
                {
                  'id': _creator,
                  'username': username,
                  'full_name': 'Creator',
                  'bio': 'public identity',
                  'followers_count': 1
                }
              ]);
            }
            if (path == '/rest/v1/posts') {
              if (capturePage) {
                capturePage = false;
                return oldPage!.future;
              }
              return response(readable && posted
                  ? [
                      {
                        'id': _post,
                        'media_url': null,
                        'media_type': 'image',
                        'likes_count': 1,
                        'created_at': '2026-11-03T00:00:00Z'
                      }
                    ]
                  : []);
            }
            if (path == '/rest/v1/rpc/get_relationship') {
              return response({
                'following': readable,
                'can_view': readable,
                'private': true
              });
            }
            return response([]);
          })();
          return http.Response.bytes(raw.bodyBytes, raw.statusCode,
              headers: raw.headers, request: request);
        }));
  });
  tearDownAll(() => Supabase.instance.dispose());
  setUp(() async {
    readable = true;
    posted = true;
    username = 'creator_fixture';
    capturePage = false;
    oldPage = null;
    final payload = base64Url
        .encode(utf8.encode(jsonEncode({
          'sub': _owner,
          'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600
        })))
        .replaceAll('=', '');
    await Supabase.instance.client.auth.setInitialSession(jsonEncode({
      'access_token': 'fixture.$payload.fixture',
      'refresh_token': 'fixture-refresh',
      'token_type': 'bearer',
      'expires_in': 3600,
      'user': {
        'id': _owner,
        'aud': 'authenticated',
        'created_at': '2026-11-03T00:00:00Z'
      }
    }));
  });
  Future<void> flush(WidgetTester tester) async {
    // The singleton SDK was initialized outside FakeAsync. Drain its real
    // event queue without waiting for intentionally held HTTP responses.
    for (var step = 0; step < 12; step++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 1)));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> render(WidgetTester tester, {bool settle = true}) async {
    chats = _Chats();
    container = ProviderContainer(overrides: [
      sessionUserIdProvider.overrideWith((ref) => ref.watch(_viewer)),
      shareChatsProvider.overrideWithValue(chats),
      // No Android app lookup over a platform channel.
      appShareProvider.overrideWithValue(
          AppShare(web: false, platform: TargetPlatform.iOS)),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: CreatorScreen(creatorId: _creator))));
    if (settle) {
      await flush(tester);
    } else {
      await tester.pump();
      await flush(tester);
    }
  }

  Future<void> logout(WidgetTester tester) async {
    readable = false;
    await tester.runAsync(
        () => Supabase.instance.client.auth.signOut(scope: SignOutScope.local));
    container.read(_viewer.notifier).state = null;
    await flush(tester);
  }

  testWidgets('a person without posts has a profile, not an empty page',
      (tester) async {
    posted = false;
    username = 'sr6rbkd4yk'; // made by the app, not chosen
    await render(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Пост алга байна'), findsOneWidget);
    expect(find.text('Creator').hitTestable(), findsOneWidget);
    expect(find.text('@sr6rbkd4yk'), findsOneWidget);
  });

  testWidgets('sharing a profile offers the chats and sends them its link',
      (tester) async {
    await render(tester);
    await tester.tap(find.byTooltip('Хуваалцах'));
    await flush(tester);
    await tester.pump(const Duration(milliseconds: 300)); // the sheet is up
    final chat = find.byKey(const ValueKey('share-chat-$_friend'));
    expect(chat, findsOneWidget);
    await tester.tap(chat);
    await tester.pump();
    expect(chats.sent, {_friend: profileChatMessage(_creator)});
    expect(tester.takeException(), isNull);
  });

  testWidgets('the posts and reels tabs have names and a 44 px target',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await render(tester);
    final posts = find.bySemanticsLabel('Нийтлэл');
    final reels = find.bySemanticsLabel('Бичлэг');
    await tester.scrollUntilVisible(posts, 250,
        scrollable: find.byType(Scrollable).first);
    expect(tester.getSize(posts).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(reels).height, greaterThanOrEqualTo(44));
    bool selected(Finder tab) =>
        tester
            .getSemantics(tab)
            .getSemanticsData()
            .flagsCollection
            .isSelected
            .toBoolOrNull() ??
        false;
    expect(selected(posts), isTrue);
    expect(selected(reels), isFalse);

    await tester.tap(reels);
    await flush(tester);
    expect(selected(reels), isTrue);
    expect(selected(posts), isFalse);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('creator private grid clears after logout on the same route',
      (tester) async {
    await render(tester);
    expect(find.byType(CustomScrollView), findsOneWidget);
    final tile = find.byKey(const ValueKey('creator-post-$_post'));
    await tester.scrollUntilVisible(tile, 250,
        scrollable: find.byType(Scrollable).first);
    expect(tile, findsOneWidget);
    await logout(tester);
    expect(tile, findsNothing);
    await tester.scrollUntilVisible(find.textContaining('Хувийн профайл'), 250,
        scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('Хувийн профайл'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'late private response cannot repopulate a logged-out creator view',
      (tester) async {
    capturePage = true;
    oldPage = Completer<http.Response>();
    await render(tester, settle: false);
    await logout(tester);
    oldPage!.complete(response([
      {
        'id': _post,
        'media_url': null,
        'media_type': 'image',
        'created_at': '2026-11-03T00:00:00Z'
      }
    ]));
    await flush(tester);
    expect(find.byKey(const ValueKey('creator-post-$_post')), findsNothing);
    await tester.scrollUntilVisible(find.textContaining('Хувийн профайл'), 250,
        scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('Хувийн профайл'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('relationship revocation invalidates loaded creator content',
      (tester) async {
    await render(tester);
    expect(find.byType(CustomScrollView), findsOneWidget);
    final tile = find.byKey(const ValueKey('creator-post-$_post'));
    await tester.scrollUntilVisible(tile, 250,
        scrollable: find.byType(Scrollable).first);
    expect(tile, findsOneWidget);
    readable = false;
    container.read(socialVersionProvider.notifier).state++;
    await flush(tester);
    expect(tile, findsNothing);
    await tester.scrollUntilVisible(find.textContaining('Хувийн профайл'), 250,
        scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('Хувийн профайл'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
