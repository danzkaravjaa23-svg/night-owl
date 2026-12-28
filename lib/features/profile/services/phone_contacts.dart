import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef PhoneContact = ({String name, String phone});

/// The phone's contacts (ios/Runner/AppDelegate.swift, NightOwlContacts), to
/// invite a friend by message. They are only shown: none of them is sent to
/// the server or kept.
abstract final class PhoneContacts {
  static const channel = MethodChannel('night_owl/contacts');

  /// shortcut: iPhone only; Android once MainActivity.kt answers the channel
  /// and its manifest asks for READ_CONTACTS.
  static bool get available =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// Null when the person did not allow it.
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
