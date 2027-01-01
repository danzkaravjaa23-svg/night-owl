import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/router/app_router.dart' show AppRoutes;
import '../../../core/services/screen_awake.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/owl_loading.dart';
import '../services/feather_service.dart';
import '../../../core/l10n/tr.dart';

/// For the staff of a partner place: the code to show to guests, a new one
/// every minute. The phone stays awake while it is open.
class VenueCodeScreen extends ConsumerStatefulWidget {
  final String venueRef;
  const VenueCodeScreen({super.key, required this.venueRef});

  @override
  ConsumerState<VenueCodeScreen> createState() => _VenueCodeScreenState();
}

class _VenueCodeScreenState extends ConsumerState<VenueCodeScreen>
    with WidgetsBindingObserver {
  late final ScreenAwake _awake = ref.read(screenAwakeProvider);
  FeatherCode? _code;
  int _left = 0;
  bool _loading = false, _failed = false, _over = false;

  /// False behind another app or the lock, where nobody is shown the code.
  bool _seen = true;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _awake.hold();
    _load();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_seen || _over) return;
      if (_left > 1) {
        setState(() => _left--);
      } else {
        _load();
      }
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _awake.release();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // The clock stood still while the phone was locked.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Inactive is still in sight: the notifications are pulled down, or another
    // app has the other half of the screen.
    _seen = state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final code =
          await ref.read(featherServiceProvider).venueCode(widget.venueRef);
      if (!mounted) return;
      setState(() {
        _code = code;
        _left = code.seconds;
        _failed = _over = false;
      });
    } on FeatherShiftOver {
      if (mounted) setState(() => _failed = _over = true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _left = 5; // nobody stands by to ask again
      });
    } finally {
      _loading = false;
    }
  }

  Future<void> _leave() async {
    try {
      await ref.read(featherServiceProvider).staffSignOut(widget.venueRef);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Холбогдож чадсангүй. Дахин оролдоно уу.'))));
      return;
    }
    if (!mounted) return;
    ref.invalidate(feathersProvider);
    AppHeader.goBack(context, fallbackLocation: AppRoutes.feathers);
  }

  @override
  Widget build(BuildContext context) {
    final code = _code;
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppHeader.title(
          title: code?.name ?? tr('Газрын код'),
          compact: true,
          fallbackLocation: AppRoutes.feathers),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.x6),
            child: _failed
                // An old code would only send the guest away empty-handed.
                ? Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(
                        _over
                            ? tr('Нэвтрэлт дууссан байна. "Өд" хэсгээс дахин нэвтэрнэ үү.')
                            : tr('Кодыг авч чадсангүй. Сүлжээгээ шалгана уу.'),
                        textAlign: TextAlign.center,
                        style: AppTextStyles.bodyMd),
                    const SizedBox(height: AppSpacing.x4),
                    if (!_over)
                      GradientButton(
                        size: GradientButtonSize.md,
                        fullWidth: false,
                        label: tr('Дахин оролдох'),
                        onPressed: _load),
                  ])
                : code == null
                    ? OwlLoading(message: tr('Кодыг бэлдэж байна'))
                    : _shown(code),
          ),
        ),
      ),
    );
  }

  Widget _shown(FeatherCode code) =>
      Column(mainAxisSize: MainAxisSize.min, children: [
        Text(tr('Зочиндоо энэ кодыг үзүүлнэ үү'),
            textAlign: TextAlign.center,
            style:
                AppTextStyles.bodyMd.copyWith(color: AppColors.textSecondary)),
        const SizedBox(height: AppSpacing.x6),
        // As wide as the phone: read from across the counter.
        SizedBox(
          width: double.infinity,
          child: FittedBox(
            child: Semantics(
              label: code.code.split('').join(' '),
              excludeSemantics: true,
              child: Text(
                  '${code.code.substring(0, 3)} ${code.code.substring(3)}',
                  key: const ValueKey('venue-code'),
                  style: AppTextStyles.displayLg),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.x6),
        LinearProgressIndicator(
            value: (_left / 60).clamp(0, 1).toDouble(),
            color: AppColors.accentText,
            backgroundColor: AppColors.quiet),
        const SizedBox(height: AppSpacing.x3),
        Text(tr('{0} секундын дараа солигдоно', [_left]),
            style:
                AppTextStyles.bodySm.copyWith(color: AppColors.textSecondary)),
        const SizedBox(height: AppSpacing.x8),
        Text(
            tr('Зөвхөн энд ирсэн зочдод үзүүлээрэй. Зургийг нь авч явуулбал хуурамч өд цугларна.'),
            textAlign: TextAlign.center,
            style:
                AppTextStyles.bodySm.copyWith(color: AppColors.textTertiary)),
        if (code.until case final until?) ...[
          const SizedBox(height: AppSpacing.x5),
          TextButton(
              key: const ValueKey('staff-leave'),
              onPressed: _leave,
              child: Text(tr('Ажилтнаас гарах · {0} хүртэл', [
                '${until.hour.toString().padLeft(2, '0')}:${until.minute.toString().padLeft(2, '0')}'
              ]))),
        ],
      ]);
}
