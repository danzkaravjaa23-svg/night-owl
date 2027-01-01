import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FileOptions;
import 'package:video_player/video_player.dart';

import '../../../core/services/supabase_service.dart';
import '../../../core/services/video_compress.dart';
import '../../../core/utils/photo_info.dart';
import '../../../core/widgets/network_video.dart' show isVideoUrl;
import 'chat_attachments.dart';
import '../../../core/l10n/tr.dart';

/// Suffix of the poster stored next to a chat video; the server lets the two
/// people in the chat read it exactly when they may read the video.
const chatPosterSuffix = '.thumb.jpg';

/// Default texts the server gives a photo or video sent without a caption.
const chatPhotoLabel = '📷 Зураг';
const chatVideoLabel = '🎬 Бичлэг';

/// What the server leaves of a group message that was taken back.
const unsentLabel = 'Мессеж устсан';

/// True when a chat media path (or URL) is a video.
bool isChatVideo(String? path) => isVideoUrl(path);

/// The address of a chat object; `AuthorizedImage` and the signer turn it
/// into one that can be read.
String chatMediaUrl(String path) =>
    SupabaseService.client.storage.from('chat').getPublicUrl(path);

/// A photo (bytes) or a video (file) chosen for a chat message.
class ChatMediaPick {
  final Uint8List? photo;
  final XFile? video;
  const ChatMediaPick.photo(Uint8List this.photo) : video = null;
  const ChatMediaPick.video(XFile this.video) : photo = null;
  bool get isVideo => video != null;
}

/// A chat video that is too large to send even after compression, or a file
/// over the same limit. With [tooLong] the length of the video says so.
class ChatVideoTooLarge implements Exception {
  final bool tooLong;
  const ChatVideoTooLarge({this.tooLong = false});
  String get text => tooLong
      ? tr('Бичлэг хэт урт байна. 2 минут 30 секунд хүртэл илгээнэ.')
      : tr('Хэт том байна. 50MB хүртэл илгээнэ.');
}

/// The server did not answer in time: the message may have arrived, and
/// sending it again would double it.
class MaybeSent implements Exception {
  const MaybeSent();
  static String get text => tr('Илгээсэн эсэхийг баталж чадсангүй. '
      'Давтан илгээхээс өмнө яриагаа шалгаарай.');
}

/// Where chat photos and videos come from, and how a video is uploaded.
/// Tests replace [instance].
class ChatMediaPicker {
  static ChatMediaPicker instance = const ChatMediaPicker();
  const ChatMediaPicker();

  /// Longest clip the camera records for a chat.
  static const maxVideoLength = Duration(seconds: 60);
  static const maxVideoBytes = ChatFiles.maxBytes;

  /// The longest video that fits into [maxVideoBytes] once the phone has made
  /// it smaller: both phones write about 2.8 Mbit/s with the sound.
  static const longestVideo = Duration(minutes: 2, seconds: 30);

  /// How many are sent at once: the server takes 30 messages a minute.
  static const maxPicks = 10;
  static String get onlySoMany =>
      tr('Нэг удаад {0} хүртэл илгээнэ. Илүүг нь орхилоо.', [maxPicks]);

  /// Photos and videos from the library, in the order they were chosen. The
  /// phone's own picker selects a row of them under a sliding finger.
  /// [onMore] is told when more were chosen than can be sent.
  Future<List<ChatMediaPick>> gallery({void Function()? onMore}) async {
    final files = await ImagePicker()
        .pickMultipleMedia(maxWidth: 1600, imageQuality: 85, limit: maxPicks);
    // Android before 13 does not keep to the limit.
    if (files.length > maxPicks) onMore?.call();
    return picks(files.take(maxPicks));
  }

  /// A photo for the picture of a group.
  Future<Uint8List?> groupPhoto() async => (await ImagePicker().pickImage(
          source: ImageSource.gallery,
          maxWidth: 800,
          maxHeight: 800,
          imageQuality: 85))
      ?.readAsBytes();

  Future<List<ChatMediaPick>> cameraPhoto() async {
    final file = await ImagePicker().pickImage(
        source: ImageSource.camera, maxWidth: 1600, imageQuality: 85);
    return picks([if (file != null) file]);
  }

  Future<List<ChatMediaPick>> cameraVideo() async {
    final file = await ImagePicker()
        .pickVideo(source: ImageSource.camera, maxDuration: maxVideoLength);
    return [if (file != null) ChatMediaPick.video(file)];
  }

  /// The files of the phone's picker as the preview takes them.
  static Future<List<ChatMediaPick>> picks(Iterable<XFile> files) async => [
        for (final file in files)
          isVideoUrl(file.name) ||
                  isVideoUrl(file.path) ||
                  (file.mimeType?.startsWith('video/') ?? false)
              ? ChatMediaPick.video(file)
              : ChatMediaPick.photo(
                  withoutCameraInfo(await file.readAsBytes())),
      ];

  /// Uploads a picture to the private chat bucket under [ownerId] and
  /// returns its path.
  Future<String> uploadPhoto(Uint8List bytes, String ownerId) =>
      _upload(bytes, ownerId, 'jpg', 'image/jpeg');

  Future<String> uploadVoice(VoiceClip clip, String ownerId) async => _upload(
      await XFile(clip.path).readAsBytes(), ownerId, 'm4a', 'audio/mp4');

  Future<String> uploadFile(ChatFile file, String ownerId) async {
    final extension = fileExtension(file.name);
    final type = chatFileTypes[extension];
    if (type == null) throw UnsupportedError('File type $extension');
    if (file.size > maxVideoBytes) throw const ChatVideoTooLarge();
    return _upload(
        await XFile(file.path).readAsBytes(), ownerId, extension, type);
  }

  /// Copies a file of a chat I am in to my own folder, to send it on.
  Future<String> copy(String from, String ownerId) async {
    final path =
        '$ownerId/${DateTime.now().microsecondsSinceEpoch}.${fileExtension(from)}';
    final storage = SupabaseService.client.storage.from('chat');
    await storage.copy(from, path).timeout(const Duration(minutes: 1));
    if (isChatVideo(from)) {
      try {
        await storage
            .copy('$from$chatPosterSuffix', '$path$chatPosterSuffix')
            .timeout(const Duration(seconds: 30));
      } catch (_) {
        // Best effort, as when it was uploaded.
      }
    }
    return path;
  }

  static Future<String> _upload(
      Uint8List bytes, String ownerId, String extension, String type) async {
    final path = '$ownerId/${DateTime.now().microsecondsSinceEpoch}.$extension';
    await SupabaseService.client.storage
        .from('chat')
        .uploadBinary(path, bytes,
            fileOptions: FileOptions(contentType: type, upsert: false))
        .timeout(const Duration(minutes: 4));
    return path;
  }

  /// Uploads [video] to the private chat bucket under [ownerId] and returns
  /// its path. The clip is re-encoded smaller first where the device can,
  /// and a small poster is stored next to it so the thread never downloads
  /// the video just to draw its bubble.
  Future<String> uploadVideo(XFile video, String ownerId) async {
    // Asked first: making it smaller takes minutes, and it would not fit then.
    if (await _tooLong(video)) throw const ChatVideoTooLarge(tooLong: true);
    final compressed = await compressVideoForUpload(video.path);
    final source = compressed == null ? video : XFile(compressed);
    if (await source.length() > maxVideoBytes) throw const ChatVideoTooLarge();
    final name = compressed ?? video.name;
    final mov = compressed == null && name.toLowerCase().endsWith('.mov');
    final path =
        '$ownerId/${DateTime.now().microsecondsSinceEpoch}.${mov ? 'mov' : 'mp4'}';
    final storage = SupabaseService.client.storage.from('chat');
    await storage
        .uploadBinary(path, await source.readAsBytes(),
            fileOptions: FileOptions(
                contentType: mov ? 'video/quicktime' : 'video/mp4',
                upsert: false))
        .timeout(const Duration(minutes: 4));
    try {
      final poster = await videoPosterJpeg(source.path);
      if (poster != null) {
        await storage
            .uploadBinary('$path$chatPosterSuffix', poster,
                fileOptions:
                    const FileOptions(contentType: 'image/jpeg', upsert: false))
            .timeout(const Duration(seconds: 30));
      }
    } catch (error) {
      // Best effort: without a poster the bubble shows a plain play tile.
      debugPrint('chat video poster skipped: $error');
    }
    return path;
  }

  /// Whether [video] is over the limit and too long to get under it.
  static Future<bool> _tooLong(XFile video) async {
    if (!canCompressVideo || await video.length() <= maxVideoBytes) {
      return false;
    }
    final player = VideoPlayerController.networkUrl(Uri.file(video.path));
    try {
      await player.initialize().timeout(const Duration(seconds: 10));
      return player.value.duration > longestVideo;
    } catch (_) {
      return false; // Not readable this way: it is tried as before.
    } finally {
      unawaited(player.dispose());
    }
  }
}
