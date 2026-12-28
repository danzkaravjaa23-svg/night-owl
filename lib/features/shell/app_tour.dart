import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n/tr.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_radii.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/widgets/app_motion.dart';
import '../../core/widgets/owl_loading.dart';

/// The owl is showing somebody around: after a new account was made, or when
/// asked for in the settings.
final tourProvider = StateProvider<bool>((_) => false);

/// What the owl points at. Each key stands on one part of the feed or the dock.
abstract final class TourSpot {
  static final stories = GlobalKey(), reels = GlobalKey();
  static final create = GlobalKey(), places = GlobalKey();
  static final messages = GlobalKey(), profile = GlobalKey();
}

/// A short tour of the app over the feed: one part stays bright, the rest goes
/// dark, and the owl says what it is for. A tap anywhere goes on.
class AppTour extends ConsumerStatefulWidget {
  const AppTour({super.key});
  @override
  ConsumerState<AppTour> createState() => _AppTourState();
}

class _AppTourState extends ConsumerState<AppTour> with WidgetsBindingObserver {
  static List<(GlobalKey?, String, String)> get _steps => [
        (
          null,
          tr('Сайн уу! Тавтай морил'),
          tr('Би Night Owl-ийн шар шувуу. Аппаа хамт нэг тойроод үзье, ердөө хагас минут.')
        ),
        (
          TourSpot.stories,
          'Story, live',
          tr('Дугуй дээр дарж найзуудынхаа story, live-ийг үзнэ. Өөрийнхөө дугуй дээр дарж story оруулна.')
        ),
        (
          TourSpot.reels,
          tr('Богино видео'),
          tr('Танд таалагдах видеог сонгож харуулна. Дээш гүйлгээд дараагийнхыг нь үзээрэй.')
        ),
        (
          TourSpot.places,
          tr('Газрууд'),
          tr('Ойрын клуб, бар, караоке газрын зурагтайгаа энд байна.')
        ),
        (
          TourSpot.create,
          tr('Шинээр үүсгэх'),
          tr('Пост, story, богино видео, live-аа эндээс эхлүүлнэ.')
        ),
        (
          TourSpot.messages,
          tr('Мессеж'),
          tr('Найзуудтайгаа чатлаж, дуут болон видео дуудлага хийнэ.')
        ),
        (
          TourSpot.profile,
          tr('Профайл'),
          tr('Таны зураг, найзууд, тохиргоо. Намайг дахин дуудах бол Тохиргоо › Заавар үзэх.')
        ),
      ];

  int _step = 0;
  Rect? _hole;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Two of the parts go away with the feed as it is scrolled.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final feed = TourSpot.stories.currentContext;
      if (feed != null) Scrollable.maybeOf(feed)?.position.jumpTo(0);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() => _look();

  void _look() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _hole = _place(_steps[_step].$1));
      });

  /// Where [spot] is on this layer; null when it is not on the screen.
  Rect? _place(GlobalKey? spot) {
    final box = spot?.currentContext?.findRenderObject();
    final here = context.findRenderObject();
    if (box is! RenderBox || here is! RenderBox || !box.hasSize) return null;
    final seen = (box.localToGlobal(Offset.zero, ancestor: here) & box.size)
        .inflate(4)
        .intersect(Offset.zero & here.size);
    return seen.isEmpty ? null : seen;
  }

  void _next() {
    var step = _step + 1;
    // A wide screen has no dock: what is not there is not talked about.
    while (step < _steps.length && _place(_steps[step].$1) == null) {
      step++;
    }
    if (step >= _steps.length) return _done();
    setState(() {
      _step = step;
      _hole = _place(_steps[step].$1);
    });
  }

  void _done() => ref.read(tourProvider.notifier).state = false;

  @override
  Widget build(BuildContext context) {
    final (_, title, text) = _steps[_step];
    final hole = _hole;
    final last = _step == _steps.length - 1;
    final card = Material(
        color: AppColors.bgElevated,
        borderRadius: AppRadii.lgR,
        child: Padding(
            padding: const EdgeInsets.fromLTRB(
                AppSpacing.x4, AppSpacing.x4, AppSpacing.x4, AppSpacing.x2),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              // Large words scroll; the buttons under them stay in sight.
              Flexible(
                child: SingleChildScrollView(
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        OwlEmotion(
                            mood: _step == 0 || last
                                ? OwlMood.wink
                                : OwlMood.happy,
                            size: 56),
                        const SizedBox(width: AppSpacing.x3),
                        Expanded(
                            child: Semantics(
                                liveRegion: true,
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(title, style: AppTextStyles.title),
                                      const SizedBox(height: AppSpacing.x1),
                                      Text(text,
                                          style: AppTextStyles.bodyMd.copyWith(
                                              color: AppColors.textSecondary,
                                              height: 1.4)),
                                    ]))),
                      ]),
                ),
              ),
              const SizedBox(height: AppSpacing.x3),
              ExcludeSemantics(
                  child: ClipRRect(
                      borderRadius: AppRadii.pillR,
                      child: LinearProgressIndicator(
                          value: (_step + 1) / _steps.length,
                          minHeight: 3,
                          backgroundColor: AppColors.quiet))),
              const SizedBox(height: AppSpacing.x1),
              // Under each other where large text needs it.
              SizedBox(
                width: double.infinity,
                child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TextButton(
                          key: const ValueKey('tour-skip'),
                          onPressed: _done,
                          style: TextButton.styleFrom(
                              minimumSize: const Size(64, 44),
                              foregroundColor: AppColors.textSecondary),
                          child: Text(tr('Алгасах'))),
                      FilledButton(
                          key: const ValueKey('tour-next'),
                          onPressed: _next,
                          style: FilledButton.styleFrom(
                              minimumSize: const Size(96, 44),
                              shape: const StadiumBorder()),
                          child: Text(last ? tr('Ойлголоо') : tr('Дараах'))),
                    ]),
              ),
            ])));
    return BlockSemantics(
        child: GestureDetector(
            // A screen reader has the buttons.
            excludeFromSemantics: true,
            behavior: HitTestBehavior.opaque,
            onTap: _next,
            child: LayoutBuilder(builder: (context, box) {
              final above = hole != null && hole.center.dy > box.maxHeight / 2;
              final safe = MediaQuery.paddingOf(context);
              return Stack(children: [
                Positioned.fill(
                    child: hole == null
                        ? const CustomPaint(painter: _Dark(null))
                        : TweenAnimationBuilder<Rect?>(
                            tween: RectTween(end: hole),
                            duration: AppMotion.duration(
                                context, const Duration(milliseconds: 320)),
                            curve: Curves.easeInOutCubic,
                            builder: (_, at, __) =>
                                CustomPaint(painter: _Dark(at)))),
                Positioned(
                    left: AppSpacing.page,
                    right: AppSpacing.page,
                    top: hole == null || above
                        ? safe.top + 8
                        : math.min(hole.bottom + 14, box.maxHeight - 220),
                    bottom: hole != null && above
                        ? box.maxHeight - hole.top + 14
                        : safe.bottom + 8,
                    child: Align(
                        alignment: hole == null
                            ? Alignment.center
                            : above
                                ? Alignment.bottomCenter
                                : Alignment.topCenter,
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 420),
                            // A tap between the buttons is not a tap on the
                            // dark.
                            child: GestureDetector(
                                excludeFromSemantics: true,
                                onTap: () {},
                                child: card)))),
              ]);
            })));
  }
}

class _Dark extends CustomPainter {
  final Rect? hole;
  const _Dark(this.hole);

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size);
    final hole = this.hole;
    if (hole != null) {
      final round = RRect.fromRectAndRadius(
          hole, Radius.circular(math.min(24, hole.shortestSide / 2)));
      path.addRRect(round);
      canvas.drawRRect(
          round.inflate(1),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3
            ..color = Colors.white);
    }
    canvas.drawPath(path, Paint()..color = const Color(0xC7000000));
  }

  @override
  bool shouldRepaint(_Dark old) => old.hole != hole;
}
