import '../../../core/services/supabase_service.dart';

/// How a person arranged the posts of their profile, for everybody who opens
/// it. Older backends have neither setting.
class ProfileGrid {
  /// At most three, newest pin first.
  final List<String> pinned;

  /// Videos kept only in the Reels tab (Instagram's "Show in main profile
  /// grid" switched off).
  final Set<String> hidden;
  const ProfileGrid({this.pinned = const [], this.hidden = const {}});

  static Future<ProfileGrid> of(String userId) async {
    final ids = await Future.wait([
      _ids('pinned_post_ids', userId),
      _ids('grid_hidden_post_ids', userId),
    ]);
    return ProfileGrid(pinned: ids[0], hidden: ids[1].toSet());
  }

  static Future<List<String>> _ids(String rpc, String userId) async {
    try {
      final rows = await SupabaseService.client.rpc(rpc,
          params: {'p_user': userId}).timeout(const Duration(seconds: 8));
      return [
        for (final row in (rows is List ? rows : const []))
          if (row is String) row
      ];
    } catch (_) {
      return const [];
    }
  }

  /// [rows], the first page of the posts read with [columns], led by the
  /// pinned ones even when they are older than that page.
  Future<List<Map<String, dynamic>>> pinnedFirst(
      List<Map<String, dynamic>> rows, String columns) async {
    if (pinned.isEmpty) return rows;
    final missing =
        pinned.where((id) => !rows.any((row) => row['id'] == id)).toList();
    var extra = <Map<String, dynamic>>[];
    if (missing.isNotEmpty) {
      try {
        extra = await SupabaseService.client
            .from('posts')
            .select(columns)
            .inFilter('id', missing);
      } catch (_) {}
    }
    final byId = {
      for (final row in [...rows, ...extra]) row['id']: row
    };
    return [
      for (final id in pinned)
        if (byId[id] != null) byId[id]!,
      for (final row in rows)
        if (!pinned.contains(row['id'])) row,
    ];
  }
}
