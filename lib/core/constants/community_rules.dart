import '../l10n/tr.dart';

/// A declared adult-only community agreement. This is not age verification.
abstract final class CommunityRules {
  /// The server asks for this one before it lets the AI see anything of a
  /// person (moderator_config.rules_since). A new version asks everybody anew.
  static const version = '2026-12-30';

  /// Said next to the box itself, not only in the policy: Apple asks for it
  /// (guideline 5.1.2) before anything is given to somebody else's AI.
  static String get autoCheck => tr(
      'Дүрмийг сахиулахын тулд нээлттэй пост, story, сэтгэгдэл болон гомдол ирсэн зүйлийг '
      'OpenAI-ийн автомат шалгагч, админуудын хаалттай Telegram групп руу илгээж болно. '
      'Шийдвэрийг хүн гаргана.');

  static bool isAccepted(Map<String, dynamic>? metadata) =>
      metadata?['adult_confirmed'] == true &&
      metadata?['community_rules_version'] == version;

  static Map<String, dynamic> acceptance(DateTime now) => {
        'adult_confirmed': true,
        'community_rules_version': version,
        'community_rules_accepted_at': now.toUtc().toIso8601String(),
      };
}
