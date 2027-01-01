import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_dates.dart';
import 'package:night_owl_ub/features/dm/services/chat_typing.dart';
import 'package:night_owl_ub/core/constants/stickers.dart';
import 'package:night_owl_ub/core/utils/chat_links.dart';
import 'package:night_owl_ub/core/widgets/owl_sticker.dart';
import 'package:night_owl_ub/features/dm/screens/dm_thread_screen.dart';
import 'package:night_owl_ub/features/dm/widgets/message_text.dart';
import 'package:night_owl_ub/features/dm/services/chat_attachments.dart';
import 'package:night_owl_ub/features/dm/services/chat_media.dart';
import 'package:night_owl_ub/features/dm/services/lost_chat.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_media_preview.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_shared.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_video.dart';

const _me = '10000000-0000-0000-0000-000000000001';
const _friend = '10000000-0000-0000-0000-0000000000f1';
const _peer = '10000000-0000-0000-0000-000000000003';
const _old = '30000000-0000-0000-0000-000000000001';
const _fresh = '30000000-0000-0000-0000-000000000002';
const _edited = '30000000-0000-0000-0000-000000000003';
const _clip = '30000000-0000-0000-0000-000000000004';

/// A 1x1 PNG.
final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

class _Picker extends ChatMediaPicker {
  int photos = 0, videos = 0, uploads = 0;
  bool tooLarge = false, offline = false;
  Completer<void>? choosing; // the phone prepares what was chosen
  @override
  Future<List<ChatMediaPick>> gallery({void Function()? onMore}) async {
    await choosing?.future;
    return [for (var i = 0; i < several; i++) ChatMediaPick.photo(_png)];
  }

  int several = 1;
  Completer<void>? gate; // the photos wait for it
  @override
  Future<String> uploadPhoto(Uint8List bytes, String ownerId) async {
    if (gate == null) return super.uploadPhoto(bytes, ownerId);
    await gate!.future;
    return '$ownerId/${++uploads}.jpg';
  }

  @override
  Future<List<ChatMediaPick>> cameraPhoto() async {
    photos++;
    return [ChatMediaPick.photo(_png)];
  }

  @override
  Future<List<ChatMediaPick>> cameraVideo() async {
    videos++;
    return [ChatMediaPick.video(XFile('/fixture/clip.mp4'))];
  }

  @override
  Future<String> uploadVideo(XFile video, String ownerId) async {
    if (tooLarge) throw const ChatVideoTooLarge();
    if (offline) throw Exception('offline');
    uploads++;
    return '$ownerId/777.mp4';
  }
}

/// Records until something else ends it.
class _Recorder extends VoiceRecorder {
  bool ended = false;
  @override
  bool get available => true;
  @override
  Future<void> start() async {}
  @override
  Future<double?> level() async => ended ? null : .5;
  @override
  Future<VoiceClip?> stop({bool leaveSession = false}) async =>
      const VoiceClip('/fixture/voice.m4a', Duration(seconds: 3));
  @override
  Future<void> cancel() async {}
}

/// A player that is ready at once and plays nothing.
class _VideoPlatform extends VideoPlayerPlatform {
  final _streams = <int, StreamController<VideoEvent>>{};
  int _nextId = 0;

  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async {
    final id = ++_nextId;
    _streams[id] = StreamController<VideoEvent>()
      ..add(VideoEvent(
          eventType: VideoEventType.initialized,
          duration: const Duration(seconds: 8),
          size: const Size(360, 640)));
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _streams[playerId]!.stream;
  @override
  Future<void> dispose(int playerId) async => _streams[playerId]!.close();
  @override
  Future<void> play(int playerId) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {}
  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;
  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const SizedBox.expand();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, List<Map<String, dynamic>>> calls;
  late List<String> storageUploads;
  Completer<void>? unanswered; // a message waits for it
  late _Picker picker;
  late String? clipboard;
  late List<Map<String, dynamic>> older;
  late List<Map<String, dynamic>> reactions;
  late int relationshipChecks;
  late String blocked; // 'me': I blocked them, 'them': they blocked me
  late bool hides; // the server before 202612280103: from both of them
  late bool noBlocks; // the question about my blocks fails
  late String name; // the other person's
  late int chats; // how many a message can be sent on to

  http.Response json(http.Request request, Object? body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          request: request, headers: {'content-type': 'application/json'});

  List<Map<String, dynamic>> messages() => [
        ...older,
        {
          'id': _old,
          'sender_id': _peer,
          'receiver_id': _me,
          'body': 'meet at nine',
          'created_at': '2026-10-20T04:00:00Z',
        },
        {
          'id': _edited,
          'sender_id': _me,
          'receiver_id': _peer,
          'body': 'see you there',
          'created_at': '2026-10-21T04:00:00Z',
          'edited_at': '2026-10-21T04:03:00Z',
        },
        {
          'id': _clip,
          'sender_id': _peer,
          'receiver_id': _me,
          'body': chatVideoLabel,
          'media_path': '$_peer/1.mp4',
          'created_at': '2026-10-21T05:00:00Z',
        },
        {
          'id': _fresh,
          'sender_id': _me,
          'receiver_id': _peer,
          'body': 'fresh one',
          'created_at': DateTime.now()
              .toUtc()
              .subtract(const Duration(minutes: 2))
              .toIso8601String(),
        },
      ];

  http.Response reply(http.Request request) {
    final path = request.url.path;
    if (path.contains('/storage/v1/object/')) {
      if (request.method == 'POST' && !path.contains('/sign/')) {
        storageUploads.add(path.split('/storage/v1/object/').last);
        return json(request, {'Key': 'chat/fixture', 'Id': 'fixture'});
      }
      return json(request, {'message': 'no fixture media'}, 400);
    }
    if (path.endsWith('/profiles')) {
      return json(request, {'id': _peer, 'username': name});
    }
    if (path.endsWith('/get_relationship')) {
      relationshipChecks++;
      return json(
          request,
          blocked.isEmpty
              ? {'dm_state': 'accepted', 'can_view': true}
              : {'dm_state': 'blocked', 'blocked': true});
    }
    if (path.endsWith('/blocks')) {
      if (noBlocks) return json(request, {'message': 'offline'}, 500);
      if (request.method == 'DELETE') blocked = '';
      return json(request, [
        if (blocked == 'me') {'blocked_id': _peer}
      ]);
    }
    if (path.endsWith('/messages') && request.method == 'GET') {
      final media = request.url.queryParameters['media_path'];
      return json(request, [
        if (!hides || blocked.isEmpty)
          for (final m in messages())
            if (media == null ||
                (m['media_path'] != null) == media.contains('not'))
              m
      ]);
    }
    if (path.contains('/rpc/')) {
      final name = path.split('/rpc/').last;
      final body = request.body.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(request.body) as Map<String, dynamic>? ?? {};
      calls.putIfAbsent(name, () => []).add(body);
      if (name == 'my_chat_state') return json(request, const <Object>[]);
      if (name == 'dm_conversations') {
        return json(request, [
          {'partner_id': _friend, 'partner_username': 'friend', 'last_at': '1'},
          for (var i = 1; i < chats; i++)
            {
              'partner_id': '$i',
              'partner_username': 'more $i',
              'last_at': '0.${99 - i}' // the newest first
            }
        ]);
      }
      if (name == 'conversation_reactions') return json(request, reactions);
      if (name == 'send_chat_message') {
        return json(request, '30000000-0000-0000-0000-0000000000aa');
      }
    }
    return json(request, null);
  }

  Future<void> render(WidgetTester tester,
      {Size size = const Size(390, 1000)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() async => tester.pumpWidget(const SizedBox()));
    await tester.pumpWidget(const ProviderScope(
        child: MaterialApp(home: DmThreadScreen(threadId: _peer))));
    await tester.pumpAndSettle();
  }

  Future<void> openMenu(WidgetTester tester, String text) async {
    await tester.longPress(find.text(text).first);
    await tester.pumpAndSettle();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    calls = {};
    storageUploads = [];
    clipboard = null;
    older = [];
    reactions = [];
    relationshipChecks = 0;
    blocked = '';
    hides = noBlocks = false;
    name = 'peer';
    chats = 1;
    unanswered = null;
    picker = _Picker();
    ChatMediaPicker.instance = picker;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    await Supabase.initialize(
        url: 'https://fixture.example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: MockClient((request) async {
          if (request.url.path == '/auth/v1/token') {
            final payload = base64Url
                .encode(utf8.encode(jsonEncode({
                  'sub': _me,
                  'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
                })))
                .replaceAll('=', '');
            return json(request, {
              'access_token': 'fixture.$payload.fixture',
              'refresh_token': 'fixture-refresh',
              'token_type': 'bearer',
              'expires_in': 3600,
              'user': {
                'id': _me,
                'aud': 'authenticated',
                'created_at': '2026-10-20T00:00:00Z'
              },
            });
          }
          final answer = reply(request);
          if (request.url.path.endsWith('/send_chat_message')) {
            await unanswered?.future;
          }
          return answer;
        }));
    await Supabase.instance.client.auth.signInWithPassword(
        email: 'fixture@example.test', password: 'fixture-password');
  });

  tearDown(() async {
    ChatMediaPicker.instance = const ChatMediaPicker();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    await Supabase.instance.dispose();
  });

  testWidgets('old days show the full date; an edited message says so',
      (tester) async {
    await render(tester);
    // Messages from October sit under a date with its year, not "10/20".
    expect(find.text(chatDayLabel(DateTime(2026, 10, 20))), findsOneWidget);
    expect(find.text(chatDayLabel(DateTime(2026, 10, 21))), findsOneWidget);
    // Two minutes old: just after midnight that was yesterday.
    final now = DateTime.now();
    final today = now.subtract(const Duration(minutes: 2)).day == now.day;
    expect(find.text(today ? 'Өнөөдөр' : 'Өчигдөр'), findsOneWidget);
    expect(find.textContaining('Засварласан'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a chat with somebody I blocked is read, not written',
      (tester) async {
    blocked = 'me';
    await render(tester);
    expect(find.text('meet at nine'), findsOneWidget);
    expect(find.text('Блоклосон'), findsOneWidget); // where "online" stands
    expect(find.byType(TextField), findsNothing);
    await openMenu(tester, 'meet at nine');
    expect(find.byKey(const ValueKey('copy-message')), findsOneWidget);
    for (final gone in ['reply-message', 'pin-message']) {
      expect(find.byKey(ValueKey(gone)), findsNothing);
    }
    await tester.tapAt(const Offset(20, 60));
    await tester.pumpAndSettle();

    // The block goes over a connection of its own.
    await http.runWithClient(() async {
      await tester.tap(find.text('Блокоо цуцлах'));
      await tester.pumpAndSettle();
    }, () => MockClient((request) async => reply(request)));
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('meet at nine'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('unblocked in the chat, hidden messages come back at once',
      (tester) async {
    blocked = 'me';
    hides = true;
    await render(tester);
    expect(find.text('meet at nine'), findsNothing);
    await http.runWithClient(() async {
      await tester.tap(find.text('Блокоо цуцлах'));
      await tester.pumpAndSettle();
    }, () => MockClient((request) async => reply(request)));
    expect(find.text('meet at nine'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a lost answer does not empty the chat with somebody I blocked',
      (tester) async {
    blocked = 'me';
    await render(tester);
    expect(find.text('meet at nine'), findsOneWidget);
    noBlocks = true;
    final before = relationshipChecks;
    await tester.pump(const Duration(seconds: 16)); // the next look
    await tester.pumpAndSettle();
    expect(relationshipChecks, greaterThan(before));
    expect(find.text('meet at nine'), findsOneWidget);
    expect(find.text('Блокоо цуцлах'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a chat with somebody who blocked me shows nothing',
      (tester) async {
    blocked = 'them';
    await render(tester);
    expect(find.text('meet at nine'), findsNothing);
    expect(find.text('Блокоо цуцлах'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a video message shows its poster tile, not a broken photo',
      (tester) async {
    await render(tester);
    expect(find.byType(ChatVideoTile), findsOneWidget);
    // The default "video" text is the tile itself, not repeated as a bubble.
    expect(find.text(chatVideoLabel), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the menu offers copy and delete-for-me; edit only while fresh',
      (tester) async {
    await render(tester);
    await openMenu(tester, 'meet at nine');
    expect(find.byKey(const ValueKey('copy-message')), findsOneWidget);
    expect(find.byKey(const ValueKey('delete-for-me')), findsOneWidget);
    // Not mine: no edit, no unsend.
    expect(find.byKey(const ValueKey('edit-message')), findsNothing);
    expect(find.byKey(const ValueKey('unsend-message')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('copy-message')));
    await tester.pumpAndSettle();
    expect(clipboard, 'meet at nine');
    expect(find.text('Хуулагдлаа'), findsOneWidget);

    // Mine, but sent weeks ago: the 15 minutes are over.
    await openMenu(tester, 'see you there');
    expect(find.byKey(const ValueKey('edit-message')), findsNothing);
    expect(find.byKey(const ValueKey('unsend-message')), findsOneWidget);
    await tester.tapAt(const Offset(20, 60));
    await tester.pumpAndSettle();

    await openMenu(tester, 'fresh one');
    expect(find.byKey(const ValueKey('edit-message')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('editing rewrites my message and marks it edited',
      (tester) async {
    await render(tester);
    await tester.enterText(find.byType(TextField), 'my draft');
    await openMenu(tester, 'fresh one');
    await tester.tap(find.byKey(const ValueKey('edit-message')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('edit-preview')), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'fresh one');
    // While editing there is no camera: the row belongs to the text.
    expect(find.byKey(const ValueKey('chat-attach')), findsNothing);

    await tester.enterText(find.byType(TextField), 'fixed one');
    await tester.tap(find.byTooltip('Мессеж илгээх'));
    await tester.pumpAndSettle();
    expect(calls['edit_chat_message'], [
      {'p_message': _fresh, 'p_body': 'fixed one'}
    ]);
    // Nothing new was sent.
    expect(calls['send_chat_message'], isNull);
    expect(find.text('fixed one'), findsOneWidget);
    expect(find.text('fresh one'), findsNothing);
    expect(find.textContaining('Засварласан'), findsNWidgets(2));
    expect(find.byKey(const ValueKey('edit-preview')), findsNothing);
    // The draft typed before editing comes back.
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'my draft');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('backing out of an edit changes nothing', (tester) async {
    await render(tester);
    await openMenu(tester, 'fresh one');
    await tester.tap(find.byKey(const ValueKey('edit-message')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'never mind');
    await tester.tap(find.byTooltip('Засахыг болих'));
    await tester.pumpAndSettle();
    expect(calls['edit_chat_message'], isNull);
    expect(find.text('fresh one'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('words that were not sent wait in the field of the chat',
      (tester) async {
    String field() =>
        tester.widget<TextField>(find.byType(TextField)).controller!.text;
    await render(tester);
    await tester.enterText(find.byType(TextField), 'half written');
    // While a message is being edited its text is no draft.
    await openMenu(tester, 'fresh one');
    await tester.tap(find.byKey(const ValueKey('edit-message')));
    await tester.pumpAndSettle();
    expect(field(), 'fresh one');
    await tester.pumpWidget(const SizedBox());

    await render(tester);
    expect(field(), 'half written');
    // Once they are sent nothing waits any more.
    await tester.tap(find.byTooltip('Мессеж илгээх'));
    await tester.pumpAndSettle();
    expect(calls['send_direct_message']!.single['p_body'], 'half written');
    await tester.pumpWidget(const SizedBox());
    await render(tester);
    expect(field(), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets("the phone's back button closes the emoji panel, not the chat",
      (tester) async {
    await render(tester);
    await tester.tap(find.byTooltip('Emoji / Sticker'));
    await tester.pumpAndSettle();
    expect(find.text('Sticker'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Sticker'), findsNothing);
    expect(find.text('meet at nine'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('delete-for-me removes the message on my side after a yes',
      (tester) async {
    await render(tester);
    await openMenu(tester, 'meet at nine');
    await tester.tap(find.byKey(const ValueKey('delete-for-me')));
    await tester.pumpAndSettle();
    expect(find.text('Зөвхөн танаас устгах уу?'), findsOneWidget);
    // "No" keeps it.
    await tester.tap(find.text('Болих'));
    await tester.pumpAndSettle();
    expect(calls['hide_chat_message'], isNull);
    expect(find.text('meet at nine'), findsOneWidget);

    await openMenu(tester, 'meet at nine');
    await tester.tap(find.byKey(const ValueKey('delete-for-me')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-delete-for-me')));
    await tester.pumpAndSettle();
    expect(calls['hide_chat_message'], [
      {'p_message': _old}
    ]);
    expect(find.text('meet at nine'), findsNothing);
    // Unsend (both sides) was not used.
    expect(calls['unsend_message'], isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a camera photo waits in the preview until Send is pressed',
      (tester) async {
    await render(tester);
    await tester.tap(find.byKey(const ValueKey('chat-attach')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('camera-photo')));
    // The preview decodes the picture off the test clock: pump by hand.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(picker.photos, 1);
    expect(find.byType(ChatMediaPreview), findsOneWidget);
    expect(find.text('peer-д илгээх'), findsOneWidget);
    // Nothing leaves the phone while the preview is open.
    expect(storageUploads, isEmpty);
    expect(calls['send_chat_message'], isNull);

    await tester.enterText(
        find.byKey(const ValueKey('chat-preview-caption')), 'look at this');
    await tester.tap(find.byKey(const ValueKey('chat-preview-send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.byType(ChatMediaPreview), findsNothing);
    expect(storageUploads.single, matches(RegExp('^chat/$_me/\\d+\\.jpg\$')));
    final sent = calls['send_chat_message']!.single;
    expect(sent['p_receiver'], _peer);
    expect(sent['p_body'], 'look at this');
    expect(sent['p_media_path'], matches(RegExp('^$_me/\\d+\\.jpg\$')));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('only the iPhone offers to paste a copied picture',
      (tester) async {
    await render(tester);
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    final field = tester.widget<TextField>(find.byType(TextField));
    final menu = field.contextMenuBuilder!(
            tester.element(find.byType(TextField)),
            tester.state<EditableTextState>(find.byType(EditableText)))
        as AdaptiveTextSelectionToolbar;
    expect(menu.buttonItems!.any((item) => item.label == 'Зураг буулгах'),
        defaultTargetPlatform == TargetPlatform.iOS);
    await tester.pumpWidget(const SizedBox());
  }, variant: const TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  }));

  testWidgets('closing the preview sends nothing', (tester) async {
    await render(tester);
    await tester.tap(find.byKey(const ValueKey('chat-photo')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ChatMediaPreview), findsOneWidget);
    await tester.tap(find.byTooltip('Болих'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.byType(ChatMediaPreview), findsNothing);
    expect(storageUploads, isEmpty);
    expect(calls['send_chat_message'], isNull);
    await tester.pumpWidget(const SizedBox());
  });

  Future<void> recordAndSend(WidgetTester tester, {String? caption}) async {
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = _VideoPlatform();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
      VideoPlayerPlatform.instance = previous;
    });
    await render(tester);
    await tester.tap(find.byKey(const ValueKey('chat-attach')));
    await tester.pumpAndSettle();
    expect(find.text('60 секунд хүртэл'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('camera-video')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(picker.videos, 1);
    expect(find.byType(ChatMediaPreview), findsOneWidget);
    // A video has no crop tools, only the caption and Send.
    expect(find.byKey(const ValueKey('chat-preview-rotate')), findsNothing);
    if (caption != null) {
      await tester.enterText(
          find.byKey(const ValueKey('chat-preview-caption')), caption);
    }
    await tester.tap(find.byKey(const ValueKey('chat-preview-send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('a recorded clip is uploaded and sent with its caption',
      (tester) async {
    await recordAndSend(tester, caption: 'watch this');
    expect(picker.uploads, 1);
    final sent = calls['send_chat_message']!.single;
    expect(sent['p_media_path'], '$_me/777.mp4');
    expect(sent['p_body'], 'watch this');
    expect(tester.takeException(), isNull);
  });

  testWidgets('photos chosen together all go, also when the chat is left',
      (tester) async {
    picker
      ..several = 3
      ..gate = Completer<void>();
    await render(tester);
    await tester.tap(find.byKey(const ValueKey('chat-photo')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(
        find.byKey(const ValueKey('chat-preview-caption')), 'from tonight');
    await tester.tap(find.byKey(const ValueKey('chat-preview-send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpWidget(const SizedBox());
    expect(calls['send_chat_message'], isNull);
    picker.gate!.complete();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect([
      for (final sent in calls['send_chat_message']!)
        (sent['p_media_path'], sent['p_body'])
    ], [
      ('$_me/1.jpg', ''),
      ('$_me/2.jpg', ''),
      ('$_me/3.jpg', 'from tonight')
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('while the phone prepares what was chosen the chat waits for it',
      (tester) async {
    Future<String> noted() async {
      final kept = await SharedPreferences.getInstance();
      return kept.getKeys().map(kept.get).join();
    }

    picker.choosing = Completer<void>();
    await render(tester);
    await tester.tap(find.byKey(const ValueKey('chat-photo')));
    await tester.pump();
    expect(find.text('Бэлдэж байна…'), findsOneWidget);
    // A second tap would open the picker again.
    expect(find.byKey(const ValueKey('chat-photo')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('chat-attach')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('camera-photo')), findsNothing);
    // Android may close the app meanwhile: it is written down for whom.
    expect(await noted(), contains('chat:$_peer'));
    picker.choosing!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ChatMediaPreview), findsOneWidget);
    expect(await noted(), isNot(contains('chat:$_peer')));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a photo taken while Android closed the app opens in its chat',
      (tester) async {
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const Scaffold()),
      GoRoute(
          path: '/dm/:id',
          builder: (_, state) =>
              DmThreadScreen(threadId: state.pathParameters['id']!)),
    ]);
    addTearDown(router.dispose);
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() async => tester.pumpWidget(const SizedBox()));
    await tester.pumpWidget(
        ProviderScope(child: MaterialApp.router(routerConfig: router)));
    unawaited(openLostChat(router, _me, (
      kind: 'chat:$_peer',
      note: {'text': 'look at this'},
      files: [XFile.fromData(_png, path: '/cache/photo.jpg')],
    )));
    // The preview decodes the picture off the test clock: pump by hand.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.byType(ChatMediaPreview), findsOneWidget);
    expect(find.text('look at this'), findsOneWidget);
    await tester.tap(find.byTooltip('Болих'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'look at this');
    expect(calls['send_chat_message'], isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a recording that something else ended waits to be sent',
      (tester) async {
    final recorder = VoiceRecorder.instance = _Recorder();
    addTearDown(() => VoiceRecorder.instance = const VoiceRecorder());
    await render(tester);
    await tester.tap(find.byKey(const ValueKey('voice-start')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final runs = find.byIcon(Icons.fiber_manual_record_rounded);
    expect(runs, findsOneWidget);
    recorder.ended = true;
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(runs, findsNothing);
    expect(find.text('0:03'), findsOneWidget);

    // Back asks before it is thrown away.
    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Дуут мессежийг устгах уу?'), findsOneWidget);
    }

    await back();
    await tester.tap(find.text('Болих'));
    await tester.pumpAndSettle();
    expect(find.text('0:03'), findsOneWidget);
    await back();
    await tester.tap(find.byKey(const ValueKey('voice-delete')));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('meet at nine'), findsOneWidget);
    expect(calls['send_chat_message'], isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the emoji panel and the keyboard share one place',
      (tester) async {
    await render(tester);
    final field = find.byType(TextField);
    final panel = find.text('Sticker');
    double foot() => tester.getBottomLeft(field).dy;
    addTearDown(tester.view.resetViewInsets);
    await tester.tap(field);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    final typing = foot();

    /// The keyboard moves; the field stands on the higher of the two.
    Future<void> keyboard(double height) async {
      tester.view.viewInsets = FakeViewPadding(bottom: height);
      await tester.pump();
      expect(foot(), closeTo(typing + 300 - math.max(height, 250), .01),
          reason: 'keyboard $height');
    }

    await tester.tap(find.byTooltip('Emoji / Sticker'));
    for (final height in [300.0, 280.0, 200.0, 60.0, 0.0]) {
      await keyboard(height);
    }
    expect(panel, findsOneWidget);
    // A finger held on the field, to paste, brings the keyboard back.
    await tester.longPress(field);
    for (final height in [0.0, 90.0, 270.0, 300.0]) {
      await keyboard(height);
    }
    await tester.pump(const Duration(seconds: 1));
    expect(panel, findsNothing);
    expect(foot(), closeTo(typing, .01));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('on a small phone the name of the other person is whole',
      (tester) async {
    name = 'bat_erdene';
    await render(tester, size: const Size(360, 640));
    final shown = find.descendant(
        of: find.byWidgetPredicate((widget) => widget is PreferredSizeWidget),
        matching: find.text(name));
    expect(tester.renderObject<RenderParagraph>(shown).didExceedMaxLines,
        isFalse);
    // No button moved into the menu, and none became hard to hit.
    for (final call in ['audio', 'video']) {
      expect(tester.getSize(find.byKey(ValueKey('chat-call-$call'))),
          const Size(40, 44));
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the last chat to send on to stands above the system buttons',
      (tester) async {
    chats = 20;
    tester.view
      ..padding = const FakeViewPadding(bottom: 48)
      ..viewPadding = const FakeViewPadding(bottom: 48);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    await render(tester);
    await tester.longPress(find.byType(ChatVideoTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('forward-message')));
    await tester.pumpAndSettle();
    await tester.drag(find.text('more 1'), const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.byKey(const ValueKey('forward-19'))).dy,
        lessThanOrEqualTo(1000 - 48));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a clip that fails to go waits in the preview with its words',
      (tester) async {
    picker.offline = true;
    await recordAndSend(tester, caption: 'watch this');
    expect(calls['send_chat_message'], isNull);
    expect(find.byType(ChatMediaPreview), findsOneWidget);
    expect(find.text('watch this'), findsOneWidget);
    picker.offline = false;
    // The notice lies over the send button for a moment.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 2));
    }
    await tester.tap(find.byKey(const ValueKey('chat-preview-send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(picker.uploads, 1);
    expect(calls['send_chat_message']!.single['p_body'], 'watch this');
    expect(find.byType(ChatMediaPreview), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a clip that may have arrived is not offered to be sent again',
      (tester) async {
    unanswered = Completer<void>();
    await recordAndSend(tester, caption: 'watch this');
    await tester.pump(const Duration(seconds: 21));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(MaybeSent.text), findsOneWidget);
    expect(find.byType(ChatMediaPreview), findsNothing);
    expect(calls['send_chat_message'], hasLength(1));
    unanswered!.complete();
    await tester.pumpAndSettle();
    expect(calls['send_chat_message'], hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a clip that is too large is refused with a clear message',
      (tester) async {
    picker.tooLarge = true;
    await recordAndSend(tester);
    expect(picker.uploads, 0);
    expect(calls['send_chat_message'], isNull);
    expect(find.text('Хэт том байна. 50MB хүртэл илгээнэ.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('replying while editing gives the draft back', (tester) async {
    await render(tester);
    await tester.enterText(find.byType(TextField), 'half written');
    await openMenu(tester, 'fresh one');
    await tester.tap(find.byKey(const ValueKey('edit-message')));
    await tester.pumpAndSettle();
    await openMenu(tester, 'meet at nine');
    await tester.tap(find.byKey(const ValueKey('reply-message')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('edit-preview')), findsNothing);
    expect(find.byKey(const ValueKey('reply-preview')), findsOneWidget);
    // The edited message's text must not be left in the composer.
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'half written');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('scrolling up shows the day of the messages on screen',
      (tester) async {
    // Kept under 10 KB of JSON: larger replies are decoded off the test
    // clock and would never arrive here.
    older = [
      for (var i = 0; i < 36; i++)
        {
          'id': '40000000-0000-0000-0000-${i.toString().padLeft(12, '0')}',
          'sender_id': i.isEven ? _peer : _me,
          'receiver_id': i.isEven ? _me : _peer,
          'body': 'older $i',
          'created_at': '2026-09-01T03:${i.toString().padLeft(2, '0')}:00Z',
        }
    ];
    await render(tester);
    double shown() => tester
        .widget<AnimatedOpacity>(find.byKey(const ValueKey('scroll-day')))
        .opacity;
    // At the newest messages nothing floats over the chat.
    expect(shown(), 0);
    await tester.drag(find.text('fresh one'), const Offset(0, 900));
    await tester.pump(const Duration(milliseconds: 200));
    expect(shown(), 1);
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('scroll-day')),
            matching: find.text(chatDayLabel(DateTime(2026, 9, 1)))),
        findsOneWidget);
    // It fades once the list rests.
    await tester.pump(const Duration(seconds: 2));
    expect(shown(), 0);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets("the other person's reaction shows while the chat is open",
      (tester) async {
    await render(tester);
    final heart = find.byKey(const ValueKey('reactions-$_fresh'));
    expect(heart, findsNothing);
    // No message changes with it, so the live channel says nothing.
    reactions = [
      {'message_id': _fresh, 'user_id': _peer, 'emoji': '❤️'}
    ];
    // Told at once by a phone that can; otherwise asked once a minute.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 15));
    }
    await tester.pumpAndSettle();
    expect(heart, findsOneWidget);
    // On the edge of its message, over the time.
    final message = tester.getRect(find.ancestor(
        of: find.text('fresh one'), matching: find.byType(MessageText)));
    expect(tester.getRect(heart).top - message.bottom, lessThan(10));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a renewed sign-in asks again who the chat is with',
      (tester) async {
    await render(tester);
    final before = relationshipChecks;
    expect(before, greaterThan(0));
    // Right after a cold start the first answer can come while the sign-in
    // is still being renewed; the renewal must trigger a fresh look.
    await tester.runAsync(() => Supabase.instance.client.auth.refreshSession());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(relationshipChecks, greaterThan(before));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a chat is archived from its menu', (tester) async {
    await render(tester);
    await tester.tap(find.byTooltip('Бусад'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('thread-archive')));
    await tester.pumpAndSettle();
    expect(calls['archive_chat'], [
      {'p_partner': _peer, 'p_archived': true}
    ]);
    expect(find.text('Чатыг архивлалаа'), findsOneWidget);
    // The same entry now restores it.
    await tester.tap(find.byTooltip('Бусад'));
    await tester.pumpAndSettle();
    expect(find.text('Архиваас гаргах'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a video is sent on to another chat as my own copy',
      (tester) async {
    await render(tester);
    await tester.longPress(find.byType(ChatVideoTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('forward-message')));
    await tester.pumpAndSettle();
    final send = find.byKey(const ValueKey('forward-$_friend'));
    await tester.tap(send);
    await tester.pumpAndSettle();
    // The file and its picture: the server lets me send only what is mine.
    expect(storageUploads, ['copy', 'copy']);
    final sent = calls['send_chat_message']!.single;
    expect(sent['p_receiver'], _friend);
    expect(sent['p_body'], chatVideoLabel);
    expect(sent['p_media_path'], matches(RegExp('^$_me/\\d+\\.mp4\$')));
    // Said on the button, which cannot be tapped a second time.
    expect(send, findsNothing);
    expect(find.text('Илгээсэн'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a forwarded message that may have arrived is not sent twice',
      (tester) async {
    await render(tester);
    await tester.longPress(find.byType(ChatVideoTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('forward-message')));
    await tester.pumpAndSettle();
    unanswered = Completer<void>();
    final send = find.byKey(const ValueKey('forward-$_friend'));
    await tester.tap(send);
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(send, findsNothing);
    expect(find.text(MaybeSent.text), findsOneWidget);
    unanswered!.complete();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the pictures and the links of a chat stand on their own page',
      (tester) async {
    older = [
      {
        'id': '30000000-0000-0000-0000-0000000000d1',
        'sender_id': _peer,
        'receiver_id': _me,
        'body': 'look https://example.org/menu now',
        'created_at': '2026-10-19T04:00:00Z',
      }
    ];
    await render(tester);
    await tester.tap(find.byTooltip('Бусад'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('thread-shared')));
    await tester.pumpAndSettle();
    final page = find.byType(ChatSharedPage);
    expect(find.descendant(of: page, matching: find.byType(ChatVideoTile)),
        findsOneWidget);
    await tester.tap(find.text('Файл, холбоос'));
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: page, matching: find.text('https://example.org/menu')),
        findsOneWidget);
    // Words without a link are not among them.
    expect(find.descendant(of: page, matching: find.byType(ListTile)),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('the fixture picture is a real PNG', () {
    expect(_png, isA<Uint8List>());
    expect(_png.sublist(1, 4), [0x50, 0x4E, 0x47]);
  });

  testWidgets('a chat is muted from its menu and can be unmuted',
      (tester) async {
    await render(tester);
    await tester.tap(find.byTooltip('Бусад'));
    await tester.pumpAndSettle();
    expect(find.text('Мэдэгдлийг хаах'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('thread-mute')));
    await tester.pumpAndSettle();
    expect(calls['mute_chat'], [
      {'p_partner': _peer, 'p_muted': true}
    ]);
    expect(find.text('Энэ чатын мэдэгдлийг хаалаа'), findsOneWidget);

    await tester.tap(find.byTooltip('Бусад'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('thread-mute')));
    await tester.pumpAndSettle();
    expect(calls['mute_chat']!.last, {'p_partner': _peer, 'p_muted': false});
    expect(find.text('Энэ чатын мэдэгдлийг нээлээ'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a link in a message is underlined and opens on a tap',
      (tester) async {
    final opened = <Uri>[];
    final before = openExternalLink;
    openExternalLink = (uri) async {
      opened.add(uri);
      return true;
    };
    addTearDown(() => openExternalLink = before);
    older = [
      {
        'id': '30000000-0000-0000-0000-0000000000b1',
        'sender_id': _peer,
        'receiver_id': _me,
        'body': 'look instagram.com/p/xyz tonight',
        'created_at': '2026-10-19T04:00:00Z',
      },
    ];
    await render(tester);
    final message =
        find.textContaining('instagram.com/p/xyz', findRichText: true);
    expect(message, findsOneWidget);
    TextSpan? link;
    tester.widget<RichText>(message).text.visitChildren((span) {
      if (span is TextSpan && span.text == 'instagram.com/p/xyz') link = span;
      return link == null;
    });
    expect(link?.style?.decoration, TextDecoration.underline);

    await tester.tap(message);
    // A bubble also takes a double tap (a heart), so one tap counts once
    // the double-tap time has passed.
    await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(opened, [Uri.parse('https://instagram.com/p/xyz')]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('only the other person is said to be writing, for five seconds',
      (tester) async {
    final typing = ChatTyping(conversation: '${_me}_$_peer', me: _me);
    typing.heard({
      'payload': {'user': _me}
    });
    expect(typing.writer.value, isNull);
    typing.heard({
      'payload': {'user': _peer}
    });
    expect(typing.writer.value, _peer);
    await tester.pump(const Duration(seconds: 6));
    expect(typing.writer.value, isNull);
    typing.dispose();
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('an owl sticker shows as its picture and is sent from the tab',
      (tester) async {
    final fire = kOwlStickers.first;
    Finder picture(String text) =>
        find.byWidgetPredicate((w) => w is OwlSticker && w.text == text);
    older = [
      {
        'id': '30000000-0000-0000-0000-0000000000c1',
        'sender_id': _peer,
        'receiver_id': _me,
        'body': fire,
        'created_at': '2026-10-19T04:00:00Z',
      },
    ];
    await render(tester);
    // The message is the picture, not its text in a bubble.
    expect(picture(fire), findsOneWidget);
    expect(find.text(fire), findsNothing);

    await tester.tap(find.byTooltip('Emoji / Sticker'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Owl'));
    await tester.pumpAndSettle();
    final love = kOwlStickers.last;
    await tester.scrollUntilVisible(
        find.byKey(ValueKey('owl-sticker-$love')), 80,
        scrollable: find
            .descendant(
                of: find.byType(GridView), matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('owl-sticker-$love')));
    await tester.pumpAndSettle();
    // It travels as its text, so older builds still show it.
    expect(calls['send_direct_message']!.single['p_body'], love);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a chat opened again shows its messages at once', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const chat = ProviderScope(
        child: MaterialApp(home: DmThreadScreen(threadId: _peer)));
    // The first visit loads: nothing to show on the first frame.
    await tester.pumpWidget(chat);
    expect(find.text('meet at nine'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('meet at nine'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    // The second visit has them on its very first frame, with the name.
    await tester.pumpWidget(chat);
    expect(find.text('meet at nine'), findsOneWidget);
    expect(find.text('peer'), findsWidgets);
    await tester.pumpAndSettle();
    expect(find.text('meet at nine'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    // Deleted from the list meanwhile: nothing of it is left in memory.
    DmThreadScreen.forget(_me, _peer);
    await tester.pumpWidget(chat);
    expect(find.text('meet at nine'), findsNothing);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });
}
