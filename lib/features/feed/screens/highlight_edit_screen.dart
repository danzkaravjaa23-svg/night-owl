import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/ask_leave.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../models/story.dart';
import '../../auth/providers/auth_provider.dart';
import '../services/highlights.dart';
import '../widgets/highlights_row.dart' show HighlightCover;
import '../../../core/l10n/tr.dart';

/// Opens my [highlight] to change it, or a new one with the stories [chosen].
/// True when something was saved.
Future<bool> editHighlight(BuildContext context, StoryHighlight? highlight,
        {Set<String> chosen = const {}}) async =>
    await Navigator.of(context, rootNavigator: true).push<bool>(
        MaterialPageRoute(
            builder: (_) =>
                HighlightEditScreen(highlight: highlight, chosen: chosen))) ??
    false;

/// The name of a highlight and which of my past stories are in it.
class HighlightEditScreen extends ConsumerStatefulWidget {
  final StoryHighlight? highlight;
  final Set<String> chosen;
  const HighlightEditScreen(
      {super.key, this.highlight, this.chosen = const {}});
  @override
  ConsumerState<HighlightEditScreen> createState() =>
      _HighlightEditScreenState();
}

class _HighlightEditScreenState extends ConsumerState<HighlightEditScreen> {
  late final _title = TextEditingController(text: widget.highlight?.title);
  late final _before = {...widget.chosen, ...?widget.highlight?.storyIds};
  late final _chosen = {..._before};
  late Future<List<Story>> _stories = _load();
  bool _busy = false;
  String? _error;

  Future<List<Story>> _load() {
    final me = ref.read(sessionUserIdProvider);
    return me == null
        ? Future.value(const [])
        : ref.read(highlightsServiceProvider).mine(me);
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  bool get _changed =>
      _title.text.trim() != (widget.highlight?.title ?? '') ||
      !setEquals(_chosen, _before);

  void _toggle(String id) => setState(() {
        if (_chosen.remove(id)) return;
        if (_chosen.length < HighlightsService.maxStories) _chosen.add(id);
      });

  Future<void> _run(Future<void> Function(HighlightsService service) change,
      String failed) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    // The page may be left before the answer; the profile shows it all the
    // same.
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await change(ref.read(highlightsServiceProvider));
      final me = container.read(sessionUserIdProvider);
      if (me != null) container.invalidate(highlightsProvider(me));
      // Back was pressed meanwhile: another page is in front.
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error is PostgrestException && error.code == '23514'
            ? tr('Энэ нэрийг хэрэглэх боломжгүй. Холбоос, утасны дугаар, '
                'зохисгүй үггүй нэр өгөөрэй.')
            : failed;
      });
    }
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.isEmpty || _chosen.isEmpty) {
      return setState(() => _error = title.isEmpty
          ? tr('Highlight-даа нэр өгөөрэй.')
          : tr('Ядаж нэг story сонгоорой.'));
    }
    await _run(
        (service) => service.save(
            id: widget.highlight?.id, title: title, stories: _chosen.toList()),
        tr('Хадгалж чадсангүй. Дахин оролдоно уу.'));
  }

  Future<void> _delete() async {
    final sure = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
              title: Text(tr('Highlight-ийг устгах уу?')),
              content: Text(
                  tr('Профайлаас алга болно. Story-нууд нь таны архивт үлдэнэ.')),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: Text(tr('Болих'))),
                FilledButton(
                    key: const ValueKey('highlight-delete-confirm'),
                    style: FilledButton.styleFrom(
                        backgroundColor: AppColors.dangerFill,
                        foregroundColor: Colors.white),
                    onPressed: () => Navigator.pop(dialog, true),
                    child: Text(tr('Устгах'))),
              ],
            ));
    if (sure != true || !mounted) return;
    await _run((service) => service.delete(widget.highlight!.id),
        tr('Устгаж чадсангүй. Дахин оролдоно уу.'));
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: _busy || !_changed,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !await askToLeave(context) || !context.mounted) return;
        Navigator.of(context).pop();
      },
      child: Scaffold(
        backgroundColor: AppColors.bgBase,
        appBar: AppHeader.title(
            title:
                widget.highlight == null ? tr('Шинэ highlight') : tr('Highlight засах'),
            actions: [
              if (widget.highlight != null)
                IconButton(
                    key: const ValueKey('highlight-delete'),
                    tooltip: tr('Устгах'),
                    onPressed: _busy ? null : _delete,
                    icon: Icon(Icons.delete_outline_rounded,
                        color: AppColors.danger)),
            ]),
        body: SafeArea(
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.x2,
                  AppSpacing.page, AppSpacing.x3),
              child: TextField(
                key: const ValueKey('highlight-title'),
                controller: _title,
                maxLength: HighlightsService.maxTitle,
                textInputAction: TextInputAction.done,
                // Whether the page asks before it is left.
                onChanged: (_) => setState(() {}),
                style: AppTextStyles.bodyMd,
                decoration: InputDecoration(
                    labelText: tr('Нэр'), hintText: tr('Жишээ нь: Зун, Найзууд')),
              ),
            ),
            Padding(
                padding: AppSpacing.pageH,
                child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                        tr('Story-гоо сонгоорой · {0} сонгосон. '
                        'Хугацаа нь дууссан story ч энд байна.', [_chosen.length]),
                        style: AppTextStyles.bodySm
                            .copyWith(color: AppColors.textSecondary)))),
            const SizedBox(height: AppSpacing.x3),
            Expanded(
              child: FutureBuilder<List<Story>>(
                future: _stories,
                builder: (_, snap) {
                  if (snap.connectionState != ConnectionState.done) {
                    return const Center(
                        child: CircularProgressIndicator(strokeWidth: 2));
                  }
                  if (snap.hasError) {
                    return Center(
                        child: TextButton(
                            onPressed: () => setState(() {
                                  _stories = _load();
                                }),
                            child:
                                Text(tr('Ачаалж чадсангүй. Дахин оролдох'))));
                  }
                  final stories = snap.data ?? const [];
                  if (stories.isEmpty) {
                    return Center(
                        child: Padding(
                            padding: const EdgeInsets.all(AppSpacing.x8),
                            child: Text(
                                tr('Танд story алга. Story оруулсны дараа эндээс '
                                'сонгож профайл дээрээ хадгалаарай.'),
                                textAlign: TextAlign.center,
                                style: AppTextStyles.bodyMd.copyWith(
                                    color: AppColors.textSecondary))));
                  }
                  return GridView.builder(
                      padding: AppSpacing.pageH,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 3,
                              crossAxisSpacing: AppSpacing.x2,
                              mainAxisSpacing: AppSpacing.x2,
                              childAspectRatio: 9 / 16),
                      itemCount: stories.length,
                      itemBuilder: (_, i) => _tile(stories[i]));
                },
              ),
            ),
            if (_error != null)
              Padding(
                  padding: const EdgeInsets.fromLTRB(
                      AppSpacing.page, AppSpacing.x2, AppSpacing.page, 0),
                  child: Text(_error!,
                      textAlign: TextAlign.center,
                      style: AppTextStyles.bodySm
                          .copyWith(color: AppColors.danger))),
            Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.page,
                    AppSpacing.x3, AppSpacing.page, AppSpacing.x3),
                child: GradientButton(
                    label: tr('Хадгалах'), busy: _busy, onPressed: _save)),
          ]),
        ),
      ));

  Widget _tile(Story story) {
    final chosen = _chosen.contains(story.id);
    final day = story.createdAt.toLocal();
    return Semantics(
      button: true,
      selected: chosen,
      label: 'Story ${day.month}/${day.day}',
      child: GestureDetector(
        key: ValueKey('highlight-story-${story.id}'),
        onTap: _busy ? null : () => _toggle(story.id),
        child: ClipRRect(
          borderRadius: AppRadii.smR,
          child: ColoredBox(
            color: AppColors.bgSurface,
            child: Stack(fit: StackFit.expand, children: [
              HighlightCover(
                  story.mediaType == 'video' ? null : story.mediaUrl),
              if (chosen)
                ColoredBox(color: AppColors.accentStart.withValues(alpha: .35)),
              Align(
                  alignment: Alignment.bottomLeft,
                  child: Container(
                      margin: const EdgeInsets.all(AppSpacing.x1),
                      padding:
                          const EdgeInsets.symmetric(horizontal: AppSpacing.x2),
                      decoration: BoxDecoration(
                          color: Colors.black54, borderRadius: AppRadii.pillR),
                      child: Text('${day.month}/${day.day}',
                          style: AppTextStyles.labelSm
                              .copyWith(color: Colors.white)))),
              if (chosen)
                const Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                        padding: EdgeInsets.all(AppSpacing.x1),
                        child: Icon(AppIcons.selected, color: Colors.white))),
            ]),
          ),
        ),
      ),
    );
  }
}
