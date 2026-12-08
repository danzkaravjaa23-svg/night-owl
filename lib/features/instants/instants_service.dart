import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/services/supabase_service.dart';
import '../auth/providers/auth_provider.dart';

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
      username: name is String && name.trim().isNotEmpty ? name : 'Найз',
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

/// Sending failed for a reason worth telling the user.
class InstantSendException implements Exception {
  final String message;
  const InstantSendException(this.message);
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

  Future<void> send(Uint8List bytes, {String mime = 'image/jpeg'}) async {
    if (bytes.length > 700000) {
      throw const InstantSendException(
          'Зураг хэт том байна. Дахин дарж үзнэ үү.');
    }
    try {
      await client.rpc('send_instant', params: {
        'p_image': base64Encode(bytes),
        'p_mime': mime,
      }).timeout(_timeout);
    } on PostgrestException catch (e) {
      throw InstantSendException(e.code == '54000'
          ? 'Өнөөдөр хэт олон "Яг Одоо" илгээлээ. Маргааш дахин оролдоорой.'
          : 'Илгээж чадсангүй. Дахин оролдоно уу.');
    } on TimeoutException {
      throw const InstantSendException(
          'Сүлжээ удаан байна. Дахин оролдоно уу.');
    }
  }

  /// Opens an instant once. Null when it is gone or was already opened.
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

/// Unopened instants for the signed-in account. Empty when signed out or when
/// the backend does not offer instants yet.
final instantInboxProvider =
    FutureProvider.autoDispose<List<InstantSender>>((ref) async {
  final me = ref.watch(sessionUserIdProvider);
  if (me == null) return const [];
  try {
    return await ref.read(instantsServiceProvider).inbox();
  } catch (_) {
    return const [];
  }
});
