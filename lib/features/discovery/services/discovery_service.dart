import 'dart:math' as math;
import 'package:latlong2/latlong.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../../core/l10n/tr.dart';

typedef JsonRow = Map<String, dynamic>;

class SocialRelationship {
  final bool following, requested, isPrivate, canView, blocked;
  final String dmState;

  /// Whether more can be written while a request still waits for an answer.
  /// Only servers since 2026-12-16 say so.
  final bool canMessage;
  const SocialRelationship(
      {this.following = false,
      this.requested = false,
      this.isPrivate = true,
      this.canView = false,
      this.blocked = false,
      this.dmState = 'blocked',
      this.canMessage = false});
  factory SocialRelationship.fromJson(JsonRow row) => SocialRelationship(
      following: row['following'] == true,
      requested: row['requested'] == true,
      isPrivate: row['private'] == true,
      canView: row['can_view'] == true,
      blocked: row['blocked'] == true,
      dmState: row['dm_state'] as String? ?? 'blocked',
      canMessage: row['can_message'] == true);
  bool get canSend =>
      dmState == 'new' ||
      dmState == 'accepted' ||
      (dmState == 'requested' && canMessage);
  @override
  bool operator ==(Object other) =>
      other is SocialRelationship &&
      other.following == following &&
      other.requested == requested &&
      other.isPrivate == isPrivate &&
      other.canView == canView &&
      other.blocked == blocked &&
      other.dmState == dmState &&
      other.canMessage == canMessage;
  @override
  int get hashCode => Object.hash(
      following, requested, isPrivate, canView, blocked, dmState, canMessage);
}

String discoveryError(Object error) {
  if (error is PostgrestException) {
    if (error.code == 'PGRST202' ||
        error.code == '42703' ||
        error.code == '42P01') {
      return tr('Шинэ боломжийн серверийн шинэчлэлт хийгдээгүй байна.');
    }
    if (error.code == '42501') {
      return tr('Энэ үйлдлийг хийх эрхгүй эсвэл нууцлалын тохиргоо хязгаарласан байна.');
    }
    if (error.code == '54000') {
      return tr('Олон хүсэлт илгээлээ. Түр хүлээгээд дахин оролдоорой.');
    }
    if (error.code == '22023' || error.code == '23514') {
      return tr('Мэдээллээ бүрэн, зөв бөглөөд дахин оролдоорой.');
    }
  }
  return tr('Холбогдож чадсангүй. Дахин оролдоорой.');
}

class DiscoveryService {
  static const _patience = Duration(seconds: 15);
  final SupabaseClient client;
  DiscoveryService({SupabaseClient? client})
      : client = client ?? SupabaseService.client;
  String? get me => client.auth.currentUser?.id;
  Future<SocialRelationship> relationship(String id) async =>
      SocialRelationship.fromJson(Map<String, dynamic>.from(await client.rpc(
          'get_relationship',
          params: {'p_target': id}).timeout(const Duration(seconds: 15))));
  Future<String> follow(String id, bool value) async => await client
      .rpc('set_follow', params: {'p_target': id, 'p_follow': value}) as String;
  Future<void> respondFollow(String id, bool accept) =>
      client.rpc('respond_follow_request',
          params: {'p_requester': id, 'p_accept': accept});
  Future<void> respondMessage(String id, bool accept) =>
      client.rpc('respond_message_request',
          params: {'p_requester': id, 'p_accept': accept});
  Future<void> send(String id, String body,
          {String? note, String? story, String? venue}) =>
      client.rpc('send_direct_message', params: {
        'p_receiver': id,
        'p_body': body,
        'p_note': note,
        'p_story': story,
        'p_venue': venue
      }).timeout(const Duration(seconds: 15));
  Future<List<JsonRow>> creators({String? interest, String query = ''}) async =>
      _rows(await client.rpc('discover_creators', params: {
        'p_interest': interest,
        'p_query': query,
        'p_limit': 20
      }).timeout(_patience));
  Future<JsonRow> privacy() async {
    if (me == null) throw StateError(tr('Нэвтэрнэ үү'));
    return await client
        .from('profiles')
        .select('is_private,dm_policy')
        .eq('id', me!)
        .single();
  }

  Future<void> setPrivacy(
      {required bool private, required String messages}) async {
    if (me == null) throw StateError(tr('Нэвтэрнэ үү'));
    await client
        .from('profiles')
        .update({'is_private': private, 'dm_policy': messages})
        .eq('id', me!)
        .select('id')
        .single();
  }

  Future<List<JsonRow>> requests() async {
    if (me == null) return [];
    return _rows(await client
        .from('follow_requests')
        .select(
            'requester_id,created_at,profiles!requester_id(id,username,avatar_url)')
        .eq('target_id', me!)
        .order('created_at'));
  }

  Future<List<JsonRow>> collections(String user) async => _rows(await client
      .from('place_collections')
      .select('*, collection_places(venue_ref,note,venue_catalog(*))')
      .eq('user_id', user)
      .order('created_at', ascending: false)
      .timeout(_patience));
  Future<String> createCollection(String title, {bool public = true}) async {
    if (me == null) throw StateError(tr('Нэвтэрнэ үү'));
    final row = await client
        .from('place_collections')
        .insert({'user_id': me, 'title': title.trim(), 'is_public': public})
        .select('id')
        .single();
    return row['id'] as String;
  }

  Future<void> addPlace(String collection, String venue,
          {String note = ''}) async =>
      client.from('collection_places').upsert(
          {'collection_id': collection, 'venue_ref': venue, 'note': note},
          onConflict: 'collection_id,venue_ref');
  Future<void> removePlace(String collection, String venue) async => client
      .from('collection_places')
      .delete()
      .eq('collection_id', collection)
      .eq('venue_ref', venue);
  Future<void> deleteCollection(String id) async =>
      client.from('place_collections').delete().eq('id', id);
  Future<void> collectionVisibility(String id, bool value) async => client
      .from('place_collections')
      .update({'is_public': value}).eq('id', id);

  /// A registered place comes with what only its owner's row holds.
  Future<JsonRow?> venue(String ref) => client
      .from('venue_catalog')
      .select('*, venues!venue_id(description, open_time, close_time)')
      .eq('ref', ref)
      .maybeSingle()
      .timeout(_patience);
  Future<List<JsonRow>> venuePosts(List<String> refs) async =>
      _rows(await client
          .from('posts')
          .select(
              'id,user_id,caption,media_url,media_type,profiles!user_id(username,avatar_url)')
          .inFilter('venue_ref', refs)
          .order('created_at', ascending: false)
          .limit(30)
          .timeout(_patience));
  Future<List<JsonRow>> catalog(
      {String query = '',
      bool reviewed = false,
      int offset = 0,
      int limit = 100}) async {
    if (offset < 0 || limit < 1 || limit > 100) {
      throw ArgumentError('Invalid catalog page');
    }
    var q = client.from('venue_catalog').select();
    if (query.trim().isNotEmpty) {
      q = q.ilike(
          'name', '%${query.trim().replaceAll(RegExp(r'[,()]'), ' ')}%');
    }
    if (reviewed) q = q.not('reviewed_at', 'is', null);
    return _rows(await q
        .order('name', ascending: true)
        .order('ref', ascending: true)
        .range(offset, offset + limit - 1)
        .timeout(_patience));
  }

  /// The twenty places nearest to a point, within a kilometre or so of it.
  /// Each row carries how far it is, in metres.
  Future<List<JsonRow>> near(double lat, double lng) async {
    const km = 1.2;
    final up = km / 111, across = km / (111 * math.cos(lat * math.pi / 180));
    final at = LatLng(lat, lng);
    const distance = Distance(calculator: Haversine());
    // The middle of the box stands in the address of the request, where a log
    // may keep it: only to about a hundred metres is it where the person is.
    double rounded(double degrees) => (degrees * 1000).roundToDouble() / 1000;
    final midLat = rounded(lat), midLng = rounded(lng);
    final rows = _rows(await client
        .from('venue_catalog')
        .select()
        .gte('lat', midLat - up)
        .lte('lat', midLat + up)
        .gte('lng', midLng - across)
        .lte('lng', midLng + across)
        .limit(1000));
    return ([
      for (final row in rows)
        {
          ...row,
          'metres': distance.distance(at,
              LatLng((row['lat'] as num).toDouble(), (row['lng'] as num).toDouble()))
        }
    ]..sort((a, b) =>
            (a['metres'] as double).compareTo(b['metres'] as double)))
        .take(20)
        .toList();
  }

  Future<Set<String>> savedVenues() async {
    if (me == null) return {};
    return (await client
            .from('venue_saves')
            .select('venue_ref')
            .eq('user_id', me!))
        .map((r) => r['venue_ref'] as String)
        .toSet();
  }

  Future<void> saveVenue(String ref, bool value) async {
    if (me == null) throw StateError(tr('Нэвтэрнэ үү'));
    if (value) {
      await client.from('venue_saves').upsert({'user_id': me, 'venue_ref': ref},
          onConflict: 'user_id,venue_ref', ignoreDuplicates: true);
    } else {
      await client
          .from('venue_saves')
          .delete()
          .eq('user_id', me!)
          .eq('venue_ref', ref);
    }
  }

  Future<void> importSavedVenues(String owner, Set<String> refs) =>
      client.rpc('import_venue_saves',
          params: {'p_owner': owner, 'p_refs': refs.toList()});

  Future<void> activity(String event, {String target = ''}) async {
    if (me == null ||
        client.auth.currentUser?.userMetadata?['discovery_analytics_consent'] !=
            true) {
      return;
    }
    try {
      await client.rpc('record_discovery_activity',
          params: {'p_event': event, 'p_target': target});
    } catch (_) {
      // Analytics must never prevent navigation or content use.
    }
  }

  Future<JsonRow> pilot() async =>
      Map<String, dynamic>.from(await client.rpc('get_pilot_overview'));
  Future<List<JsonRow>> pilotCandidates(String kind, String query) async =>
      _rows(await client.rpc('search_pilot_candidates',
          params: {'p_kind': kind, 'p_query': query}));
  Future<void> pilotEntry(String kind, String id, bool value) =>
      client.rpc('set_pilot_entry',
          params: {'p_kind': kind, 'p_id': id, 'p_enabled': value});
  Future<void> reviewVenue(String ref, JsonRow details) =>
      client.rpc('review_venue', params: {'p_ref': ref, 'p_details': details});
  static List<JsonRow> _rows(dynamic data) =>
      (data as List).map((r) => Map<String, dynamic>.from(r as Map)).toList();
}

final discoveryServiceProvider = Provider((ref) => DiscoveryService());
final socialVersionProvider = StateProvider<int>((ref) => 0);
final privacyProvider = FutureProvider<JsonRow>((ref) {
  ref.watch(sessionUserIdProvider);
  return ref.watch(discoveryServiceProvider).privacy();
});
final followRequestsProvider = FutureProvider<List<JsonRow>>((ref) {
  final me = ref.watch(sessionUserIdProvider);
  ref.watch(socialVersionProvider);
  return me == null
      ? Future.value([])
      : ref.watch(discoveryServiceProvider).requests();
});
