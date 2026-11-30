import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/providers/user_settings_provider.dart';
import '../../core/services/notification_sound.dart';
import '../../core/services/supabase_service.dart';
import '../auth/providers/auth_provider.dart';
import 'providers/notification_provider.dart';

/// Decides when new activity deserves a chime. Every stream's first snapshot
/// (app start, account switch, setting turned on) only records what already
/// exists, so old items never chime; afterwards only items not seen before do.
class ActivityChimeTracker {
  Set<String>? _seenNotifications;
  bool _messagesSeeded = false;
  String? _lastMessageId;

  void reset() {
    _seenNotifications = null;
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

/// The newest message sent to me, live. Off unless notifications and sound
/// are both on, so no extra realtime channel runs for people who muted it.
final latestIncomingMessageProvider =
    StreamProvider<Map<String, dynamic>?>((ref) {
  final me = ref.watch(sessionUserIdProvider);
  if (me == null) return const Stream.empty();
  final settings = ref.watch(userSettingsProvider);
  if (!settings.loaded || !settings.notifications || !settings.sound) {
    return const Stream.empty();
  }
  return SupabaseService.client
      .from('messages')
      .stream(primaryKey: ['id'])
      .eq('receiver_id', me)
      .order('created_at', ascending: false)
      .limit(1)
      .map((rows) => rows.isEmpty ? null : rows.first);
});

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

  static final _threadPath = RegExp(r'^/dm/([0-9a-fA-F-]{36})$');

  String? _openThreadPartner() {
    try {
      final path =
          GoRouter.of(context).routerDelegate.currentConfiguration.uri.path;
      return _threadPath.firstMatch(path)?.group(1);
    } catch (_) {
      return null; // No router above (tests, previews): nothing is open.
    }
  }

  void _chimeIfAllowed() {
    final settings = ref.read(userSettingsProvider);
    if (!settings.loaded || !settings.notifications || !settings.sound) return;
    ref.read(notificationSoundProvider).chime();
  }

  @override
  Widget build(BuildContext context) {
    // A new account or a changed setting restarts both streams; their first
    // snapshot must count as "already there", not as new. Listening (not
    // watching) keeps the shell from rebuilding when settings load.
    ref.listen(sessionUserIdProvider, (_, __) => _tracker.reset());
    ref.listen(userSettingsProvider, (previous, next) {
      if (previous?.loaded != next.loaded ||
          previous?.notifications != next.notifications ||
          previous?.sound != next.sound) {
        _tracker.reset();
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
      if (_tracker.onLatestIncomingMessage(
          id: row?['id']?.toString(),
          senderId: row?['sender_id'] as String?,
          openThreadPartnerId: _openThreadPartner())) {
        _chimeIfAllowed();
      }
    });
    return widget.child;
  }
}
