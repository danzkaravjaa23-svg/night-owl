import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/constants/app_constants.dart';
import 'package:night_owl_ub/core/services/media_access.dart';
import 'package:night_owl_ub/core/widgets/post_grid_thumbnail.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';

const _backend = 'https://example.supabase.co';
const _owner = '11111111-2222-4333-8444-555555555555';
const _post = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';

void main() {
  group('postThumbnailUrl', () {
    test('sits next to the first post file', () {
      expect(
          postThumbnailUrl(
              '$_backend/storage/v1/object/public/posts/$_owner/${_post}_0.mp4',
              backend: _backend),
          '$_backend/storage/v1/object/public/posts/$_owner/'
          '${_post}_0.mp4.thumb.jpg');
    });

    test('ignores signed queries, other buckets, thumbnails and outsiders', () {
      expect(
          postThumbnailUrl(
              '$_backend/storage/v1/object/sign/posts/$_owner/${_post}_0.jpg?token=x',
              backend: _backend),
          endsWith('${_post}_0.jpg.thumb.jpg'));
      for (final url in [
        null,
        '$_backend/storage/v1/object/public/stories/$_owner/${_post}_0.jpg',
        '$_backend/storage/v1/object/public/posts/$_owner/${_post}_0.jpg.thumb.jpg',
        '$_backend/storage/v1/object/public/posts/$_owner/live-replay.mp4',
        'https://evil.example/storage/v1/object/public/posts/$_owner/${_post}_0.jpg',
      ]) {
        expect(postThumbnailUrl(url, backend: _backend), isNull, reason: url);
      }
    });
  });

  testWidgets('non-post media shows the fallback', (tester) async {
    await tester.pumpWidget(const ProviderScope(
        child: MaterialApp(
            home: PostGridThumbnail(
                url: 'https://elsewhere.example/a.jpg',
                fallback: Text('original')))));
    expect(find.text('original'), findsOneWidget);
  });

  testWidgets('only the server can say that there is no small picture',
      (tester) async {
    addTearDown(PostGridThumbnail.missing.clear);
    Object error = TimeoutException('no connection');
    var asked = 0;
    Future<void> open() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(ProviderScope(
          overrides: [
            sessionUserIdProvider.overrideWithValue('me'),
            authorizedMediaSignerProvider.overrideWithValue((_) async {
              asked++;
              throw error;
            }),
          ],
          child: const MaterialApp(
              home: PostGridThumbnail(
                  url: '${AppConstants.backendUrl}/storage/v1/object/public/'
                      'posts/$_owner/${_post}_0.jpg',
                  fallback: Text('original')))));
      for (var i = 0; i < 3; i++) {
        await tester.pump();
      }
    }

    await open();
    expect(find.text('original'), findsNothing);
    error = StateError('No access to the file');
    await open();
    expect(asked, 2, reason: 'the connection is back');
    expect(find.text('original'), findsOneWidget);
    await open();
    expect(asked, 2, reason: 'there is none');
    expect(find.text('original'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
