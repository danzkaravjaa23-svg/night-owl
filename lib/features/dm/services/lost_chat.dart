import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart' show XFile;

import '../../../core/services/screen_cache.dart';
import '../../../core/utils/lost_pick.dart';
import '../widgets/chat_composer.dart';

/// What came back for a chat that is being opened.
final _files = ScreenCache<List<XFile>>(capacity: 1);

/// The photos and videos that [chat] has to show again, once.
List<XFile> takeLostFiles(String? chat) {
  final files = _files.get(chat);
  _files.remove(chat);
  return files ?? const [];
}

/// Opens the chat or the group in which [lost] was taken while Android closed
/// the app: the words stand in its field, and the preview shows the files.
Future<void> openLostChat(GoRouter router, String me, LostMedia lost) async {
  final parts = lost.kind.split(':'); // chat:<id> or group:<id>
  final chat = ScreenCache.key(me, parts.last);
  keepChatDraft(chat, lost.note['text'] as String? ?? '');
  if (lost.files.isNotEmpty) _files.put(chat, lost.files);
  await router.push('/${parts.first == 'group' ? 'group' : 'dm'}/${parts.last}');
}
