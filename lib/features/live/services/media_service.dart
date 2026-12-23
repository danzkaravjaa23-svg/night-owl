import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';
import '../../../models/user_profile.dart';
import '../providers/live_provider.dart';
import '../../../core/l10n/tr.dart';

/// Where and how to join one LiveKit room (from the livekit-token function).
class MediaGrant {
  final String url, token;
  const MediaGrant({required this.url, required this.token});
}

/// Something the user can read: why a live or a call could not start.
class MediaFailure implements Exception {
  final String message;
  const MediaFailure(this.message);
  @override
  String toString() => message;
}

/// One call as the database keeps it (public.calls).
class CallInfo {
  final String id, callerId, calleeId, kind, status;
  final DateTime createdAt;
  final DateTime? answeredAt, endedAt;
  const CallInfo(
      {required this.id,
      required this.callerId,
      required this.calleeId,
      required this.kind,
      required this.status,
      required this.createdAt,
      this.answeredAt,
      this.endedAt});

  factory CallInfo.fromJson(Map<String, dynamic> row) => CallInfo(
      id: row['id'] as String,
      callerId: row['caller_id'] as String,
      calleeId: row['callee_id'] as String,
      kind: row['kind'] as String? ?? 'audio',
      status: row['status'] as String? ?? 'ended',
      createdAt: DateTime.tryParse(row['created_at']?.toString() ?? '') ??
          DateTime.now(),
      answeredAt: DateTime.tryParse(row['answered_at']?.toString() ?? ''),
      endedAt: DateTime.tryParse(row['ended_at']?.toString() ?? ''));

  bool get video => kind == 'video';
  bool get open => status == 'ringing' || status == 'accepted';
}

/// Live video and calls. The rules (who may go live, watch, call or join)
/// live on the server (202612110007_live_and_calls); this only asks.
class MediaService {
  SupabaseClient get _db => SupabaseService.client;

  static String _reason(Object error) {
    final text = error.toString();
    if (error is FunctionException) {
      final details = error.details;
      final code = details is Map ? details['error'] : null;
      return switch (code) {
        'not_configured' =>
          tr('Live болон дуудлага серверт хараахан идэвхжээгүй байна.'),
        'not_allowed' => tr('Энэ өрөөнд нэгдэх боломжгүй.'),
        'sign_in_required' => tr('Дахин нэвтэрнэ үү.'),
        _ => tr('Холбогдож чадсангүй. Дахин оролдоно уу.'),
      };
    }
    if (text.contains('100 followers')) {
      return tr('Live хийхэд дор хаяж 100 дагагч хэрэгтэй.');
    }
    if (text.contains('cannot be called')) {
      return tr('Энэ хүн рүү залгах боломжгүй. Мессеж бичих боломжтой хүн рүү л залгана.');
    }
    if (text.contains('Too many calls')) {
      return tr('Хэт олон дуудлага хийлээ. Түр хүлээгээд дахин оролдоно уу.');
    }
    if (text.contains('no longer ringing')) {
      return tr('Дуудлага дууссан байна.');
    }
    return tr('Холбогдож чадсангүй. Дахин оролдоно уу.');
  }

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action().timeout(const Duration(seconds: 15));
    } on MediaFailure {
      rethrow;
    } catch (error) {
      throw MediaFailure(_reason(error));
    }
  }

  /// A LiveKit token for [kind] ('live_host', 'live_view' or 'call').
  Future<MediaGrant> grant(String kind, String id) => _guard(() async {
        final response = await _db.functions
            .invoke('livekit-token', body: {'kind': kind, 'id': id});
        final data = response.data;
        if (data is! Map ||
            data['url'] is! String ||
            data['token'] is! String) {
          throw MediaFailure(tr('Холбогдож чадсангүй. Дахин оролдоно уу.'));
        }
        return MediaGrant(
            url: data['url'] as String, token: data['token'] as String);
      });

  // ── Live ──
  /// Takes [userId], whom I have just blocked, out of my live [liveId]. The
  /// block itself only keeps them from coming back.
  Future<void> removeViewer(String liveId, String userId) =>
      _guard(() => _db.functions.invoke('livekit-token',
          body: {'kind': 'live_remove', 'id': liveId, 'user': userId}));

  Future<bool> canGoLive() =>
      _guard(() async => await _db.rpc('can_go_live') == true);

  Future<int> followerCount(String userId) => _guard(() async {
        final rows = await _db
            .from('follows')
            .select('follower_id')
            .eq('following_id', userId)
            .limit(100);
        return (rows as List).length;
      });

  Future<String> startLive() => _guard(() async {
        final data = await _db.rpc('start_live');
        final id = data is Map ? data['id'] as String? : null;
        if (id == null) throw MediaFailure(tr('Live эхлүүлж чадсангүй.'));
        return id;
      });

  Future<bool> heartbeat(String liveId, int viewers) => _guard(() async =>
      await _db.rpc('live_heartbeat',
          params: {'p_live': liveId, 'p_viewers': viewers}) ==
      true);

  Future<void> endLive(String liveId) =>
      _guard(() => _db.rpc('end_live', params: {'p_live': liveId}));

  Future<List<LiveItem>> activeLives({String? userId}) => _guard(() async {
        final rows = await _db.rpc('active_lives',
            params: userId == null ? {} : {'p_user': userId});
        return [
          for (final row in (rows as List).cast<Map<String, dynamic>>())
            LiveItem(
                id: row['id'] as String,
                userId: row['user_id'] as String,
                title: '',
                viewers: (row['viewer_count'] as num?)?.toInt() ?? 0,
                username: row['username'] as String? ?? '',
                avatarUrl: row['avatar_url'] as String?)
        ];
      });

  // ── Calls ──
  Future<String> startCall(String calleeId, {required bool video}) =>
      _guard(() async => await _db.rpc('start_call', params: {
            'p_callee': calleeId,
            'p_kind': video ? 'video' : 'audio',
          }) as String);

  Future<void> answerCall(String callId, {required bool accept}) => _guard(() =>
      _db.rpc('answer_call', params: {'p_call': callId, 'p_accept': accept}));

  Future<void> endCall(String callId, {bool missed = false}) => _guard(() =>
      _db.rpc('end_call', params: {'p_call': callId, 'p_missed': missed}));

  /// The call as it changes (status), until it is closed.
  Stream<CallInfo> watchCall(String callId) => _db
      .from('calls')
      .stream(primaryKey: ['id'])
      .eq('id', callId)
      .where((rows) => rows.isNotEmpty)
      .map((rows) => CallInfo.fromJson(rows.first));

  /// One call, or null when it is not mine to read.
  Future<CallInfo?> callById(String callId) async {
    final row = await _db.from('calls').select().eq('id', callId).maybeSingle();
    return row == null ? null : CallInfo.fromJson(row);
  }

  /// The status of one call now, or null when it cannot be read.
  Future<String?> callStatus(String callId) async {
    try {
      final row = await _db
          .from('calls')
          .select('status')
          .eq('id', callId)
          .maybeSingle();
      return row?['status'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// The caller's name and picture for a call screen.
  Future<({String name, String? avatar})> callerProfile(String userId) async {
    try {
      final profile = await _db
          .from('profiles')
          .select('username, full_name, avatar_url')
          .eq('id', userId)
          .maybeSingle();
      final name = UserProfile.nameToShow(
          profile?['username'] as String?, profile?['full_name'] as String?);
      return (
        name: name.isEmpty ? tr('Хэрэглэгч') : name,
        avatar: profile?['avatar_url'] as String?
      );
    } catch (_) {
      return (name: tr('Хэрэглэгч'), avatar: null);
    }
  }

  /// This phone's VoIP token, so calls ring through CallKit when the app is
  /// closed. [alertToken] is the same phone's notification token: call
  /// notifications skip it (the system call screen already rings).
  Future<void> registerVoipToken(String token, String environment,
          {String? alertToken}) =>
      _guard(() => _db.rpc('register_voip_token', params: {
            'p_token': token,
            'p_environment': environment,
            'p_alert_token': alertToken,
          }));

  Future<void> unregisterVoipToken(String token) => _guard(
      () => _db.rpc('unregister_push_token', params: {'p_token': token}));

  /// Calls between me and [partnerId], newest first, for the chat history.
  Future<List<CallInfo>> callsWith(String me, String partnerId,
      {int limit = 50}) async {
    final rows = await _db
        .from('calls')
        .select()
        .or('and(caller_id.eq.$me,callee_id.eq.$partnerId),'
            'and(caller_id.eq.$partnerId,callee_id.eq.$me)')
        .order('created_at', ascending: false)
        .limit(limit);
    return (rows as List)
        .cast<Map<String, dynamic>>()
        .map(CallInfo.fromJson)
        .toList();
  }

  /// A call ringing me right now, if any (opening the app from a push).
  Future<CallInfo?> ringingForMe(String me) async {
    try {
      final rows = await _db
          .from('calls')
          .select()
          .eq('callee_id', me)
          .eq('status', 'ringing')
          .gt(
              'created_at',
              DateTime.now()
                  .toUtc()
                  .subtract(const Duration(seconds: 45))
                  .toIso8601String())
          .order('created_at', ascending: false)
          .limit(1);
      final list = (rows as List).cast<Map<String, dynamic>>();
      return list.isEmpty ? null : CallInfo.fromJson(list.first);
    } catch (_) {
      return null;
    }
  }

  /// New calls ringing me while the app is open. [onStatus] reports whether
  /// the channel is joined, so a dropped one can be joined again.
  RealtimeChannel listenIncoming(String me, void Function(CallInfo) onCall,
          {void Function(RealtimeSubscribeStatus status)? onStatus}) =>
      _db
          .channel('calls-for-$me')
          .onPostgresChanges(
              event: PostgresChangeEvent.insert,
              schema: 'public',
              table: 'calls',
              filter: PostgresChangeFilter(
                  type: PostgresChangeFilterType.eq,
                  column: 'callee_id',
                  value: me),
              callback: (payload) {
                try {
                  onCall(CallInfo.fromJson(payload.newRecord));
                } catch (_) {}
              })
          .subscribe((status, _) => onStatus?.call(status));

  Future<void> stopListening(RealtimeChannel channel) =>
      _db.removeChannel(channel);
}

final mediaServiceProvider = Provider<MediaService>((_) => MediaService());
