import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/l10n/en.dart';
import 'package:night_owl_ub/core/l10n/tr.dart';

/// Mongolian that is not shown: sent to other phones, searched for, or compared
/// with what the server writes. It stays as it is in every language.
const _data = <String, Set<String>>{
  'lib/core/constants/stickers.dart': {'*'},
  'lib/core/widgets/empty_state.dart': {
    'EmptyState-д illustration эсвэл icon-ын аль нэгийг өгнө үү'
  },
  // The names of the languages stand in their own.
  'lib/core/widgets/language_button.dart': {'Монгол'},
  'lib/features/profile/screens/settings_screen.dart': {
    'Хэл · Language',
    'Монгол'
  },
  'lib/features/dm/services/chat_attachments.dart': {
    'Байршил',
    '🎤 Дуут мессеж · {0}'
  },
  'lib/features/dm/widgets/message_text.dart': {
    '🎤 Дуут мессеж · ',
    'Пост хуваалцлаа: ',
    'Профайл хуваалцлаа: ',
    '📍 Байршил\n'
  },
  'lib/features/live/screens/live_viewer_screen.dart': {
    'Live үзэж байхдаа мэдээлсэн ({0})'
  },
  'lib/features/live/widgets/live_comments.dart': {
    'Live-ийн сэтгэгдэл: “{0}”'
  },
  'lib/features/map/screens/map_screen.dart': {
    'karaoke|караок',
    'jazz|жазз|жааз|live music|хөгжим'
  },
  'lib/features/notifications/providers/notification_provider.dart': {
    'Хэн нэгэн',
    r'^идэвхтэй боллоо\. Танд ([\d,]+) өд нэмэгдлээ$',
    r'^таныг «(.*)» группт урьлаа$'
  },
};

/// Const tables: their texts go through tr() where they are shown.
const _tables = {
  'lib/core/constants/avatar_presets.dart',
  'lib/core/constants/story_music.dart',
  'lib/core/widgets/policy_links.dart',
  'lib/features/calls/services/call_video_filters.dart',
  'lib/features/discovery/screens/review_place_screen.dart',
  'lib/features/dm/services/chat_media.dart',
  'lib/features/map/data/featured_places.dart',
  'lib/features/notifications/providers/notification_provider.dart',
  'lib/features/profile/utils/app_links.dart',
  'lib/features/profile/widgets/block_report_sheet.dart',
  'lib/features/search/screens/search_screen.dart',
};

final _mongolian = RegExp('[А-Яа-яЁёӨөҮү]');

typedef _Text = ({String text, int line, bool wrapped});

/// The Mongolian texts of a Dart file. Neighbouring literals are one text, and
/// what is filled in stands as {0}, {1} …
List<_Text> _textsOf(String source) {
  final found = <_Text>[];
  final s = source.replaceAll('\r\n', '\n');
  int line(int at) => '\n'.allMatches(s.substring(0, at)).length + 1;

  /// Past spaces and comments.
  int skip(int i) {
    while (i < s.length) {
      if (s.startsWith('//', i)) {
        final end = s.indexOf('\n', i);
        i = end < 0 ? s.length : end;
      } else if (s.startsWith('/*', i)) {
        i = s.indexOf('*/', i) + 2;
      } else if (' \n\t'.contains(s[i])) {
        i++;
      } else {
        break;
      }
    }
    return i;
  }

  late int Function(int, String?) code;

  /// One literal at [i]; its text goes to [out]. Returns where it ends.
  int literal(int i, StringBuffer out, List<int> slots) {
    final raw = s[i] == 'r';
    if (raw) i++;
    final quote = s.startsWith(s[i] * 3, i) ? s[i] * 3 : s[i];
    i += quote.length;
    while (!s.startsWith(quote, i)) {
      if (!raw && s[i] == r'\') {
        final c = s[i + 1];
        out.write(const {'n': '\n', 't': '\t'}[c] ?? c);
        i += 2;
      } else if (!raw && s[i] == r'$') {
        out.write('{${slots.length}}');
        slots.add(i);
        if (s[i + 1] == '{') {
          i = code(i + 2, '}') + 1;
        } else {
          i++;
          while (RegExp('[A-Za-z0-9_]').hasMatch(s[i])) {
            i++;
          }
        }
      } else {
        out.write(s[i++]);
      }
    }
    return i + quote.length;
  }

  bool starts(int i) =>
      s[i] == "'" ||
      s[i] == '"' ||
      (s[i] == 'r' &&
          (s[i + 1] == "'" || s[i + 1] == '"') &&
          !RegExp('[A-Za-z0-9_]').hasMatch(s[i - 1]));

  /// Reads code until [end] closes it.
  code = (int i, String? end) {
    var before = '', depth = 0;
    while (true) {
      i = skip(i);
      if (i >= s.length) return i;
      if (end != null && depth == 0 && s[i] == end) return i;
      if (starts(i)) {
        final at = i, out = StringBuffer(), slots = <int>[];
        do {
          i = skip(literal(i, out, slots));
        } while (i < s.length && starts(i));
        final text = out.toString();
        if (text.length > 1 && _mongolian.hasMatch(text)) {
          found.add((
            text: text,
            line: line(at),
            wrapped: before.endsWith('tr('),
          ));
        }
        before = '';
        continue;
      }
      if (s[i] == '{') depth++;
      if (s[i] == '}') depth--;
      before += s[i];
      if (before.length > 8) before = before.substring(before.length - 8);
      i++;
    }
  };
  code(0, null);
  return found;
}

Set<String> _slots(String text) =>
    {for (final m in RegExp(r'\{(\d)').allMatches(text)) m[1]!};

void main() {
  tearDown(() => appLanguage = 'mn');

  final files = {
    for (final f in Directory('lib').listSync(recursive: true))
      if (f is File && f.path.endsWith('.dart'))
        f.path.replaceAll(r'\', '/'): f.readAsStringSync()
  }..removeWhere((path, _) => path.startsWith('lib/core/l10n/'));

  test('the reader of this test understands Dart', () {
    final texts = _textsOf(r"""
      // 'Тайлбар'
      final a = tr('Нэг '
          'хоёр'), b = 'Гурав $x ба ${y ? tr('Тийм') : "Үгүй"}';
      final c = tr('Мөр\nдараагийн', [r'сул \n']);
    """);
    expect([for (final t in texts) (t.text, t.line, t.wrapped)], [
      ('Нэг хоёр', 2, true),
      ('Тийм', 3, true),
      ('Үгүй', 3, false),
      ('Гурав {0} ба {1}', 3, false),
      ('Мөр\nдараагийн', 4, true),
      (r'сул \n', 4, false),
    ]);
  });

  test('every text of the app is wrapped in tr() and has its English', () {
    final wrong = <String>[], used = <String>{};
    files.forEach((path, source) {
      final data = _data[path] ?? const {};
      for (final (:text, :line, :wrapped) in _textsOf(source)) {
        used.add(text);
        if (!wrapped && (data.contains('*') || data.contains(text))) continue;
        if (!wrapped && !_tables.contains(path)) {
          wrong.add('$path:$line is not in tr(): $text');
        }
        if (!en.containsKey(text)) {
          wrong.add('$path:$line has no English in en.dart: $text');
        }
      }
    });
    // The opening hours that were looked up by hand are bundled as data.
    const reviews = 'assets/data/venue_operating_reviews.json';
    for (final m in RegExp('"([^"]*[А-Яа-яӨөҮү][^"]*)"')
        .allMatches(File(reviews).readAsStringSync())) {
      used.add(m[1]!);
      if (!en.containsKey(m[1])) {
        wrong.add('$reviews has no English in en.dart: ${m[1]}');
      }
    }
    expect(wrong, isEmpty,
        reason: 'Write tr(\'…\') around the Mongolian and add its English to '
            'lib/core/l10n/en.dart.');
    expect(
        [
          for (final text in en.keys)
            if (_mongolian.hasMatch(text) && !used.contains(text)) text
        ],
        isEmpty,
        reason: 'These stand in en.dart and nowhere in the app any more.');
  });

  test('the English is complete', () {
    en.forEach((mongolian, english) {
      for (final form in english.split('|')) {
        expect(_slots(form), _slots(mongolian), reason: mongolian);
      }
      expect(english.trim(), isNotEmpty, reason: mongolian);
      expect(_mongolian.hasMatch(english), isFalse, reason: english);
      expect(english.contains('##'), isFalse, reason: mongolian);
    });
  });

  test('the call notice of Android reads the same choice', () {
    expect(File('lib/core/l10n/language_provider.dart').readAsStringSync(),
        contains("_key = 'language'"));
    expect(
        File('android/app/src/main/kotlin/com/nightowl/ub/night_owl_ub/'
                'CallService.kt')
            .readAsStringSync(),
        contains('"flutter.language"'));
  });

  test('tr() fills in, counts and names months', () {
    expect(tr('{0} хүн', [1]), '1 хүн');
    expect(tr('Гарах##Sign out'), 'Гарах');
    appLanguage = 'en';
    expect(tr('Гарах'), 'Leave');
    expect(tr('Гарах##Sign out'), 'Sign out');
    expect(tr('{0} хүн', [1]), '1 person');
    expect(tr('{0} хүн', [12]), '12 people');
    expect(tr('{0}-р сарын {1}', [12, 23]), 'Dec 23');
    // What nobody has translated is shown as it is.
    expect(tr('Sugar Lounge'), 'Sugar Lounge');
  });
}
