import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:http/retry.dart';

import '../../../core/widgets/app_motion.dart';

/// One HTTP client and one tile provider for every map. The library's default
/// makes a new provider on every rebuild and aborts the request of a tile it
/// drops; an aborted request resolves to a transparent picture, and a tile
/// that is wanted again in that moment then stays blank (seen at the zoom the
/// map opens on). Requests here always finish, so a tile is either its picture
/// or a reported error.
final mapTiles = NetworkTileProvider(
    httpClient: tileClient(http.Client()), abortObsoleteRequests: false);

/// Asks again for a tile whose connection broke.
@visibleForTesting
http.Client tileClient(http.Client inner) =>
    RetryClient(_WholeTiles(inner), whenError: (_, __) => true);

/// Hands a tile on when all of it is there. A connection that breaks says that
/// it was "closed", also in the middle of a picture, and flutter_map takes the
/// word for a tile nobody wants any more: the square stayed empty, and nobody
/// was told.
class _WholeTiles extends http.BaseClient {
  final http.Client _inner;
  _WholeTiles(this._inner);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    try {
      final tile = await http.Response.fromStream(await _inner.send(request));
      return http.StreamedResponse(
          Stream.value(tile.bodyBytes), tile.statusCode,
          contentLength: tile.bodyBytes.length,
          request: request,
          headers: tile.headers);
    } on http.ClientException {
      throw http.ClientException('The tile did not arrive', request.url);
    }
  }
}

/// North stays up. Where the phone has its animations off the map does not
/// glide on after a flick either: it would leap by a whole screen at once.
int mapGestures(BuildContext context) {
  const all = InteractiveFlag.all & ~InteractiveFlag.rotate;
  return AppMotion.reduced(context)
      ? all & ~InteractiveFlag.flingAnimation
      : all;
}
