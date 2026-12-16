import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/constants/app_constants.dart';
import 'package:night_owl_ub/core/services/media_access.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_video.dart';

final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');

void main() {
  const channel = MethodChannel('night_owl/video');

  // Builds before 23 sent videos from Android phones without a poster: the
  // chat showed an empty tile with a play mark.
  testWidgets('a chat video without a poster shows a frame of the video',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final asked = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      asked.add((call.method, (call.arguments as Map)['path']));
      return _png;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    chatFrameStore = () => null;
    const video =
        '${AppConstants.backendUrl}/storage/v1/object/public/chat/a/1.mp4';
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWith((ref) => 'me'),
          authorizedMediaSignerProvider
              .overrideWithValue((url) async => '$url?signed')
        ],
        child: const MaterialApp(
            home: ChatVideoFrame(videoUrl: video, blank: Text('blank')))));
    expect(find.text('blank'), findsOneWidget);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(asked, [('poster', '$video?signed')]);
    expect(
        tester.widgetList<Image>(find.byType(Image)).any((image) =>
            image.image is MemoryImage &&
            listEquals((image.image as MemoryImage).bytes, _png)),
        isTrue);
    await tester.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
  });
}
