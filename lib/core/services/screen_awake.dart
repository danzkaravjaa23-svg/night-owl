import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Keeps the phone's screen on while a video call or a live stream is open
/// (ios/Runner/AppDelegate.swift, NightOwlScreen; on Android MainActivity.kt
/// sets FLAG_KEEP_SCREEN_ON). Nobody touches the screen while watching, so
/// the phone would dim and lock it after its screen timeout, and a locked
/// screen takes the camera and the picture with it.
///
/// Screens are counted: the screen is free to sleep again once the last one
/// that asked has let go.
class ScreenAwake {
  static const channel = MethodChannel('night_owl/screen');

  /// The one count of the app: a video that stops must not darken the screen
  /// of a call.
  static final shared = ScreenAwake();

  final bool Function() _hasNativeSide;
  int _holders = 0;

  ScreenAwake({bool Function()? hasNativeSide})
      : _hasNativeSide = hasNativeSide ?? _iosOrAndroid;

  void hold() {
    if (++_holders == 1) _set('keepAwake', true);
  }

  void release() {
    if (_holders == 0) return;
    if (--_holders == 0) _set('keepAwake', false);
  }

  /// Android: a call's ongoing notification (CallService.kt), without which
  /// the microphone goes silent when the screen is off or the app is away.
  void inCall(bool on) => _set('inCall', on);

  /// The screen goes dark at the ear while a call is on the earpiece. The
  /// iPhone answers this one, not [inCall].
  void proximity(bool on) => _set('proximity', on);

  Future<void> _set(String method, bool on) async {
    if (!_hasNativeSide()) return;
    try {
      await channel.invokeMethod<void>(method, on);
    } catch (_) {
      // Never worth breaking a call for.
    }
  }
}

final screenAwakeProvider = Provider<ScreenAwake>((_) => ScreenAwake.shared);

/// Holds the screen while a video plays. An iPhone's player does that by
/// itself, Android's does not. Not without end: a short video repeats for ever,
/// also for somebody who has fallen asleep.
class VideoAwake {
  static const _longest = Duration(minutes: 10);
  bool _playing = false;
  Timer? _held;

  /// Told at every tick of the player; only a change counts.
  void playing(bool on) {
    if (on == _playing) return;
    _playing = on;
    if (on) {
      ScreenAwake.shared.hold();
      _held = Timer(_longest, _letGo);
    } else {
      _letGo();
    }
  }

  void _letGo() {
    if (_held == null) return;
    _held!.cancel();
    _held = null;
    ScreenAwake.shared.release();
  }
}

/// Both phones answer the channel; the web and desktop builds do not.
bool _iosOrAndroid() =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android);
