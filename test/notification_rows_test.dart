import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/features/notifications/providers/notification_provider.dart';

Map<String, dynamic> _row(String id, String type, {bool read = false}) => {
      'id': id,
      'type': type,
      'actor_id': 'actor',
      'message': 'anna did something',
      'is_read': read,
      'created_at': '2026-12-11T03:00:00Z',
    };

void main() {
  test('a direct message is not a row of the bell', () {
    final rows = activityNotifications([
      _row('m1', 'message'),
      _row('l1', 'like'),
      _row('m2', 'message'),
      _row('f1', 'follow', read: true),
      _row('c1', 'comment'),
    ]);
    expect(rows.map((n) => n.id), ['l1', 'f1', 'c1']);
    // The badge counts what is left: two unread, not four.
    expect(rows.where((n) => !n.isRead).length, 2);
    expect(activityNotifications([_row('m', 'message')]), isEmpty);
  });

  test('the text does not repeat the name the row already prints', () {
    expect(notificationText('anna таны постыг лайкласан', username: 'anna'),
        'таны постыг лайкласан');
    // The stored name is used when the profile row is gone.
    expect(
        notificationText('Anna таныг дагаж эхэллээ',
            username: null, actorName: 'anna'),
        'таныг дагаж эхэллээ');
    // An announcement written as "name: text".
    expect(notificationText('owl: Шинэ хувилбар 13 гарлаа!', username: 'owl'),
        'Шинэ хувилбар 13 гарлаа!');
    expect(notificationText('Хэн нэгэн таны постод сэтгэгдэл бичлээ'),
        'таны постод сэтгэгдэл бичлээ');
  });

  test('a text without the name in front is left alone', () {
    expect(notificationText('liked your photo', username: 'anna'),
        'liked your photo');
    // The start of another word is not the name.
    expect(notificationText('Night Owl-ын шинэ хувилбар', username: 'Night'),
        'Owl-ын шинэ хувилбар',
        reason: 'a whole word followed by a space is the name');
    expect(notificationText('Nightly news', username: 'Night'), 'Nightly news');
    expect(notificationText('an', username: 'anna'), 'an');
    expect(notificationText('anna', username: 'anna'), '');
    expect(notificationText('', username: 'anna'), '');
  });
}
