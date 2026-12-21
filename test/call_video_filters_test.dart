import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/features/calls/services/call_video_filters.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Object? answer = true;

  setUp(() {
    calls.clear();
    answer = true;
    messenger.setMockMethodCallHandler(CallVideoFilters.channel, (call) async {
      calls.add(call);
      return answer;
    });
  });
  tearDown(
      () => messenger.setMockMethodCallHandler(CallVideoFilters.channel, null));

  test('asks the phone to put a filter on the camera track, or take it off',
      () async {
    final filters = CallVideoFilters(onPhone: () => true);
    expect(await filters.apply('track-1', 'glam'), isTrue);
    expect(await filters.apply('track-1', ''), isTrue);
    expect(calls.map((c) => '${c.method} ${c.arguments}'), [
      'set {trackId: track-1, filter: glam}',
      'set {trackId: track-1, filter: }',
    ]);
  });

  test('a camera track that is gone is reported, not assumed', () async {
    answer = false;
    expect(await CallVideoFilters(onPhone: () => true).apply('gone', 'warm'),
        isFalse);
  });

  test('both phones offer the filters', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final (platform, offered) in [
      (TargetPlatform.iOS, true),
      (TargetPlatform.android, true),
      (TargetPlatform.windows, false),
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      expect(CallVideoFilters().supported, offered, reason: '$platform');
    }
    debugDefaultTargetPlatformOverride = null;
  });

  test('a browser offers no filters and never calls the channel', () async {
    final filters = CallVideoFilters(onPhone: () => false);
    expect(filters.supported, isFalse);
    expect(await filters.apply('track-1', 'glam'), isFalse);
    expect(calls, isEmpty);
  });

  test('a failing channel means the plain picture, not an error', () async {
    messenger.setMockMethodCallHandler(CallVideoFilters.channel,
        (_) async => throw PlatformException(code: 'boom'));
    expect(await CallVideoFilters(onPhone: () => true).apply('track-1', 'glam'),
        isFalse);
  });

  testWidgets('a camera switch waits for the first picture of the other camera',
      (tester) async {
    final filters = CallVideoFilters(onPhone: () => true);
    var done = false;
    unawaited(filters.nextFrame('track-1').then((_) => done = true));
    await tester.pump();
    expect(calls.map((c) => '${c.method} ${c.arguments}'),
        ['nextFrame {trackId: track-1}']);
    expect(done, isTrue, reason: 'the phone said the picture is there');

    // Where the phone cannot tell (the iPhone so far), a fixed moment.
    messenger.setMockMethodCallHandler(
        CallVideoFilters.channel, (_) async => throw MissingPluginException());
    done = false;
    unawaited(filters.nextFrame('track-1').then((_) => done = true));
    await tester.pump(const Duration(milliseconds: 399));
    expect(done, isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    expect(done, isTrue);

    final android = File('android/app/src/main/kotlin/com/nightowl/ub/'
            'night_owl_ub/CallVideoFilter.kt')
        .readAsStringSync();
    expect(android, contains('"nextFrame" -> nextFrame(trackId, result)'));
  });

  test('the looks offered are exactly the ones Android can draw', () {
    final native =
        File('android/app/src/main/kotlin/com/nightowl/ub/night_owl_ub/'
                'CallVideoFilter.kt')
            .readAsStringSync();
    expect(native, contains('"night_owl/video_filter"'));
    final names = RegExp(r'"(\w+)" to Look\(')
        .allMatches(native)
        .map((m) => m.group(1));
    expect(names, kCallVideoFilters.skip(1).map((f) => f.id));
  });

  test('the looks offered are exactly the ones iOS can draw', () {
    expect(kCallVideoFilters.first.id, '', reason: 'plain comes first');
    expect(kCallVideoFilters[1].id, 'glam', reason: 'soft glam is next');
    final native = File('ios/Runner/NightOwlVideoFilter.m').readAsStringSync();
    final list = RegExp(
            r'\+ \(NSArray<NSString \*> \*\)names \{\s*return @\[(.*?)\];',
            dotAll: true)
        .firstMatch(native)!
        .group(1)!;
    final names = RegExp(r'@"(\w+)"').allMatches(list).map((m) => m.group(1));
    expect(names, kCallVideoFilters.skip(1).map((f) => f.id));
    // Every name is also handled where the picture is drawn.
    for (final filter in kCallVideoFilters.skip(1)) {
      expect(native, contains('isEqualToString:@"${filter.id}"'));
    }
  });

  test('the filter is built into the iOS app and registered', () {
    final project =
        File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
    expect(project, contains('NightOwlVideoFilter.m in Sources'));
    expect(File('ios/Runner/Runner-Bridging-Header.h').readAsStringSync(),
        contains('#import "NightOwlVideoFilter.h"'));
    final swift = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    expect(swift, contains('NightOwlVideoFilter.register(with: registrar)'));
    expect(File('ios/Runner/NightOwlVideoFilter.m').readAsStringSync(),
        contains('@"night_owl/video_filter"'));
  });
}
