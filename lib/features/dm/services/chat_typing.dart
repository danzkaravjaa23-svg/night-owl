import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AlwaysStoppedAnimation;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';

/// For a chat that has no channel yet.
const nobodyWrites = AlwaysStoppedAnimation<String?>(null);

/// "Бичиж байна…", and that a reaction was given or the messages were read:
/// told through a live channel that only the two people of a chat
/// (202612230108), or the members of a group (202612240101), may join. Nothing
/// is stored; where the server refuses the channel nobody is told.
class ChatTyping {
  final String me;

  /// Somebody else reacted to a message, or has read what is there.
  final VoidCallback? onReaction, onRead;

  /// Who is writing now, by id.
  final writer = ValueNotifier<String?>(null);
  late final RealtimeChannel _channel;
  bool _joined = false, _toldRead = true;
  DateTime? _told;
  Timer? _quiet;

  ChatTyping(
      {required String conversation,
      required this.me,
      this.onReaction,
      this.onRead}) {
    _channel = SupabaseService.client.channel('typing:$conversation',
        opts: const RealtimeChannelConfig(private: true))
      ..onBroadcast(event: 'typing', callback: heard)
      ..onBroadcast(event: 'reaction', callback: (_) => onReaction?.call())
      ..onBroadcast(event: 'read', callback: (_) => onRead?.call())
      ..subscribe((status, _) {
        _joined = status == RealtimeSubscribeStatus.subscribed;
        // What I read while the channel was opening.
        if (_joined && !_toldRead) read();
      });
  }

  /// Also my own words from another phone arrive here.
  @visibleForTesting
  void heard(Map<String, dynamic> event) {
    final from = event['user'] ?? (event['payload'] as Map?)?['user'];
    if (from is! String || from == me) return;
    writer.value = from;
    _quiet?.cancel();
    _quiet = Timer(const Duration(seconds: 5), stopped);
  }

  /// Their message is here, or nothing was heard for a while.
  void stopped() {
    _quiet?.cancel();
    writer.value = null;
  }

  /// I am writing. Told every three seconds at most.
  void typed() {
    final now = DateTime.now();
    final told = _told;
    if (!_joined ||
        (told != null && now.difference(told) < const Duration(seconds: 3))) {
      return;
    }
    _told = now;
    _tell('typing');
  }

  void reacted() {
    if (_joined) _tell('reaction');
  }

  void read() {
    _toldRead = _joined;
    if (_joined) _tell('read');
  }

  void _tell(String what) => unawaited(_channel.sendBroadcastMessage(
      event: what,
      payload: {'user': me}).then<void>((_) {}, onError: (Object _) {}));

  void dispose() {
    _quiet?.cancel();
    writer.dispose();
    unawaited(SupabaseService.client.removeChannel(_channel));
  }
}
