import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:night_owl_ub/features/calls/widgets/call_log_tile.dart';
import 'package:night_owl_ub/features/live/services/media_service.dart';

const _me = '10000000-0000-0000-0000-000000000001';
const _peer = '20000000-0000-0000-0000-000000000002';
final _at = DateTime.utc(2026, 12, 12, 6, 9, 10);

CallInfo _call(String status,
        {bool mine = true,
        bool video = false,
        Duration? talked,
        DateTime? createdAt}) =>
    CallInfo(
        id: '30000000-0000-0000-0000-000000000003',
        callerId: mine ? _me : _peer,
        calleeId: mine ? _peer : _me,
        kind: video ? 'video' : 'audio',
        status: status,
        createdAt: createdAt ?? _at,
        answeredAt: talked == null ? null : _at.add(const Duration(seconds: 5)),
        endedAt: talked == null
            ? null
            : _at.add(const Duration(seconds: 5) + talked));

void main() {
  final later = _at.add(const Duration(hours: 1));

  test('durations read like a clock', () {
    expect(callDuration(const Duration(seconds: 7)), '0:07');
    expect(callDuration(const Duration(minutes: 2, seconds: 31)), '2:31');
    expect(callDuration(const Duration(hours: 1, minutes: 2, seconds: 5)),
        '1:02:05');
  });

  test('a finished call shows how long it lasted', () {
    final text = describeCall(
        _call('ended', talked: const Duration(minutes: 2, seconds: 31)), _me,
        now: later);
    expect(text.title, 'Дуут дуудлага');
    expect(text.subtitle, '2:31');
    expect(text.missed, isFalse);
  });

  test('a call to me that I missed is red and offers a call back', () {
    for (final status in ['missed', 'cancelled']) {
      final text = describeCall(_call(status, mine: false, video: true), _me,
          now: later);
      expect(text.title, 'Аваагүй видео дуудлага', reason: status);
      expect(text.missed, isTrue);
    }
  });

  test('my own unanswered, cancelled and declined calls say so', () {
    expect(describeCall(_call('missed'), _me, now: later).subtitle,
        'Хариу өгөөгүй');
    expect(
        describeCall(_call('cancelled'), _me, now: later).subtitle, 'Цуцалсан');
    expect(describeCall(_call('declined'), _me, now: later).subtitle,
        'Татгалзсан');
    expect(
        describeCall(_call('declined', mine: false), _me, now: later).subtitle,
        'Та татгалзсан');
  });

  test('a ringing call that nobody closed reads as missed after a minute', () {
    final fresh = describeCall(_call('ringing', mine: false), _me,
        now: _at.add(const Duration(seconds: 20)));
    expect(fresh.subtitle, 'Дуудлага ирж байна…');
    final stale = describeCall(_call('ringing', mine: false), _me, now: later);
    expect(stale.missed, isTrue);
  });

  testWidgets('a call row sits on the caller side and calls back on tap',
      (tester) async {
    GoogleFonts.config.allowRuntimeFetching = false;
    var calledBack = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CallLogTile(
                call: _call('missed', mine: false),
                me: _me,
                time: '14:09',
                onCallBack: () => calledBack++))));
    expect(find.text('Аваагүй дуут дуудлага'), findsOneWidget);
    expect(find.text('Дарж буцааж залгах · 14:09'), findsOneWidget);
    final align = tester.widget<Align>(find
        .descendant(of: find.byType(CallLogTile), matching: find.byType(Align))
        .first);
    expect(align.alignment, Alignment.centerLeft);
    await tester.tap(find.text('Аваагүй дуут дуудлага'));
    expect(calledBack, 1);
  });
}
