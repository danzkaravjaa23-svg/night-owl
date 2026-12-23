import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/providers/user_settings_provider.dart';
import '../../core/services/notification_sound.dart';
import '../../core/services/supabase_service.dart';
import '../auth/providers/auth_provider.dart';
import '../dm/services/chat_mutes.dart';
import '../dm/services/group_states.dart';
import 'providers/notification_provider.dart';

/// Decides when new activity deserves a chime. Every stream's first snapshot
/// (app start, account switch, setting turned on) only records what already
/// exists, so old items never chime; afterwards only items not seen before do.
class ActivityChimeTracker {
  Set<String>? _seenNotifications;
  bool _messagesSeeded = false;
  String? _lastMessageId;

  void reset() {
    resetNotifications();
    resetMessages();
  }

  /// The notifications stream restarted (account or notifications setting).
  void resetNotifications() => _seenNotifications = null;

  /// The message stream restarted (account change or a resubscribe).
  void resetMessages() {
    _messagesSeeded = false;
    _lastMessageId = null;
  }

  /// True when [notifications] has an unread item this session has not seen.
  bool onNotifications(List<AppNotification> notifications) {
    final seen = _seenNotifications;
    _seenNotifications = {...?seen, for (final n in notifications) n.id};
    if (seen == null) return false;
    return notifications.any((n) => !n.isRead && !seen.contains(n.id));
  }

  /// True for a newly arrived incoming message, unless its thread is open
  /// (the conversation itself already shows it).
  bool onLatestIncomingMessage(
      {required String? id,
      required String? senderId,
      String? openThreadPartnerId}) {
    if (!_messagesSeeded) {
      _messagesSeeded = true;
      _lastMessageId = id;
      return false;
    }
    if (id == null || id == _lastMessageId) return false;
    _lastMessageId = id;
    return senderId != null && senderId != openThreadPartnerId;
  }
}

/// The newest messages sent to me (up to 50), live. One realtime channel
/// feeds both the chime (newest row) and the Messages tab badge (unread
/// rows). Depends only on the signed-in user, so a settings load can never
/// rebuild it.
final incomingMessagesProvider =
    StreamProvider<List<Map<String, dynamic>>>((ref) {
  final me = ref.watch(sessionUserIdProvider);
  // Signed out: stay idle (no state change means no rebuild or frame).
  if (me == null) return const Stream.empty();
  final out = StreamController<List<Map<String, dynamic>>>();
  Timer? retry;
  // The realtime channel can close or fail (network change, background).
  // Keep the last rows on screen and resubscribe after a short pause.
  void resubscribe() {
    retry ??= Timer(const Duration(seconds: 5), ref.invalidateSelf);
  }

  final sub = SupabaseService.client
      .from('messages')
      .stream(primaryKey: ['id'])
      .eq('receiver_id', me)
      .order('created_at', ascending: false)
      .limit(50)
      .listen(out.add, onError: (_) => resubscribe(), onDone: resubscribe);
  ref.onDispose(() {
    retry?.cancel();
    sub.cancel();
    out.close();
  });
  return out.stream;
});

/// The newest incoming message (null when there is none).
final latestIncomingMessageProvider =
    Provider<AsyncValue<Map<String, dynamic>?>>((ref) => ref
        .watch(incomingMessagesProvider)
        .whenData((rows) => rows.isEmpty ? null : rows.first));

/// Server count with the inbox's own visibility rules (banned senders are
/// hidden there, so they must not keep the badge lit). Refreshed whenever
/// the live message rows change; null when the RPC is unavailable.
final _unreadDmServerCountProvider = FutureProvider<int?>((ref) async {
  ref.watch(incomingMessagesProvider);
  try {
    final value = await SupabaseService.client
        .rpc('unread_dm_count')
        .timeout(const Duration(seconds: 10));
    return value is int ? value : null;
  } catch (_) {
    return null;
  }
});

/// The number on the app's icon: messages and notices, as the server counts
/// them for a push (push_badge_count).
final iconBadgeProvider = Provider<int>((ref) =>
    ref.watch(unreadDmCountProvider) + ref.watch(unreadNotifCountProvider));

/// Unread incoming messages for the Messages tab badge ("9+" above 9).
final unreadDmCountProvider = Provider<int>((ref) {
  if (ref.watch(sessionUserIdProvider) == null) return 0;
  final rows = ref.watch(incomingMessagesProvider);
  // After an account switch the provider may still carry the previous
  // account's rows (reloading); a plain resubscribe keeps the last rows.
  if (rows.isReloading || !rows.hasValue) return 0;
  final server = ref.watch(_unreadDmServerCountProvider);
  // While the RPC runs its previous value may belong to older rows.
  final serverCount = server.isLoading ? null : server.valueOrNull;
  return (serverCount ??
          rows.requireValue.where((row) => row['is_read'] == false).length) +
      ref.watch(unreadGroupCountProvider);
});

final _threadPath = RegExp(r'^/(?:dm|group)/([0-9a-fA-F-]{36})$');

/// The partner (or the group) whose thread is the top-most screen of
/// [router], or null. Threads are opened with `push`, which keeps the base tab's uri, so
/// the top-most match (not the uri) names the screen in front.
String? openThreadPartnerId(GoRouter router) {
  final top = router.routerDelegate.currentConfiguration.lastOrNull;
  if (top == null) return null; // Nothing matched yet, or an error page.
  return _threadPath.firstMatch(top.matchedLocation)?.group(1);
}

/// Chimes (see [NotificationSound]) for new notifications and incoming
/// messages while the app is open. Wraps the signed-in shell.
class ActivityChimeListener extends ConsumerStatefulWidget {
  final Widget child;
  const ActivityChimeListener({super.key, required this.child});

  @override
  ConsumerState<ActivityChimeListener> createState() =>
      _ActivityChimeListenerState();
}

class _ActivityChimeListenerState extends ConsumerState<ActivityChimeListener> {
  final _tracker = ActivityChimeTracker();

  String? _openThreadPartner() {
    try {
      return openThreadPartnerId(GoRouter.of(context));
    } catch (_) {
      return null; // No router above (tests, previews): nothing is open.
    }
  }

  void _chimeIfAllowed({bool message = false}) {
    final settings = ref.read(userSettingsProvider);
    if (!settings.loaded || !settings.notifications || !settings.sound) return;
    ref.read(notificationSoundProvider).chime(message: message);
  }

  @override
  Widget build(BuildContext context) {
    // A new account or a changed setting restarts both streams; their first
    // snapshot must count as "already there", not as new. Listening (not
    // watching) keeps the shell from rebuilding when settings load.
    ref.listen(sessionUserIdProvider, (_, __) => _tracker.reset());
    // Muted chats load with the shell, before the first message arrives.
    ref.listen(mutedChatsProvider, (_, __) {});
    // Only the notifications stream restarts on these settings; the message
    // stream keeps running, so its baseline must survive a sound toggle.
    ref.listen(userSettingsProvider, (previous, next) {
      if (previous?.loaded != next.loaded ||
          previous?.notifications != next.notifications) {
        _tracker.resetNotifications();
      }
    });
    ref.listen(notificationsProvider, (_, next) {
      final items = next.valueOrNull;
      if (items == null || next.isLoading) return;
      if (_tracker.onNotifications(items)) _chimeIfAllowed();
    });
    ref.listen(latestIncomingMessageProvider, (_, next) {
      if (next.isLoading || next.hasError) return;
      final row = next.valueOrNull;
      final sender = row?['sender_id'] as String?;
      if (_tracker.onLatestIncomingMessage(
          id: row?['id']?.toString(),
          senderId: sender,
          openThreadPartnerId: _openThreadPartner())) {
        // A muted chat stays quiet, like its push.
        if (sender != null && ref.read(mutedChatsProvider).contains(sender)) {
          return;
        }
        _chimeIfAllowed(message: true);
      }
    });
    ref.listen(groupStatesProvider, (previous, next) {
      final before = previous?.valueOrNull, now = next.valueOrNull;
      if (before == null || now == null || next.isLoading) return;
      final open = _openThreadPartner();
      if (now.entries.any((group) =>
          !group.value.muted &&
          group.key != open &&
          group.value.unread > (before[group.key]?.unread ?? 0))) {
        _chimeIfAllowed(message: true);
      }
    });
    return widget.child;
  }
}
