import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';

/// A GIF of GIPHY. Its terms want the phone itself to ask and to load, and no
/// copy to be kept: a message carries only the address of the GIF's own page.
typedef Gif = ({String id, int width, int height});

final _gif = RegExp(r'^GIF: https://giphy\.com/gifs/([A-Za-z0-9]{4,60})'
    r'#(\d{1,4})x(\d{1,4})$');

/// The message a GIF is sent as; a build that cannot show it shows a link.
String gifBody(Gif gif) =>
    'GIF: https://giphy.com/gifs/${gif.id}#${gif.width}x${gif.height}';

/// The GIF written by [gifBody], or null for any other text.
Gif? gifIn(String body) {
  final m = _gif.firstMatch(body.trim());
  if (m == null) return null;
  final width = int.parse(m[2]!), height = int.parse(m[3]!);
  return width == 0 || height == 0
      ? null
      : (id: m[1]!, width: width, height: height);
}

/// Its picture, [width] 100 or 200 pixels wide. [still] does not move.
String gifUrl(String id, {int width = 200, bool still = false}) =>
    'https://media.giphy.com/media/$id/${width}w${still ? '_s.gif' : '.webp'}';

/// The key the owner has put into app_release for this kind of phone, or for
/// any; null hides the search.
final gifKeyProvider = FutureProvider.autoDispose<String?>((ref) async {
  if (ref.watch(sessionUserIdProvider) == null) return null;
  final rows = await SupabaseService.client
      .from('app_release')
      .select('platform, giphy_key')
      .not('giphy_key', 'is', null);
  final own =
      defaultTargetPlatform == TargetPlatform.android ? 'android' : 'ios';
  final row =
      rows.where((r) => r['platform'] == own).firstOrNull ?? rows.firstOrNull;
  ref.keepAlive();
  return row?['giphy_key'] as String?;
});

/// GIFs for [words] exactly as typed, or what is popular now.
Future<List<Gif>> findGifs(String key, String words, {int offset = 0}) async {
  final asked = words.trim();
  final answer = await http
      .get(Uri.https('api.giphy.com',
          '/v1/gifs/${asked.isEmpty ? 'trending' : 'search'}', {
        'api_key': key,
        if (asked.isNotEmpty) 'q': asked,
        'limit': '30',
        'offset': '$offset',
        'rating': 'pg-13',
      }))
      .timeout(const Duration(seconds: 12));
  // Its text could hold the key.
  if (answer.statusCode != 200) throw const FormatException('giphy');
  return [
    for (final found in jsonDecode(answer.body)['data'] as List)
      if (gifIn(gifBody((
        id: '${found['id']}',
        width:
            int.tryParse('${found['images']?['fixed_width']?['width']}') ?? 0,
        height:
            int.tryParse('${found['images']?['fixed_width']?['height']}') ?? 0,
      )))
          case final gif?)
        gif
  ];
}
