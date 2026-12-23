import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/services/screen_awake.dart';
import 'package:night_owl_ub/features/calls/services/call_sounds.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('CallSounds', () {
    final calls = <String>[];
    setUp(() {
      calls.clear();
      messenger.setMockMethodCallHandler(CallSounds.channel, (call) async {
        calls.add(call.method);
        return null;
      });
    });
    tearDown(
        () => messenger.setMockMethodCallHandler(CallSounds.channel, null));

    test('asks the phone for the ringtone, the ringing tone and silence',
        () async {
      final sounds = CallSounds(hasNativeSide: () => true);
      await sounds.ring();
      await sounds.ringback();
      await sounds.stop();
      expect(calls, ['ring', 'ringback', 'stop']);
    });

    test('platforms without a native side never call the channel', () async {
      final sounds = CallSounds(hasNativeSide: () => false);
      await sounds.ring();
      await sounds.ringback();
      await sounds.stop();
      expect(calls, isEmpty);
    });

    test('iPhone and Android answer by default, desktop does not', () async {
      for (final (platform, answers) in [
        (TargetPlatform.iOS, true),
        (TargetPlatform.android, true),
        (TargetPlatform.macOS, false),
      ]) {
        calls.clear();
        debugDefaultTargetPlatformOverride = platform;
        try {
          await CallSounds().ring();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
        expect(calls, answers ? ['ring'] : isEmpty, reason: platform.name);
      }
    });

    test('a failing channel does not throw', () async {
      messenger.setMockMethodCallHandler(CallSounds.channel,
          (_) async => throw PlatformException(code: 'boom'));
      await CallSounds(hasNativeSide: () => true).ring();
    });

    test('the ringtone is in the iOS app bundle and CallKit is told to use it',
        () {
      final ring = File('ios/Runner/night_owl_ring.caf');
      final bytes = ring.readAsBytesSync();
      expect(String.fromCharCodes(bytes.sublist(0, 4)), 'caff');
      // IMA4 stereo at 44.1 kHz is about 47 kB a second; iOS allows 30 s.
      expect(bytes.length, lessThan(29 * 47 * 1024));
      final project =
          File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
      expect(project, contains('night_owl_ring.caf in Resources'));
      final swift = File('ios/Runner/AppDelegate.swift').readAsStringSync();
      expect(swift, contains('static let ringtone = "night_owl_ring.caf"'));
      expect(
          swift, contains('config.ringtoneSound = NightOwlCallSound.ringtone'));
      expect(swift, contains('"night_owl/call_sound"'));
    });

    test('the ringing tone is bundled where iOS looks for it', () async {
      final data =
          await rootBundle.load('assets/sounds/night_owl_ringback.wav');
      expect(String.fromCharCodes(data.buffer.asUint8List(0, 4)), 'RIFF');
      final swift = File('ios/Runner/AppDelegate.swift').readAsStringSync();
      expect(swift, contains('"assets/sounds/night_owl_ringback.wav"'));
      final kotlin = File(_callSoundKt).readAsStringSync();
      expect(kotlin,
          contains('RINGBACK_ASSET = "assets/sounds/night_owl_ringback.wav"'));
    });

    test('Android rings with the same tune and answers the same channel', () {
      final ring = File('android/app/src/main/res/raw/night_owl_ring.ogg');
      final bytes = ring.readAsBytesSync();
      expect(String.fromCharCodes(bytes.sublist(0, 4)), 'OggS');
      expect(bytes.length, lessThan(1024 * 1024));
      final kotlin = File(_callSoundKt).readAsStringSync();
      expect(kotlin, contains('CHANNEL = "night_owl/call_sound"'));
      expect(kotlin, contains('R.raw.night_owl_ring'));
      expect(
          File(_mainActivityKt).readAsStringSync(),
          contains(
              'CallSound(applicationContext).also { it.register(messenger) }'));
      expect(
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
          contains('android.permission.VIBRATE'));
    });

    test('Android may ask for the microphone that calls and lives need', () {
      // flutter_webrtc 1.x no longer adds it; without it the runtime request
      // is refused at once and the other side hears nothing.
      expect(
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
          contains('android.permission.RECORD_AUDIO'));
    });
  });

  group('ScreenAwake', () {
    final calls = <Object?>[];
    setUp(() {
      calls.clear();
      messenger.setMockMethodCallHandler(ScreenAwake.channel, (call) async {
        calls.add(call.arguments);
        return null;
      });
    });
    tearDown(
        () => messenger.setMockMethodCallHandler(ScreenAwake.channel, null));

    test('the screen may sleep again once the last screen lets go', () async {
      final awake = ScreenAwake(hasNativeSide: () => true);
      awake.hold();
      awake.hold();
      awake.release();
      await null;
      expect(calls, [true]);
      awake.release();
      awake.release(); // one too many changes nothing
      await null;
      expect(calls, [true, false]);
    });

    test('platforms without a native side never call the channel', () async {
      ScreenAwake(hasNativeSide: () => false)
        ..hold()
        ..release();
      await null;
      expect(calls, isEmpty);
    });

    test('a failing channel does not throw', () async {
      messenger.setMockMethodCallHandler(ScreenAwake.channel,
          (_) async => throw PlatformException(code: 'boom'));
      ScreenAwake(hasNativeSide: () => true).hold();
      await pumpEventQueue();
    });

    test('iOS turns the idle timer off and on', () {
      final swift = File('ios/Runner/AppDelegate.swift').readAsStringSync();
      expect(swift, contains('"night_owl/screen"'));
      expect(swift, contains('UIApplication.shared.isIdleTimerDisabled = on'));
    });

    test('Android keeps the screen on with the window flag', () async {
      final kotlin = File(_mainActivityKt).readAsStringSync();
      expect(kotlin, contains('"night_owl/screen"'));
      expect(kotlin,
          contains('addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)'));
      expect(
          kotlin,
          contains(
              'clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)'));
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        ScreenAwake()
          ..hold()
          ..release();
        await null;
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
      expect(calls, [true, false]);
    });

    test('Android keeps a call\'s microphone with the screen off', () async {
      final asked = <String>[];
      messenger.setMockMethodCallHandler(ScreenAwake.channel, (call) async {
        asked.add('${call.method} ${call.arguments}');
        return null;
      });
      ScreenAwake(hasNativeSide: () => true)
        ..inCall(true)
        ..proximity(true)
        ..proximity(false)
        ..inCall(false);
      await null;
      expect(asked, [
        'inCall true',
        'proximity true',
        'proximity false',
        'inCall false',
      ]);
      // Android 11+ hands a call silence once the app is not seen, unless a
      // foreground service of type microphone runs.
      final manifest =
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(manifest, contains('android:name=".CallService"'));
      expect(manifest, contains('android:foregroundServiceType="microphone"'));
      expect(manifest,
          contains('android.permission.FOREGROUND_SERVICE_MICROPHONE'));
      final kotlin = File(_mainActivityKt).readAsStringSync();
      expect(kotlin, contains('"inCall" ->'));
      expect(kotlin, contains('"proximity" ->'));
      // Back on the feed would close the activity, and the call with it.
      expect(
          kotlin,
          contains('override fun popSystemNavigator(): Boolean = '
              'moveTaskToBack(true)'));
      // The check of a built app lets both permissions through.
      expect(File('tools/deployment/android_verify.py').readAsStringSync(),
          contains("'FOREGROUND_SERVICE', 'FOREGROUND_SERVICE_MICROPHONE'"));
    });
  });
}

const _androidSources =
    'android/app/src/main/kotlin/com/nightowl/ub/night_owl_ub';
const _callSoundKt = '$_androidSources/CallSound.kt';
const _mainActivityKt = '$_androidSources/MainActivity.kt';
