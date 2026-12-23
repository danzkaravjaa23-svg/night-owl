import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/tr.dart';
import '../theme/app_colors.dart';
import '../theme/app_radii.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';
import '../widgets/app_sheet.dart';
import '../widgets/owl_loading.dart';
import 'app_share.dart';

/// Whether this phone can draw a QR code: iOS has it built in.
bool get canShowQr =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

/// The link of [content] as a QR code, for the camera of a phone beside this
/// one.
Future<void> showQrSheet(BuildContext context, ShareContent content) =>
    showAppSheet<void>(
        context: context, builder: (_) => QrSheet(content: content));

class QrSheet extends StatefulWidget {
  final ShareContent content;
  const QrSheet({super.key, required this.content});
  @override
  State<QrSheet> createState() => _QrSheetState();
}

class _QrSheetState extends State<QrSheet> {
  late final _picture = const MethodChannel('night_owl/files')
      .invokeMethod<Uint8List>('qr', {'text': widget.content.url});

  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            AppSheetHeader(title: widget.content.title, showClose: true),
            // Always black on white: cameras read nothing else for sure.
            Container(
              width: 264,
              height: 264,
              padding: const EdgeInsets.all(AppSpacing.x4),
              decoration: BoxDecoration(
                  color: Colors.white, borderRadius: AppRadii.lgR),
              child: FutureBuilder<Uint8List?>(
                  future: _picture,
                  builder: (_, made) => made.data != null
                      ? Stack(alignment: Alignment.center, children: [
                          Semantics(
                              image: true,
                              label: tr('QR код'),
                              child: Image.memory(made.data!,
                                  key: const ValueKey('qr-picture'),
                                  filterQuality: FilterQuality.medium)),
                          // The code has room for it (correction level H).
                          Container(
                              width: 48,
                              height: 48,
                              padding: const EdgeInsets.all(4),
                              decoration: const BoxDecoration(
                                  color: Colors.white, shape: BoxShape.circle),
                              child: Image.asset(
                                  'assets/icons/night_owl_mark.png',
                                  excludeFromSemantics: true)),
                        ])
                      : Center(
                          child: made.hasError ||
                                  made.connectionState == ConnectionState.done
                              ? Text(tr('Ачаалж чадсангүй'),
                                  style: AppTextStyles.bodySm
                                      .copyWith(color: AppColors.dangerFill))
                              : const OwlLoading(size: 40))),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.page, AppSpacing.x4, AppSpacing.page, AppSpacing.x6),
              child: Text(tr('Нөгөө утасны камерыг ойртуулахад нээгдэнэ'),
                  textAlign: TextAlign.center,
                  style: AppTextStyles.bodySm
                      .copyWith(color: AppColors.textSecondary)),
            ),
          ]),
        ),
      );
}
