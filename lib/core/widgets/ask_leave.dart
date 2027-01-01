import 'package:flutter/material.dart';

import '../l10n/tr.dart';
import '../theme/app_colors.dart';

/// Asks before what was changed on a page is lost; true when the person leaves
/// all the same.
Future<bool> askToLeave(BuildContext context) async =>
    await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
              title: Text(tr('Хадгалахгүй гарах уу?')),
              content: Text(tr('Энд хийсэн өөрчлөлт тань хадгалагдахгүй.')),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: Text(tr('Үргэлжлүүлэх##Stay'))),
                FilledButton(
                    key: const ValueKey('leave-confirm'),
                    style: FilledButton.styleFrom(
                        backgroundColor: AppColors.dangerFill,
                        foregroundColor: Colors.white),
                    onPressed: () => Navigator.pop(dialog, true),
                    child: Text(tr('Гарах'))),
              ],
            )) ??
    false;
