import 'package:flutter/material.dart';

/// NightOwl UB — Design tokens
/// Midnight violet palette shared by every app surface.
/// ⚠️ Token НЭРС хэвээр (бүх дэлгэц эдгээрийг уншдаг) — зөвхөн УТГА нь neon болсон.
abstract class AppColors {
  // ─── Deep void (dark theme, default) ───
  static const Color bgBaseDark = Color(0xFF0B0D17); // void black
  static Color get bgBase => isDarkMode ? bgBaseDark : bgBaseLight;
  static const Color bgElevatedDark = Color(0xFF121625);
  static Color get bgElevated => isDarkMode ? bgElevatedDark : bgElevatedLight;
  static const Color bgSurfaceDark = Color(0xFF1B2033);
  static Color get bgSurface => isDarkMode ? bgSurfaceDark : bgSurfaceLight;
  static const Color bgOverlay = Color(0xC00B0D17); // rgba(5,5,5,0.75)

  // Зураас — зөвхөн тусгаарлагч ба үлдсэн цөөн хүрээнд. 2026-12-13-аас
  // сулруулсан: элементийг хүрээ биш өнгөний ялгаа, зөөлөн сүүдэр ялгана.
  static const Color hairlineDark = Color(0x14FFFFFF); // rgba(255,255,255,0.08)
  static Color get hairline => isDarkMode ? hairlineDark : hairlineLight;
  static const Color hairline2Dark =
      Color(0x1CFFFFFF); // rgba(255,255,255,0.11)
  static Color get hairline2 => isDarkMode ? hairline2Dark : hairline2Light;

  // Text — cool white / steel
  static const Color textPrimaryDark = Color(0xFFF5F5FC);
  static Color get textPrimary =>
      isDarkMode ? textPrimaryDark : textPrimaryLight;
  static const Color textSecondaryDark = Color(0xFFB2B8CE);
  static Color get textSecondary =>
      isDarkMode ? textSecondaryDark : textSecondaryLight;
  // WCAG AA (4.5:1) хангахаар цайруулсан — 10–11px жижиг шошгонд уншигдана.
  static const Color textTertiaryDark = Color(0xFF8993AE);
  static Color get textTertiary =>
      isDarkMode ? textTertiaryDark : textTertiaryLight;
  static const Color textMonoDark = Color(0xFF9FB6C2);
  static Color get textMono => isDarkMode ? textMonoDark : textSecondaryLight;

  // ─── Electric cyan (active / selected / focus — "silver" нэрээр) ───
  // Хуучин "silver" токенуудыг neon cyan болгосон тул nav-active, брэнд гялбаа cyan болно.
  static const Color silverNeon = Color(0xFFB6A4FF); // neon cyan (active)
  static Color get silver => isDarkMode ? silverNeon : neonCyanLight;
  static const Color silverLight = Color(0xFFE4DCFF);
  static const Color silverDark = Color(0xFF9680EA);
  static const Color steel = Color(0xFF6350AC); // deep cyan

  // Дөт хандалт (шинэ alias — нэмэлт, аюулгүй)
  static const Color neonCyanDark = Color(0xFFB6A4FF);
  static const Color neonCyanLight =
      Color(0xFF6550AD); // цайвар дэвсгэр дээр AA
  static Color get neonCyan => isDarkMode ? neonCyanDark : neonCyanLight;

  /// Accent for TEXT and ICONS on app surfaces (Night #B6A4FF, Day #6550AD) —
  /// AA contrast on bgBase/bgSurface/bgElevated in both themes.
  /// [accentStart] #7654D6 is a FILL colour, meant for white text on top.
  static Color get accentText => isDarkMode ? accentTextDark : accentTextLight;

  /// [accentText]-ийн горим бүрийн утга — theme зэрэг горимоос хамааралгүй
  /// газарт (AppTheme) шууд хэрэглэнэ.
  static const Color accentTextDark = neonCyanDark;
  static const Color accentTextLight = neonCyanLight;

  static const Color magenta = Color(0xFFA78BFA);
  static const Color limeDark = Color(0xFF6EE7B7);
  static const Color limeLight = Color(0xFF17734F); // цайвар дэвсгэр дээр AA
  static Color get lime => isDarkMode ? limeDark : limeLight;
  static const Color amber = Color(0xFFFFB020);
  static const Color orange = Color(0xFFFF6A2B);

  // ─── Primary accent (magenta/purple — primary action, like, badge, pin) ───
  // Цагаан текст уншигдахуйц гүн magenta-purple.
  static const Color accentStart =
      Color(0xFF7654D6); // vivid magenta (primary/solid)
  static const Color accentMid = Color(0xFF6944C6); // purple (gradient mid)
  static const Color accentEnd = Color(0xFF6745C1); // pink (gradient end)
  static const Color accentPurple =
      Color(0xFF7654D6); // selected reference violet

  // ─── Үйлдлийн семантик өнгө — апп даяар НЭГ өнгө ───
  // (Өмнө нь feed / reels / story viewer гурав өөр өнгөөр зүрх будаж байсан.)
  // Шөнө: харанхуй карт дээр тод лаванда (#B6A4FF); Өдөр: өмнөх утга хэвээр.
  static const Color likeLight = accentEnd;
  static const Color savedLight = accentStart;
  static Color get like => isDarkMode ? neonCyanDark : likeLight; // зүрх — дарсан үе
  static Color get saved =>
      isDarkMode ? neonCyanDark : savedLight; // хадгалсан тэмдэг

  // Status
  static const Color successDark =
      Color(0xFF6EE7B7); // glowing lime (live/active)
  static const Color successLight = Color(0xFF17734F); // цайвар дэвсгэр дээр AA
  static Color get success => isDarkMode ? successDark : successLight;

  /// Ойрын найзуудын story: ногоон цагираг, шошго (цагаан тексттэй, 4.5:1+).
  static const Color closeFriends = Color(0xFF1B7F4B);

  /// Хуучин нэр (Night-ийн [danger]-тай ижил) — хуучин кодыг эвдэхгүйн тулд
  /// үлдээв. Шинэ код [danger] (текст/icon) эсвэл [dangerFill]-ийг хэрэглэнэ.
  static const Color error = Color(0xFFFF4566);

  // ─── Үүрэгт суурилсан төлөвийн өнгө (DS-01) ───
  // Getter нь горимд дасна; *Dark/*Light const-ыг AppTheme шиг горимоо
  // өөрөө мэддэг газар хэрэглэнэ.

  /// Алдаа, устгах үйлдлийн ТЕКСТ ба ICON (Night #FF4566, Day #C81E3A) —
  /// bgBase/bgSurface/bgElevated дээр AA (4.5:1).
  static Color get danger => isDarkMode ? dangerDark : dangerLight;
  static const Color dangerDark = error;
  static const Color dangerLight = Color(0xFFC81E3A);

  /// ЦАГААН текстийн ард тавих улаан fill (badge, устгах товч) — 4.5:1+.
  static const Color dangerFill = Color(0xFFD7263D);

  /// Анхааруулгын текст ба icon (Night #FFB020, Day #8A5A00) — AA.
  static Color get warning => isDarkMode ? warningDark : warningLight;
  static const Color warningDark = amber;
  static const Color warningLight = Color(0xFF8A5A00);

  /// Үнэлгээний од (Night #FFB020, Day #B7791F) — graphics 3:1+.
  static Color get rating => isDarkMode ? ratingDark : ratingLight;
  static const Color ratingDark = amber;
  static const Color ratingLight = Color(0xFFB7791F);

  /// Үргэлж харанхуй медиа (reels, story, видео) дээрх дарсан зүрх —
  /// Day горимд ч тод лаванда хэвээр.
  static const Color likeOnMedia = neonCyanDark;

  /// Хадгалсан тэмдэг үргэлж харанхуй медиа дээр (Day-д ч #B6A4FF).
  static const Color savedOnMedia = neonCyanDark;

  // ─── Light theme ───
  static const Color bgBaseLight = Color(0xFFF6F6F9);
  static const Color bgElevatedLight = Color(0xFFFFFFFF);
  static const Color bgSurfaceLight = Color(0xFFEDEDF2);

  static const Color hairlineLight = Color(0x0F1A0B2E);
  static const Color hairline2Light = Color(0x1A1A0B2E);

  static const Color textPrimaryLight = Color(0xFF19172B);
  static const Color textSecondaryLight = Color(0xFF57536D);
  // Цайвар дэвсгэр дээр AA хангахаар бараантуулсан.
  static const Color textTertiaryLight = Color(0xFF6C6680);

  // ─── Theme-aware (динамик) резолюц ───
  // ThemeModeNotifier горим солигдоход энэ флагийг шинэчилдэг;
  // MaterialApp бүх мод-оо дахин build хийдэг тул getter-ууд шинэ утга буцаана.
  // Саармаг токенууд (bg*, hairline*, text*) болон neonCyan/silver/lime/success
  // одоо өөрсдөө адаптив getter. dyn* нь хуучин кодын alias.
  // Горимоос үл хамааран ҮРГЭЛЖ харанхуй байх гадаргуу (reels, story, live,
  // видео/зураг дээрх overlay) *Dark const-уудыг ашиглана.
  static bool isDarkMode = true;
  static Color get dynBgBase => bgBase;
  static Color get dynBgElevated => bgElevated;
  static Color get dynBgSurface => bgSurface;
  static Color get dynHairline => hairline;
  static Color get dynHairline2 => hairline2;
  static Color get dynTextPrimary => textPrimary;
  static Color get dynTextSecondary => textSecondary;
  static Color get dynTextTertiary => textTertiary;
  static Color get dynTextMono => textMono;

  /// Үргэлж харанхуй гадаргуу (reels, story, live, видео, splash) дээр
  /// адаптив өнгийг харанхуй хувилбараар нь солино. Бусад өнгө хэвээр.
  /// Харанхуй горимд аль хэдийн харанхуй утгатай тул өөрчлөлтгүй.
  static Color? toDark(Color? c) => c == null ? null : (_toDarkMap[c] ?? c);

  static final Map<Color, Color> _toDarkMap = {
    bgBaseLight: bgBaseDark,
    bgElevatedLight: bgElevatedDark,
    bgSurfaceLight: bgSurfaceDark,
    hairlineLight: hairlineDark,
    hairline2Light: hairline2Dark,
    textPrimaryLight: textPrimaryDark,
    textSecondaryLight: textSecondaryDark,
    textTertiaryLight: textTertiaryDark,
    neonCyanLight: neonCyanDark,
    limeLight: limeDark,
    dangerLight: dangerDark,
    warningLight: warningDark,
    ratingLight: ratingDark,
  };

  // ─── Primary action gradient ───
  /// [AppGradients.primary]-ийн хуучин нэр — бүх дуудлага нэг gradient-тай.
  static const LinearGradient accentGradient = AppGradients.primary;

  static const LinearGradient accentGradientSoft = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0x557654D6), Color(0x336745C1)],
  );

  static const LinearGradient purpleGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF6745C1), Color(0xFF7654D6), accentEnd],
  );

  // ─── Cyan glow gradient ("chrome" нэрээр — nav active / брэнд гялбаа) ───
  static const LinearGradient chromeGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [silverLight, silverNeon, steel, silverNeon],
    stops: [0.0, 0.35, 0.7, 1.0],
  );

  static const LinearGradient silverGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [silverLight, silverDark],
  );

  // Aurora background glow — neon cyan/magenta
  static const RadialGradient auroraGradient = RadialGradient(
    center: Alignment(-0.6, -0.6),
    radius: 1.2,
    colors: [Color(0x40B6A4FF), Colors.transparent],
  );

  // ─── Story ring — magenta → pink → cyan люкс sweep ───
  // Эхлэл/төгсгөл ижил өнгө тул эргэлт залгаасгүй, тасралтгүй харагдана.
  static const SweepGradient storyRingGradient = SweepGradient(
    transform: GradientRotation(-1.5708), // дээд цэгээс эхэлнэ
    colors: [accentStart, silverDark, silverNeon, accentStart],
    stops: [0.0, 0.35, 0.7, 1.0],
  );

  // ─── Неон glow сүүдэр — CTA/идэвхтэй элементэд нэг мөрөөр ───
  static List<BoxShadow> glowShadow(Color color,
          {double alpha = 0.16,
          double blur = 18,
          double spread = -2,
          Offset offset = const Offset(0, 6)}) =>
      [
        BoxShadow(
            color: color.withValues(alpha: alpha),
            blurRadius: blur,
            spreadRadius: spread,
            offset: offset),
      ];

  // ─── Давхарласан сүүдэр пресетүүд — glass элемент агаарт хөвөх мэдрэмж ───
  // Карт: ойрын нягт + холын зөөлөн сүүдэр
  static List<BoxShadow> get shadowCard => [
        BoxShadow(
            color: Colors.black.withValues(alpha: isDarkMode ? .24 : .045),
            blurRadius: 24,
            offset: const Offset(0, 8)),
        BoxShadow(
            color: Colors.black.withValues(alpha: isDarkMode ? .12 : .025),
            blurRadius: 6,
            offset: const Offset(0, 2)),
      ];
  /// Хүрээгүй хяналтын элемент (хайлт, чип, дугуй товч, note bubble) —
  /// өргөн, бүдэг ганц сүүдэр. Харанхуй горимд өнгөний ялгаа хангалттай тул
  /// бараг харагдахгүй.
  static List<BoxShadow> get shadowSoft => [
        BoxShadow(
            color: (isDarkMode ? Colors.black : const Color(0xFF2B1B5A))
                .withValues(alpha: isDarkMode ? .22 : .07),
            blurRadius: 16,
            offset: const Offset(0, 4)),
      ];

  /// Хүрээгүй хяналтын элементийн дэвсгэр: Day — цагаан (суурь дээр
  /// [shadowSoft]-той хөвнө), Night — суурь дээрээс нэг шат цайвар.
  static Color get control => isDarkMode ? bgSurfaceDark : bgElevatedLight;

  /// Суурьтай нийлсэн намуун дэвсгэр (идэвхгүй чип, шошго, хайрцаг доторх
  /// хайрцаг): Day — цайвар саарал ягаан, Night — бүдэг цагаан.
  static Color get quiet =>
      isDarkMode ? const Color(0x12FFFFFF) : const Color(0x0D1A0B2E);

  // Хөвөгч док/шилэн бар — илүү гүн, өргөн сүүдэр
  static List<BoxShadow> get shadowDock => [
        BoxShadow(
            color: Colors.black.withValues(alpha: isDarkMode ? .32 : .07),
            blurRadius: 30,
            offset: const Offset(0, 10)),
        BoxShadow(
            color: Colors.black.withValues(alpha: isDarkMode ? .16 : .035),
            blurRadius: 8,
            offset: const Offset(0, 3)),
      ];
}

/// Брэндийн gradient-ууд. Primary үйлдэл апп даяар НЭГ gradient-тай (DS-03).
abstract final class AppGradients {
  /// Primary товч ба брэндийн fill (GradientButton-ийн өнгө) — дээр нь
  /// ЦАГААН текст тавина.
  static const LinearGradient primary = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    // Close to each other: a calm fill, not a shaded bar.
    colors: [Color(0xFF7D5ADB), Color(0xFF7654D6), Color(0xFF6A49C4)],
  );
}
