import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/push_service.dart';
import '../services/supabase_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';
import '../l10n/tr.dart';

/// The newest build the server announces and where to get it.
typedef AppRelease = ({int build, Uri url});

/// This install's build number and the announced release; null when either
/// is unknown (other platforms, offline, no row). Tests override both.
final installedBuildProvider = FutureProvider<int?>((ref) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return null;
  return int.tryParse(await ref.read(pushChannelProvider).build() ?? '');
});
final appReleaseProvider = FutureProvider<AppRelease?>((ref) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return null;
  Future<Map<String, dynamic>?> read() => SupabaseService.client
      .from('app_release')
      .select('latest_build, url')
      .eq('platform', 'ios')
      .maybeSingle();
  // The first request of a cold start can go out with a session that has just
  // run out; a moment later it is renewed.
  final row = await read().catchError(
      (_) => Future.delayed(const Duration(seconds: 5), read));
  final build = row?['latest_build'];
  final url = Uri.tryParse(row?['url'] as String? ?? '');
  if (build is! int || url == null) return null;
  if (!const {'https', 'itms-beta'}.contains(url.scheme)) return null;
  return (build: build, url: url);
});

/// A slim bar above [child] while a newer build than this install exists.
/// Checking again each time the app returns to the foreground costs one tiny
/// read; any failure simply shows nothing.
class UpdateNotice extends ConsumerStatefulWidget {
  final Widget child;
  final Future<bool> Function(Uri)? open;
  const UpdateNotice({super.key, required this.child, this.open});

  @override
  ConsumerState<UpdateNotice> createState() => _UpdateNoticeState();
}

class _UpdateNoticeState extends ConsumerState<UpdateNotice>
    with WidgetsBindingObserver {
  /// The build the person closed the bar for, until a newer one appears.
  static int? _dismissed;
  DateTime? _checked;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final now = DateTime.now();
    if (_checked != null && now.difference(_checked!).inMinutes < 30) return;
    _checked = now;
    ref.invalidate(appReleaseProvider);
  }

  Future<void> _open(Uri url) async {
    try {
      final open = widget.open ??
          (Uri uri) => launchUrl(uri, mode: LaunchMode.externalApplication);
      if (await open(url)) return;
    } catch (_) {}
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(tr('TestFlight апп-аа нээгээд Night Owl-оо шинэчилнэ үү.'))));
  }

  @override
  Widget build(BuildContext context) {
    final installed = ref.watch(installedBuildProvider).valueOrNull;
    final release = ref.watch(appReleaseProvider).valueOrNull;
    if (installed == null ||
        release == null ||
        release.build <= installed ||
        _dismissed == release.build) {
      return widget.child;
    }
    final bar = _bar(release);
    return Column(children: [
      // White text on a dark bar in both themes: the clock and the
      // battery above it are white as well. Not on the web, where this
      // would change the page's theme colour.
      if (kIsWeb)
        bar
      else
        AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle.light
                .copyWith(statusBarColor: Colors.transparent),
            child: bar),
      Expanded(
          child: MediaQuery.removePadding(
              context: context, removeTop: true, child: widget.child)),
    ]);
  }

  Widget _bar(AppRelease release) => Material(
        color: AppColors.bgSurfaceDark,
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
            child: Row(children: [
              const Icon(Icons.system_update_rounded,
                  color: Colors.white, size: 20),
              const SizedBox(width: 10),
              Expanded(
                  child: Text(tr('Шинэ хувилбар {0} гарлаа', [release.build]),
                      style:
                          AppTextStyles.bodyMd.copyWith(color: Colors.white))),
              TextButton(
                  onPressed: () => _open(release.url),
                  style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      // Keeps the sentence beside it on one line.
                      padding: const EdgeInsets.symmetric(horizontal: 8)),
                  child: Text(tr('Шинэчлэх##Update'))),
              IconButton(
                  tooltip: tr('Хаах'),
                  onPressed: () => setState(() => _dismissed = release.build),
                  icon: const Icon(Icons.close_rounded,
                      color: Colors.white, size: 20)),
            ]),
          ),
        ),
      );
}
