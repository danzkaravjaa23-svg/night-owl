import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../../core/utils/image_compress.dart';
import '../auth/providers/auth_provider.dart';
import '../../core/l10n/tr.dart';

/// An unopened instant waiting for me.
class InstantPreview {
  final String id;
  final String userId;
  final String username;
  final String? avatarUrl;
  final DateTime createdAt;
  const InstantPreview({
    required this.id,
    required this.userId,
    required this.username,
    required this.createdAt,
    this.avatarUrl,
  });

  static InstantPreview? fromRow(Object? row) {
    if (row is! Map) return null;
    final id = row['id'], user = row['user_id'], at = row['created_at'];
    if (id is! String || user is! String || at is! String) return null;
    final created = DateTime.tryParse(at);
    if (created == null) return null;
    final name = row['username'];
    return InstantPreview(
      id: id,
      userId: user,
      username: name is String && name.trim().isNotEmpty ? name : tr('Найз'),
      avatarUrl: row['avatar_url'] as String?,
      createdAt: created.toLocal(),
    );
  }
}

/// One sender's unopened instants, oldest first (opened in that order).
class InstantSender {
  final String userId;
  final String username;
  final String? avatarUrl;
  final List<InstantPreview> instants;
  const InstantSender(
      {required this.userId,
      required this.username,
      required this.instants,
      this.avatarUrl});
}

/// An opened instant (only returned once per viewer).
class InstantPhoto {
  final String id;
  final String userId;
  final Uint8List bytes;
  final DateTime createdAt;
  const InstantPhoto(
      {required this.id,
      required this.userId,
      required this.bytes,
      required this.createdAt});
}

/// My instants of the last 24 hours, newest first, and how many friends
/// receive one.
class MyInstants {
  final int friends;
  final List<({String id, DateTime createdAt, int views})> sent;
  const MyInstants({required this.friends, this.sent = const []});

  static MyInstants? fromJson(Object? json) {
    if (json is! Map || json['friends'] is! num) return null;
    final rows = json['sent'];
    return MyInstants(friends: (json['friends'] as num).toInt(), sent: [
      if (rows is List)
        for (final row in rows)
          if (row is Map)
            if ((row['id'], DateTime.tryParse('${row['created_at']}'))
                case (final String id, final DateTime at))
              (
                id: id,
                createdAt: at.toLocal(),
                views: (row['views'] as num?)?.toInt() ?? 0
              ),
    ]);
  }
}

/// Sending failed for a reason worth telling the user.
class InstantSendException implements Exception {
  final String message;

  /// It may have arrived all the same.
  final bool unsure;
  const InstantSendException(this.message, {this.unsure = false});
  @override
  String toString() => message;
}

class InstantsService {
  final SupabaseClient client;
  const InstantsService(this.client);

  static const _timeout = Duration(seconds: 20);

  /// Unopened instants grouped by sender, newest sender first.
  Future<List<InstantSender>> inbox() async {
    final rows = await client.rpc('instant_inbox').timeout(_timeout);
    final previews = [
      for (final row in (rows is List ? rows : const []))
        if (InstantPreview.fromRow(row) case final p?) p,
    ];
    final bySender = <String, List<InstantPreview>>{};
    for (final p in previews) {
      bySender.putIfAbsent(p.userId, () => []).add(p);
    }
    final senders = [
      for (final entry in bySender.entries)
        InstantSender(
          userId: entry.key,
          username: entry.value.first.username,
          avatarUrl: entry.value.first.avatarUrl,
          instants: [...entry.value]
            ..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
        ),
    ]..sort((a, b) =>
        b.instants.last.createdAt.compareTo(a.instants.last.createdAt));
    return senders;
  }

  /// What the server takes.
  static const _maxBytes = 700000;

  Future<void> send(Uint8List bytes, {String mime = 'image/jpeg'}) async {
    if (bytes.length > _maxBytes) {
      // A photo in the dark is full of grain and comes out large.
      try {
        bytes = await compressToJpeg(bytes, maxDim: 1080, quality: 0.7);
        mime = 'image/jpeg';
      } catch (_) {
        // Said below.
      }
    }
    if (bytes.length > _maxBytes) {
      throw InstantSendException(
          tr('Зураг хэт том байна. Дахин дарж үзнэ үү.'));
    }
    try {
      // The same time by size as a post (post_media_io.dart).
      await client.rpc('send_instant', params: {
        'p_image': base64Encode(bytes),
        'p_mime': mime,
      }).timeout(Duration(seconds: 120 + bytes.length ~/ 64000));
    } on PostgrestException catch (e) {
      throw InstantSendException(e.code == '54000'
          ? tr('Өнөөдөр хэт олон "Яг Одоо" илгээлээ. Маргааш дахин оролдоорой.')
          : tr('Илгээж чадсангүй. Дахин оролдоно уу.'));
    } on TimeoutException {
      throw InstantSendException(
          tr('Илгээсэн эсэхийг баталж чадсангүй. '
          'Давтан илгээхээс өмнө Мессеж хуудасныхаа дээд эгнээг шалгаарай.'),
          unsure: true);
    }
  }

  Future<MyInstants?> mine() async => MyInstants.fromJson(
      await client.rpc('my_instants_summary').timeout(_timeout));

  /// Opens an instant once. Null when it is gone or was already opened.
  /// My own can be opened again and again.
  Future<InstantPhoto?> open(String id) async {
    final row = await client
        .rpc('open_instant', params: {'p_id': id}).timeout(_timeout);
    if (row is! Map) return null;
    final image = row['image'], user = row['user_id'], at = row['created_at'];
    if (image is! String || user is! String || at is! String) return null;
    try {
      return InstantPhoto(
        id: id,
        userId: user,
        bytes: base64Decode(image),
        createdAt: (DateTime.tryParse(at) ?? DateTime.now()).toLocal(),
      );
    } on FormatException {
      return null;
    }
  }
}

final instantsServiceProvider =
    Provider<InstantsService>((ref) => InstantsService(SupabaseService.client));

/// Unopened instants for the signed-in account. Empty when signed out. A
/// failed fetch is an error that keeps the last answer (readers use
/// valueOrNull), so a reload on a weak signal does not empty the row; with
/// no answer yet, as when the backend has no instants, the row is empty.
final instantInboxProvider =
    FutureProvider.autoDispose<List<InstantSender>>((ref) async {
  final me = ref.watch(sessionUserIdProvider);
  if (me == null) return const [];
  return ref.read(instantsServiceProvider).inbox();
});

/// Instants opened on this phone: left out of the row at once, whatever the
/// inbox reload after them gives (a failed one keeps the last answer).
/// Emptied for another account, as every receiver has the same instant id.
final openedInstantIdsProvider = StateProvider<Set<String>>((ref) {
  ref.watch(sessionUserIdProvider);
  return const {};
});

/// My own instants. Null when signed out; a failed fetch keeps the last
/// answer, as above, and with none nothing about them is shown.
final myInstantsProvider = FutureProvider.autoDispose<MyInstants?>((ref) async {
  if (ref.watch(sessionUserIdProvider) == null) return null;
  return ref.read(instantsServiceProvider).mine();
});

/// The picture of one of my own instants, fetched once.
final myInstantPhotoProvider =
    FutureProvider.family<InstantPhoto?, String>((ref, id) async {
  try {
    return await ref.read(instantsServiceProvider).open(id);
  } catch (_) {
    return null;
  }
});
