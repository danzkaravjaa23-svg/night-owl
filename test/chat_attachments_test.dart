import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:night_owl_ub/features/dm/services/chat_attachments.dart';

void main() {
  test('a path says what was sent', () {
    expect(chatMediaKind('me/1.jpg'), ChatMediaKind.photo);
    expect(chatMediaKind('me/1.mp4'), ChatMediaKind.video);
    expect(chatMediaKind('me/1.m4a'), ChatMediaKind.voice);
    expect(chatMediaKind('me/1.PDF'), ChatMediaKind.file);
    expect(chatMediaKind('me/1'), ChatMediaKind.photo);
  });

  test('a voice message carries its length in its words', () {
    final body = voiceBody(const Duration(minutes: 1, seconds: 5));
    expect(body, '🎤 Дуут мессеж · 1:05');
    expect(voiceLengthIn(body), const Duration(seconds: 65));
    expect(voiceLengthIn('anything else'), isNull);
  });

  test('a file keeps its name but never lies about its kind', () {
    expect(fileNameIn(fileBody('гэрээ.pdf'), 'me/1.pdf'), 'гэрээ.pdf');
    expect(fileNameIn('📎 photo.jpg', 'me/1.zip'), 'photo.jpg.zip');
    expect(fileNameIn('📎 ../../etc/x.pdf', 'me/1.pdf'), '.._.._etc_x.pdf');
    expect(fileNameIn('📎 ', 'me/1.pdf'), 'file.pdf');
    final long = fileBody('${'a' * 400}.pdf');
    expect(long.length, lessThan(130));
    expect(long, endsWith('.pdf'));
  });

  test('a place is a link any phone opens, and is read back', () {
    const square = LatLng(47.91886, 106.91760);
    final body = locationBody(square);
    expect(body, contains('https://www.google.com/maps/search/?api=1&query='));
    expect(locationIn(body), square);
    expect(locationIn(locationBody(const LatLng(-33.5, -70.25))),
        const LatLng(-33.5, -70.25));
  });

  test('other words are never taken for a place', () {
    expect(locationIn('📍 Sugar Lounge'), isNull);
    expect(locationIn('https://www.google.com/maps'), isNull);
    expect(
        locationIn('📍 x\nhttps://www.google.com/maps/search/?api=1&query='
            '95.00000,10.00000'),
        isNull);
    expect(
        locationIn('📍 x\nhttps://evil.example/maps/search/?api=1&query='
            '47.00000,106.00000'),
        isNull);
  });
}
