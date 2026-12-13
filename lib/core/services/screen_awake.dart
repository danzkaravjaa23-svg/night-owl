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

  final bool Function() _hasNativeSide;
  int _holders = 0;

  ScreenAwake({bool Function()? hasNativeSide})
      : _hasNativeSide = hasNativeSide ?? _iosOrAndroid;

  void hold() {
    if (++_holders == 1) _set(true);
  }

  void release() {
    if (_holders == 0) return;
    if (--_holders == 0) _set(false);
  }

  Future<void> _set(bool on) async {
    if (!_hasNativeSide()) return;
    try {
      await channel.invokeMethod<void>('keepAwake', on);
    } catch (_) {
      // Never worth breaking a call for.
    }
  }
}

final screenAwakeProvider = Provider<ScreenAwake>((_) => ScreenAwake());

/// Both phones answer the channel; the web and desktop builds do not.
bool _iosOrAndroid() =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android);
