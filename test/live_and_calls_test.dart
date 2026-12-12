import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/services/push_service.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/calls/screens/call_screen.dart';
import 'package:night_owl_ub/features/calls/widgets/incoming_call_watcher.dart';
import 'package:night_owl_ub/features/feed/widgets/live_story_bar.dart';
import 'package:night_owl_ub/features/live/providers/live_provider.dart';
import 'package:night_owl_ub/features/live/screens/live_host_screen.dart';
import 'package:night_owl_ub/features/live/screens/live_viewer_screen.dart';
import 'package:night_owl_ub/features/live/services/media_service.dart';
import 'package:night_owl_ub/features/live/widgets/live_comments.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _me = '10000000-0000-0000-0000-000000000001';
const _peer = '20000000-0000-0000-0000-000000000002';
const _call = '30000000-0000-0000-0000-000000000003';
const _live = '40000000-0000-0000-0000-000000000004';

class _Media extends MediaService {
  bool allowedLive = false;
  int followers = 42;
  Object? grantError = const MediaFailure(
      'Live болон дуудлага серверт хараахан идэвхжээгүй байна.');
  Completer<MediaGrant>? grantHold;
  final calls = <String>[];
  final status = StreamController<CallInfo>.broadcast();
  Object? startCallError;

  @override
  Future<bool> canGoLive() async => allowedLive;
  @override
  Future<int> followerCount(String userId) async => followers;
  @override
  Future<MediaGrant> grant(String kind, String id) async {
    calls.add('grant $kind $id');
    if (grantHold != null) return grantHold!.future;
    throw grantError!;
  }

  @override
  Future<String> startCall(String calleeId, {required bool video}) async {
    calls.add('start $calleeId video=$video');
    if (startCallError != null) throw startCallError!;
    return _call;
  }

  @override
  Future<void> answerCall(String callId, {required bool accept}) async =>
      calls.add('answer $callId $accept');
  @override
  Future<void> endCall(String callId, {bool missed = false}) async =>
      calls.add('end $callId missed=$missed');
  @override
  Stream<CallInfo> watchCall(String callId) => status.stream;

  // Incoming calls: each join is recorded, and its status is driven by hand.
  int joins = 0, leaves = 0, lookups = 0;
  CallInfo? ringing;
  void Function(RealtimeSubscribeStatus)? channelStatus;
  void Function(CallInfo)? onIncoming;

  @override
  RealtimeChannel listenIncoming(String me, void Function(CallInfo) onCall,
      {void Function(RealtimeSubscribeStatus status)? onStatus}) {
    joins++;
    channelStatus = onStatus;
    onIncoming = onCall;
    return Supabase.instance.client.channel('calls-test-$joins');
  }

  @override
  Future<void> stopListening(RealtimeChannel channel) async => leaves++;

  @override
  Future<CallInfo?> ringingForMe(String me) async {
    lookups++;
    return ringing;
  }
}

class _Push extends PushChannel {
  _Push() : super.forTesting();
  final events$ = StreamController<PushEvent>.broadcast();
  @override
  Stream<PushEvent> get events => events$.stream;
}

CallInfo _ringingMe() => CallInfo(
    id: _call,
    callerId: _peer,
    calleeId: _me,
    kind: 'audio',
    status: 'ringing',
    createdAt: DateTime.now());

CallInfo _info(String state) => CallInfo(
    id: _call,
    callerId: _me,
    calleeId: _peer,
    kind: 'audio',
    status: state,
    createdAt: DateTime.now());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Media media;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    media = _Media();
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-only-anon-key',
      debug: false,
      httpClient: MockClient((request) async => http.Response('[]', 200,
          headers: {'content-type': 'application/json'}, request: request)),
      authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          detectSessionInUri: false,
          localStorage: EmptyLocalStorage()),
    );
  });
  tearDown(() async {
    await media.status.close();
    await Supabase.instance.dispose();
  });

  Future<GoRouter> pump(WidgetTester tester, Widget home,
      {List<Override> overrides = const []}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => home),
      GoRoute(
          path: '/call',
          builder: (_, state) => Scaffold(
              body: Text('call screen ${(state.extra as CallArgs?)?.callId} '
                  '${(state.extra as CallArgs?)?.video}'))),
      GoRoute(
          path: '/live/view/:id',
          builder: (_, state) =>
              Scaffold(body: Text('watching ${state.pathParameters['id']}'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(overrides: [
      sessionUserIdProvider.overrideWithValue(_me),
      currentProfileProvider.overrideWith((_) async => null),
      mediaServiceProvider.overrideWithValue(media),
      ...overrides,
    ], child: MaterialApp.router(routerConfig: router)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    return router;
  }

  test('a refused live comment says why', () {
    expect(
        liveCommentError(const PostgrestException(
            message: 'This comment cannot be posted', code: '22023')),
        contains('Хориотой үг'));
    expect(liveCommentError(const PostgrestException(message: 'Slow down')),
        contains('Хэт хурдан'));
    expect(
        liveCommentError(
            const PostgrestException(message: 'The live has ended')),
        'Live дууссан байна.');
    expect(liveCommentError(StateError('offline')), 'Илгээж чадсангүй');
  });

  group('going live', () {
    testWidgets('under 100 followers says so and never opens the camera',
        (tester) async {
      var cameraOpened = 0;
      await pump(tester, const GoLiveScreen(), overrides: [
        cameraOpenerProvider.overrideWithValue(({required bool front}) async {
          cameraOpened++;
          throw StateError('no camera in tests');
        }),
      ]);
      expect(find.text('Live хийхэд 100 дагагч хэрэгтэй'), findsOneWidget);
      expect(find.textContaining('42 дагагч'), findsOneWidget);
      expect(find.byKey(const ValueKey('live-start')), findsNothing);
      expect(cameraOpened, 0);
    });

    testWidgets('with followers but no camera, starting is not offered',
        (tester) async {
      media.allowedLive = true;
      var cameraOpened = 0;
      await pump(tester, const GoLiveScreen(), overrides: [
        cameraOpenerProvider.overrideWithValue(({required bool front}) async {
          cameraOpened++;
          throw StateError('no camera in tests');
        }),
      ]);
      expect(cameraOpened, 1);
      expect(find.text('Камер алга'), findsOneWidget);
      expect(
          (tester.widget(find.byKey(const ValueKey('live-start')))
                  as ButtonStyleButton)
              .onPressed,
          isNull);
    });
  });

  testWidgets('a viewer is told when the live cannot be joined',
      (tester) async {
    await pump(tester, const LiveViewerScreen(liveId: _live));
    await tester.pump(const Duration(milliseconds: 300));
    expect(media.calls, ['grant live_view $_live']);
    expect(find.text('Live болон дуудлага серверт хараахан идэвхжээгүй байна.'),
        findsOneWidget);
  });

  testWidgets('people I follow who are live lead the story row',
      (tester) async {
    await pump(tester, const Scaffold(body: LiveStoryBar(rings: [])),
        overrides: [
          activeLivesProvider.overrideWith((_) async => const [
                LiveItem(
                    id: _live,
                    userId: _peer,
                    title: '',
                    viewers: 3,
                    username: 'dj_owl'),
              ]),
        ]);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('LIVE'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('story-live-$_live')));
    await tester.pumpAndSettle();
    expect(find.text('watching $_live'), findsOneWidget);
  });

  group('calls', () {
    CallArgs args({required bool outgoing, bool video = false}) => CallArgs(
        callId: _call,
        partnerId: _peer,
        partnerName: 'night_owl',
        video: video,
        outgoing: outgoing);

    testWidgets('an incoming call can be declined', (tester) async {
      await pump(tester, CallScreen(args: args(outgoing: false)));
      expect(find.text('night_owl'), findsOneWidget);
      expect(find.text('Дуут дуудлага ирж байна'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('call-decline')));
      await tester.pump();
      expect(media.calls, ['answer $_call false']);
      expect(find.text('Дуудлагаас татгалзлаа'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('answering joins the call, and says why it could not',
        (tester) async {
      await pump(tester, CallScreen(args: args(outgoing: false, video: true)));
      expect(find.text('Видео дуудлага ирж байна'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('call-accept')));
      await tester.pump();
      await tester.pump();
      expect(media.calls.take(2), ['answer $_call true', 'grant call $_call']);
      expect(
          find.text('Live болон дуудлага серверт хараахан идэвхжээгүй байна.'),
          findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('a ringing call shows when the other person declines',
        (tester) async {
      media.grantHold = Completer<MediaGrant>();
      await pump(tester, CallScreen(args: args(outgoing: true)));
      expect(find.text('Дуудаж байна…'), findsOneWidget);
      expect(find.byKey(const ValueKey('call-end')), findsOneWidget);
      media.status.add(_info('declined'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Дуудлагаас татгалзлаа'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('nobody answering for 45 seconds ends it as missed',
        (tester) async {
      media.grantHold = Completer<MediaGrant>();
      await pump(tester, CallScreen(args: args(outgoing: true)));
      await tester.pump(const Duration(seconds: 46));
      expect(media.calls, contains('end $_call missed=true'));
      expect(find.text('Хариу өгсөнгүй'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('calling from a chat rings and opens the call screen',
        (tester) async {
      await pump(
          tester,
          Scaffold(
              body: Builder(
                  builder: (context) => TextButton(
                      onPressed: () => startCallFlow(context,
                          partnerId: _peer,
                          partnerName: 'night_owl',
                          video: true),
                      child: const Text('Call')))));
      await tester.tap(find.text('Call'));
      await tester.pumpAndSettle();
      expect(media.calls, ['start $_peer video=true']);
      expect(find.text('call screen $_call true'), findsOneWidget);
    });

    testWidgets('a person who cannot be called is explained', (tester) async {
      media.startCallError = const MediaFailure(
          'Энэ хүн рүү залгах боломжгүй. Мессеж бичих боломжтой хүн рүү л залгана.');
      await pump(
          tester,
          Scaffold(
              body: Builder(
                  builder: (context) => TextButton(
                      onPressed: () => startCallFlow(context,
                          partnerId: _peer,
                          partnerName: 'night_owl',
                          video: false),
                      child: const Text('Call')))));
      await tester.tap(find.text('Call'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('залгах боломжгүй'), findsOneWidget);
      expect(find.textContaining('call screen'), findsNothing);
    });
  });

  group('incoming calls', () {
    late _Push push;
    late StreamController<AuthChangeEvent> auth;

    setUp(() {
      push = _Push();
      auth = StreamController<AuthChangeEvent>.broadcast();
    });
    tearDown(() async {
      await push.events$.close();
      await auth.close();
    });

    Future<void> watch(WidgetTester tester) =>
        pump(tester, const IncomingCallWatcher(child: Text('home')),
            overrides: [
              incomingCallUserProvider.overrideWithValue(() => _me),
              incomingCallAuthEventsProvider.overrideWithValue(auth.stream),
              pushChannelProvider.overrideWithValue(push),
            ]);

    testWidgets('a call ringing over the live channel opens the call screen',
        (tester) async {
      await watch(tester);
      expect(media.joins, 1);
      media.channelStatus!(RealtimeSubscribeStatus.subscribed);
      media.onIncoming!(_ringingMe());
      await tester.pumpAndSettle();
      expect(find.text('call screen $_call false'), findsOneWidget);
    });

    testWidgets('a call push while the app is open shows the ringing call',
        (tester) async {
      await watch(tester);
      media.channelStatus!(RealtimeSubscribeStatus.subscribed);
      await tester.pump();
      // The live channel missed the call; its push still arrives.
      media.ringing = _ringingMe();
      push.events$.add(PushCallEvent());
      await tester.pumpAndSettle();
      expect(find.text('call screen $_call false'), findsOneWidget);
    });

    testWidgets('a dropped channel joins again and looks meanwhile',
        (tester) async {
      await watch(tester);
      media.channelStatus!(RealtimeSubscribeStatus.channelError);
      final before = media.lookups;
      await tester.pump(const Duration(seconds: 2));
      expect(media.joins, 2, reason: 'joined again after the error');
      expect(media.leaves, 1);
      media.ringing = _ringingMe();
      await tester.pump(IncomingCallWatcher.pollEvery);
      expect(media.lookups, greaterThan(before));
      await tester.pumpAndSettle();
      expect(find.text('call screen $_call false'), findsOneWidget);
    });

    testWidgets('a joined channel does not keep looking', (tester) async {
      await watch(tester);
      media.channelStatus!(RealtimeSubscribeStatus.subscribed);
      await tester.pump();
      final lookups = media.lookups;
      await tester.pump(const Duration(seconds: 30));
      expect(media.lookups, lookups);
      expect(media.joins, 1);
    });

    testWidgets('a refreshed token and a return to the app join again',
        (tester) async {
      await watch(tester);
      media.channelStatus!(RealtimeSubscribeStatus.subscribed);
      auth.add(AuthChangeEvent.tokenRefreshed);
      await tester.pump();
      expect(media.joins, 2);
      media.channelStatus!(RealtimeSubscribeStatus.subscribed);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 30));
      expect(media.joins, 2, reason: 'nothing joins in the background');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(media.joins, 3);
    });
  });
}
