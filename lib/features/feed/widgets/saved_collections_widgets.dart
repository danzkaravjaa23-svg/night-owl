/// Saved-post collections UI: the "Цуглуулгад хадгалах" sheet, the naming
/// sheet, collection covers and the collections strip shown above the saved
/// posts (Хадгалсан screen and the profile's Хадгалсан tab).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/services/supabase_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/network_video.dart';
import '../providers/saved_provider.dart';
import '../services/saved_collections_service.dart';
import '../../../core/l10n/tr.dart';

String get _networkError => tr('Холбогдож чадсангүй. Дахин оролдоорой.');

String _messageOf(Object error) => switch (error) {
      SavedCollectionsFailure failure => failure.message,
      SavedCollectionsUnavailable _ => savedCollectionsUnavailableText,
      _ => _networkError,
    };

/// Route of one collection.
String savedCollectionLocation(String id) =>
    '/saved/${Uri.encodeComponent(id)}';

/// First media URL of each post id, for collection covers. The key is the
/// comma-joined ids (a String, so equal requests share one fetch).
final savedPostThumbsProvider =
    FutureProvider.family<Map<String, String>, String>((ref, key) async {
  final ids = key.split(',').where((id) => id.isNotEmpty).toList();
  if (ids.isEmpty) return const {};
  final rows = await SupabaseService.client
      .from('posts')
      .select('id, media_url')
      .inFilter('id', ids)
      .timeout(const Duration(seconds: 15));
  return {
    for (final row in (rows as List).cast<Map<String, dynamic>>())
      if (row['media_url'] case final String url when url.isNotEmpty)
        row['id'] as String: url,
  };
});

// ─────────────────────────── Covers ───────────────────────────

/// One post's media as a cover tile, or a collection glyph when empty.
class _CoverTile extends StatelessWidget {
  const _CoverTile(this.url);

  final String? url;

  @override
  Widget build(BuildContext context) {
    final url = this.url;
    if (url == null) {
      return ColoredBox(
        color: AppColors.bgSurface,
        child: Center(
          child: Icon(AppIcons.collection, color: AppColors.textTertiary),
        ),
      );
    }
    if (isVideoUrl(url.split('?').first)) {
      return NetworkVideo(url: url, posterOnly: true, showPosterIcon: false);
    }
    return AuthorizedImage(
      imageUrl: url,
      fit: BoxFit.cover,
      memCacheWidth: 300,
      placeholder: (_, __) => ColoredBox(color: AppColors.bgSurface),
      errorWidget: (_, __, ___) => ColoredBox(
        color: AppColors.bgSurface,
        child: Center(
            child: Icon(AppIcons.imageBroken, color: AppColors.textTertiary)),
      ),
    );
  }
}

/// A collection's cover: its newest post, or a 2x2 mosaic of the four
/// newest when [mosaic] is set and there are enough.
class CollectionCover extends ConsumerWidget {
  const CollectionCover(
      {super.key, required this.postIds, this.mosaic = false});

  final List<String> postIds;
  final bool mosaic;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ids = postIds.take(mosaic ? 4 : 1).toList();
    if (ids.isEmpty) return const _CoverTile(null);
    final thumbs =
        ref.watch(savedPostThumbsProvider(ids.join(','))).valueOrNull ??
            const <String, String>{};
    if (!mosaic || ids.length < 4) return _CoverTile(thumbs[ids.first]);
    Widget cell(int i) => Expanded(child: _CoverTile(thumbs[ids[i]]));
    const gap = SizedBox.square(dimension: AppSpacing.x1 / 2);
    return Column(children: [
      Expanded(child: Row(children: [cell(0), gap, cell(1)])),
      gap,
      Expanded(child: Row(children: [cell(2), gap, cell(3)])),
    ]);
  }
}

// ─────────────────────────── Naming sheet ───────────────────────────

/// Asks for a collection name. [submit] gets the trimmed name and returns an
/// error to show in the sheet, or null when it worked (the sheet closes).
/// Completes with true after a successful submit.
Future<bool> showCollectionNameSheet(
  BuildContext context, {
  required String title,
  required String action,
  String initial = '',
  required Future<String?> Function(String name) submit,
  SheetWrap? wrap,
}) async {
  final done = await showAppSheet<bool>(
    context: context,
    builder: (sheetContext) {
      final sheet = _CollectionNameSheet(
          title: title, action: action, initial: initial, submit: submit);
      return wrap == null ? sheet : wrap(sheetContext, sheet);
    },
  );
  return done ?? false;
}

/// Wraps a sheet's content, e.g. reels set the navigation bar style.
typedef SheetWrap = Widget Function(BuildContext sheetContext, Widget sheet);

class _CollectionNameSheet extends StatefulWidget {
  const _CollectionNameSheet(
      {required this.title,
      required this.action,
      required this.initial,
      required this.submit});

  final String title;
  final String action;
  final String initial;
  final Future<String?> Function(String name) submit;

  @override
  State<_CollectionNameSheet> createState() => _CollectionNameSheetState();
}

class _CollectionNameSheetState extends State<_CollectionNameSheet> {
  late final _name = TextEditingController(text: widget.initial);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final invalid = validateCollectionName(_name.text);
    if (invalid != null) {
      setState(() => _error = invalid);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      error = await widget.submit(_name.text.trim());
    } catch (e) {
      error = _messageOf(e);
    }
    if (!mounted) return;
    if (error == null) {
      if (sheetOpen(context)) Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    return Padding(
      padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom + AppSpacing.x4),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          reverse: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppSheetHeader(title: widget.title, showClose: true),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: AppSpacing.page),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: const ValueKey('collection-name'),
                      controller: _name,
                      autofocus: true,
                      enabled: !_busy,
                      maxLength: savedCollectionNameMax,
                      textCapitalization: TextCapitalization.sentences,
                      textInputAction: TextInputAction.done,
                      onChanged: (_) {
                        if (_error != null) setState(() => _error = null);
                      },
                      onSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                          hintText: tr('Цуглуулгын нэр')),
                    ),
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.x2),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(error,
                              style: AppTextStyles.bodySm
                                  .copyWith(color: AppColors.danger)),
                        ),
                      ),
                    const SizedBox(height: AppSpacing.x2),
                    GradientButton(
                      label: widget.action,
                      busy: _busy,
                      onPressed: _submit,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────── Save to collection ───────────────────────────

/// "Цуглуулгад хадгалах": the user's collections with a check on those that
/// hold [postId], plus "Шинэ цуглуулга". Adding also saves the post.
Future<void> showSaveToCollectionSheet(BuildContext context,
    {required String postId, SheetWrap? wrap}) {
  return showAppSheet<void>(
    context: context,
    builder: (sheetContext) {
      final sheet = SaveToCollectionSheet(postId: postId, wrap: wrap);
      return wrap == null ? sheet : wrap(sheetContext, sheet);
    },
  );
}

class SaveToCollectionSheet extends ConsumerStatefulWidget {
  const SaveToCollectionSheet({super.key, required this.postId, this.wrap});

  final String postId;

  /// Also used for the naming sheet opened from here.
  final SheetWrap? wrap;

  @override
  ConsumerState<SaveToCollectionSheet> createState() =>
      _SaveToCollectionSheetState();
}

class _SaveToCollectionSheetState extends ConsumerState<SaveToCollectionSheet> {
  /// Membership as the user sees it; filled from the server once, then
  /// changed optimistically.
  Set<String>? _members;
  final _busy = <String>{};
  String? _error;

  SavedCollectionsService get _service =>
      ref.read(savedCollectionsServiceProvider);

  /// Refreshes the providers through the container, so it still works when
  /// the sheet was closed while a request ran.
  static void _refresh(ProviderContainer container, String postId,
      {bool saved = false}) {
    container.invalidate(savedCollectionsProvider);
    container.invalidate(postCollectionIdsProvider(postId));
    if (saved) container.invalidate(savedPostIdsProvider);
  }

  Future<void> _toggle(SavedCollection collection) async {
    final members = _members;
    if (members == null || _busy.contains(collection.id)) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final postId = widget.postId;
    final adding = !members.contains(collection.id);
    setState(() {
      _busy.add(collection.id);
      _error = null;
      _members = adding
          ? {...members, collection.id}
          : ({...members}..remove(collection.id));
    });
    try {
      if (adding) {
        await _service.addPost(collection.id, postId);
      } else {
        await _service.removePost(collection.id, postId);
      }
      _refresh(container, postId, saved: adding);
    } catch (e) {
      // addPost saves first; the save may exist even though the add failed.
      _refresh(container, postId, saved: adding);
      if (!mounted) return;
      setState(() {
        final current = {...?_members};
        adding ? current.remove(collection.id) : current.add(collection.id);
        _members = current;
        _error = _messageOf(e);
      });
    } finally {
      if (mounted) setState(() => _busy.remove(collection.id));
    }
  }

  Future<void> _create(List<SavedCollection> existing) async {
    final taken = {for (final c in existing) c.name.trim().toLowerCase()};
    final container = ProviderScope.containerOf(context, listen: false);
    final service = _service;
    final postId = widget.postId;
    await showCollectionNameSheet(
      context,
      title: tr('Шинэ цуглуулга'),
      action: tr('Үүсгэх'),
      wrap: widget.wrap,
      submit: (name) async {
        if (taken.contains(name.toLowerCase())) {
          return const SavedCollectionsFailure('duplicate').message;
        }
        final created = await service.create(name);
        try {
          await service.addPost(created.id, postId);
        } catch (e) {
          // The collection exists; it shows in the list to try again.
          _refresh(container, postId, saved: true);
          return _messageOf(e);
        }
        if (mounted) setState(() => _members = {...?_members, created.id});
        _refresh(container, postId, saved: true);
        return null;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(savedCollectionsProvider);
    final members = ref.watch(postCollectionIdsProvider(widget.postId));
    if (_members == null && members is AsyncData<Set<String>>) {
      _members = {...members.value};
    }
    final membersFailed = _members == null && members.hasError;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.6;
    final error = _error;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.x4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppSheetHeader(title: tr('Цуглуулгад хадгалах'), showClose: true),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: state.when(
                loading: () => const _SheetMessage.loading(),
                error: (e, _) => _SheetMessage(
                    text: _networkError,
                    onRetry: () => ref.invalidate(savedCollectionsProvider)),
                data: (data) => switch (data) {
                  SavedCollectionsUnavailableState() =>
                    _SheetMessage(text: savedCollectionsUnavailableText),
                  SavedCollectionsAvailable() when membersFailed =>
                    _SheetMessage(
                        text: _networkError,
                        onRetry: () => ref.invalidate(
                            postCollectionIdsProvider(widget.postId))),
                  SavedCollectionsAvailable(:final collections) =>
                    ListView(shrinkWrap: true, children: [
                      _CollectionRow(
                        key: const ValueKey('collection-new'),
                        leading: const _IconCover(AppIcons.add),
                        title: tr('Шинэ цуглуулга'),
                        onTap: collections.length >= savedCollectionsMax
                            ? null
                            : () => _create(collections),
                      ),
                      for (final collection in collections)
                        _CollectionRow(
                          key: ValueKey('collection-${collection.id}'),
                          leading: SizedBox.square(
                            dimension: _rowCover,
                            child: ClipRRect(
                              borderRadius: AppRadii.smR,
                              child:
                                  CollectionCover(postIds: collection.coverPostIds),
                            ),
                          ),
                          title: collection.name,
                          subtitle: tr('{0} пост', [collection.postCount]),
                          selected: _members?.contains(collection.id) ?? false,
                          busy: _busy.contains(collection.id) || _members == null,
                          onTap: () => _toggle(collection),
                        ),
                    ]),
                },
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    AppSpacing.page, AppSpacing.x2, AppSpacing.page, 0),
                child: Semantics(
                  liveRegion: true,
                  child: Text(error,
                      style:
                          AppTextStyles.bodySm.copyWith(color: AppColors.danger)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

const double _rowCover = 44;

class _IconCover extends StatelessWidget {
  const _IconCover(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
        width: _rowCover,
        height: _rowCover,
        decoration: BoxDecoration(
          color: AppColors.bgSurface,
          borderRadius: AppRadii.smR,
        ),
        child: Icon(icon, color: AppColors.textPrimary),
      );
}

class _CollectionRow extends StatelessWidget {
  const _CollectionRow({
    super.key,
    required this.leading,
    required this.title,
    this.subtitle,
    this.selected = false,
    this.busy = false,
    required this.onTap,
  });

  final Widget leading;
  final String title;
  final String? subtitle;
  final bool selected;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final subtitle = this.subtitle;
    return Semantics(
      selected: selected,
      child: ListTile(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: AppSpacing.page),
        leading: leading,
        title: Text(title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.labelLg.copyWith(color: AppColors.textPrimary)),
        subtitle: subtitle == null
            ? null
            : Text(subtitle,
                style: AppTextStyles.caption
                    .copyWith(color: AppColors.textSecondary)),
        trailing: busy
            ? const SizedBox.square(
                dimension: AppSpacing.x5,
                child: CircularProgressIndicator(strokeWidth: 2))
            : selected
                ? Icon(AppIcons.selected,
                    color: AppColors.accentText, semanticLabel: tr('Нэмэгдсэн'))
                : null,
        onTap: busy ? null : onTap,
      ),
    );
  }
}

class _SheetMessage extends StatelessWidget {
  const _SheetMessage({required this.text, this.onRetry}) : loading = false;
  const _SheetMessage.loading()
      : text = '',
        onRetry = null,
        loading = true;

  final String text;
  final VoidCallback? onRetry;
  final bool loading;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.page, vertical: AppSpacing.x6),
        child: loading
            ? const Center(
                child: SizedBox.square(
                    dimension: AppSpacing.x6,
                    child: CircularProgressIndicator(strokeWidth: 2)))
            : Column(mainAxisSize: MainAxisSize.min, children: [
                Text(text,
                    textAlign: TextAlign.center,
                    style: AppTextStyles.bodyMd
                        .copyWith(color: AppColors.textSecondary)),
                if (onRetry != null) ...[
                  const SizedBox(height: AppSpacing.x3),
                  OutlineButton(
                      label: tr('Дахин оролдох'),
                      size: GradientButtonSize.md,
                      fullWidth: false,
                      onPressed: onRetry),
                ],
              ]),
      );
}

// ─────────────────────────── Strip ───────────────────────────

/// "Цуглуулгууд": a horizontal row of the user's collections and a
/// "Шинэ цуглуулга" card. Shows nothing until the backend supports it.
class SavedCollectionsStrip extends ConsumerWidget {
  const SavedCollectionsStrip({super.key, this.padding = AppSpacing.page});

  /// Horizontal page gutter.
  final double padding;

  Future<void> _create(BuildContext context, WidgetRef ref,
      List<SavedCollection> existing) async {
    final taken = {for (final c in existing) c.name.trim().toLowerCase()};
    final service = ref.read(savedCollectionsServiceProvider);
    await showCollectionNameSheet(
      context,
      title: tr('Шинэ цуглуулга'),
      action: tr('Үүсгэх'),
      submit: (name) async {
        if (taken.contains(name.toLowerCase())) {
          return const SavedCollectionsFailure('duplicate').message;
        }
        await service.create(name);
        ref.invalidate(savedCollectionsProvider);
        return null;
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(savedCollectionsProvider).valueOrNull;
    if (state is! SavedCollectionsAvailable) return const SizedBox.shrink();
    final collections = state.collections;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: padding),
          child: Text(tr('Цуглуулгууд'),
              style: AppTextStyles.title.copyWith(color: AppColors.textPrimary)),
        ),
        const SizedBox(height: AppSpacing.x3),
        // Built lazily: each card loads its own cover images.
        SizedBox(
          height: _stripHeight(context),
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: padding),
            itemCount: collections.length + 1,
            itemBuilder: (context, i) {
              if (i == 0) {
                return _StripCard(
                  key: const ValueKey('collections-new'),
                  cover: const _NewCover(),
                  title: tr('Шинэ цуглуулга'),
                  onTap: collections.length >= savedCollectionsMax
                      ? null
                      : () => _create(context, ref, collections),
                );
              }
              final collection = collections[i - 1];
              return _StripCard(
                key: ValueKey('collections-${collection.id}'),
                cover: CollectionCover(
                    postIds: collection.coverPostIds, mosaic: true),
                title: collection.name,
                subtitle: tr('{0} пост', [collection.postCount]),
                onTap: () =>
                    context.push(savedCollectionLocation(collection.id)),
              );
            },
          ),
        ),
      ],
    );
  }

  /// Cover, gap, two title lines and the count line at the current text size.
  static double _stripHeight(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    // Text merges the ambient style (its line height too), so measure that.
    final base = DefaultTextStyle.of(context).style;
    double line(TextStyle style) {
      final painter = TextPainter(
          text: TextSpan(text: tr('Цуглуулга Ag'), style: base.merge(style)),
          textDirection: TextDirection.ltr,
          textScaler: scaler,
          maxLines: 1)
        ..layout();
      final height = painter.height;
      painter.dispose();
      return height;
    }

    return _stripCard +
        AppSpacing.x2 +
        2 * line(AppTextStyles.labelMd) +
        line(AppTextStyles.caption) +
        AppSpacing.x2;
  }
}

const double _stripCard = 112;

class _StripCard extends StatelessWidget {
  const _StripCard(
      {super.key,
      required this.cover,
      required this.title,
      this.subtitle,
      required this.onTap});

  final Widget cover;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final subtitle = this.subtitle;
    return Padding(
      padding: const EdgeInsets.only(right: AppSpacing.x3),
      child: SizedBox(
        width: _stripCard,
        child: Semantics(
          button: true,
          child: InkWell(
            onTap: onTap,
            borderRadius: AppRadii.mdR,
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox.square(
                    dimension: _stripCard,
                    child: ClipRRect(borderRadius: AppRadii.mdR, child: cover),
                  ),
                  const SizedBox(height: AppSpacing.x2),
                  Text(title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.labelMd
                          .copyWith(color: AppColors.textPrimary)),
                  if (subtitle != null)
                    Text(subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.caption
                            .copyWith(color: AppColors.textSecondary)),
                ]),
          ),
        ),
      ),
    );
  }
}

/// The "+" square of the "Шинэ цуглуулга" card.
class _NewCover extends StatelessWidget {
  const _NewCover();

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.bgSurface,
          borderRadius: AppRadii.mdR,
        ),
        child: Center(child: Icon(AppIcons.add, color: AppColors.textPrimary)),
      );
}

// ─────────────────────────── After a save ───────────────────────────

/// "Хадгаллаа" after a new save, with "Цуглуулгад нэмэх" unless the server
/// is known not to support collections yet. The action opens the sheet on
/// the root navigator, so it still works after the post card is gone.
///
/// [onAdd] replaces the default action (reels pause their video first).
Future<void> showSavedSnack(BuildContext context, WidgetRef ref, String postId,
    {bool floating = false, VoidCallback? onAdd}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  final rootContext = Navigator.of(context, rootNavigator: true).context;
  var state = ref.read(savedCollectionsProvider).valueOrNull;
  if (state == null) {
    // First save of the session: wait briefly for the server's answer.
    try {
      state = await ref
          .read(savedCollectionsProvider.future)
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      state = null;
    }
  }
  if (!messenger.mounted) return;
  final offer = state is SavedCollectionsAvailable;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(tr('Хадгаллаа')),
      behavior: floating ? SnackBarBehavior.floating : null,
      duration: Duration(seconds: offer ? 4 : 1),
      persist: false,
      action: offer
          ? SnackBarAction(
              label: tr('Цуглуулгад нэмэх'),
              onPressed: onAdd ??
                  () {
                    if (rootContext.mounted) {
                      showSaveToCollectionSheet(rootContext, postId: postId);
                    }
                  })
          : null,
    ));
}
