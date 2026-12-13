import 'dart:io';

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

  test('asks iOS to put a filter on the camera track, or take it off',
      () async {
    final filters = CallVideoFilters(isIOS: () => true);
    expect(await filters.apply('track-1', 'glam'), isTrue);
    expect(await filters.apply('track-1', ''), isTrue);
    expect(calls.map((c) => '${c.method} ${c.arguments}'), [
      'set {trackId: track-1, filter: glam}',
      'set {trackId: track-1, filter: }',
    ]);
  });

  test('a camera track iOS does not know is reported, not assumed', () async {
    answer = false;
    expect(await CallVideoFilters(isIOS: () => true).apply('gone', 'warm'),
        isFalse);
  });

  test('other platforms offer no filters and never call the channel', () async {
    final filters = CallVideoFilters(isIOS: () => false);
    expect(filters.supported, isFalse);
    expect(await filters.apply('track-1', 'glam'), isFalse);
    expect(calls, isEmpty);
  });

  test('a failing channel means the plain picture, not an error', () async {
    messenger.setMockMethodCallHandler(CallVideoFilters.channel,
        (_) async => throw PlatformException(code: 'boom'));
    expect(await CallVideoFilters(isIOS: () => true).apply('track-1', 'glam'),
        isFalse);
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
