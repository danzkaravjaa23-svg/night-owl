import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The sound of our videos and songs beside the rest of an Android phone
/// (SoundFocus.kt). Every player says here when it can be heard and when no
/// longer: then somebody's music pauses meanwhile, and a call that rings or
/// headphones that are pulled out make [silenced] true. What plays then goes on
/// without sound. An iPhone sees to this itself, a browser as well.
abstract final class SoundFocus {
  static const channel = MethodChannel('night_owl/sound_focus');

  static bool get _hasNativeSide =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// The plugin's own question for the sound is asked per player, and two of
  /// our players would silence each other: on Android all of them mix, and
  /// this class asks once for all.
  static bool mix(bool otherwise) => _hasNativeSide || otherwise;

  static final _heard = <Object>{};

  /// Players follow this beside their own "muted".
  static ValueListenable<bool> get silenced => _silenced;
  static final _silenced = ValueNotifier<bool>(false);

  /// [player] begins to be heard, or stops. Saying it twice does nothing.
  static void heard(Object player, bool on) {
    if (on ? !_heard.add(player) : !_heard.remove(player)) return;
    if (!_hasNativeSide) return;
    if (on) {
      _ask();
    } else if (_heard.isEmpty) {
      _silenced.value = false;
      channel.invokeMethod<void>('leave').catchError((Object _) {});
    }
  }

  static Future<void> _ask() async {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'silent' && _heard.isNotEmpty) {
        _silenced.value = call.arguments == true;
      }
    });
    try {
      final ours = await channel.invokeMethod<bool>('ask') ?? true;
      if (_heard.isNotEmpty) _silenced.value = !ours;
    } catch (_) {
      // Without an answer it sounds as before.
    }
  }
}
