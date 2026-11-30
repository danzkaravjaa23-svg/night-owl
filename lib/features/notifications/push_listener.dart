import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/providers/user_settings_provider.dart';
import '../../core/services/push_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text_styles.dart';
import '../auth/providers/auth_provider.dart';

/// Keeps this device's push registration in step with the signed-in account
/// and the "Push мэдэгдэл" setting, asks once (softly, then iOS) for
/// permission, and opens the screen of a tapped notification.
/// Inert where push is unsupported (web, Android, tests).
class PushNotificationsListener extends ConsumerStatefulWidget {
  final Widget child;

  /// Pause before the one-time permission sheet so it never covers the first
  /// frame of the app.
  final Duration promptDelay;
  const PushNotificationsListener(
      {super.key,
      required this.child,
      this.promptDelay = const Duration(seconds: 2)});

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

  PushChannel get _push => ref.read(pushChannelProvider);

  @override
  void initState() {
    super.initState();
    if (!_push.supported) return;
    WidgetsBinding.instance.addObserver(this);
    _events = _push.events.listen(_onEvent);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _openPendingRoute();
      _sync();
    });
  }

  @override
  void dispose() {
    _events?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Permission may have been changed in iOS Settings meanwhile.
    if (state == AppLifecycleState.resumed) _sync();
  }

  void _onEvent(PushEvent event) {
    switch (event) {
      case PushTokenEvent(:final token):
        _register(token);
      case PushOpenedEvent():
        _openPendingRoute();
    }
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
        await registration.register(token);
        await PushTokenStore.save(token);
        _registeredUser = me;
        _registeredToken = token;
      });
    } catch (_) {
      // Retried on the next resume or token callback.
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
      return;
    }
    final status = await _push.status();
    if (!mounted) return;
    if (status == 'authorized') {
      // Queued behind any pending sign-out clean-up (which unregisters).
      await serializePush(_push.register); // the token also arrives as an event
      final token = _push.lastToken ?? await _push.token();
      if (token != null) await _register(token);
    } else if (status == 'notDetermined') {
      await _maybePrompt(me);
    }
  }

  Future<void> _maybePrompt(String me) async {
    if (_prompting) return;
    _prompting = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = 'push_prompted.$me';
      if (prefs.getBool(key) == true) return;
      await Future<void>.delayed(widget.promptDelay);
      if (!mounted || ref.read(sessionUserIdProvider) != me) return;
      await prefs.setBool(key, true);
      if (!mounted) return;
      final allow = await showModalBottomSheet<bool>(
          context: context,
          backgroundColor: AppColors.bgElevated,
          shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
          builder: (_) => const PushPermissionSheet());
      if (allow == true && mounted) {
        // iOS shows its own prompt; on "Allow" the native side registers and
        // the token arrives as an event.
        await _push.request();
      }
    } catch (_) {
      // The prompt is optional; Settings offers the same switch later.
    } finally {
      _prompting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(sessionUserIdProvider, (_, __) {
      _registeredUser = null;
      _registeredToken = null;
      _sync();
    });
    ref.listen(userSettingsProvider, (previous, next) {
      if (previous?.loaded != next.loaded || previous?.push != next.push) {
        _sync();
      }
    });
    return widget.child;
  }
}

/// Soft explanation before the one-time iOS permission prompt.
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
            Text('Мэдэгдэл авах уу?',
                textAlign: TextAlign.center,
                style: AppTextStyles.h3.copyWith(color: AppColors.textPrimary)),
            const SizedBox(height: 8),
            Text(
                'Шинэ мессеж, сэтгэгдэл, дагагч ирэхэд апп хаалттай байсан ч '
                'мэдэгдэнэ. Хүссэн үедээ Тохиргооноос унтрааж болно.',
                textAlign: TextAlign.center,
                style: AppTextStyles.bodySm
                    .copyWith(color: AppColors.textSecondary, height: 1.45)),
            const SizedBox(height: 20),
            SizedBox(
                width: double.infinity,
                child: FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Зөвшөөрөх'))),
            const SizedBox(height: 6),
            SizedBox(
                width: double.infinity,
                child: TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Одоо биш'))),
          ]),
        ),
      );
}
