import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One look for the own camera in a video call.
class CallVideoFilter {
  /// What iOS knows it by (ios/Runner/NightOwlVideoFilter.m); '' is none.
  final String id;
  final String label;
  const CallVideoFilter(this.id, this.label);
}

/// The looks offered in a video call, in the order they are shown.
const kCallVideoFilters = [
  CallVideoFilter('', 'Энгийн'),
  CallVideoFilter('glam', 'Soft glam'),
  CallVideoFilter('warm', 'Дулаан'),
  CallVideoFilter('cool', 'Сэрүүн'),
  CallVideoFilter('vivid', 'Тод'),
  CallVideoFilter('film', 'Кино'),
  CallVideoFilter('mono', 'Хар цагаан'),
];

/// Puts a filter on the camera of a call. The frames are changed on the
/// phone before they are shown or sent, so the other person sees the same
/// picture as the own preview. iOS only for now; elsewhere nothing is
/// offered.
class CallVideoFilters {
  static const channel = MethodChannel('night_owl/video_filter');

  final bool Function() _isIOS;

  CallVideoFilters({bool Function()? isIOS})
      : _isIOS = isIOS ??
            (() => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

  bool get supported => _isIOS();

  /// Sets [filterId] ('' takes the filter off) on the camera track
  /// [trackId]. False when the track is not there or it could not be set.
  Future<bool> apply(String trackId, String filterId) async {
    if (!supported) return false;
    try {
      return await channel.invokeMethod<bool>(
              'set', {'trackId': trackId, 'filter': filterId}) ??
          false;
    } catch (_) {
      return false; // The call goes on with the plain picture.
    }
  }
}

final callVideoFiltersProvider =
    Provider<CallVideoFilters>((_) => CallVideoFilters());
