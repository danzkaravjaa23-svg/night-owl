import 'dart:io';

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

    test('asks iOS for the ringtone, the ringing tone and silence', () async {
      final sounds = CallSounds(isIOS: () => true);
      await sounds.ring();
      await sounds.ringback();
      await sounds.stop();
      expect(calls, ['ring', 'ringback', 'stop']);
    });

    test('other platforms never call the iOS channel', () async {
      final sounds = CallSounds(isIOS: () => false);
      await sounds.ring();
      await sounds.ringback();
      await sounds.stop();
      expect(calls, isEmpty);
    });

    test('a failing channel does not throw', () async {
      messenger.setMockMethodCallHandler(CallSounds.channel,
          (_) async => throw PlatformException(code: 'boom'));
      await CallSounds(isIOS: () => true).ring();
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
      final awake = ScreenAwake(isIOS: () => true);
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

    test('other platforms never call the iOS channel', () async {
      ScreenAwake(isIOS: () => false)
        ..hold()
        ..release();
      await null;
      expect(calls, isEmpty);
    });

    test('a failing channel does not throw', () async {
      messenger.setMockMethodCallHandler(ScreenAwake.channel,
          (_) async => throw PlatformException(code: 'boom'));
      ScreenAwake(isIOS: () => true).hold();
      await pumpEventQueue();
    });

    test('iOS turns the idle timer off and on', () {
      final swift = File('ios/Runner/AppDelegate.swift').readAsStringSync();
      expect(swift, contains('"night_owl/screen"'));
      expect(swift, contains('UIApplication.shared.isIdleTimerDisabled = on'));
    });
  });
}
