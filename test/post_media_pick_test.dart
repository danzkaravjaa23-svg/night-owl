import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:night_owl_ub/features/post/utils/post_media.dart';

/// Records which gallery request the post composer's picker makes.
class _RecordingPicker extends ImagePickerPlatform {
  final calls = <String>[];

  @override
  Future<List<XFile>> getMedia({required MediaOptions options}) async {
    calls.add('media multiple=${options.allowMultiple} limit=${options.limit}');
    return const [];
  }

  @override
  Future<List<XFile>> getMultiImageWithOptions(
      {MultiImagePickerOptions options =
          const MultiImagePickerOptions()}) async {
    calls.add('images limit=${options.limit}');
    return const [];
  }

  @override
  Future<XFile?> getImageFromSource(
      {required ImageSource source,
      ImagePickerOptions options = const ImagePickerOptions()}) async {
    calls.add('image source=${source.name}');
    return null;
  }
}

void main() {
  late _RecordingPicker picker;
  setUp(() => ImagePickerPlatform.instance = picker = _RecordingPicker());

  test('what the pickers left is deleted after a day, and nothing else',
      () async {
    final cache = Directory.systemTemp.createTempSync('nightowl-sweep-');
    addTearDown(() => cache.deleteSync(recursive: true));
    const uuid = '0f8fad5b-d9cb-469f-a165-70867728950e';
    for (final left in [
      '$uuid/film.mp4',
      '${uuid}1234567890.jpg',
      'scaled_photo.jpg',
      'night_owl_edit_1.jpg',
      'REC123.mp4',
      'CAP123.jpg',
    ]) {
      File('${cache.path}/$left').createSync(recursive: true);
    }
    for (final kept in [
      'video/a.mp4',
      'pictures/$uuid.jpg',
      'nightOwlVideos/b',
      'libCachedImageData/c',
      'RECENT.json',
    ]) {
      File('${cache.path}/$kept').createSync(recursive: true);
    }
    await sweepPickedMedia(folders: [cache.path]);
    expect(cache.listSync(), hasLength(11), reason: 'all of it is new');
    await sweepPickedMedia(folders: [cache.path], olderThan: Duration.zero);
    String name(FileSystemEntity entry) =>
        entry.uri.pathSegments.lastWhere((part) => part.isNotEmpty);
    expect(
        cache.listSync().map(name),
        unorderedEquals([
          'video',
          'pictures',
          'nightOwlVideos',
          'libCachedImageData',
          'RECENT.json',
        ]));
  });

  test('a new post asks the gallery for up to 10 photos or videos', () async {
    expect(await pickPostMedia(limit: 10), isEmpty);
    expect(picker.calls, ['media multiple=true limit=10']);
  });

  test('adding to a photo post asks for photos only, up to the free slots',
      () async {
    await pickPostMedia(limit: 9, imagesOnly: true);
    await pickPostMedia(limit: 2, imagesOnly: true);
    expect(picker.calls, ['images limit=9', 'images limit=2']);
  });

  test('one free slot opens a single pick (multi-select needs 2 or more)',
      () async {
    await pickPostMedia(limit: 1, imagesOnly: true);
    await pickPostMedia(limit: 1);
    await pickPostMedia(multiple: false);
    expect(picker.calls, [
      'image source=gallery',
      'media multiple=false limit=null',
      'media multiple=false limit=null',
    ]);
  });
}
