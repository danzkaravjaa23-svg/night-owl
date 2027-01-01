import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import '../../../core/utils/validators.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart'
    show socialVersionProvider;
import '../../post/services/content_publication.dart';
import '../../../core/l10n/tr.dart';

class EventItem {
  final String id;
  final String moderationStatus;
  final String? organizerId;
  final String title;
  final String? description;
  final String? coverUrl;
  final DateTime startsAt;
  final int price;
  final String? venueName;
  final String? organizerName;
  final int attendeeCount; // бодит RSVP тоо (events.attendee_count)
  const EventItem({
    required this.id,
    this.moderationStatus = 'approved',
    this.organizerId,
    required this.title,
    this.description,
    this.coverUrl,
    required this.startsAt,
    this.price = 0,
    this.venueName,
    this.organizerName,
    this.attendeeCount = 0,
  });
}

final eventServiceProvider = Provider<EventService>((ref) => EventService());

/// The clock on the wall in Ulaanbaatar (UTC+8, no summer time) at a moment,
/// whatever zone the phone is set to. Only its digits count.
DateTime eventClock(DateTime at) => at.toUtc().add(const Duration(hours: 8));

/// The moment at which that clock shows [year], [month] …
DateTime eventMoment(int year, int month, int day, int hour, int minute) =>
    DateTime.utc(year, month, day, hour, minute)
        .subtract(const Duration(hours: 8));

/// Explicit UTC avoids interpreting the device's wall clock as backend UTC.
String upcomingSince(DateTime now) =>
    now.subtract(const Duration(hours: 3)).toUtc().toIso8601String();

final upcomingEventsProvider = FutureProvider<List<EventItem>>((ref) {
  ref.watch(sessionUserIdProvider);
  ref.watch(socialVersionProvider); // a blocked person's events go at once
  return ref.watch(eventServiceProvider).loadUpcoming();
});

typedef EventRsvp = ({int going, int interested, String? mine});

final eventRsvpProvider =
    FutureProvider.autoDispose.family<EventRsvp, String>((ref, eventId) {
  final owner = ref.watch(sessionUserIdProvider);
  final service = ref.watch(eventServiceProvider);
  final session = owner == null ? null : service.captureSession();
  if (session != null) ref.onDispose(session.close);
  return service.loadRsvp(eventId, session: session);
});

/// The id of the place an event is at. Asked for when its window opens: the
/// team's selection (get_featured_events) comes without it.
final eventVenueProvider = FutureProvider.autoDispose.family<String?, String>(
    (ref, eventId) => ref.watch(eventServiceProvider).venueOf(eventId));

/// Validated, immutable form snapshot. Retrying keeps the original ID/payload.
Map<String, dynamic> eventDraft({
  required String id,
  required String ownerId,
  required String title,
  required String description,
  required String? venueId,
  required DateTime? startsAt,
  required String price,
  required DateTime now,
}) {
  if (title.trim().isEmpty || title.trim().length > 120) {
    throw PublicationFailure(
        tr('Эвентийн нэрийг 1–120 тэмдэгтээр оруулна уу'));
  }
  if (description.trim().length > 5000) {
    throw PublicationFailure(tr('Тайлбар 5000 тэмдэгтээс хэтрэхгүй байна'));
  }
  if (venueId == null || venueId.isEmpty) {
    throw PublicationFailure(tr('Эвент зохиох өөрийн газраа сонгоно уу'));
  }
  if (startsAt == null || !startsAt.isAfter(now)) {
    throw PublicationFailure(
        tr('Эвент эхлэх огноо, цаг ирээдүйд байх ёстой'));
  }
  final priceError = Validators.admissionPrice(price);
  if (priceError != null) throw PublicationFailure(priceError);
  return Map.unmodifiable({
    'id': id,
    'organizer_id': ownerId,
    'venue_id': venueId,
    'title': title.trim(),
    'description': description.trim().isEmpty ? null : description.trim(),
    'starts_at': startsAt.toUtc().toIso8601String(),
    'price': int.tryParse(price.trim()) ?? 0,
  });
}

class EventService extends ContentPublicationService {
  static const _patience = Duration(seconds: 15);
  final http.Client? _eventHttp;
  EventService({super.client, super.httpClient, super.requestTimeout})
      : _eventHttp = httpClient;

  Stream<void> get sessionChanges => client.auth.onAuthStateChange.map((_) {});

  Map<String, String> _eventHeaders(PublicationSession? session) {
    final headers = Map<String, String>.from(client.auth.headers)
      ..removeWhere((key, _) =>
          key.toLowerCase() == 'authorization' ||
          key.toLowerCase() == 'content-type');
    final key = headers.entries
        .where((e) => e.key.toLowerCase() == 'apikey')
        .first
        .value;
    return headers
      ..addAll({
        'Authorization': 'Bearer ${session?.token ?? key}',
        'Content-Type': 'application/json',
      });
  }

  void _checkReader(PublicationSession? session) {
    if (session != null) {
      session.check();
    } else if (client.auth.currentUser != null) {
      throw PublicationFailure(
          tr('Нэвтрэх хаяг өөрчлөгдлөө. Дахин ачаална уу.'));
    }
  }

  Future<List<EventItem>> loadUpcoming() async {
    final now = upcomingSince(DateTime.now());
    final data = await client
        .from('events')
        .select(
            'id, title, description, cover_url, starts_at, price, venue_id, organizer_id, attendee_count, moderation_status')
        .gte('starts_at', now)
        .order('starts_at', ascending: true)
        .limit(30)
        .timeout(_patience);
    final rows = (data as List).cast<Map<String, dynamic>>();
    if (rows.isEmpty) return [];

    final venueIds =
        rows.map((r) => r['venue_id']).whereType<String>().toSet().toList();
    final orgIds =
        rows.map((r) => r['organizer_id']).whereType<String>().toSet().toList();

    Map<String, String> vmap = {};
    Map<String, String> omap = {};
    if (venueIds.isNotEmpty) {
      final vs = await client
          .from('venues')
          .select('id, name')
          .inFilter('id', venueIds)
          .timeout(_patience);
      vmap = {
        for (final v in (vs as List).cast<Map<String, dynamic>>())
          v['id'] as String: v['name'] as String
      };
    }
    if (orgIds.isNotEmpty) {
      final os = await client
          .from('profiles')
          .select('id, username')
          .inFilter('id', orgIds)
          .timeout(_patience);
      omap = {
        for (final o in (os as List).cast<Map<String, dynamic>>())
          o['id'] as String: o['username'] as String? ?? ''
      };
    }

    return rows
        .map((r) => EventItem(
              id: r['id'] as String,
              moderationStatus: r['moderation_status'] as String? ?? 'approved',
              organizerId: r['organizer_id'] as String?,
              title: r['title'] as String? ?? 'Event',
              description: r['description'] as String?,
              coverUrl: r['cover_url'] as String?,
              startsAt: DateTime.parse(r['starts_at'] as String),
              price: (r['price'] as num?)?.toInt() ?? 0,
              venueName: r['venue_id'] != null ? vmap[r['venue_id']] : null,
              organizerName:
                  r['organizer_id'] != null ? omap[r['organizer_id']] : null,
              attendeeCount: (r['attendee_count'] as num?)?.toInt() ?? 0,
            ))
        .toList();
  }

  Future<String?> venueOf(String eventId) async {
    final row = await client
        .from('events')
        .select('venue_id')
        .eq('id', eventId)
        .maybeSingle()
        .timeout(_patience);
    return row?['venue_id'] as String?;
  }

  Future<List<Map<String, dynamic>>> ownedVenues(
      PublicationSession session, String query) async {
    session.check();
    final connection = _eventHttp ?? http.Client();
    try {
      final response = await connection
          .get(
            Uri.parse('${client.rest.url}/venues').replace(queryParameters: {
              'select': 'id,name,district',
              'owner_id': 'eq.${session.ownerId}',
              if (query.trim().isNotEmpty) 'name': 'ilike.*${query.trim()}*',
              'order': 'name.asc',
              'limit': '30',
            }),
            headers: _eventHeaders(session),
          )
          .timeout(requestTimeout);
      session.check();
      if (response.statusCode != 200) throw const FormatException();
      return (jsonDecode(response.body) as List).cast<Map<String, dynamic>>();
    } on PublicationFailure {
      rethrow;
    } catch (_) {
      session.check();
      throw PublicationFailure(
          tr('Газруудыг ачаалж чадсангүй. Дахин оролдоно уу.'));
    } finally {
      if (_eventHttp == null) connection.close();
    }
  }

  /// The saved event's moderation_status ('approved' = public now,
  /// 'pending' = waiting for a moderator), or null when it cannot be read.
  Future<String?> publishedStatus(String eventId) async {
    try {
      final row = await client
          .from('events')
          .select('moderation_status')
          .eq('id', eventId)
          .maybeSingle()
          .timeout(const Duration(seconds: 6));
      return row?['moderation_status'] as String?;
    } catch (_) {
      return null;
    }
  }

  Future<void> publishEvent(
      PublicationSession session, Map<String, dynamic> row) async {
    session.check();
    if (row['organizer_id'] != session.ownerId || row['id'] is! String) {
      throw PublicationFailure(tr('Нийтлэх мэдээлэл буруу байна.'));
    }
    final connection = _eventHttp ?? http.Client();
    try {
      final endpoint = Uri.parse('${client.rest.url}/events');
      final response = await connection
          .post(
            endpoint,
            headers: _eventHeaders(session)..['Prefer'] = 'return=minimal',
            body: jsonEncode(row),
          )
          .timeout(requestTimeout);
      session.check();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final error = jsonDecode(response.body);
        if (response.statusCode != 409 ||
            error is! Map ||
            error['code'] != '23505') {
          throw const FormatException();
        }
        final lookup = await connection
            .get(
                endpoint.replace(queryParameters: {
                  'select': row.keys.join(','),
                  'id': 'eq.${row['id']}',
                  'organizer_id': 'eq.${session.ownerId}',
                }),
                headers: _eventHeaders(session))
            .timeout(requestTimeout);
        session.check();
        if (lookup.statusCode != 200) throw const FormatException();
        final rows = jsonDecode(lookup.body);
        final existing = rows is List && rows.length == 1 ? rows.single : null;
        if (existing is! Map ||
            !row.entries.every((entry) {
              if (entry.key == 'starts_at') {
                return DateTime.tryParse('${existing[entry.key]}')
                        ?.isAtSameMomentAs(
                            DateTime.parse(entry.value as String)) ==
                    true;
              }
              return existing[entry.key] == entry.value;
            })) {
          throw const FormatException();
        }
      }
      session.check();
    } on PublicationFailure {
      rethrow;
    } catch (_) {
      session.check();
      throw PublicationFailure(
          tr('Нийтэлсэн эсэхийг баталж чадсангүй. Нийтлэгдсэн байж болно. '
          'Дахин шалгахад ижил эвентийн төлөвийг баталгаажуулна.'));
    } finally {
      if (_eventHttp == null) connection.close();
    }
  }

  Future<EventRsvp> loadRsvp(String eventId,
      {PublicationSession? session}) async {
    _checkReader(session);
    final connection = _eventHttp ?? http.Client();
    final endpoint = Uri.parse('${client.rest.url}/event_rsvps');
    try {
      Future<int> count(String status) async {
        final response = await connection
            .head(
                endpoint.replace(queryParameters: {
                  'event_id': 'eq.$eventId',
                  'status': 'eq.$status',
                }),
                headers: _eventHeaders(session)..['Prefer'] = 'count=exact')
            .timeout(requestTimeout);
        _checkReader(session);
        final value = int.tryParse(
            response.headers['content-range']?.split('/').last ?? '');
        if (response.statusCode < 200 ||
            response.statusCode >= 300 ||
            value == null ||
            value < 0) {
          throw const FormatException();
        }
        return value;
      }

      final going = await count('going');
      final interested = await count('interested');
      String? mine;
      if (session != null) {
        session.check();
        final response = await connection
            .get(
                endpoint.replace(queryParameters: {
                  'select': 'status',
                  'event_id': 'eq.$eventId',
                  'user_id': 'eq.${session.ownerId}',
                  'limit': '2',
                }),
                headers: _eventHeaders(session))
            .timeout(requestTimeout);
        session.check();
        if (response.statusCode != 200) throw const FormatException();
        final rows = jsonDecode(response.body);
        if (rows is! List || rows.length > 1) throw const FormatException();
        if (rows.isNotEmpty) {
          mine = rows.single['status'] as String?;
          if (!const {'going', 'interested'}.contains(mine)) {
            throw const FormatException();
          }
        }
      }
      _checkReader(session);
      return (going: going, interested: interested, mine: mine);
    } on PublicationFailure {
      rethrow;
    } catch (_) {
      _checkReader(session);
      throw PublicationFailure(
          tr('Оролцооны мэдээллийг ачаалж чадсангүй. Дахин оролдоно уу.'));
    } finally {
      if (_eventHttp == null) connection.close();
    }
  }

  Future<void> setRsvp(
      PublicationSession session, String eventId, String? status) async {
    session.check();
    if (status != null && !const {'going', 'interested'}.contains(status)) {
      throw PublicationFailure(tr('Оролцооны төлөв буруу байна.'));
    }
    final connection = _eventHttp ?? http.Client();
    try {
      final endpoint = Uri.parse('${client.rest.url}/event_rsvps');
      final response = status == null
          ? await connection
              .delete(
                  endpoint.replace(queryParameters: {
                    'event_id': 'eq.$eventId',
                    'user_id': 'eq.${session.ownerId}',
                  }),
                  headers: _eventHeaders(session))
              .timeout(requestTimeout)
          : await connection
              .post(
                endpoint.replace(queryParameters: {
                  'on_conflict': 'event_id,user_id',
                }),
                headers: _eventHeaders(session)
                  ..['Prefer'] = 'resolution=merge-duplicates,return=minimal',
                body: jsonEncode({
                  'event_id': eventId,
                  'user_id': session.ownerId,
                  'status': status
                }),
              )
              .timeout(requestTimeout);
      session.check();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw const FormatException();
      }
    } on PublicationFailure {
      rethrow;
    } catch (_) {
      session.check();
      throw PublicationFailure(
          tr('Оролцооны өөрчлөлтийг баталж чадсангүй. Төлөвийг дахин ачаалж шалгана уу.'));
    } finally {
      if (_eventHttp == null) connection.close();
    }
  }
}
