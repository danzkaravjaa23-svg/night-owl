import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/features/dm/screens/dm_thread_screen.dart';

const _me = '10000000-0000-0000-0000-000000000001';
const _nextAccount = '10000000-0000-0000-0000-000000000002';
const _peer = '10000000-0000-0000-0000-000000000003';
const _nextPeer = '10000000-0000-0000-0000-000000000004';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String account;
  late List<http.Request> requests;
  late Future<http.Response> Function(http.Request) respond;

  http.Response json(http.Request request, Object? body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          request: request, headers: {'content-type': 'application/json'});

  http.Response reply(http.Request request) {
    if (request.url.path.endsWith('/profiles')) {
      final id = request.url.queryParameters['id']!.substring(3);
      return json(request, {'id': id, 'username': 'peer-$id'});
    }
    if (request.url.path.endsWith('/get_relationship')) {
      return json(request, {'dm_state': 'accepted', 'can_view': true});
    }
    if (request.url.path.endsWith('/messages') && request.method == 'GET') {
      return json(request, [
        {
          'id': '30000000-0000-0000-0000-000000000001',
          'sender_id': _peer,
          'receiver_id': account,
          'body': 'private history for $account',
          'created_at': '2026-10-20T00:00:00Z',
        }
      ]);
    }
    return json(request, null);
  }

  Future<void> signIn(String id) async {
    account = id;
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-password');
  }

  Future<ProviderContainer> render(
      WidgetTester tester, StateProvider<String> peer) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    addTearDown(() async => tester.pumpWidget(const SizedBox()));
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: Consumer(builder: (context, ref, _) {
          return DmThreadScreen(
              threadId: ref.watch(peer), replyNote: 'private reply note');
        }))));
    await tester.pumpAndSettle();
    return container;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    account = _me;
    requests = [];
    respond = (r) async => reply(r);
    await Supabase.initialize(
        url: 'https://fixture.example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((request) async {
          requests.add(request);
          if (request.url.path == '/auth/v1/token') {
            final payload = base64Url
                .encode(utf8.encode(jsonEncode({
                  'sub': account,
                  'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
                })))
                .replaceAll('=', '');
            return json(request, {
              'access_token': 'fixture.$payload.fixture',
              'refresh_token': 'fixture-refresh',
              'token_type': 'bearer',
              'expires_in': 3600,
              'user': {
                'id': account,
                'aud': 'authenticated',
                'created_at': '2026-10-20T00:00:00Z'
              },
            });
          }
          return respond(request);
        }));
    await signIn(_me);
    requests.clear();
  });

  tearDown(() async => Supabase.instance.dispose());

  testWidgets('account changes clear private history and composer drafts',
      (tester) async {
    final peer = StateProvider<String>((ref) => _peer);
    await render(tester, peer);
    expect(find.text('private history for $_me'), findsOneWidget);
    await tester.enterText(
        find.byType(TextField).first, 'private account draft');
    await signIn(_nextAccount);
    await tester.pumpAndSettle();
    expect(find.text('private history for $_me'), findsNothing);
    expect(find.text('private history for $_nextAccount'), findsOneWidget);
    expect(find.text('private reply note'), findsNothing);
    expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'sign-out removes history, draft and reply note and stops polling',
      (tester) async {
    await render(tester, StateProvider<String>((ref) => _peer));
    await tester.enterText(
        find.byType(TextField).first, 'private account draft');
    await tester.runAsync(
        () => Supabase.instance.client.auth.signOut(scope: SignOutScope.local));
    await tester.pumpAndSettle();
    expect(find.text('private history for $_me'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('private reply note'), findsNothing);
    final count = requests.length;
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(requests, hasLength(count));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a deleted chat opened from a profile is empty, calls and all',
      (tester) async {
    // Deleted on the 21st: one message and one call are from before.
    Map<String, Object?> call(String id, String at) => {
          'id': id,
          'caller_id': _peer,
          'callee_id': _me,
          'kind': 'audio',
          'status': 'missed',
          'created_at': at,
        };
    final state = Completer<void>();
    var calls = [call('c1', '2026-10-20T10:00:00Z')];
    respond = (r) async {
      if (r.url.path.endsWith('/my_chat_state')) {
        await state.future;
        return json(r, [
          {'partner_id': _peer, 'hidden_at': '2026-10-21T00:00:00Z'}
        ]);
      }
      return r.url.path.endsWith('/calls') ? json(r, calls) : reply(r);
    };
    final peer = StateProvider((_) => _peer);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    addTearDown(() async => tester.pumpWidget(const SizedBox()));
    Widget page() => UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
            home: Consumer(
                builder: (_, ref, __) =>
                    DmThreadScreen(threadId: ref.watch(peer)))));
    await tester.pumpWidget(page());
    // Before the answer about the chat nothing old shows, not for a moment.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('private history'), findsNothing);
      expect(find.text('Аваагүй дуут дуудлага'), findsNothing);
    }
    state.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('private history'), findsNothing);
    expect(find.text('Аваагүй дуут дуудлага'), findsNothing);
    expect(find.text('Яриа эхлүүлээрэй!'), findsOneWidget);

    // A call from after that is there.
    calls = [...calls, call('c2', '2026-10-22T10:00:00Z')];
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(find.text('Аваагүй дуут дуудлага'), findsOneWidget);
  });

  testWidgets('a lost live channel keeps the messages and is joined again',
      (tester) async {
    await render(tester, StateProvider<String>((ref) => _peer));
    int reads() => requests
        .where((r) => r.method == 'GET' && r.url.path.endsWith('/messages'))
        .length;
    expect(reads(), 1);
    // No socket answers in a test: the join is given up after ten seconds.
    await tester.pump(const Duration(seconds: 11));
    expect(find.text('private history for $_me'), findsOneWidget);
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
    expect(find.text('private history for $_me'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a slow answer is waited for although the live channel is lost',
      (tester) async {
    respond = (r) async {
      if (r.method == 'GET' && r.url.path.endsWith('/messages')) {
        await Future<void>.delayed(const Duration(seconds: 20));
      }
      return reply(r);
    };
    await render(tester, StateProvider<String>((ref) => _peer));
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    expect(find.text('private history for $_me'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 20));
  });

  testWidgets('a chat without messages keeps its greeting on a weak signal',
      (tester) async {
    respond = (r) async =>
        r.method == 'GET' && r.url.path.endsWith('/messages')
            ? json(r, [])
            : reply(r);
    await render(tester, StateProvider<String>((ref) => _peer));
    expect(find.text('Яриа эхлүүлээрэй!'), findsOneWidget);
    await tester.pump(const Duration(seconds: 11)); // the join is given up
    expect(find.text('Яриа эхлүүлээрэй!'), findsOneWidget);
    expect(find.text('Мессеж ачаалж чадсангүй'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('words that arrived after the chat was left do not come back',
      (tester) async {
    final answer = Completer<void>();
    var arrived = false;
    respond = (r) async {
      if (r.url.path.endsWith('/send_direct_message')) {
        await answer.future;
        return json(r, null);
      }
      if (arrived && r.method == 'GET' && r.url.path.endsWith('/messages')) {
        return json(r, [
          ...jsonDecode(reply(r).body) as List,
          {
            'id': '30000000-0000-0000-0000-000000000002',
            'sender_id': _me,
            'receiver_id': _peer,
            'body': 'on my way',
            'created_at': '2026-10-20T00:01:00Z',
          }
        ]);
      }
      return reply(r);
    };
    final peer = StateProvider<String>((ref) => _peer);
    await render(tester, peer);
    await tester.enterText(find.byType(TextField).first, 'on my way');
    await tester.pump();
    await tester.tap(find.byTooltip('Мессеж илгээх'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox()); // left while it is on its way
    arrived = true;
    await render(tester, peer);
    expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        isEmpty);
    answer.complete();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a reused thread route starts with its own partner and draft',
      (tester) async {
    final peer = StateProvider<String>((ref) => _peer);
    final container = await render(tester, peer);
    await tester.enterText(find.byType(TextField).first, 'draft for old peer');
    container.read(peer.notifier).state = _nextPeer;
    await tester.pumpAndSettle();
    expect(find.text('peer-$_peer'), findsNothing);
    expect(find.text('peer-$_nextPeer'), findsWidgets);
    expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('late message responses cannot restore another account history',
      (tester) async {
    final held = Completer<http.Response>();
    http.Request? oldRequest;
    respond = (r) async {
      if (r.url.path.endsWith('/messages') &&
          r.method == 'GET' &&
          account == _me) {
        oldRequest = r;
        return held.future;
      }
      return reply(r);
    };
    await render(tester, StateProvider<String>((ref) => _peer));
    expect(oldRequest, isNotNull);
    await signIn(_nextAccount);
    await tester.pumpAndSettle();
    held.complete(json(oldRequest!, [
      {
        'id': '30000000-0000-0000-0000-000000000002',
        'sender_id': _peer,
        'receiver_id': _me,
        'body': 'late private history',
        'created_at': '2026-10-20T00:00:00Z',
      }
    ]));
    await tester.pumpAndSettle();
    expect(find.text('late private history'), findsNothing);
    expect(find.text('private history for $_nextAccount'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a chat is not called restricted before the first answer',
      (tester) async {
    final held = Completer<http.Response>();
    http.Request? asked;
    respond = (r) async {
      if (r.url.path.endsWith('/get_relationship')) {
        asked = r;
        return held.future;
      }
      return reply(r);
    };
    await render(tester, StateProvider<String>((ref) => _peer));
    const restricted = 'Нууцлалын тохиргоогоор мессеж хязгаарлагдсан';
    expect(asked, isNotNull);
    expect(find.text(restricted), findsNothing);
    held.complete(json(asked!, {'dm_state': 'closed', 'can_view': true}));
    await tester.pumpAndSettle();
    expect(find.text(restricted), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('messages are read before I have ever answered', (tester) async {
    respond = (r) async => r.url.path.endsWith('/get_relationship')
        ? json(r, {'dm_state': 'new', 'can_view': true, 'can_message': true})
        : reply(r);
    await render(tester, StateProvider<String>((ref) => _peer));
    expect(
        requests
            .where(
                (r) => r.method == 'PATCH' && r.url.path.endsWith('/messages'))
            .any((r) => jsonDecode(r.body)['is_read'] == true),
        isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('late profile response cannot bring the old peer back',
      (tester) async {
    final held = Completer<http.Response>();
    http.Request? oldRequest;
    respond = (r) async {
      if (r.url.path.endsWith('/profiles') &&
          r.url.queryParameters['id'] == 'eq.$_peer') {
        oldRequest = r;
        return held.future;
      }
      return reply(r);
    };
    final peer = StateProvider<String>((ref) => _peer);
    final container = await render(tester, peer);
    container.read(peer.notifier).state = _nextPeer;
    await tester.pumpAndSettle();
    held.complete(reply(oldRequest!));
    await tester.pumpAndSettle();
    expect(find.text('peer-$_peer'), findsNothing);
    // Asked together with the profile, and not again after its late answer.
    expect(
        requests.where((r) =>
            r.url.path.endsWith('/get_relationship') &&
            jsonDecode(r.body)['p_target'] == _peer),
        hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final change in ['thread', 'account']) {
    testWidgets('late failed send cannot put the old draft into a new $change',
        (tester) async {
      final held = Completer<http.Response>();
      http.Request? sendRequest;
      respond = (r) async {
        if (r.url.path.endsWith('/send_direct_message')) {
          sendRequest = r;
          return held.future;
        }
        return reply(r);
      };
      final peer = StateProvider<String>((ref) => _peer);
      final container = await render(tester, peer);
      await tester.enterText(find.byType(TextField).first, 'old private draft');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
      expect(sendRequest, isNotNull);
      if (change == 'thread') {
        container.read(peer.notifier).state = _nextPeer;
      } else {
        await signIn(_nextAccount);
      }
      await tester.pumpAndSettle();
      held.complete(
          json(sendRequest!, {'code': '42501', 'message': 'Denied'}, 403));
      await tester.pumpAndSettle();
      expect(
          tester
              .widget<TextField>(find.byType(TextField).first)
              .controller!
              .text,
          isEmpty);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('late permission response cannot authorize a different account',
      (tester) async {
    final held = Completer<http.Response>();
    http.Request? oldRequest;
    respond = (r) async {
      if (r.url.path.endsWith('/get_relationship')) {
        if (account == _me) {
          oldRequest = r;
          return held.future;
        }
        return json(r, {'dm_state': 'closed', 'can_view': false});
      }
      return reply(r);
    };
    await render(tester, StateProvider<String>((ref) => _peer));
    await signIn(_nextAccount);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'new account draft');
    held.complete(
        json(oldRequest!, {'dm_state': 'accepted', 'can_view': true}));
    await tester.pumpAndSettle();
    final send = find.byWidgetPredicate((widget) =>
        widget is Semantics && widget.properties.label == 'Мессеж илгээх');
    expect(tester.widget<Semantics>(send).properties.enabled, isFalse);
    expect(find.text('Нууцлалын тохиргоогоор мессеж хязгаарлагдсан'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('same-account session updates preserve the current draft',
      (tester) async {
    await render(tester, StateProvider<String>((ref) => _peer));
    await tester.enterText(find.byType(TextField).first, 'keep my draft');
    await signIn(_me);
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        'keep my draft');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
