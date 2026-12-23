import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/router/app_router.dart' show AppRoutes;
import '../../../core/services/supabase_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/network_video.dart';
import '../../auth/providers/auth_provider.dart';
import '../services/saved_collections_service.dart';
import '../widgets/saved_collections_widgets.dart';
import '../../../core/l10n/tr.dart';

/// One saved-posts collection: its posts in a grid, with rename, delete and
/// "Цуглуулгаас хасах" (the post stays saved).
class SavedCollectionScreen extends ConsumerStatefulWidget {
  const SavedCollectionScreen({super.key, required this.collectionId});

  final String collectionId;

  @override
  ConsumerState<SavedCollectionScreen> createState() =>
      _SavedCollectionScreenState();
}

class _SavedCollectionScreenState extends ConsumerState<SavedCollectionScreen> {
  List<Map<String, dynamic>> _posts = [];
  DateTime? _next;
  bool _loading = true;
  bool _loadingMore = false;
  bool _error = false;
  bool _unavailable = false;
  int _request = 0;
  String? _scope;
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// A short page leaves nothing to scroll (a mouse wheel would never reach
  /// the end), so the next page is fetched right away.
  void _fillViewport() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _next == null || _loadingMore || !_scroll.hasClients) {
        return;
      }
      if (_scroll.position.maxScrollExtent <= 0) _load(more: true);
    });
  }

  SavedCollectionsService get _service =>
      ref.read(savedCollectionsServiceProvider);

  @override
  void initState() {
    super.initState();
    _scope = ref.read(sessionUserIdProvider);
    _load();
  }

  Future<void> _load({bool more = false}) async {
    if (more && (_loadingMore || _next == null)) return;
    final request = more ? _request : ++_request;
    setState(() {
      if (more) {
        _loadingMore = true;
      } else {
        _loadingMore = false;
        _loading = _posts.isEmpty;
        _error = false;
        _unavailable = false;
      }
    });
    try {
      final page = await _service.postIds(widget.collectionId,
          before: more ? _next : null);
      final ids = page.postIds;
      final rows = ids.isEmpty
          ? const <Map<String, dynamic>>[]
          : ((await SupabaseService.client
                      .from('posts')
                      .select('id, media_url')
                      .inFilter('id', ids)
                      .timeout(const Duration(seconds: 15))) as List)
              .cast<Map<String, dynamic>>();
      if (!mounted || request != _request) return;
      final byId = {for (final row in rows) row['id'] as String: row};
      // Collection order; posts hidden from the viewer (RLS) are skipped.
      final page0 = [
        for (final id in ids)
          if (byId[id] case final row?) row
      ];
      setState(() {
        _posts = more ? [..._posts, ...page0] : page0;
        _next = page.nextBefore;
        _loading = false;
        _loadingMore = false;
      });
      _fillViewport();
    } on SavedCollectionsUnavailable {
      if (!mounted || request != _request) return;
      setState(() {
        _unavailable = true;
        _loading = false;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = !more || _posts.isEmpty;
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  void _changed() {
    ref.invalidate(savedCollectionsProvider);
    _load();
  }

  Future<void> _rename(SavedCollection collection,
      List<SavedCollection> all) async {
    final taken = {
      for (final c in all)
        if (c.id != collection.id) c.name.trim().toLowerCase()
    };
    await showCollectionNameSheet(
      context,
      title: tr('Нэр солих'),
      action: tr('Хадгалах'),
      initial: collection.name,
      submit: (name) async {
        if (taken.contains(name.toLowerCase())) {
          return const SavedCollectionsFailure('duplicate').message;
        }
        await _service.rename(collection.id, name);
        ref.invalidate(savedCollectionsProvider);
        return null;
      },
    );
  }

  Future<void> _delete(SavedCollection collection) async {
    final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text(tr('Цуглуулгыг устгах уу?')),
                content: Text(
                    tr('"{0}" устна. Постууд хадгалсан хэвээр үлдэнэ.', [collection.name])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: Text(tr('Болих'))),
                  // Destructive confirmation (DS-03): white on dangerFill.
                  FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: AppColors.dangerFill,
                          foregroundColor: Colors.white),
                      onPressed: () => Navigator.pop(c, true),
                      child: Text(tr('Устгах')))
                ]));
    if (yes != true || !mounted) return;
    try {
      await _service.delete(collection.id);
      if (!mounted) return;
      ref.invalidate(savedCollectionsProvider);
      context.canPop() ? context.pop() : context.go(AppRoutes.saved);
    } catch (e) {
      _snack(_message(e));
    }
  }

  Future<void> _actions(
      SavedCollection collection, List<SavedCollection> all) async {
    final action = await showAppSheet<String>(
      context: context,
      builder: (s) => SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          AppSheetHeader(title: collection.name),
          ListTile(
              leading: Icon(Icons.edit_outlined, color: AppColors.textPrimary),
              title: Text(tr('Нэр солих')),
              onTap: () => Navigator.of(s).pop('rename')),
          ListTile(
              leading: Icon(Icons.delete_outline_rounded,
                  color: AppColors.danger),
              title: Text(tr('Цуглуулгыг устгах'),
                  style: TextStyle(color: AppColors.danger)),
              onTap: () => Navigator.of(s).pop('delete')),
          const SizedBox(height: AppSpacing.x2),
        ]),
      ),
    );
    if (!mounted) return;
    if (action == 'rename') await _rename(collection, all);
    if (action == 'delete') await _delete(collection);
  }

  Future<void> _postActions(String postId) async {
    final remove = await showAppSheet<bool>(
      context: context,
      builder: (s) => SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
              leading: Icon(AppIcons.collection, color: AppColors.textPrimary),
              title: Text(tr('Цуглуулгаас хасах')),
              subtitle: Text(tr('Пост хадгалсан хэвээр үлдэнэ')),
              onTap: () => Navigator.of(s).pop(true)),
          const SizedBox(height: AppSpacing.x2),
        ]),
      ),
    );
    if (remove != true || !mounted) return;
    try {
      await _service.removePost(widget.collectionId, postId);
      if (!mounted) return;
      ref.invalidate(postCollectionIdsProvider(postId));
      _changed();
    } catch (e) {
      _snack(_message(e));
    }
  }

  String _message(Object error) => switch (error) {
        SavedCollectionsFailure failure => failure.message,
        SavedCollectionsUnavailable _ => savedCollectionsUnavailableText,
        _ => tr('Холбогдож чадсангүй. Дахин оролдоорой.'),
      };

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(text, style: const TextStyle(color: Colors.white)),
        backgroundColor: AppColors.dangerFill));
  }

  @override
  Widget build(BuildContext context) {
    // A different account must not see this list.
    final me = ref.watch(sessionUserIdProvider);
    if (me != _scope) {
      _scope = me;
      _posts = [];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }
    final state = ref.watch(savedCollectionsProvider).valueOrNull;
    final all = state is SavedCollectionsAvailable
        ? state.collections
        : const <SavedCollection>[];
    final collection =
        all.where((c) => c.id == widget.collectionId).firstOrNull;
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      body: SafeArea(
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppHeader.title(
                title: collection?.name ?? tr('Цуглуулга'),
                subtitle: collection == null
                    ? null
                    : tr('{0} пост', [collection.postCount]),
                fallbackLocation: AppRoutes.saved,
                actions: [
                  if (collection != null)
                    GlassIconButton(
                        icon: AppIcons.more,
                        tooltip: tr('Цуглуулгын үйлдэл'),
                        onTap: () => _actions(collection, all)),
                ],
              ),
              Expanded(child: _body()),
            ]),
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(
          child: SizedBox.square(
              dimension: AppSpacing.x8,
              child: CircularProgressIndicator(strokeWidth: 2)));
    }
    if (_unavailable) {
      return Center(
        child: EmptyState(
            icon: AppIcons.collection,
            title: tr('Цуглуулга одоохондоо ажиллахгүй'),
            subtitle: savedCollectionsUnavailableText),
      );
    }
    if (_error) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(tr('Цуглуулгыг ачаалж чадсангүй'),
              style: AppTextStyles.bodyMd
                  .copyWith(color: AppColors.textSecondary)),
          const SizedBox(height: AppSpacing.x4),
          GradientButton(
              label: tr('Дахин оролдох'),
              size: GradientButtonSize.md,
              fullWidth: false,
              onPressed: _load),
        ]),
      );
    }
    return RefreshIndicator(
      color: AppColors.accentText,
      backgroundColor: AppColors.bgElevated,
      onRefresh: () async {
        ref.invalidate(savedCollectionsProvider);
        await _load();
      },
      child: _posts.isEmpty
          ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                SizedBox(height: MediaQuery.sizeOf(context).height * 0.14),
                EmptyState(
                  icon: AppIcons.collection,
                  title: tr('Цуглуулга хоосон'),
                  subtitle:
                      tr('Постыг хадгалаад "Цуглуулгад нэмэх"-ийг сонгоод энд нэмнэ.'),
                ),
              ],
            )
          : NotificationListener<ScrollEndNotification>(
              onNotification: (n) {
                if (n.metrics.extentAfter < 400) _load(more: true);
                return false;
              },
              child: GridView.builder(
                controller: _scroll,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(AppSpacing.page,
                    AppSpacing.x1, AppSpacing.page, AppSpacing.x6),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: AppSpacing.x1,
                    crossAxisSpacing: AppSpacing.x1),
                itemCount: _posts.length,
                itemBuilder: (context, i) => _tile(_posts[i]),
              ),
            ),
    );
  }

  Widget _tile(Map<String, dynamic> post) {
    final id = post['id'] as String;
    final url = post['media_url'] as String?;
    final video = isVideoUrl(url?.split('?').first);
    return Semantics(
      button: true,
      label: tr('Пост##Post'),
      child: GestureDetector(
        onTap: () async {
          await context.push('/post/$id');
          if (mounted) _changed();
        },
        onLongPress: () => _postActions(id),
        child: ClipRRect(
          borderRadius: AppRadii.smR,
          child: Stack(fit: StackFit.expand, children: [
            if (url == null)
              ColoredBox(color: AppColors.bgSurface)
            else if (video)
              NetworkVideo(url: url, posterOnly: true, showPosterIcon: false)
            else
              AuthorizedImage(
                  imageUrl: url,
                  fit: BoxFit.cover,
                  memCacheWidth: 360,
                  placeholder: (_, __) =>
                      ColoredBox(color: AppColors.bgSurface),
                  errorWidget: (_, __, ___) => ColoredBox(
                      color: AppColors.bgSurface,
                      child: Icon(AppIcons.imageBroken,
                          color: AppColors.textTertiary))),
            if (video)
              const Positioned(
                  top: AppSpacing.x2,
                  right: AppSpacing.x2,
                  child: Icon(Icons.play_circle_fill,
                      size: AppSpacing.x5, color: Colors.white70)),
          ]),
        ),
      ),
    );
  }
}
