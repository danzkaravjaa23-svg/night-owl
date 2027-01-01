import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/services/screen_awake.dart';

/// Asks whether notices may be shown, once and never again: without a yes
/// Android 13+ hides the one that leads back to a call (CallService.kt). True
/// when this was the time, and they may.
Future<bool> askForCallNotice() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
  const asked = 'call_notice_asked';
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(asked) ?? false) return false;
    await prefs.setBool(asked, true);
    return await ScreenAwake.channel.invokeMethod<bool>('notices') ?? false;
  } catch (_) {
    return false; // The call goes on without it.
  }
}
