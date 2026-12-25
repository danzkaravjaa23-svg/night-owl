import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_dates.dart';

void main() {
  // Friday 11 December 2026, late evening.
  final now = DateTime(2026, 12, 11, 23, 30);

  test('today and yesterday are named', () {
    expect(chatDayLabel(DateTime(2026, 12, 11, 0, 5), now: now), 'Өнөөдөр');
    expect(chatDayLabel(DateTime(2026, 12, 10, 23, 59), now: now), 'Өчигдөр');
  });

  test('the past week shows the weekday', () {
    expect(chatDayLabel(DateTime(2026, 12, 9, 12), now: now), 'Лхагва гараг');
    expect(chatDayLabel(DateTime(2026, 12, 5, 8), now: now), 'Бямба гараг');
  });

  test('older than a week shows the date, of another year with the year', () {
    expect(chatDayLabel(DateTime(2026, 12, 4, 20), now: now),
        '12-р сарын 4');
    expect(
        chatDayLabel(DateTime(2025, 3, 9, 1), now: now), '2025 оны 3 сарын 9');
  });

  test('a stored timestamp is read in local time; a missing one is empty', () {
    final stored = DateTime(2026, 11, 30, 18, 28).toUtc().toIso8601String();
    expect(chatDayLabelOf(stored, now: now), '11-р сарын 30');
    expect(chatDayLabelOf(null, now: now), '');
    expect(chatDayLabelOf('not a date', now: now), '');
  });
}
