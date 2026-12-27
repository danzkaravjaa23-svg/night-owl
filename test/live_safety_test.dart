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
  @override
  Future<MediaGrant> grant(String kind, String id) async {
    joined.add(id);
    return const MediaGrant(url: 'wss://example.test', token: 't');
  }

  final joined = <String>[];
  @override
  Future<List<LiveItem>> activeLives({String? userId}) async => const [
        LiveItem(id: 'next', userId: 'n', title: '', viewers: 1, username: 'n')
      ];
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
  @override
  UnmodifiableMapView<String, lk.RemoteParticipant> get remoteParticipants =>
      UnmodifiableMapView(const {});
  @override
  Future<void> disconnect() async {}
  @override
  Future<bool> dispose() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Reports reports;
  late _Blocks blocks;
  late _Media media;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    reports = _Reports();
    blocks = _Blocks();
    media = _Media();
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-only-anon-key',
      debug: false,
      httpClient: MockClient((request) async => http.Response(
          jsonEncode(switch (request.url.pathSegments.last) {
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
          request: request)),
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
          roomConnectorProvider.overrideWithValue(
              (grant, {required camera, microphone = true}) async => _Room()),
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
