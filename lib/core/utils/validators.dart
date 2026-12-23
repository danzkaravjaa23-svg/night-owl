import '../l10n/tr.dart';

/// Form validator-ууд.
/// Auth/профайл формуудад нэгдсэн validation-д ашиглана.
abstract class Validators {
  static String? email(String? v) {
    if (v == null || v.isEmpty) return tr('Имэйл шаардлагатай');
    if (v.length > 254 || !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(v)) {
      return tr('Зөв имэйл хаяг оруулна уу');
    }
    return null;
  }

  static String? password(String? v) {
    if (v == null || v.isEmpty) return tr('Нууц үг шаардлагатай');
    if (v.length < 8) return tr('Хамгийн багадаа 8 тэмдэгт');
    return null;
  }

  static String? confirmPassword(String? v, String original) {
    if (v != original) return tr('Нууц үг таарахгүй байна');
    return null;
  }

  /// Optional physical-event admission price, stored as a PostgreSQL int.
  static String? admissionPrice(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return null;
    final amount = int.tryParse(text);
    if (!RegExp(r'^[0-9]+$').hasMatch(text) ||
        amount == null ||
        amount < 0 ||
        amount > 2147483647) {
      return tr('Орох үнийг 0 буюу эерэг бүхэл тоогоор оруулна уу');
    }
    return null;
  }

  static String? username(String? v) {
    v = v?.trim();
    if (v == null || v.isEmpty) return tr('Хэрэглэгчийн нэр шаардлагатай');
    if (v.length < 3) return tr('Хамгийн багадаа 3 тэмдэгт');
    if (v.length > 20) return tr('Хамгийн ихдээ 20 тэмдэгт');
    if (!RegExp(r'^[a-zA-Z0-9_.]+$').hasMatch(v)) {
      return tr('Зөвхөн латин үсэг, тоо, _ болон . зөвшөөрнө');
    }
    return null;
  }
}
