import 'package:supabase_flutter/supabase_flutter.dart';

/// True when [session] is the same login as the one a draft captured: same
/// account and same access token (Session objects are replaced without a new
/// login, e.g. by recoverSession on a cold start).
bool sameLogin(Session? session,
        {required String? owner, required String? token}) =>
    session != null &&
    owner != null &&
    token != null &&
    session.user.id == owner &&
    session.accessToken == token;
