import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:night_owl_ub/core/services/temporary_files_io.dart';
import 'package:night_owl_ub/core/utils/web_media_picker.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/notifications/providers/notification_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// The chosen picture is only in the cloud, and there is no network.
class _CloudPicker extends ImagePickerPlatform {
  @override
  Future<XFile?> getImageFromSource(
          {required ImageSource source,
          ImagePickerOptions options = const ImagePickerOptions()}) async =>
      throw PlatformException(code: 'no_valid_image_uri');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a picture that cannot be read is not taken for a change of mind',
      () async {
    final before = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = _CloudPicker();
    addTearDown(() => ImagePickerPlatform.instance = before);
    await expectLater(pickImageBytes(), throwsA(isA<PlatformException>()));
  });

  group('the live list of notices', () {
    late Future<http.Response> Function(http.Request) answer;

    http.Response json(http.Request r, Object body, [int status = 200]) =>
        http.Response(jsonEncode(body), status,
            request: r, headers: {'content-type': 'application/json'});

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await Supabase.initialize(
          url: 'https://fixture.example.test',
          anonKey: 'fixture-public-key',
          debug: false,
          authOptions: const FlutterAuthClientOptions(
              autoRefreshToken: false,
              detectSessionInUri: false,
              localStorage: EmptyLocalStorage()),
          realtimeClientOptions: RealtimeClientOptions(
              transport: (_, __) => throw StateError('no socket in a test')),
          httpClient: MockClient((r) => answer(r)));
    });
    tearDown(() => Supabase.instance.dispose());

    testWidgets('is asked for again after a failure, and keeps its number',
        (tester) async {
      final account = StateProvider<String?>((_) => 'me');
      final container = ProviderContainer(overrides: [
        sessionUserIdProvider.overrideWith((ref) => ref.watch(account)),
      ]);
      addTearDown(container.dispose);
      container.listen(unreadNotifCountProvider, (_, __) {});
      int bell() => container.read(unreadNotifCountProvider);
      Future<void> wait(Duration time) async {
        await tester.pump(time);
        await tester.pump(const Duration(milliseconds: 50));
      }

      // Back after an hour: the sign-in of the first request has run out.
      answer = (r) async => json(r, {'message': 'JWT expired'}, 401);
      await wait(const Duration(milliseconds: 50));
      expect(bell(), 0);
      answer = (r) async => json(r, [
            for (final id in ['a', 'b'])
              {
                'id': id,
                'type': 'like',
                'is_read': false,
                'created_at': '2026-12-31T20:00:00Z'
              }
          ]);
      await wait(const Duration(seconds: 5));
      expect(bell(), 2);

      // Asked for again: the number stays until the answer is there.
      answer = (_) => Completer<http.Response>().future;
      container.invalidate(notificationsProvider);
      await wait(const Duration(milliseconds: 50));
      expect(container.read(notificationsProvider).isLoading, isTrue);
      expect(bell(), 2);

      // But it is never shown to somebody else.
      container.read(account.notifier).state = 'other';
      expect(bell(), 0);
      await wait(const Duration(milliseconds: 50));
      expect(bell(), 0);
      container.dispose();
    });
  });

  group('the copies on the phone', () {
    late Directory folder;
    setUp(() =>
        folder = Directory.systemTemp.createTempSync('nightowl-copies-test-'));
    tearDown(() => folder.deleteSync(recursive: true));

    void put(String name) => File('${folder.path}/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    List<String> left() => [
          for (final entry in folder.listSync(recursive: true))
            entry.path.substring(folder.path.length + 1).replaceAll(r'\', '/')
        ]..sort();

    test('all go, with the folders they lie in', () async {
      put('libCachedImageData/seen.jpg');
      put('4f1c/holiday.jpg');
      put('files/9/song.mp3');
      put('camera.jpg');
      await emptyFolder(folder, const ['']);
      expect(left(), isEmpty);
    });

    test('only ours go where others keep files too', () async {
      put('night_owl_edit_1.jpg');
      put('nightowl_story_2.mp4');
      put('night_owl_file_3/song.mp3');
      put('shaders/night_owl_4');
      await emptyFolder(folder, const ['night_owl_', 'nightowl_']);
      expect(left(), ['shaders', 'shaders/night_owl_4']);
    });
  });
}
