import 'package:flutter/material.dart';

typedef ChatRow = Map<String, dynamic>;

/// The messages of one chat or group: the newest ones come live, older ones
/// a page at a time. Asking for everything stopped at the server's 1,000
/// rows, and nothing older could be reached.
class ChatPages {
  /// What a chat opens with, and what one look further back brings.
  static const size = 60;

  /// Oldest first.
  List<ChatRow> rows;

  /// Nothing older is left on the server.
  bool complete = false;

  /// Where the newest messages began when the live channel was joined; what
  /// is older came from [older] and is not in what the channel says.
  DateTime? _liveFrom;

  ChatPages([List<ChatRow> seen = const []]) : rows = seen;

  static DateTime at(ChatRow row) =>
      DateTime.tryParse(row['created_at'] as String? ?? '') ??
      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  static List<ChatRow> _sorted(Iterable<ChatRow> rows) {
    final times = Map<ChatRow, DateTime>.identity();
    return rows.toList()
      ..sort((a, b) => (times[a] ??= at(a)).compareTo(times[b] ??= at(b)));
  }

  /// The channel is joined anew.
  void joined() => _liveFrom = null;

  /// [data] is what the channel has now: the newest [size] messages.
  void live(List<ChatRow> data) {
    final fresh = _sorted(data);
    final full = fresh.length >= size;
    if (fresh.isEmpty) {
      rows = fresh;
      complete = true;
      return;
    }
    final ids = {for (final row in fresh) row['id']};
    if (_liveFrom == null) {
      _liveFrom = at(fresh.first);
      if (!full) {
        // This is the whole chat.
        rows = const [];
        complete = true;
      }
      // Away for more than a page: what is known does not reach to what is
      // new, and the hole is filled by looking further back again.
      if (full && !rows.any((row) => ids.contains(row['id']))) {
        rows = const [];
        complete = false;
      }
    }
    final from = _liveFrom!, first = at(fresh.first);
    rows = [
      for (final row in rows)
        if (!ids.contains(row['id']))
          // Older than the channel ever said, or pushed out of its newest
          // ones by later messages. Anything else was taken back.
          if (at(row).isBefore(from) || (full && at(row).isBefore(first))) row,
      ...fresh,
    ];
  }

  /// The row [id] with [fields] put in: the channel says nothing about a
  /// message older than its newest ones.
  void change(Object? id, ChatRow fields) => rows = [
        for (final row in rows)
          row['id'] == id ? {...row, ...fields} : row
      ];

  /// [page] is what the server had before [rows], [asked] at most.
  void older(List<ChatRow> page, {int asked = size}) {
    final ids = {for (final row in rows) row['id']};
    rows = [
      ..._sorted(page.where((row) => !ids.contains(row['id']))),
      ...rows,
    ];
    if (page.length < asked) complete = true;
  }
}

/// Brings one row of a chat (newest at offset 0) to the middle of the screen.
/// [ago] of [count] rows are newer than it. Rows far away are not built, so
/// this goes near it first and then on, one screen at a time, until
/// [contextOf] finds it. False when it never did.
Future<bool> showChatRow(ScrollController scroll,
    {required int ago,
    required int count,
    required BuildContext? Function() contextOf,
    required bool Function() isOlder}) async {
  if (!scroll.hasClients) return false;
  if (contextOf() == null && count > 0) {
    final end = scroll.position.maxScrollExtent;
    scroll.jumpTo((end * ago / count).clamp(0, end).toDouble());
    await WidgetsBinding.instance.endOfFrame;
  }
  for (var step = 0; step < 80 && contextOf() == null; step++) {
    if (!scroll.hasClients) return false;
    final position = scroll.position;
    final next = (position.pixels +
            (isOlder() ? 1 : -1) * position.viewportDimension * 0.8)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (next == position.pixels) break;
    scroll.jumpTo(next);
    await WidgetsBinding.instance.endOfFrame;
  }
  final found = contextOf();
  if (found == null || !found.mounted) return false;
  await Scrollable.ensureVisible(found,
      alignment: 0.5, duration: const Duration(milliseconds: 250));
  // Pictures that came meanwhile moved it.
  final settled = contextOf();
  if (settled != null && settled.mounted) {
    await Scrollable.ensureVisible(settled,
        alignment: 0.5, duration: const Duration(milliseconds: 150));
  }
  return true;
}
