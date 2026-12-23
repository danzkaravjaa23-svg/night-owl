import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/rebuild_all.dart';
import 'tr.dart';

/// The language of the app ('mn' or 'en'), kept on this phone. Settings and
/// the sign-in page change it.
final languageProvider = StateNotifierProvider<LanguageNotifier, String>(
    (ref) => LanguageNotifier());

class LanguageNotifier extends StateNotifier<String> {
  LanguageNotifier() : super(appLanguage);

  static const _key = 'language';

  /// Reads the choice before the first page is drawn. The language of the
  /// phone is not asked: iPhones have no Mongolian, so most people here use
  /// theirs in another one.
  static Future<void> restore() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getString(_key);
      if (saved == 'en') appLanguage = 'en';
    } catch (_) {
      // Mongolian, then.
    }
  }

  Future<void> choose(String language) async {
    appLanguage = language;
    state = language;
    rebuildAll();
    await (await SharedPreferences.getInstance()).setString(_key, language);
  }
}
