import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

/// How much of the phone's gallery the person lets the app see.
enum GalleryAccess {
  full,

  /// Only the photos and videos they chose for the app (Android 14, iOS 14).
  limited,
  denied,

  /// Denied, and the phone does not ask again: only its settings change it.
  blocked,

  /// There is no gallery inside the app here: web, desktop, or a phone build
  /// whose native side does not answer the channel.
  unavailable;

  bool get open => this == full || this == limited;
}

enum GalleryKind { all, images, videos }

/// One photo or video of the phone. Nothing of it is copied or uploaded until
/// it is chosen.
@immutable
class GalleryItem {
  final String id;
  final bool isVideo;

  /// For example `image/heic` or `video/mp4`.
  final String mime;
  final Duration duration;

  /// 0 when the phone does not say.
  final int bytes;

  /// Seconds since 1970; an edited photo keeps its id and changes this.
  final int modified;

  const GalleryItem({
    required this.id,
    this.isVideo = false,
    this.mime = '',
    this.duration = Duration.zero,
    this.bytes = 0,
    this.modified = 0,
  });

  factory GalleryItem.fromMap(Map<Object?, Object?> map) => GalleryItem(
        id: map['id'].toString(),
        isVideo: map['video'] == true,
        mime: (map['mime'] as String? ?? '').toLowerCase(),
        duration: Duration(milliseconds: (map['ms'] as num?)?.toInt() ?? 0),
        bytes: (map['bytes'] as num?)?.toInt() ?? 0,
        modified: (map['modified'] as num?)?.toInt() ?? 0,
      );

  /// Why this video cannot be published, or null when it can (photos always
  /// can: they are made smaller first). [maxMb] null: size does not matter.
  String? videoProblem({int? maxMb, Duration? maxLength}) {
    if (!isVideo) return null;
    if (!const {'video/mp4', 'video/quicktime', 'video/x-m4v', 'video/webm'}
        .contains(mime)) {
      return 'Энэ төрлийн видеог оруулах боломжгүй. MP4, MOV, WebM видео сонгоно уу.';
    }
    if (maxLength != null && duration > maxLength) {
      return '${maxLength.inSeconds} секундээс богино видео сонгоно уу.';
    }
    if (maxMb != null && bytes > maxMb * 1024 * 1024) {
      return 'Энэ видео ${(bytes / (1024 * 1024)).ceil()}MB байна. $maxMb'
          'MB хүртэл видео сонгоно уу.';
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is GalleryItem &&
      other.id == id &&
      other.isVideo == isVideo &&
      other.modified == modified;
  @override
  int get hashCode => Object.hash(id, isVideo, modified);
}

class GalleryAlbum {
  final String id;
  final String name;
  final int count;

  /// Its newest photo or video.
  final GalleryItem cover;

  const GalleryAlbum(
      {required this.id,
      required this.name,
      required this.count,
      required this.cover});

  factory GalleryAlbum.fromMap(Map<Object?, Object?> map) => GalleryAlbum(
        id: map['id'].toString(),
        name: map['name'] as String? ?? '',
        count: (map['count'] as num?)?.toInt() ?? 0,
        cover: GalleryItem.fromMap(map['cover']! as Map),
      );

  /// The phone names its own folders in English.
  String get title => switch (name.trim().toLowerCase()) {
        '' || '0' => 'Бусад',
        'camera' => 'Камер',
        'screenshots' => 'Дэлгэцийн зураг',
        'screen recordings' ||
        'screenrecorder' ||
        'screenrecordings' =>
          'Дэлгэцийн бичлэг',
        'download' || 'downloads' => 'Татсан файл',
        _ => name,
      };
}

/// The phone's photos and videos, for the new post, story and reel screens
/// (Android: GalleryChannel.kt, which documents the channel).
class DeviceGallery {
  static const channel = MethodChannel('night_owl/gallery');

  const DeviceGallery();

  /// False where [access] can only answer [GalleryAccess.unavailable].
  bool get possible =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// The permission as it is now; never shows a dialog.
  Future<GalleryAccess> access() => _access('access');

  /// Asks for the permission. With limited access the phone lets the person
  /// choose again which photos and videos the app sees.
  Future<GalleryAccess> request() => _access('request');

  Future<GalleryAccess> _access(String method) async {
    if (!possible) return GalleryAccess.unavailable;
    try {
      return switch (await channel.invokeMethod<String>(method)) {
        'full' => GalleryAccess.full,
        'limited' => GalleryAccess.limited,
        'blocked' => GalleryAccess.blocked,
        'denied' => GalleryAccess.denied,
        _ => GalleryAccess.unavailable,
      };
    } on MissingPluginException {
      return GalleryAccess.unavailable;
    } on PlatformException {
      return GalleryAccess.denied;
    }
  }

  /// Opens this app's page in the phone's settings.
  Future<void> openSettings() => channel.invokeMethod<void>('settings');

  /// The folders that hold photos or videos, latest used first.
  Future<List<GalleryAlbum>> albums(GalleryKind kind) async => [
        for (final album in await channel.invokeListMethod<Map<Object?, Object?>>(
                'albums', {'kind': kind.name}) ??
            const <Map<Object?, Object?>>[])
          GalleryAlbum.fromMap(album),
      ];

  /// Newest first. Fewer than [limit] means there are no more.
  Future<List<GalleryItem>> items(GalleryKind kind,
          {String? album, int offset = 0, int limit = 120}) async =>
      [
        for (final item in await channel.invokeListMethod<Map<Object?, Object?>>(
                'items', {
              'kind': kind.name,
              'album': album,
              'offset': offset,
              'limit': limit,
            }) ??
            const <Map<Object?, Object?>>[])
          GalleryItem.fromMap(item),
      ];

  /// A JPEG that fills [width] x [height] pixels.
  Future<Uint8List?> thumbnail(GalleryItem item,
          {required int width, required int height}) =>
      channel.invokeMethod<Uint8List>('thumbnail', {
        'id': item.id,
        'video': item.isVideo,
        'width': width,
        'height': height,
      });

  /// Copies a chosen photo or video into the app and returns the copy's path.
  /// A photo becomes an upright JPEG whose longer side is at most [maxSide].
  Future<String> file(GalleryItem item, {int maxSide = 1440}) async {
    final answer = await channel.invokeMapMethod<String, Object?>(
        'file', {'id': item.id, 'video': item.isVideo, 'maxSide': maxSide});
    final path = answer?['path'];
    if (path is! String || path.isEmpty) {
      throw StateError('The gallery gave no file');
    }
    return path;
  }
}

/// A grid tile's picture. The phone makes it, so a screen of tiles needs a few
/// small JPEGs and not the full photos.
@immutable
class GalleryThumbnail extends ImageProvider<GalleryThumbnail> {
  final DeviceGallery gallery;
  final GalleryItem item;
  final int width;
  final int height;

  const GalleryThumbnail(this.gallery, this.item,
      {required this.width, required this.height});

  @override
  Future<GalleryThumbnail> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
          GalleryThumbnail key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
          codec: _load(decode), scale: 1, debugLabel: 'gallery ${item.id}');

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    try {
      final bytes = await gallery.thumbnail(item, width: width, height: height);
      if (bytes == null || bytes.isEmpty) throw StateError('No thumbnail');
      return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (_) {
      // Forget the failure, so the tile tries again when it is next shown.
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is GalleryThumbnail &&
      other.item == item &&
      other.width == width &&
      other.height == height;
  @override
  int get hashCode => Object.hash(item, width, height);
}
