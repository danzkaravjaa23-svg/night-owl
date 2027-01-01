import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../models/user_profile.dart';
import '../../profile/services/block_report_service.dart';
import '../../profile/widgets/block_report_sheet.dart';
import '../services/media_service.dart';
import '../../../core/l10n/tr.dart';

/// Comments over a live video, newest at the bottom, and a box to write one.
/// Holding a comment offers to report or block the person who wrote it.
class LiveComments extends ConsumerStatefulWidget {
  final String liveId;

  /// Whether this is my own live: who I block then has to leave it.
  final bool mine;
  const LiveComments({super.key, required this.liveId, this.mine = false});
  @override
  ConsumerState<LiveComments> createState() => _LiveCommentsState();
}

class _LiveCommentsState extends ConsumerState<LiveComments> {
  final _text = TextEditingController();
  final _names = <String, String>{};
  final _usernames = <String, String>{};
  final _asked = <String>{};
  StreamSubscription<List<Map<String, dynamic>>>? _sub;
  Timer? _again;
  List<Map<String, dynamic>> _rows = const [];
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  /// The channel can close or fail (another network, the app was away). The
  /// comments that are there stay, and it is joined again after a short pause.
  void _listenAgain() => _again ??= Timer(const Duration(seconds: 5), () {
        _again = null;
        _sub?.cancel();
        _listen();
      });

  void _listen() {
    _sub = SupabaseService.client
        .from('live_comments')
        .stream(primaryKey: ['id'])
        .eq('stream_id', widget.liveId)
        .order('created_at', ascending: false)
        .limit(30)
        .listen((rows) {
          if (!mounted) return;
          setState(() => _rows = rows.reversed.toList());
          _resolveNames(rows);
        }, onError: (Object _) => _listenAgain(), onDone: _listenAgain);
  }

  Future<void> _resolveNames(List<Map<String, dynamic>> rows) async {
    final missing = rows
        .map((r) => r['user_id'] as String?)
        .whereType<String>()
        .where((id) => !_names.containsKey(id) && _asked.add(id))
        .toList();
    if (missing.isEmpty) return;
    try {
      final found = await SupabaseService.client
          .from('profiles')
          .select('id, username, full_name')
          .inFilter('id', missing);
      if (!mounted) return;
      setState(() {
        for (final p in (found as List).cast<Map<String, dynamic>>()) {
          _names[p['id'] as String] = UserProfile.nameToShow(
              p['username'] as String?, p['full_name'] as String?);
          _usernames[p['id'] as String] =
              (p['username'] as String? ?? '').replaceAll('@', '');
        }
      });
    } catch (_) {}
  }

  Future<void> _send() async {
    final me = ref.read(sessionUserIdProvider);
    final text = _text.text.trim();
    if (me == null || text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await SupabaseService.client.from('live_comments').insert({
        'stream_id': widget.liveId,
        'user_id': me,
        'text': text.length > 200 ? text.substring(0, 200) : text,
      });
      _text.clear();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(liveCommentError(error))));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _writerMenu(String writer, String text) => showUserOptionsSheet(context,
      userId: writer,
      username: _usernames[writer] ?? tr('хэрэглэгч'),
      reportNote: 'Live-ийн сэтгэгдэл: “$text”',
      onBlocked: widget.mine ? () => _remove(writer) : null);

  Future<void> _remove(String writer) async {
    try {
      await ref.read(mediaServiceProvider).removeViewer(widget.liveId, writer);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Блоклосон ч live-аас гаргаж чадсангүй. '
              'Live-аа дуусгаад дахин эхлүүлбэл орж чадахгүй.'))));
    }
  }

  @override
  void dispose() {
    _again?.cancel();
    _sub?.cancel();
    _text.dispose();
    super.dispose();
  }

  Widget _comment(Map<String, dynamic> row) {
    final writer = row['user_id'] as String?;
    final text = row['text'] as String? ?? '';
    final line = Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Text.rich(
          TextSpan(children: [
            TextSpan(
                text: '${_names[writer] ?? ''}  ',
                style: const TextStyle(fontWeight: FontWeight.w700)),
            TextSpan(text: text),
          ]),
          style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              shadows: [Shadow(blurRadius: 6, color: Colors.black87)])),
    );
    if (writer == null || writer == ref.read(sessionUserIdProvider)) {
      return line;
    }
    return Semantics(
      customSemanticsActions: {
        CustomSemanticsAction(label: tr('Мэдээлэх, блоклох')): () =>
            _writerMenu(writer, text),
      },
      child: GestureDetector(
          onLongPress: () => _writerMenu(writer, text), child: line),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Blocked while watching: what they wrote goes at once.
    final blocked = ref.watch(blockedIdsProvider).valueOrNull ?? const {};
    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            constraints: const BoxConstraints(maxHeight: 220),
            // The words leave a part of the picture free.
            padding: const EdgeInsets.only(right: 66),
            child: ShaderMask(
              shaderCallback: (rect) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.white],
                  stops: [0, .25]).createShader(rect),
              blendMode: BlendMode.dstIn,
              child: ListView(
                // While they all fit, a pull is for the next live (LivePager).
                primary: false,
                reverse: true,
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  for (final row in _rows.reversed)
                    if (!blocked.contains(row['user_id'])) _comment(row),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('live-comment-input'),
            controller: _text,
            maxLength: 200,
            style: const TextStyle(color: Colors.white),
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _send(),
            decoration: InputDecoration(
              counterText: '',
              hintText: tr('Сэтгэгдэл бичих…'),
              hintStyle: const TextStyle(color: Colors.white60),
              filled: true,
              // Seen on a dark picture and on a bright one.
              fillColor:
                  AppColors.toDark(AppColors.bgSurface)!.withValues(alpha: 0.8),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadii.pill),
                  borderSide: BorderSide.none),
              suffixIcon: IconButton(
                  tooltip: tr('Илгээх'),
                  onPressed: _sending ? null : _send,
                  icon: const Icon(Icons.send_rounded, color: Colors.white)),
            ),
          ),
        ]);
  }
}

/// Why the server refused a live comment (202612120001_live_comment_guard).
String liveCommentError(Object error) {
  final text = error.toString();
  if (text.contains('cannot be posted')) {
    return tr('Хориотой үг, холбоос эсвэл утасны дугаартай сэтгэгдэл бичих боломжгүй.');
  }
  if (text.contains('Slow down')) {
    return tr('Хэт хурдан бичиж байна. Түр хүлээнэ үү.');
  }
  if (text.contains('has ended')) return tr('Live дууссан байна.');
  return tr('Илгээж чадсангүй');
}
