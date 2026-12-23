import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';

/// "Бичиж байна…": told through a live channel that only the two people of
/// a chat may join (202612230108_typing_channel.sql). Nothing is stored, and
/// a server without that rule refuses the channel: then nobody is told.
class ChatTyping {
  final String me;

  /// Whether the other person is writing now.
  final other = ValueNotifier<bool>(false);
  late final RealtimeChannel _channel;
  bool _joined = false;
  DateTime? _told;
  Timer? _quiet;

  ChatTyping({required String conversation, required this.me}) {
    _channel = SupabaseService.client.channel('typing:$conversation',
        opts: const RealtimeChannelConfig(private: true))
      ..onBroadcast(event: 'typing', callback: heard)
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
    unawaited(_channel.sendBroadcastMessage(
        event: 'typing',
        payload: {'user': me}).then<void>((_) {}, onError: (Object _) {}));
  }

  void dispose() {
    _quiet?.cancel();
    other.dispose();
    unawaited(SupabaseService.client.removeChannel(_channel));
  }
}
