import '../../feed/providers/repost_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../../../core/widgets/content_review_notice.dart';
import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthState;
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/tab_stack.dart';
import '../../../core/widgets/tab_swipe.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/sculpted_icon.dart';
import '../../../models/story.dart';
import '../../../models/user_profile.dart';
import '../../feed/providers/feed_provider.dart';
import '../../feed/screens/feed_viewer_screen.dart';
import '../../../models/post.dart';
import '../../feed/providers/stories_provider.dart';
import '../../feed/widgets/highlights_row.dart';
import '../../feathers/services/feather_service.dart'
    show featherCount, feathersProvider;
import '../../../core/widgets/feather_icon.dart';
import '../../feed/screens/story_viewer_screen.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../../core/utils/image_uploader.dart';
import '../../../core/utils/image_compress.dart';
import '../../../core/utils/web_media_picker.dart';
import '../widgets/invite_sheet.dart';
import '../widgets/profile_header.dart';
import '../widgets/suggested_people.dart';
import '../utils/app_links.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/post_grid_thumbnail.dart';
import '../../../core/services/media_access.dart' show postThumbnailUrl;
import '../../../core/share/share_sheet.dart';
import '../../feed/services/profile_grid.dart';
import '../../feed/services/saved_collections_service.dart';
import '../../feed/widgets/saved_collections_widgets.dart';
import '../../../core/l10n/tr.dart';

/// Алдааны snackbar: [AppColors.dangerFill] дээр цагаан текст (DS-01).
/// Theme-ийн snackbar текст Day горимд бараан тул өнгийг энд тогтооно.
SnackBar _errorSnackBar(String message) => SnackBar(
    content: Text(message, style: const TextStyle(color: Colors.white)),
    backgroundColor: AppColors.dangerFill);

class ProfileScreen extends ConsumerStatefulWidget {
  final Future<Uint8List?> Function()? coverPicker;
  const ProfileScreen({super.key, this.coverPicker});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> with TabShown {
  int _tab = 0; // 0 = Posts, 1 = Saved, 2 = Reels
  // pull-to-refresh-д grid-ийг re-key хийлгүй (spinner-гүй) чимээгүй шинэчлэх
  final _gridKey = GlobalKey<_PostsGridState>();
  bool _coverBusy = false;
  int _coverRequest = 0;
  String? _profileOwnerId;
  StreamSubscription<AuthState>? _authSub;

  @override
  void initState() {
    super.initState();
    _profileOwnerId = SupabaseService.currentUser?.id;
    _authSub = SupabaseService.authStream.listen((state) {
      final owner = state.session?.user.id;
      if (!mounted || owner == _profileOwnerId) return;
      setState(() {
        _profileOwnerId = owner;
        _coverRequest++;
        _coverBusy = false;
        _tab = 0;
      });
    });
    // Таб руу орох бүрт ПОСТ/дагагчийн тоог шинэчилнэ (өөр газар пост
    // нийтэлсэн/устгасан бол cache-лэгдсэн тоо хуучирсан байдаг).
    // Cache байгаа үед л — анхны ачааллыг хоёр дахин татахгүй.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(currentProfileProvider).hasValue) {
        ref.invalidate(currentProfileProvider);
      }
    });
  }

  /// The tab stays alive between visits; coming back refreshes the counts
  /// quietly (the page keeps showing what it had meanwhile).
  @override
  void onTabShown() {
    if (ref.read(currentProfileProvider).hasValue) {
      ref.invalidate(currentProfileProvider);
    }
  }

  @override
  void dispose() {
    _coverRequest++;
    _authSub?.cancel();
    super.dispose();
  }

  // Профайл засах/үүсгэх — тусгай route (/auth/setup биш: router бүртгэлтэй
  // хэрэглэгчийг /feed руу буцаадаг байсан). Буцахад профайлыг дахин уншина.
  Future<void> _openEditProfile() async {
    await context.push(AppRoutes.editProfile);
    if (mounted) ref.invalidate(currentProfileProvider);
  }

  // Grid дээр пост устсан/шинэчлэгдсэн үед — ПОСТ тоо + feed-ийг зэрэгцүүлнэ
  void _onGridChanged([String? deletedId]) {
    ref.invalidate(currentProfileProvider);
    if (deletedId != null) {
      ref.read(feedProvider.notifier).removeLocal(deletedId);
      ref.read(postsVersionProvider.notifier).state++;
    }
  }

  // Pull-to-refresh — алдаа гарвал console-д uncaught error биш snackbar
  Future<void> _onRefresh() async {
    ref.invalidate(storiesProvider);
    ref.invalidate(savedCollectionsProvider);
    ref.invalidate(suggestedPeopleProvider);
    ref.invalidate(feathersProvider);
    try {
      await Future.wait<void>([
        ref.refresh(currentProfileProvider.future),
        _gridKey.currentState?._refreshInPlace(notify: false) ??
            Future<void>.value(),
      ]);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_errorSnackBar(tr('Шинэчилж чадсангүй')));
      }
    }
  }

  // Cover зураг солих — сонгоод шахаж upload хийгээд profiles.cover_url шинэчилнэ
  Future<void> _changeCover(String uid) async {
    if (_coverBusy || SupabaseService.currentUser?.id != uid) return;
    final request = ++_coverRequest;
    bool isCurrent() =>
        mounted &&
        request == _coverRequest &&
        SupabaseService.currentUser?.id == uid;
    setState(() => _coverBusy = true);
    try {
      final bytes = await (widget.coverPicker ?? pickImageBytes)();
      if (bytes == null || !isCurrent()) return;
      final out = await compressToJpeg(bytes, maxDim: 1600);
      if (!isCurrent()) return;
      final ts = DateTime.now().millisecondsSinceEpoch;
      final url = await ImageUploader.uploadBytes(
          bytes: out, bucket: 'avatars', path: '$uid/cover_$ts.jpg');
      if (!isCurrent()) return;
      if (url == null) throw Exception('upload failed');
      final saved = await SupabaseService.client
          .from('profiles')
          .update({'cover_url': url})
          .eq('id', uid)
          .select('id')
          .maybeSingle();
      if (!isCurrent()) return;
      if (saved == null) throw StateError('Profile was not updated');
      ref.invalidate(currentProfileProvider);
    } catch (_) {
      if (mounted && isCurrent()) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_errorSnackBar(tr('Нүүр зураг хадгалж чадсангүй')));
      }
    } finally {
      if (isCurrent()) setState(() => _coverBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final profileAsync = ref.watch(currentProfileProvider);
    final cached = profileAsync.valueOrNull;

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      body: profileAsync.when(
        // Арын шинэчлэл алдаа өгвөл (ижил хэрэглэгчийн) cache-тэй профайлыг
        // үлдээнэ — бүтэн дэлгэцийн "Алдаа гарлаа" зөвхөн өгөгдөлгүй үед
        skipError:
            cached != null && cached.id == SupabaseService.currentUser?.id,
        loading: () =>
            Center(child: OwlLoading(message: tr('Профайлыг ачаалж байна'))),
        error: (e, _) => Center(
            child: Padding(
          padding: const EdgeInsets.all(24),
          child: OwlLoading(
              state: OwlLoadingState.error,
              message: tr('Профайлыг ачаалж чадсангүй'),
              onRetry: () => ref.invalidate(currentProfileProvider)),
        )),
        data: (profile) {
          if (profile != null &&
              profile.id != SupabaseService.currentUser?.id) {
            return Center(
                child: OwlLoading(message: tr('Профайлыг ачаалж байна')));
          }
          if (profile == null) {
            // Нэвтрээгүй (session дууссан/шууд холбоос) бол нэвтрэх рүү,
            // нэвтэрсэн ч profiles мөр байхгүй бол профайл үүсгэх form руу
            final loggedIn = SupabaseService.currentUser != null;
            return Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                SculptedIcon(AppIcons.profile,
                    color: AppColors.textTertiary, size: 48),
                const SizedBox(height: 16),
                Text(loggedIn ? tr('Профайл олдсонгүй') : tr('Нэвтрээгүй байна'),
                    style: AppTextStyles.h2),
                const SizedBox(height: 12),
                GradientButton(
                  label: loggedIn ? tr('Профайл үүсгэх') : tr('Нэвтрэх'),
                  size: GradientButtonSize.md,
                  fullWidth: false,
                  onPressed: loggedIn
                      ? _openEditProfile
                      : () => context.go(AppRoutes.authLanding),
                ),
              ]),
            );
          }

          // Өөрийн идэвхтэй story (байвал avatar дээр ринг харагдана)
          final myRing = ref.watch(storiesProvider).maybeWhen<StoryRing?>(
                data: (rings) {
                  for (final r in rings) {
                    if (r.userId == profile.id) return r;
                  }
                  return null;
                },
                orElse: () => null,
              );

          return Center(
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: RefreshIndicator(
                    color: AppColors.accentText,
                    backgroundColor: AppColors.bgElevated,
                    // The header draws under the status bar; start the
                    // spinner below it instead of under the Dynamic Island.
                    edgeOffset: MediaQuery.paddingOf(context).top,
                    onRefresh: _onRefresh,
                    child: ScrollConfiguration(
                      behavior: ScrollConfiguration.of(context)
                          .copyWith(dragDevices: {
                        ...ScrollConfiguration.of(context).dragDevices,
                        PointerDeviceKind.mouse,
                        PointerDeviceKind.trackpad,
                      }),
                      // Pulling sideways goes between the tabs below.
                      child: TabSwipe(
                          index: _tab,
                          count: 4,
                          onChanged: (tab) => setState(() => _tab = tab),
                          // On to the tab beside this one, as between the
                          // others.
                          onBefore: () => context.go(AppRoutes.dmList),
                          child: CustomScrollView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            slivers: [
                              SliverToBoxAdapter(
                                  child: ProfileHeader(
                                profile: profile,
                                avatar: _ProfileStoryAvatar(
                                    avatarUrl: profile.avatarUrl,
                                    initial: profile.initial,
                                    ring: myRing),
                                coverBusy: _coverBusy,
                                leading: GlassIconButton(
                                    icon: AppIcons.more,
                                    onMedia: true,
                                    tooltip: tr('Профайлын үйлдлүүд'),
                                    onTap: () => _showActions(profile)),
                                actions: [
                                  GlassIconButton(
                                      icon: Icons.settings_outlined,
                                      onMedia: true,
                                      tooltip: tr('Тохиргоо'),
                                      onTap: () =>
                                          context.push(AppRoutes.settings)),
                                ],
                                buttons: [
                                  ProfileButton(
                                      icon: Icons.edit_outlined,
                                      label: tr('Профайл засах'),
                                      onPressed: _openEditProfile),
                                  ProfileButton(
                                      icon: AppIcons.share,
                                      label: tr('Хуваалцах'),
                                      onPressed: () =>
                                          _shareProfile(context, profile)),
                                ],
                                onEditCover: () => _changeCover(profile.id),
                                onFollowers: () =>
                                    _openFollows(profile.id, 'followers'),
                                onFollowing: () =>
                                    _openFollows(profile.id, 'following'),
                              )),
                              SliverToBoxAdapter(
                                  child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 20),
                                      child: ContentReviewNotice(
                                          status: profile.moderationStatus,
                                          profile: true))),
                              if (UserProfile.isPlaceholderUsername(
                                  profile.username))
                                SliverToBoxAdapter(
                                    child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                            20, 0, 20, 12),
                                        child: _ChooseNameCard(
                                            username: profile.username!,
                                            onPressed: _openEditProfile))),
                              SliverToBoxAdapter(
                                  child: HighlightsRow(
                                      person: profile, mine: true)),
                              SliverToBoxAdapter(
                                  child: _ProfileShortcuts(userId: profile.id)),
                              SliverToBoxAdapter(
                                  child: SuggestedPeople(
                                      foldable: true,
                                      folded: profile.postsCount > 0)),
                              SliverToBoxAdapter(
                                  child: Padding(
                                      padding: EdgeInsets.zero,
                                      child: ProfileContentTabs(
                                          selected: _tab,
                                          onChanged: (tab) =>
                                              setState(() => _tab = tab)))),
                              if (_tab == 1)
                                const SliverToBoxAdapter(
                                    child: Padding(
                                        padding:
                                            EdgeInsets.only(top: AppSpacing.x4),
                                        child: SavedCollectionsStrip())),
                              SliverPadding(
                                  padding: const EdgeInsets.only(top: 2),
                                  sliver: _tab == 3
                                      ? RepostsGrid(userId: profile.id)
                                      : _PostsGrid(
                                          key: _gridKey,
                                          userId: profile.id,
                                          savedOnly: _tab == 1,
                                          reelsOnly: _tab == 2,
                                          version:
                                              ref.watch(postsVersionProvider),
                                          onChanged: _onGridChanged)),
                              const SliverToBoxAdapter(
                                  child: SizedBox(height: AppSpacing.x4)),
                            ],
                          )),
                    ),
                  )));
        },
      ),
    );
  }

  // Профайлыг хуваалцах цонх: Messenger, Facebook, Instagram, Telegram г.м.
  Future<void> _shareProfile(BuildContext context, dynamic profile) async {
    HapticFeedback.lightImpact();
    await showShareSheet(
        context,
        ShareContent(
            url: profileLink(profile.id as String),
            title: profileShareTitle(profile.username as String?)),
        chatMessage: profileChatMessage(profile.id as String));
  }

  Future<void> _openFollows(String userId, String tab) async {
    await context.push('/follows/$userId?tab=$tab');
    if (mounted) ref.invalidate(currentProfileProvider);
  }

  // Root navigator дээрх sheet (DS-02) — dock-ийг бүрхэж бүдгэрүүлнэ. Sheet-ийг
  // зөвхөн өөрийн sheetContext-оор хаана; дараагийн навигаци/snackbar нь
  // хуудасны context-оор (sheet хаагдсаны дараа).
  Future<void> _showActions(UserProfile profile) async {
    await showAppSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
          child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                ListTile(
                    leading: SculptedIcon(AppIcons.share),
                    title: Text(tr('Профайл хуваалцах')),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      _shareProfile(context, profile);
                    }),
                ListTile(
                    leading: const SculptedIcon(Icons.person_add_outlined),
                    title: Text(tr('Найзаа урих')),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      showInviteSheet(context);
                    }),
                ListTile(
                    leading: const SculptedIcon(AppIcons.message),
                    title: Text(tr('Мессежүүд')),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      context.push(AppRoutes.dmList);
                    }),
                ListTile(
                    leading: const SculptedIcon(AppIcons.save),
                    title: Text(tr('Хадгалсан постууд')),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      context.push(AppRoutes.saved);
                    }),
                ListTile(
                    leading: const SculptedIcon(Icons.storefront_outlined),
                    title: Text(tr('Бизнес самбар')),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      context.push(AppRoutes.business);
                    }),
                if (profile.canModerate(ref.read(sessionUserIdProvider)))
                  ListTile(
                      leading: const SculptedIcon(Icons.shield_outlined),
                      title: Text(tr('Админ панел')),
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        if (profile
                            .canModerate(ref.read(sessionUserIdProvider))) {
                          context.push(AppRoutes.adminPanel);
                        }
                      }),
              ]))),
    );
  }
}

/// Shown on my own profile while the username is still the random letters
/// that Sign in with Apple gave: nobody can find me by those.
class _ChooseNameCard extends StatelessWidget {
  final String username;
  final VoidCallback onPressed;
  const _ChooseNameCard({required this.username, required this.onPressed});

  @override
  Widget build(BuildContext context) => Material(
        key: const ValueKey('choose-username'),
        color: AppColors.accentStart.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadii.md),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadii.md),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.x4),
            child: Row(children: [
              Icon(Icons.alternate_email_rounded, color: AppColors.accentText),
              const SizedBox(width: AppSpacing.x3),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tr('Хэрэглэгчийн нэрээ сонгоорой'),
                          style: AppTextStyles.labelLg),
                      Text(
                          tr('Одоогийн @{0} нэрээр найзууд тань таныг олохгүй.', [username]),
                          style: AppTextStyles.bodySm
                              .copyWith(color: AppColors.textSecondary)),
                    ]),
              ),
              Icon(AppIcons.forward, color: AppColors.textTertiary, size: 18),
            ]),
          ),
        ),
      );
}

// ─── Posts grid (cursor pagination / infinite scroll) ───
class _PostsGrid extends StatefulWidget {
  final String userId;
  final bool reelsOnly;
  final bool savedOnly;

  /// postsVersionProvider — өөрчлөгдөхөд grid чимээгүй шинэчлэгдэнэ
  final int version;

  /// Пост устсан/шинэчлэгдсэн үед (ПОСТ тоо, feed-ийг зэрэгцүүлэх).
  /// Устгасан бол [deletedId] дамжина.
  final void Function([String? deletedId])? onChanged;
  const _PostsGrid({
    super.key,
    required this.userId,
    this.reelsOnly = false,
    this.savedOnly = false,
    this.version = 0,
    this.onChanged,
  });

  @override
  State<_PostsGrid> createState() => _PostsGridState();
}

class _PostsGridState extends State<_PostsGrid> {
  static const _pageSize = 30;
  final List<Map<String, dynamic>> _posts = [];
  bool _loading = false;
  bool _hasMore = true;
  bool _error = false; // татах алдаа — жагсаалт дуусснаас ялгаж retry үзүүлнэ
  bool _retryRefresh = false;
  final _deleting = <String>{};
  final _deletedIds = <String>{};
  DateTime? _cursor;
  int _loadedCount = 0;
  int _request = 0;
  // Ачаалал явж байхад ирсэн шинэчлэх хүсэлт — дууссаны дараа ажиллана
  bool _refreshQueued = false;
  bool _queuedNotify = false;
  // Web: tile дээр хулгана байхад браузерын context menu-г түр хаана
  // (баруун товчоор устгах dialog-той давхцахгүй)
  bool _browserMenuOff = false;

  static bool _isVid(String? url) => isVideoUrl(url);

  void _setBrowserMenu(bool enabled) {
    if (!kIsWeb || _browserMenuOff == !enabled) return;
    _browserMenuOff = !enabled;
    enabled
        ? BrowserContextMenu.enableContextMenu()
        : BrowserContextMenu.disableContextMenu();
  }

  @override
  void didUpdateWidget(covariant _PostsGrid old) {
    super.didUpdateWidget(old);
    if (old.userId != widget.userId || old.savedOnly != widget.savedOnly) {
      if (old.userId != widget.userId) {
        _deleting.clear();
        _deletedIds.clear();
      }
      // A new account or source cannot receive results from an older request.
      _request++;
      _posts.clear();
      _cursor = null;
      _hasMore = true;
      _loadedCount = 0;
      _loading = false;
      _error = false;
      _retryRefresh = false;
      _refreshQueued = false;
      _queuedNotify = false;
      _loadMore();
    } else if (old.version != widget.version) {
      _refreshInPlace();
    }
  }

  @override
  void dispose() {
    _request++;
    _setBrowserMenu(true);
    super.dispose();
  }

  // Профайлын постыг (live/reel/зураг) шууд устгах (удаан дарах / баруун товч)
  /// Ids pinned to the top of this profile (at most three), newest pin first.
  List<String> _pinnedIds = const [];

  /// Videos the owner keeps only in the Reels tab (Instagram's
  /// "Show in main profile grid" switched off).
  Set<String> _gridHidden = const {};

  /// Long press on my own post: pin / unpin, or delete.
  Future<void> _tileMenu(String id, {bool isVideo = false}) async {
    final pinned = _pinnedIds.contains(id);
    final hidden = _gridHidden.contains(id);
    // Root sheet (DS-02): pops only with its own `sheet` context.
    final action = await showAppSheet<String>(
      context: context,
      builder: (sheet) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
            leading:
                Icon(pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded),
            title: Text(
                pinned ? tr('Pin-ийг болиулах') : tr('Профайлын дээд талд pin хийх')),
            onTap: () => Navigator.pop(sheet, 'pin')),
        if (isVideo)
          ListTile(
              key: const ValueKey('grid-visibility'),
              leading: Icon(hidden
                  ? Icons.grid_on_rounded
                  : Icons.video_library_outlined),
              title: Text(hidden
                  ? tr('Үндсэн хэсэгт харуулах')
                  : tr('Зөвхөн Бичлэг хэсэгт харуулах')),
              subtitle: Text(hidden
                  ? tr('Постуудын жагсаалтад буцааж гаргана')
                  : tr('Постуудын жагсаалтаас нуугдана')),
              onTap: () => Navigator.pop(sheet, 'grid')),
        ListTile(
            leading: const Icon(Icons.delete_outline_rounded),
            title: Text(tr('Устгах')),
            onTap: () => Navigator.pop(sheet, 'delete')),
      ])),
    );
    if (!mounted || action == null) return;
    if (action == 'delete') return _confirmDeleteTile(id);
    if (action == 'grid') {
      setState(() => _gridHidden =
          hidden ? ({..._gridHidden}..remove(id)) : {..._gridHidden, id});
      try {
        await SupabaseService.client.rpc('set_post_grid_hidden',
            params: {'p_post': id, 'p_hidden': !hidden});
      } catch (_) {
        if (!mounted) return;
        setState(() => _gridHidden =
            hidden ? {..._gridHidden, id} : ({..._gridHidden}..remove(id)));
        ScaffoldMessenger.of(context).showSnackBar(
            _errorSnackBar(tr('Хадгалж чадсангүй. Дахин оролдоно уу.')));
      }
      return;
    }
    try {
      await SupabaseService.client
          .rpc('set_post_pin', params: {'p_post': id, 'p_pinned': !pinned});
      if (mounted) await _refreshInPlace(notify: false);
    } on PostgrestException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(_errorSnackBar(
          e.code == '54000'
              ? tr('Дээд тал нь 3 пост pin хийж болно.')
              : tr('Pin хийж чадсангүй. Дахин оролдоно уу.')));
    } catch (_) {
      // Not a refusal of the server (no network, say): still said aloud.
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          _errorSnackBar(tr('Pin хийж чадсангүй. Дахин оролдоно уу.')));
    }
  }

  Future<void> _confirmDeleteTile(String id) async {
    final owner = SupabaseService.currentUser?.id;
    if (owner == null || owner != widget.userId || !_deleting.add(id)) return;
    bool isCurrent() =>
        mounted &&
        widget.userId == owner &&
        SupabaseService.currentUser?.id == owner;
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          backgroundColor: AppColors.bgElevated,
          title: Text(tr('Устгах уу?')),
          content: Text(tr('Энэ пост/бичлэгийг бүрмөсөн устгана.'),
              style: AppTextStyles.bodySm
                  .copyWith(color: AppColors.textSecondary)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: Text(tr('Болих'),
                    style: AppTextStyles.bodyMd
                        .copyWith(color: AppColors.textSecondary))),
            // Устгах баталгаа — dangerFill дээр цагаан (DS-03)
            FilledButton(
                onPressed: () => Navigator.pop(d, true),
                style: FilledButton.styleFrom(
                    backgroundColor: AppColors.dangerFill,
                    foregroundColor: Colors.white),
                child: Text(tr('Устгах'))),
          ],
        ),
      );
      if (ok != true || !isCurrent()) return;
      // .select() — 0 мөр устсан (өөр tab-д аль хэдийн устгасан) эсэхийг ялгана
      final rows = (await SupabaseService.client
              .from('posts')
              .delete()
              .eq('id', id)
              .eq('user_id', owner)
              .select('id, media_url, media_urls') as List)
          .cast<Map<String, dynamic>>();
      if (mounted && isCurrent()) {
        _deletedIds.add(id);
        unawaited(_removeMedia(rows, owner));
        setState(() => _posts.removeWhere((p) => p['id'] == id));
        widget.onChanged?.call(id);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                rows.isEmpty ? tr('Пост аль хэдийн устсан байна') : tr('Устгагдлаа'))));
      }
    } catch (_) {
      if (mounted && isCurrent()) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_errorSnackBar(tr('Устгаж чадсангүй')));
      }
    } finally {
      if (mounted && widget.userId == owner) _deleting.remove(id);
    }
  }

  // Устгасан постын файлыг Storage API-аар цэвэрлэнэ (best-effort — алдааг
  // үл тоомсорлоно; posts бакетын биш URL (live replay г.м.) алгасна)
  Future<void> _removeMedia(
      List<Map<String, dynamic>> rows, String owner) async {
    const marker = '/object/public/posts/';
    final paths = <String>{};
    for (final r in rows) {
      final urls = [
        if (r['media_url'] is String) r['media_url'] as String,
        ...(r['media_urls'] as List?)?.whereType<String>() ?? <String>[],
      ];
      for (final u in urls) {
        final i = u.indexOf(marker);
        if (i < 0) continue;
        final p = Uri.decodeComponent(
            u.substring(i + marker.length).split('?').first);
        if (p.startsWith('$owner/')) paths.add(p);
      }
      // The grid thumbnail sits next to the first file (missing is fine).
      final first = postThumbnailUrl(r['media_url'] as String?);
      final i = first?.indexOf(marker) ?? -1;
      if (i >= 0) paths.add(first!.substring(i + marker.length));
    }
    if (paths.isEmpty || SupabaseService.currentUser?.id != owner) return;
    try {
      await SupabaseService.client.storage.from('posts').remove(paths.toList());
    } catch (_) {/* файл үлдсэн ч пост устсан — хэрэглэгчид нөлөөгүй */}
  }

  @override
  void initState() {
    super.initState();
    _loadMore();
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore) return;
    _loading = true;
    _error = false;
    final request = ++_request;
    final userId = widget.userId;
    final savedOnly = widget.savedOnly;
    try {
      final page = await _fetchPage(
          userId: userId,
          savedOnly: savedOnly,
          cursor: _cursor,
          limit: _pageSize);
      if (!_isCurrentRequest(request, userId, savedOnly)) return;
      _cursor = page.cursor;
      _hasMore = page.hasMore;
      _loadedCount += page.count;
      _posts.addAll(page.rows.where((row) => !_deletedIds.contains(row['id'])));
    } catch (_) {
      // Түр зуурын алдааг "жагсаалт дууссан" мэт бүү харагдуул — retry үзүүлнэ
      if (_isCurrentRequest(request, userId, savedOnly)) {
        _error = true;
        _retryRefresh = false;
      }
    } finally {
      if (_isCurrentRequest(request, userId, savedOnly)) {
        _loading = false;
        setState(() {});
        _runQueuedRefresh();
      }
    }
  }

  bool _isCurrentRequest(int request, String userId, bool savedOnly) =>
      mounted &&
      request == _request &&
      userId == widget.userId &&
      savedOnly == widget.savedOnly &&
      SupabaseService.currentUser?.id == userId;

  Future<
          ({
            List<Map<String, dynamic>> rows,
            DateTime? cursor,
            bool hasMore,
            int count
          })>
      _fetchPage(
          {required String userId,
          required bool savedOnly,
          required int limit,
          DateTime? cursor}) async {
    const columns = 'id, user_id, media_url, likes_count, created_at';
    if (!savedOnly) {
      var query = SupabaseService.client
          .from('posts')
          .select(columns)
          .eq('user_id', userId);
      if (cursor != null) {
        query = query.lt('created_at', cursor.toIso8601String());
      }
      final data =
          await query.order('created_at', ascending: false).limit(limit);
      var rows = (data as List).cast<Map<String, dynamic>>();
      // Counted before the pinned posts move: they are on page 1 already, so
      // the rows below say nothing about what the server still has.
      final hasMore = rows.length == limit;
      final next = rows.isEmpty
          ? null
          : DateTime.tryParse(rows.last['created_at'] as String? ?? '');
      if (cursor == null) {
        final grid = await ProfileGrid.of(userId);
        _gridHidden = grid.hidden;
        _pinnedIds = grid.pinned;
        rows = await grid.pinnedFirst(rows, columns);
      } else if (_pinnedIds.isNotEmpty) {
        rows = [
          for (final row in rows)
            if (!_pinnedIds.contains(row['id'])) row
        ];
      }
      return (rows: rows, cursor: next, hasMore: hasMore, count: rows.length);
    }
    var query = SupabaseService.client
        .from('saved_posts')
        .select('post_id, created_at')
        .eq('user_id', userId);
    if (cursor != null) {
      query = query.lt('created_at', cursor.toIso8601String());
    }
    final data = await query.order('created_at', ascending: false).limit(limit);
    final saves = (data as List).cast<Map<String, dynamic>>();
    final ids = saves
        .map((save) => save['post_id'])
        .whereType<String>()
        .toSet()
        .toList();
    final posts = ids.isEmpty
        ? <Map<String, dynamic>>[]
        : ((await SupabaseService.client
                .from('posts')
                .select(columns)
                .inFilter('id', ids)) as List)
            .cast<Map<String, dynamic>>();
    final byId = {for (final post in posts) post['id']: post};
    return (
      rows:
          ids.map((id) => byId[id]).whereType<Map<String, dynamic>>().toList(),
      cursor: saves.isEmpty
          ? null
          : DateTime.tryParse(saves.last['created_at'] as String? ?? ''),
      hasMore: saves.length == limit,
      count: saves.length
    );
  }

  void _runQueuedRefresh() {
    if (!_refreshQueued || !mounted) return;
    final notify = _queuedNotify;
    _refreshQueued = false;
    _queuedNotify = false;
    _refreshInPlace(notify: notify);
  }

  // Grid-ийг чимээгүй шинэчлэх (blank flash-гүй) — пост нийтлэх/устгах
  // (postsVersionProvider) болон pull-to-refresh. Хуучин мөрүүд харагдсаар
  // байгаад шинэ мөрүүд ирэхэд солигдоно. Ачаалсан тоогоо хадгалж татна —
  // 30-аар тасалж гулгалтын байрлалыг үсрүүлэхгүй.
  // [notify] — ПОСТ тоог дахин уншуулах (pull-to-refresh өөрөө уншдаг тул false).
  Future<void> _refreshInPlace({bool notify = true}) async {
    if (_loading) {
      _refreshQueued = true;
      _queuedNotify = _queuedNotify || notify;
      return;
    }
    _loading = true;
    _error = false;
    final request = ++_request;
    final userId = widget.userId;
    final savedOnly = widget.savedOnly;
    final limit = _loadedCount > _pageSize ? _loadedCount : _pageSize;
    try {
      final page =
          await _fetchPage(userId: userId, savedOnly: savedOnly, limit: limit);
      if (!_isCurrentRequest(request, userId, savedOnly)) return;
      _posts
        ..clear()
        ..addAll(page.rows.where((row) => !_deletedIds.contains(row['id'])));
      _cursor = page.cursor;
      _hasMore = page.hasMore;
      _loadedCount = page.count;
      if (notify && mounted) widget.onChanged?.call();
    } catch (_) {
      // Шинэчлэл бүтэлгүйтвэл хуучин мөрүүдийг хэвээр үлдээнэ (blank хийхгүй)
      if (_isCurrentRequest(request, userId, savedOnly)) {
        _error = true;
        _retryRefresh = true;
      }
    } finally {
      if (_isCurrentRequest(request, userId, savedOnly)) {
        _loading = false;
        setState(() {});
        _runQueuedRefresh();
      }
    }
  }

  // Detail-аас буцахад — зөвхөн тэр нэг мөрийг шинэчилнэ (устсан бол хасна).
  // Жагсаалтыг тасалдаггүй тул гулгалтын байрлал хадгалагдана.
  Future<void> _refreshOne(String id) async {
    if (widget.savedOnly) {
      await _refreshInPlace(notify: false);
      return;
    }
    final request = _request;
    final userId = widget.userId;
    try {
      final row = await SupabaseService.client
          .from('posts')
          .select('id, user_id, media_url, likes_count, created_at')
          .eq('id', id)
          .maybeSingle();
      if (!_isCurrentRequest(request, userId, false)) return;
      final i = _posts.indexWhere((p) => p['id'] == id);
      if (i < 0) return;
      setState(() {
        if (row == null) {
          _posts.removeAt(i);
        } else {
          _posts[i] = row;
        }
      });
      if (row == null) widget.onChanged?.call(id);
    } catch (_) {/* сүлжээний алдаа — хуучин tile хэвээр */}
  }

  @override
  Widget build(BuildContext context) {
    final shown = widget.reelsOnly
        ? _posts.where((p) => _isVid(p['media_url'] as String?)).toList()
        : widget.savedOnly || _gridHidden.isEmpty
            ? _posts
            : _posts.where((p) => !_gridHidden.contains(p['id'])).toList();
    _shown = shown;

    // Эхний хуудас алдаа өгсөн бөгөөд хоосон бол — retry (хоосон төлөвтэй андуурахгүй)
    if (shown.isEmpty && _error && !_loading) {
      return SliverToBoxAdapter(child: _retryBlock());
    }

    // Хоосон (бүгд ачаалагдсан, алдаагүй) — artistic neon empty state
    if (shown.isEmpty && !_hasMore && !_loading && !_error) {
      return SliverToBoxAdapter(
        child: ProfileEmptyContent(
          kind: widget.savedOnly
              ? ProfileContentKind.saved
              : widget.reelsOnly
                  ? ProfileContentKind.videos
                  : ProfileContentKind.posts,
          onCreate: () => context.push(AppRoutes.createPost),
          onBrowse: () => context.go(AppRoutes.feed),
        ),
      );
    }

    return SliverMainAxisGroup(slivers: [
      SliverGrid(
        // Instagram: 3:4 posts, tall 9:16 Reels.
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            crossAxisSpacing: 1.5,
            mainAxisSpacing: 1.5,
            childAspectRatio: widget.reelsOnly ? 9 / 16 : 3 / 4),
        delegate: SliverChildBuilderDelegate(
          (ctx, i) => _tile(shown[i]),
          childCount: shown.length,
        ),
      ),
      // Footer — алдаа/дуусаагүй байдлаас хамаарна
      SliverToBoxAdapter(
        child: _error
            ? _retryBlock()
            : _hasMore
                ? Builder(builder: (_) {
                    WidgetsBinding.instance
                        .addPostFrameCallback((_) => _loadMore());
                    return Padding(
                      padding: const EdgeInsets.all(24),
                      child: Center(
                          child: OwlLoading(
                              size: 40, message: tr('Нийтлэлүүдийг ачаалж байна'))),
                    );
                  })
                : const SizedBox(height: 24),
      ),
    ]);
  }

  // Татах алдааны retry блок — footer болон эхний хуудсанд ашиглана
  Widget _retryBlock() => Padding(
      padding: const EdgeInsets.all(24),
      child: Center(
          child: OwlLoading(
              state: OwlLoadingState.error,
              size: 44,
              message: tr('Нийтлэлүүдийг ачаалж чадсангүй'),
              onRetry: () {
                if (_loading) return;
                setState(() => _error = false);
                _retryRefresh ? _refreshInPlace(notify: false) : _loadMore();
              })));

  List<Map<String, dynamic>> _shown = const [];
  bool _opening = false;

  Future<void> _openViewer(String id) async {
    if (_opening) return;
    final ids = [for (final p in _shown) p['id'] as String];
    final start = ids.indexOf(id);
    if (start < 0) {
      await context.push('/post/$id');
      return;
    }
    _opening = true;
    try {
      // The grid row has only a few columns; load the full posts once.
      final from = (start - 30).clamp(0, ids.length);
      final window = ids.sublist(from, (start + 30).clamp(0, ids.length));
      final client = SupabaseService.client;
      final rows =
          ((await client.from('posts').select().inFilter('id', window)) as List)
              .cast<Map<String, dynamic>>();
      final authors = {for (final r in rows) r['user_id'] as String};
      final profiles = {
        for (final p in ((await client
                .from('profiles')
                .select('id, username, full_name, avatar_url, is_verified')
                .inFilter('id', authors.toList())) as List)
            .cast<Map<String, dynamic>>())
          p['id']: p
      };
      final me = SupabaseService.currentUser?.id;
      final liked = me == null
          ? <String>{}
          : {
              for (final l in ((await client
                      .from('likes')
                      .select('post_id')
                      .eq('user_id', me)
                      .inFilter('post_id', window)) as List)
                  .cast<Map<String, dynamic>>())
                l['post_id'] as String
            };
      final byId = {for (final r in rows) r['id']: r};
      final posts = [
        for (final pid in window)
          if (byId[pid] != null &&
              (byId[pid]!['media_url'] != null ||
                  (byId[pid]!['media_urls'] as List?)?.isNotEmpty == true))
            Post.fromJson({
              ...byId[pid]!,
              'profiles': profiles[byId[pid]!['user_id']],
              'is_liked_by_me': liked.contains(pid),
            }),
      ];
      final index = posts.indexWhere((p) => p.id == id);
      if (!mounted) return;
      if (index < 0) {
        await context.push('/post/$id');
        return;
      }
      final feed = ProviderScope.containerOf(context, listen: false)
          .read(feedProvider.notifier);
      await Navigator.of(context, rootNavigator: true)
          .push(MaterialPageRoute<void>(
              builder: (_) => FeedViewerScreen(
                    posts: posts,
                    initialIndex: index,
                    onOpenPost: (p) => context.push('/post/${p.id}'),
                    onOpenAuthor: (p) => context.push('/creator/${p.userId}'),
                    onLike: (p, wasLiked) =>
                        feed.toggleLikeById(p.id, wasLiked),
                  )));
    } catch (_) {
      if (mounted) await context.push('/post/$id');
    } finally {
      _opening = false;
    }
  }

  Widget _tile(Map<String, dynamic> post) {
    final mediaUrl = post['media_url'] as String?;
    final likes = post['likes_count'] as int? ?? 0;
    final isVideo = _isVid(mediaUrl);

    final id = post['id'] as String;
    final canDelete = !widget.savedOnly || post['user_id'] == widget.userId;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (canDelete) _setBrowserMenu(false);
      },
      onExit: (_) => _setBrowserMenu(true),
      child: GestureDetector(
        // Instagram: a tapped post opens full screen and you scroll on
        // through the rest of this grid.
        onTap: () async {
          await _openViewer(id);
          if (mounted) _refreshOne(id);
        },
        onLongPress: !canDelete
            ? null
            : widget.savedOnly
                ? () => _confirmDeleteTile(id)
                : () => _tileMenu(id, isVideo: isVideo),
        // Desktop web — баруун товчоор устгах
        onSecondaryTap: canDelete ? () => _confirmDeleteTile(id) : null,
        child: ClipRRect(
          borderRadius: BorderRadius.zero,
          child: Stack(fit: StackFit.expand, children: [
            if (mediaUrl != null && !isVideo)
              PostGridThumbnail(
                  url: mediaUrl,
                  fallback: AuthorizedImage(
                    imageUrl: mediaUrl,
                    fit: BoxFit.cover,
                    memCacheWidth: 400, // grid thumbnail — жижиг decode, хурдан
                    fadeInDuration: const Duration(milliseconds: 150),
                    placeholder: (_, __) =>
                        Container(color: AppColors.bgSurface),
                    errorWidget: (_, __, ___) => Container(
                        color: AppColors.bgSurface,
                        child: Center(
                            child: SculptedIcon(AppIcons.imageBroken,
                                color: AppColors.textTertiary))),
                  ))
            else if (isVideo)
              // Видеоны эхний кадрыг cover болгож харуулна (icon-гүй — grid өөрөө
              // videocam badge нэмдэг; posterOnly нь pointerEvents=none тул дарагдана).
              PostGridThumbnail(
                  url: mediaUrl,
                  fallback: NetworkVideo(
                      url: mediaUrl!, posterOnly: true, showPosterIcon: false))
            else
              Container(
                  color: AppColors.bgSurface,
                  child: Center(
                      child: SculptedIcon(Icons.image_outlined,
                          color: AppColors.textTertiary))),

            if (!widget.savedOnly && _pinnedIds.contains(id))
              const Positioned(
                top: 6,
                left: 6,
                child: IgnorePointer(
                  child: Icon(Icons.push_pin_rounded,
                      color: Colors.white,
                      size: 16,
                      shadows: [Shadow(color: Colors.black54, blurRadius: 6)]),
                ),
              ),
            // Instagram: a small reels mark on video covers in the posts
            // grid; the Reels tab itself needs no mark.
            if (isVideo && !widget.reelsOnly)
              const Positioned(
                top: 6,
                right: 6,
                child: IgnorePointer(
                  child: Icon(Icons.slow_motion_video_rounded,
                      color: Colors.white,
                      size: 18,
                      shadows: [Shadow(color: Colors.black54, blurRadius: 6)]),
                ),
              ),

            if (widget.reelsOnly)
              Positioned(
                bottom: 6,
                left: 6,
                child: Row(children: [
                  const Icon(Icons.play_arrow_outlined,
                      color: Colors.white,
                      size: 16,
                      shadows: [Shadow(color: Colors.black54, blurRadius: 4)]),
                  const SizedBox(width: 2),
                  Text('$likes',
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          shadows: [
                            Shadow(blurRadius: 4, color: Colors.black54)
                          ])),
                ]),
              )
            else if (likes > 0)
              Positioned(
                bottom: 6,
                left: 6,
                child: Row(children: [
                  const SculptedIcon(AppIcons.likeActive,
                      color: Colors.white, size: 12, onDark: true),
                  const SizedBox(width: 3),
                  Text('$likes',
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          shadows: [
                            Shadow(blurRadius: 4, color: Colors.black54)
                          ])),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}

enum ProfileContentKind { posts, saved, videos }

/// Posts [userId] reposted (Instagram's Reposts tab), on my own profile and
/// on theirs.
class RepostsGrid extends StatefulWidget {
  final String userId;
  const RepostsGrid({super.key, required this.userId});
  @override
  State<RepostsGrid> createState() => _RepostsGridState();
}

class _RepostsGridState extends State<RepostsGrid> {
  late Future<List<Map<String, dynamic>>> _rows =
      RepostService.of(widget.userId);

  @override
  Widget build(BuildContext context) =>
      FutureBuilder<List<Map<String, dynamic>>>(
        future: _rows,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return SliverToBoxAdapter(
                child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Center(
                        child: OwlLoading(
                            size: 40, message: tr('Repost-уудыг ачаалж байна')))));
          }
          final rows = snap.data ?? const [];
          if (snap.hasError || rows.isEmpty) {
            return SliverToBoxAdapter(
                child: Padding(
              padding: const EdgeInsets.fromLTRB(32, 48, 32, 48),
              child: Column(children: [
                Icon(Icons.repeat_rounded,
                    size: 40, color: AppColors.textTertiary),
                const SizedBox(height: 12),
                Text(
                    snap.hasError
                        ? tr('Repost-уудыг ачаалж чадсангүй')
                        : tr('Repost хийсэн пост алга'),
                    style: AppTextStyles.labelLg),
                const SizedBox(height: 6),
                // How to repost: only on my own profile.
                if (snap.hasError ||
                    widget.userId == SupabaseService.currentUser?.id)
                  Text(
                      snap.hasError
                          ? tr('Доош татаж дахин оролдоно уу.')
                          : tr('Нийтлэл дээрх ⟲ товчоор таалагдсан постоо энд хуваалцана.'),
                      textAlign: TextAlign.center,
                      style: AppTextStyles.bodySm
                          .copyWith(color: AppColors.textSecondary)),
                if (snap.hasError)
                  TextButton(
                      onPressed: () => setState(
                          () => _rows = RepostService.of(widget.userId)),
                      child: Text(tr('Дахин оролдох'))),
              ]),
            ));
          }
          return SliverGrid(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 1.5,
                mainAxisSpacing: 1.5,
                childAspectRatio: 3 / 4),
            delegate: SliverChildBuilderDelegate((context, i) {
              final url = rows[i]['media_url'] as String?;
              final video = isVideoUrl(url?.split('?').first);
              return Semantics(
                  button: true,
                  label: tr('Пост нээх'),
                  child: GestureDetector(
                    onTap: () => context.push('/post/${rows[i]['id']}'),
                    child: Stack(fit: StackFit.expand, children: [
                      if (url == null)
                        Container(color: AppColors.bgSurface)
                      else if (video)
                        PostGridThumbnail(
                            url: url,
                            fallback: NetworkVideo(
                                url: url,
                                posterOnly: true,
                                showPosterIcon: false))
                      else
                        PostGridThumbnail(
                            url: url,
                            fallback: AuthorizedImage(
                                imageUrl: url,
                                fit: BoxFit.cover,
                                memCacheWidth: 400)),
                      const Positioned(
                        top: 6,
                        right: 6,
                        child: Icon(Icons.repeat_rounded,
                            color: Colors.white,
                            size: 16,
                            shadows: [
                              Shadow(color: Colors.black54, blurRadius: 6)
                            ]),
                      ),
                    ]),
                  ));
            }, childCount: rows.length),
          );
        },
      );
}

/// My feathers and my place collections, side by side: two cards one above
/// the other pushed my own posts off the first screen.
class _ProfileShortcuts extends ConsumerWidget {
  final String userId;
  const _ProfileShortcuts({required this.userId});

  Widget _tile(Key key, Widget icon, String label, VoidCallback onTap) =>
      Expanded(
          child: Material(
              color: AppColors.bgElevated,
              borderRadius: AppRadii.mdR,
              child: InkWell(
                  key: key,
                  onTap: onTap,
                  borderRadius: AppRadii.mdR,
                  child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.x3,
                              vertical: AppSpacing.x2),
                          child: Row(children: [
                            icon,
                            const SizedBox(width: AppSpacing.x2),
                            Expanded(
                                child: Text(label,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyles.labelLg)),
                          ]))))));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Null when the server has no feathers, or did not answer.
    final feathers = ref.watch(feathersProvider).valueOrNull;
    return Padding(
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.page, 0, AppSpacing.page, AppSpacing.x4),
        child: Row(children: [
          if (feathers != null) ...[
            _tile(
                const ValueKey('feather-card'),
                FeatherIcon(size: 20, color: AppColors.accentText),
                tr('{0} өд', [featherCount(feathers.total)]),
                () => context.push(AppRoutes.feathers)),
            const SizedBox(width: AppSpacing.x2),
          ],
          _tile(
              const ValueKey('profile-collections'),
              SculptedIcon(Icons.collections_bookmark_outlined,
                  size: 20, color: AppColors.silver),
              tr('Цуглуулга'),
              () => context.push('/collections/$userId')),
        ]));
  }
}

class ProfileEmptyContent extends StatelessWidget {
  final ProfileContentKind kind;
  final VoidCallback onCreate;
  final VoidCallback onBrowse;
  const ProfileEmptyContent(
      {super.key,
      required this.kind,
      required this.onCreate,
      required this.onBrowse});

  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
      child: Center(
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const OwlEmotion(size: 80),
                const SizedBox(height: 16),
                Text(
                    switch (kind) {
                      ProfileContentKind.posts => tr('Эхний нийтлэлээ нэмээрэй'),
                      ProfileContentKind.saved => tr('Хадгалсан нийтлэл алга'),
                      ProfileContentKind.videos => tr('Бичлэг хараахан алга'),
                    },
                    textAlign: TextAlign.center,
                    style: AppTextStyles.h2),
                const SizedBox(height: 10),
                Text(
                    switch (kind) {
                      ProfileContentKind.posts =>
                        tr('Таны хуваалцсан зураг, бичлэг энд харагдана.'),
                      ProfileContentKind.saved =>
                        tr('Дуртай постын хадгалах товчийг дараарай. Хадгалсан нийтлэлүүд энд цугларна.'),
                      ProfileContentKind.videos =>
                        tr('Постоор хуваалцсан бичлэгүүд тань энэ хэсэгт харагдана.'),
                    },
                    textAlign: TextAlign.center,
                    style: AppTextStyles.bodyMd.copyWith(
                        color: AppColors.textSecondary, height: 1.55)),
                const SizedBox(height: 22),
                GradientButton(
                    label: kind == ProfileContentKind.saved
                        ? tr('Постууд үзэх')
                        : tr('Нийтлэл нэмэх'),
                    fullWidth: false,
                    onPressed:
                        kind == ProfileContentKind.saved ? onBrowse : onCreate),
              ]))));
}

/// Compact profile avatar with a thin violet ring; actual stories remain tappable.
class _ProfileStoryAvatar extends ConsumerWidget {
  final String? avatarUrl;
  final String initial;
  final StoryRing? ring;
  const _ProfileStoryAvatar({
    required this.avatarUrl,
    required this.initial,
    required this.ring,
  });

  // Өөрийн story-г үзэх — root navigator дээр (доод док/FAB viewer-ийг
  // дарахгүй), хаагдмагц үзсэн төлөвийг сэргээхийн тулд stories-г дахин уншина
  Future<void> _openViewer(BuildContext context, WidgetRef ref) async {
    await Navigator.of(context, rootNavigator: true).push(PageRouteBuilder(
        opaque: false,
        pageBuilder: (_, __, ___) => StoryViewerScreen(rings: [ring!]),
        transitionsBuilder: (_, a, __, c) =>
            FadeTransition(opacity: a, child: c)));
    if (context.mounted) ref.invalidate(storiesProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasStory = ring != null;
    return SizedBox(
        width: 96,
        height: 96,
        child: Stack(children: [
          Semantics(
              button: true,
              label: hasStory ? tr('Өөрийн story үзэх') : tr('Story нэмэх'),
              child: GestureDetector(
                  onTap: hasStory
                      ? () => _openViewer(context, ref)
                      : () => context.push(AppRoutes.createStory),
                  child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: Container(
                          width: 96,
                          height: 96,
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AppColors.bgBase,
                              border: Border.all(
                                  width: 2,
                                  color: hasStory
                                      ? AppColors.silver
                                      : AppColors.accentStart)),
                          child: AppAvatar(
                              imageUrl: avatarUrl,
                              initial: initial,
                              size: 88))))),
          Positioned(
              right: 0,
              bottom: 0,
              child: IconButton(
                  tooltip: tr('Story нэмэх'),
                  onPressed: () => context.push(AppRoutes.createStory),
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 44, minHeight: 44),
                  icon: Container(
                      width: 27,
                      height: 27,
                      decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: AppColors.accentStart,
                          border:
                              Border.all(color: AppColors.bgBase, width: 2)),
                      child: const Center(
                          child: SculptedIcon(AppIcons.add,
                              color: Colors.white, size: 17, onDark: true))))),
        ]));
  }
}
