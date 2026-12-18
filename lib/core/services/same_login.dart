import 'package:supabase_flutter/supabase_flutter.dart';

/// Whether two sessions are one login: the same account holding the same
/// token.
///
/// Not "the same object". When the app is opened again, the auth library reads
/// the saved session twice and announces only the first copy, so the session
/// in its last event and the current session are two objects that hold the
/// same thing. A page that compared the objects took that for another login:
/// the first group chat opened after a launch stayed on its skeleton, and the
/// sheet for a new group said the account had changed, until the token was
/// next renewed.
bool isSameLogin(Session? a, Session? b) =>
    identical(a, b) ||
    (a != null &&
        b != null &&
        a.user.id == b.user.id &&
        a.accessToken == b.accessToken);
