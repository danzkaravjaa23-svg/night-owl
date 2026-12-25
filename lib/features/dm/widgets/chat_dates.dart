/// Day labels for chat threads (direct and group).
library;
import '../../../core/l10n/tr.dart';

List<String> get _weekdays => [
  tr('Даваа гараг'),
  tr('Мягмар гараг'),
  tr('Лхагва гараг'),
  tr('Пүрэв гараг'),
  tr('Баасан гараг'),
  tr('Бямба гараг'),
  tr('Ням гараг'),
];

/// The separator above a day's messages: today, yesterday, the weekday for
/// the past week, the date before that, and its year once it is another one.
String chatDayLabel(DateTime day, {DateTime? now}) {
  final local = day.toLocal();
  final today = (now ?? DateTime.now()).toLocal();
  // Whole calendar days, not 24-hour spans.
  final days = DateTime.utc(today.year, today.month, today.day)
      .difference(DateTime.utc(local.year, local.month, local.day))
      .inDays;
  if (days <= 0) return tr('Өнөөдөр');
  if (days == 1) return tr('Өчигдөр');
  if (days < 7) return _weekdays[local.weekday - 1];
  if (local.year == today.year) {
    return tr('{0}-р сарын {1}', [local.month, local.day]);
  }
  return tr('{0} оны {1} сарын {2}', [local.year, local.month, local.day]);
}

/// [chatDayLabel] for a stored `created_at` value; empty when it is missing.
String chatDayLabelOf(String? iso, {DateTime? now}) {
  final at = iso == null ? null : DateTime.tryParse(iso);
  return at == null ? '' : chatDayLabel(at, now: now);
}
