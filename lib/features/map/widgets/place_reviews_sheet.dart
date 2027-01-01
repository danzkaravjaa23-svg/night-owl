import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/ask_leave.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/content_review_notice.dart';
import '../../auth/providers/auth_provider.dart';
import '../../profile/widgets/block_report_sheet.dart';
import '../services/place_reviews.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/l10n/tr.dart';

/// Where a review's photos come from: the camera (one) or the library
/// (up to [limit]). Tests replace it; it never touches anything else.
Future<List<Uint8List>> Function({required bool camera, required int limit})
    pickReviewPhotos = _pickFromDevice;

Future<List<Uint8List>> _pickFromDevice(
    {required bool camera, required int limit}) async {
  final picker = ImagePicker();
  final List<XFile> files;
  if (camera) {
    final file = await picker.pickImage(
        source: ImageSource.camera, maxWidth: 1440, imageQuality: 85);
    files = [if (file != null) file];
  } else if (limit < 2) {
    final file = await picker.pickImage(
        source: ImageSource.gallery, maxWidth: 1440, imageQuality: 85);
    files = [if (file != null) file];
  } else {
    files = await picker.pickMultiImage(
        limit: limit, maxWidth: 1440, imageQuality: 85);
  }
  return [for (final file in files.take(limit)) await file.readAsBytes()];
}

/// A place's reviews: everyone's, newest first, and a way to write one's own.
Future<void> showPlaceReviews(BuildContext context,
        {required PlaceKey place, required String name}) =>
    showAppSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppColors.bgElevated,
      builder: (_) => FractionallySizedBox(
          heightFactor: 0.88,
          child: PlaceReviewsSheet(place: place, name: name)),
    );

class PlaceReviewsSheet extends ConsumerStatefulWidget {
  final PlaceKey place;
  final String name;
  const PlaceReviewsSheet({super.key, required this.place, required this.name});
  @override
  ConsumerState<PlaceReviewsSheet> createState() => _PlaceReviewsSheetState();
}

class _PlaceReviewsSheetState extends ConsumerState<PlaceReviewsSheet> {
  /// What became of the review just written. A snack bar would lie under
  /// this window.
  String? _answer;

  Future<void> _write(PlaceReview? mine) async {
    // Over the whole app, tab bar included: a page of its own for typing.
    final status = await Navigator.of(context, rootNavigator: true)
        .push<String>(MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => PlaceReviewComposer(
                place: widget.place, name: widget.name, existing: mine)));
    if (!mounted) return;
    // Also without an answer: it may be saved, and only that was lost.
    ref.invalidate(placeReviewsProvider(widget.place));
    if (status == null) return;
    setState(() => _answer = switch (status) {
          'pending' => tr('Шалгалтад илгээлээ. Баталсны дараа бусдад харагдана.'),
          'deleted' => tr('Сэтгэгдлийг устгалаа.'),
          'rejected' => ContentReviewStrings.rejected,
          _ => tr('Сэтгэгдэл нийтлэгдлээ.'),
        });
  }

  @override
  Widget build(BuildContext context) {
    final place = widget.place;
    final me = ref.watch(sessionUserIdProvider);
    final state = ref.watch(placeReviewsProvider(place));
    final reviews = state.valueOrNull;
    final mine = reviews?.mine(me);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.h3.copyWith(color: AppColors.textPrimary)),
          const SizedBox(height: 4),
          Row(children: [
            if (reviews != null && reviews.count > 0) ...[
              _Stars(value: reviews.average.round(), size: 16),
              const SizedBox(width: 6),
              Text(
                  tr('{0} · '
                  '{1} сэтгэгдэл', [reviews.average.toStringAsFixed(1), reviews.count]),
                  key: const ValueKey('place-reviews-summary'),
                  style: AppTextStyles.bodySm
                      .copyWith(color: AppColors.textSecondary)),
            ] else
              Text(
                  reviews != null
                      ? tr('Сэтгэгдэл алга')
                      : state.hasError
                          ? ''
                          : tr('Ачаалж байна…'),
                  style: AppTextStyles.bodySm
                      .copyWith(color: AppColors.textSecondary)),
          ]),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
                key: const ValueKey('place-review-write'),
                onPressed: me == null || reviews == null
                    ? null
                    : () => _write(mine),
                icon: Icon(mine == null
                    ? Icons.rate_review_outlined
                    : Icons.edit_outlined),
                label: Text(mine == null
                    ? tr('Сэтгэгдэл бичих')
                    : tr('Миний сэтгэгдлийг засах'))),
          ),
          if (_answer != null)
            Padding(
                padding: const EdgeInsets.only(top: AppSpacing.x2),
                child: Semantics(
                    liveRegion: true,
                    child: Text(_answer!,
                        style: AppTextStyles.bodySm
                            .copyWith(color: AppColors.textPrimary)))),
        ]),
      ),
      Divider(height: 1, color: AppColors.hairline),
      Expanded(
        child: state.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => Center(
              child: TextButton.icon(
                  onPressed: () => ref.invalidate(placeReviewsProvider(place)),
                  icon: const Icon(Icons.refresh),
                  label: Text(tr('Ачаалж чадсангүй. Дахин оролдох')))),
          data: (reviews) => reviews.count == 0
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                        tr('Энэ газрын анхны сэтгэгдлийг та бичээрэй. '
                        'Зурагтай ч, зураггүй ч болно.'),
                        textAlign: TextAlign.center,
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.textSecondary)),
                  ),
                )
              : ListView.separated(
                  padding: EdgeInsets.fromLTRB(
                      20, 12, 12, 32 + MediaQuery.paddingOf(context).bottom),
                  itemCount: reviews.count,
                  separatorBuilder: (_, __) =>
                      Divider(height: 24, color: AppColors.hairline),
                  itemBuilder: (_, i) => _ReviewTile(
                      review: reviews.items[i],
                      mine: reviews.items[i].userId == me,
                      onEdit: () => _write(reviews.items[i])),
                ),
        ),
      ),
    ]);
  }
}

class _ReviewTile extends StatelessWidget {
  final PlaceReview review;
  final bool mine;
  final VoidCallback onEdit;
  const _ReviewTile(
      {required this.review, required this.mine, required this.onEdit});

  @override
  Widget build(BuildContext context) {
    final name = review.username ?? tr('Хэрэглэгч');
    return Column(
        key: ValueKey('place-review-${review.id}'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            AppAvatar(
                imageUrl: review.avatarUrl,
                initial: name.isEmpty ? '?' : name[0].toUpperCase(),
                size: 36),
            const SizedBox(width: 10),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.labelLg
                          .copyWith(color: AppColors.textPrimary)),
                  Row(children: [
                    _Stars(value: review.rating, size: 13),
                    const SizedBox(width: 6),
                    Text(_ago(review.createdAt),
                        style: AppTextStyles.bodyXs
                            .copyWith(color: AppColors.textTertiary)),
                  ]),
                ])),
            IconButton(
                tooltip: mine ? tr('Засах') : tr('Мэдэгдэх'),
                onPressed: mine
                    ? onEdit
                    : () => showReportSheet(context,
                        targetType: 'review',
                        targetId: review.id,
                        title: tr('Энэ сэтгэгдлийг юунд мэдээлэх вэ?')),
                icon: Icon(mine ? Icons.edit_outlined : Icons.flag_outlined,
                    size: 19, color: AppColors.textSecondary)),
          ]),
          // Nobody else sees it: held, or refused by a moderator.
          if (mine) ContentReviewNotice(status: review.moderationStatus),
          if (review.comment.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(review.comment,
                style: AppTextStyles.bodyMd
                    .copyWith(color: AppColors.textPrimary, height: 1.45)),
          ],
          if (review.photos.isNotEmpty) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 96,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: review.photos.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, i) => GestureDetector(
                  key: ValueKey('place-review-photo-$i'),
                  onTap: () => _showPhoto(context, review.photos[i]),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadii.md),
                    child: AuthorizedImage(
                        imageUrl: review.photos[i],
                        width: 96,
                        height: 96,
                        fit: BoxFit.cover,
                        memCacheWidth: 300,
                        placeholder: (_, __) =>
                            Container(color: AppColors.bgSurface),
                        errorWidget: (_, __, ___) =>
                            Container(color: AppColors.bgSurface)),
                  ),
                ),
              ),
            ),
          ],
        ]);
  }

  static void _showPhoto(BuildContext context, String url) => showDialog<void>(
        context: context,
        barrierColor: Colors.black,
        builder: (dialog) => GestureDetector(
          onTap: () => Navigator.pop(dialog),
          child: InteractiveViewer(
            maxScale: 4,
            child: Center(
                child: AuthorizedImage(
                    imageUrl: url, fit: BoxFit.contain, memCacheWidth: 1440)),
          ),
        ),
      );
}

String _ago(DateTime time) {
  final diff = DateTime.now().difference(time);
  if (diff.inMinutes < 1) return tr('Одоо');
  if (diff.inHours < 1) return tr('{0}м өмнө', [diff.inMinutes]);
  if (diff.inDays < 1) return tr('{0}ц өмнө', [diff.inHours]);
  if (diff.inDays < 7) return tr('{0} өдрийн өмнө', [diff.inDays]);
  final d = time.toLocal();
  return '${d.year}.${d.month.toString().padLeft(2, '0')}.'
      '${d.day.toString().padLeft(2, '0')}';
}

class _Stars extends StatelessWidget {
  final int value;
  final double size;
  const _Stars({required this.value, required this.size});
  @override
  Widget build(BuildContext context) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 1; i <= 5; i++)
          Icon(i <= value ? Icons.star_rounded : Icons.star_outline_rounded,
              size: size, color: AppColors.amber),
      ]);
}

/// Writing (or changing) one's review: stars, words and photos are all one
/// needs; only the stars are required.
class PlaceReviewComposer extends ConsumerStatefulWidget {
  final PlaceKey place;
  final String name;
  final PlaceReview? existing;
  const PlaceReviewComposer(
      {super.key, required this.place, required this.name, this.existing});
  @override
  ConsumerState<PlaceReviewComposer> createState() =>
      _PlaceReviewComposerState();
}

class _PlaceReviewComposerState extends ConsumerState<PlaceReviewComposer> {
  late int _rating = widget.existing?.rating ?? 0;
  late final _text = TextEditingController(text: widget.existing?.comment);
  late final List<String> _kept = [...?widget.existing?.photos];
  final List<Uint8List> _added = [];
  bool _busy = false, _picking = false;
  String? _error;

  int get _room => maxReviewPhotos - _kept.length - _added.length;

  /// Something here would be lost with the page.
  bool get _changed =>
      _rating != (widget.existing?.rating ?? 0) ||
      _text.text != (widget.existing?.comment ?? '') ||
      _kept.length != (widget.existing?.photos.length ?? 0) ||
      _added.isNotEmpty;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _addPhotos({required bool camera}) async {
    // The phone opens one window for photos and answers a second with an error.
    if (_busy || _picking || _room <= 0) return;
    _picking = true;
    FocusScope.of(context).unfocus();
    try {
      final picked = await pickReviewPhotos(camera: camera, limit: _room);
      if (!mounted || picked.isEmpty) return;
      setState(() {
        _added.addAll(picked.take(_room));
        _error = null;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _error =
            tr('Зураг авч чадсангүй. Зөвшөөрлөө шалгаад дахин оролдоно уу.'));
      }
    } finally {
      _picking = false;
    }
  }

  /// Back was pressed on something written. What is being sent arrives first.
  Future<void> _leave() async {
    if (_busy) return;
    if (await askToLeave(context) && mounted) Navigator.pop(context);
  }

  Future<void> _save() async {
    if (_busy || _rating == 0) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final status = await ref.read(placeReviewServiceProvider).save(
          widget.place,
          existing: widget.existing,
          rating: _rating,
          comment: _text.text,
          keptPhotos: _kept,
          newPhotos: _added);
      if (mounted) Navigator.pop(context, status);
    } catch (_) {
      if (mounted) {
        setState(() =>
            _error = tr('Хадгалж чадсангүй. Холболтоо шалгаад дахин оролдоно уу.'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final review = widget.existing;
    if (review == null || _busy) return;
    final yes = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
              title: Text(tr('Сэтгэгдлийг устгах уу?')),
              content: Text(tr('Зурагнууд нь хамт устна.')),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: Text(tr('Болих'))),
                TextButton(
                    key: const ValueKey('place-review-delete-confirm'),
                    onPressed: () => Navigator.pop(dialog, true),
                    child: Text(tr('Устгах'),
                        style: const TextStyle(color: AppColors.error))),
              ],
            ));
    if (yes != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(placeReviewServiceProvider).delete(review);
      if (mounted) Navigator.pop(context, 'deleted');
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = tr('Устгаж чадсангүй. Дахин оролдоно уу.');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tiles = <Widget>[
      for (var i = 0; i < _kept.length; i++)
        _PhotoTile(
            key: ValueKey('review-photo-kept-$i'),
            image: AuthorizedImage(
                imageUrl: _kept[i], fit: BoxFit.cover, memCacheWidth: 300),
            onRemove: _busy ? null : () => setState(() => _kept.removeAt(i))),
      for (var i = 0; i < _added.length; i++)
        _PhotoTile(
            key: ValueKey('review-photo-new-$i'),
            image:
                Image.memory(_added[i], fit: BoxFit.cover, cacheWidth: 300),
            onRemove: _busy ? null : () => setState(() => _added.removeAt(i))),
    ];
    return PopScope(
      canPop: !_busy && !_changed,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        backgroundColor: AppColors.bgBase,
        title: Text(
            widget.existing == null ? tr('Сэтгэгдэл бичих') : tr('Сэтгэгдэл засах')),
        actions: [
          if (widget.existing != null)
            IconButton(
                key: const ValueKey('place-review-delete'),
                tooltip: tr('Устгах'),
                onPressed: _busy ? null : _delete,
                icon: const Icon(Icons.delete_outline)),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            Text(widget.name,
                style: AppTextStyles.h3.copyWith(color: AppColors.textPrimary)),
            const SizedBox(height: 16),
            Text(tr('Үнэлгээ'),
                style: AppTextStyles.labelLg
                    .copyWith(color: AppColors.textSecondary)),
            const SizedBox(height: 4),
            Row(children: [
              for (var i = 1; i <= 5; i++)
                IconButton(
                  key: ValueKey('review-star-$i'),
                  tooltip: tr('{0} од', [i]),
                  iconSize: 38,
                  onPressed: _busy
                      ? null
                      : () {
                          HapticFeedback.selectionClick();
                          setState(() => _rating = i);
                        },
                  icon: Icon(
                      i <= _rating
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      color: AppColors.amber),
                ),
            ]),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('review-text'),
              controller: _text,
              onChanged: (_) => setState(() {}), // back asks from now on
              enabled: !_busy,
              maxLines: 5,
              minLines: 3,
              maxLength: 1000,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                  hintText: tr('Энэ газар ямар байсан бэ? (заавал биш)')),
            ),
            const SizedBox(height: 8),
            Text(tr('Зураг (заавал биш, {0} хүртэл)', [maxReviewPhotos]),
                style: AppTextStyles.labelLg
                    .copyWith(color: AppColors.textSecondary)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              ...tiles,
              if (_room > 0) ...[
                _AddTile(
                    key: const ValueKey('review-add-photo'),
                    icon: Icons.add_photo_alternate_outlined,
                    label: tr('Сан'),
                    onTap: _busy ? null : () => _addPhotos(camera: false)),
                _AddTile(
                    key: const ValueKey('review-take-photo'),
                    icon: Icons.photo_camera_outlined,
                    label: tr('Камер'),
                    onTap: _busy ? null : () => _addPhotos(camera: true)),
              ],
            ]),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!,
                  style: AppTextStyles.bodySm.copyWith(color: AppColors.error)),
            ],
            const SizedBox(height: 24),
            FilledButton(
              key: const ValueKey('review-submit'),
              onPressed: _rating == 0 || _busy ? null : _save,
              style: FilledButton.styleFrom(minimumSize: const Size(0, 50)),
              child: _busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(_rating == 0
                      ? tr('Эхлээд од сонгоно уу')
                      : widget.existing == null
                          ? tr('Нийтлэх')
                          : tr('Хадгалах')),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

class _PhotoTile extends StatelessWidget {
  final Widget image;
  final VoidCallback? onRemove;
  const _PhotoTile({super.key, required this.image, this.onRemove});
  @override
  Widget build(BuildContext context) => SizedBox(
        width: 84,
        height: 84,
        child: Stack(fit: StackFit.expand, children: [
          ClipRRect(
              borderRadius: BorderRadius.circular(AppRadii.md), child: image),
          if (onRemove != null)
            Positioned(
              top: 0,
              right: 0,
              // The mark stays small in its corner; the finger gets 44, and
              // a screen reader hears what it does.
              child: Semantics(
                button: true,
                label: tr('Зургийг хасах'),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onRemove,
                  child: Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.topRight,
                    child: Container(
                      width: 28,
                      height: 28,
                      alignment: Alignment.center,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: const BoxDecoration(
                            color: Colors.black54, shape: BoxShape.circle),
                        child: const Icon(Icons.close,
                            color: Colors.white, size: 14),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      );
}

class _AddTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  const _AddTile(
      {super.key, required this.icon, required this.label, this.onTap});
  @override
  Widget build(BuildContext context) => Material(
        color: AppColors.bgSurface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.md)),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadii.md),
          onTap: onTap,
          child: SizedBox(
            width: 84,
            height: 84,
            child:
                Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, color: AppColors.textSecondary),
              const SizedBox(height: 4),
              Text(label,
                  style: AppTextStyles.bodyXs
                      .copyWith(color: AppColors.textSecondary)),
            ]),
          ),
        ),
      );
}
