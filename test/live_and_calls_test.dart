import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
// The camera behind a LiveKit track; LiveKit brings this package.
// ignore: depend_on_referenced_packages
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:night_owl_ub/core/services/push_service.dart';
import 'package:night_owl_ub/core/services/screen_awake.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/core/widgets/dark_system_ui.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/calls/screens/call_screen.dart';
import 'package:night_owl_ub/features/calls/services/call_kit.dart';
import 'package:night_owl_ub/features/calls/services/call_sounds.dart';
import 'package:night_owl_ub/features/calls/services/call_video_filters.dart';
import 'package:night_owl_ub/features/calls/widgets/call_layer.dart';
import 'package:night_owl_ub/features/calls/widgets/incoming_call_watcher.dart';
import 'package:night_owl_ub/features/feed/widgets/live_story_bar.dart';
import 'package:night_owl_ub/features/live/providers/live_provider.dart';
import 'package:night_owl_ub/features/live/screens/live_host_screen.dart';
import 'package:night_owl_ub/features/live/screens/live_pager.dart';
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
  Object? grantError = const MediaFailure(
      'Live болон дуудлага серверт хараахан идэвхжээгүй байна.');
  Completer<MediaGrant>? grantHold;
  final calls = <String>[];
  final status = StreamController<CallInfo>.broadcast();
  Object? startCallError;
  Completer<String>? startCallHold;
  List<LiveItem> lives = const [];
  @override
  Future<List<LiveItem>> activeLives({String? userId}) async => lives;

  // Going live.
  Completer<String>? liveHold;
  bool alive = true; // what the server answers to "is my live still on?"
  @override
  Future<String> startLive() async {
    calls.add('start live');
    return await (liveHold?.future ?? Future.value(_live));
  }

  @override
  Future<void> endLive(String liveId) async => calls.add('end live $liveId');
  @override
  Future<bool> heartbeat(String liveId, int viewers) async => alive;
  @override
  Future<bool> canGoLive() async => allowedLive;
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
    return await (startCallHold?.future ?? Future.value(_call));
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

  // CallKit side.
  final voip = <String>[];
  String callState = 'ringing';
  @override
  Future<void> registerVoipToken(String token, String environment,
          {String? alertToken}) async =>
      voip.add('$environment alert=$alertToken');
  @override
  Future<CallInfo?> callById(String callId) async => _ringingMe();
  @override
  Future<String?> callStatus(String callId) async => callState;
  @override
  Future<({String name, String? avatar})> callerProfile(String userId) async =>
      (name: 'night_owl', avatar: null);
}

/// A camera that films nothing.
class _Camera extends Fake implements lk.LocalVideoTrack {
  int stopped = 0;
  @override
  Future<bool> stop() async => ++stopped > 0;
  @override
  final rtc.MediaStreamTrack mediaStreamTrack = _Film();
}

class _Film extends Fake implements rtc.MediaStreamTrack {
  @override
  String? get id => 'camera-1';
}

/// The own camera as a call room sends it.
class _Sent extends Fake
    implements lk.LocalTrackPublication<lk.LocalVideoTrack> {
  @override
  final lk.LocalVideoTrack track = _Camera();
  @override
  bool get muted => false;
}

/// A live room that never connects anywhere.
class _Room extends Fake implements lk.Room {
  final log = <String>[];
  final _listeners = <VoidCallback>[];
  @override
  void addListener(VoidCallback listener) => _listeners.add(listener);
  @override
  void removeListener(VoidCallback listener) => _listeners.remove(listener);
  @override
  lk.EventsListener<lk.RoomEvent> createListener({bool synchronized = false}) =>
      lk.EventsListener<lk.RoomEvent>(events, synchronized: synchronized);
  @override
  final events = lk.EventsEmitter<lk.RoomEvent>();
  final others = <String, lk.RemoteParticipant>{};
  @override
  UnmodifiableMapView<String, lk.RemoteParticipant> get remoteParticipants =>
      UnmodifiableMapView(others);
  lk.LocalParticipant? me;
  @override
  lk.LocalParticipant? get localParticipant => me;
  @override
  Future<void> disconnect() async => log.add('disconnect');
  final _ends = <Future<void> Function()>[];
  @override
  void onDispose(Future<void> Function() func) => _ends.add(func);
  @override
  Future<bool> dispose() async {
    log.add('dispose');
    for (final end in _ends) {
      await end();
    }
    return true;
  }
}

/// The own side of a call room. The microphone comes on only when the phone
/// allows it; a refusal throws, as in LiveKit. As there, what can be read
/// changes a moment after the call to turn something on or off has returned.
class _Me extends Fake implements lk.LocalParticipant {
  bool allowed, on;
  _Me({this.allowed = true}) : on = allowed;
  @override
  bool isMicrophoneEnabled() => on;
  @override
  Future<lk.LocalTrackPublication?> setMicrophoneEnabled(bool enabled,
      {lk.AudioCaptureOptions? audioCaptureOptions}) async {
    if (enabled && !allowed) throw StateError('microphone refused');
    await null;
    scheduleMicrotask(() => on = enabled);
    return null;
  }

  /// What the phone answers when the camera is asked for.
  bool cameraAllowed = false, cameraOn = false;
  final cameraAsked = <bool>[];
  @override
  Future<lk.LocalTrackPublication?> setCameraEnabled(bool enabled,
      {lk.CameraCaptureOptions? cameraCaptureOptions}) async {
    cameraAsked.add(enabled);
    if (enabled && !cameraAllowed) throw StateError('camera refused');
    await null;
    scheduleMicrotask(() => cameraOn = enabled);
    return null;
  }

  @override
  List<lk.LocalTrackPublication<lk.LocalVideoTrack>>
      get videoTrackPublications => [if (cameraOn) _Sent()];
}

/// The other person in a call room.
class _Peer extends Fake implements lk.RemoteParticipant {
  @override
  String identity = _peer;
  @override
  List<lk.RemoteTrackPublication<lk.RemoteVideoTrack>>
      get videoTrackPublications => const [];
}

class _CallKit extends CallKitChannel {
  _CallKit() : super.forTesting();
  final ended = <String>[];
  @override
  bool get supported => true;
  @override
  Future<PushToken?> voipToken() async => PushToken('ab' * 32, 'production');
  @override
  Future<void> end(String callId, {String reason = 'remote'}) async {
    if (reported.remove(callId)) ended.add('$callId $reason');
  }
}

class _Sounds extends CallSounds {
  final log = <String>[];
  @override
  Future<void> ringback() async => log.add('ringback');
  @override
  Future<void> ring() async => log.add('ring');
  @override
  Future<void> stop() async => log.add('stop');
}

class _Filters extends CallVideoFilters {
  final applied = <String>[];
  @override
  bool get supported => true;
  @override
  Future<bool> apply(String trackId, String filterId) async {
    applied.add('$trackId $filterId');
    return true;
  }
}

class _Awake extends ScreenAwake {
  final log = <String>[];
  @override
  void hold() => log.add('hold');
  @override
  void release() => log.add('release');
  @override
  void inCall(bool on) => log.add('inCall $on');
  @override
  void proximity(bool on) => log.add('proximity $on');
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

/// What the last opened call screen was given.
CallArgs? lastCallArgs;

const _ringsIn = CallArgs(
    callId: _call,
    partnerId: _peer,
    partnerName: 'night_owl',
    video: false,
    outgoing: false);

/// The person goes to another app, or the screen goes dark.
void _leaveApp(WidgetTester tester) {
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

void _backInApp(WidgetTester tester) {
  for (final state in [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

/// The app is only covered for a moment, as by Android's permission request.
void _coverApp(WidgetTester tester) {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
}

/// The calls above the page [screen].
CallLayerController _layerOver(WidgetTester tester, Type screen) =>
    ProviderScope.containerOf(tester.element(find.byType(screen)))
        .read(callLayerProvider.notifier);

/// No WebRTC in tests: its channel answers nothing.
void _noWebRtc() {
  const webrtc = MethodChannel('FlutterWebRTC.Method');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
      webrtc,
      (call) async => call.method == 'getSources'
          ? {'sources': const <Object>[]}
          : null);
  addTearDown(() => messenger.setMockMethodCallHandler(webrtc, null));
}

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
          path: '/live/view/:id',
          builder: (_, state) =>
              Scaffold(body: Text('watching ${state.pathParameters['id']}'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(_me),
          currentProfileProvider.overrideWith((_) async => null),
          mediaServiceProvider.overrideWithValue(media),
          ...overrides,
        ],
        child: MaterialApp.router(
            routerConfig: router,
            // Stands in for CallLayer: names the call that would be shown.
            builder: (context, child) => Consumer(builder: (context, ref, _) {
                  final call = ref.watch(callLayerProvider);
                  if (call != null) lastCallArgs = call.args;
                  return Stack(children: [
                    child!,
                    if (call != null)
                      Scaffold(
                          body: Text('call screen ${call.args.callId} '
                              '${call.args.video}')),
                  ]);
                }))));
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
    testWidgets('an account that may not is told so, without a camera',
        (tester) async {
      var cameraOpened = 0;
      await pump(tester, const GoLiveScreen(), overrides: [
        cameraOpenerProvider.overrideWithValue(({required bool front}) async {
          cameraOpened++;
          throw StateError('no camera in tests');
        }),
      ]);
      expect(find.text('Энэ бүртгэлээр одоогоор live хийх боломжгүй.'),
          findsOneWidget);
      expect(find.byKey(const ValueKey('live-start')), findsNothing);
      expect(cameraOpened, 0);
    });

    testWidgets('without a camera, starting is not offered',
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

    testWidgets('a camera allowed in the settings is there on the way back',
        (tester) async {
      media.allowedLive = true;
      var allowed = false;
      final asked = <bool>[];
      await pump(tester, const GoLiveScreen(), overrides: [
        cameraOpenerProvider.overrideWithValue(({required bool front}) async {
          asked.add(front);
          if (!allowed) throw StateError('refused');
          return _Camera();
        }),
        cameraViewProvider.overrideWithValue(
            (camera, {required mirror}) => const Text('camera')),
      ]);
      expect(find.text('Камер алга'), findsOneWidget);
      _leaveApp(tester);
      allowed = true;
      _backInApp(tester);
      await tester.pump();
      await tester.pump();
      expect(find.text('camera'), findsOneWidget);
      expect(asked, [true, true], reason: 'the same one, not turned');
    });
  });

  testWidgets('a camera is closed before the other one opens', (tester) async {
    media.allowedLive = true;
    final cameras = <_Camera>[];
    var beside = 0;
    await pump(tester, const GoLiveScreen(), overrides: [
      cameraOpenerProvider.overrideWithValue(({required bool front}) async {
        beside += cameras.where((camera) => camera.stopped == 0).length;
        cameras.add(_Camera());
        return cameras.last;
      }),
      cameraViewProvider.overrideWithValue(
          (camera, {required mirror}) => const Text('camera')),
    ]);
    await tester.tap(find.byTooltip('Камер эргүүлэх'));
    await tester.pump();
    expect(cameras, hasLength(2));
    // Many phones cannot open two at once.
    expect(beside, 0);
  });

  testWidgets('turning the camera twice at once turns it once', (tester) async {
    media.allowedLive = true;
    final opened = <bool>[];
    final turning = Completer<void>();
    await pump(tester, const GoLiveScreen(), overrides: [
      cameraOpenerProvider.overrideWithValue(({required bool front}) async {
        opened.add(front);
        // The first opening is the preview; the next one is held.
        if (opened.length > 1) await turning.future;
        return _Camera();
      }),
      cameraViewProvider.overrideWithValue(
          (camera, {required mirror}) => const Text('camera')),
    ]);
    expect(opened, [true]);
    await tester.tap(find.byTooltip('Камер эргүүлэх'));
    await tester.tap(find.byTooltip('Камер эргүүлэх'));
    await tester.pump();
    // The second tap came while the camera was still turning.
    expect(opened, [true, false]);
    turning.complete();
    await tester.pump();
    // Once it has turned, the button answers again.
    await tester.tap(find.byTooltip('Камер эргүүлэх'));
    await tester.pump();
    expect(opened, [true, false, true]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('leaving while the camera opens does not leave it on',
      (tester) async {
    media.allowedLive = true;
    final opening = Completer<lk.LocalVideoTrack>();
    await pump(tester, const GoLiveScreen(), overrides: [
      cameraOpenerProvider
          .overrideWithValue(({required bool front}) => opening.future),
      cameraViewProvider.overrideWithValue(
          (camera, {required mirror}) => const Text('camera')),
    ]);
    await tester.pumpWidget(const SizedBox());
    final camera = _Camera();
    opening.complete(camera);
    await tester.pump();
    expect(camera.stopped, 1);
    expect(tester.takeException(), isNull);
  });

  group('a live that is on', () {
    late _Camera camera;
    late _Room room;
    late int cameras;
    Future<void> preview(WidgetTester tester,
        {Future<lk.Room> Function()? open, bool microphone = true}) async {
      media
        ..allowedLive = true
        ..grantError = null
        ..grantHold = (Completer()
          ..complete(const MediaGrant(url: 'wss://example.test', token: 't')));
      camera = _Camera();
      room = _Room();
      cameras = 0;
      await pump(tester, const GoLiveScreen(), overrides: [
        cameraOpenerProvider.overrideWithValue(({required front}) async {
          cameras++;
          return camera;
        }),
        microphoneAskerProvider.overrideWithValue(() async {
          if (!microphone) throw StateError('microphone refused');
        }),
        cameraViewProvider.overrideWithValue(
            (camera, {required mirror}) => const Text('camera')),
        liveRoomOpenerProvider.overrideWithValue(
            (grant, camera) => open?.call() ?? Future.value(room)),
      ]);
      expect(find.text('camera'), findsOneWidget);
    }

    Future<void> start(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('live-start')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('leaving the screen ends it for everyone', (tester) async {
      await preview(tester);
      await start(tester);
      expect(find.byKey(const ValueKey('live-start')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(media.calls.last, 'end live $_live');
      expect(room.log, ['disconnect', 'dispose']);
      expect(camera.stopped, 1);
    });

    testWidgets('leaving while it starts does not leave it running',
        (tester) async {
      media.liveHold = Completer();
      await preview(tester);
      await start(tester);
      expect(find.text('Эхлүүлж байна…'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      media.liveHold!.complete(_live);
      await tester.pump();
      expect(media.calls.last, 'end live $_live');
      expect(media.calls, isNot(contains('grant live_host $_live')));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'a connection that fails closes the live and offers another try',
        (tester) async {
      await preview(tester, open: () async => throw StateError('no network'));
      await start(tester);
      expect(media.calls.last, 'end live $_live');
      expect(find.text('Live эхлүүлж чадсангүй. Дахин оролдоно уу.'),
          findsOneWidget);
      expect(find.text('Live эхлүүлэх'), findsOneWidget);
      // LiveKit stops the camera of a room that fails: another try needs one.
      expect(cameras, 2);
    });

    testWidgets('without the microphone nobody is told of a live',
        (tester) async {
      await preview(tester, microphone: false);
      await start(tester);
      expect(media.calls, isEmpty);
      expect(find.textContaining('Микрофон асаж чадсангүй'), findsOneWidget);
      expect(find.text('Тохиргоо нээх'), findsOneWidget);
      expect(find.text('Live эхлүүлэх'), findsOneWidget);
    });

    testWidgets('a call that is taken ends the live', (tester) async {
      await preview(tester);
      await start(tester);
      expect(GoLiveScreen.onAir, isNotEmpty);
      _layerOver(tester, GoLiveScreen).open(_ringsIn);
      await tester.pump();
      expect(media.calls.last, 'end live $_live');
      expect(room.log, ['disconnect', 'dispose']);
      expect(GoLiveScreen.onAir, isEmpty);
    });

    testWidgets('before it starts, a call borrows the camera', (tester) async {
      await preview(tester);
      final layer = _layerOver(tester, GoLiveScreen)..open(_ringsIn);
      await tester.pump();
      expect(camera.stopped, 1);
      expect(find.text('Дуудлагын үеэр live хийх боломжгүй.'), findsOneWidget);
      layer.close(_call);
      await tester.pump();
      await tester.pump();
      expect(find.text('Live эхлүүлэх'), findsOneWidget);
      expect(cameras, 2);
      expect(media.calls, isEmpty);
    });

    testWidgets('a host in another app is not sent, and is not live for long',
        (tester) async {
      await preview(tester);
      final me = _Me()..cameraAllowed = true;
      room.me = me;
      await start(tester);
      _leaveApp(tester);
      await tester.pump();
      expect(me.on, isFalse);
      expect(me.cameraAsked, [false]);
      _backInApp(tester);
      await tester.pump(const Duration(seconds: 61));
      expect(me.on, isTrue);
      expect(me.cameraAsked, [false, true]);
      expect(media.calls.last, 'grant live_host $_live');
      _leaveApp(tester);
      await tester.pump(const Duration(seconds: 61));
      expect(media.calls.last, 'end live $_live');
      _backInApp(tester);
      await tester.pump();
      expect(find.text('Live дууслаа'), findsOneWidget);
    });

    testWidgets('the keyboard comes over the picture and lifts the comments',
        (tester) async {
      await preview(tester);
      await start(tester);
      final picture = find.text('camera');
      final input = find.byKey(const ValueKey('live-comment-input'));
      final whole = tester.getSize(picture);
      expect(whole.height, 844);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pump();
      // The picture is not squeezed into what the keyboard leaves...
      expect(tester.getSize(picture), whole);
      // ...and the box to write in stands just above the keyboard.
      expect(tester.getRect(input).bottom, closeTo(844 - 300 - 12, 1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a lost connection says that the live is over', (tester) async {
      await preview(tester);
      await start(tester);
      // ignore: invalid_use_of_internal_member
      room.events.emit(lk.RoomDisconnectedEvent());
      await tester.pump();
      await tester.pump();
      expect(find.text('Live дууслаа'), findsOneWidget);
      expect(media.calls.where((c) => c == 'end live $_live'), hasLength(1));
      expect(room.log, ['disconnect', 'dispose']);
      await tester.pumpWidget(const SizedBox());
      expect(media.calls.where((c) => c == 'end live $_live'), hasLength(1));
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

  testWidgets('pulled up, the next live comes and the one before is left',
      (tester) async {
    LiveItem live(String id, String user) =>
        LiveItem(id: id, userId: user, title: '', viewers: 1, username: user);
    media
      ..grantHold = (Completer()
        ..complete(const MediaGrant(url: 'wss://example.test', token: 't')))
      ..lives = [live('mine', _me), live(_live, 'a'), live('second', 'b')];
    final rooms = <_Room>[];
    await pump(tester, const LivePager(liveId: _live), overrides: [
      roomConnectorProvider.overrideWithValue(
          (grant, {required camera, microphone = true}) async {
        rooms.add(_Room());
        return rooms.last;
      }),
    ]);
    await tester.pump(const Duration(milliseconds: 100));
    expect(media.calls, ['grant live_view $_live']);

    media.lives = [live('second', 'b'), live('third', 'c')];
    await tester.fling(find.byType(PageView), const Offset(0, -500), 1500);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(media.calls, ['grant live_view $_live', 'grant live_view second']);
    expect(rooms.first.log, ['disconnect', 'dispose']);
    expect(rooms.last.log, isEmpty);

    // One that has begun meanwhile is after it; then there is no more.
    for (var pull = 0; pull < 2; pull++) {
      await tester.fling(find.byType(PageView), const Offset(0, -500), 1500);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    expect(media.calls.last, 'grant live_view third');
    expect(media.calls, hasLength(3));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    expect(rooms.last.log, ['disconnect', 'dispose']);
  });

  LiveItem on(String id) =>
      LiveItem(id: id, userId: id, title: '', viewers: 1, username: id);

  Future<void> pullUp(WidgetTester tester) async {
    await tester.fling(find.byType(PageView), const Offset(0, -500), 1500);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  test('the sound of the phone ends with the last room, not with the first',
      () async {
    final log = <String>[];
    final sound = RoomSound(
        start: () async => log.add('start'), stop: () async => log.add('stop'));
    final before = _Room(), next = _Room();
    await sound.hold(before);
    await sound.hold(next);
    await before.dispose(); // late: the next live, or a call, is on already
    expect(log, ['start', 'start']);
    await next.dispose();
    expect(log, ['start', 'start', 'stop']);
  });

  testWidgets(
      'a live that began meanwhile is next, but not while a comment is written',
      (tester) async {
    media.lives = [on(_live)];
    await pump(tester, const LivePager(liveId: _live));
    await tester.pump(const Duration(milliseconds: 100));
    media.lives = [on(_live), on('later')];
    await tester.pump(const Duration(seconds: 30));
    await tester.pump();

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await pullUp(tester);
    expect(media.calls, ['grant live_view $_live']);

    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await pullUp(tester);
    expect(media.calls.last, 'grant live_view later');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a viewer who could not join can try again', (tester) async {
    await pump(tester, const LiveViewerScreen(liveId: _live));
    await tester.pump(const Duration(milliseconds: 300));
    final retry = find.byKey(const ValueKey('live-viewer-retry'));
    expect(retry, findsOneWidget);
    // Held, to see the screen while it is joining again.
    media.grantHold = Completer<MediaGrant>();
    await tester.tap(retry);
    await tester.pump();
    expect(media.calls, ['grant live_view $_live', 'grant live_view $_live']);
    expect(find.text('Холбогдож байна…'), findsOneWidget);
    // Nothing to press twice while it joins.
    expect(retry, findsNothing);
    media.grantHold!.completeError(const MediaFailure('Сүлжээ тасарлаа.'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Сүлжээ тасарлаа.'), findsOneWidget);
    expect(retry, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'a live stops for a call and behind another app, and goes on after',
      (tester) async {
    media.grantHold = Completer()
      ..complete(const MediaGrant(url: 'wss://example.test', token: 't'));
    final rooms = <_Room>[];
    await pump(tester, const LiveViewerScreen(liveId: _live), overrides: [
      roomConnectorProvider.overrideWithValue(
          (grant, {required camera, microphone = true}) async {
        rooms.add(_Room());
        return rooms.last;
      }),
    ]);
    const left = ['disconnect', 'dispose'];
    _leaveApp(tester);
    await tester.pump();
    expect(rooms.single.log, left);
    _backInApp(tester);
    await tester.pump();
    expect(rooms, hasLength(2));
    expect(rooms.last.log, isEmpty);
    final layer = _layerOver(tester, LiveViewerScreen)..open(_ringsIn);
    await tester.pump();
    expect(rooms.last.log, left);
    expect(find.text('Дуудлагын үеэр live үзэх боломжгүй.'), findsOneWidget);
    // Back in the app while the call is still on: not joined yet.
    _leaveApp(tester);
    _backInApp(tester);
    await tester.pump();
    expect(rooms, hasLength(2));
    layer.close(_call);
    await tester.pump();
    expect(rooms, hasLength(3));
    expect(rooms.last.log, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a viewer who writes a comment sees the picture keep its place',
      (tester) async {
    media.grantHold = Completer()
      ..complete(const MediaGrant(url: 'wss://example.test', token: 't'));
    await pump(tester, const LiveViewerScreen(liveId: _live), overrides: [
      roomConnectorProvider.overrideWithValue(
          (grant, {required camera, microphone = true}) async => _Room()),
    ]);
    await tester.pump(const Duration(milliseconds: 300));
    // No video has come yet: these words stand in the middle of the picture.
    final middle = find.byKey(const ValueKey('live-viewer-status'));
    final input = find.byKey(const ValueKey('live-comment-input'));
    expect(input, findsOneWidget);
    final before = tester.getCenter(middle);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    expect(tester.getCenter(middle), before);
    expect(tester.getRect(input).bottom, closeTo(844 - 300 - 12, 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a live keeps the screen on until it is left', (tester) async {
    final awake = _Awake();
    await pump(tester, const LiveViewerScreen(liveId: _live),
        overrides: [screenAwakeProvider.overrideWithValue(awake)]);
    expect(awake.log, ['hold']);
    await tester.pumpWidget(const SizedBox());
    expect(awake.log, ['hold', 'release']);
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

    testWidgets('an incoming call rings in the app until it is declined',
        (tester) async {
      final sounds = _Sounds();
      await pump(tester, CallScreen(args: args(outgoing: false)),
          overrides: [callSoundsProvider.overrideWithValue(sounds)]);
      expect(sounds.log, ['ring']);
      await tester.tap(find.byKey(const ValueKey('call-decline')));
      await tester.pump();
      expect(sounds.log, ['ring', 'stop']);
      await tester.pump(const Duration(seconds: 2));
      expect(sounds.log, ['ring', 'stop']);
    });

    testWidgets('answering stops the ringing', (tester) async {
      final sounds = _Sounds();
      media.grantHold = Completer<MediaGrant>();
      await pump(tester, CallScreen(args: args(outgoing: false)),
          overrides: [callSoundsProvider.overrideWithValue(sounds)]);
      await tester.tap(find.byKey(const ValueKey('call-accept')));
      await tester.pump();
      expect(sounds.log, ['ring', 'stop']);
    });

    testWidgets('a call nobody picks up here stops ringing', (tester) async {
      final sounds = _Sounds();
      await pump(tester, CallScreen(args: args(outgoing: false)),
          overrides: [callSoundsProvider.overrideWithValue(sounds)]);
      media.status.add(_info('cancelled'));
      await tester.pump();
      await tester.pump();
      expect(sounds.log, ['ring', 'stop']);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('the power button silences a call, which can still be answered',
        (tester) async {
      final sounds = _Sounds();
      await pump(tester, CallScreen(args: args(outgoing: false)),
          overrides: [callSoundsProvider.overrideWithValue(sounds)]);
      _leaveApp(tester);
      expect(sounds.log, ['ring', 'stop']);
      _backInApp(tester);
      await tester.pump();
      expect(sounds.log, ['ring', 'stop']);
      expect(find.byKey(const ValueKey('call-accept')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('answered on my other phone, a call stops ringing here',
        (tester) async {
      final sounds = _Sounds();
      await pump(tester, CallScreen(args: args(outgoing: false)),
          overrides: [callSoundsProvider.overrideWithValue(sounds)]);
      media.status.add(_info('accepted'));
      await tester.pump();
      await tester.pump();
      expect(sounds.log, ['ring', 'stop']);
      expect(find.text('Өөр утсан дээр хариулсан'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox());
      // It goes on over there: the server is not told to end it.
      expect(media.calls, isEmpty);
    });

    testWidgets('a call answered on the system screen does not ring here',
        (tester) async {
      final sounds = _Sounds();
      media.grantHold = Completer<MediaGrant>();
      await pump(
          tester,
          const CallScreen(
              args: CallArgs(
                  callId: _call,
                  partnerId: _peer,
                  partnerName: 'night_owl',
                  video: false,
                  outgoing: false,
                  answered: true)),
          overrides: [callSoundsProvider.overrideWithValue(sounds)]);
      await tester.pump();
      expect(sounds.log, isNot(contains('ring')));
    });

    testWidgets('the caller hears no tone before the call audio is ready',
        (tester) async {
      final sounds = _Sounds();
      media.grantHold = Completer<MediaGrant>();
      await pump(tester, CallScreen(args: args(outgoing: true)),
          overrides: [callSoundsProvider.overrideWithValue(sounds)]);
      expect(find.text('Дуудаж байна…'), findsOneWidget);
      expect(sounds.log, isEmpty);
      media.status.add(_info('declined'));
      await tester.pump();
      await tester.pump();
      expect(sounds.log, isEmpty);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('once the call audio is ready the caller hears it ring',
        (tester) async {
      _noWebRtc();
      final sounds = _Sounds();
      media.grantHold = Completer<MediaGrant>();
      // A room that never connects; made outside the test clock because it
      // keeps a housekeeping timer of its own.
      final room = (await tester.runAsync(() async => lk.Room()))!;
      await pump(tester, CallScreen(args: args(outgoing: true)), overrides: [
        callSoundsProvider.overrideWithValue(sounds),
        roomConnectorProvider.overrideWithValue(
            (grant, {required camera, microphone = true}) async => room),
      ]);
      expect(sounds.log, isEmpty);
      media.grantHold!
          .complete(const MediaGrant(url: 'wss://example.test', token: 't'));
      await tester.pump();
      await tester.pump();
      expect(sounds.log, ['ringback']);
      // The other person answers: the tone stops, the call is on.
      media.status.add(_info('accepted'));
      await tester.pump();
      await tester.pump();
      expect(sounds.log, ['ringback', 'stop']);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('a video call offers camera filters, a voice call does not',
        (tester) async {
      final filters = _Filters();
      media.grantHold = Completer<MediaGrant>();
      await pump(tester, CallScreen(args: args(outgoing: true, video: true)),
          overrides: [callVideoFiltersProvider.overrideWithValue(filters)]);
      expect(find.byKey(const ValueKey('call-filters')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('call-filter')));
      await tester.pump();
      expect(find.text('Энгийн'), findsOneWidget);
      expect(find.text('Soft glam'), findsOneWidget);
      Color chip(String id) => tester
          .widget<Material>(find
              .ancestor(
                  of: find.byKey(ValueKey('call-filter-$id')),
                  matching: find.byType(Material))
              .first)
          .color!;
      expect(chip(''), Colors.white); // plain is the one in use
      await tester.tap(find.byKey(const ValueKey('call-filter-glam')));
      await tester.pump();
      expect(chip('glam'), Colors.white);
      expect(chip(''), isNot(Colors.white));
      // The camera is not on yet: nothing to put the filter on so far.
      expect(filters.applied, isEmpty);
      // The button closes the list again; the choice is kept.
      await tester.tap(find.byKey(const ValueKey('call-filter')));
      await tester.pump();
      expect(find.byKey(const ValueKey('call-filters')), findsNothing);
      await tester.pumpWidget(const SizedBox());

      media.grantHold = Completer<MediaGrant>();
      await pump(tester, CallScreen(args: args(outgoing: true)),
          overrides: [callVideoFiltersProvider.overrideWithValue(filters)]);
      expect(find.byKey(const ValueKey('call-filter')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'a video call keeps the screen on, a voice call only while it rings',
        (tester) async {
      final awake = _Awake();
      await pump(tester, CallScreen(args: args(outgoing: false, video: true)),
          overrides: [screenAwakeProvider.overrideWithValue(awake)]);
      expect(awake.log, ['hold']);
      await tester.pumpWidget(const SizedBox());
      expect(awake.log, ['hold', 'release']);

      // Going dark by itself would silence the ringing.
      final voice = _Awake();
      media.grantHold = Completer<MediaGrant>();
      await pump(tester, CallScreen(args: args(outgoing: false)),
          overrides: [screenAwakeProvider.overrideWithValue(voice)]);
      expect(voice.log, ['hold']);
      await tester.tap(find.byKey(const ValueKey('call-accept')));
      await tester.pump();
      expect(voice.log, ['hold', 'release']);
      await tester.pumpWidget(const SizedBox());
      expect(voice.log, ['hold', 'release']);
    });

    testWidgets('answering on the system call screen joins the call',
        (tester) async {
      final callKit = _CallKit();
      await pump(tester, CallScreen(args: args(outgoing: false)),
          overrides: [callKitProvider.overrideWithValue(callKit)]);
      callKit.add(const CallKitIncoming(_call,
          caller: 'night_owl', callerId: _peer, video: false));
      await tester.pump();
      // The in-app screen was ringing first: the system one goes away.
      expect(callKit.ended, ['$_call answeredElsewhere']);
      callKit.add(const CallKitAnswered(_call));
      await tester.pump();
      await tester.pump();
      expect(media.calls.take(2), ['answer $_call true', 'grant call $_call']);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('a call answered on the lock screen joins at once',
        (tester) async {
      media.grantHold = Completer<MediaGrant>();
      await pump(
          tester,
          const CallScreen(
              args: CallArgs(
                  callId: _call,
                  partnerId: _peer,
                  partnerName: 'night_owl',
                  video: true,
                  outgoing: false,
                  answered: true)));
      await tester.pump();
      expect(media.calls, ['answer $_call true', 'grant call $_call']);
      expect(find.text('Холбогдож байна…'), findsOneWidget);
    });

    testWidgets('declining on the system call screen declines the call',
        (tester) async {
      final callKit = _CallKit();
      await pump(tester, CallScreen(args: args(outgoing: false)),
          overrides: [callKitProvider.overrideWithValue(callKit)]);
      callKit.add(const CallKitEnded(_call, answered: false));
      await tester.pump();
      expect(media.calls, ['answer $_call false']);
      await tester.pump(const Duration(seconds: 2));
    });

    /// A call whose room is joined at once; [me] is the own side of it.
    Future<_Room> joined(WidgetTester tester,
        {bool outgoing = true,
        bool video = false,
        required _Me me,
        List<Override> overrides = const []}) async {
      _noWebRtc();
      final room = _Room()..me = me;
      media.grantHold = Completer()
        ..complete(const MediaGrant(url: 'wss://example.test', token: 't'));
      await pump(
          tester, CallScreen(args: args(outgoing: outgoing, video: video)),
          overrides: [
            roomConnectorProvider.overrideWithValue(
                (grant, {required camera, microphone = true}) async => room),
            ...overrides,
          ]);
      await tester.pump();
      return room;
    }

    testWidgets('the microphone button shows what the microphone does',
        (tester) async {
      final me = _Me();
      await joined(tester, me: me);
      for (final muted in [true, false]) {
        await tester.tap(find.byKey(const ValueKey('call-mic')));
        await tester.pump();
        await tester.pump();
        expect(me.on, !muted);
        expect(find.text(muted ? 'Дуугүй' : 'Дуу'), findsOneWidget);
      }
      expect(find.textContaining('Микрофон асаж чадсангүй'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a camera switched off while joining is never opened',
        (tester) async {
      _noWebRtc();
      final asked = <bool>[];
      final grant = media.grantHold = Completer<MediaGrant>();
      await pump(tester, CallScreen(args: args(outgoing: true, video: true)),
          overrides: [
            roomConnectorProvider.overrideWithValue(
                (_, {required camera, microphone = true}) async {
              asked.add(camera);
              return _Room()..me = _Me();
            })
          ]);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('call-camera')));
      await tester.pump();
      grant.complete(const MediaGrant(url: 'wss://example.test', token: 't'));
      await tester.pump();
      await tester.pump();
      expect(asked, [false]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a call hung up while joining opens no microphone afterwards',
        (tester) async {
      _noWebRtc();
      late MediaGrant given;
      final joining = Completer<lk.Room>();
      media.grantHold = Completer()
        ..complete(const MediaGrant(url: 'wss://example.test', token: 't'));
      await pump(tester, CallScreen(args: args(outgoing: true)), overrides: [
        roomConnectorProvider.overrideWithValue(
            (grant, {required camera, microphone = true}) {
          given = grant;
          return joining.future;
        })
      ]);
      await tester.pump();
      final grant = given as CallGrant;
      expect((grant.token, grant.wanted()), ('t', true));
      await tester.tap(find.byKey(const ValueKey('call-end')));
      await tester.pump();
      expect(grant.wanted(), isFalse);
      final room = _Room()..me = _Me();
      joining.complete(room);
      await tester.pump(const Duration(seconds: 2));
      expect(room.log, ['disconnect', 'dispose']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a call that looks for its lost connection says so',
        (tester) async {
      final room = await joined(tester, me: _Me());
      Future<void> happens(lk.RoomEvent event) async {
        room.events.streamCtrl.add(event);
        await tester.pump();
        await tester.pump();
      }

      final says = find.text('Холболт сэргэж байна…');
      await happens(lk.ParticipantConnectedEvent(participant: _Peer()));
      for (final lost in const <lk.RoomEvent>[
        lk.RoomReconnectingEvent(),
        lk.RoomResumingEvent(),
      ]) {
        expect(says, findsNothing);
        await happens(lost);
        expect(says, findsOneWidget);
        await happens(const lk.RoomReconnectedEvent());
      }
      expect(says, findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('behind another app the caller still hears of a refusal',
        (tester) async {
      final sounds = _Sounds();
      await joined(tester,
          me: _Me(), overrides: [callSoundsProvider.overrideWithValue(sounds)]);
      _leaveApp(tester);
      await tester.pump(const Duration(seconds: 4));
      expect(sounds.log, ['ringback']);
      media.callState = 'declined';
      await tester.pump(const Duration(seconds: 3));
      expect(sounds.log, ['ringback', 'stop']);
      _backInApp(tester);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('notices are asked for once, when the first call connects',
        (tester) async {
      final asked = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(ScreenAwake.channel, (call) async {
        asked.add(call.method);
        return true;
      });
      addTearDown(
          () => messenger.setMockMethodCallHandler(ScreenAwake.channel, null));
      for (final first in [true, false]) {
        final awake = _Awake();
        final room = await joined(tester,
            me: _Me(),
            overrides: [screenAwakeProvider.overrideWithValue(awake)]);
        // Not while it rings.
        expect(asked, [if (!first) 'notices']);
        room.events.streamCtrl
            .add(lk.ParticipantConnectedEvent(participant: _Peer()));
        for (var i = 0; i < 4; i++) {
          await tester.pump();
        }
        expect(asked, ['notices']);
        // Allowed just now: the notice is put up.
        expect(awake.log,
            ['proximity true', 'inCall true', if (first) 'inCall true']);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('large text leaves the page of a call whole on a small phone',
        (tester) async {
      media.grantHold = Completer<MediaGrant>();
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
      addTearDown(tester.view.resetPadding);
      Future<void> show(CallArgs call, double scale) => pump(
          tester,
          Theme(
              data: AppTheme.dark,
              child: Builder(
                  builder: (context) => MediaQuery(
                      data: MediaQuery.of(context)
                          .copyWith(textScaler: TextScaler.linear(scale)),
                      child: CallScreen(args: call)))),
          overrides: [callVideoFiltersProvider.overrideWithValue(_Filters())]);

      await show(args(outgoing: true, video: true), 2);
      // The clock is light, in the Day theme as well.
      expect(find.byType(DarkSystemUi), findsOneWidget);
      // The names of the filters are as high as they need.
      final filters = find.byKey(const ValueKey('call-filter'));
      await tester.tap(filters);
      await tester.pump();
      expect(
          tester.getSize(find.byKey(const ValueKey('call-filter-glam'))).height,
          greaterThan(50));
      await tester.tap(filters);
      tester.view.physicalSize = const Size(360, 640);
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());

      // One has two lines under it, the other one.
      await show(args(outgoing: false), 1.3);
      double top(String button) => tester
          .getTopLeft(find.descendant(
              of: find.byKey(ValueKey(button)),
              matching: find.byType(Material)))
          .dy;
      expect(top('call-accept'), top('call-decline'));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a microphone switched off while joining stays off',
        (tester) async {
      _noWebRtc();
      final me = _Me(); // LiveKit turns it on when it joins
      final grant = media.grantHold = Completer<MediaGrant>();
      await pump(tester, CallScreen(args: args(outgoing: true)), overrides: [
        roomConnectorProvider.overrideWithValue(
            (_, {required camera, microphone = true}) async => _Room()..me = me)
      ]);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('call-mic')));
      await tester.pump();
      grant.complete(const MediaGrant(url: 'wss://example.test', token: 't'));
      for (var i = 0; i < 3; i++) {
        await tester.pump();
      }
      expect(me.on, isFalse);
      expect(find.text('Дуугүй'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a microphone that did not come on shows as off, and says why',
        (tester) async {
      final me = _Me(allowed: false);
      await joined(tester, me: me);
      expect(find.text('Дуугүй'), findsOneWidget);
      expect(find.textContaining('Микрофон асаж чадсангүй'), findsOneWidget);
      me.allowed = true;
      // Only covered, as by Android's own permission request: not asked
      // again, or each request would bring on the next one.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('Дуугүй'), findsOneWidget);
      // Allowed in the settings: back in the app it is tried again.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('Дуу'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'a voice call is on the earpiece until the loudspeaker is switched on, '
        'and keeps its microphone until it ends', (tester) async {
      final awake = _Awake();
      await joined(tester,
          me: _Me(), overrides: [screenAwakeProvider.overrideWithValue(awake)]);
      expect(awake.log, ['proximity true', 'inCall true']);
      final speaker = find.byKey(const ValueKey('call-speaker'));
      Color? fill() => tester
          .widget<Material>(
              find.descendant(of: speaker, matching: find.byType(Material)))
          .color;
      expect(find.text('Чанга яригч'), findsOneWidget);
      expect(fill(), isNot(Colors.white));
      await tester.tap(speaker);
      await tester.pump();
      expect(fill(), Colors.white);
      expect(awake.log.last, 'proximity false');
      // Back from the background, the service is asked for again: Android
      // refuses it while the app is not seen.
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      expect(awake.log.last, 'inCall true');
      await tester.tap(find.byKey(const ValueKey('call-end')));
      await tester.pump();
      expect(awake.log.skip(4), ['inCall false', 'proximity false']);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets(
        'a voice call can turn the camera on once it is answered, and stays a '
        'voice call when the camera is refused', (tester) async {
      final awake = _Awake();
      final me = _Me();
      final room = await joined(tester,
          me: me, overrides: [screenAwakeProvider.overrideWithValue(awake)]);
      final camera = find.byKey(const ValueKey('call-camera'));
      // Still ringing: nobody is shown to a phone that was not picked up.
      expect(camera, findsNothing);
      room.events.streamCtrl
          .add(lk.ParticipantConnectedEvent(participant: _Peer()));
      await tester.pump();
      await tester.pump();
      expect(camera, findsOneWidget);
      expect(find.byKey(const ValueKey('call-filter')), findsNothing);
      await tester.tap(camera);
      await tester.pump();
      await tester.pump();
      expect(me.cameraAsked, [true]);
      expect(find.textContaining('Камер асаж чадсангүй'), findsOneWidget);
      // Still at the ear: no loudspeaker, no screen kept on, no filters.
      expect(awake.log, ['proximity true', 'inCall true']);
      expect(find.byKey(const ValueKey('call-filter')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'a video call whose camera is refused says so, and asks again only '
        'after a real return', (tester) async {
      final me = _Me();
      final room = await joined(tester, video: true, me: me);
      room.events.streamCtrl
          .add(lk.ParticipantConnectedEvent(participant: _Peer()));
      await tester.pump();
      await tester.pump();
      final off = find.byIcon(Icons.videocam_off_rounded);
      expect(off, findsOneWidget);
      expect(find.textContaining('Камер асаж чадсангүй'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('call-camera')));
      await tester.pump();
      await tester.pump();
      expect(me.cameraAsked, [true]);
      _coverApp(tester);
      await tester.pump();
      expect(me.cameraAsked, [true]);
      expect(off, findsOneWidget);
      // Maybe allowed in the settings since.
      _leaveApp(tester);
      _backInApp(tester);
      await tester.pump();
      expect(me.cameraAsked, [true, true]);
      await tester.pumpWidget(const SizedBox());
    });

    for (final (there, name) in [
      (true, 'an answered call goes on while the caller is there'),
      (false, 'an answered call whose caller is gone ends by itself'),
    ]) {
      testWidgets(name, (tester) async {
        final room = await joined(tester, outgoing: false, me: _Me());
        if (there) room.others[_peer] = _Peer();
        await tester.tap(find.byKey(const ValueKey('call-accept')));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(seconds: 19));
        expect(media.calls, ['answer $_call true', 'grant call $_call']);
        await tester.pump(const Duration(seconds: 2));
        expect(media.calls.contains('end $_call missed=false'), !there);
        expect(find.text('Дуудлага дууссан'),
            there ? findsNothing : findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('the caller is connected once the other person is in the room',
        (tester) async {
      final sounds = _Sounds();
      final room = await joined(tester,
          me: _Me(), overrides: [callSoundsProvider.overrideWithValue(sounds)]);
      expect(sounds.log, ['ringback']);
      // The server's "accepted" did not arrive.
      room.events.streamCtrl
          .add(lk.ParticipantConnectedEvent(participant: _Peer()));
      await tester.pump();
      await tester.pump();
      expect(sounds.log, ['ringback', 'stop']);
      expect(find.text('Дуудаж байна…'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'a late system ring for a call answered here goes away, '
        'and declining it does not end the call', (tester) async {
      final callKit = _CallKit();
      await joined(tester,
          outgoing: false,
          me: _Me(),
          overrides: [callKitProvider.overrideWithValue(callKit)]);
      await tester.tap(find.byKey(const ValueKey('call-accept')));
      await tester.pump();
      await tester.pump();
      expect(media.calls, ['answer $_call true', 'grant call $_call']);
      callKit.add(const CallKitIncoming(_call,
          caller: 'night_owl', callerId: _peer, video: false));
      await tester.pump();
      expect(callKit.ended, ['$_call answeredElsewhere']);
      callKit.add(const CallKitEnded(_call, answered: false));
      await tester.pump();
      expect(media.calls, ['answer $_call true', 'grant call $_call']);
      expect(find.byKey(const ValueKey('call-end')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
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

    testWidgets('two taps on the call button place one call', (tester) async {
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
      final button = find.text('Call');
      media.startCallHold = Completer<String>();
      await tester.tap(button);
      await tester.tap(button);
      media.startCallHold!.complete(_call);
      await tester.pumpAndSettle();
      expect(media.calls, ['start $_peer video=false']);
      expect(find.text('call screen $_call false'), findsOneWidget);
      // A call that rings in before the server has answered goes first; mine
      // must not ring on with nobody here.
      final layer = _layerOver(tester, TextButton)..close(_call);
      await tester.pump();
      media.startCallHold = Completer<String>();
      await tester.tap(button);
      layer.open(const CallArgs(
          callId: 'theirs',
          partnerId: _peer,
          partnerName: 'night_owl',
          video: false,
          outgoing: false));
      media.startCallHold!.complete(_call);
      await tester.pumpAndSettle();
      expect(media.calls.last, 'end $_call missed=false');
      expect(find.text('call screen theirs false'), findsOneWidget);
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

  group('the call above the app', () {
    // The app under the call: a button that counts taps, and whether what
    // plays there (videos, music) may run.
    var taps = 0;
    bool? playing;
    late ProviderContainer scope;

    Future<void> pumpApp(WidgetTester tester,
        {List<Override> overrides = const [], GoRouter? router}) async {
      taps = 0;
      playing = null;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      scope = ProviderContainer(overrides: [
        sessionUserIdProvider.overrideWithValue(_me),
        mediaServiceProvider.overrideWithValue(media),
        ...overrides,
      ]);
      addTearDown(scope.dispose);
      Widget layer(BuildContext context, Widget? child) =>
          CallLayer(child: child!);
      await tester.pumpWidget(UncontrolledProviderScope(
          container: scope,
          child: router != null
              ? MaterialApp.router(builder: layer, routerConfig: router)
              : MaterialApp(
                  builder: layer,
                  home: Scaffold(body: Builder(builder: (context) {
                    playing = TickerMode.of(context);
                    return Align(
                        alignment: Alignment.topLeft,
                        child: TextButton(
                            onPressed: () => taps++,
                            child: const Text('Under the call')));
                  })))));
    }

    const outgoing = CallArgs(
        callId: _call,
        partnerId: _peer,
        partnerName: 'night_owl',
        video: true,
        outgoing: true);

    testWidgets('a call covers the app, and what plays under it stops',
        (tester) async {
      media.grantHold = Completer<MediaGrant>();
      await pumpApp(tester);
      expect(playing, isTrue);
      scope.read(callLayerProvider.notifier).open(outgoing);
      await tester.pump();
      expect(find.text('Дуудаж байна…'), findsOneWidget);
      expect(playing, isFalse);
      expect(find.text('Under the call').hitTestable(), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'made small it sits in a corner, the app works under it, '
        'and a tap brings it back', (tester) async {
      media.grantHold = Completer<MediaGrant>();
      await pumpApp(tester);
      scope.read(callLayerProvider.notifier).open(outgoing);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('call-minimize')));
      await tester.pump();
      // The call goes on: nothing was ended, the controls are just away.
      expect(media.calls, ['grant call $_call']);
      expect(find.byKey(const ValueKey('call-end')), findsNothing);
      expect(find.text('Дуудаж байна…'), findsOneWidget); // in the window
      expect(playing, isTrue);
      await tester.tap(find.text('Under the call'));
      expect(taps, 1);
      // Bottom right corner, inside the screen.
      final window = tester.getRect(find.byKey(const ValueKey('call-small')));
      expect(window.right, lessThanOrEqualTo(390 - 10));
      expect(window.left, greaterThan(195));
      expect(window.bottom, lessThan(844));
      await tester.tap(find.byKey(const ValueKey('call-small')));
      await tester.pump();
      expect(find.byKey(const ValueKey('call-end')), findsOneWidget);
      expect(playing, isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Back makes a call small, and not the page under it go',
        (tester) async {
      // Android 13+ asks the app about Back only when told to.
      final asksUs = <Object?>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
          asksUs.add(call.arguments);
        }
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      media.grantHold = Completer<MediaGrant>();
      final router = GoRouter(routes: [
        GoRoute(
            path: '/',
            builder: (_, __) => const Scaffold(body: Text('Feed page'))),
        GoRoute(
            path: '/chat',
            builder: (_, __) => const Scaffold(body: Text('Chat page'))),
      ]);
      addTearDown(router.dispose);
      await pumpApp(tester, router: router);
      router.push('/chat');
      await tester.pumpAndSettle();
      final layer = scope.read(callLayerProvider.notifier)..open(outgoing);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(scope.read(callLayerProvider)?.small, isTrue);
      expect(find.text('Chat page'), findsOneWidget);
      // Under the small window Back works as usual.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Feed page'), findsOneWidget);
      expect(asksUs.last, isFalse, reason: 'Back leaves the app from here');
      layer.setSmall(_call, false);
      await tester.pump();
      expect(asksUs.last, isTrue, reason: 'the call wants it');
      layer.close(_call);
      await tester.pump();
      expect(asksUs.last, isFalse, reason: 'the feed is as before the call');
      // While one rings in, nothing happens.
      layer.open(_ringsIn);
      await tester.pump();
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pump();
      expect(scope.read(callLayerProvider)?.small, isFalse);
      expect(find.byKey(const ValueKey('call-accept')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the camera goes off while the app is away', (tester) async {
      _noWebRtc();
      final me = _Me()
        ..cameraAllowed = true
        ..cameraOn = true;
      media.grantHold = Completer<MediaGrant>();
      await pumpApp(tester, overrides: [
        roomConnectorProvider.overrideWithValue(
            (grant, {required camera, microphone = true}) async =>
                _Room()..me = me),
      ]);
      scope.read(callLayerProvider.notifier).open(outgoing);
      await tester.pump();
      // The small window draws no picture of mine, which a test could not.
      await tester.tap(find.byKey(const ValueKey('call-minimize')));
      media.grantHold!
          .complete(const MediaGrant(url: 'wss://example.test', token: 't'));
      await tester.pump();
      await tester.pump();
      _leaveApp(tester);
      await tester.pump();
      expect(me.cameraAsked, [false]);
      _backInApp(tester);
      await tester.pump();
      expect(me.cameraAsked, [false, true]);
      expect(find.textContaining('Камер асаж чадсангүй'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the small window can be dragged and settles on a side',
        (tester) async {
      media.grantHold = Completer<MediaGrant>();
      await pumpApp(tester);
      scope.read(callLayerProvider.notifier).open(outgoing);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('call-minimize')));
      await tester.pump();
      final small = find.byKey(const ValueKey('call-small'));
      await tester.drag(small, const Offset(-220, -300));
      await tester.pump();
      final window = tester.getRect(small);
      expect(window.left, 10); // the left side now
      expect(window.top, greaterThanOrEqualTo(10));
      expect(media.calls, ['grant call $_call']); // a drag is not a tap
      expect(find.byKey(const ValueKey('call-end')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('when the call ends its window goes away', (tester) async {
      media.grantHold = Completer<MediaGrant>();
      await pumpApp(tester);
      scope.read(callLayerProvider.notifier).open(outgoing);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('call-minimize')));
      await tester.pump();
      media.status.add(_info('declined'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Дуудлагаас татгалзлаа'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(scope.read(callLayerProvider), isNull);
      expect(find.byKey(const ValueKey('call-small')), findsNothing);
      expect(playing, isTrue);
    });

    testWidgets('an incoming call cannot be made small before it is answered',
        (tester) async {
      await pumpApp(tester);
      scope.read(callLayerProvider.notifier).open(const CallArgs(
          callId: _call,
          partnerId: _peer,
          partnerName: 'night_owl',
          video: false,
          outgoing: false));
      await tester.pump();
      expect(find.byKey(const ValueKey('call-accept')), findsOneWidget);
      expect(find.byKey(const ValueKey('call-minimize')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('calling while a call is on brings that call back',
        (tester) async {
      media.grantHold = Completer<MediaGrant>();
      await pumpApp(tester);
      final context = tester.element(find.text('Under the call'));
      scope.read(callLayerProvider.notifier).open(outgoing);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('call-minimize')));
      await tester.pump();
      await startCallFlow(context,
          partnerId: 'someone-else', partnerName: 'other', video: false);
      await tester.pump();
      // Nobody else was rung; the call on now is full screen again.
      expect(media.calls, ['grant call $_call']);
      expect(scope.read(callLayerProvider)?.small, isFalse);
      expect(find.byKey(const ValueKey('call-end')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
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

    Future<GoRouter> watch(WidgetTester tester, {CallKitChannel? callKit}) =>
        pump(tester, const IncomingCallWatcher(child: Text('home')),
            overrides: [
              incomingCallUserProvider.overrideWithValue(() => _me),
              incomingCallAuthEventsProvider.overrideWithValue(auth.stream),
              pushChannelProvider.overrideWithValue(push),
              if (callKit != null) callKitProvider.overrideWithValue(callKit),
            ]);

    testWidgets('the phone registers for calls that ring with the app closed',
        (tester) async {
      await watch(tester, callKit: _CallKit());
      await tester.pump();
      expect(media.voip, ['production alert=null']);
    });

    testWidgets('a call ringing on the system screen does not ring twice',
        (tester) async {
      final callKit = _CallKit();
      await watch(tester, callKit: callKit);
      await tester.pump();
      media.channelStatus!(RealtimeSubscribeStatus.subscribed);
      media.onIncoming!(_ringingMe());
      await tester.pump(const Duration(seconds: 1));
      callKit.add(const CallKitIncoming(_call,
          caller: 'night_owl', callerId: _peer, video: false));
      await tester.pump(const Duration(seconds: 4));
      expect(find.textContaining('call screen'), findsNothing);
    });

    testWidgets('without the system screen the app rings after a moment',
        (tester) async {
      await watch(tester, callKit: _CallKit());
      await tester.pump();
      media.channelStatus!(RealtimeSubscribeStatus.subscribed);
      media.onIncoming!(_ringingMe());
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('call screen'), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('call screen $_call false'), findsOneWidget);
    });

    testWidgets('answered on the system screen opens the call, joined',
        (tester) async {
      final callKit = _CallKit();
      await watch(tester, callKit: callKit);
      callKit.add(const CallKitIncoming(_call,
          caller: 'night_owl', callerId: _peer, video: false));
      callKit.add(const CallKitAnswered(_call));
      await tester.pumpAndSettle();
      expect(find.text('call screen $_call false'), findsOneWidget);
      expect(lastCallArgs?.answered, isTrue);
      expect(lastCallArgs?.partnerName, 'night_owl');
    });

    testWidgets('declined on the system screen declines the call',
        (tester) async {
      final callKit = _CallKit();
      await watch(tester, callKit: callKit);
      callKit.add(const CallKitIncoming(_call,
          caller: 'night_owl', callerId: _peer, video: false));
      callKit.add(const CallKitEnded(_call, answered: false));
      await tester.pump();
      await tester.pump();
      expect(media.calls, contains('answer $_call false'));
    });

    testWidgets('the system screen stops when the caller gives up',
        (tester) async {
      final callKit = _CallKit();
      await watch(tester, callKit: callKit);
      callKit.add(const CallKitIncoming(_call,
          caller: 'night_owl', callerId: _peer, video: false));
      await tester.pump();
      media.callState = 'cancelled';
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(callKit.ended, ['$_call remote']);
    });

    testWidgets('a call ringing over the live channel opens the call screen',
        (tester) async {
      await watch(tester);
      expect(media.joins, 1);
      media.channelStatus!(RealtimeSubscribeStatus.subscribed);
      media.onIncoming!(_ringingMe());
      await tester.pumpAndSettle();
      expect(find.text('call screen $_call false'), findsOneWidget);
    });

    testWidgets('no call rings in the app while I am live', (tester) async {
      GoLiveScreen.onAir.add('my live');
      addTearDown(GoLiveScreen.onAir.clear);
      await watch(tester);
      media.channelStatus!(RealtimeSubscribeStatus.subscribed);
      media.onIncoming!(_ringingMe());
      await tester.pumpAndSettle();
      expect(find.textContaining('call screen'), findsNothing);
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
