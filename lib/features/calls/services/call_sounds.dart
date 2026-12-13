import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What a call sounds like inside the app (ios/Runner/AppDelegate.swift,
/// NightOwlCallSound). Elsewhere every call is a harmless no-op.
class CallSounds {
  static const channel = MethodChannel('night_owl/call_sound');

  final bool Function() _isIOS;

  CallSounds({bool Function()? isIOS})
      : _isIOS = isIOS ??
            (() => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

  /// The tone the caller hears while the other phone rings, looped through
  /// the call's own audio (earpiece or speaker).
  Future<void> ringback() => _call('ringback');

  /// Night Owl's ringtone for the in-app ringing screen, looped, with the
  /// phone vibrating; the ringer switch and ringer volume decide.
  Future<void> ring() => _call('ring');

  Future<void> stop() => _call('stop');

  Future<void> _call(String method) async {
    if (!_isIOS()) return;
    try {
      await channel.invokeMethod<void>(method);
    } catch (_) {
      // A missing sound must never break a call.
    }
  }
}

final callSoundsProvider = Provider<CallSounds>((_) => CallSounds());
