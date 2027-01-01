import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/widgets/network_video.dart';
import 'package:night_owl_ub/core/widgets/video_view_io.dart';

void main() {
  testWidgets('holding a post video plays it at 2x, a tap stays the post\'s',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
        home: Center(
            child: SizedBox(
                width: 300,
                height: 375,
                child: GestureDetector(
                    onTap: () => taps++,
                    child: const NetworkVideo(
                        url: 'https://media.test/clip.mp4',
                        autoplay: true,
                        cover: true,
                        showControls: false,
                        showPlayBadge: false))))));
    double speed() =>
        tester.widget<VideoView>(find.byType(VideoView)).speed!.value;
    expect(speed(), 1);

    // Beside the middle: a test has no player, and a video that failed has the
    // button to try again there.
    const beside = Offset(300, 200);
    final gesture = await tester.startGesture(beside);
    await tester.pump(const Duration(milliseconds: 700));
    expect(speed(), 2);
    expect(find.byKey(const ValueKey('video-speed-pill')), findsOneWidget);
    await gesture.up();
    await tester.pump();
    expect(speed(), 1);
    expect(find.byKey(const ValueKey('video-speed-pill')), findsNothing);
    expect(taps, 0, reason: 'a held press is not a tap on the post');

    await tester.tapAt(beside);
    await tester.pump(const Duration(milliseconds: 300));
    expect(taps, 1);
    expect(speed(), 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
