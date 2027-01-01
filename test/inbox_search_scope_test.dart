import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_composer.dart';
import 'package:night_owl_ub/core/constants/app_constants.dart';
import 'package:night_owl_ub/core/services/screen_cache.dart';
import 'package:night_owl_ub/features/instants/instants_service.dart';
import 'package:night_owl_ub/features/dm/screens/dm_list_screen.dart';
import 'package:night_owl_ub/core/theme/app_text_styles.dart';
import 'package:night_owl_ub/core/widgets/authorized_media.dart';
import 'package:night_owl_ub/core/widgets/gradient_button.dart';
import 'package:night_owl_ub/features/notifications/activity_chime.dart';
import 'package:night_owl_ub/features/notifications/screens/notifications_screen.dart';
import 'package:night_owl_ub/features/search/screens/search_screen.dart';

const _a = '10000000-0000-4000-8000-000000000001';
const _b = '10000000-0000-4000-8000-000000000002';
const _partner = '10000000-0000-4000-8000-000000000003';
const _group = '10000000-0000-4000-8000-000000000004';

http.Response _reply(http.Request r, Object? data, [int status = 200]) =>
    http.Response(jsonEncode(data), status,
        request: r,
        headers: {'content-type': 'application/json; charset=utf-8'});

Map<String, dynamic> _notif(String message) => {
      'id': 'notice',
      'type': 'follow',
      'is_read': false,
      'message': message,
      'created_at': '2026-11-03T00:00:00Z',
      'profiles': {'id': _partner, 'username': 'friend', 'avatar_url': null},
    };

Map<String, dynamic> _conversation(String message) => {
      'partner_id': _partner,
      'partner_username': 'fixture_friend',
      'partner_avatar_url': null,
      'partner_last_seen_at': null,
      'last_body': message,
      'last_at': '2026-11-03T00:00:00Z',
      'last_sender_id': _partner,
      'unread_count': 2,
    };

Map<String, dynamic> _person(String name) => {
      'id': _partner,
      'username': name,
      'full_name': '',
      'avatar_url': null,
      'is_verified': false,
    };

/// A row of the people I follow.
Map<String, dynamic> _followed(String name) =>
    {'following_id': _partner, 'profiles': _person(name)};

bool _asksWhoIFollow(http.Request r) =>
    r.url.path == '/rest/v1/follows' &&
    r.url.queryParameters['follower_id'] == 'eq.$_a' &&
    (r.url.queryParameters['select'] ?? '').contains('profiles');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String loginOwner;
  late List<http.Request> requests;
  late Map<String, List<Map<String, dynamic>>> notices;
  late Map<String, List<Map<String, dynamic>>> conversations;
  late List<Map<String, dynamic>> groups;
  Future<http.Response?> Function(http.Request)? intercept;

  Future<void> signIn(String owner) async {
    loginOwner = owner;
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-only');
  }

  String requestOwner(http.Request r) {
    final token = r.headers['authorization']?.split(' ').last ?? '';
    if (!token.contains('.')) return '';
    return (jsonDecode(utf8
            .decode(base64Url.decode(base64Url.normalize(token.split('.')[1]))))
        as Map)['sub'] as String;
  }

  Future<GoRouter> mount(
    WidgetTester tester,
    Widget screen, {
    bool settle = true,
    Size size = const Size(390, 1000),
    double scale = 1,
    double keyboard = 0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => screen),
      for (final path in ['/creator/:id', '/post/:id', '/dm/:id', '/group/:id'])
        GoRoute(
            path: path,
            builder: (_, __) =>
                Scaffold(appBar: AppBar(), body: const Text('Destination'))),
      GoRoute(
          path: '/feed',
          builder: (_, __) => const Scaffold(body: Text('Feed'))),
      GoRoute(
          path: '/privacy',
          builder: (_, __) => const Scaffold(body: Text('Privacy'))),
    ]);
    addTearDown(router.dispose);
    await tester.runAsync(() => GoogleFonts.pendingFonts([
          AppTextStyles.h1,
          AppTextStyles.h3,
          AppTextStyles.bodyMd,
          AppTextStyles.labelLg,
          AppTextStyles.labelMd,
          AppTextStyles.displayMd,
        ]));
    // The inbox listens for live messages; no fixture opens a realtime stream.
    await tester.pumpWidget(ProviderScope(
        overrides: [
          instantInboxProvider.overrideWith((_) async => const []),
          myInstantsProvider.overrideWith((_) async => null),
          incomingMessagesProvider.overrideWith((_) => const Stream.empty())
        ],
        child: MaterialApp.router(
            routerConfig: router,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                    disableAnimations: true,
                    textScaler: TextScaler.linear(scale),
                    viewInsets: EdgeInsets.only(bottom: keyboard)),
                child: child!))));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
    return router;
  }

  Future<void> prepareGroup(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Групп чат үүсгэх'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(1), 'Fixture group');
    await tester.tap(find.text('@candidate'));
    await tester.pumpAndSettle();
    expect(find.text('Групп үүсгэх (2)'), findsOneWidget);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    loginOwner = _a;
    requests = [];
    notices = {
      _a: [_notif('A private notification')],
      _b: [_notif('B private notification')]
    };
    conversations = {
      _a: [_conversation('A private message')],
      _b: [_conversation('B private message')]
    };
    groups = [];
    intercept = null;
    await Supabase.initialize(
        url: 'https://fixture.example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((r) async {
          requests.add(r);
          if (r.url.path == '/auth/v1/token') {
            final payload = base64Url
                .encode(utf8.encode(jsonEncode({
                  'sub': loginOwner,
                  'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
                })))
                .replaceAll('=', '');
            return _reply(r, {
              'access_token': 'fixture.$payload.fixture',
              'refresh_token': 'fixture-refresh',
              'token_type': 'bearer',
              'expires_in': 3600,
              'user': {
                'id': loginOwner,
                'aud': 'authenticated',
                'created_at': '2026-11-03T00:00:00Z'
              }
            });
          }
          final overridden = await intercept?.call(r);
          if (overridden != null) return overridden;
          if (r.method == 'PATCH') return _reply(r, []);
          if (r.url.path == '/auth/v1/logout') return _reply(r, {});
          if (r.url.path == '/rest/v1/notifications') {
            return _reply(r, notices[requestOwner(r)] ?? []);
          }
          if (r.url.path == '/rest/v1/rpc/dm_conversations') {
            return _reply(r, conversations[requestOwner(r)] ?? []);
          }
          if (r.url.path == '/rest/v1/group_members') return _reply(r, groups);
          return _reply(r, []);
        }));
    await signIn(_a);
  });
  tearDown(() async => Supabase.instance.dispose());

  testWidgets(
      'Opening notifications marks the rows shown read; the count clears, the rows stay new for the visit',
      (tester) async {
    await mount(tester, const NotificationsScreen());
    final opened = requests.where((r) => r.method == 'PATCH').toList();
    // What this list reaches back from, of this account only: older ones too,
    // but nothing that arrives while it is open.
    expect(opened, hasLength(1));
    expect(opened.single.url.queryParameters['user_id'], 'eq.$_a');
    expect(opened.single.url.queryParameters['created_at'], startsWith('lte.'));
    // Still marked as new while this screen is open; nothing left to mark.
    expect(find.text('1 шинэ'), findsOneWidget);
    expect(find.text('Бүгдийг уншсан'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'A failed mark on opening is quiet; the button retries without optimism',
      (tester) async {
    var fail = true;
    intercept = (r) async => r.method == 'PATCH'
        ? (fail ? _reply(r, {'message': 'denied'}, 403) : _reply(r, []))
        : null;
    await mount(tester, const NotificationsScreen());
    expect(requests.where((r) => r.method == 'PATCH'), hasLength(1));
    // No error for a background attempt; the row is still unread.
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('1 шинэ'), findsOneWidget);
    await tester.tap(find.text('Бүгдийг уншсан'));
    await tester.pumpAndSettle();
    expect(find.text('1 шинэ'), findsOneWidget);
    expect(find.text('Алдаа гарлаа — дахин оролдоно уу'), findsOneWidget);
    fail = false;
    await tester.tap(find.text('Бүгдийг уншсан'));
    await tester.pumpAndSettle();
    expect(find.text('1 шинэ'), findsNothing);
    final writes = requests.where((r) => r.method == 'PATCH').toList();
    expect(writes, hasLength(3));
    expect(writes.every((r) => r.url.queryParameters['user_id'] == 'eq.$_a'),
        isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Notifications leave messages to their own tab and name the person once',
      (tester) async {
    intercept =
        (r) async => r.url.path == '/rest/v1/notifications' && r.method == 'GET'
            ? _reply(r, [
                {
                  'id': 'n-like',
                  'type': 'like',
                  'message': 'anna таны постыг лайкласан',
                  'actor_name': 'anna',
                  'is_read': false,
                  'created_at': DateTime.now().toUtc().toIso8601String(),
                  'profiles': {'id': _b, 'username': 'anna'}
                }
              ])
            : null;
    await mount(tester, const NotificationsScreen());
    final load = requests.firstWhere(
        (r) => r.url.path == '/rest/v1/notifications' && r.method == 'GET');
    // A direct message has its own tab and badge: the server leaves it out.
    expect(load.url.queryParameters['type'], 'neq.message');
    expect(
        find.textContaining('anna таны постыг лайкласан', findRichText: true),
        findsOneWidget);
    expect(find.textContaining('anna anna', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Pending read-all deduplicates and late failure cannot affect the next account',
      (tester) async {
    final pending = Completer<void>();
    intercept = (r) async {
      if (r.method != 'PATCH') return null;
      await pending.future;
      return _reply(r, {'message': 'late failure'}, 403);
    };
    await mount(tester, const NotificationsScreen());
    // Opening is marking the rows shown: no second request meanwhile, and
    // no button to send one.
    expect(requests.where((r) => r.method == 'PATCH'), hasLength(1));
    expect(find.text('1 шинэ'), findsOneWidget);
    expect(find.text('Бүгдийг уншсан'), findsNothing);
    await signIn(_b);
    await tester.pumpAndSettle();
    expect(find.textContaining('A private notification', findRichText: true),
        findsNothing);
    expect(find.textContaining('B private notification', findRichText: true),
        findsOneWidget);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('1 шинэ'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  for (final notification in [true, false]) {
    testWidgets(
        '${notification ? 'Notifications' : 'Inbox'} discards a late account-A load and clears on logout',
        (tester) async {
      final pending = Completer<void>();
      final path = notification
          ? '/rest/v1/notifications'
          : '/rest/v1/rpc/dm_conversations';
      intercept = (r) async {
        if (r.url.path != path || requestOwner(r) != _a) return null;
        await pending.future;
        return _reply(r, notification ? notices[_a] : conversations[_a]);
      };
      await mount(tester,
          notification ? const NotificationsScreen() : const DmListScreen(),
          settle: false);
      await signIn(_b);
      await tester.pumpAndSettle();
      expect(
          find.textContaining('B private', findRichText: true), findsOneWidget);
      pending.complete();
      await tester.pumpAndSettle();
      expect(
          find.textContaining('A private', findRichText: true), findsNothing);
      await tester.runAsync(() =>
          Supabase.instance.client.auth.signOut(scope: SignOutScope.local));
      await tester.pumpAndSettle();
      expect(
          find.textContaining('B private', findRichText: true), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
      'Notification failure shows retry and marks nothing it has not shown',
      (tester) async {
    var fail = true;
    intercept = (r) async => fail && r.url.path == '/rest/v1/notifications'
        ? _reply(r, {'message': 'offline'}, 403)
        : null;
    await mount(tester, const NotificationsScreen());
    expect(find.text('Дахин оролдох'), findsOneWidget);
    expect(requests.where((r) => r.method == 'PATCH'), isEmpty);
    fail = false;
    await tester.tap(find.text('Дахин оролдох'));
    await tester.pumpAndSettle();
    expect(find.text('1 шинэ'), findsOneWidget);
    // Only now that the rows are on screen are they marked read.
    final writes = requests.where((r) => r.method == 'PATCH').toList();
    expect(writes, hasLength(1));
    expect(writes.single.url.queryParameters['created_at'], startsWith('lte.'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Notification row deduplicates pending read and opens one destination',
      (tester) async {
    final pending = Completer<void>();
    intercept = (r) async {
      if (r.method != 'PATCH') return null;
      await pending.future;
      return _reply(r, []);
    };
    final router = await mount(tester, const NotificationsScreen());
    final row =
        find.textContaining('A private notification', findRichText: true);
    await tester.tap(row);
    await tester.pump();
    await tester.tap(row);
    await tester.pump();
    // The opening of the list is already marking this row: the tap adds no
    // request of its own and opens one destination.
    expect(requests.where((r) => r.method == 'PATCH'), hasLength(1));
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('Destination'), findsOneWidget);
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('1 шинэ'), findsNothing);
    expect(router.canPop(), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a remembered notice opens while the list is asked for again',
      (tester) async {
    final answered = Completer<void>();
    var again = false;
    intercept = (r) async {
      if (r.url.path != '/rest/v1/notifications') return null;
      // Never marked as read, so it is remembered as new.
      if (r.method == 'PATCH') return _reply(r, {'message': 'denied'}, 403);
      if (again) await answered.future;
      return null;
    };
    await mount(tester, const NotificationsScreen());
    await tester.pumpWidget(const SizedBox());
    again = true;
    requests.clear();
    final router =
        await mount(tester, const NotificationsScreen(), settle: false);
    await tester
        .tap(find.textContaining('A private notification', findRichText: true));
    await tester.pumpAndSettle();
    expect(find.text('Destination'), findsOneWidget);
    expect(requests.where((r) => r.method == 'PATCH'), isEmpty);
    // A connection that brings nothing is given up, and can be tried again.
    router.pop();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 15));
    await tester.pump();
    expect(find.text('Шинэчлэхэд алдаа гарлаа'), findsOneWidget);
    answered.complete();
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    // The list has come: now all of it is marked.
    expect(requests.where((r) => r.method == 'PATCH'), hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a notice shows the small picture beside the post, of a video too',
      (tester) async {
    const post = '40000000-0000-4000-8000-000000000001';
    const video = '${AppConstants.backendUrl}'
        '/storage/v1/object/public/posts/$_a/${post}_0.mp4';
    final signed = Completer<void>();
    intercept = (r) async {
      if (r.url.path.startsWith('/storage/')) await signed.future;
      return switch (r.url.path) {
        '/rest/v1/notifications' when r.method == 'GET' => _reply(r, [
            {..._notif('A private notification'), 'post_id': post}
          ]),
        '/rest/v1/posts' => _reply(r, [
            {'id': post, 'media_url': video}
          ]),
        _ => null,
      };
    };
    await mount(tester, const NotificationsScreen(), settle: false);
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(tester.widget<AuthorizedImage>(find.byType(AuthorizedImage)).imageUrl,
        '$video.thumb.jpg');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Notification header remains reachable at 320px and 2x text',
      (tester) async {
    // The fullest header: marking on opening failed, so the button shows.
    intercept = (r) async =>
        r.method == 'PATCH' ? _reply(r, {'message': 'denied'}, 403) : null;
    await mount(tester, const NotificationsScreen(),
        size: const Size(320, 640), scale: 2);
    expect(find.text('Бүгдийг уншсан').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Inbox search also finds people who were never written to',
      (tester) async {
    intercept = (r) async => r.url.path == '/rest/v1/profiles' &&
            (r.url.queryParameters['or'] ?? '').contains('nats')
        ? _reply(r, [
            {
              'id': '30000000-0000-4000-8000-000000000077',
              'username': 'sr6rbkd4yk',
              'full_name': 'Natse',
            }
          ])
        : null;
    await mount(tester, const DmListScreen());
    await tester.enterText(find.byType(TextField).first, 'nats');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('Бусад хүмүүс'), findsOneWidget);
    expect(find.text('Natse'), findsOneWidget);
    expect(find.text('Тохирох мессеж олдсонгүй'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('A person found in the inbox opens once however fast the tap',
      (tester) async {
    intercept = (r) async => r.url.path == '/rest/v1/profiles' &&
            (r.url.queryParameters['or'] ?? '').contains('nats')
        ? _reply(r, [
            {
              'id': '30000000-0000-4000-8000-000000000077',
              'username': 'sr6rbkd4yk',
              'full_name': 'Natse',
            }
          ])
        : null;
    await mount(tester, const DmListScreen());
    await tester.enterText(find.byType(TextField).first, 'nats');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Natse'));
    await tester.tap(find.text('Natse'), warnIfMissed: false);
    await tester.pumpAndSettle();
    // One chat on top of the list, not two.
    expect(find.text('Destination', skipOffstage: false), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Inbox filters group names as well as message conversations',
      (tester) async {
    groups = [
      {
        'group_id': _group,
        'group_chats': {
          'id': _group,
          'name': 'Jazz group',
          'created_by': _a,
          'created_at': '2026-11-03T00:00:00Z'
        }
      }
    ];
    await mount(tester, const DmListScreen());
    await tester.enterText(find.byType(TextField).first, 'Jazz');
    await tester.pumpAndSettle();
    expect(find.text('Jazz group'), findsOneWidget);
    expect(find.text('A private message'), findsNothing);
    await tester.enterText(find.byType(TextField).first, 'unmatched');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('Jazz group'), findsNothing);
    expect(find.text('Тохирох мессеж олдсонгүй'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Initial group failure still shows direct conversations with retry',
      (tester) async {
    intercept = (r) async => r.url.path == '/rest/v1/group_members'
        ? _reply(r, {'message': 'unavailable'}, 403)
        : null;
    await mount(tester, const DmListScreen());
    expect(find.text('A private message'), findsOneWidget);
    expect(find.text('1 шинэ'), findsOneWidget);
    expect(find.text('Шинэчилж чадсангүй'), findsOneWidget);
    expect(find.text('Ачаалж чадсангүй'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Failed group refresh keeps old conversations and shows a retry',
      (tester) async {
    await mount(tester, const DmListScreen());
    intercept = (r) async => r.url.path == '/rest/v1/group_members'
        ? _reply(r, {'message': 'unavailable'}, 403)
        : null;
    unawaited(tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator).first)
        .onRefresh());
    await tester.pumpAndSettle();
    expect(find.text('A private message'), findsOneWidget);
    expect(find.text('Шинэчилж чадсангүй'), findsOneWidget);
    intercept = null;
    await tester.tap(find.text('Дахин оролдох'));
    await tester.pumpAndSettle();
    expect(find.text('Шинэчилж чадсангүй'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'An old inbox action sheet cannot update the newly signed-in account',
      (tester) async {
    await mount(tester, const DmListScreen());
    await tester.longPress(find.text('A private message'));
    await tester.pumpAndSettle();
    expect(find.text('Уншсан болгох'), findsOneWidget);
    await signIn(_b);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Уншсан болгох'));
    await tester.pumpAndSettle();
    expect(requests.where((r) => r.method == 'PATCH'), isEmpty);
    expect(find.text('B private message'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Suggested search is visibly focused and activates with Enter',
      (tester) async {
    intercept = (r) async => r.url.path == '/rest/v1/profiles' &&
            r.url.queryParameters.containsKey('or')
        ? _reply(r, [_person('keyboard_result')])
        : null;
    await mount(tester, const SearchScreen());
    final suggestion = find.text('Караоке');
    for (var step = 0;
        step < 12 && !Focus.of(tester.element(suggestion)).hasFocus;
        step++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    expect(Focus.of(tester.element(suggestion)).hasFocus, isTrue);
    final focusSurface = tester.widget<Container>(find.ancestor(
      of: suggestion,
      matching: find.byWidgetPredicate((widget) =>
          widget is Container && widget.foregroundDecoration != null),
    ));
    final border =
        (focusSurface.foregroundDecoration! as BoxDecoration).border! as Border;
    expect(border.top.width, greaterThanOrEqualTo(2));
    expect(border.top.color.a, greaterThan(0));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Караоке');
    expect(find.text('@keyboard_result'), findsOneWidget);
    final queries = requests.where((r) =>
        r.url.path == '/rest/v1/profiles' &&
        r.url.queryParameters.containsKey('or'));
    // Names written in Latin are found too; with so few people a second
    // search looks for names that only sound alike.
    expect(queries, hasLength(2));
    expect(queries.first.url.queryParameters['or'],
        allOf(contains('караоке'), contains('karaoke')));
    expect(queries.last.url.queryParameters['or'], contains('%k%r%k%'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Search ignores the first A result after typing A, B, A',
      (tester) async {
    final pending = Completer<void>();
    var matching = 0;
    intercept = (r) async {
      if (r.url.path != '/rest/v1/profiles' ||
          !r.url.queryParameters.containsKey('or')) {
        return null;
      }
      if (r.url.queryParameters['or']!.contains('alpha')) {
        matching++;
        if (matching == 1) {
          await pending.future;
          return _reply(r, [_person('stale_alpha')]);
        }
        return _reply(r, [_person('latest_alpha')]);
      }
      return _reply(r, [_person('beta')]);
    };
    await mount(tester, const SearchScreen());
    final field = find.byType(TextField);
    await tester.enterText(field, 'alpha');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.enterText(field, 'beta');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('@beta'), findsOneWidget);
    await tester.enterText(field, 'alpha');
    await tester.pump();
    expect(find.text('@beta'), findsNothing);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('@latest_alpha'), findsOneWidget);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('@latest_alpha'), findsOneWidget);
    expect(find.text('@stale_alpha'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Pending inbox read action cannot be repeated and failures retain unread state',
      (tester) async {
    final pending = Completer<void>();
    intercept = (r) async {
      if (r.method != 'PATCH') return null;
      await pending.future;
      return _reply(r, {'message': 'denied'}, 403);
    };
    await mount(tester, const DmListScreen());
    final row = find.text('A private message');
    await tester.longPress(row);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Уншсан болгох'));
    await tester.pumpAndSettle();
    await tester.longPress(row);
    await tester.pumpAndSettle();
    expect(find.text('Уншсан болгох'), findsNothing);
    final writes = requests.where((r) => r.method == 'PATCH').toList();
    expect(writes, hasLength(1));
    expect(writes.single.url.queryParameters['receiver_id'], 'eq.$_a');
    expect(find.text('1 шинэ'), findsOneWidget);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('Амжилтгүй боллоо. Дахин оролдоно уу.'), findsOneWidget);
    expect(find.text('1 шинэ'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Search discover load failure can retry without trapping the loading state',
      (tester) async {
    var fail = true;
    intercept = (r) async => fail && r.url.path == '/rest/v1/posts'
        ? _reply(r, {'message': 'denied'}, 403)
        : null;
    // A small phone with three buttons at the bottom.
    tester.view.padding = const FakeViewPadding(bottom: 48);
    addTearDown(tester.view.resetPadding);
    await mount(tester, const SearchScreen(), size: const Size(320, 420));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -2000));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(GradientButton)).bottom,
        lessThanOrEqualTo(420 - 48));
    fail = false;
    await tester.tap(find.text('Дахин оролдох'));
    await tester.pumpAndSettle();
    expect(find.text('Дахин оролдох'), findsNothing);
    expect(find.text('Пост алга байна'), findsOneWidget);
    // The hashtags in use are read from the captions in their own request.
    expect(
        requests.where((r) =>
            r.url.path == '/rest/v1/posts' &&
            r.url.queryParameters['select'] != 'caption'),
        hasLength(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Search: the new posts are built as they come near, open by name, and '
      'a pull down asks for them again', (tester) async {
    final semantics = tester.ensureSemantics();
    bool newPosts(http.Request r) =>
        r.url.path == '/rest/v1/posts' &&
        r.url.queryParameters['select'] != 'caption';
    intercept = (r) async => newPosts(r)
        ? _reply(r, [
            for (var i = 0; i < 30; i++)
              {'id': 'post-$i', 'media_url': null, 'likes_count': 0}
          ])
        : null;
    await mount(tester, const SearchScreen());
    Finder tile(int i) =>
        find.byKey(ValueKey('explore-post-post-$i'), skipOffstage: false);
    expect(tile(0), findsOneWidget);
    // Thirty tiles are ten rows: the last ones wait until they are near.
    expect(tile(29), findsNothing);
    expect(find.bySemanticsLabel('Пост нээх'), findsWidgets);

    await tester.scrollUntilVisible(tile(29), 300,
        scrollable: find.byType(Scrollable).last);
    expect(tile(29), findsOneWidget);

    expect(requests.where(newPosts), hasLength(1));
    await tester.fling(
        find.byType(CustomScrollView), const Offset(0, 3000), 3000);
    await tester.pumpAndSettle();
    await tester.fling(
        find.byType(CustomScrollView), const Offset(0, 400), 1000);
    await tester.pumpAndSettle();
    expect(requests.where(newPosts), hasLength(2));
    expect(tester.takeException(), isNull);
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Search: dragging the results puts the keyboard away',
      (tester) async {
    intercept = (r) async => r.url.path == '/rest/v1/profiles' &&
            r.url.queryParameters.containsKey('or')
        ? _reply(r, [
            _person('night_friend'),
            for (var i = 0; i < 14; i++) {..._person('night_$i'), 'id': 'p-$i'}
          ])
        : null;
    await mount(tester, const SearchScreen());
    await tester.tap(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'night');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('@night_friend'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);

    await tester.drag(find.text('@night_friend'), const Offset(0, -40));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.text('@night_friend'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Search preserves literal underscores and clearing rejects a late result',
      (tester) async {
    final pending = Completer<void>();
    final asked = <String>[];
    intercept = (r) async {
      if (!r.url.queryParameters.containsKey('or')) return null;
      asked.add(r.url.queryParameters['or']!);
      await pending.future;
      return _reply(r, [_person('my_name')]);
    };
    await mount(tester, const SearchScreen());
    await tester.enterText(find.byType(TextField), 'my_name');
    await tester.pump(const Duration(milliseconds: 350));
    expect(asked.single, contains(r'my\_name'));
    await tester.tap(find.byTooltip('Цэвэрлэх'));
    await tester.pumpAndSettle();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('@my_name'), findsNothing);
    expect(find.text('Санал болгох хайлт'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Search clears a pending query and account-specific results on account change',
      (tester) async {
    final pending = Completer<void>();
    intercept = (r) async {
      if (r.url.path != '/rest/v1/profiles' ||
          !r.url.queryParameters.containsKey('or')) {
        return null;
      }
      await pending.future;
      return _reply(r, [_person('account_a_result')]);
    };
    await mount(tester, const SearchScreen());
    await tester.enterText(find.byType(TextField), 'alpha');
    await tester.pump(const Duration(milliseconds: 350));
    await signIn(_b);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('@account_a_result'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a search whose result was opened is offered again',
      (tester) async {
    intercept = (r) async => r.url.queryParameters.containsKey('or')
        ? _reply(r, [_person('bolor')])
        : null;
    final router = await mount(tester, const SearchScreen());
    expect(find.text('Сүүлд хайсан'), findsNothing);
    await tester.enterText(find.byType(TextField), 'bol');
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
    await tester.tap(find.text('@bolor'));
    await tester.pumpAndSettle();
    router.pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Цэвэрлэх'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('recent-bol')), findsOneWidget);
    await tester.tap(find.byTooltip('Хасах'));
    await tester.pumpAndSettle();
    expect(find.text('Сүүлд хайсан'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('who follows me can be followed from the notice', (tester) async {
    notices[_a] = [
      {
        ...notices[_a]!.first,
        'type': 'follow',
        'post_id': null,
        'actor_id': _partner,
        'message': 'таныг дагалаа'
      }
    ];
    intercept = (r) async => r.url.path == '/rest/v1/rpc/set_follow'
        ? _reply(r, 'requested')
        : r.url.path == '/rest/v1/follows'
            ? _reply(r, [])
            : null;
    await mount(tester, const NotificationsScreen());
    await tester.tap(find.text('Дагах'));
    await tester.pumpAndSettle();
    expect(find.text('Хүсэлттэй'), findsOneWidget);
    expect(
        requests
            .where((r) => r.url.path == '/rest/v1/rpc/set_follow')
            .map((r) => jsonDecode(r.body)),
        [
          {'p_target': _partner, 'p_follow': true}
        ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a chat with unsent words says so in the list', (tester) async {
    final chat = ScreenCache.key(_a, _partner);
    keepChatDraft(chat, 'маргааш уулзах уу');
    addTearDown(() => keepChatDraft(chat, ''));
    await mount(tester, const DmListScreen());
    expect(find.text('Ноорог: маргааш уулзах уу', findRichText: true),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Search errors retry at 320px, 2x text and an open keyboard',
      (tester) async {
    var fail = true;
    intercept = (r) async => r.url.path == '/rest/v1/profiles' &&
            r.url.queryParameters.containsKey('or')
        ? (fail
            ? _reply(r, {'message': 'offline'}, 403)
            : _reply(r, [_person('recovered')]))
        : null;
    await mount(tester, const SearchScreen(),
        size: const Size(320, 640), scale: 2, keyboard: 280);
    expect(tester.takeException(), isNull);
    await tester.enterText(find.byType(TextField), 'alpha');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('Хайж чадсангүй'), findsOneWidget);
    expect(tester.takeException(), isNull);
    fail = false;
    await tester.ensureVisible(find.text('Дахин оролдох'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Дахин оролдох'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(
        requests.where((r) =>
            r.url.path == '/rest/v1/profiles' &&
            (r.url.queryParameters['or'] ?? '').contains('%alpha%')),
        hasLength(2),
        reason: 'The recovery action must issue exactly one new search.');
    expect(find.text('@recovered'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Wildcard-only search does not send an unbounded people query',
      (tester) async {
    await mount(tester, const SearchScreen());
    await tester.enterText(find.byType(TextField), '%_*(),');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('Илэрц олдсонгүй'), findsOneWidget);
    expect(requests.where((r) => r.url.queryParameters.containsKey('or')),
        isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Group sheet works in an app that was opened again',
      (tester) async {
    // The current session is then another object than the one in the last
    // event of the library; the sheet took that for a changed account.
    final auth = Supabase.instance.client.auth;
    final before = auth.currentSession!;
    await auth.recoverSession(jsonEncode(before.toJson()));
    expect(identical(auth.currentSession, before), isFalse);
    intercept = (r) async =>
        _asksWhoIFollow(r) ? _reply(r, [_followed('candidate')]) : null;
    await mount(tester, const DmListScreen());
    await prepareGroup(tester);
    expect(find.textContaining('Нэвтрэх бүртгэл өөрчлөгдсөн'), findsNothing);
    // Another account is still noticed.
    await signIn(_b);
    await tester.pumpAndSettle();
    expect(find.text('Групп үүсгэх (2)'), findsNothing);
    expect(find.textContaining('Нэвтрэх бүртгэл өөрчлөгдсөн'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Group sheet opened by A cannot submit after switching to B',
      (tester) async {
    intercept = (r) async =>
        _asksWhoIFollow(r) ? _reply(r, [_followed('candidate')]) : null;
    await mount(tester, const DmListScreen());
    await prepareGroup(tester);
    await signIn(_b);
    await tester.pumpAndSettle();
    expect(find.text('Групп үүсгэх (2)'), findsNothing);
    expect(
        find.text(
            'Нэвтрэх бүртгэл өөрчлөгдсөн. Групп үүсгэх цонхыг дахин нээнэ үү.'),
        findsOneWidget);
    expect(requests.where((r) => r.url.path == '/rest/v1/rpc/create_group'),
        isEmpty);
    await tester.tap(find.text('Хаах'));
    await tester.pumpAndSettle();
    expect(find.text('B private message'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final nextAccount in [_a, _b]) {
    testWidgets(
        'Late group success cannot navigate after ${nextAccount == _a ? 'same-account new sign-in' : 'account switch'}',
        (tester) async {
      final pending = Completer<void>();
      intercept = (r) async {
        if (_asksWhoIFollow(r)) {
          return _reply(r, [_followed('candidate')]);
        }
        if (r.url.path == '/rest/v1/rpc/create_group') {
          await pending.future;
          return _reply(r, _group);
        }
        return null;
      };
      final router = await mount(tester, const DmListScreen());
      await prepareGroup(tester);
      await tester.tap(find.text('Групп үүсгэх (2)'));
      await tester.pump();
      expect(requests.where((r) => r.url.path == '/rest/v1/rpc/create_group'),
          hasLength(1));
      await signIn(nextAccount);
      await tester.pumpAndSettle();
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.text('Destination'), findsNothing);
      expect(
          find.text(
              'Нэвтрэх бүртгэл өөрчлөгдсөн. Групп үүсгэх цонхыг дахин нээнэ үү.'),
          findsOneWidget);
      await tester.tap(find.text('Хаах'));
      await tester.pumpAndSettle();
      expect(router.canPop(), isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
      'Zero-row group RPC is a visible failure, retry opens only a valid UUID',
      (tester) async {
    var succeed = false;
    intercept = (r) async {
      if (_asksWhoIFollow(r)) return _reply(r, [_followed('candidate')]);
      if (r.url.path == '/rest/v1/rpc/create_group') {
        return _reply(r, succeed ? _group : []);
      }
      return null;
    };
    await mount(tester, const DmListScreen());
    await prepareGroup(tester);
    await tester.tap(find.text('Групп үүсгэх (2)'));
    await tester.pumpAndSettle();
    expect(find.text('Групп үүсгэж чадсангүй'), findsOneWidget);
    // The sheet stays open on the root navigator, where a SnackBar would be
    // painted under it: the failure is shown inside the sheet instead.
    expect(
        find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('Групп үүсгэж чадсангүй')),
        findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Destination'), findsNothing);
    expect(
        requests.where((r) =>
            r.method == 'POST' &&
            !r.url.path.contains('/rpc/') &&
            !r.url.path.contains('/auth/')),
        isEmpty);
    succeed = true;
    await tester.tap(find.text('Групп үүсгэх (2)'));
    await tester.pumpAndSettle();
    expect(find.text('Destination'), findsOneWidget);
    expect(requests.where((r) => r.url.path == '/rest/v1/rpc/create_group'),
        hasLength(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Group creation remains valid through a refresh of the same session',
      (tester) async {
    final pending = Completer<void>();
    intercept = (r) async {
      if (_asksWhoIFollow(r)) return _reply(r, [_followed('candidate')]);
      if (r.url.path == '/rest/v1/rpc/create_group') {
        await pending.future;
        return _reply(r, _group);
      }
      return null;
    };
    await mount(tester, const DmListScreen());
    await prepareGroup(tester);
    await tester.tap(find.text('Групп үүсгэх (2)'));
    await tester.pump();
    await Supabase.instance.client.auth.refreshSession();
    await tester.pump();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('Destination'), findsOneWidget);
    expect(requests.where((r) => r.url.path == '/rest/v1/rpc/create_group'),
        hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Closing a pending group sheet does not reopen it on late success',
      (tester) async {
    final pending = Completer<void>();
    intercept = (r) async {
      if (_asksWhoIFollow(r)) return _reply(r, [_followed('candidate')]);
      if (r.url.path == '/rest/v1/rpc/create_group') {
        await pending.future;
        return _reply(r, _group);
      }
      return null;
    };
    await mount(tester, const DmListScreen());
    await prepareGroup(tester);
    await tester.tap(find.text('Групп үүсгэх (2)'));
    await tester.pump();
    Navigator.of(tester.element(find.text('Групп чат үүсгэх'))).pop();
    await tester.pumpAndSettle();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('Destination'), findsNothing);
    expect(find.text('A private message'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
