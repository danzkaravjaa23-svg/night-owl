import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef PhoneContact = ({String name, String phone});

/// The phone's contacts, to invite a friend by message. None of them is sent to
/// the server or kept. An iPhone lists them in the app
/// (ios/Runner/AppDelegate.swift, NightOwlContacts); on Android one is chosen in
/// the phone's own list, which needs no permission (ContactsChannel.kt).
abstract final class PhoneContacts {
  static const channel = MethodChannel('night_owl/contacts');

  static bool get listed =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static bool get available =>
      listed || (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  /// Android: a friend is chosen and the phone's messages open with [words]
  /// written to them. Null when nobody was chosen.
  static Future<bool?> invite(String words) =>
      channel.invokeMethod<bool>('invite', {'text': words});

  /// iPhone: null when the person did not allow it.
  static Future<List<PhoneContact>?> all() async {
    try {
      final rows = await channel.invokeListMethod<Map>('list') ?? const [];
      return [
        for (final row in rows)
          (name: '${row['name'] ?? ''}'.trim(), phone: '${row['phone']}')
      ];
    } on PlatformException catch (error) {
      if (error.code == 'denied') return null;
      rethrow;
    }
  }

  /// Opens the phone's messages with [words] written to [phone]; the person
  /// sends it there.
  static Uri message(String phone, String words) => Uri.parse(
      'sms:${phone.replaceAll(RegExp(r'[^0-9+]'), '')}&body=${Uri.encodeComponent(words)}');
}
