import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../constants/app_constants.dart';
import 'supabase_service.dart';

/// Only our own Storage origin can request a signed URL using this session.
({String bucket, String path})? protectedStorageObject(String url,
    {String backend = AppConstants.backendUrl}) {
  final uri = Uri.tryParse(url), origin = Uri.tryParse(backend);
  if (uri == null ||
      origin == null ||
      !{'http', 'https'}.contains(uri.scheme) ||
      !{'http', 'https'}.contains(origin.scheme) ||
      !uri.hasAuthority ||
      !origin.hasAuthority ||
      uri.userInfo.isNotEmpty ||
      uri.origin != origin.origin) {
    return null;
  }
  final parts = uri.pathSegments;
  if (parts.length < 6 ||
      parts.take(3).join('/') != 'storage/v1/object' ||
      !{'public', 'sign', 'authenticated'}.contains(parts[3]) ||
      !{'posts', 'stories', 'avatars', 'venues', 'chat'}.contains(parts[4]) ||
      parts.skip(5).any((part) =>
          part.isEmpty ||
          part == '.' ||
          part == '..' ||
          part.contains('/') ||
          part.contains('\\'))) {
    return null;
  }
  return (bucket: parts[4], path: parts.skip(5).join('/'));
}

final authorizedMediaSignerProvider =
    Provider<Future<String> Function(String)>((_) => authorizedMediaUrl);
final authorizedMediaClockProvider =
    Provider<DateTime Function()>((_) => DateTime.now);

bool sameProtectedMediaObject(String previous, String next) {
  final before = protectedStorageObject(previous);
  return before != null && before == protectedStorageObject(next);
}

/// Files whose addresses were asked for in this moment, by bucket.
final _asked = <String, Map<String, Completer<String>>>{};

/// A signed address of a file. A screen of pictures asks for all of them while
/// it is drawn: they go to the server as one question, not one for each.
Future<String> authorizedMediaUrl(String url) {
  final object = protectedStorageObject(url);
  if (object == null) return Future.value(url);
  final asked = _asked.putIfAbsent(object.bucket, () {
    scheduleMicrotask(() => _signAsked(object.bucket));
    return {};
  });
  return asked.putIfAbsent(object.path, Completer<String>.new).future;
}

/// False once the server has said that it shares no addresses.
bool _shares = true;

/// Addresses that everyone who may see the files has in common, so that the
/// CDN keeps the pictures (202612280102_shared_media.sql). Files without one
/// are left out and get an address of their own.
Future<Map<String, String>> _sharedAddresses(
    String bucket, List<String> paths) async {
  if (!_shares ||
      !{'posts', 'avatars', 'venues'}.contains(bucket) ||
      SupabaseService.currentUser == null) {
    return const {};
  }
  try {
    final rows = await SupabaseService.client.rpc('shared_media', params: {
      'p_bucket': bucket,
      'p_names': paths
    }).timeout(const Duration(seconds: 3)) as List;
    return {
      for (final row in rows)
        if ('${row['address']}'.startsWith('/object/sign/$bucket/'))
          '${row['name']}':
              '${AppConstants.backendUrl}/storage/v1${row['address']}'
    };
  } on PostgrestException catch (error) {
    if (error.code == 'PGRST202') _shares = false;
  } catch (_) {
    // Slow or no answer: the picture's own address is asked for instead.
  }
  return const {};
}

Future<void> _signAsked(String bucket) async {
  final asked = _asked.remove(bucket)!;
  final files = SupabaseService.client.storage.from(bucket);
  try {
    (await _sharedAddresses(bucket, asked.keys.toList()))
        .forEach((path, address) => asked.remove(path)?.complete(address));
    if (asked.isEmpty) return;
    if (asked.length == 1) {
      final MapEntry(key: path, value: answer) = asked.entries.single;
      return answer.complete(await files.createSignedUrl(path, 300));
    }
    final signed = await files.createSignedUrls(asked.keys.toList(), 300);
    final addresses = {for (final file in signed) file.path: file.signedUrl};
    asked.forEach((path, answer) {
      final address = addresses[path];
      // A file that is gone or not mine to see comes back without an address.
      address != null && address.contains('/object/sign/')
          ? answer.complete(address)
          : answer.completeError(StateError('No access to the file'));
    });
  } catch (error, trace) {
    for (final answer in asked.values) {
      if (!answer.isCompleted) answer.completeError(error, trace);
    }
  }
}

/// Suffix of the small grid picture stored next to a post's first media
/// file (`<id>_0.jpg` → `<id>_0.jpg.thumb.jpg`). Storage lets a viewer read
/// it exactly when the viewer may read the original.
const postThumbnailSuffix = '.thumb.jpg';

/// The grid thumbnail URL for a post media [url], or null when [url] is not
/// a post upload (other buckets, external links, already a thumbnail).
String? postThumbnailUrl(String? url,
    {String backend = AppConstants.backendUrl}) {
  if (url == null) return null;
  final object = protectedStorageObject(url, backend: backend);
  if (object == null ||
      object.bucket != 'posts' ||
      !RegExp(r'^[0-9a-fA-F-]{36}/[0-9a-fA-F-]{36}_\d+\.[A-Za-z0-9]{2,5}$')
          .hasMatch(object.path)) {
    return null;
  }
  return '${Uri.parse(backend).origin}/storage/v1/object/public/posts/'
      '${object.path}$postThumbnailSuffix';
}
