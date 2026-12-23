import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_constants.dart';
import '../../core/l10n/language_provider.dart';
import '../../core/providers/user_settings_provider.dart';
import '../../core/services/push_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_radii.dart';
import '../../core/theme/app_text_styles.dart';
import '../auth/providers/auth_provider.dart';
import 'activity_chime.dart' show iconBadgeProvider;
import 'push_nudge.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/l10n/tr.dart';

/// Keeps this device's push registration in step with the signed-in account
/// and the "Push мэдэгдэл" setting, asks (softly, then iOS) for permission,
/// tells the server what this phone can receive, and opens the screen of a
/// tapped notification.
/// Inert where push is unsupported (web, Android, tests).
class PushNotificationsListener extends ConsumerStatefulWidget {
  final Widget child;

  /// Pause before the permission sheet so it never covers the first frame of
  /// the app.
  final Duration promptDelay;

  /// Clock for the "ask again" and "report once a day" rules.
  final DateTime Function() now;
  const PushNotificationsListener(
      {super.key,
      required this.child,
      this.promptDelay = const Duration(seconds: 2),
      this.now = DateTime.now});

  @override
  ConsumerState<PushNotificationsListener> createState() =>
      _PushNotificationsListenerState();
}

class _PushNotificationsListenerState
    extends ConsumerState<PushNotificationsListener>
    with WidgetsBindingObserver {
  StreamSubscription<PushEvent>? _events;
  PushToken? _registeredToken;
  String? _registeredUser;
  bool _syncing = false;
  bool _syncAgain = false;
  bool _prompting = false;

  /// The sheet opens at most once per launch; _sync runs on every resume.
  bool _promptShown = false;

  /// A failed registration is retried on a timer while the app is open.
  static const _retryDelays = [
    Duration(seconds: 5),
    Duration(seconds: 30),
    Duration(minutes: 2)
  ];
  Timer? _retryTimer;
  int _retryStep = 0;
  bool _foreground = true;

  /// Reports go out one at a time, so each sees what the last one saved.
  Future<void> _reports = Future<void>.value();

  /// No report_push_state calls before this (set after a failed one).
  DateTime? _reportBlockedUntil;

  PushChannel get _push => ref.read(pushChannelProvider);
  late final Future<String?> _build =
      _push.build().then<String?>((value) => value, onError: (_) => null);

  @override
  void initState() {
    super.initState();
    if (!_push.supported) return;
    WidgetsBinding.instance.addObserver(this);
    _events = _push.events.listen(_onEvent);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _openPendingRoute();
      _sync();
      _allowReplies();
      // What was read on another phone, or before the app was closed.
      _push.badge(ref.read(iconBadgeProvider));
    });
  }

  void _allowReplies() => _push.allowReplies(
      url: AppConstants.backendUrl,
      key: AppConstants.backendPublicKey,
      language: appLanguage);

  @override
  void dispose() {
    _retryTimer?.cancel();
    _events?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Permission may have been changed in iOS Settings meanwhile.
      _foreground = true;
      _syncNow();
      // A notice that came meanwhile put its own number on the icon, and
      // what is known here may not change: said once more.
      _push.badge(ref.read(iconBadgeProvider));
    } else if (state != AppLifecycleState.inactive) {
      _foreground = false;
      _cancelRetry();
    }
  }

  void _onEvent(PushEvent event) {
    switch (event) {
      case PushTokenEvent(:final token):
        _register(token);
      case PushTokenErrorEvent():
        final me = ref.read(sessionUserIdProvider);
        // A token already on the server keeps working when a refresh fails.
        if (me != null && _registeredUser != me) _registrationFailed(me);
      case PushOpenedEvent():
        _openPendingRoute();
      case PushCallEvent():
        break; // IncomingCallWatcher shows the call.
    }
  }

  void _setRegistration(String me, PushRegistrationState value) {
    // A result that arrives after the account changed is not this account's.
    if (!mounted || ref.read(sessionUserIdProvider) != me) return;
    ref.read(pushRegistrationStateProvider.notifier).state = value;
  }

  void _registrationFailed(String me) {
    if (!mounted || ref.read(sessionUserIdProvider) != me) return;
    final settings = ref.read(userSettingsProvider);
    if (!settings.loaded || !settings.push) return;
    _setRegistration(me, PushRegistrationState.failed);
    if (_retryTimer != null ||
        !_foreground ||
        _retryStep >= _retryDelays.length) {
      return; // after the last delay: wait for the next resume or change
    }
    _retryTimer = Timer(_retryDelays[_retryStep++], () {
      _retryTimer = null;
      _sync();
    });
  }

  void _cancelRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _retryStep = 0;
  }

  /// A normal trigger (resume, account, setting, Settings retry): the timed
  /// retries start over.
  void _syncNow() {
    _cancelRetry();
    _sync();
  }

  Future<void> _openPendingRoute() async {
    final route = await _push.takeRoute();
    if (route == null || !mounted || ref.read(sessionUserIdProvider) == null) {
      return;
    }
    try {
      GoRouter.of(context).push(route);
    } catch (_) {
      // No router above (should not happen inside the shell).
    }
  }

  Future<void> _register(PushToken token) async {
    final me = ref.read(sessionUserIdProvider);
    final settings = ref.read(userSettingsProvider);
    if (me == null || !settings.loaded || !settings.push) return;
    if (_registeredUser == me && _registeredToken == token) return;
    final registration = ref.read(pushRegistrationProvider);
    try {
      await serializePush(() async {
        // The account may have changed while queued behind a sign-out.
        if (!mounted || ref.read(sessionUserIdProvider) != me) return;
        // Several triggers of one start wait here with the same token.
        if (_registeredUser == me && _registeredToken == token) return;
        await registration.register(token);
        await PushTokenStore.save(token);
        _registeredUser = me;
        _registeredToken = token;
      });
    } catch (_) {
      // Retried on a timer, then on the next resume or token callback.
      _registrationFailed(me);
      return;
    }
    if (_registeredUser == me && _registeredToken == token) {
      _cancelRetry();
      _setRegistration(me, PushRegistrationState.registered);
    }
  }

  /// Serialized: overlapping triggers (resume + setting change) run once more
  /// after the current pass instead of racing it.
  Future<void> _sync() async {
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _syncAgain = false;
        await _syncOnce();
      } while (_syncAgain && mounted);
    } finally {
      _syncing = false;
    }
  }

  Future<void> _syncOnce() async {
    if (!mounted || !_push.supported) return;
    final me = ref.read(sessionUserIdProvider);
    final settings = ref.read(userSettingsProvider);
    if (me == null || !settings.loaded) return;
    if (!settings.push) {
      // Uses the saved token after a restart and retries later if offline.
      await unregisterPushDevice(
          channel: _push, registration: ref.read(pushRegistrationProvider));
      _registeredUser = null;
      _registeredToken = null;
      _setRegistration(me, PushRegistrationState.unknown);
      _report(me, 'off');
      return;
    }
    final status = await _push.status();
    if (!mounted) return;
    ref.read(pushPermissionStatusProvider.notifier).state = status;
    if (status == 'authorized') {
      // Queued behind any pending sign-out clean-up (which unregisters).
      await serializePush(_push.register); // the token also arrives as an event
      if (!mounted) return;
      final token = _push.lastToken ?? await _push.token();
      if (token != null && mounted) await _register(token);
      if (!mounted) return;
      final failed = ref.read(pushRegistrationStateProvider) ==
          PushRegistrationState.failed;
      _report(me, failed ? 'register_failed' : 'authorized');
    } else if (status == 'denied') {
      _report(me, 'denied');
    } else if (status == 'notDetermined') {
      _report(me, 'not_determined');
      await _maybePrompt(me);
    }
  }

  /// Tells the server what this phone can receive, so a missing push can be
  /// explained. Sent when the value or the day changes, never awaited by the
  /// sync, and never surfaces an error (the RPC is missing on some backends).
  void _report(String me, String permission) =>
      _reports = _reports.then((_) => _sendReport(me, permission));

  Future<void> _sendReport(String me, String permission) async {
    if (!mounted) return;
    final now = widget.now();
    if (_reportBlockedUntil?.isAfter(now) ?? false) return;
    try {
      final build = await _build;
      final value =
          '$permission|${build ?? ''}|${now.year}-${now.month}-${now.day}';
      final prefs = await SharedPreferences.getInstance();
      final key = 'push_state_reported.$me';
      if (prefs.getString(key) == value) return;
      if (!mounted || ref.read(sessionUserIdProvider) != me) return;
      await ref
          .read(pushRegistrationProvider)
          .reportState(permission: permission, build: build);
      await prefs.setString(key, value);
    } catch (_) {
      _reportBlockedUntil = now.add(const Duration(hours: 1));
    }
  }

  Future<void> _maybePrompt(String me) async {
    if (_prompting || _promptShown || !mounted) return;
    _prompting = true;
    try {
      if (!await PushPromptStore.due(me, widget.now())) return;
      await Future<void>.delayed(widget.promptDelay);
      if (!mounted || ref.read(sessionUserIdProvider) != me) return;
      _promptShown = true;
      final allow = await showAppSheet<bool>(
          context: context,
          // Only the two buttons close it: a stray swipe is not an answer.
          isDismissible: false,
          enableDrag: false,
          backgroundColor: AppColors.bgElevated,
          shape: const RoundedRectangleBorder(
              borderRadius:
                  BorderRadius.vertical(top: Radius.circular(AppRadii.xl))),
          builder: (_) => const PushPermissionSheet());
      // Null: the route was removed (sign-out, navigation), nobody answered.
      if (allow == null) return;
      await PushPromptStore.recordAnswer(me, widget.now());
      if (!mounted) return;
      ref.invalidate(pushNudgeFactsProvider(me));
      if (allow) {
        // iOS shows its own prompt; on "Allow" the native side registers and
        // the token arrives as an event.
        await _push.request();
        _syncAgain = true; // read (and report) the new permission
      }
    } catch (_) {
      // The prompt is optional; the nudge card and Settings offer it later.
    } finally {
      _prompting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(sessionUserIdProvider, (_, __) {
      _registeredUser = null;
      _registeredToken = null;
      _syncNow();
    });
    ref.listen(userSettingsProvider, (previous, next) {
      if (previous?.loaded != next.loaded || previous?.push != next.push) {
        _syncNow();
      }
    });
    ref.listen(pushSyncRequestProvider, (_, __) => _syncNow());
    ref.listen(languageProvider, (_, __) => _allowReplies());
    ref.listen(iconBadgeProvider, (_, count) => _push.badge(count));
    return widget.child;
  }
}

/// Soft explanation before the iOS permission prompt.
class PushPermissionSheet extends StatelessWidget {
  const PushPermissionSheet({super.key});

  @override
  Widget build(BuildContext context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
                width: 64,
                height: 64,
                decoration: const BoxDecoration(
                    shape: BoxShape.circle, gradient: AppColors.accentGradient),
                child: const Icon(Icons.notifications_active_rounded,
                    color: Colors.white, size: 32)),
            const SizedBox(height: 16),
            Text(tr('Мэдэгдэл авах уу?'),
                textAlign: TextAlign.center,
                style: AppTextStyles.h3.copyWith(color: AppColors.textPrimary)),
            const SizedBox(height: 8),
            Text(
                tr('Шинэ мессеж, сэтгэгдэл, дагагч ирэхэд апп хаалттай байсан ч '
                'мэдэгдэнэ. Хүссэн үедээ Тохиргооноос унтрааж болно.'),
                textAlign: TextAlign.center,
                style: AppTextStyles.bodySm
                    .copyWith(color: AppColors.textSecondary, height: 1.45)),
            const SizedBox(height: 20),
            SizedBox(
                width: double.infinity,
                child: FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(tr('Зөвшөөрөх##Allow')))),
            const SizedBox(height: 6),
            SizedBox(
                width: double.infinity,
                child: TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(tr('Одоо биш')))),
          ]),
        ),
      );
}
