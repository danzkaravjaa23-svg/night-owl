import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// The track behind a LiveKit track; LiveKit brings this package.
// ignore: depend_on_referenced_packages
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:night_owl_ub/features/calls/services/camera_switch.dart';

class _Media implements rtc.MediaStreamTrack {
  @override
  String? get id => 'camera-1';
  @override
  String? get kind => 'video';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Stream implements rtc.MediaStream {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Camera implements lk.LocalVideoTrack {
  final restarts = <lk.LocalTrackOptions?>[];

  @override
  lk.VideoCaptureOptions currentOptions =
      const lk.CameraCaptureOptions(maxFrameRate: 24);
  @override
  rtc.MediaStreamTrack get mediaStreamTrack => _Media();
  @override
  rtc.MediaStream get mediaStream => _Stream();
  @override
  Future<void> restartTrack([lk.LocalTrackOptions? options]) async =>
      restarts.add(options);
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.isGetter ? null : super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const phone = MethodChannel('FlutterWebRTC.Method');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final asked = <String>[];
  var refuses = false;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    asked.clear();
    refuses = false;
    messenger.setMockMethodCallHandler(phone, (call) async {
      if (call.method != 'mediaStreamTrackSwitchCamera') return null;
      asked.add((call.arguments as Map)['trackId'] as String);
      if (refuses) throw PlatformException(code: 'switchCamera');
      return true;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(phone, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('the running camera track goes to the other camera', () async {
    final camera = _Camera();
    await switchCameraTo(camera, front: false);
    expect(asked, ['camera-1']);
    expect(camera.restarts, isEmpty);
    // Camera off and on again must open the same one.
    final options = camera.currentOptions as lk.CameraCaptureOptions;
    expect(options.cameraPosition, lk.CameraPosition.back);
    expect(options.deviceId, isNull);
    expect(options.maxFrameRate, 24);
  });

  test('when the phone cannot, the camera is started again', () async {
    refuses = true;
    final camera = _Camera();
    // The stand-in has no codecs to carry over after the restart.
    await switchCameraTo(camera, front: false).catchError((_) {});
    final options = camera.restarts.single! as lk.CameraCaptureOptions;
    expect(options.cameraPosition, lk.CameraPosition.back);
    expect(options.deviceId, isNull);
  });
}
