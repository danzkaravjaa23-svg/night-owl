import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/constants/app_constants.dart';
import 'package:night_owl_ub/features/auth/services/google_native_sign_in.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Object? answer;

  setUp(() {
    calls.clear();
    answer = null;
    messenger.setMockMethodCallHandler(GoogleNativeSignIn.channel,
        (call) async {
      calls.add(call);
      final a = answer;
      if (a is PlatformException) throw a;
      return a;
    });
  });
  tearDown(() =>
      messenger.setMockMethodCallHandler(GoogleNativeSignIn.channel, null));

  GoogleNativeSignIn android() => GoogleNativeSignIn(isAndroid: () => true);

  test('asks Android for an ID token for the web client, with the nonce',
      () async {
    answer = {'status': 'ok', 'idToken': 'token-1'};
    final result =
        await android().signIn(serverClientId: 'web-client', nonce: 'hashed');
    expect(result.status, GoogleNativeStatus.signedIn);
    expect(result.idToken, 'token-1');
    expect(calls.single.method, 'signIn');
    expect(calls.single.arguments,
        {'serverClientId': 'web-client', 'nonce': 'hashed'});
  });

  test('closing the account sheet is a cancel, not an error', () async {
    answer = {'status': 'cancelled'};
    final result = await android().signIn(serverClientId: 'c', nonce: 'n');
    expect(result.status, GoogleNativeStatus.cancelled);
  });

  test('anything else falls back to the browser sign-in', () async {
    for (final (reply, reason) in [
      (
        <String, Object?>{'status': 'unavailable', 'reason': 'no_credential'},
        'no_credential'
      ),
      (<String, Object?>{'status': 'ok'}, 'no_answer'),
      (PlatformException(code: 'boom'), 'boom'),
      (null, 'no_answer'),
    ]) {
      answer = reply;
      final result = await android().signIn(serverClientId: 'c', nonce: 'n');
      expect(result.status, GoogleNativeStatus.unavailable, reason: reason);
      expect(result.reason, reason);
    }
  });

  test('a build without the channel falls back too', () async {
    messenger.setMockMethodCallHandler(GoogleNativeSignIn.channel, null);
    final result = await android().signIn(serverClientId: 'c', nonce: 'n');
    expect(result.reason, 'no_channel');
  });

  test('iPhone and the web never ask the Android channel', () async {
    final result = await GoogleNativeSignIn(isAndroid: () => false)
        .signIn(serverClientId: 'c', nonce: 'n');
    expect(result.reason, 'platform');
    expect(calls, isEmpty);
  });

  test('no client id means no request', () async {
    final result = await android().signIn(serverClientId: ' ', nonce: 'n');
    expect(result.reason, 'no_client_id');
    expect(calls, isEmpty);
  });

  test('the app asks for the web client that Supabase Google uses', () {
    expect(AppConstants.googleWebClientId,
        endsWith('.apps.googleusercontent.com'));
  });

  test('Android shows the Google account sheet inside the app', () {
    const dir = 'android/app/src/main/kotlin/com/nightowl/ub/night_owl_ub';
    final kotlin = File('$dir/GoogleSignInChannel.kt').readAsStringSync();
    expect(kotlin, contains('CHANNEL = "night_owl/google_sign_in"'));
    expect(kotlin, contains('GetSignInWithGoogleOption.Builder(clientId)'));
    expect(kotlin, contains('setNonce(nonce)'));
    expect(File('$dir/MainActivity.kt').readAsStringSync(),
        contains('GoogleSignInChannel(this).register(messenger)'));
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle,
        contains('androidx.credentials:credentials-play-services-auth'));
    expect(gradle,
        contains('com.google.android.libraries.identity.googleid:googleid'));
    // R8 would otherwise drop the Play services provider found by name.
    expect(File('android/app/proguard-rules.pro').readAsStringSync(),
        contains('-keep class androidx.credentials.playservices.**'));
  });
}
