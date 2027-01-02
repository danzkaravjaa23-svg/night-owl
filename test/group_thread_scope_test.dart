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
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/constants/stickers.dart';
import 'package:night_owl_ub/core/utils/chat_links.dart';
import 'package:night_owl_ub/features/dm/screens/group_thread_screen.dart';
import 'package:night_owl_ub/features/dm/services/chat_attachments.dart';
import 'package:night_owl_ub/features/dm/services/chat_media.dart';
import 'package:night_owl_ub/features/dm/services/group_states.dart';
import 'package:night_owl_ub/features/dm/services/lost_chat.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_media_preview.dart';
import 'package:night_owl_ub/features/dm/widgets/group_avatar.dart';

const _a = '10000000-0000-4000-8000-000000000001';
const _b = '10000000-0000-4000-8000-000000000002';
const _peer = '10000000-0000-4000-8000-000000000003';
const _group = '20000000-0000-4000-8000-000000000001';
const _other = '20000000-0000-4000-8000-000000000002';

const _poll = '40000000-0000-4000-8000-000000000001';

/// Records without a microphone.
class _Recorder extends VoiceRecorder {
  Object? refusal;
  Duration length = const Duration(seconds: 3);
  int cancelled = 0;
  @override
  bool get available => true;
  @override
  Future<void> start() async {
    if (refusal != null) throw refusal!;
  }

  @override
  Future<double?> level() async => .5;
  @override
  Future<VoiceClip?> stop({bool leaveSession = false}) async =>
      VoiceClip('/fixture/voice.m4a', length);
  @override
  Future<void> cancel() async => cancelled++;
}

/// A 1x1 PNG.
final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

class _Uploads extends ChatMediaPicker {
  bool fail = false;
  Completer<void>? gate; // a file waits for it
  @override
  Future<String> uploadVoice(VoiceClip clip, String ownerId) async {
    if (fail) throw Exception('offline');
    return '$ownerId/1.m4a';
  }

  @override
  Future<Uint8List?> groupPhoto() async => Uint8List(3);
  @override
  Future<List<ChatMediaPick>> gallery({void Function()? onMore}) async =>
      [for (var i = 0; i < 3; i++) ChatMediaPick.photo(_png)];
  @override
  Future<String> uploadPhoto(Uint8List bytes, String ownerId) async {
    await gate?.future;
    if (fail) throw Exception('offline');
    return '$ownerId/3.jpg';
  }

  @override
  Future<String> uploadFile(ChatFile file, String ownerId) async {
    await gate?.future;
    if (fail) throw Exception('offline');
    return '$ownerId/2.pdf';
  }
}

class _Files extends ChatFiles {
  @override
  bool get available => true;
  @override
  Future<ChatFile?> pick() async =>
      const ChatFile(path: '/fixture/menu.pdf', name: 'menu.pdf', size: 9);
}

/// In the bar on top; the name also stands above the first message.
Finder _inBar(String name) => find.descendant(
    of: find.byWidgetPredicate((widget) => widget is PreferredSizeWidget),
    matching: find.text(name));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String account;
  late int login;
  late List<http.Request> requests;
  var groupOwner = _a; // who made the group
  var offline = false; // the sign-in cannot be renewed
  var states = const <String, GroupState>{}; // unread and muted groups
  Future<http.Response?> Function(http.Request)? intercept;

  http.Response json(http.Request r, Object? body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          request: r, headers: {'content-type': 'application/json'});

  List<Map<String, dynamic>> messages(String text) => [
        {
          'id': '30000000-0000-4000-8000-000000000001',
          'group_id': _group,
          'sender_id': _peer,
          'body': text,
          'created_at': '2026-11-03T00:00:00Z',
        }
      ];

  String owner(http.Request r) {
    final token = r.headers['authorization']!.split(' ').last;
    return (jsonDecode(utf8
            .decode(base64Url.decode(base64Url.normalize(token.split('.')[1]))))
        as Map)['sub'] as String;
  }

  Future<void> signIn(String id) async {
    account = id;
    ++login;
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-only');
  }

  Future<ProviderContainer> mount(WidgetTester tester,
      {StateProvider<String>? group,
      Size size = const Size(390, 844),
      double scale = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer(
        overrides: [groupStatesProvider.overrideWith((_) => Stream.value(states))]);
    final selected = group ?? StateProvider<String>((_) => _group);
    final router = GoRouter(initialLocation: '/group', routes: [
      GoRoute(
          path: '/group',
          builder: (_, __) => Consumer(
              builder: (_, ref, __) =>
                  GroupThreadScreen(groupId: ref.watch(selected)))),
      GoRoute(
          path: '/dm', builder: (_, __) => const Scaffold(body: Text('Inbox'))),
    ]);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      router.dispose();
      container.dispose();
    });
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
            routerConfig: router,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                    disableAnimations: true,
                    textScaler: TextScaler.linear(scale)),
                child: child!))));
    await tester.pumpAndSettle();
    return container;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    account = _a;
    login = 0;
    requests = [];
    groupOwner = _a;
    offline = false;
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
            if (offline) throw http.ClientException('offline');
            final payload = base64Url
                .encode(utf8.encode(jsonEncode({
                  'sub': account,
                  'login': login,
                  'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
                })))
                .replaceAll('=', '');
            return json(r, {
              'access_token': 'fixture.$payload.fixture',
              'refresh_token': 'fixture-refresh-$login',
              'token_type': 'bearer',
              'expires_in': 3600,
              'user': {
                'id': account,
                'aud': 'authenticated',
                'created_at': '2026-11-03T00:00:00Z'
              }
            });
          }
          final result = await intercept?.call(r);
          if (result != null) return result;
          if (r.url.path.endsWith('/group_chats')) {
            return json(r, {
              'name': 'Group ${r.url.queryParameters['id']}',
              'created_by': groupOwner
            });
          }
          if (r.url.path.endsWith('/group_members') && r.method == 'GET') {
            return json(r, [
              {
                'user_id': _peer,
                'profiles': {
                  'id': _peer,
                  'username': 'private_member_${owner(r)}',
                }
              }
            ]);
          }
          if (r.url.path.endsWith('/group_messages') && r.method == 'GET') {
            return json(
                r,
                messages(
                    'History ${owner(r)} ${r.url.queryParameters['group_id']}'));
          }
          if (r.url.path.endsWith('/follows')) {
            return json(r, [
              {
                'following_id': _b,
                'profiles': {'id': _b, 'username': 'candidate'}
              }
            ]);
          }
          return json(r, null);
        }));
    await signIn(_a);
    requests.clear();
  });
  tearDown(() async => Supabase.instance.dispose());

  testWidgets('account switch clears group history and draft', (tester) async {
    await mount(tester);
    expect(find.textContaining('History $_a'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'A private draft');
    await signIn(_b);
    await tester.pumpAndSettle();
    expect(find.textContaining('History $_a'), findsNothing);
    expect(find.textContaining('History $_b'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a message row is found again by its id when rows move',
      (tester) async {
    await mount(tester);
    final list = tester.widget<ListView>(find.byType(ListView));
    final rows = list.childrenDelegate as SliverChildBuilderDelegate;
    // The newest message is row 0. Found by id, a row keeps its state (a
    // voice message that is playing) when a new message moves it one place.
    const id = '30000000-0000-4000-8000-000000000001';
    expect(find.byKey(const ValueKey<Object?>(id)), findsOneWidget);
    expect(rows.findChildIndexCallback!(const ValueKey<Object?>(id)), 0);
    expect(
        rows.findChildIndexCallback!(const ValueKey<Object?>('gone')), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the first group chat after the app is opened again loads',
      (tester) async {
    // Opened again while the token is still good, the library reads the saved
    // session twice and announces only the first copy: the current session
    // is then another object than the one in its last event. The page took
    // that for another login and stayed on its skeleton.
    final auth = Supabase.instance.client.auth;
    final before = auth.currentSession!;
    await auth.recoverSession(jsonEncode(before.toJson()));
    expect(identical(auth.currentSession, before), isFalse);
    await mount(tester);
    expect(find.textContaining('History $_a'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'kept draft');
    // A renewal is still the same login, another one still is not.
    await auth.refreshSession();
    await tester.pumpAndSettle();
    expect(find.text('kept draft'), findsOneWidget);
    expect(find.textContaining('History $_a'), findsOneWidget);
    await signIn(_b);
    await tester.pumpAndSettle();
    expect(find.textContaining('History $_a'), findsNothing);
    expect(find.textContaining('History $_b'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fresh login to same owner clears draft, refresh retains it',
      (tester) async {
    await mount(tester);
    await tester.enterText(find.byType(TextField), 'old login draft');
    await Supabase.instance.client.auth.refreshSession();
    await tester.pumpAndSettle();
    expect(find.text('old login draft'), findsOneWidget);
    await signIn(_a);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('somebody who left the group keeps their name in it',
      (tester) async {
    const gone = '10000000-0000-4000-8000-000000000004';
    var membersFail = true;
    intercept = (r) async {
      if (r.method != 'GET') return null;
      if (r.url.path.endsWith('/group_messages')) {
        return json(r, [
          {...messages('I was here').single, 'sender_id': gone}
        ]);
      }
      if (r.url.path.endsWith('/group_members') && membersFail) {
        return json(r, {'message': 'offline'}, 500);
      }
      if (r.url.path.endsWith('/profiles')) {
        return json(r, [
          {'id': gone, 'username': 'old_friend'}
        ]);
      }
      return null;
    };
    await mount(tester);
    // The list of members could not be read: it is asked for again.
    expect(find.text('Гишүүд · харах'), findsOneWidget);
    membersFail = false;
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('1 гишүүн · харах'), findsOneWidget);
    expect(find.text('@old_friend'), findsOneWidget);
    expect(requests.where((r) => r.url.path.endsWith('/profiles')),
        hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('words that were not sent wait in the field of the group',
      (tester) async {
    await mount(tester);
    await tester.enterText(find.byType(TextField), 'half written');
    await tester.tap(find.byTooltip('Буцах'));
    await tester.pumpAndSettle();
    GoRouter.of(tester.element(find.text('Inbox'))).go('/group');
    await tester.pumpAndSettle();
    expect(find.text('half written'), findsOneWidget);
    expect(find.byTooltip('Мессеж илгээх'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a renewal that fails on a weak signal keeps messages and draft',
      (tester) async {
    await mount(tester);
    await tester.enterText(find.byType(TextField), 'half written');
    offline = true;
    final renewal = expectLater(Supabase.instance.client.auth.refreshSession(),
        throwsA(isA<AuthRetryableFetchException>()));
    // The library tries for some twenty seconds before it gives up.
    await tester.pump(const Duration(seconds: 30));
    await renewal;
    await tester.pumpAndSettle();
    expect(find.text('Мессеж үзэхийн тулд нэвтэрнэ үү.'), findsNothing);
    expect(find.textContaining('History $_a'), findsOneWidget);
    expect(find.text('half written'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a lost live channel keeps the messages and is joined again',
      (tester) async {
    await mount(tester);
    int reads() => requests
        .where((r) =>
            r.method == 'GET' && r.url.path.endsWith('/group_messages'))
        .length;
    expect(reads(), 1);
    // No socket answers in a test: the join is given up after ten seconds.
    await tester.pump(const Duration(seconds: 11));
    expect(find.textContaining('History $_a'), findsOneWidget);
    expect(find.text('Мессеж ачаалж чадсангүй'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(reads(), 2);
    // Away and back: joined anew at once.
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(reads(), 3);
    expect(find.textContaining('History $_a'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a slow answer is waited for although the live channel is lost',
      (tester) async {
    intercept = (r) async {
      if (r.method == 'GET' && r.url.path.endsWith('/group_messages')) {
        await Future<void>.delayed(const Duration(seconds: 20));
      }
      return null;
    };
    await mount(tester);
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    expect(find.textContaining('History $_a'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 20));
  });

  testWidgets('reused group route cannot reuse another group draft or history',
      (tester) async {
    final group = StateProvider<String>((_) => _group);
    final container = await mount(tester, group: group);
    await tester.enterText(find.byType(TextField), 'first group draft');
    container.read(group.notifier).state = _other;
    await tester.pumpAndSettle();
    expect(find.textContaining('eq.$_group'), findsNothing);
    expect(find.textContaining('eq.$_other'), findsWidgets);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signout removes history and composer and stops subscription',
      (tester) async {
    await mount(tester);
    await tester.enterText(find.byType(TextField), 'private draft');
    await tester.runAsync(
        () => Supabase.instance.client.auth.signOut(scope: SignOutScope.local));
    await tester.pumpAndSettle();
    expect(find.textContaining('History'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Мессеж үзэхийн тулд нэвтэрнэ үү.'), findsOneWidget);
    final count = requests.length;
    await tester.pump(const Duration(seconds: 16));
    expect(requests.length, count);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a pending send leaves the field open; failure keeps the text',
      (tester) async {
    final held = Completer<http.Response>();
    http.Request? send;
    intercept = (r) async {
      if (r.method == 'POST' && r.url.path.endsWith('/group_messages')) {
        send = r;
        return held.future;
      }
      return null;
    };
    await mount(tester);
    await tester.enterText(find.byType(TextField), 'keep this message');
    await tester.pump();
    await tester.tap(find.byTooltip('Мессеж илгээх'));
    await tester.pump();
    expect(send, isNotNull);
    // The field stays open, so the keyboard does not go down on each send.
    expect(tester.widget<TextField>(find.byType(TextField)).enabled,
        isNot(isFalse));
    expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue);
    expect(find.text('keep this message'), findsOneWidget);
    held.complete(json(send!, {'message': 'fixture denied'}, 403));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).enabled,
        isNot(isFalse));
    expect(find.text('keep this message'), findsOneWidget);
    expect(
        requests.where((r) =>
            r.method == 'POST' && r.url.path.endsWith('/group_messages')),
        hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('late send failure cannot restore draft in next account',
      (tester) async {
    final held = Completer<http.Response>();
    http.Request? send;
    intercept = (r) async {
      if (r.method == 'POST' && r.url.path.endsWith('/group_messages')) {
        send = r;
        return held.future;
      }
      return null;
    };
    await mount(tester);
    await tester.enterText(find.byType(TextField), 'A only');
    await tester.pump();
    await tester.tap(find.byTooltip('Мессеж илгээх'));
    await tester.pump();
    await signIn(_b);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'B only');
    held.complete(json(send!, {'message': 'late fixture failure'}, 403));
    await tester.pumpAndSettle();
    expect(find.text('A only'), findsNothing);
    expect(find.text('B only'), findsOneWidget);
    expect(find.text('Илгээж чадсангүй. Дахин оролдоно уу.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('member modal hides previous-account names on switch',
      (tester) async {
    await mount(tester);
    await tester.tap(_inBar('Group eq.$_group'));
    await tester.pumpAndSettle();
    expect(find.text('@private_member_$_a'), findsWidgets);
    await signIn(_b);
    await tester.pumpAndSettle();
    expect(find.text('@private_member_$_a'), findsNothing);
    expect(find.text('Гишүүн нэмэх'), findsNothing);
    expect(find.text('Нэвтрэх хаяг өөрчлөгдсөн байна.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('only the one who made the group is offered to add members',
      (tester) async {
    groupOwner = _b;
    await mount(tester);
    await tester.tap(_inBar('Group eq.$_group'));
    await tester.pumpAndSettle();
    expect(find.text('Группээс гарах'), findsOneWidget);
    expect(find.text('Гишүүн нэмэх'), findsNothing);
  });

  testWidgets('adding people: who does not follow me is asked first',
      (tester) async {
    intercept = (r) async {
      if (r.url.path.endsWith('/rpc/add_group_members')) {
        return json(r, {'added': 0, 'invited': 1});
      }
      if (r.url.path.endsWith('/rpc/group_invited')) {
        return json(r, [
          {'user_id': _other, 'username': 'asked', 'full_name': null}
        ]);
      }
      return null;
    };
    await mount(tester);
    await tester.tap(_inBar('Group eq.$_group'));
    await tester.pumpAndSettle();
    // The maker sees whom they wait for, below the members.
    expect(find.text('@asked'), findsOneWidget);
    expect(find.text('Урилга илгээсэн'), findsOneWidget);
    await tester.tap(find.text('Гишүүн нэмэх'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('@candidate'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Нэмэх (1)'));
    await tester.pumpAndSettle();
    expect(
        find.text('Урилга илгээлээ. Зөвшөөрвөл группт орно.'), findsOneWidget);
    final sent = requests
        .lastWhere((r) => r.url.path.endsWith('/rpc/add_group_members'));
    expect(jsonDecode(sent.body), {
      'p_group': _group,
      'p_user_ids': [_b]
    });
    // The server decides who joins: the app writes no member itself.
    expect(
        requests.where(
            (r) => r.method == 'POST' && r.url.path.endsWith('/group_members')),
        isEmpty);
  });

  testWidgets('a member who did not make the group sees no invitations',
      (tester) async {
    groupOwner = _b;
    await mount(tester);
    await tester.tap(_inBar('Group eq.$_group'));
    await tester.pumpAndSettle();
    expect(find.text('Урилга илгээсэн'), findsNothing);
    expect(requests.where((r) => r.url.path.endsWith('/rpc/group_invited')),
        isEmpty);
  });

  testWidgets('a long chat opens at the newest message and stays there',
      (tester) async {
    // Small rows: a big answer is read on another thread, which a widget
    // test does not wait for.
    final history = [
      for (var i = 0; i < 40; i++)
        {
          'id': '30000000-0000-4000-8000-0000000000${10 + i}',
          'sender_id': i.isEven ? _peer : _a,
          'body': 'message $i',
          'created_at': DateTime.utc(2026, 11, 3, 0, 0, i).toIso8601String(),
        }
    ];
    intercept = (r) async =>
        r.url.path.endsWith('/group_messages') ? json(r, history) : null;
    await mount(tester);
    final rows = find.textContaining(RegExp(r'^message \d+'));
    String newest() => tester.widget<Text>(rows.first).data!.split(' ')[1];
    final bottom = tester.getBottomLeft(rows.first).dy;
    expect(newest(), '39');
    expect(bottom, lessThan(tester.getTopLeft(find.byType(TextField)).dy));
    // The keyboard comes up: the newest message is still above the field.
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(newest(), '39');
    expect(tester.getBottomLeft(rows.first).dy, closeTo(bottom - 300, 40));
    expect(tester.takeException(), isNull);
  });

  testWidgets('member picker cannot submit selection after switching accounts',
      (tester) async {
    await mount(tester);
    await tester.tap(_inBar('Group eq.$_group'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Гишүүн нэмэх'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('@candidate'));
    await tester.pumpAndSettle();
    expect(find.text('Нэмэх (1)'), findsOneWidget);
    await signIn(_b);
    await tester.pumpAndSettle();
    expect(find.text('Нэмэх (1)'), findsNothing);
    expect(find.text('@candidate'), findsNothing);
    expect(
        requests.where(
            (r) => r.method == 'POST' && r.url.path.endsWith('/group_members')),
        isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('old leave confirmation cannot leave using a new account',
      (tester) async {
    await mount(tester);
    await tester.tap(_inBar('Group eq.$_group'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Группээс гарах'));
    await tester.pumpAndSettle();
    await signIn(_b);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Гарах'));
    await tester.pumpAndSettle();
    expect(requests.where((r) => r.method == 'DELETE'), isEmpty);
    expect(find.textContaining('History $_b'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('direct-link back opens inbox without navigation exception',
      (tester) async {
    await mount(tester);
    await tester.tap(find.byTooltip('Буцах'));
    await tester.pumpAndSettle();
    expect(find.text('Inbox'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('stalled send restores controls and reports uncertain result',
      (tester) async {
    final held = Completer<http.Response>();
    http.Request? send;
    intercept = (r) async {
      if (r.method == 'POST' && r.url.path.endsWith('/group_messages')) {
        send = r;
        return held.future;
      }
      return null;
    };
    await mount(tester);
    await tester.enterText(find.byType(TextField), 'uncertain message');
    await tester.pump();
    await tester.tap(find.byTooltip('Мессеж илгээх'));
    await tester.pump();
    expect(send, isNotNull);
    await tester.pump(const Duration(seconds: 21));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).enabled,
        isNot(isFalse));
    expect(find.text('uncertain message'), findsOneWidget);
    expect(find.textContaining('Илгээсэн эсэхийг баталж чадсангүй.'),
        findsOneWidget);
    held.complete(json(send!, null));
    await tester.pumpAndSettle();
    expect(find.text('uncertain message'), findsOneWidget);
    expect(
        requests.where((r) =>
            r.method == 'POST' && r.url.path.endsWith('/group_messages')),
        hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('small viewport with large text retains reachable group composer',
      (tester) async {
    await mount(tester, size: const Size(320, 640), scale: 1.5);
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(_inBar('Group eq.$_group'));
    await tester.pumpAndSettle();
    expect(find.text('Группээс гарах'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Map<String, dynamic> message(String body, Map<String, Object?> more) => {
        'id': '30000000-0000-4000-8000-000000000009',
        'group_id': _group,
        'sender_id': _peer,
        'body': body,
        'created_at': '2026-11-03T00:00:00Z',
        ...more,
      };

  Iterable<Map<String, dynamic>> sentMessages() => requests
      .where(
          (r) => r.method == 'POST' && r.url.path.endsWith('/group_messages'))
      .map((r) => jsonDecode(r.body) as Map<String, dynamic>);

  testWidgets('the maker takes a member out after a yes; others cannot',
      (tester) async {
    Map? asked;
    intercept = (r) async {
      if (r.url.path.endsWith('/rpc/remove_group_member')) {
        asked = jsonDecode(r.body) as Map;
        return json(r, null);
      }
      return null;
    };
    await mount(tester);
    Future<void> open() async {
      await tester.tap(find.byTooltip('Гишүүд'));
      await tester.pumpAndSettle();
    }

    final remove = find.byKey(const ValueKey('group-remove-$_peer'));
    await open();
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Болих'));
    await tester.pumpAndSettle();
    expect(asked, isNull);
    await open();
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-remove-confirm')));
    await tester.pumpAndSettle();
    expect(asked, {'p_group': _group, 'p_user': _peer});

    groupOwner = _peer;
    await tester.pumpWidget(const SizedBox());
    await mount(tester);
    await open();
    expect(remove, findsNothing);
    expect(find.byKey(const ValueKey('group-photo')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the maker gives the group a picture from my own folder',
      (tester) async {
    final before = ChatMediaPicker.instance;
    addTearDown(() => ChatMediaPicker.instance = before);
    ChatMediaPicker.instance = _Uploads();
    Map? saved;
    intercept = (r) async {
      if (r.url.path.endsWith('/rpc/set_group_photo')) {
        saved = jsonDecode(r.body) as Map;
        return json(r, null);
      }
      return null;
    };
    await mount(tester);
    GroupAvatar shown() => tester.widget(find.byType(GroupAvatar).first);
    expect(shown().photo, isNull);
    await tester.tap(find.byTooltip('Гишүүд'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-photo')));
    await tester.pumpAndSettle();
    expect(saved, {'p_group': _group, 'p_path': '$_a/3.jpg'});
    expect(shown().photo, '$_a/3.jpg');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('who has seen my message stands under it, and says who',
      (tester) async {
    intercept = (r) async {
      if (r.url.path.endsWith('/rpc/group_seen')) {
        return json(r, [
          {'user_id': _peer, 'read_at': '2026-11-03T00:02:00Z'},
          // Has not come back since before it was written.
          {'user_id': _b, 'read_at': '2026-11-02T00:00:00Z'},
        ]);
      }
      return r.url.path.endsWith('/group_messages') && r.method == 'GET'
          ? json(r, [
              message('Sugar', {'sender_id': _a}),
            ])
          : null;
    };
    await mount(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('private_member_$_a үзсэн'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('group-seen')));
    await tester.pumpAndSettle();
    expect(find.text('Үзсэн'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('@ writes the username, also of somebody shown by their name',
      (tester) async {
    intercept = (r) async =>
        r.url.path.endsWith('/group_members') && r.method == 'GET'
            ? json(r, [
                {
                  'user_id': _peer,
                  'profiles': {
                    'id': _peer,
                    'username': 'owl5pe82a6',
                    'full_name': 'Болд Б',
                  }
                }
              ])
            : null;
    await mount(tester);
    await tester.enterText(find.byType(TextField), '@owl');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tag-suggestion-@owl5pe82a6')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '@owl5pe82a6 ');
  });

  testWidgets('@ offers the members of the group and nobody else',
      (tester) async {
    await mount(tester);
    await tester.enterText(find.byType(TextField), 'hey @priv');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(requests.where((r) => r.url.path.contains('search')), isEmpty);
    await tester.tap(find.textContaining('private_member_$_a').last);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'hey @private_member_$_a ');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a group message is answered, reacted to and taken back',
      (tester) async {
    const mine = '30000000-0000-4000-8000-000000000010';
    const theirs = '30000000-0000-4000-8000-000000000011';
    final calls = <(String, Map)>[];
    intercept = (r) async {
      final name = r.url.pathSegments.last;
      if (name == 'group_messages' && r.method == 'GET') {
        return json(r, [
          message('Where tonight?', {
            'id': theirs,
            'reactions': {_peer: '😂'},
          }),
          message('Sugar', {
            'id': mine,
            'sender_id': _a,
            'reply_to': theirs,
            'created_at': '2026-11-03T00:01:00Z'
          }),
        ]);
      }
      if (r.method != 'POST') return null;
      if (name.startsWith('rpc') || r.url.path.contains('/rpc/')) {
        calls.add((name, jsonDecode(r.body) as Map));
        if (name == 'react_to_group_message') {
          return json(r, {_peer: '😂', _a: '❤️'});
        }
        return json(r, null);
      }
      if (name == 'group_messages') {
        calls.add((name, jsonDecode(r.body) as Map));
        return json(r, null, 201);
      }
      return null;
    };
    await mount(tester);
    await tester.pump(const Duration(milliseconds: 50));
    // Seen: the server is told, once.
    expect(calls.where((c) => c.$1 == 'read_group'), hasLength(1));
    // What was answered stands over the answer, with the name of its writer.
    expect(find.textContaining(': Where tonight?'), findsOneWidget);

    final question = find.text('Where tonight?', findRichText: true);
    await tester.tap(question);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(question);
    await tester.pumpAndSettle();
    expect(calls.last.$1, 'react_to_group_message');
    expect(calls.last.$2, {'p_message': theirs, 'p_emoji': '❤️'});
    expect(find.text('😂 ❤️'), findsOneWidget);

    // Pulled to the right: answered.
    await tester.drag(question, const Offset(120, 0));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reply-preview')), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'At nine');
    await tester.pump();
    await tester.tap(find.byTooltip('Мессеж илгээх'));
    await tester.pumpAndSettle();
    expect(calls.last.$1, 'group_messages');
    expect(calls.last.$2['reply_to'], theirs);
    expect(find.byKey(const ValueKey('reply-preview')), findsNothing);

    await tester.longPress(find.text('Sugar', findRichText: true));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('unsend-message')));
    await tester.pumpAndSettle();
    expect(calls.last.$1, 'unsend_group_message');
    expect(calls.last.$2, {'p_message': mine});
    expect(find.text('Sugar', findRichText: true), findsNothing);
    expect(find.text('Мессеж устсан'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the maker names a group, anybody quiets it', (tester) async {
    final calls = <(String, Map)>[];
    states = {_group: (unread: 0, muted: false, spam: false)};
    addTearDown(() => states = const {});
    intercept = (r) async {
      if (!r.url.path.contains('/rpc/')) return null;
      calls.add((r.url.pathSegments.last, jsonDecode(r.body) as Map));
      return json(r, null);
    };
    await mount(tester);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byTooltip('Гишүүд'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-mute')));
    await tester.pumpAndSettle();
    expect(calls.last.$1, 'mute_group');
    expect(calls.last.$2, {'p_group': _group, 'p_muted': true});
    await tester.tap(find.byKey(const ValueKey('group-rename')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('group-name')), '  Friday owls ');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('group-name-save')));
    await tester.pumpAndSettle();
    expect(calls.last.$1, 'rename_group');
    expect(calls.last.$2, {'p_group': _group, 'p_name': 'Friday owls'});
    expect(_inBar('Friday owls'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a link opens with a tap; words are copied from a small menu',
      (tester) async {
    final opened = <Uri>[];
    final before = openExternalLink;
    openExternalLink = (uri) async {
      opened.add(uri);
      return true;
    };
    addTearDown(() => openExternalLink = before);
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    intercept = (r) async =>
        r.url.path.endsWith('/group_messages') && r.method == 'GET'
            ? json(r, [
                message('look instagram.com/p/xyz', {}),
                message('my own words', {
                  'id': '30000000-0000-4000-8000-000000000010',
                  'sender_id': _a,
                  'created_at': '2026-11-03T00:01:00Z'
                }),
              ])
            : null;
    await mount(tester);
    final link =
        find.textContaining('instagram.com/p/xyz', findRichText: true);
    await tester.tap(link);
    // Until it is sure that no second tap (a heart) follows.
    await tester.pump(const Duration(milliseconds: 350));
    expect(opened, [Uri.parse('https://instagram.com/p/xyz')]);

    // My own message: copied, nothing to report.
    await tester.longPress(find.text('my own words'));
    await tester.pumpAndSettle();
    expect(find.text('Мессежийг мэдээлэх'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('copy-message')));
    await tester.pumpAndSettle();
    expect(copied, 'my own words');

    await tester.longPress(link);
    await tester.pumpAndSettle();
    expect(find.text('Хуулах'), findsOneWidget);
    expect(find.text('Мессежийг мэдээлэх'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a poll shows its votes; mine is counted and taken back',
      (tester) async {
    var mine = <int>[];
    final votes = <Object?>[];
    Map<String, dynamic> state() => {
          'id': _poll,
          'question': 'Where?',
          'options': ['Sugar', 'Moon'],
          'multiple': false,
          'closed': false,
          'mine_to_close': false,
          'counts': [1 + (mine.contains(0) ? 1 : 0), mine.contains(1) ? 1 : 0],
          'mine': mine,
          'voters': 1 + (mine.isEmpty ? 0 : 1),
        };
    intercept = (r) async {
      if (r.url.path.endsWith('/group_messages') && r.method == 'GET') {
        return json(r, [
          message('📊 Where?', {'poll_id': _poll, 'poll_version': 1})
        ]);
      }
      if (r.url.path.endsWith('/rpc/group_polls_state')) {
        return json(r, [state()]);
      }
      if (r.url.path.endsWith('/rpc/vote_group_poll')) {
        final body = jsonDecode(r.body) as Map;
        votes.add(body['p_options']);
        mine = (body['p_options'] as List).cast<int>();
        return json(r, state());
      }
      return null;
    };
    await mount(tester);
    expect(find.text('Where?'), findsOneWidget);
    expect(find.text('1 хүн санал өгсөн'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('poll-option-1')));
    await tester.pumpAndSettle();
    expect(find.text('2 хүн санал өгсөн'), findsOneWidget);
    // One answer only: the vote moves.
    await tester.tap(find.byKey(const ValueKey('poll-option-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('poll-option-0')));
    await tester.pumpAndSettle();
    expect(votes, [
      [1],
      [0],
      <int>[]
    ]);
    expect(find.text('1 хүн санал өгсөн'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a vote that fails is taken off again', (tester) async {
    intercept = (r) async {
      if (r.url.path.endsWith('/group_messages') && r.method == 'GET') {
        return json(r, [
          message('📊 Where?', {'poll_id': _poll, 'poll_version': 0})
        ]);
      }
      if (r.url.path.endsWith('/rpc/group_polls_state')) {
        return json(r, [
          {
            'id': _poll,
            'question': 'Where?',
            'options': ['Sugar', 'Moon'],
            'counts': [0, 0],
            'mine': <int>[],
            'voters': 0,
          }
        ]);
      }
      if (r.url.path.endsWith('/rpc/vote_group_poll')) {
        return json(r, {'message': 'Poll closed', 'code': '22023'}, 400);
      }
      return null;
    };
    await mount(tester);
    await tester.tap(find.byKey(const ValueKey('poll-option-1')));
    await tester.pumpAndSettle();
    expect(find.text('0 хүн санал өгсөн'), findsOneWidget);
    expect(find.textContaining('Санал өгч чадсангүй'), findsOneWidget);
  });

  testWidgets('a poll is written in the sheet and sent', (tester) async {
    Map? sent;
    intercept = (r) async {
      if (r.url.path.endsWith('/rpc/create_group_poll')) {
        sent = jsonDecode(r.body) as Map;
        return json(r, _poll);
      }
      return null;
    };
    await mount(tester);
    await tester.tap(find.byKey(const ValueKey('chat-attach')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('attach-poll')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('poll-question')), 'Where?');
    await tester.enterText(
        find.byKey(const ValueKey('poll-choice-0')), 'Sugar');
    // Two answers are needed, and not the same one twice.
    await tester.tap(find.byKey(const ValueKey('poll-send')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('poll-choice-1')), 'sugar');
    await tester.pumpAndSettle();
    expect(find.text('Ижил хариулт байна.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('poll-send')));
    await tester.pumpAndSettle();
    expect(sent, isNull);
    await tester.enterText(find.byKey(const ValueKey('poll-choice-1')), 'Moon');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('poll-choice-2')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('poll-send')));
    await tester.pumpAndSettle();
    expect(sent, {
      'p_group': _group,
      'p_question': 'Where?',
      'p_options': ['Sugar', 'Moon'],
      'p_multiple': false,
    });
    expect(tester.takeException(), isNull);
  });

  Future<void> writePoll(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('chat-attach')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('attach-poll')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('poll-question')), 'Where?');
    await tester.enterText(
        find.byKey(const ValueKey('poll-choice-0')), 'Sugar');
    await tester.enterText(find.byKey(const ValueKey('poll-choice-1')), 'Moon');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('poll-send')));
    await tester.pumpAndSettle();
  }

  testWidgets('a group has the emoji, the stickers and the photos of a chat',
      (tester) async {
    await mount(tester);
    expect(find.byKey(const ValueKey('chat-photo')), findsOneWidget);
    await tester.tap(find.byTooltip('Emoji / Sticker'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('😀'));
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text, '😀');
    await tester.tap(find.text('Owl'));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(ValueKey('owl-sticker-${kOwlStickers.first}')));
    await tester.pumpAndSettle();
    final sent = requests.lastWhere((r) =>
        r.method == 'POST' && r.url.path.endsWith('/group_messages'));
    expect(jsonDecode(sent.body)['body'], kOwlStickers.first);
    // The words being written are not touched by a sticker.
    expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text, '😀');
    // A tap beside the messages puts the panel away.
    await tester.tapAt(const Offset(8, 200));
    await tester.pumpAndSettle();
    expect(find.text('Owl'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a photo taken while Android closed the app opens in its group',
      (tester) async {
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const Scaffold()),
      GoRoute(
          path: '/group/:id',
          builder: (_, state) =>
              GroupThreadScreen(groupId: state.pathParameters['id']!)),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(overrides: [
      groupStatesProvider.overrideWith((_) => Stream.value(states))
    ], child: MaterialApp.router(routerConfig: router)));
    unawaited(openLostChat(router, _a, (
      kind: 'group:$_group',
      note: {'text': 'tonight'},
      files: [XFile.fromData(_png, path: '/cache/photo.jpg')],
    )));
    // The preview decodes the picture off the test clock: pump by hand.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.byType(ChatMediaPreview), findsOneWidget);
    await tester.tap(find.byTooltip('Болих'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'tonight');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a poll that was begun waits for the next time', (tester) async {
    intercept = (r) async => r.url.path.endsWith('/rpc/create_group_poll')
        ? json(r, _poll)
        : null;
    Future<void> open() async {
      await tester.tap(find.byKey(const ValueKey('chat-attach')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('attach-poll')));
      await tester.pumpAndSettle();
    }

    await mount(tester);
    await open();
    await tester.enterText(
        find.byKey(const ValueKey('poll-question')), 'Where?');
    await tester.enterText(find.byKey(const ValueKey('poll-choice-0')), 'Moon');
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('poll-question')), findsNothing);
    await open();
    expect(find.text('Where?'), findsOneWidget);
    expect(find.text('Moon'), findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey('poll-choice-1')), 'Sugar');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('poll-send')));
    await tester.pumpAndSettle();
    // Sent: the next one begins empty.
    await open();
    expect(find.text('Moon'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a poll that could not be sent comes back as it was written',
      (tester) async {
    var fail = true;
    Map? sent;
    intercept = (r) async {
      if (!r.url.path.endsWith('/rpc/create_group_poll')) return null;
      if (fail) return json(r, {'message': 'offline'}, 500);
      sent = jsonDecode(r.body) as Map;
      return json(r, _poll);
    };
    await mount(tester);
    await writePoll(tester);
    expect(find.text('Санал асуулга илгээж чадсангүй. Дахин оролдоно уу.'),
        findsOneWidget);
    expect(find.text('Where?'), findsOneWidget);
    expect(sent, isNull);
    fail = false;
    await tester.tap(find.byKey(const ValueKey('poll-send')));
    await tester.pumpAndSettle();
    expect(sent?['p_options'], ['Sugar', 'Moon']);
    expect(find.byKey(const ValueKey('poll-send')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  group('voice messages and files', () {
    late _Recorder recorder;
    late _Uploads uploads;
    setUp(() {
      VoiceRecorder.instance = recorder = _Recorder();
      ChatMediaPicker.instance = uploads = _Uploads();
      ChatFiles.instance = _Files();
    });
    tearDown(() {
      VoiceRecorder.instance = const VoiceRecorder();
      ChatMediaPicker.instance = const ChatMediaPicker();
      ChatFiles.instance = const ChatFiles();
    });

    Future<void> record(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('voice-start')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('the microphone gives way to Send once something is written',
        (tester) async {
      await mount(tester);
      expect(find.byKey(const ValueKey('voice-start')), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pump();
      expect(find.byKey(const ValueKey('voice-start')), findsNothing);
      expect(find.byTooltip('Мессеж илгээх'), findsOneWidget);
    });

    testWidgets('a voice message is recorded and sent', (tester) async {
      await mount(tester);
      await record(tester);
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.byKey(const ValueKey('voice-send')));
      await tester.pumpAndSettle();
      expect(sentMessages().single, {
        'group_id': _group,
        'sender_id': _a,
        'body': '🎤 Дуут мессеж · 0:03',
        'media_path': '$_a/1.m4a',
      });
      expect(find.byType(TextField), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a failed voice message waits for another try', (tester) async {
      uploads.fail = true;
      await mount(tester);
      await record(tester);
      await tester.tap(find.byKey(const ValueKey('voice-send')));
      await tester.pumpAndSettle();
      expect(sentMessages(), isEmpty);
      expect(find.text('0:03'), findsOneWidget);
      uploads.fail = false;
      // The notice lies over the composer for a moment.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('voice-send')));
      await tester.pumpAndSettle();
      expect(sentMessages(), hasLength(1));
    });

    testWidgets('thrown away, too short or refused: nothing is sent',
        (tester) async {
      await mount(tester);
      await record(tester);
      await tester.tap(find.byKey(const ValueKey('voice-cancel')));
      await tester.pumpAndSettle();
      expect(recorder.cancelled, 1);
      recorder.length = const Duration(milliseconds: 200);
      await record(tester);
      await tester.tap(find.byKey(const ValueKey('voice-send')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Хэт богино'), findsOneWidget);
      recorder.refusal = const VoiceNotAllowed();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('voice-start')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Микрофоны зөвшөөрөл алга'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(sentMessages(), isEmpty);
    });

    testWidgets('leaving the chat asks before a recording is thrown away',
        (tester) async {
      await mount(tester);
      await tester.tap(find.byTooltip('Emoji / Sticker'));
      await tester.pumpAndSettle();
      await record(tester);
      await tester.tap(find.byTooltip('Буцах'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Болих'));
      await tester.pumpAndSettle();
      expect(find.text('0:03'), findsOneWidget);
      await tester.tap(find.byTooltip('Буцах'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('voice-delete')));
      await tester.pumpAndSettle();
      // The panel that was open before does not come back.
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Sticker'), findsNothing);
      expect(recorder.cancelled, 0);

      // The chat can also be taken away without a question.
      await record(tester);
      await tester.pumpWidget(const SizedBox());
      expect(recorder.cancelled, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a file is sent under its own name', (tester) async {
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('chat-attach')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('attach-file')));
      await tester.pumpAndSettle();
      expect(sentMessages().single['body'], '📎 menu.pdf');
      expect(sentMessages().single['media_path'], '$_a/2.pdf');
    });

    testWidgets('a file or a poll that may have arrived is not called unsent',
        (tester) async {
      final held = Completer<void>();
      final posts = <String>[];
      intercept = (r) async {
        if (r.method != 'POST') return null;
        final what = r.url.pathSegments.last;
        if (what != 'group_messages' && what != 'create_group_poll') {
          return null;
        }
        posts.add(what);
        await held.future;
        return json(r, null);
      };
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('chat-attach')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('attach-file')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(seconds: 21));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(MaybeSent.text), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      await writePoll(tester);
      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();
      expect(find.text(MaybeSent.text), findsOneWidget);
      expect(find.byKey(const ValueKey('poll-question')), findsNothing);
      expect(posts, ['group_messages', 'create_group_poll']);
      held.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    /// Sends a file and goes back to the list while it is being uploaded.
    Future<void> sendAndLeave(WidgetTester tester) async {
      uploads.gate = Completer<void>();
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('chat-attach')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('attach-file')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byTooltip('Буцах'));
      await tester.pumpAndSettle();
      expect(find.text('Inbox'), findsOneWidget);
      expect(sentMessages(), isEmpty);
      uploads.gate!.complete();
      await tester.pumpAndSettle();
    }

    testWidgets('a file is sent although the group was left meanwhile',
        (tester) async {
      await sendAndLeave(tester);
      expect(sentMessages().single['media_path'], '$_a/2.pdf');
      expect(tester.takeException(), isNull);
    });

    testWidgets('photos chosen together all go, also when the group is left',
        (tester) async {
      uploads.gate = Completer<void>();
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('chat-photo')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(
          find.byKey(const ValueKey('chat-preview-caption')), 'tonight');
      await tester.tap(find.byKey(const ValueKey('chat-preview-send')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byTooltip('Буцах'));
      await tester.pumpAndSettle();
      expect(sentMessages(), isEmpty);
      uploads.gate!.complete();
      await tester.pumpAndSettle();
      expect([for (final sent in sentMessages()) sent['body']],
          [chatPhotoLabel, chatPhotoLabel, 'tonight']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('photos that fail after the group was left are counted',
        (tester) async {
      uploads
        ..gate = Completer<void>()
        ..fail = true;
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('chat-photo')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('chat-preview-send')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byTooltip('Буцах'));
      await tester.pumpAndSettle();
      uploads.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Илгээгдээгүй зураг, бичлэг: 3'), findsOneWidget);
      expect(find.text('Илгээж чадсангүй. Дахин оролдоно уу.'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a file that fails after the group was left says so',
        (tester) async {
      uploads.fail = true;
      await sendAndLeave(tester);
      expect(sentMessages(), isEmpty);
      expect(find.text('Илгээж чадсангүй. Дахин оролдоно уу.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('received voice messages and files are shown as such',
        (tester) async {
      intercept = (r) async => r.url.path.endsWith('/group_messages') &&
              r.method == 'GET'
          ? json(r, [
              message('🎤 Дуут мессеж · 1:05', {'media_path': '$_peer/5.m4a'}),
              message('📎 menu.jpg', {
                'id': '30000000-0000-4000-8000-000000000010',
                'media_path': '$_peer/6.pdf'
              }),
            ])
          : null;
      await mount(tester);
      expect(find.byKey(const ValueKey('voice-message')), findsOneWidget);
      expect(find.text('1:05'), findsOneWidget);
      expect(find.text('menu.jpg.pdf'), findsOneWidget);
      expect(find.textContaining('🎤'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
