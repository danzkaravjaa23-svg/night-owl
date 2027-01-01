import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../../core/providers/user_settings_provider.dart';
import '../../../core/l10n/tr.dart';

class AppNotification {
  final String id;
  final String type; // 'like' | 'follow' | 'comment' | 'event'
  final String actorId;
  final String? actorName;
  final String? actorAvatar;
  final String message;
  final bool isRead;
  final DateTime createdAt;

  const AppNotification({
    required this.id,
    required this.type,
    required this.actorId,
    this.actorName,
    this.actorAvatar,
    required this.message,
    this.isRead = false,
    required this.createdAt,
  });

  factory AppNotification.fromJson(Map<String, dynamic> json) =>
      AppNotification(
        id: json['id'] as String,
        type: json['type'] as String? ?? '',
        actorId: json['actor_id'] as String? ?? '',
        actorName: json['actor_name'] as String?,
        actorAvatar: json['actor_avatar'] as String?,
        message: json['message'] as String? ?? '',
        isRead: json['is_read'] as bool? ?? false,
        createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ??
            DateTime.now(),
      );
}

/// The rows the bell lists and counts. A direct message is not one of them:
/// it has its own tab, unread badge, push and sound, so a row for every
/// message counted it twice, filled the list with "sent you a message" and
/// chimed inside the open conversation. (Servers before
/// 202612110002 still write such rows.)
List<AppNotification> activityNotifications(List<Map<String, dynamic>> rows) =>
    [
      for (final row in rows)
        if (row['type'] != 'message') AppNotification.fromJson(row)
    ];

/// What happened, without the actor's name in front. The row prints the name
/// itself, and the server's text starts with it too ("anna liked your post"),
/// so the name used to appear twice. The server writes in Mongolian.
String notificationText(String message, {String? username, String? actorName}) {
  final text = message.trim();
  for (final name in [username, actorName, 'Хэн нэгэн']) {
    if (name == null ||
        name.isEmpty ||
        !text.toLowerCase().startsWith(name.toLowerCase())) {
      continue;
    }
    // The whole name, not the start of another word ("Night" in "Night Owl").
    if (text.length == name.length ||
        RegExp(r'[\s:]').hasMatch(text[name.length])) {
      return _serverText(
          text.substring(name.length).replaceFirst(RegExp(r'^\s*:?\s*'), ''));
    }
  }
  return _serverText(text);
}

/// What the server says after the name (supabase/migrations).
const serverSentences = {
  'таны постыг лайкласан',
  'таны сэтгэгдлийг лайкласан',
  'таны постод сэтгэгдэл бичлээ',
  'таны сэтгэгдэлд хариуллаа',
  'таныг сэтгэгдэлдээ дурдлаа',
  'таныг постдоо дурдлаа',
  'таныг story-доо тэмдэглэлээ',
  'таныг дагаж эхэллээ',
  'таныг дагах хүсэлт илгээлээ',
  'live эхлүүллээ',
  'танд дуут дуудлага хийлээ',
  'танд видео дуудлага хийлээ',
  'таны урилгаар нэгдлээ',
  'гомдол илгээлээ',
  // As older servers wrote them.
  'таны постыг liked хийлээ',
  'таны постод сэтгэгдэл үлдээлээ',
  'таны сэтгэгдэлд хариулсан',
};

String _serverText(String text) {
  if (serverSentences.contains(text)) return tr(text);
  final feathers =
      RegExp(r'^идэвхтэй боллоо\. Танд ([\d,]+) өд нэмэгдлээ$').firstMatch(text);
  if (feathers != null) {
    return tr('идэвхтэй боллоо. Танд {0} өд нэмэгдлээ', [feathers[1]]);
  }
  final group = RegExp(r'^таныг «(.*)» группт урьлаа$').firstMatch(text);
  return group == null ? text : tr('таныг «{0}» группт урьлаа', [group[1]]);
}

// ─── Notifications stream ───
// authUserProvider-ийг watch хийснээр хаяг солиход (signOut→signIn) stream
// шинэ хэрэглэгчээр автоматаар дахин үүснэ (currentProfileProvider-той ижил логик).
final notificationsProvider = StreamProvider<List<AppNotification>>((ref) {
  final me = ref.watch(sessionUserIdProvider);
  // Signed out: depend on nothing else, so a settings load cannot rebuild it.
  if (me == null) return Stream.value(const []);
  final settings = ref.watch(userSettingsProvider);
  if (!settings.loaded || !settings.notifications) {
    return Stream.value(const []);
  }

  final out = StreamController<List<AppNotification>>();
  Timer? retry;
  // As the messages do: one refusal (no network, a sign-in that ran out while
  // the app was away) ends such a list for good, so it is asked for again.
  void resubscribe() {
    retry ??= Timer(const Duration(seconds: 5), ref.invalidateSelf);
  }

  final sub = SupabaseService.client
      .from('notifications')
      .stream(primaryKey: ['id'])
      .eq('user_id', me)
      .order('created_at', ascending: false)
      // Room for the message rows older servers wrote, which are skipped.
      .limit(100)
      .listen((rows) => out.add(activityNotifications(rows)),
          onError: (_) => resubscribe(), onDone: resubscribe);
  ref.onDispose(() {
    retry?.cancel();
    sub.cancel();
    out.close();
  });
  return out.stream;
});

// ─── Unread count ───
final unreadNotifCountProvider = Provider<int>((ref) {
  // Nobody is told of a list that is being asked for when it begins anew for
  // another account, so the account is watched as well.
  ref.watch(sessionUserIdProvider);
  final notifs = ref.watch(notificationsProvider);
  // After an account switch the provider may still carry the previous
  // account's rows (reloading); a plain resubscribe keeps the last number.
  if (notifs.isReloading || !notifs.hasValue) return 0;
  return notifs.requireValue.where((n) => !n.isRead).length;
});

// ─── Mark all as read ───
Future<void> markAllNotifsRead({required String ownerId}) async {
  if (SupabaseService.currentUser?.id != ownerId) return;
  final me = ownerId;
  await SupabaseService.client
      .from('notifications')
      .update({'is_read': true})
      .eq('user_id', me)
      .eq('is_read', false);
}

// Тэмдэглэл: Web push (FCM) хараахан холбогдоогүй. Firebase нэмэгдэх үед
// profiles.fcm_token багана DB-д бэлэн байгаа — токен хадгалах логикийг
// тэр үед энд нэмнэ (өмнөх хоосон stub-уудыг устгасан).
