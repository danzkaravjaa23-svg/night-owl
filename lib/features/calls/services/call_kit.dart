import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/push_service.dart';

/// Something CallKit did with one call (ios/Runner/AppDelegate.swift,
/// NightOwlCalls).
sealed class CallKitEvent {
  final String callId;
  const CallKitEvent(this.callId);

  static CallKitEvent? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! String || id.isEmpty) return null;
    return switch (raw['type']) {
      'incoming' => CallKitIncoming(id,
          caller: raw['caller'] as String? ?? '',
          callerId: raw['callerId'] as String? ?? '',
          video: raw['video'] == true),
      'answer' => CallKitAnswered(id),
      'end' => CallKitEnded(id, answered: raw['answered'] == true),
      'mute' => CallKitMuted(id, muted: raw['muted'] == true),
      _ => null,
    };
  }
}

/// The system call screen is ringing for this call.
class CallKitIncoming extends CallKitEvent {
  final String caller, callerId;
  final bool video;
  const CallKitIncoming(super.callId,
      {required this.caller, required this.callerId, required this.video});
}

/// Answered on the system call screen; CallKit's audio is ready.
class CallKitAnswered extends CallKitEvent {
  const CallKitAnswered(super.callId);
}

/// Declined ([answered] false) or hung up on the system call screen.
class CallKitEnded extends CallKitEvent {
  final bool answered;
  const CallKitEnded(super.callId, {required this.answered});
}

class CallKitMuted extends CallKitEvent {
  final bool muted;
  const CallKitMuted(super.callId, {required this.muted});
}

/// Bridge to iOS CallKit and PushKit ("night_owl/calls"). Elsewhere every
/// call is a harmless no-op and nothing is ever reported.
class CallKitChannel {
  static const channel = MethodChannel('night_owl/calls');
  static final CallKitChannel instance = CallKitChannel._();

  final _events = StreamController<CallKitEvent>.broadcast();
  final _tokens = StreamController<PushToken>.broadcast();
  final _waiting = <String, List<Completer<bool>>>{};
  bool _listening = false;

  /// Calls the system call screen is showing now.
  final reported = <String>{};

  CallKitChannel._();
  @visibleForTesting
  CallKitChannel.forTesting();

  bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  Stream<CallKitEvent> get events {
    _listen();
    return _events.stream;
  }

  /// New VoIP tokens (the first one comes from [voipToken]).
  Stream<PushToken> get voipTokens {
    _listen();
    return _tokens.stream;
  }

  void _listen() {
    if (_listening || !supported) return;
    _listening = true;
    channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onEvent':
          final event = CallKitEvent.fromMap(call.arguments);
          if (event != null) add(event);
        case 'onVoipToken':
          final token = PushToken.fromMap(call.arguments);
          if (token != null) _tokens.add(token);
      }
      return null;
    });
    // Events from before Dart listened: a cold start from a call.
    unawaited(_call<List<Object?>>('takeEvents').then((events) {
      for (final raw in events ?? const <Object?>[]) {
        final event = CallKitEvent.fromMap(raw);
        if (event != null) add(event);
      }
    }));
  }

  /// Delivers one event (the native side, or a test).
  @visibleForTesting
  void add(CallKitEvent event) {
    switch (event) {
      case CallKitIncoming(:final callId):
        reported.add(callId);
        for (final waiter in _waiting.remove(callId) ?? const []) {
          if (!waiter.isCompleted) waiter.complete(true);
        }
      case CallKitEnded(:final callId):
        reported.remove(callId);
      default:
        break;
    }
    _events.add(event);
  }

  /// True once the system screen rings for [callId], false after [timeout].
  Future<bool> waitForReport(String callId, Duration timeout) {
    if (reported.contains(callId)) return Future.value(true);
    final waiter = Completer<bool>();
    _waiting.putIfAbsent(callId, () => []).add(waiter);
    return waiter.future.timeout(timeout, onTimeout: () {
      _waiting[callId]?.remove(waiter);
      if (_waiting[callId]?.isEmpty ?? false) _waiting.remove(callId);
      return false;
    });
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

  Future<PushToken?> voipToken() async {
    _listen();
    return PushToken.fromMap(await _call<Object>('voipToken'));
  }

  /// Takes the system call screen down: [reason] is 'remote', 'unanswered',
  /// 'answeredElsewhere', 'declinedElsewhere' or 'failed'.
  Future<void> end(String callId, {String reason = 'remote'}) async {
    if (!reported.remove(callId)) return;
    await _call<void>('end', {'id': callId, 'reason': reason});
  }
}

final callKitProvider =
    Provider<CallKitChannel>((_) => CallKitChannel.instance);
