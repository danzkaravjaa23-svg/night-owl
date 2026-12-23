import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/gradient_button.dart';
import 'story_sticker.dart';

/// A question with two answers on a story (stories.poll). It is never drawn
/// into the picture: whoever sees the story votes on it.
class StoryPoll extends StorySticker {
  final String question;
  final List<String> options;
  StoryPoll(this.question, this.options,
      {super.center = const Offset(0.5, 0.6), super.scale, super.angle})
      : super('#poll');

  static const questionLimit = 80, optionLimit = 24;

  @override
  Map<String, dynamic> toJson() =>
      {...super.toJson()..remove('t'), 'q': question, 'o': options};

  static StoryPoll? from(Object? json) {
    if (json
        case {
          'q': final String question,
          'o': [final String first, final String second]
        }) {
      double number(String key, double other) =>
          json[key] is num ? (json[key] as num).toDouble() : other;
      return StoryPoll(question, [first, second],
          center:
              Offset(number('x', .5).clamp(0, 1), number('y', .6).clamp(0, 1)),
          scale: number('s', 1)
              .clamp(StorySticker.minScale, StorySticker.maxScale),
          angle: number('a', 0));
    }
    return null;
  }

  /// The card is laid out once, 280 wide, and scaled to the canvas: everybody
  /// sees the same lines whatever the phone and its text size.
  static const _cardWidth = 280.0;

  static const _questionStyle = TextStyle(
      fontSize: 18,
      height: 1.25,
      fontWeight: FontWeight.w800,
      color: Colors.black);

  Size sizeOn(Size canvas) {
    final painter = TextPainter(
        text: TextSpan(
            text: question, style: AppTextStyles.labelLg.merge(_questionStyle)),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr)
      ..layout(maxWidth: _cardWidth - 32);
    final height = painter.height + 16 + 12 + 52 + 16;
    painter.dispose();
    return Size(_cardWidth, height) *
        (canvas.width * 0.72 / _cardWidth * scale);
  }

  /// The card in a box of [sizeOn]. [counts] turn the answers into results.
  Widget card(
          {int? mine, List<int>? counts, void Function(int choice)? onVote}) =>
      FittedBox(
        child: MediaQuery.withNoTextScaling(
          child: Container(
            width: _cardWidth,
            padding: const EdgeInsets.all(16),
            decoration:
                BoxDecoration(color: Colors.white, borderRadius: AppRadii.lgR),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(question,
                  textAlign: TextAlign.center,
                  style: AppTextStyles.labelLg.merge(_questionStyle)),
              const SizedBox(height: 12),
              Row(children: [
                for (var i = 0; i < 2; i++) ...[
                  if (i == 1) const SizedBox(width: 8),
                  Expanded(
                      child: _Answer(
                          text: options[i],
                          choice: i,
                          mine: mine == i,
                          share: counts == null
                              ? null
                              : counts[0] + counts[1] == 0
                                  ? 0
                                  : counts[i] / (counts[0] + counts[1]),
                          onTap: onVote == null ? null : () => onVote(i))),
                ]
              ]),
            ]),
          ),
        ),
      );
}

class _Answer extends StatelessWidget {
  final String text;
  final int choice;
  final bool mine;
  final double? share;
  final VoidCallback? onTap;
  const _Answer(
      {required this.text,
      required this.choice,
      required this.mine,
      required this.share,
      required this.onTap});

  // The card is white in both themes.
  static const _ink = AppColors.accentEnd;

  @override
  Widget build(BuildContext context) {
    final share = this.share;
    final percent = share == null ? null : '${(share * 100).round()}%';
    return Semantics(
      button: onTap != null,
      selected: mine,
      label: percent == null ? text : '$text, $percent',
      excludeSemantics: true,
      onTap: onTap,
      child: GestureDetector(
        key: ValueKey('story-poll-$choice'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ClipRRect(
          borderRadius: AppRadii.mdR,
          child: SizedBox(
            height: 52,
            child: Stack(fit: StackFit.expand, children: [
              ColoredBox(color: AppColors.accentStart.withValues(alpha: .12)),
              if (share != null)
                TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: share),
                    duration: const Duration(milliseconds: 350),
                    curve: Curves.easeOut,
                    builder: (_, part, __) => FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: part,
                        child: ColoredBox(
                            color: AppColors.accentStart
                                .withValues(alpha: mine ? .45 : .22)))),
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(text,
                          style: AppTextStyles.labelMd.copyWith(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: _ink)),
                      if (percent != null)
                        Text(percent,
                            style: AppTextStyles.bodyXs.copyWith(
                                fontWeight:
                                    mine ? FontWeight.w800 : FontWeight.w600,
                                color: _ink)),
                    ]),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

typedef StoryPollState = ({int? mine, List<int>? counts});

/// Reads my answer and the counts, or gives my answer with [choice].
Future<StoryPollState> storyPollState(String storyId, {int? choice}) async {
  final row = await SupabaseService.client.rpc('story_poll', params: {
    'p_story': storyId,
    'p_choice': choice,
  }).timeout(const Duration(seconds: 15)) as Map;
  return (
    mine: (row['mine'] as num?)?.toInt(),
    counts: (row['counts'] as List?)?.map((n) => (n as num).toInt()).toList()
  );
}

/// The poll of a published story, where its author put it.
class StoryPollLayer extends StatefulWidget {
  final String storyId;
  final StoryPoll poll;

  /// The story waits while a vote is on its way, then goes on.
  final ValueChanged<bool>? onBusy;
  const StoryPollLayer(
      {super.key, required this.storyId, required this.poll, this.onBusy});

  @override
  State<StoryPollLayer> createState() => _StoryPollLayerState();
}

class _StoryPollLayerState extends State<StoryPollLayer> {
  StoryPollState _state = (mine: null, counts: null);
  bool _voting = false;

  @override
  void initState() {
    super.initState();
    storyPollState(widget.storyId).then((state) {
      if (mounted && !_voting && _state.mine == null) {
        setState(() => _state = state);
      }
    }, onError: (Object _) {});
  }

  Future<void> _vote(int choice) async {
    if (_voting) return;
    _voting = true;
    HapticFeedback.selectionClick();
    widget.onBusy?.call(true);
    setState(() => _state = (mine: choice, counts: null));
    try {
      final state = await storyPollState(widget.storyId, choice: choice);
      if (mounted) setState(() => _state = state);
    } catch (_) {
      if (mounted) {
        setState(() => _state = (mine: null, counts: null));
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(tr('Санал өгч чадсангүй. Дахин оролдоно уу.'))));
      }
    } finally {
      _voting = false;
      if (mounted) widget.onBusy?.call(false);
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (_, box) {
        final poll = widget.poll, canvas = box.biggest;
        final size = poll.sizeOn(canvas);
        return Stack(clipBehavior: Clip.none, children: [
          Positioned(
            left: poll.center.dx * canvas.width - size.width / 2,
            top: poll.center.dy * canvas.height - size.height / 2,
            width: size.width,
            height: size.height,
            child: Transform.rotate(
              angle: poll.angle,
              // The card is not the picture: a tap beside the answers does
              // not go to the next story.
              child: GestureDetector(
                onTap: () {},
                child: poll.card(
                    mine: _state.mine,
                    counts: _state.counts,
                    onVote: _state.mine != null || _state.counts != null
                        ? null
                        : _vote),
              ),
            ),
          ),
        ]);
      });
}

/// Writes the question and its two answers. Null when the person backs out.
Future<StoryPoll?> showStoryPollSheet(BuildContext context, {StoryPoll? now}) =>
    showAppSheet<StoryPoll>(
        context: context, builder: (_) => _StoryPollSheet(now));

class _StoryPollSheet extends StatefulWidget {
  final StoryPoll? now;
  const _StoryPollSheet(this.now);
  @override
  State<_StoryPollSheet> createState() => _StoryPollSheetState();
}

class _StoryPollSheetState extends State<_StoryPollSheet> {
  late final _question = TextEditingController(text: widget.now?.question);
  late final _first =
      TextEditingController(text: widget.now?.options[0] ?? tr('Тийм'));
  late final _second =
      TextEditingController(text: widget.now?.options[1] ?? tr('Үгүй'));

  @override
  void dispose() {
    _question.dispose();
    _first.dispose();
    _second.dispose();
    super.dispose();
  }

  Widget _field(String key, TextEditingController text, String hint, int limit,
          {bool focus = false}) =>
      TextField(
          key: ValueKey(key),
          controller: text,
          autofocus: focus,
          autocorrect: false,
          maxLength: limit,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(hintText: hint, counterText: ''));

  @override
  Widget build(BuildContext context) {
    final words = [
      for (final text in [_question, _first, _second]) text.text.trim()
    ];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: AppSpacing.x4),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            AppSheetHeader(title: tr('Санал асуулга')),
            Padding(
              padding: AppSpacing.pageH,
              child: Column(children: [
                _field('story-poll-question', _question, tr('Асуулт'),
                    StoryPoll.questionLimit,
                    focus: true),
                const SizedBox(height: AppSpacing.x3),
                Row(children: [
                  Expanded(
                      child: _field('story-poll-first', _first, tr('Тийм'),
                          StoryPoll.optionLimit)),
                  const SizedBox(width: AppSpacing.x3),
                  Expanded(
                      child: _field('story-poll-second', _second, tr('Үгүй'),
                          StoryPoll.optionLimit)),
                ]),
                const SizedBox(height: AppSpacing.x4),
                GradientButton(
                    key: const ValueKey('story-poll-done'),
                    label: tr('Болсон'),
                    onPressed: words.any((text) => text.isEmpty)
                        ? null
                        : () => Navigator.pop(
                            context,
                            StoryPoll(words[0], [words[1], words[2]],
                                center: widget.now?.center ??
                                    const Offset(0.5, 0.6),
                                scale: widget.now?.scale ?? 1,
                                angle: widget.now?.angle ?? 0))),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
