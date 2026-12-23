import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../utils/phone_app.dart';

/// Night Owl's short in-app chime (two soft crystal notes, see
/// scripts/generate_notification_chime.py) for activity that arrives while
/// the app is open. A chat message gets a shorter, softer single note
/// (scripts/generate_call_sounds.py).
///
/// It plays as a sound of the phone (ios/Runner/AppDelegate.swift, System Sound
/// Services; android/.../SystemSound.kt, a notification sound), so the ringer
/// switch or silent mode and that volume decide whether it is heard, and Reels
/// or video audio is never interrupted. Elsewhere only the light haptic runs.
class NotificationSound {
  static const asset = 'assets/sounds/night_owl_chime.wav';
  static const messageAsset = 'assets/sounds/night_owl_pop.wav';
  static const channel = MethodChannel('night_owl/system_sound');

  /// Bursts (several likes at once, a quick reply chain) chime once.
  static const minimumGap = Duration(seconds: 2);

  final DateTime Function() _now;
  final bool Function() _onPhone;
  DateTime? _lastChime;

  NotificationSound({DateTime Function()? now, bool Function()? onPhone})
      : _now = now ?? DateTime.now,
        _onPhone = onPhone ?? (() => isPhoneApp);

  /// Returns whether a chime was started (false when throttled). [message]
  /// plays the chat message note instead.
  Future<bool> chime({bool message = false}) async {
    final now = _now();
    final last = _lastChime;
    if (last != null && now.difference(last) < minimumGap) return false;
    _lastChime = now;
    if (_onPhone()) {
      try {
        await channel.invokeMethod<bool>(
            'play', message ? messageAsset : asset);
      } catch (_) {
        // A missing sound must never break the screen that triggered it.
      }
    }
    try {
      await HapticFeedback.lightImpact();
    } catch (_) {}
    return true;
  }
}

final notificationSoundProvider =
    Provider<NotificationSound>((ref) => NotificationSound());
