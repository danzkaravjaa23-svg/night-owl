import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';

/// "Бичиж байна…", and that a reaction was given or taken back: told through a live channel that only the two people of
/// a chat may join (202612230108_typing_channel.sql). Nothing is stored, and
/// a server without that rule refuses the channel: then nobody is told.
class ChatTyping {
  final String me;

  /// The other person reacted to a message.
  final VoidCallback? onReaction;

  /// Whether the other person is writing now.
  final other = ValueNotifier<bool>(false);
  late final RealtimeChannel _channel;
  bool _joined = false;
  DateTime? _told;
  Timer? _quiet;

  ChatTyping(
      {required String conversation, required this.me, this.onReaction}) {
    _channel = SupabaseService.client.channel('typing:$conversation',
        opts: const RealtimeChannelConfig(private: true))
      ..onBroadcast(event: 'typing', callback: heard)
      ..onBroadcast(event: 'reaction', callback: (_) => onReaction?.call())
      ..subscribe((status, _) =>
          _joined = status == RealtimeSubscribeStatus.subscribed);
  }

  /// Also my own words from another phone arrive here.
  @visibleForTesting
  void heard(Map<String, dynamic> event) {
    final from = event['user'] ?? (event['payload'] as Map?)?['user'];
    if (from == null || from == me) return;
    other.value = true;
    _quiet?.cancel();
    _quiet = Timer(const Duration(seconds: 5), stopped);
  }

  /// Their message is here, or nothing was heard for a while.
  void stopped() {
    _quiet?.cancel();
    other.value = false;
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

  void _tell(String what) => unawaited(_channel
      .sendBroadcastMessage(event: what, payload: {'user': me})
      .then<void>((_) {}, onError: (Object _) {}));

  void dispose() {
    _quiet?.cancel();
    other.dispose();
    unawaited(SupabaseService.client.removeChannel(_channel));
  }
}
