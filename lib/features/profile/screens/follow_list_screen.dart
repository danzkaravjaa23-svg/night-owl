import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart';
import '../../feed/providers/follow_refresh.dart';
import '../providers/follow_provider.dart';
import '../../../core/l10n/tr.dart';

/// Дагагч / Дагаж буй хүмүүсийн жагсаалт — таб солих боломжтой.
/// Мөр бүр дээр follow/unfollow товч (өөрөөс бусад хүнд).
class FollowListScreen extends ConsumerStatefulWidget {
  final String userId;
  final bool showFollowers; // true=Дагагч, false=Дагаж буй
  const FollowListScreen({
    super.key,
    required this.userId,
    this.showFollowers = true,
  });

  @override
  ConsumerState<FollowListScreen> createState() => _FollowListScreenState();
}

class _FollowListScreenState extends ConsumerState<FollowListScreen> {
  late bool _followers = widget.showFollowers;
  bool _loading = true;
  bool _error = false; // ачаалал бүтэлгүйтсэн эсэх (хоосон төлөвөөс ялгах)
  List<Map<String, dynamic>> _people = const [];
  int _rows = 0; // how many of the list the server has sent
  bool _more = false; // the last page was a full one: perhaps more follow
  bool _loadingMore = false, _moreFailed = false;
  Set<String> _iFollow = {};
  Set<String> _requested = {};
  final _busy = <String>{}; // товч дарж байгаа id-ууд
  int _reqToken = 0; // таб солих race-аас сэргийлэх токен

  String? get _me => SupabaseService.currentUser?.id;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(FollowListScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userId != widget.userId ||
        oldWidget.showFollowers != widget.showFollowers) {
      _followers = widget.showFollowers;
      _resetList();
      _load();
    }
  }

  void _resetList() {
    _people = const [];
    _rows = 0;
    _more = false;
    _iFollow = {};
    _requested = {};
    _loading = true;
    _error = false;
  }

  void _selectTab(bool followers) {
    if (_followers == followers) return;
    setState(() {
      _followers = followers;
      _resetList();
    });
    _load();
  }

  Future<Set<String>> _outgoingRequests(String? me) async {
    if (me == null) return {};
    final rows = await SupabaseService.client
        .from('follow_requests')
        .select('target_id')
        .eq('requester_id', me);
    return {for (final row in rows) row['target_id'] as String};
  }

  void _toast(String msg) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2)));

  Future<void> _load() async {
    // Хүсэлт бүрт токен — сүүлчийнх нь л _people-д бичнэ (таб солих гулгалтаас сэргийлнэ)
    final token = ++_reqToken;
    final me = _me;
    final wantFollowers = _followers;
    // Анхны/хоосон үед л бүтэн spinner; refresh үед хуучин мөрүүд харагдана
    setState(() {
      _error = _moreFailed = false;
      if (_people.isEmpty) _loading = true;
    });
    // No fewer than were shown: who is further down stays there.
    const page = FollowService.pageSize;
    final limit = (_rows ~/ page + 1) * page;
    try {
      final results = await Future.wait([
        wantFollowers
            ? FollowService.getFollowers(widget.userId, limit: limit)
            : FollowService.getFollowing(widget.userId, limit: limit),
        FollowService.myFollowingIds(),
        _outgoingRequests(me),
      ]);
      if (!mounted || token != _reqToken || me != _me) return;
      final sent = results[0] as FollowPage;
      setState(() {
        _people = sent.people;
        _rows = sent.rows;
        // Not "== limit": the server sends a thousand at most.
        _more = _rows > 0 && _rows % page == 0;
        _iFollow = results[1] as Set<String>;
        _requested = results[2] as Set<String>;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || token != _reqToken || me != _me) return;
      setState(() {
        _loading = false;
        _error = true;
      });
    }
  }

  /// The next hundred, once the end of the list is near.
  Future<void> _loadMore() async {
    if (_loadingMore || !_more) return;
    final token = _reqToken;
    setState(() {
      _loadingMore = true;
      _moreFailed = false;
    });
    try {
      final sent = _followers
          ? await FollowService.getFollowers(widget.userId, offset: _rows)
          : await FollowService.getFollowing(widget.userId, offset: _rows);
      if (!mounted || token != _reqToken) return;
      // Somebody new at the top moves the pages, so one can come twice.
      final shown = {for (final person in _people) person['id']};
      setState(() {
        _rows += sent.rows;
        _more = sent.rows == FollowService.pageSize;
        _people = [
          ..._people,
          for (final person in sent.people)
            if (!shown.contains(person['id'])) person,
        ];
      });
    } catch (_) {
      if (mounted && token == _reqToken) setState(() => _moreFailed = true);
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  /// Whether leaving [id] hides what I saw of them; yes when unknown.
  Future<bool> _isPrivate(String id) async {
    try {
      final row = await SupabaseService.client
          .from('profiles')
          .select('is_private')
          .eq('id', id)
          .maybeSingle();
      return row?['is_private'] != false;
    } catch (_) {
      return true;
    }
  }

  Future<void> _toggle(String id) async {
    final me = _me;
    if (me == null || id.isEmpty || id == me || _busy.contains(id)) return;
    final wasFollowing = _iFollow.contains(id);
    final wasRequested = _requested.contains(id);
    HapticFeedback.lightImpact();
    // A refresh started before this mutation must not replace the new status.
    ++_reqToken;
    setState(() {
      _busy.add(id);
      _loading = false;
    });
    try {
      final status =
          await DiscoveryService().follow(id, !wasFollowing && !wasRequested);
      final hides = wasFollowing && await _isPrivate(id);
      if (!mounted || me != _me) return;
      setState(() {
        status == 'following' ? _iFollow.add(id) : _iFollow.remove(id);
        status == 'requested' ? _requested.add(id) : _requested.remove(id);
      });
      if (hides) {
        ref.read(socialVersionProvider.notifier).state++;
      } else {
        refreshAfterFollow(ref.invalidate);
      }
      ref.invalidate(currentProfileProvider);
      // Reload the currently selected tab after the server change, including
      // when the user switched tabs while the mutation was in flight.
      _load();
    } catch (_) {
      if (mounted && me == _me) {
        _toast(tr('Үйлдэл амжилтгүй, дахин оролдоно уу'));
      }
    } finally {
      if (mounted && me == _me) setState(() => _busy.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(sessionUserIdProvider, (_, __) {
      setState(() {
        _resetList();
        _busy.clear();
      });
      _load();
    });
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      // ── Дээд бар — нэгдсэн толгой (DS-06) ──
      appBar: AppHeader.title(
          title: tr('Хүмүүс'), fallbackLocation: AppRoutes.profile),
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          // ── Таб солигч — pill segmented ──
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: AppColors.bgSurface,
                borderRadius: BorderRadius.circular(AppRadii.pill),
              ),
              child: Row(children: [
                _TabBtn(
                    label: tr('Дагагч'),
                    selected: _followers,
                    onTap: () => _selectTab(true)),
                _TabBtn(
                    label: tr('Дагаж буй'),
                    selected: !_followers,
                    onTap: () => _selectTab(false)),
              ]),
            ),
          ),
          // ── Жагсаалт ──
          Expanded(child: _body()),
        ]),
      ),
    );
  }

  Widget _body() {
    // Зөвхөн жагсаалт хоосон + анх ачаалж байх үед л бүтэн skeleton
    if (_loading && _people.isEmpty) return _skeleton();
    if (_error && _people.isEmpty) return _errorState();
    return RefreshIndicator(
      color: AppColors.neonCyan,
      backgroundColor: AppColors.bgElevated,
      onRefresh: _load,
      child: _people.isEmpty && !_more
          ? _emptyScrollable()
          : ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                  20, 4, 20, 24 + MediaQuery.paddingOf(context).bottom),
              itemCount: _people.length + (_error ? 1 : 0) + (_more ? 1 : 0),
              separatorBuilder: (_, __) => const SizedBox(height: 4),
              itemBuilder: (_, i) {
                if (_error && i == 0) return _refreshError();
                final at = i - (_error ? 1 : 0);
                return at < _people.length ? _row(_people[at]) : _end();
              },
            ),
    );
  }

  Widget _end() {
    if (_moreFailed) {
      return Center(
          child: TextButton(
              onPressed: _loadMore, child: Text(tr('Дахин оролдох'))));
    }
    // Built only when it comes near.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadMore();
    });
    return const Padding(
        padding: EdgeInsets.all(AppSpacing.x4),
        child: Center(
            child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2))));
  }

  Widget _refreshError() => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('Жагсаалтыг шинэчилж чадсангүй. Өмнөх мэдээллийг харуулж байна.'),
              style: AppTextStyles.bodySm),
          TextButton(onPressed: _load, child: Text(tr('Дахин оролдох'))),
        ]),
      );

  // Анхны ачаалалд — spinner-ийн оронд зөөлөн skeleton мөрүүд
  Widget _skeleton() => ListView.separated(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
        itemCount: 7,
        separatorBuilder: (_, __) => const SizedBox(height: 4),
        itemBuilder: (_, i) => i == 0
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: OwlLoading(
                    size: 40,
                    message: _followers
                        ? tr('Дагагчдыг ачаалж байна')
                        : tr('Дагаж буй хүмүүсийг ачаалж байна')))
            : const _RowSkeleton(),
      );

  // Ачаалал бүтэлгүйтсэн — хоосон төлөвөөс ялгаатай (дахин оролдох товчтой)
  Widget _errorState() => ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 80, 20, 24),
        children: [
          Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.cloud_off_outlined,
                color: AppColors.textTertiary, size: 48),
            const SizedBox(height: 12),
            Text(tr('Ачаалж чадсангүй'),
                textAlign: TextAlign.center,
                style: AppTextStyles.bodyMd
                    .copyWith(color: AppColors.textSecondary)),
            const SizedBox(height: 14),
            Center(
              // Хуудасны primary (DS-03): бусад алдааны төлөвтэй ижил
              // GradientButton md, агуулгынхаа өргөнөөр.
              child: GradientButton(
                  label: tr('Дахин оролдох'),
                  size: GradientButtonSize.md,
                  fullWidth: false,
                  onPressed: _load),
            ),
          ]),
        ],
      );

  // Хоосон төлөв — pull-to-refresh ажиллахын тулд scrollable
  Widget _emptyScrollable() => ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 80, 20, 24),
        children: [
          Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(
                _followers
                    ? Icons.group_outlined
                    : Icons.person_search_outlined,
                color: AppColors.textTertiary,
                size: 48),
            const SizedBox(height: 12),
            Text(_followers ? tr('Дагагч алга байна') : tr('Хэнийг ч дагаагүй байна'),
                textAlign: TextAlign.center,
                style: AppTextStyles.bodyMd
                    .copyWith(color: AppColors.textTertiary)),
          ]),
        ],
      );

  // Цэвэр template мөр — карт хүрээгүй: avatar 44 + нэр + pill товч
  Widget _row(Map<String, dynamic> p) {
    final id = p['id'] as String? ?? '';
    final username = p['username'] as String? ?? 'user';
    final fullName = p['full_name'] as String?;
    final avatar = p['avatar_url'] as String?;
    final verified = p['is_verified'] == true;
    final isMe = id == _me;
    final following = _iFollow.contains(id);
    final busy = _busy.contains(id);
    // AppAvatar initial-д зөвхөн эхний тэмдэгт (бүтэн нэр өгвөл дугуйнаас халина)
    final initial = username.isNotEmpty ? username[0] : '?';

    final button = _RowFollowBtn(
      following: following,
      requested: _requested.contains(id),
      busy: busy,
      onTap: () => _toggle(id),
    );
    final identity = Row(children: [
      AppAvatar(imageUrl: avatar, initial: initial, size: 44),
      const SizedBox(width: 14),
      Expanded(
          child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(children: [
            Flexible(
                child: Text(username,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.labelLg.copyWith(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0))),
            if (verified) ...[
              const SizedBox(width: 4),
              Icon(Icons.verified_rounded,
                  semanticLabel: tr('Баталгаажсан'),
                  color: AppColors.neonCyan,
                  size: 15),
            ],
          ]),
          if (fullName != null && fullName.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(fullName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.bodySm
                    .copyWith(color: AppColors.textSecondary)),
          ],
        ],
      )),
    ]);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: LayoutBuilder(builder: (context, constraints) {
        final stacked = constraints.maxWidth < 360 &&
            MediaQuery.textScalerOf(context).scale(14) > 18;
        final profileLink = InkWell(
          onTap: id.isEmpty ? null : () => context.push('/creator/$id'),
          borderRadius: BorderRadius.circular(AppRadii.md),
          child: Semantics(
              button: true,
              child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: identity)),
        );
        final canFollow = !isMe && _me != null && id.isNotEmpty;
        if (stacked) {
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                profileLink,
                if (canFollow) ...[
                  const SizedBox(height: 6),
                  Align(alignment: Alignment.centerRight, child: button),
                ],
              ]);
        }
        return Row(children: [
          Expanded(child: profileLink),
          if (canFollow) ...[const SizedBox(width: 10), button],
        ]);
      }),
    );
  }
}

// ── Мөрийн skeleton (анхны ачаалалд) — цэвэр мөртэй ижил хэмжээс ──
class _RowSkeleton extends StatelessWidget {
  const _RowSkeleton();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                  shape: BoxShape.circle, color: AppColors.bgSurface)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                    height: 12,
                    width: 120,
                    decoration: BoxDecoration(
                        color: AppColors.bgSurface,
                        borderRadius: BorderRadius.circular(6))),
                const SizedBox(height: 7),
                Container(
                    height: 10,
                    width: 80,
                    decoration: BoxDecoration(
                        color: AppColors.bgSurface,
                        borderRadius: BorderRadius.circular(6))),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Container(
              width: 96,
              height: 36,
              decoration: BoxDecoration(
                  color: AppColors.bgSurface,
                  borderRadius: BorderRadius.circular(AppRadii.pill))),
        ]),
      );
}

// ── Таб товч (pill segmented) ──
class _TabBtn extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _TabBtn(
      {required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => Expanded(
        child: MergeSemantics(
            child: Semantics(
          selected: selected,
          child: AnimatedContainer(
            duration: AppMotion.duration(context, AppMotion.exit),
            decoration: BoxDecoration(
              gradient: selected ? AppColors.accentGradient : null,
              borderRadius: BorderRadius.circular(AppRadii.pill),
            ),
            child: TextButton(
              onPressed: onTap,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 44),
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                foregroundColor:
                    selected ? Colors.white : AppColors.textSecondary,
              ),
              child: Text(label,
                  textAlign: TextAlign.center,
                  style: AppTextStyles.labelMd.copyWith(
                      color: selected ? Colors.white : AppColors.textSecondary,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0)),
            ),
          ),
        )),
      );
}

/// Мөрийн дагах товч (DS-03): дагаагүй үед primary [GradientButton],
/// дагасан/хүсэлттэй үед secondary [OutlineButton]. Хоёулаа агуулгынхаа
/// өргөнтэй 36px pill, 44px хүрэх талбартай.
class _RowFollowBtn extends StatelessWidget {
  final bool following;
  final bool requested;
  final bool busy;
  final VoidCallback onTap;
  const _RowFollowBtn(
      {required this.following,
      required this.requested,
      required this.busy,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    if (!following && !requested) {
      return GradientButton(
          label: tr('Дагах'),
          size: GradientButtonSize.sm,
          fullWidth: false,
          busy: busy,
          onPressed: onTap);
    }
    return OutlineButton(
        label: requested ? tr('Хүсэлттэй') : tr('Дагасан'),
        size: GradientButtonSize.sm,
        fullWidth: false,
        // Хүсэлт явж байхад owl — GradientButton-ий busy төлөвтэй ижил
        icon: busy ? const OwlLoading(size: 16, compact: true) : null,
        onPressed: busy ? null : onTap);
  }
}
