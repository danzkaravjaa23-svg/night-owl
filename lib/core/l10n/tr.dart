import 'en.dart';

/// The language of the app, 'mn' or 'en'. Only [LanguageNotifier] changes it.
String appLanguage = 'mn';

/// [text] in the language of the app. The Mongolian words themselves are the
/// key of their English in en.dart, so the code reads as the app does.
/// test/translation_test.dart finds a text that is not wrapped or has no
/// English.
///
/// {0}, {1} … are filled with [args]. In the English, `{0:month}` writes a
/// month number as "Jan" and `one|many` takes the first form when {0} is 1.
/// What follows `##` tells two meanings of one text apart; it is never shown.
String tr(String text, [List<Object?> args = const []]) {
  final english = appLanguage == 'en' ? en[text] : null;
  var out = english ?? text;
  final note = out.indexOf('##');
  if (note >= 0) out = out.substring(0, note);
  if (args.isEmpty) return out;
  final forms = english == null ? const <String>[] : out.split('|');
  if (forms.length == 2) out = '${args.first}' == '1' ? forms[0] : forms[1];
  return out.replaceAllMapped(_slot, (slot) {
    final value = args[int.parse(slot[1]!)];
    return slot[2] == null ? '$value' : _months[(value as int) - 1];
  });
}

final _slot = RegExp(r'\{(\d)(:month)?\}');
const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];
