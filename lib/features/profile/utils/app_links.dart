/// Хуваалцах/урилгын холбоосыг АЖИЛЛАЖ БУЙ origin-оос үүсгэх туслахууд.
/// Хуучин nightowl.ub (.ub гэдэг TLD байхгүй — үхмэл домэйн) холбоосын оронд
/// веб дээр Uri.base-ээс жинхэнэ deploy хаягийг (Netlify г.м.) авна.
library;

import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/tr.dart';

/// Одоогийн deploy origin (ж: https://nightowl-ub.netlify.app).
/// Веб биш орчинд (native апп, тест) fallback хаяг буцаана.
String appOrigin() {
  try {
    final o = Uri.base.origin;
    if (o.startsWith('http')) return o;
  } catch (_) {
    // Uri.base нь http(s) биш үед origin шидэлт хийдэг — fallback руу унана
  }
  return AppConstants.publicAppUrl;
}

/// Урилгын холбоос — апп-ын үндсэн хуудас руу ref кодтой оруулна
/// (router-т /join route нэмэгдтэл root хаяг ашиглана — заавал нээгдэнэ).
String inviteLink(String refCode) => Uri.parse('${appOrigin()}/').replace(queryParameters: {'ref': refCode}).toString();

/// Профайл хуваалцах холбоос — hash routing тул #/creator/:id хэлбэртэй
String profileLink(String userId) => '${appOrigin()}/#/creator/${Uri.encodeComponent(userId)}';

/// Пост, богино бичлэгийн холбоос (бичлэг ч гэсэн нийтийн /post/:id-ээр нээгдэнэ).
String postLink(String postId) => '${appOrigin()}/#/post/${Uri.encodeComponent(postId)}';

/// The message a post is sent to a chat with ("send to a chat" in the
/// share sheet): the chat shows the link, and tapping it opens the post.
/// Sent in Mongolian; the reader's phone translates it (shownBody).
String postChatMessage(String postId) => 'Пост хуваалцлаа: ${postLink(postId)}';

/// The same for a profile: tapping the link in the chat opens the profile.
String profileChatMessage(String userId) =>
    'Профайл хуваалцлаа: ${profileLink(userId)}';

/// Газрын хуудасны холбоос (ref нь osm:node:123 зэрэг тул кодлоно).
String placeLink(String venueRef) => '${appOrigin()}/#/place/${Uri.encodeComponent(venueRef)}';

String _handle(String? username) => (username ?? '').replaceAll('@', '').trim();

/// Хуваалцах цонхны гарчиг ба мессежийн эхний мөр.
String postShareTitle(String? username, {bool video = false}) {
  final name = _handle(username);
  final kind = video ? tr('бичлэг') : tr('пост');
  return name.isEmpty ? tr('Night Owl дээрх {0}', [kind]) : tr('@{0}-ийн {1} · Night Owl', [name, kind]);
}

String profileShareTitle(String? username) {
  final name = _handle(username);
  return name.isEmpty ? tr('Night Owl профайл') : '@$name · Night Owl';
}

String placeShareTitle(String? name) {
  final place = (name ?? '').trim();
  return place.isEmpty ? tr('Night Owl дээрх газар') : '$place · Night Owl';
}
