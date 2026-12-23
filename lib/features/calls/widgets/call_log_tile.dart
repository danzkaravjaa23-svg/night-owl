import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../live/services/media_service.dart';
import '../../../core/l10n/tr.dart';

/// How one call reads in the chat, Instagram style.
class CallLogText {
  final String title, subtitle;

  /// A call to me that I did not answer: shown in red with "call back".
  final bool missed;
  const CallLogText(this.title, this.subtitle, {this.missed = false});
}

/// "2:31", or "1:02:05" past an hour.
String callDuration(Duration d) {
  final seconds = d.inSeconds < 0 ? 0 : d.inSeconds;
  final h = seconds ~/ 3600, m = (seconds % 3600) ~/ 60, s = seconds % 60;
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$ss' : '$m:$ss';
}

CallLogText describeCall(CallInfo call, String me, {DateTime? now}) {
  final mine = call.callerId == me;
  final kind = call.video ? tr('Видео дуудлага') : tr('Дуут дуудлага');
  final age = (now ?? DateTime.now()).difference(call.createdAt);
  CallLogText unanswered() => mine
      ? CallLogText(kind, tr('Хариу өгөөгүй'))
      : CallLogText(
          call.video ? tr('Аваагүй видео дуудлага') : tr('Аваагүй дуут дуудлага'),
          tr('Дарж буцааж залгах'),
          missed: true);
  switch (call.status) {
    case 'ended':
      final answered = call.answeredAt, ended = call.endedAt;
      return CallLogText(
          kind,
          answered != null && ended != null
              ? callDuration(ended.difference(answered))
              : tr('Дууссан'));
    case 'accepted':
      // A call nobody closed (an app quit mid-call) is not "on" for ever.
      return CallLogText(
          kind, age.inHours >= 3 ? tr('Дууссан') : tr('Үргэлжилж байна'));
    case 'ringing':
      if (age.inSeconds <= 60) {
        return CallLogText(
            kind, mine ? tr('Дуудаж байна…') : tr('Дуудлага ирж байна…'));
      }
      return unanswered();
    case 'declined':
      return CallLogText(kind, mine ? tr('Татгалзсан') : tr('Та татгалзсан'));
    case 'cancelled':
      return mine ? CallLogText(kind, tr('Цуцалсан')) : unanswered();
    default: // missed
      return unanswered();
  }
}

/// One call in the chat, on the caller's side. Tapping calls back.
class CallLogTile extends StatelessWidget {
  final CallInfo call;
  final String me;
  final String time;
  final VoidCallback? onCallBack;
  const CallLogTile(
      {super.key,
      required this.call,
      required this.me,
      required this.time,
      this.onCallBack});

  @override
  Widget build(BuildContext context) {
    final mine = call.callerId == me;
    final text = describeCall(call, me);
    final accent = text.missed ? AppColors.danger : AppColors.accentText;
    final icon = text.missed
        ? (call.video ? Icons.missed_video_call_rounded : Icons.phone_missed)
        : (call.video ? Icons.videocam_rounded : Icons.call_rounded);
    final tile = Material(
        color: AppColors.bgSurface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.lg)),
        child: InkWell(
            key: ValueKey('call-log-${call.id}'),
            borderRadius: BorderRadius.circular(AppRadii.lg),
            onTap: onCallBack,
            child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 14, 10),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: accent.withValues(alpha: 0.16)),
                      child: Icon(icon, size: 19, color: accent)),
                  const SizedBox(width: AppSpacing.x3),
                  Flexible(
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(text.title,
                            style: AppTextStyles.bodySm.copyWith(
                                fontWeight: FontWeight.w700,
                                color: text.missed
                                    ? AppColors.danger
                                    : AppColors.textPrimary)),
                        const SizedBox(height: AppSpacing.x1 / 2),
                        Text(
                            time.isEmpty
                                ? text.subtitle
                                : '${text.subtitle} · $time',
                            style: AppTextStyles.bodyXs
                                .copyWith(color: AppColors.textSecondary)),
                      ])),
                ]))));
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Align(
            alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
            child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: Semantics(
                    button: onCallBack != null,
                    label: '${text.title}, ${text.subtitle}',
                    excludeSemantics: true,
                    child: tile))));
  }
}
