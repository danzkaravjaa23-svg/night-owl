import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Keeps the phone's screen on while a video call or a live stream is open
/// (ios/Runner/AppDelegate.swift, NightOwlScreen). Nobody touches the screen
/// while watching, so iOS would dim and lock it after its Auto-Lock time,
/// and a locked screen takes the camera and the picture with it.
///
/// Screens are counted: the screen is free to sleep again once the last one
/// that asked has let go.
class ScreenAwake {
  static const channel = MethodChannel('night_owl/screen');

  final bool Function() _isIOS;
  int _holders = 0;

  ScreenAwake({bool Function()? isIOS})
      : _isIOS = isIOS ??
            (() => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

  void hold() {
    if (++_holders == 1) _set(true);
  }

  void release() {
    if (_holders == 0) return;
    if (--_holders == 0) _set(false);
  }

  Future<void> _set(bool on) async {
    if (!_isIOS()) return;
    try {
      await channel.invokeMethod<void>('keepAwake', on);
    } catch (_) {
      // Never worth breaking a call for.
    }
  }
}

final screenAwakeProvider = Provider<ScreenAwake>((_) => ScreenAwake());
