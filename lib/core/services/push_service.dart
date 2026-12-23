import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'supabase_service.dart';

/// A device token from APNs and the gateway it belongs to.
class PushToken {
  final String token;
  final String environment; // 'production' | 'development'
  const PushToken(this.token, this.environment);

  static final _hex = RegExp(r'^[0-9a-f]{64,200}$');
  static PushToken? fromMap(Object? value) {
    if (value is! Map) return null;
    final token = value['token'];
    final environment = value['environment'];
    if (token is! String || !_hex.hasMatch(token)) return null;
    if (environment != 'production' && environment != 'development') {
      return null;
    }
    return PushToken(token, environment as String);
  }

  @override
  bool operator ==(Object other) =>
      other is PushToken &&
      other.token == token &&
      other.environment == environment;
  @override
  int get hashCode => Object.hash(token, environment);
}

/// Native events from ios/Runner/AppDelegate.swift (NightOwlPushHub).
sealed class PushEvent {}

class PushTokenEvent extends PushEvent {
  final PushToken token;
  PushTokenEvent(this.token);
}

/// A notification was tapped; fetch it with [PushChannel.takeRoute].
class PushOpenedEvent extends PushEvent {}

/// APNs refused to hand out a device token (no network, bad entitlement).
class PushTokenErrorEvent extends PushEvent {}

/// A call push arrived while the app was open (no banner is shown then):
/// look for the ringing call, in case the live channel missed it.
class PushCallEvent extends PushEvent {}

/// Routes a push may open (mirrors the server and native allow-lists).
final pushRoutePattern = RegExp(
    r'^(/(dm|post|creator|group)/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|/notifications)$');

/// Thin wrapper over the "night_owl/push" method channel. Only iOS has a
/// native side; everywhere else every call is a harmless no-op.
class PushChannel {
  static const channel = MethodChannel('night_owl/push');
  static final PushChannel instance = PushChannel._();

  final _events = StreamController<PushEvent>.broadcast();
  bool _listening = false;
  PushToken? lastToken;

  PushChannel._();
  @visibleForTesting
  PushChannel.forTesting();

  bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  Stream<PushEvent> get events {
    if (!_listening && supported) {
      _listening = true;
      channel.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'onToken':
            final token = PushToken.fromMap(call.arguments);
            if (token != null) {
              lastToken = token;
              _events.add(PushTokenEvent(token));
            }
          case 'onTokenError':
            _events.add(PushTokenErrorEvent());
          case 'onOpen':
            _events.add(PushOpenedEvent());
          case 'onCall':
            _events.add(PushCallEvent());
        }
        return null;
      });
    }
    return _events.stream;
  }

  Future<T?> _call<T>(String method, [Object? arguments]) async {
    if (!supported) return null;
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 'authorized' | 'denied' | 'notDetermined' (null when unsupported).
  Future<String?> status() => _call<String>('status');
  Future<bool> request() async => await _call<bool>('request') ?? false;
  Future<void> register() => _call<void>('register');
  Future<PushToken?> token() async {
    final value = await _call<Object>('token');
    final token = PushToken.fromMap(value);
    if (token != null) lastToken = token;
    return token;
  }

  Future<String?> takeRoute() async {
    final route = await _call<String>('takeRoute');
    return route != null && pushRoutePattern.hasMatch(route) ? route : null;
  }

  Future<void> openSettings() => _call<void>('openSettings');

  /// What the phone needs to send an answer typed on a notice while the app
  /// is closed: the server, its public key and the language of the box.
  Future<void> allowReplies(
          {required String url,
          required String key,
          required String language}) =>
      _call<void>('replies', {'url': url, 'key': key, 'language': language});

  /// The number on the app's icon.
  Future<void> badge(int count) => _call<void>('badge', count);

  static final _buildNumber = RegExp(r'^[0-9]{1,12}$');

  /// CFBundleVersion of this install ("8"); null when it cannot be read.
  Future<String?> build() async {
    final value = await _call<String>('build');
    return value != null && _buildNumber.hasMatch(value) ? value : null;
  }

  /// Stop this install accepting pushes (sign-out / push off). Registering
  /// again later restores it.
  Future<void> unregisterDevice() async {
    lastToken = null;
    await _call<void>('unregister');
  }
}

/// Last token this phone registered, plus a flag for an unregister that
/// still has to reach the server. Survives restarts, so a sign-out or "push
/// off" that happened offline is completed on a later launch.
class PushTokenStore {
  static const _token = 'push.token';
  static const _environment = 'push.environment';
  static const _pending = 'push.pending_unregister';

  static Future<PushToken?> read() async {
    final prefs = await SharedPreferences.getInstance();
    return PushToken.fromMap({
      'token': prefs.getString(_token),
      'environment': prefs.getString(_environment),
    });
  }

  static Future<void> save(PushToken token) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_token, token.token);
    await prefs.setString(_environment, token.environment);
    await prefs.setBool(_pending, false);
  }

  static Future<bool> pending() async =>
      (await SharedPreferences.getInstance()).getBool(_pending) ?? false;

  static Future<void> setPending(bool value) async =>
      (await SharedPreferences.getInstance()).setBool(_pending, value);
}

/// Answers to the soft permission sheet, per account. Only a tapped button
/// counts; the sheet is offered again every [interval] up to [maxAsks] times.
class PushPromptStore {
  static const maxAsks = 3;
  static const interval = Duration(days: 3);

  static String _count(String user) => 'push_prompt_v2.$user.count';
  static String _last(String user) => 'push_prompt_v2.$user.last';

  /// How many times this account has answered the sheet.
  static Future<int> count(String user) async =>
      (await SharedPreferences.getInstance()).getInt(_count(user)) ?? 0;

  static Future<bool> due(String user, DateTime now) async {
    final prefs = await SharedPreferences.getInstance();
    final count = prefs.getInt(_count(user)) ?? 0;
    if (count == 0) return true;
    if (count >= maxAsks) return false;
    final last = prefs.getInt(_last(user)) ?? 0;
    return now.millisecondsSinceEpoch - last >= interval.inMilliseconds;
  }

  static Future<void> recordAnswer(String user, DateTime now) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_count(user), (prefs.getInt(_count(user)) ?? 0) + 1);
    await prefs.setInt(_last(user), now.millisecondsSinceEpoch);
  }
}

/// Server side of the device registration (RPCs in
/// supabase/migrations/202612010001_push_notifications.sql).
class PushRegistration {
  const PushRegistration();

  Future<void> register(PushToken token) =>
      SupabaseService.client.rpc('register_push_token', params: {
        'p_token': token.token,
        'p_environment': token.environment
      }).timeout(const Duration(seconds: 15));

  Future<void> unregister(PushToken token) =>
      SupabaseService.client.rpc('unregister_push_token',
          params: {'p_token': token.token}).timeout(const Duration(seconds: 5));

  /// Tells the server what this phone can receive right now ([permission]:
  /// authorized | denied | not_determined | off | register_failed). The RPCs
  /// below may be missing on a backend; callers treat every error as "no".
  Future<void> reportState({required String permission, String? build}) =>
      SupabaseService.client.rpc('report_push_state', params: {
        'p_platform': 'ios',
        'p_permission': permission,
        'p_build': build
      }).timeout(const Duration(seconds: 5));

  /// Asks for a test push to this account's devices:
  /// {ok: true, id, devices} or {ok: false, reason}.
  Future<Map<String, dynamic>> requestTest() async =>
      _json(await SupabaseService.client
          .rpc('request_push_test')
          .timeout(const Duration(seconds: 15)));

  /// {state: pending | accepted | failed | unknown, results: [{status, reason}]}.
  Future<Map<String, dynamic>> testResult(String id) async =>
      _json(await SupabaseService.client.rpc('push_test_result',
          params: {'p_id': id}).timeout(const Duration(seconds: 5)));

  static Map<String, dynamic> _json(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : const {};
}

Future<void>? _pushQueue;

/// Widget tests run each test in its own fake-time zone; a queue future left
/// pending by one test must not block the next.
@visibleForTesting
void resetPushQueueForTesting() => _pushQueue = null;

/// Runs push registration work one task at a time, in call order. A sign-out
/// clean-up therefore always finishes before the next account's registration
/// starts, so it can never delete the new account's token.
Future<T> serializePush<T>(Future<T> Function() task) {
  final previous = _pushQueue;
  final result = previous == null ? task() : previous.then((_) => task());
  _pushQueue = result.then((_) {}, onError: (_) {});
  return result;
}

/// Sign-out / session end / push off: this phone must stop receiving the
/// account's pushes. The install stops accepting pushes at once (native
/// unregister), and the server row is dropped by token, which works even
/// without a session. If the server cannot be reached the drop is retried
/// on a later launch ([retryPendingPushUnregister]). Never throws.
Future<void> unregisterPushDevice(
    {PushChannel? channel,
    PushRegistration registration = const PushRegistration()}) async {
  final push = channel ?? PushChannel.instance;
  if (!push.supported) return;
  await serializePush(() => _unregister(push, registration));
}

Future<void> _unregister(
    PushChannel push, PushRegistration registration) async {
  try {
    // Calls through CallKit stop too; a sign-out never waits on that.
    unawaited(_unregisterVoip(registration));
    final token =
        push.lastToken ?? await push.token() ?? await PushTokenStore.read();
    await push.unregisterDevice();
    if (token == null) return;
    try {
      await registration.unregister(token);
      await PushTokenStore.setPending(false);
    } catch (_) {
      // Keep exactly the token that still has to be dropped, then retry it.
      await PushTokenStore.save(token);
      await PushTokenStore.setPending(true);
    }
  } catch (_) {
    // Sign-out must never fail because of push clean-up.
  }
}

/// The phone's VoIP token (calls through CallKit, "night_owl/calls") stops
/// ringing for the account that signs out. Best effort: the next account to
/// sign in takes the token over anyway.
Future<void> _unregisterVoip(PushRegistration registration) async {
  try {
    final value = await const MethodChannel('night_owl/calls')
        .invokeMethod<Object>('voipToken');
    final token = PushToken.fromMap(value);
    if (token != null) await registration.unregister(token);
  } catch (_) {}
}

/// Finish an unregister that could not reach the server earlier.
Future<void> retryPendingPushUnregister(
    {PushChannel? channel,
    PushRegistration registration = const PushRegistration()}) async {
  final push = channel ?? PushChannel.instance;
  if (!push.supported) return;
  await serializePush(() => _retryPending(registration));
}

Future<void> _retryPending(PushRegistration registration) async {
  try {
    if (!await PushTokenStore.pending()) return;
    final token = await PushTokenStore.read();
    if (token != null) await registration.unregister(token);
    await PushTokenStore.setPending(false);
  } catch (_) {
    // Still offline; tried again next launch.
  }
}

final pushChannelProvider = Provider<PushChannel>((_) => PushChannel.instance);
final pushRegistrationProvider =
    Provider<PushRegistration>((_) => const PushRegistration());
