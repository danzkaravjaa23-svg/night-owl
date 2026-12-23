import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/constants/avatar_presets.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../core/widgets/dark_system_ui.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/night_city.dart';
import '../../../core/widgets/night_owl_brand.dart';
import '../../../core/l10n/tr.dart';
import '../../../core/widgets/language_button.dart';

/// The three pages a new person sees first: the places, the people, and what
/// the app asks for. One night city lies behind all of them.
class OnboardingScreen extends StatefulWidget {
  final int slide;
  const OnboardingScreen({super.key, required this.slide});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  static List<String> get _titles => [
    tr('Оройн\nгазраа ол'),
    tr('Мөчөө\nхуваалц'),
    tr('Сонголт\nтаных'),
  ];
  static List<String> get _texts => [
    tr('Улаанбаатарын бар, клуб, караоке, рестораныг газрын зураг дээрээс харж, дуртайгаа хадгалаарай.'),
    tr('Зураг, бичлэг, story нийтэлж, найзуудтайгаа чатлаж, дуут болон видео дуудлагаар ойр байгаарай.'),
    tr('Эдгээр зөвшөөрлийг зөвхөн хэрэг болсон үед хүснэ. Үгүй гэсэн ч аппаа үргэлжлүүлэн ашиглаж болно.'),
  ];

  static int _index(int slide) => slide.clamp(1, _titles.length) - 1;

  late int _page = _index(widget.slide);
  late final _pages = PageController(initialPage: _page);

  @override
  void didUpdateWidget(OnboardingScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final page = _index(widget.slide);
    if (oldWidget.slide != widget.slide && page != _page) _pages.jumpToPage(page);
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _show(int page) {
    if (AppMotion.reduced(context)) {
      _pages.jumpToPage(page);
    } else {
      _pages.animateToPage(page,
          duration: const Duration(milliseconds: 520),
          curve: Curves.easeInOutCubic);
    }
  }

  void _turned(int page) {
    setState(() => _page = page);
    // The browser's own Back goes by the address.
    if (kIsWeb && page != _index(widget.slide)) {
      context.go('${AppRoutes.onboarding}?slide=${page + 1}');
    }
  }

  Future<void> _finish() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('onboarded', true);
    // Location, camera and microphone are asked for where they are used, push
    // after signing in (PushNotificationsListener).
    if (mounted) context.go(AppRoutes.authLanding);
  }

  @override
  Widget build(BuildContext context) {
    final last = _page == _titles.length - 1;
    return DarkSystemUi(
      // As in MainShell: go_router asks the listener, Android's back gesture
      // looks at the scope.
      child: BackButtonListener(
        onBackButtonPressed: () async {
          if (_page == 0) return false;
          _show(_page - 1);
          return true;
        },
        child: PopScope(
          canPop: _page == 0,
          child: Scaffold(
            backgroundColor: AppColors.bgBaseDark,
            body: AnimatedBuilder(
              animation: _pages,
              builder: (context, foreground) {
                final page = _pages.hasClients && _pages.position.haveDimensions
                    ? _pages.page!
                    : _page.toDouble();
                return Stack(children: [
                  Positioned.fill(
                    child: NightCity(
                      pan: page / (_titles.length - 1),
                      dim: page.clamp(0.0, 1.0),
                      pins: [
                        CityPin(const Offset(716, 417), 140, Icons.local_bar_rounded,
                            tr('Бар')),
                        CityPin(const Offset(842, 414), 238, Icons.mic_rounded,
                            tr('Караоке')),
                        CityPin(const Offset(954, 405), 156,
                            Icons.headphones_rounded, tr('Клуб')),
                      ],
                      pinOpacity: 1 - page * 2,
                    ),
                  ),
                  SafeArea(
                    child: Column(children: [
                      _TopBar(
                          page: page, count: _titles.length, onSkip: _finish),
                      Expanded(child: foreground!),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(AppSpacing.page,
                            AppSpacing.x6, AppSpacing.page, AppSpacing.x5),
                        child: GradientButton(
                          label: last ? tr('Эхлэх') : tr('Үргэлжлүүлэх'),
                          onPressed: last ? _finish : () => _show(_page + 1),
                          trailing: const Icon(Icons.arrow_forward_rounded,
                              color: Colors.white, size: 19),
                        ),
                      ),
                    ]),
                  ),
                ]);
              },
              child: PageView(
                controller: _pages,
                onPageChanged: _turned,
                children: [
                  for (final (i, (art, room)) in const <(Widget, double)>[
                    (SizedBox(), 170),
                    (_FriendsArt(), 170),
                    (_ChoiceArt(), 270), // its words must stay readable
                  ].indexed)
                    _Slide(
                        art: art,
                        room: room,
                        title: _titles[i],
                        text: _texts[i]),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Progress like the bars of a story, the brand, and the way out.
class _TopBar extends StatelessWidget {
  final double page;
  final int count;
  final VoidCallback onSkip;
  const _TopBar(
      {required this.page, required this.count, required this.onSkip});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.page, AppSpacing.x3, AppSpacing.x3, 0),
        child: Column(children: [
          Semantics(
            liveRegion: true,
            label: tr('Танилцуулга, {0}-ын {1}', [count, page.round() + 1]),
            excludeSemantics: true,
            child: Padding(
              padding: const EdgeInsets.only(right: AppSpacing.x2),
              child: Row(children: [
                for (var i = 0; i < count; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: AppRadii.pillR,
                      child: LinearProgressIndicator(
                        value: (page - i + 1).clamp(0.0, 1.0),
                        minHeight: 3,
                        color: Colors.white,
                        backgroundColor: Colors.white.withValues(alpha: .26),
                      ),
                    ),
                  ),
                ],
              ]),
            ),
          ),
          Row(children: [
            const Expanded(
                child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: NightOwlBrand(size: 28, onDark: true))),
            // Nothing is left to skip on the last page.
            Opacity(
              opacity: (count - 1 - page).clamp(0.0, 1.0),
              child: IgnorePointer(
                ignoring: page > count - 1.5,
                child: TextButton(
                  onPressed: onSkip,
                  style: TextButton.styleFrom(
                      foregroundColor: AppColors.textPrimaryDark),
                  child: Text(tr('Алгасах')),
                ),
              ),
            ),
            const LanguageButton(),
          ]),
        ]),
      );
}

/// Art above, words below. Scrolls when large text needs the room.
class _Slide extends StatelessWidget {
  final Widget art;

  /// The art takes what the words leave, and shrinks to this height before the
  /// page starts to scroll.
  final double room;
  final String title, text;
  const _Slide(
      {required this.art,
      required this.room,
      required this.title,
      required this.text});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight),
            child: IntrinsicHeight(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Stack(children: [
                      SizedBox(
                          width: double.infinity,
                          // A little more for large text, or it gets smaller.
                          height: room *
                              (MediaQuery.textScalerOf(context).scale(16) / 16)
                                  .clamp(1.0, 1.15)),
                      Positioned.fill(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.page,
                              vertical: AppSpacing.x4),
                          child: FittedBox(child: art),
                        ),
                      ),
                    ]),
                  ),
                  NightCityWords(
                    child: Padding(
                      padding: AppSpacing.pageH,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(title,
                              textScaler: MediaQuery.textScalerOf(context)
                                  .clamp(maxScaleFactor: 1.3),
                              style: AppTextStyles.displayLg.copyWith(
                                  color: AppColors.textPrimaryDark,
                                  height: 1.1)),
                          const SizedBox(height: AppSpacing.x3),
                          Text(text,
                              style: AppTextStyles.bodyLg.copyWith(
                                  color: AppColors.textSecondaryDark,
                                  height: 1.5)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
}

/// A photo, a few stories and a talk about tonight, told by the owls people
/// can choose as their picture.
class _FriendsArt extends StatelessWidget {
  const _FriendsArt();

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: SizedBox(
          width: 348,
          height: 330,
          child: Stack(clipBehavior: Clip.none, children: [
            Positioned(
                left: 6,
                top: 26,
                child: Transform.rotate(angle: -.075, child: const _Photo())),
            const Positioned(right: 74, top: 6, child: _Story(1, 78)),
            const Positioned(right: 4, top: 58, child: _Story(0, 62)),
            const Positioned(right: 82, top: 104, child: _Story(3, 54)),
            Positioned(
                right: 34, top: 196, child: _Bubble(tr('Өнөө орой хаашаа вэ?'))),
            Positioned(
                right: 0,
                top: 252,
                child: _Bubble(tr('Караоке орцгооё'), mine: true)),
          ]),
        ),
      );
}

class _Photo extends StatelessWidget {
  const _Photo();

  @override
  Widget build(BuildContext context) => Container(
        width: 176,
        height: 236,
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: AppRadii.lgR,
          boxShadow: const [
            BoxShadow(
                color: Colors.black54, blurRadius: 34, offset: Offset(0, 16))
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.lg - 5),
          child: Stack(fit: StackFit.expand, children: [
            // The lit temple between the towers, close up.
            Transform.scale(
              scale: 2.6,
              alignment: const Alignment(1, .5),
              child: const Image(
                  image: NightCity.image,
                  fit: BoxFit.cover,
                  alignment: Alignment.centerRight,
                  isAntiAlias: true),
            ),
            const DecoratedBox(
                decoration: BoxDecoration(
                    gradient: LinearGradient(
                        begin: Alignment.center,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Colors.black54]))),
            Positioned(
              left: 12,
              bottom: 11,
              child: Row(children: [
                const Icon(AppIcons.likeActive,
                    color: AppColors.likeOnMedia, size: 24),
                const SizedBox(width: AppSpacing.x3),
                Icon(AppIcons.comment,
                    color: Colors.white.withValues(alpha: .92), size: 22),
              ]),
            ),
          ]),
        ),
      );
}

class _Story extends StatelessWidget {
  final int owl;
  final double size;
  const _Story(this.owl, this.size);

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        padding: const EdgeInsets.all(3),
        decoration: const BoxDecoration(
            shape: BoxShape.circle, color: AppColors.neonCyanDark),
        child: Container(
          padding: const EdgeInsets.all(2.5),
          decoration: const BoxDecoration(
              shape: BoxShape.circle, color: AppColors.bgBaseDark),
          child: ClipOval(
              child: Image.asset(NightOwlAvatars.all[owl].assetPath,
                  fit: BoxFit.cover)),
        ),
      );
}

class _Bubble extends StatelessWidget {
  final String text;
  final bool mine;
  const _Bubble(this.text, {this.mine = false});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
        decoration: BoxDecoration(
          color: mine ? AppColors.accentStart : Colors.white,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(AppRadii.lg),
            topRight: const Radius.circular(AppRadii.lg),
            bottomLeft: Radius.circular(mine ? AppRadii.lg : AppSpacing.x1),
            bottomRight: Radius.circular(mine ? AppSpacing.x1 : AppRadii.lg),
          ),
          boxShadow: const [
            BoxShadow(
                color: Colors.black38, blurRadius: 20, offset: Offset(0, 8))
          ],
        ),
        child: Text(text,
            textScaler: TextScaler.noScaling,
            style: AppTextStyles.labelLg.copyWith(
                color: mine ? Colors.white : AppColors.textPrimaryLight)),
      );
}

/// What the app may ask for, and why.
class _ChoiceArt extends StatelessWidget {
  const _ChoiceArt();

  static List<(IconData, String, String)> get _rows => [
    (AppIcons.venueActive, tr('Байршил'), tr('Ойр байгаа газруудыг харахад')),
    (
      Icons.photo_camera_rounded,
      tr('Камер, микрофон'),
      tr('Story, Live, дуудлага хийхэд')
    ),
    (Icons.photo_library_rounded, tr('Зураг##Photos'), tr('Зөвхөн таны сонгосныг авна')),
  ];

  @override
  Widget build(BuildContext context) {
    final scaler =
        MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.2);
    return SizedBox(
        width: 344,
        child: Stack(clipBehavior: Clip.none, children: [
          Container(
            margin: const EdgeInsets.only(top: 58),
            padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.x5, vertical: AppSpacing.x3),
            decoration: BoxDecoration(
              color: AppColors.bgElevatedDark.withValues(alpha: .94),
              borderRadius: AppRadii.lgR,
              boxShadow: const [
                BoxShadow(
                    color: Colors.black54, blurRadius: 34, offset: Offset(0, 16))
              ],
            ),
            child: Column(children: [
              for (final (icon, name, reason) in _rows)
                MergeSemantics(
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(vertical: AppSpacing.x3),
                    child: Row(children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppColors.bgSurfaceDark),
                        child: Icon(icon,
                            size: 21, color: AppColors.accentTextDark),
                      ),
                      const SizedBox(width: AppSpacing.x4),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(name,
                                textScaler: scaler,
                                style: AppTextStyles.title.copyWith(
                                    color: AppColors.textPrimaryDark)),
                            const SizedBox(height: 2),
                            Text(reason,
                                textScaler: scaler,
                                style: AppTextStyles.bodySm.copyWith(
                                    color: AppColors.textSecondaryDark)),
                          ],
                        ),
                      ),
                    ]),
                  ),
                ),
            ]),
          ),
          // The owl looks over the edge of the card.
          const Positioned(
              right: 26,
              top: 0,
              child: ClipRect(
                  child: Align(
                      alignment: Alignment.topCenter,
                      heightFactor: .72,
                      child: NightOwlMark(size: 82)))),
        ]));
  }
}
