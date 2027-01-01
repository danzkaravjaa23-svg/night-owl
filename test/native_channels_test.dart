import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/services/sound_focus.dart';
import 'package:night_owl_ub/core/services/video_compress.dart';
import 'package:night_owl_ub/core/utils/media_picker_setup.dart';
import 'package:night_owl_ub/features/dm/services/chat_attachments.dart';
import 'package:night_owl_ub/features/dm/services/chat_media.dart';

/// Voice messages, files, smaller videos and call filters are drawn and
/// decided in Dart, and done by the phone. Both phones have to keep up.
const _kotlin = 'android/app/src/main/kotlin/com/nightowl/ub/night_owl_ub';

String _read(String path) => File(path).readAsStringSync();

/// The build file of the plugin [name], where the version of the app's
/// pubspec.lock was unpacked.
String _pluginBuildFile(String name, String file) {
  final config = jsonDecode(_read('.dart_tool/package_config.json')) as Map;
  final package = (config['packages'] as List)
      .cast<Map>()
      .firstWhere((p) => p['name'] == name);
  return File.fromUri(Uri.parse('${package['rootUri']}/android/$file'))
      .readAsStringSync();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('both phones offer them, a computer does not', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final (platform, offered) in [
      (TargetPlatform.iOS, true),
      (TargetPlatform.android, true),
      (TargetPlatform.windows, false),
      (TargetPlatform.macOS, false),
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      expect(const VoiceRecorder().available, offered, reason: '$platform');
      expect(const ChatFiles().available, offered, reason: '$platform');
      expect(canCompressVideo, offered, reason: '$platform');
      expect(canFilterVideo, offered, reason: '$platform');
    }
    debugDefaultTargetPlatformOverride = null;
  });

  test('every channel has a side on both phones', () {
    final activity = _read('$_kotlin/MainActivity.kt');
    for (final (channel, android, ios) in [
      ('night_owl/voice', 'VoiceChannel', 'NightOwlChatMedia.swift'),
      ('night_owl/files', 'FilesChannel', 'NightOwlChatMedia.swift'),
      ('night_owl/video', 'VideoChannel', 'AppDelegate.swift'),
      ('night_owl/video_filter', 'CallVideoFilter', 'NightOwlVideoFilter.m'),
      ('night_owl/system_sound', 'SystemSound', 'AppDelegate.swift'),
    ]) {
      expect(_read('$_kotlin/$android.kt'), contains('"$channel"'));
      expect(activity, contains('$android('), reason: 'made in MainActivity');
      expect(_read('ios/Runner/$ios'), contains('"$channel"'));
    }
  });

  test('what only Android needs is there, and made with the activity', () {
    final activity = _read('$_kotlin/MainActivity.kt');
    for (final (channel, android) in [
      (SoundFocus.channel, 'SoundFocus'),
      (SharpImagePicker.channel, 'PictureChannel'),
    ]) {
      expect(_read('$_kotlin/$android.kt'), contains('"${channel.name}"'));
      expect(activity, contains('$android('));
    }
  });

  test('neither phone uploads the place where a video was filmed', () {
    expect(_read('$_kotlin/VideoChannel.kt'),
        contains('InAppMp4Muxer.Factory { it.clear() }'));
    expect(_read('ios/Runner/AppDelegate.swift'),
        contains('Not the place where it was filmed'));
  });

  test('Android asks for nothing that Google Play keeps for few apps', () {
    // Each of these needs a declaration that a social app does not get, or
    // gets only after a long review.
    final manifest = _read('android/app/src/main/AndroidManifest.xml');
    final asked = RegExp(r'<uses-permission android:name="([\w.]+)"')
        .allMatches(manifest)
        .map((match) => match[1]!.split('.').last)
        .toSet();
    expect(asked, contains('CAMERA'), reason: 'the list was read');
    expect(
        asked.intersection({
          'READ_MEDIA_IMAGES',
          'READ_MEDIA_VIDEO',
          'READ_MEDIA_VISUAL_USER_SELECTED',
          'READ_EXTERNAL_STORAGE',
          'WRITE_EXTERNAL_STORAGE',
          'MANAGE_EXTERNAL_STORAGE',
          'ACCESS_BACKGROUND_LOCATION',
          'READ_CONTACTS',
          'READ_CALL_LOG',
          'READ_PHONE_STATE',
          'QUERY_ALL_PACKAGES',
          'REQUEST_INSTALL_PACKAGES',
          'SYSTEM_ALERT_WINDOW',
        }),
        isEmpty);
  });

  test('Android knows the type of every file a chat accepts', () {
    final files = _read('$_kotlin/FilesChannel.kt');
    for (final extension in chatFileTypes.keys) {
      expect(files, contains(RegExp('"$extension" (->|to) ')));
    }
  });

  test('a file that is too large is refused without being read', () async {
    const channel = MethodChannel('night_owl/files');
    MethodCall? asked;
    messenger.setMockMethodCallHandler(channel, (call) async {
      asked = call;
      return {'path': '', 'name': 'film.zip', 'size': ChatFiles.maxBytes + 1};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final file = await const ChatFiles().pick();
    expect(asked?.arguments,
        {'extensions': chatFileTypes.keys.toList(), 'maxBytes': 52428800});
    await expectLater(const ChatMediaPicker().uploadFile(file!, 'me'),
        throwsA(isA<ChatVideoTooLarge>()));
  });

  test('a recording, and none, come back from the phone', () async {
    const channel = MethodChannel('night_owl/voice');
    Object? answer = {'path': '/cache/voice/1.m4a', 'ms': 1500};
    messenger.setMockMethodCallHandler(channel, (_) async => answer);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final clip = await const VoiceRecorder().stop();
    expect(clip?.path, '/cache/voice/1.m4a');
    expect(clip?.length, const Duration(milliseconds: 1500));
    answer = null;
    expect(await const VoiceRecorder().stop(), isNull);

    messenger.setMockMethodCallHandler(
        channel, (_) async => throw PlatformException(code: 'denied'));
    await expectLater(
        const VoiceRecorder().start(), throwsA(isA<VoiceNotAllowed>()));
  });

  test('the Android libraries are the versions the plugins use', () {
    // Two versions of one library in an app crash it, or a call filter that
    // was compiled for another version.
    final app = _read('android/app/build.gradle.kts');
    final player =
        _pluginBuildFile('video_player_android', 'build.gradle.kts');
    final media3 =
        RegExp(r'exoplayerVersion = "([\d.]+)"').firstMatch(player)![1];
    expect(app, contains('val media3 = "$media3"'));
    final calls = _pluginBuildFile('flutter_webrtc', 'build.gradle');
    final webrtc =
        RegExp(r'io\.github\.webrtc-sdk:android:[\d.]+').firstMatch(calls)![0]!;
    expect(app, contains('compileOnly("$webrtc")'));
  });
}
