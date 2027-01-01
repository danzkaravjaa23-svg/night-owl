import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:latlong2/latlong.dart';

import '../../../core/utils/phone_app.dart';
import '../../../core/widgets/network_video.dart' show isVideoUrl;
import 'chat_files_stub.dart' if (dart.library.io) 'chat_files_io.dart'
    as platform;

/// What a chat message's `media_path` points at.
enum ChatMediaKind { photo, video, voice, file }

/// Files a chat accepts, with the type they are stored as. The `chat` bucket
/// allows exactly these (migration 202612150001).
const chatFileTypes = {
  'pdf': 'application/pdf',
  'doc': 'application/msword',
  'docx':
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls': 'application/vnd.ms-excel',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt': 'application/vnd.ms-powerpoint',
  'pptx':
      'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'txt': 'text/plain',
  'csv': 'text/csv',
  'zip': 'application/zip',
};

String fileExtension(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

ChatMediaKind chatMediaKind(String path) {
  if (isVideoUrl(path)) return ChatMediaKind.video;
  final extension = fileExtension(path);
  if (extension == 'm4a') return ChatMediaKind.voice;
  return chatFileTypes.containsKey(extension)
      ? ChatMediaKind.file
      : ChatMediaKind.photo;
}

// ── Voice ──

/// A recorded voice message, not sent yet.
class VoiceClip {
  final String path;
  final Duration length;
  const VoiceClip(this.path, this.length);
}

String clockOf(Duration length) =>
    '${length.inMinutes}:${(length.inSeconds % 60).toString().padLeft(2, '0')}';

/// The message text of a voice message. Notifications, the chat list and
/// builds without voice messages show it as it is.
String voiceBody(Duration length) => '🎤 Дуут мессеж · ${clockOf(length)}';

/// The length written by [voiceBody], or null.
Duration? voiceLengthIn(String body) {
  final m = RegExp(r'· (\d{1,2}):(\d{2})$').firstMatch(body.trim());
  return m == null
      ? null
      : Duration(minutes: int.parse(m[1]!), seconds: int.parse(m[2]!));
}

/// The microphone refused permission.
class VoiceNotAllowed implements Exception {
  const VoiceNotAllowed();
}

/// Records voice messages (NightOwlChatMedia.swift on iOS, VoiceChannel.kt on
/// Android). Elsewhere [available] is false and the button is not shown.
/// Tests replace [instance].
class VoiceRecorder {
  static VoiceRecorder instance = const VoiceRecorder();
  const VoiceRecorder();
  static const _channel = MethodChannel('night_owl/voice');
  static const maxLength = Duration(minutes: 5);

  bool get available => isPhoneApp;

  Future<void> start() async {
    try {
      await _channel.invokeMethod<void>('start');
    } on PlatformException catch (error) {
      if (error.code == 'denied') throw const VoiceNotAllowed();
      rethrow;
    }
  }

  /// How loud it is now, 0 to 1. Null once something else has ended the
  /// recording (Android; an iPhone says 0).
  Future<double?> level() => _channel.invokeMethod<double>('level');

  /// [leaveSession] leaves the phone's audio as it is: a call has it now.
  Future<VoiceClip?> stop({bool leaveSession = false}) async {
    final clip = await _channel.invokeMapMethod<String, Object?>(
        'stop', {'leaveSession': leaveSession});
    final path = clip?['path'], ms = clip?['ms'];
    return path is String && ms is int
        ? VoiceClip(path, Duration(milliseconds: ms))
        : null;
  }

  Future<void> cancel() => _channel.invokeMethod<void>('cancel');
}

// ── Files ──

/// The phone does not let the app add to its photos.
class PhotosNotAllowed implements Exception {
  const PhotosNotAllowed();
}

/// A document chosen for a chat message.
class ChatFile {
  final String path, name;
  final int size;
  const ChatFile({required this.path, required this.name, required this.size});
}

/// The message text of a file: its name.
String fileBody(String name) {
  final clean = name.replaceAll(RegExp(r'[\\/\x00-\x1f]'), '_').trim();
  // The server accepts 2000 letters; a name never needs more than this.
  return '📎 ${clean.length > 120 ? '${clean.substring(0, 100)}….${fileExtension(clean)}' : clean}';
}

/// The name to show for the file at [path], written by its sender in
/// [body]. Its ending is always the stored file's own, so "photo.jpg" can
/// never be something else.
String fileNameIn(String body, String path) {
  final extension = fileExtension(path);
  final name = body
      .replaceFirst('📎', '')
      .replaceAll(RegExp(r'[\\/\x00-\x1f]'), '_')
      .trim();
  if (name.isEmpty) return 'file.$extension';
  return fileExtension(name) == extension ? name : '$name.$extension';
}

/// Chooses and opens documents (NightOwlChatMedia.swift on iOS,
/// FilesChannel.kt on Android). Tests replace [instance].
class ChatFiles {
  static ChatFiles instance = const ChatFiles();
  const ChatFiles();
  static const _channel = MethodChannel('night_owl/files');
  static const maxBytes = 50 * 1024 * 1024; // the chat bucket's limit

  /// Whether a file can be chosen here.
  bool get available => isPhoneApp;

  /// A document from the phone, or null when the person backs out. Android
  /// does not copy one over [maxBytes]; it only says how large it is.
  Future<ChatFile?> pick() async {
    final file = await _channel.invokeMapMethod<String, Object?>('pick',
        {'extensions': chatFileTypes.keys.toList(), 'maxBytes': maxBytes});
    final path = file?['path'], name = file?['name'], size = file?['size'];
    return path is String && name is String
        ? ChatFile(path: path, name: name, size: size is int ? size : 0)
        : null;
  }

  /// Downloads the file at the signed [url] and shows it: inside the app on
  /// iOS, in the phone's app for such files on Android. False where neither
  /// can: the caller then opens the link instead.
  Future<bool> open(String url, String name) async {
    if (!available) return false;
    final path = await platform.downloadToTemporaryFile(url, name);
    if (path == null) return false;
    return await _channel.invokeMethod<bool>('open', {'path': path}) ?? false;
  }

  /// Whether [save] works here: only the iPhone side has it.
  bool get canSave =>
      isPhoneApp && defaultTargetPlatform == TargetPlatform.iOS;

  /// Puts the photo or video at the signed [url] among the phone's own.
  /// Throws [PhotosNotAllowed] when the phone refuses.
  Future<bool> save(String url, String name, {required bool video}) async {
    final path = await platform.downloadToTemporaryFile(url, name);
    if (path == null) return false;
    try {
      return await _channel.invokeMethod<bool>(
              'save', {'path': path, 'video': video}) ??
          false;
    } on PlatformException catch (error) {
      if (error.code == 'denied') throw const PhotosNotAllowed();
      return false;
    }
  }
}

// ── Location ──

const _noPlaceName = 'Байршил';

/// The message text of a place on the map: its name, when one was chosen,
/// and a link any phone can open.
String locationBody(LatLng at, {String? name}) {
  final words = (name ?? '').trim().replaceAll(RegExp(r'\s+'), ' ');
  final short = words.characters.take(40).toString().trim();
  return '📍 ${short.isEmpty || short.length > 58 ? _noPlaceName : short}'
      '\n${locationLink(at)}';
}

Uri locationLink(LatLng at) =>
    Uri.parse('https://www.google.com/maps/search/?api=1&query='
        '${at.latitude.toStringAsFixed(5)},${at.longitude.toStringAsFixed(5)}');

final _location = RegExp(r'^📍[^\n]{0,60}\n'
    r'https://www\.google\.com/maps/search/\?api=1&query='
    r'(-?\d{1,2}\.\d{1,8}),(-?\d{1,3}\.\d{1,8})$');

/// The place written by [locationBody], or null for any other text.
LatLng? locationIn(String body) {
  final m = _location.firstMatch(body.trim());
  if (m == null) return null;
  final latitude = double.parse(m[1]!), longitude = double.parse(m[2]!);
  return latitude.abs() > 90 || longitude.abs() > 180
      ? null
      : LatLng(latitude, longitude);
}

/// The name of the place in a message [locationIn] reads, or null when only
/// a point was sent.
String? placeNameIn(String body) {
  final first = body.trim().split('\n').first;
  final name =
      first.startsWith('📍') ? first.substring('📍'.length).trim() : '';
  return name.isEmpty || name == _noPlaceName ? null : name;
}
