import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What a call sounds like inside the app (ios/Runner/AppDelegate.swift,
/// NightOwlCallSound; android/.../CallSound.kt). On the web every call is a
/// harmless no-op.
class CallSounds {
  static const channel = MethodChannel('night_owl/call_sound');

  final bool Function() _hasNativeSide;

  CallSounds({bool Function()? hasNativeSide})
      : _hasNativeSide = hasNativeSide ?? _iosOrAndroid;

  /// The tone the caller hears while the other phone rings, looped through
  /// the call's own audio (earpiece or speaker).
  Future<void> ringback() => _call('ringback');

  /// Night Owl's ringtone for the in-app ringing screen, looped, with the
  /// phone vibrating; the ringer switch and ringer volume decide.
  Future<void> ring() => _call('ring');

  Future<void> stop() => _call('stop');

  Future<void> _call(String method) async {
    if (!_hasNativeSide()) return;
    try {
      await channel.invokeMethod<void>(method);
    } catch (_) {
      // A missing sound must never break a call.
    }
  }
}

final callSoundsProvider = Provider<CallSounds>((_) => CallSounds());

/// Both phones answer the channel; the web and desktop builds do not.
bool _iosOrAndroid() =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android);
