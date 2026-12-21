import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/phone_app.dart';

/// One look for the own camera in a video call.
class CallVideoFilter {
  /// What the phone knows it by (NightOwlVideoFilter.m on iOS,
  /// CallVideoFilter.kt on Android); '' is none.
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
/// picture as the own preview. In a browser nothing is offered.
class CallVideoFilters {
  static const channel = MethodChannel('night_owl/video_filter');

  final bool Function() _onPhone;

  CallVideoFilters({bool Function()? onPhone})
      : _onPhone = onPhone ?? (() => isPhoneApp);

  bool get supported => _onPhone();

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

  /// Waits for the next picture of the camera track [trackId]: after a
  /// camera switch, the first one of the other camera (the phone gives up
  /// after 1 s).
  Future<void> nextFrame(String trackId) async {
    var waited = false;
    if (supported) {
      try {
        waited = await channel
                .invokeMethod<bool>('nextFrame', {'trackId': trackId}) ??
            false;
      } catch (_) {}
    }
    // shortcut: a fixed wait that covers most camera restarts where the phone
    // cannot tell; the iPhone, until NightOwlVideoFilter.m answers "nextFrame".
    if (!waited) await Future<void>.delayed(const Duration(milliseconds: 400));
  }
}

final callVideoFiltersProvider =
    Provider<CallVideoFilters>((_) => CallVideoFilters());
