/// Day labels for chat threads (direct and group).
library;

const _weekdays = [
  'Даваа гараг',
  'Мягмар гараг',
  'Лхагва гараг',
  'Пүрэв гараг',
  'Баасан гараг',
  'Бямба гараг',
  'Ням гараг',
];

/// The separator above a day's messages: today, yesterday, the weekday for
/// the past week, and the full date with its year before that, so an old
/// conversation always says exactly when it happened.
String chatDayLabel(DateTime day, {DateTime? now}) {
  final local = day.toLocal();
  final today = (now ?? DateTime.now()).toLocal();
  // Whole calendar days, not 24-hour spans.
  final days = DateTime.utc(today.year, today.month, today.day)
      .difference(DateTime.utc(local.year, local.month, local.day))
      .inDays;
  if (days <= 0) return 'Өнөөдөр';
  if (days == 1) return 'Өчигдөр';
  if (days < 7) return _weekdays[local.weekday - 1];
  return '${local.year} оны ${local.month} сарын ${local.day}';
}

/// [chatDayLabel] for a stored `created_at` value; empty when it is missing.
String chatDayLabelOf(String? iso, {DateTime? now}) {
  final at = iso == null ? null : DateTime.tryParse(iso);
  return at == null ? '' : chatDayLabel(at, now: now);
}
