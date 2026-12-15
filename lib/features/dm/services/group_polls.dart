/// A poll in a group chat as the signed-in member sees it
/// (`group_poll_json`, migration 202612150001).
class GroupPoll {
  final String id, question;
  final List<String> options;
  final List<int> counts;
  final Set<int> mine;
  final int voters;
  final bool multiple, closed, canClose;
  const GroupPoll(
      {required this.id,
      required this.question,
      required this.options,
      required this.counts,
      required this.mine,
      required this.voters,
      this.multiple = false,
      this.closed = false,
      this.canClose = false});

  static GroupPoll? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], question = json['question'];
    final options = json['options'], counts = json['counts'];
    if (id is! String ||
        question is! String ||
        options is! List ||
        counts is! List ||
        counts.length != options.length) {
      return null;
    }
    return GroupPoll(
        id: id,
        question: question,
        options: [for (final o in options) '$o'],
        counts: [for (final c in counts) (c as num).toInt()],
        mine: {for (final m in json['mine'] as List? ?? []) (m as num).toInt()},
        voters: (json['voters'] as num?)?.toInt() ?? 0,
        multiple: json['multiple'] == true,
        closed: json['closed'] == true,
        canClose: json['mine_to_close'] == true);
  }

  /// My choices after tapping [option]: a second tap takes the vote back,
  /// and a poll with one answer moves it.
  Set<int> choicesAfter(int option) => mine.contains(option)
      ? ({...mine}..remove(option))
      : {if (multiple) ...mine, option};

  /// The poll with my vote already counted, shown while it is being sent.
  GroupPoll withMine(Set<int> next) => GroupPoll(
      id: id,
      question: question,
      options: options,
      counts: [
        for (var i = 0; i < counts.length; i++)
          counts[i] - (mine.contains(i) ? 1 : 0) + (next.contains(i) ? 1 : 0)
      ],
      mine: next,
      voters: voters - (mine.isEmpty ? 0 : 1) + (next.isEmpty ? 0 : 1),
      multiple: multiple,
      closed: closed,
      canClose: canClose);
}

/// A poll that was written but not sent yet.
class PollDraft {
  final String question;
  final List<String> options;
  final bool multiple;
  const PollDraft(this.question, this.options, this.multiple);
}
