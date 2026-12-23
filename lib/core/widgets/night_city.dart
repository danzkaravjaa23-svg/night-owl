import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_radii.dart';
import '../theme/app_text_styles.dart';
import 'app_motion.dart';

/// A sign that stands on a building of [NightCity] and moves with the city.
class CityPin {
  /// The point it stands on, in pixels of the picture.
  final Offset at;

  /// How far above that point its label hangs, also in pixels of the picture.
  final double lift;
  final IconData icon;
  final String label;
  const CityPin(this.at, this.lift, this.icon, this.label);
}

/// Ulaanbaatar at night, behind the intro and the sign-in page. Dark in both
/// themes. [pan] moves the camera from the TV tower (0) to the moon (1), so the
/// pages read as one evening.
class NightCity extends StatefulWidget {
  final double pan;

  /// Share of the height the picture takes, from the top edge.
  final double share;

  /// How far the city steps back behind something in front of it, 0 to 1.
  final double dim;
  final List<CityPin> pins;
  final double pinOpacity;
  const NightCity(
      {super.key,
      this.pan = 1,
      this.share = .68,
      this.dim = 0,
      this.pins = const [],
      this.pinOpacity = 1});

  static const image = AssetImage('assets/images/tonight_city.png');
  static const _size = Size(1344, 752);

  /// Off in widget tests: a sky that never rests never settles.
  @visibleForTesting
  static bool ambient = true;

  @override
  State<NightCity> createState() => _NightCityState();
}

class _NightCityState extends State<NightCity>
    with SingleTickerProviderStateMixin {
  late final _sky =
      AnimationController(vsync: this, duration: const Duration(seconds: 12));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (NightCity.ambient && !AppMotion.reduced(context)) {
      _sky.repeat();
    } else {
      _sky.stop();
      _sky.value = 0;
    }
  }

  @override
  void dispose() {
    _sky.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: LayoutBuilder(builder: (context, box) {
          final scale = math.max(
              box.maxHeight * widget.share / NightCity._size.height,
              box.maxWidth / NightCity._size.width);
          final size = NightCity._size * scale;
          // The left third of the picture is empty sky: the camera starts
          // where the city does.
          final last = size.width - box.maxWidth;
          final left = last * (.68 + .32 * widget.pan.clamp(0.0, 1.0));
          return Stack(clipBehavior: Clip.hardEdge, children: [
            Positioned(
              left: -left,
              top: 0,
              width: size.width,
              height: size.height,
              child: Stack(clipBehavior: Clip.none, children: [
                const Positioned.fill(
                    child: RepaintBoundary(
                        child: Image(
                            image: NightCity.image,
                            fit: BoxFit.fill,
                            filterQuality: FilterQuality.medium,
                            excludeFromSemantics: true))),
                Positioned.fill(
                    child: RepaintBoundary(
                        child: CustomPaint(painter: _SkyPainter(_sky)))),
                if (widget.dim > 0)
                  Positioned.fill(
                      child: ColoredBox(
                          color: AppColors.bgBaseDark
                              .withValues(alpha: .55 * widget.dim))),
                if (widget.pinOpacity > 0)
                  for (final (i, pin) in widget.pins.indexed)
                    Positioned(
                      left: pin.at.dx * scale,
                      top: (pin.at.dy - pin.lift) * scale,
                      child: FractionalTranslation(
                        translation: const Offset(-.5, 0),
                        child: Opacity(
                            opacity: widget.pinOpacity.clamp(0.0, 1.0),
                            child: AppEntrance(
                                index: i + 1,
                                child: _PinSign(pin, pin.lift * scale))),
                      ),
                    ),
              ]),
            ),
            // Quiet under the status bar, and gone before the words begin.
            Positioned.fill(
              bottom: null,
              child: SizedBox(
                height: size.height + 1,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0, .2, .6, .86, 1],
                        colors: [
                          for (final alpha in const [.5, 0.0, 0.0, .82, 1.0])
                            AppColors.bgBaseDark.withValues(alpha: alpha)
                        ]),
                  ),
                ),
              ),
            ),
          ]);
        }),
      );
}

/// Night behind words that stand over [NightCity]: unseen where the picture has
/// already faded, needed where large text climbs onto the city.
class NightCityWords extends StatelessWidget {
  final Widget child;
  const NightCityWords({super.key, required this.child});

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0, .3, 1],
              colors: [
                for (final alpha in const [0.0, .72, .72])
                  AppColors.bgBaseDark.withValues(alpha: alpha)
              ]),
        ),
        child: child,
      );
}

class _PinSign extends StatelessWidget {
  final CityPin pin;
  final double height;
  const _PinSign(this.pin, this.height);

  static const _light = Color(0xFFFFCF94);

  @override
  Widget build(BuildContext context) => SizedBox(
        height: height,
        child: Column(children: [
          Container(
            padding: const EdgeInsets.fromLTRB(10, 7, 13, 7),
            decoration: BoxDecoration(
              color: AppColors.bgBaseDark.withValues(alpha: .78),
              borderRadius: AppRadii.pillR,
              border: Border.all(color: Colors.white.withValues(alpha: .16)),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(pin.icon, size: 16, color: _light),
              const SizedBox(width: 6),
              Text(pin.label,
                  textScaler: MediaQuery.textScalerOf(context)
                      .clamp(maxScaleFactor: 1.2),
                  style: AppTextStyles.btnSm
                      .copyWith(color: AppColors.textPrimaryDark)),
            ]),
          ),
          Expanded(
            child: Container(
              width: 1.2,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.white.withValues(alpha: .16), _light]),
              ),
            ),
          ),
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: _light,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                    color: _light.withValues(alpha: .55),
                    blurRadius: 12,
                    spreadRadius: 3)
              ],
            ),
          ),
        ]),
      );
}

/// Stars that twinkle, and one that falls every twelve seconds. At rest it is
/// a still, starry sky.
class _SkyPainter extends CustomPainter {
  final Animation<double> loop;
  _SkyPainter(this.loop) : super(repaint: loop);

  static final _stars = () {
    final random = math.Random(8);
    return [
      for (var i = 0; i < 90; i++)
        (
          x: random.nextDouble(),
          y: math.pow(random.nextDouble(), 1.4) * .4,
          r: .45 + random.nextDouble() * .75,
          light: .25 + random.nextDouble() * .6,
          phase: random.nextDouble()
        )
    ];
  }();

  @override
  void paint(Canvas canvas, Size size) {
    final star = Paint()..color = Colors.white;
    for (final s in _stars) {
      final twinkle =
          .72 + .28 * math.cos((loop.value * 4 + s.phase) * 2 * math.pi);
      // Fainter toward the light of the city.
      star.color = Colors.white
          .withValues(alpha: s.light * twinkle * (1 - s.y / .46));
      canvas.drawCircle(
          Offset(s.x * size.width, s.y * size.height), s.r, star);
    }
    final t = (loop.value - .2) / .07;
    if (t <= 0 || t >= 1) return;
    final head = // between the top bar and the roofs, left of the moon
        Offset(size.width * (.8 - .18 * t), size.height * (.17 + .11 * t));
    final tail = head + Offset(size.width * .07, -size.height * .043);
    canvas.drawLine(
        head,
        tail,
        Paint()
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round
          ..shader = LinearGradient(colors: [
            Colors.white.withValues(alpha: math.sin(math.pi * t)),
            Colors.white.withValues(alpha: 0)
          ], begin: Alignment.bottomLeft, end: Alignment.topRight)
              .createShader(Rect.fromPoints(head, tail)));
  }

  @override
  bool shouldRepaint(_SkyPainter old) => false;
}
