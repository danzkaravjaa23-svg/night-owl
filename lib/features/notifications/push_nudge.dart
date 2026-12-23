import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/providers/user_settings_provider.dart';
import '../../core/services/push_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_radii.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/utils/phone_app.dart';
import '../auth/providers/auth_provider.dart';
import '../../core/l10n/tr.dart';

/// Last known iOS notification permission ('authorized' | 'denied' |
/// 'notDetermined'; null until it has been read). Written by
/// PushNotificationsListener on every sync and by [turnPushOn].
final pushPermissionStatusProvider = StateProvider<String?>((_) => null);

/// Whether this phone's device token reached the server for this account.
enum PushRegistrationState { unknown, registered, failed }

final pushRegistrationStateProvider =
    StateProvider<PushRegistrationState>((ref) {
  ref.watch(sessionUserIdProvider); // another account starts from unknown
  return PushRegistrationState.unknown;
});

/// Bumped to ask PushNotificationsListener for a fresh sync.
final pushSyncRequestProvider = StateProvider<int>((_) => 0);

String get pushDeniedHint => tr('iPhone-ий Тохиргоо → Night Owl UB → Мэдэгдэл хэсгээс зөвшөөрнө үү');

/// Android has no push yet: said here and in Settings.
String get pushMissingHint => tr('Android утсанд апп хаалттай үед мэдэгдэл, дуудлага одоогоор ирэхгүй.');

/// "Turn push on" for the nudge card and Settings: iOS is asked while it can
/// still be asked; once denied only iOS Settings can change it. Returns the
/// permission afterwards.
Future<String?> turnPushOn(WidgetRef ref,
    {required void Function(String message) toast}) async {
  // Read up front: the widget may be gone by the time iOS answers.
  final push = ref.read(pushChannelProvider);
  final known = ref.read(pushPermissionStatusProvider.notifier);
  final sync = ref.read(pushSyncRequestProvider.notifier);
  var status = await push.status();
  if (status == 'notDetermined') {
    await push.request();
    status = await push.status();
    if (sync.mounted) sync.state++;
  } else if (status == 'denied') {
    toast(pushDeniedHint);
    await push.openSettings();
  }
  if (known.mounted) known.state = status;
  return status;
}

String _hiddenKey(String user) => 'push_nudge_hidden_until.$user';

/// What the nudge keeps in SharedPreferences for one account: how often the
/// permission sheet was answered and until when (ms) the card stays closed.
final pushNudgeFactsProvider =
    FutureProvider.family<({int asks, int hiddenUntil}), String>(
        (ref, user) async {
  final prefs = await SharedPreferences.getInstance();
  return (
    asks: await PushPromptStore.count(user),
    hiddenUntil: prefs.getInt(_hiddenKey(user)) ?? 0
  );
});

/// One-line reminder that closed-app notifications cannot arrive: iOS
/// permission is denied, or the permission sheet was answered "not now". On
/// Android they never do yet, and there is nothing to turn on. Renders nothing
/// in every other case.
class PushNudgeCard extends ConsumerWidget {
  static const hideFor = Duration(days: 7);

  /// Clock for the "closed for 7 days" window.
  final DateTime Function() now;
  const PushNudgeCard({super.key, this.now = DateTime.now});

  Future<void> _hide(BuildContext context, WidgetRef ref, String me) async {
    final until = now().add(hideFor).millisecondsSinceEpoch;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_hiddenKey(me), until);
    } catch (_) {
      // Not saved: the card simply stays.
    }
    if (context.mounted) ref.invalidate(pushNudgeFactsProvider(me));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final supported = ref.watch(pushChannelProvider).supported;
    if (!supported && !isPhoneApp) return const SizedBox.shrink();
    final me = ref.watch(sessionUserIdProvider);
    final settings = ref.watch(userSettingsProvider);
    final status = ref.watch(pushPermissionStatusProvider);
    if (me == null ||
        !settings.loaded ||
        !settings.push ||
        (supported && status != 'denied' && status != 'notDetermined')) {
      return const SizedBox.shrink();
    }
    final facts = ref.watch(pushNudgeFactsProvider(me)).valueOrNull;
    if (facts == null ||
        (supported && status == 'notDetermined' && facts.asks < 1) ||
        facts.hiddenUntil > now().millisecondsSinceEpoch) {
      return const SizedBox.shrink();
    }
    // Beside the button large text would have no room left for its words.
    final stacked = MediaQuery.textScalerOf(context).scale(10) > 13;
    final words = Text(
        supported
            ? tr('Апп хаалттай үед мэдэгдэл ирэхгүй байна')
            : pushMissingHint,
        style: AppTextStyles.bodySm
            .copyWith(color: AppColors.textPrimary, height: 1.35));
    final turnOn = TextButton(
        onPressed: () {
          final messenger = ScaffoldMessenger.maybeOf(context);
          turnPushOn(ref,
              toast: (message) => messenger?.showSnackBar(SnackBar(
                  content: Text(message),
                  duration: const Duration(seconds: 2))));
        },
        style: TextButton.styleFrom(
            foregroundColor: AppColors.accentStart,
            minimumSize: const Size(48, 44),
            padding: EdgeInsets.symmetric(horizontal: stacked ? 0 : 10)),
        child: Text(tr('Асаах')));
    return Semantics(
      container: true,
      label: supported ? tr('Push мэдэгдэл унтраалттай') : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
        child: Material(
          key: const ValueKey('push-nudge-card'),
          color: AppColors.bgElevated,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadii.lg),
              side: BorderSide(color: AppColors.hairline)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 2, 4),
            child: Row(children: [
              ExcludeSemantics(
                  child: Icon(Icons.notifications_off_outlined,
                      size: 20, color: AppColors.warning)),
              const SizedBox(width: 10),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [words, if (supported && stacked) turnOn])),
              const SizedBox(width: 4),
              if (supported && !stacked) turnOn,
              IconButton(
                  tooltip: tr('Хаах'),
                  style: IconButton.styleFrom(minimumSize: const Size(44, 44)),
                  onPressed: () => _hide(context, ref, me),
                  icon: Icon(Icons.close_rounded,
                      size: 18, color: AppColors.textTertiary)),
            ]),
          ),
        ),
      ),
    );
  }
}
