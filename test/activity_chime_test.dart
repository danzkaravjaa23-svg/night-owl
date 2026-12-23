import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_owl_ub/core/providers/user_settings_provider.dart';
import 'package:night_owl_ub/core/services/notification_sound.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/notifications/activity_chime.dart';
import 'package:night_owl_ub/features/notifications/providers/notification_provider.dart';

AppNotification _notif(String id, {bool read = false}) => AppNotification(
    id: id,
    type: 'like',
    actorId: 'actor',
    message: 'liked your post',
    isRead: read,
    createdAt: DateTime.utc(2026, 11, 30));

class _CountingSound extends NotificationSound {
  int chimes = 0;

  /// Of those, how many were the chat message note.
  int messages = 0;
  @override
  Future<bool> chime({bool message = false}) async {
    chimes++;
    if (message) messages++;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ActivityChimeTracker', () {
    test('first notification snapshot never chimes; new unread items do', () {
      final tracker = ActivityChimeTracker();
      expect(tracker.onNotifications([_notif('a'), _notif('b')]), isFalse);
      expect(tracker.onNotifications([_notif('a'), _notif('b')]), isFalse);
      expect(tracker.onNotifications([_notif('c'), _notif('a'), _notif('b')]),
          isTrue);
      expect(tracker.onNotifications([_notif('d', read: true), _notif('c')]),
          isFalse,
          reason: 'an item already read elsewhere is not news');
      tracker.reset();
      expect(tracker.onNotifications([_notif('e')]), isFalse,
          reason: 'after a reset the next snapshot is a baseline again');
    });

    test('messages chime once per new id, never for an open thread', () {
      final tracker = ActivityChimeTracker();
      expect(tracker.onLatestIncomingMessage(id: '1', senderId: 'p'), isFalse);
      expect(tracker.onLatestIncomingMessage(id: '1', senderId: 'p'), isFalse);
      expect(tracker.onLatestIncomingMessage(id: '2', senderId: 'p'), isTrue);
      expect(
          tracker.onLatestIncomingMessage(
              id: '3', senderId: 'p', openThreadPartnerId: 'p'),
          isFalse);
      expect(tracker.onLatestIncomingMessage(id: '4', senderId: 'q'), isTrue);
      expect(
          tracker.onLatestIncomingMessage(id: null, senderId: null), isFalse);
    });

    test('resetting notifications keeps the message baseline', () {
      final tracker = ActivityChimeTracker();
      tracker.onLatestIncomingMessage(id: '1', senderId: 'p');
      tracker.onNotifications([_notif('a')]);
      tracker.resetNotifications();
      expect(tracker.onNotifications([_notif('a'), _notif('b')]), isFalse,
          reason: 'restarted notifications stream is a new baseline');
      expect(tracker.onLatestIncomingMessage(id: '2', senderId: 'p'), isTrue,
          reason:
              'the message stream did not restart, so a new DM still chimes');
    });

    test('an empty inbox baseline still lets the first real message chime', () {
      final tracker = ActivityChimeTracker();
      expect(
          tracker.onLatestIncomingMessage(id: null, senderId: null), isFalse);
      expect(tracker.onLatestIncomingMessage(id: '1', senderId: 'p'), isTrue);
    });
  });

  group('NotificationSound', () {
    final calls = <MethodCall>[];
    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(NotificationSound.channel, (call) async {
        calls.add(call);
        return true;
      });
    });
    tearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(NotificationSound.channel, null));

    test('plays the bundled chime on a phone and throttles bursts', () async {
      var now = DateTime.utc(2026, 11, 30, 12);
      final sound = NotificationSound(now: () => now, onPhone: () => true);
      expect(await sound.chime(), isTrue);
      now = now.add(const Duration(milliseconds: 500));
      expect(await sound.chime(), isFalse);
      now = now.add(NotificationSound.minimumGap);
      expect(await sound.chime(), isTrue);
      expect(calls.map((c) => '${c.method} ${c.arguments}'),
          List.filled(2, 'play ${NotificationSound.asset}'));
    });

    test('a chat message plays its own softer note', () async {
      final sound = NotificationSound(onPhone: () => true);
      expect(await sound.chime(message: true), isTrue);
      expect(calls.single.arguments, NotificationSound.messageAsset);
    });

    test('both phones play it, a computer never calls the channel', () async {
      for (final (platform, plays) in [
        (TargetPlatform.iOS, true),
        (TargetPlatform.android, true),
        (TargetPlatform.windows, false),
      ]) {
        calls.clear();
        debugDefaultTargetPlatformOverride = platform;
        try {
          expect(await NotificationSound().chime(), isTrue);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
        expect(calls, plays ? hasLength(1) : isEmpty, reason: platform.name);
      }
    });

    test('a failing channel does not throw', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(NotificationSound.channel,
              (_) async => throw PlatformException(code: 'boom'));
      final sound = NotificationSound(onPhone: () => true);
      expect(await sound.chime(), isTrue);
    });

    test('both sounds are bundled, and both phones know them', () async {
      final data = await rootBundle.load(NotificationSound.asset);
      final header = String.fromCharCodes(data.buffer.asUint8List(0, 12));
      expect(header.substring(0, 4), 'RIFF');
      expect(header.substring(8, 12), 'WAVE');
      expect(data.lengthInBytes, lessThan(200 * 1024));
      final swift = File('ios/Runner/AppDelegate.swift').readAsStringSync();
      expect(swift, contains('"night_owl/system_sound"'));
      expect(swift, contains('"${NotificationSound.asset}"'));
      final pop = await rootBundle.load(NotificationSound.messageAsset);
      expect(String.fromCharCodes(pop.buffer.asUint8List(0, 4)), 'RIFF');
      expect(pop.lengthInBytes, lessThan(60 * 1024));
      expect(swift, contains('"${NotificationSound.messageAsset}"'));
      final kotlin = File('android/app/src/main/kotlin/com/nightowl/ub/'
              'night_owl_ub/SystemSound.kt')
          .readAsStringSync();
      expect(kotlin, contains('"${NotificationSound.asset}"'));
      expect(kotlin, contains('"${NotificationSound.messageAsset}"'));
      // The sound of a notification: silent mode mutes it.
      expect(kotlin, contains('USAGE_NOTIFICATION_EVENT'));
    });
  });

  group('ActivityChimeListener', () {
    Future<
            (
              StreamController<List<AppNotification>>,
              StreamController<Map<String, dynamic>?>,
              _CountingSound
            )>
        pump(WidgetTester tester,
            {Map<String, Object> prefs = const {}}) async {
      SharedPreferences.setMockInitialValues(prefs);
      final notifications = StreamController<List<AppNotification>>();
      final messages = StreamController<Map<String, dynamic>?>();
      final incoming = messages.stream.map((row) =>
          row == null ? <Map<String, dynamic>>[] : <Map<String, dynamic>>[row]);
      addTearDown(notifications.close);
      addTearDown(messages.close);
      final sound = _CountingSound();
      await tester.pumpWidget(ProviderScope(
          overrides: [
            sessionUserIdProvider.overrideWithValue('me'),
            notificationsProvider.overrideWith((_) => notifications.stream),
            incomingMessagesProvider.overrideWith((_) => incoming),
            notificationSoundProvider.overrideWithValue(sound),
          ],
          child: const Directionality(
              textDirection: TextDirection.ltr,
              child: ActivityChimeListener(child: SizedBox()))));
      await tester.pumpAndSettle(); // settings load from preferences
      return (notifications, messages, sound);
    }

    testWidgets('chimes for new activity after the baseline only',
        (tester) async {
      final (notifications, messages, sound) = await pump(tester);
      notifications.add([_notif('old')]);
      messages.add({'id': 'm1', 'sender_id': 'friend'});
      await tester.pumpAndSettle();
      expect(sound.chimes, 0);
      notifications.add([_notif('new'), _notif('old')]);
      await tester.pumpAndSettle();
      expect(sound.chimes, 1);
      expect(sound.messages, 0); // activity: the two-note chime
      messages.add({'id': 'm2', 'sender_id': 'friend'});
      await tester.pumpAndSettle();
      expect(sound.chimes, 2);
      expect(sound.messages, 1); // a chat message: its own softer note
    });

    testWidgets('turning sound back on does not silence the next message',
        (tester) async {
      final (notifications, messages, sound) = await pump(tester);
      notifications.add([_notif('old')]);
      messages.add({'id': 'm1', 'sender_id': 'friend'});
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
          tester.element(find.byType(ActivityChimeListener)));
      await container.read(userSettingsProvider.notifier).setSound(false);
      await container.read(userSettingsProvider.notifier).setSound(true);
      await tester.pumpAndSettle();
      messages.add({'id': 'm2', 'sender_id': 'friend'});
      await tester.pumpAndSettle();
      expect(sound.chimes, 1);
    });

    testWidgets('stays silent when the sound setting is off', (tester) async {
      final (notifications, messages, sound) =
          await pump(tester, prefs: {'user_settings.me.sound': false});
      notifications.add([_notif('old')]);
      await tester.pumpAndSettle();
      notifications.add([_notif('new'), _notif('old')]);
      messages.add({'id': 'm1', 'sender_id': 'friend'});
      messages.add({'id': 'm2', 'sender_id': 'friend'});
      await tester.pumpAndSettle();
      expect(sound.chimes, 0);
    });
  });
}
