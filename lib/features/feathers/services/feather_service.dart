import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../../core/l10n/tr.dart';

int _int(Object? value, [int fallback = 0]) =>
    value is num ? value.toInt() : fallback;
DateTime? _time(Object? value) =>
    value is String ? DateTime.tryParse(value)?.toLocal() : null;
List<Map<String, dynamic>> _rows(Object? value) => [
      for (final row in value is List ? value : const [])
        if (row is Map) row.cast<String, dynamic>()
    ];

/// 1000 → "1,000".
String featherCount(int count) => count
    .toString()
    .replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');

/// How many feathers for what, and the limits. Set on the server.
class FeatherRules {
  final int invite, visit, content;
  final int friendDays, friendWindow, claimDays, invitesPerMonth, holdDays;
  FeatherRules(Map<String, dynamic> row)
      : invite = _int(row['invite']),
        visit = _int(row['visit']),
        content = _int(row['content']),
        friendDays = _int(row['friend_days'], 3),
        friendWindow = _int(row['friend_window'], 30),
        claimDays = _int(row['claim_days'], 14),
        invitesPerMonth = _int(row['invites_per_month'], 10),
        holdDays = _int(row['hold_days'], 14);
}

/// A partner place. [staff]: I can show its code.
class FeatherPartner {
  final String ref, name;
  final bool staff;
  FeatherPartner(Map<String, dynamic> row)
      : ref = '${row['ref']}',
        name = row['name'] as String? ?? tr('Газар'),
        staff = row['staff'] == true;
}

/// Somebody who named me as their inviter. [done]: I got the feathers;
/// [missed]: they did not use the app enough in time.
class FeatherFriend {
  final String id, username;
  final String? avatarUrl;
  final bool done, missed;
  FeatherFriend(Map<String, dynamic> row)
      : id = '${row['id']}',
        username = (row['username'] as String? ?? '').replaceAll('@', ''),
        avatarUrl = row['avatar_url'] as String?,
        done = row['done'] == true,
        missed = row['missed'] == true;
}

enum FeatherKind { invite, visit, content }

FeatherKind _kind(Object? value) => switch (value) {
      'invite' => FeatherKind.invite,
      'visit' => FeatherKind.visit,
      _ => FeatherKind.content,
    };

/// One line of the book.
class FeatherEntry {
  final String id;
  final FeatherKind kind;
  final int amount;
  final DateTime? at, countsFrom;
  final bool voided;
  final String? venue, friend;
  FeatherEntry(Map<String, dynamic> row)
      : id = '${row['id']}',
        kind = _kind(row['kind']),
        amount = _int(row['amount']),
        at = _time(row['created_at']),
        countsFrom = _time(row['available_at']),
        voided = row['voided'] == true,
        venue = row['venue'] as String?,
        friend = row['friend'] as String?;

  bool get waiting => !voided && (countsFrom?.isAfter(DateTime.now()) ?? false);
}

/// Everything the "Өд" screen shows.
class Feathers {
  final bool enabled, visitedTonight, canNameInviter;
  final int total, waiting;
  final FeatherRules rules;
  final List<FeatherPartner> partners;
  final List<FeatherFriend> friends;
  final List<FeatherEntry> entries;
  Feathers(Map<String, dynamic> row)
      : enabled = row['enabled'] == true,
        visitedTonight = row['visited'] == true,
        canNameInviter = row['can_name_inviter'] == true,
        total = _int(row['total']),
        waiting = _int(row['waiting']),
        rules = FeatherRules((row['rules'] as Map? ?? {}).cast()),
        partners = [for (final r in _rows(row['partners'])) FeatherPartner(r)],
        friends = [for (final r in _rows(row['friends'])) FeatherFriend(r)],
        entries = [for (final r in _rows(row['entries'])) FeatherEntry(r)];

  FeatherPartner? partner(String ref) {
    for (final partner in partners) {
      if (partner.ref == ref) return partner;
    }
    return null;
  }
}

/// What came of naming who invited me. [unavailable]: no answer.
enum InviterAnswer {
  ok,
  already,
  late,
  notFound,
  self,
  newer,
  off,
  unavailable;

  String get message => switch (this) {
        ok => tr('Баярлалаа! Найз тань танаас болж өд авна.'),
        already => tr('Та урьсан хүнээ аль хэдийн бичсэн байна.'),
        late => tr('Урьсан хүнээ бичих хугацаа дууссан байна.'),
        notFound => tr('Ийм нэртэй хүн олдсонгүй. Нэрийг нь шалгана уу.'),
        self => tr('Өөрийнхөө нэрийг биш, урьсан хүнийхээ нэрийг бичээрэй.'),
        newer => tr('Энэ хүн танаас хойш бүртгүүлсэн байна.'),
        off => tr('Өд түр зогссон байна.'),
        unavailable => tr('Холбогдож чадсангүй. Дахин оролдоно уу.'),
      };
}

/// What came of entering the code at a place.
class FeatherVisit {
  final String status;
  final int amount, content;
  final String? venue;
  FeatherVisit(Map<String, dynamic> row)
      : status = '${row['status']}',
        amount = _int(row['amount']),
        content = _int(row['content']),
        venue = row['venue'] as String?;

  bool get ok => status == 'ok';

  /// Why there are no feathers.
  String get message => switch (status) {
        'wrong' =>
          tr('Код буруу эсвэл хугацаа нь дууссан байна. Ажилтнаас шинэ кодыг нь аваарай.'),
        'slow' => tr('Хэт олон удаа оролдлоо. Нэг цагийн дараа дахин оролдоорой.'),
        'already' => tr('Та өнөө шөнийн өдөө аль хэдийн авсан байна.'),
        'staff' => tr('Ажилтан өөрийн газраас өд авахгүй.'),
        'full' => tr('Энэ сарын өд дууссан байна. Дараа сард дахин нээгдэнэ.'),
        'off' => tr('Өд түр зогссон байна.'),
        _ => tr('Холбогдож чадсангүй. Дахин оролдоно уу.'),
      };
}

/// The code on the staff's phone and how long it stays. [until]: when the
/// shift of somebody who signed in ends; null for staff made by an admin.
typedef FeatherCode = ({String name, String code, int seconds, DateTime? until});

/// I am no staff of the place, or my shift is over.
class FeatherShiftOver implements Exception {
  const FeatherShiftOver();
}

/// What came of the name and password of a place; [ref] is that place.
class StaffSignIn {
  final String status;
  final String? ref;
  StaffSignIn(Map<String, dynamic> row)
      : status = '${row['status']}',
        ref = row['status'] == 'ok' ? row['ref'] as String? : null;

  /// Why nobody is signed in.
  String get message => switch (status) {
        'wrong' => tr('Нэвтрэх нэр эсвэл нууц үг буруу байна.'),
        'slow' => tr('Хэт олон удаа оролдлоо. Нэг цагийн дараа дахин оролдоорой.'),
        _ => tr('Холбогдож чадсангүй. Дахин оролдоно уу.'),
      };
}

/// One partner place on the admin screen.
class AdminFeatherVenue {
  final String ref, name;
  final bool active;
  final int tonight, month;
  final List<({String id, String username})> staff;

  /// The name its staff sign in with, and how many phones are signed in.
  final String? login;
  final int onShift;
  AdminFeatherVenue(Map<String, dynamic> row)
      : ref = '${row['ref']}',
        name = row['name'] as String? ?? tr('Газар'),
        active = row['active'] == true,
        tonight = _int(row['tonight']),
        month = _int(row['month']),
        login = row['login'] as String?,
        onShift = _int(row['on_shift']),
        staff = [
          for (final r in _rows(row['staff']))
            (id: '${r['id']}', username: r['username'] as String? ?? '')
        ];
}

class AdminFeatherEntry {
  final FeatherEntry entry;
  final String username;
  AdminFeatherEntry(Map<String, dynamic> row)
      : entry = FeatherEntry(row),
        username = row['username'] as String? ?? '';
}

class AdminFeathers {
  final bool enabled;
  final int monthGiven, monthBudget, people;
  final List<AdminFeatherVenue> venues;
  final List<AdminFeatherEntry> entries;
  AdminFeathers(Map<String, dynamic> row)
      : enabled = row['enabled'] == true,
        monthGiven = _int(row['month_given']),
        monthBudget = _int(row['month_budget']),
        people = _int(row['people']),
        venues = [for (final r in _rows(row['venues'])) AdminFeatherVenue(r)],
        entries = [for (final r in _rows(row['entries'])) AdminFeatherEntry(r)];
}

/// "Өд" (feathers), the points of Night Owl. The server decides every
/// feather (supabase/migrations/202612180001_feathers.sql); this only asks.
class FeatherService {
  static const _patience = Duration(seconds: 12);

  Future<Object?> _ask(String fn, [Map<String, dynamic>? params]) =>
      SupabaseService.client
          .rpc<Object?>(fn, params: params)
          .timeout(_patience);

  /// Null on a server without feathers.
  Future<Feathers?> mine() async {
    try {
      final row = await _ask('my_feathers');
      return row is Map ? Feathers(row.cast()) : null;
    } on PostgrestException catch (error) {
      if (error.code == 'PGRST202') return null;
      rethrow;
    }
  }

  Future<InviterAnswer> nameInviter(String username) async {
    try {
      return switch (
          await _ask('name_my_inviter', {'p_username': username.trim()})) {
        'ok' => InviterAnswer.ok,
        'already' => InviterAnswer.already,
        'late' => InviterAnswer.late,
        'not_found' => InviterAnswer.notFound,
        'self' => InviterAnswer.self,
        'newer' => InviterAnswer.newer,
        'off' => InviterAnswer.off,
        _ => InviterAnswer.unavailable,
      };
    } catch (_) {
      return InviterAnswer.unavailable;
    }
  }

  Future<FeatherVisit> enterCode(String code) async {
    try {
      final row = await _ask('enter_feather_code', {'p_code': code});
      return FeatherVisit(row is Map ? row.cast() : const {});
    } catch (_) {
      return FeatherVisit(const {});
    }
  }

  Future<FeatherCode> venueCode(String ref) async {
    try {
      final row =
          (await _ask('feather_venue_code', {'p_ref': ref}) as Map).cast();
      return (
        name: row['name'] as String? ?? tr('Газар'),
        code: row['code'] as String,
        seconds: _int(row['seconds'], 1),
        until: _time(row['until']),
      );
    } on PostgrestException catch (error) {
      if (error.code == '42501') throw const FeatherShiftOver();
      rethrow;
    }
  }

  Future<StaffSignIn> staffSignIn(String name, String password) async {
    try {
      final row = await _ask('feather_staff_sign_in',
          {'p_name': name.trim(), 'p_password': password});
      return StaffSignIn(row is Map ? row.cast() : const {});
    } catch (_) {
      return StaffSignIn(const {});
    }
  }

  Future<void> staffSignOut(String ref) =>
      _ask('feather_staff_sign_out', {'p_ref': ref});

  // Who already said "opened today", and for which night.
  static String? _said;

  /// Tells the server once a day that the app was opened. It keeps the day
  /// only while somebody who invited me waits for it.
  Future<void> seenToday() async {
    final me = SupabaseService.currentUser?.id;
    if (me == null) return;
    final today = '$me ${featherNight(DateTime.now())}';
    if (_said == today) return;
    _said = today;
    try {
      await _ask('feathers_seen');
    } on PostgrestException {
      // The server answered: nothing to repeat today.
    } catch (_) {
      if (_said == today) _said = null; // no network; the next beat asks again
    }
  }

  // ── Admins; the server checks the role on every call ──
  Future<AdminFeathers> admin() async =>
      AdminFeathers((await _ask('admin_feathers') as Map).cast());
  Future<void> takeBack(String entry, String reason) => _ask(
      'admin_void_feathers', {'p_entry': entry, 'p_reason': reason.trim()});
  Future<void> setVenue(String ref, bool active) =>
      _ask('admin_set_feather_venue', {'p_ref': ref, 'p_active': active});
  Future<void> setStaff(String ref, String user, bool on) => _ask(
      'admin_set_feather_staff', {'p_ref': ref, 'p_user': user, 'p_on': on});

  /// A login for the staff of a place, or a new password for the one it has.
  /// The password is in this answer and nowhere else.
  Future<({String name, String password})> makeLogin(
      String ref, String name) async {
    final row = (await _ask(
            'admin_make_feather_login', {'p_ref': ref, 'p_name': name.trim()})
        as Map);
    return (name: row['name'] as String, password: row['password'] as String);
  }

  Future<void> dropLogin(String ref) =>
      _ask('admin_drop_feather_login', {'p_ref': ref});
  Future<void> setEnabled(bool enabled) =>
      _ask('admin_set_feathers_enabled', {'p_enabled': enabled});
}

/// The night [time] belongs to in Ulaanbaatar (UTC+8); it ends at six in the
/// morning. The same rule as feather_night() on the server.
String featherNight(DateTime time) =>
    time.toUtc().add(const Duration(hours: 2)).toIso8601String().split('T')[0];

final featherServiceProvider = Provider((_) => FeatherService());

/// My feathers; null when signed out or on a server without them.
final feathersProvider = FutureProvider.autoDispose<Feathers?>((ref) async {
  if (ref.watch(sessionUserIdProvider) == null) return null;
  return ref.watch(featherServiceProvider).mine();
});
