import 'package:livekit_client/livekit_client.dart' as lk;

import '../../../core/utils/phone_app.dart';

/// Turns [camera] to the front or the back.
///
/// The running track is handed to the other camera, so nothing is opened
/// anew and what is sent goes on. When the phone cannot do that, the camera
/// is started again instead, which takes longer.
Future<void> switchCameraTo(lk.LocalVideoTrack camera,
    {required bool front}) async {
  final position = front ? lk.CameraPosition.front : lk.CameraPosition.back;
  final options = camera.currentOptions;
  if (options is! lk.CameraCaptureOptions) return;
  if (!isPhoneApp) return camera.setCameraPosition(position);
  try {
    // On a phone this goes to the other camera whatever id it is given.
    await camera
        .switchCamera('', fastSwitch: true)
        .timeout(const Duration(seconds: 3));
    // Turning the camera off and on opens the one it was on.
    camera.currentOptions = lk.CameraCaptureOptions(
        cameraPosition: position,
        maxFrameRate: options.maxFrameRate,
        params: options.params);
  } catch (_) {
    await camera.setCameraPosition(position);
  }
}
