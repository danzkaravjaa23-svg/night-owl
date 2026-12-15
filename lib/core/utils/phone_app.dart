import 'package:flutter/foundation.dart';

/// Whether this is the app on an iPhone or an Android phone. Only there the
/// `night_owl/...` channels have a native side (ios/Runner and
/// android/app/src/main/kotlin).
bool get isPhoneApp =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android);
