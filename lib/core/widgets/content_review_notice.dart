import 'package:flutter/material.dart';
import '../l10n/tr.dart';

/// Author-facing state; approval never changes the original publication clock.
class ContentReviewNotice extends StatelessWidget {
  final String status;
  final bool onDark;
  final bool profile;
  const ContentReviewNotice(
      {super.key,
      required this.status,
      this.onDark = false,
      this.profile = false});
  @override
  Widget build(BuildContext context) {
    if (status == 'approved') return const SizedBox.shrink();
    final rejected = status == 'rejected';
    final text = profile
        ? rejected
            ? ContentReviewStrings.profileRejected
            : ContentReviewStrings.profilePending
        : rejected
            ? ContentReviewStrings.rejected
            : ContentReviewStrings.pending;
    final color =
        onDark ? Colors.white : Theme.of(context).colorScheme.onSurface;
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(rejected ? Icons.info_outline : Icons.schedule_rounded,
              size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
              child: Text(text,
                  style: TextStyle(fontSize: 12, height: 1.4, color: color))),
        ]));
  }
}

/// Review and post-save wording.
abstract final class ContentReviewStrings {
  // ─── Per-item badge ───
  static String get pending => tr('Шалгаж байна · Модератор баталсны дараа бусдад харагдана.');
  static String get rejected => tr('Зөвшөөрөөгүй. Дүрмээ шалгаж, агуулгаа засварлан дахин илгээгээрэй.');
  static String get profilePending => tr('Профайлын өөрчлөлтийг шалгаж байна. Модератор баталсны дараа нийтэд харагдана.');
  static String get profileRejected => tr('Профайлын өөрчлөлтийг зөвшөөрөөгүй. Өмнөх баталсан мэдээлэл хэвээр байна.');

  // ─── Post-save confirmation ───
  static String get published => tr('Нийтлэгдлээ');
  static String get commentAdded => tr('Сэтгэгдэл нэмэгдлээ');
  static String get reviewPublished => tr('Үнэлгээ нийтлэгдлээ');
  static String get profileSaved => tr('Профайл хадгалагдлаа');

  /// Neutral on purpose: 'pending' means a hold under publish-immediately
  /// moderation, but it is also every save's normal result when the backend
  /// runs review-before-publish (publish_immediately=false or no config row),
  /// so the wording must not suggest this item tripped a filter.
  static String get inReview => tr('Шалгалтад байна. Модератор баталсны дараа бусдад харагдана.');
  static String get eventInReview => tr('Эвентийг шалгалтад илгээлээ. Модератор баталсны дараа бусдад харагдана.');
  static String get eventPublished => tr('Эвент нийтлэгдлээ');
  static String get eventSaved => tr('Эвент хадгалагдлаа. Ихэвчлэн шууд нийтлэгдэнэ; шалгах шаардлагатай бол модератор баталсны дараа харагдана.');
  static String get saved => tr('Хадгалагдлаа');
}

/// What the author just saved, so the confirmation can name it.
enum SavedContentKind { post, story, note, comment, review, profile, event }

/// Post-save confirmation for [kind] given the saved row's moderation_status.
///
/// Ordinary content is public as soon as it is saved unless the server keeps
/// it in review ('pending'), so the server's answer decides the message.
/// 'pending' gets one neutral sentence because it is either a hold or the
/// normal result while the backend reviews before publishing. Events follow
/// the same rule since 202612090008; when their status is unknown the message
/// says both outcomes are possible. For other kinds an unknown status only
/// says the save worked.
String publicationFeedback(SavedContentKind kind, String? status) {
  if (kind == SavedContentKind.event) {
    return switch (status) {
      'approved' => ContentReviewStrings.eventPublished,
      'pending' => ContentReviewStrings.eventInReview,
      'rejected' => ContentReviewStrings.rejected,
      _ => ContentReviewStrings.eventSaved,
    };
  }
  return switch (status) {
    'approved' => switch (kind) {
        SavedContentKind.comment => ContentReviewStrings.commentAdded,
        SavedContentKind.review => ContentReviewStrings.reviewPublished,
        SavedContentKind.profile => ContentReviewStrings.profileSaved,
        _ => ContentReviewStrings.published,
      },
    'pending' => ContentReviewStrings.inReview,
    'rejected' => kind == SavedContentKind.profile
        ? ContentReviewStrings.profileRejected
        : ContentReviewStrings.rejected,
    _ => ContentReviewStrings.saved,
  };
}

void showPublicationFeedback(
        BuildContext context, SavedContentKind kind, String? status) =>
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(publicationFeedback(kind, status))));
