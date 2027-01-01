import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:night_owl_ub/core/services/screen_awake.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/calls/screens/call_screen.dart'
    show roomConnectorProvider;
import 'package:night_owl_ub/features/live/providers/live_provider.dart';
import 'package:night_owl_ub/features/live/screens/live_pager.dart';
import 'package:night_owl_ub/features/live/screens/live_viewer_screen.dart';
import 'package:night_owl_ub/features/live/services/media_service.dart';
import 'package:night_owl_ub/features/post/services/content_publication.dart';
import 'package:night_owl_ub/features/live/widgets/live_comments.dart';
import 'package:night_owl_ub/features/profile/services/block_report_service.dart';
import 'package:night_owl_ub/features/profile/services/report_submission_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// A live and its comments can be reported, and the people in it blocked,
/// without leaving it. Google Play and the App Store both ask for it.
const _me = '10000000-0000-0000-0000-000000000001';
const _host = '20000000-0000-0000-0000-000000000002';
const _rude = '30000000-0000-0000-0000-000000000003';
const _live = '40000000-0000-0000-0000-000000000004';

class _Session extends PublicationSession {
  @override
  String get ownerId => _me;
  @override
  String get token => 'captured-token';
  @override
  bool get isCurrent => true;
  @override
  void close() {}
}

class _Reports extends ReportSubmissionService {
  final sent = <String>[];
  @override
  PublicationSession captureSession() => _Session();
  @override
  Stream<void> get sessionChanges => const Stream.empty();
  @override
  Future<void> submit(PublicationSession session,
          {required String targetType,
          required String targetId,
          required String reason,
          String? details}) async =>
      sent.add('$targetType $targetId $reason $details');
}

class _Blocks extends BlockMutationService {
  final blocked = <String>[];
  @override
  PublicationSession captureSession() => _Session();
  @override
  Future<void> setBlocked(PublicationSession session, String target,
          {required bool blocked}) async =>
      this.blocked.add(target);
}

class _Media extends MediaService {
  /// This phone has no connection.
  bool offline = false;
  @override
  Future<MediaGrant> grant(String kind, String id) async {
    joined.add(id);
    if (offline) throw const MediaFailure('Сүлжээ алга.');
    return const MediaGrant(url: 'wss://example.test', token: 't');
  }

  final joined = <String>[];
  List<LiveItem> lives = const [
    LiveItem(id: 'next', userId: 'n', title: '', viewers: 1, username: 'n')
  ];
  int asked = 0;
  @override
  Future<List<LiveItem>> activeLives({String? userId}) async {
    asked++;
    if (offline) throw const MediaFailure('Сүлжээ алга.');
    return lives;
  }

  final removed = <String>[];
  @override
  Future<void> removeViewer(String liveId, String userId) async =>
      removed.add('$liveId $userId');
}

/// A live room that never connects anywhere.
class _Room extends Fake implements lk.Room {
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
  @override
  lk.EventsListener<lk.RoomEvent> createListener({bool synchronized = false}) =>
      lk.EventsListener<lk.RoomEvent>(events, synchronized: synchronized);
  @override
  final events = lk.EventsEmitter<lk.RoomEvent>();
  final others = <String, lk.RemoteParticipant>{};
  @override
  UnmodifiableMapView<String, lk.RemoteParticipant> get remoteParticipants =>
      UnmodifiableMapView(others);
  @override
  Future<void> disconnect() async {}
  @override
  Future<bool> dispose() async => true;
}

/// The person who is live, without a camera.
class _Host extends Fake implements lk.RemoteParticipant {
  @override
  String get identity => _host;
  @override
  List<lk.RemoteTrackPublication<lk.RemoteVideoTrack>>
      get videoTrackPublications => const [];
}

class _Awake extends ScreenAwake {
  final log = <String>[];
  @override
  void hold() => log.add('hold');
  @override
  void release() => log.add('release');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Reports reports;
  late _Blocks blocks;
  late _Media media;
  late _Awake awake;
  late List<_Room> rooms;
  late int commentsRead;

  setUp(() async {
    awake = _Awake();
    rooms = [];
    commentsRead = 0;
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    reports = _Reports();
    blocks = _Blocks();
    media = _Media();
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-only-anon-key',
      debug: false,
      httpClient: MockClient((request) async {
        final table = request.url.pathSegments.last;
        if (table == 'live_comments') commentsRead++;
        return http.Response(
          jsonEncode(switch (table) {
            'live_streams' => [
                {'id': _live, 'user_id': _host, 'is_live': true}
              ],
            'profiles' => [
                {'id': _host, 'username': 'dj_owl', 'full_name': 'DJ'},
                if (!request.url.query.contains('id=eq.'))
                  {'id': _rude, 'username': 'rude_one', 'full_name': null},
              ],
            'live_comments' => [
                {
                  'id': 'c2',
                  'stream_id': _live,
                  'user_id': _me,
                  'text': 'Сайхан байна',
                  'created_at': '2026-12-18T20:01:00Z'
                },
                {
                  'id': 'c1',
                  'stream_id': _live,
                  'user_id': _rude,
                  'text': 'Муухай үг',
                  'created_at': '2026-12-18T20:00:00Z'
                },
              ],
            _ => [],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
          request: request);
      }),
      authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          detectSessionInUri: false,
          localStorage: EmptyLocalStorage()),
    );
  });
  tearDown(() async => Supabase.instance.dispose());

  Future<void> watch(WidgetTester tester,
      {Set<String> blockedIds = const {},
      Widget page = const LiveViewerScreen(liveId: _live)}) async {
    // Tall enough for the whole list of reasons.
    tester.view.physicalSize = const Size(390, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(_me),
          mediaServiceProvider.overrideWithValue(media),
          screenAwakeProvider.overrideWithValue(awake),
          roomConnectorProvider.overrideWithValue(
              (grant, {required camera, microphone = true}) async {
            rooms.add(_Room());
            return rooms.last;
          }),
          reportSubmissionServiceProvider.overrideWithValue(reports),
          blockMutationServiceProvider.overrideWithValue(blocks),
          blockedIdsProvider.overrideWith((_) async => blockedIds),
        ],
        child: MaterialApp(home: page)));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> settleSheet(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('the person who is live can be reported from the live',
      (tester) async {
    await watch(tester);
    await tester.tap(find.byKey(const ValueKey('live-viewer-menu')));
    await settleSheet(tester);
    expect(find.text('@dj_owl-г блоклох'), findsOneWidget);
    await tester.tap(find.text('Мэдээлэх'));
    await settleSheet(tester);
    await tester.tap(find.byKey(const ValueKey('report-reason-child_safety')));
    await tester.pump();
    await tester.enterText(
        find.widgetWithText(TextField, 'Нэмэлт тайлбар (сонголтоор)'),
        'Хүүхэд байна');
    await tester.pump();
    await tester.tap(find.text('Модераторт илгээх'));
    await settleSheet(tester);
    expect(reports.sent, [
      'user $_host child_safety '
          'Live үзэж байхдаа мэдээлсэн ($_live)\nХүүхэд байна'
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('holding a comment reports or blocks the person who wrote it',
      (tester) async {
    await watch(tester);
    await tester.longPress(find.textContaining('Муухай үг'));
    await settleSheet(tester);
    expect(find.text('@rude_one-г блоклох'), findsOneWidget);
    await tester.tap(find.text('Мэдээлэх'));
    await settleSheet(tester);
    await tester.tap(find.byKey(const ValueKey('report-reason-harassment')));
    await tester.pump();
    await tester.tap(find.text('Модераторт илгээх'));
    await settleSheet(tester);
    expect(reports.sent,
        ['user $_rude harassment Live-ийн сэтгэгдэл: “Муухай үг”']);

    await tester.longPress(find.textContaining('Муухай үг'));
    await settleSheet(tester);
    await tester.tap(find.text('@rude_one-г блоклох'));
    await settleSheet(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Блоклох'));
    await settleSheet(tester);
    expect(blocks.blocked, [_rude]);
    await tester.pumpWidget(const SizedBox());
  });

  const goesOn = [
    LiveItem(
        id: _live, userId: _host, title: '', viewers: 1, username: 'dj_owl')
  ];
  const wait = Duration(seconds: 4);

  testWidgets('a viewer who lost the connection is back as soon as it is there',
      (tester) async {
    await watch(tester);
    media
      ..lives = goesOn
      ..offline = true;
    // ignore: invalid_use_of_internal_member
    rooms.single.events.emit(lk.RoomDisconnectedEvent());
    await tester.pump();
    await tester.pump();
    expect(find.text('Холбогдож байна…'), findsOneWidget);
    expect(find.text('Live дууслаа'), findsNothing);
    media.offline = false;
    await tester.pump(wait);
    await tester.pump();
    expect(rooms, hasLength(2));
    expect(find.byType(LiveComments), findsOneWidget);

    // Without a connection for longer, the person is asked.
    media.offline = true;
    // ignore: invalid_use_of_internal_member
    rooms.last.events.emit(lk.RoomDisconnectedEvent());
    for (var i = 0; i < 5; i++) {
      await tester.pump(wait);
    }
    await tester.pump();
    expect(find.byKey(const ValueKey('live-viewer-retry')), findsOneWidget);
    expect(rooms, hasLength(2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a host who is gone for a moment has not ended the live',
      (tester) async {
    await watch(tester);
    final room = rooms.single;
    void gone() {
      room.others.clear();
      // ignore: invalid_use_of_internal_member
      room.events.emit(lk.ParticipantDisconnectedEvent(participant: _Host()));
    }

    room.others[_host] = _Host();
    media.lives = goesOn;
    gone();
    await tester.pump();
    await tester.pump();
    expect(media.asked, 1);
    expect(find.text('Live дууслаа'), findsNothing);
    room.others[_host] = _Host();
    await tester.pump(wait);
    await tester.pump(wait);
    expect(media.asked, 1, reason: 'the host is back');
    expect(awake.log, ['hold']);

    media.lives = const [];
    gone();
    await tester.pump();
    await tester.pump();
    expect(find.text('Live дууслаа'), findsOneWidget);
    expect(media.joined, [_live]);
    // Somebody may have fallen asleep over it.
    expect(awake.log, ['hold', 'release']);
    await tester.pumpWidget(const SizedBox());
    expect(awake.log, ['hold', 'release']);
  });

  testWidgets('the list of lives is not asked for behind another app',
      (tester) async {
    media.offline = true; // only the questions count here
    await watch(tester, page: const LivePager(liveId: _live));
    expect(media.asked, 1);
    void go(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);
    go(const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused
    ]);
    await tester.pump(const Duration(minutes: 2));
    expect(media.asked, 1);
    go(const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed
    ]);
    await tester.pump(const Duration(seconds: 30));
    expect(media.asked, 2);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a broken channel of the comments is joined again',
      (tester) async {
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(_me),
          mediaServiceProvider.overrideWithValue(media),
          blockedIdsProvider.overrideWith((_) async => <String>{}),
        ],
        child: const MaterialApp(
            home: Scaffold(body: LiveComments(liveId: _live)))));
    await tester.pump();
    await tester.pump();
    expect(commentsRead, 1);
    // No answer to the joining: given up after ten seconds.
    await tester.pump(const Duration(seconds: 11));
    expect(find.textContaining('Муухай үг'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(commentsRead, 2);
    expect(find.textContaining('Муухай үг'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a pull that starts on the comments brings the next live',
      (tester) async {
    await watch(tester, page: const LivePager(liveId: _live));
    expect(media.joined, [_live]);
    await tester.fling(
        find.textContaining('Муухай үг'), const Offset(0, -500), 1500);
    for (var i = 0; i < 2; i++) {
      await settleSheet(tester);
    }
    expect(media.joined, [_live, 'next']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('who I block in my own live leaves it, in another one stays',
      (tester) async {
    // Tall enough for the whole list of reasons.
    tester.view.physicalSize = const Size(390, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final (mine, reported) in [
      (true, false),
      (true, true),
      (false, false),
      (false, true)
    ]) {
      final media = _Media();
      await tester.pumpWidget(ProviderScope(
          key: UniqueKey(),
          overrides: [
            sessionUserIdProvider.overrideWithValue(_host),
            reportSubmissionServiceProvider.overrideWithValue(reports),
            mediaServiceProvider.overrideWithValue(media),
            blockMutationServiceProvider.overrideWithValue(blocks),
            blockedIdsProvider.overrideWith((_) async => <String>{}),
          ],
          child: MaterialApp(
              home:
                  Scaffold(body: LiveComments(liveId: _live, mine: mine)))));
      await settleSheet(tester);
      await tester.longPress(find.textContaining('Муухай үг'));
      await settleSheet(tester);
      if (reported) {
        await tester.tap(find.text('Мэдээлэх'));
        await settleSheet(tester);
        await tester.tap(find.text('Надад зүгээр л таалагдахгүй байна'));
        await tester.pump();
      }
      await tester.tap(find.text('@rude_one-г блоклох'));
      await settleSheet(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Блоклох'));
      await settleSheet(tester);
      expect(media.removed, mine ? ['$_live $_rude'] : isEmpty,
          reason: 'by way of the report: $reported');
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('my own comment offers nothing, a blocked one is not shown',
      (tester) async {
    await watch(tester, blockedIds: {_rude});
    expect(find.textContaining('Муухай үг'), findsNothing);
    await tester.longPress(find.textContaining('Сайхан байна'));
    await settleSheet(tester);
    expect(find.text('Мэдээлэх'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
