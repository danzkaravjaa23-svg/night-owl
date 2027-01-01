import 'dart:async';
import '../../feed/widgets/tag_suggestions.dart';
import '../../../core/utils/auth_return.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/ask_leave.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/constants/avatar_presets.dart';
import '../../../core/constants/community_rules.dart';
import '../../../core/widgets/policy_links.dart';
import '../../../core/widgets/content_review_notice.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/utils/image_compress.dart';
import '../../../core/utils/validators.dart';
import '../providers/auth_provider.dart';
import '../services/account_metadata_service.dart';
import '../../feed/providers/feed_provider.dart';
import '../../feed/providers/reels_provider.dart';
import '../../feed/providers/stories_provider.dart';
import '../../feathers/services/feather_service.dart';
import '../../shell/app_tour.dart' show tourProvider;
import '../../post/services/content_publication.dart'
    show savedModerationStatus;
import '../widgets/auth_ui.dart';
import '../../../models/user_profile.dart';
import '../../../core/l10n/tr.dart';

/// A saved profile name wins over the one-time name supplied by Apple.
@visibleForTesting
String resolveSetupName({
  Map<String, dynamic>? profile,
  Map<String, dynamic>? metadata,
}) {
  for (final value in [
    profile?['full_name'],
    profile?['name'],
    metadata?['full_name']
  ]) {
    if (value is String && value.trim().isNotEmpty) return value;
  }
  return '';
}

class SetupScreen extends StatefulWidget {
  /// Профайлаас "Профайл засах" дарж нээсэн — хадгалсны дараа буцна
  /// (шинэ хэрэглэгчийн анхны setup бол false — хадгалаад Нүүр рүү).
  final bool forceEdit;

  /// Allows a platform picker adapter; cancellation is represented by null.
  final Future<Uint8List?> Function()? avatarPicker;
  final AccountMetadataService? metadataService;
  const SetupScreen(
      {super.key,
      this.forceEdit = false,
      this.avatarPicker,
      this.metadataService});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _usernameCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _bioCtrl = TextEditingController();

  /// New people only: who invited them, for the inviter's feathers ("Өд").
  final _inviterCtrl = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  final _usernameKey = GlobalKey<FormFieldState<String>>();
  final _usernameFocus = FocusNode();
  // Гар дээрх "Дараах" товч хэрэглэгчийн нэрээс танилцуулга руу шилжүүлнэ
  final _bioFocus = FocusNode();
  Uint8List? _avatarBytes;
  String? _avatarUrl; // одоо байгаа аватар (edit mode-д харуулна)
  bool _avatarChanged = false;
  bool _owlsAsked = false; // дүрсүүдийг өөрөө нээсэн
  bool _pickingAvatar = false;
  bool _accountChanged = false;
  List<String> _interests = [];
  bool _loading = false;
  bool _isEditMode = false;
  bool _profileLoading = true; // профайл ачаалж байх үеийн skeleton
  bool _loadFailed = false; // ачаалж чадаагүй — retry харуулна
  bool _draftLoadFailed = false;
  bool _draftCandidateLoaded = false;
  bool _publicProfileReady = true;
  String _reviewStatus = 'approved';
  Map<String, dynamic>? _publicProfile;
  String? _error;
  late final String? _setupUserId;
  StreamSubscription<AuthState>? _authSub;
  bool _profileLoaded = false;
  bool _hasSavedName = false;
  bool _nameEdited = false;
  bool _agreedCommunity = false;
  bool get _needsAgreement =>
      !CommunityRules.isAccepted(SupabaseService.currentUser?.userMetadata);

  /// Профайлаа аль хэдийн дуусгасан хэрэглэгч зөвхөн шинэчлэгдсэн
  /// 18+/дүрмийг зөвшөөрөх шаардлагатай (профайлаас нээгээгүй) — маягтгүй,
  /// зөвшөөрөл-эхэлсэн горим. initState-д нэг удаа тогтооно: зөвшөөрөл
  /// хадгалагдсаны дараа эсвэл гарах үед гарчиг/агуулга анивчихгүй.
  bool _consentOnly = false;
  bool _signingOut = false;

  /// What can be changed here, and how it was loaded.
  Object get _filled => (
        _nameCtrl.text,
        _usernameCtrl.text,
        _bioCtrl.text,
        _interests.join(','),
        _avatarUrl,
        _avatarBytes
      );
  Object? _loaded;

  /// Whether Back may leave at once: no save is under way, and no change would
  /// be lost.
  bool get _mayLeave =>
      _accountChanged ||
      !_loading && (!_profileLoaded || _filled == _loaded);

  /// Back waits for a save, so a save may not take for ever.
  static const _patience = Duration(seconds: 30);

  bool get _canAgree =>
      !_loading && !_signingOut && !_profileLoading && !_accountChanged;

  @override
  void initState() {
    super.initState();
    _isEditMode = widget.forceEdit;
    _consentOnly = !widget.forceEdit &&
        _needsAgreement &&
        SupabaseService.currentUser?.userMetadata?['setup_complete'] == true;
    _setupUserId = SupabaseService.currentUser?.id;
    // Native Apple name metadata may arrive after signedIn opened this route.
    _authSub = SupabaseService.authStream.listen((state) {
      // Өөрийн "Гарах" явагдаж байхад signedOut ирнэ — "бүртгэл өөрчлөгдлөө"
      // гэж харуулахгүй; _signOut өөрөө чиглүүлнэ.
      if (_signingOut) return;
      if (mounted && !_isSetupUser(state.session?.user)) {
        setState(() {
          _accountChanged = true;
          _profileLoading = false;
          _avatarBytes = null;
        });
        return;
      }
      _fillMetadataName(state.session?.user);
    });
    _loadExistingProfile();
  }

  bool _isSetupUser(User? user) =>
      !_accountChanged &&
      _setupUserId != null &&
      user?.id == _setupUserId &&
      SupabaseService.currentUser?.id == _setupUserId;

  bool get _canEdit =>
      !_loading &&
      !_pickingAvatar &&
      !_profileLoading &&
      !_loadFailed &&
      !_draftLoadFailed &&
      _profileLoaded &&
      !_accountChanged;

  void _fillMetadataName(User? user) {
    if (!mounted ||
        !_isSetupUser(user) ||
        !_profileLoaded ||
        _loading ||
        _nameEdited ||
        _hasSavedName ||
        _nameCtrl.text.trim().isNotEmpty) {
      return;
    }
    final name = resolveSetupName(metadata: user?.userMetadata);
    if (name.isNotEmpty) _nameCtrl.text = name;
  }

  Future<void> _loadExistingProfile() async {
    final user = SupabaseService.currentUser;
    if (!_isSetupUser(user)) {
      setState(() {
        _profileLoading = false;
        _accountChanged = true;
      });
      return;
    }
    _profileLoaded = false;
    setState(() {
      _profileLoading = true;
      _loadFailed = false;
      _draftLoadFailed = false;
      _draftCandidateLoaded = false;
    });
    try {
      final data = await Supabase.instance.client
          .from('profiles')
          .select()
          .eq('id', user!.id)
          .maybeSingle();
      if (!mounted || !_isSetupUser(user)) return;
      var editable = data;
      _reviewStatus = data?['moderation_status'] as String? ?? 'approved';
      _publicProfileReady = data?['moderation_public_ready'] != false;
      _publicProfile = _publicProfileReady ? data : null;
      if (data != null &&
          _publicProfileReady &&
          const {'pending', 'rejected'}.contains(_reviewStatus)) {
        try {
          final raw = await Supabase.instance.client
              .rpc('get_own_profile_draft')
              .timeout(const Duration(seconds: 15));
          if (!mounted || !_isSetupUser(user)) return;
          if (raw is! Map ||
              raw['moderation_status'] != _reviewStatus ||
              raw['moderation_public_ready'] != true ||
              (data['moderation_version'] != null &&
                  raw['moderation_version'] != data['moderation_version'])) {
            throw const FormatException('Profile review state changed');
          }
          final candidate = raw['candidate'];
          if (_reviewStatus == 'pending') {
            if (candidate is! Map ||
                candidate['username'] is! String ||
                (candidate['interests'] != null &&
                    (candidate['interests'] is! List ||
                        !(candidate['interests'] as List)
                            .every((value) => value is String))) ||
                !const [
                  'full_name',
                  'bio',
                  'avatar_url',
                  'cover_url'
                ].every((field) =>
                    candidate[field] == null || candidate[field] is String)) {
              throw const FormatException('Missing owner profile candidate');
            }
            editable = {...data, ...Map<String, dynamic>.from(candidate)};
            _draftCandidateLoaded = true;
          }
        } catch (_) {
          if (!mounted || !_isSetupUser(user)) return;
          _draftLoadFailed = true;
        }
      }
      final savedName = resolveSetupName(profile: editable);
      _hasSavedName = savedName.isNotEmpty;
      if (data != null) {
        final username = editable!['username'] as String? ?? '';
        setState(() {
          // setup_complete metadata = профайлаа дуусгасан → засах горим.
          // Байхгүй бол ШИНЭ хэрэглэгч → "үүсгэх" горим (буцах товчгүй).
          _isEditMode = widget.forceEdit ||
              Supabase.instance.client.auth.currentUser
                      ?.userMetadata?['setup_complete'] ==
                  true;
          // A new account through Apple starts with the random letters of a
          // hidden e-mail address: the person chooses their own name.
          _usernameCtrl.text =
              !_isEditMode && UserProfile.isPlaceholderUsername(username)
                  ? ''
                  : username;
          if (!_nameEdited && _hasSavedName) _nameCtrl.text = savedName;
          _bioCtrl.text = editable!['bio'] as String? ?? '';
          final savedAvatar = editable['avatar_url'] as String?;
          _avatarChanged = savedAvatar == null || savedAvatar.trim().isEmpty;
          _avatarUrl = _avatarChanged
              ? NightOwlAvatars.defaultPreset.value
              : savedAvatar;
          _interests = List<String>.from(editable['interests'] ?? []);
          _profileLoading = false;
        });
      } else {
        setState(() {
          // Профайлын мөр байхгүй бол зөвхөн зөвшөөрөл хангалтгүй —
          // шинэ хэрэглэгчийн бүтэн маягт руу шилжинэ.
          _consentOnly = false;
          _avatarUrl = NightOwlAvatars.defaultPreset.value;
          _avatarChanged = true;
          _profileLoading = false;
        });
      }
      _profileLoaded = true;
      // Use the latest currentUser: Apple may have updated metadata while
      // the profile request was still loading.
      _fillMetadataName(SupabaseService.currentUser);
      _loaded = _filled;
    } catch (_) {
      // Чимээгүй унагаахгүй — edit mode-д хоосон формоор bio дарж
      // бичихээс сэргийлж, анхааруулга + retry харуулна
      if (mounted && _isSetupUser(user)) {
        setState(() {
          _profileLoading = false;
          _loadFailed = true;
        });
      }
    }
  }

  @override
  void dispose() {
    _authSub?.cancel();
    _usernameCtrl.dispose();
    _nameCtrl.dispose();
    _bioCtrl.dispose();
    _inviterCtrl.dispose();
    _bioFocus.dispose();
    _usernameFocus.dispose();
    super.dispose();
  }

  // Back (edit mode) — pop хийх юмгүй бол профайл руу
  Future<void> _back() async {
    if (!_mayLeave) {
      if (_loading || !await askToLeave(context) || !mounted) return;
    }
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(AppRoutes.profile);
    }
  }

  Future<void> _pickAvatar() async {
    if (!_canEdit) return;
    final user = SupabaseService.currentUser;
    if (!_isSetupUser(user)) return;
    setState(() {
      _pickingAvatar = true;
      _error = null;
    });
    try {
      Uint8List? bytes;
      if (widget.avatarPicker != null) {
        bytes = await widget.avatarPicker!();
      } else {
        final file = await ImagePicker().pickImage(
          source: ImageSource.gallery,
          imageQuality: AppConstants.imageQuality,
          maxWidth: 400,
        );
        if (file != null) bytes = await file.readAsBytes();
      }
      if (bytes == null || !mounted || !_isSetupUser(user)) return;
      if (bytes.isEmpty) throw StateError('Empty image');
      setState(() {
        _avatarBytes = bytes;
        _avatarChanged = true;
      });
    } catch (_) {
      if (mounted && _isSetupUser(user)) {
        setState(() => _error = tr('Зураг сонгож чадсангүй. Дахин оролдоорой.'));
      }
    } finally {
      if (mounted) setState(() => _pickingAvatar = false);
    }
  }

  void _selectAvatar(NightOwlAvatarPreset preset) {
    if (!_canEdit || !_isSetupUser(SupabaseService.currentUser)) return;
    setState(() {
      _avatarBytes = null;
      _avatarUrl = preset.value;
      _avatarChanged = true;
      _error = null;
    });
  }

  void _toggleInterest(String tag) {
    if (!_canEdit) return;
    setState(() {
      if (_interests.contains(tag)) {
        _interests.remove(tag);
      } else if (_interests.length < 6) {
        _interests.add(tag);
      }
    });
  }

  // Хэрэглэгчийн нэрийн шалгалт — талбарын доор шууд харагдана (TextFormField)
  String? _validateUsername(String? value) {
    return Validators.username(value);
  }

  Future<void> _save() async {
    final destination = AuthReturn.destination;
    // Enter дарж давхар илгээхээс сэргийлнэ
    if (!_canEdit) return;
    // Хэрэглэгчийн нэрийн алдаа талбарын доор inline харагдана
    if (_formKey.currentState?.validate() != true) {
      _usernameFocus.requestFocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_isSetupUser(SupabaseService.currentUser)) return;
        final field = _usernameKey.currentContext;
        if (field != null) Scrollable.ensureVisible(field, alignment: .25);
      });
      return;
    }
    final username = _usernameCtrl.text.trim().toLowerCase();

    final user = Supabase.instance.client.auth.currentUser;
    if (!_isSetupUser(user)) {
      if (mounted) setState(() => _accountChanged = true);
      return;
    }
    final savedUser = user!;
    if (_needsAgreement && !_agreedCommunity) {
      setState(() => _error =
          tr('18 нас хүрсэн бөгөөд хамтын орчны дүрмийг зөвшөөрч байгаагаа баталгаажуулна уу.'));
      return;
    }
    final agreementRequired = _needsAgreement;
    final pendingAvatar = _avatarBytes;
    final selectedAvatar = _avatarUrl ?? NightOwlAvatars.defaultPreset.value;
    final updates = <String, dynamic>{
      'id': savedUser.id,
      'username': username,
      'full_name': _nameCtrl.text.trim(),
      'bio': _bioCtrl.text.trim(),
      'interests': List<String>.from(_interests),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      String? avatarUrl;

      if (pendingAvatar != null) {
        final path =
            '${savedUser.id}/avatar_${DateTime.now().millisecondsSinceEpoch}.jpg';
        final compressed = await compressToJpeg(pendingAvatar, maxDim: 400);
        if (!mounted || !_isSetupUser(savedUser)) return;
        await Supabase.instance.client.storage.from('avatars').uploadBinary(
            path, compressed,
            fileOptions:
                const FileOptions(contentType: 'image/jpeg', upsert: false))
            .timeout(_patience);
        // Each immutable upload already has a unique path. Persist its exact
        // canonical Storage reference; query strings are not media identity.
        avatarUrl =
            Supabase.instance.client.storage.from('avatars').getPublicUrl(path);
      } else if (_avatarChanged) {
        avatarUrl = selectedAvatar;
      }
      if (!mounted || !_isSetupUser(savedUser)) return;
      if (avatarUrl != null) updates['avatar_url'] = avatarUrl;

      // The content guard decides whether the edit is public now or held;
      // the owner can always read the resulting row back.
      final saved = await Supabase.instance.client
          .from('profiles')
          .upsert(updates)
          .select('moderation_status')
          .maybeSingle()
          .timeout(_patience);
      final savedStatus = savedModerationStatus(saved);
      if (!mounted || !_isSetupUser(savedUser)) return;

      // "Профайл дуусгасан" тэмдгийг auth metadata-д тавина — router AuthGate
      // үүгээр л шинэ/бүртгэлтэйг ялгадаг (presence/follow update нөлөөлөхгүй)
      if (savedUser.userMetadata?['setup_complete'] != true ||
          agreementRequired) {
        final applied =
            await (widget.metadataService ?? AccountMetadataService()).update({
          'setup_complete': true,
          if (agreementRequired) ...CommunityRules.acceptance(DateTime.now()),
        }, ownerId: savedUser.id);
        if (!applied) {
          if (mounted) setState(() => _accountChanged = true);
          return;
        }
      }
      if (!mounted || !_isSetupUser(savedUser)) return;
      final container = ProviderScope.containerOf(context, listen: false);
      container.invalidate(currentProfileProvider);
      container.invalidate(feedProvider);
      container.invalidate(reelsProvider);
      container.invalidate(storiesProvider);
      // The router leaves this page as soon as the account is complete. The
      // answer about the inviter comes later, over the page that is there then.
      final messenger = ScaffoldMessenger.maybeOf(context);
      final inviter = _inviterCtrl.text.replaceAll('@', '').trim();
      // A new person: the owl shows them around once they reach the feed.
      void showAround([_]) {
        if (_isSetupUser(savedUser)) {
          container.read(tourProvider.notifier).state = true;
        }
      }

      if (!_isEditMode && inviter.isEmpty) showAround();
      if (!_isEditMode && inviter.isNotEmpty) {
        // Never in the way of joining: a wrong name can be put right later.
        final invited =
            await container.read(featherServiceProvider).nameInviter(inviter);
        if (!_isSetupUser(savedUser)) return;
        final again = invited == InviterAnswer.notFound ||
            invited == InviterAnswer.self ||
            invited == InviterAnswer.unavailable;
        final said = messenger?.showSnackBar(SnackBar(
            content: Text(again
                ? tr('{0} Профайлынхаа "Өд" хэсгээс дахин бичиж болно.', [invited.message])
                : invited.message)));
        // Not before it was read: the dark of the tour would lie over it.
        unawaited(said?.closed.then(showAround));
      }
      if (!mounted) return;
      // An edit changes nothing the router asks. Asked all the same, it would
      // bring this page back and leave the ones below waiting for its end.
      if (!widget.forceEdit) authGate.refresh();
      if (!mounted || !_isSetupUser(savedUser)) return;
      if (widget.forceEdit) {
        // Засах горим — ирсэн газраа буцна (профайл/тохиргоо)
        showPublicationFeedback(context, SavedContentKind.profile, savedStatus);
        context.canPop() ? context.pop() : context.go(AppRoutes.profile);
      } else {
        context.go(destination);
      }
    } on PostgrestException catch (e) {
      if (!mounted || !_isSetupUser(savedUser)) return;
      setState(() => _error = e.code == '23505'
          ? tr('Энэ хэрэглэгчийн нэр аль хэдийн ашиглагдаж байна.')
          : tr('Хадгалахад алдаа гарлаа. Дахин оролдоно уу.'));
    } catch (e) {
      if (mounted && _isSetupUser(savedUser)) {
        setState(
            () => _error = tr('Хадгалахад алдаа гарлаа. Сүлжээгээ шалгана уу.'));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Зөвхөн-зөвшөөрөл горим: профайлын талбарыг дахин шалгах/бичихгүйгээр
  /// _save-ийн яг ижил metadata бичлэгээр зөвшөөрлийг хадгална — өнөөгийн
  /// шалгалтад тэнцэхгүй хуучин профайл хэрэглэгчийг гацаахгүй.
  Future<void> _agreeOnly() async {
    final destination = AuthReturn.destination;
    if (!_canAgree) return;
    final user = SupabaseService.currentUser;
    if (!_isSetupUser(user)) {
      if (mounted) setState(() => _accountChanged = true);
      return;
    }
    final savedUser = user!;
    if (!_agreedCommunity) {
      setState(() => _error =
          tr('18 нас хүрсэн бөгөөд хамтын орчны дүрмийг зөвшөөрч байгаагаа баталгаажуулна уу.'));
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final applied =
          await (widget.metadataService ?? AccountMetadataService()).update({
        'setup_complete': true,
        ...CommunityRules.acceptance(DateTime.now()),
      }, ownerId: savedUser.id);
      if (!applied) {
        if (mounted) setState(() => _accountChanged = true);
        return;
      }
      if (!mounted || !_isSetupUser(savedUser)) return;
      final container = ProviderScope.containerOf(context, listen: false);
      container.invalidate(currentProfileProvider);
      container.invalidate(feedProvider);
      container.invalidate(reelsProvider);
      container.invalidate(storiesProvider);
      authGate.refresh();
      if (!mounted || !_isSetupUser(savedUser)) return;
      context.go(destination);
    } catch (_) {
      if (mounted && _isSetupUser(savedUser)) {
        setState(
            () => _error = tr('Хадгалахад алдаа гарлаа. Сүлжээгээ шалгана уу.'));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // Тохиргооны "Гарах"-тай ижил зам — session цэвэрлээд нэвтрэх нүүр рүү.
  Future<void> _signOut() async {
    if (_signingOut || _loading) return;
    setState(() {
      _signingOut = true;
      _error = null;
    });
    try {
      await Supabase.instance.client.auth.signOut();
      if (mounted) context.go(AppRoutes.authLanding);
    } catch (_) {
      if (!mounted) return;
      // Локал session аль хэдийн цэвэрлэгдсэн (зөвхөн сервер рүү илгээх
      // хэсэг амжаагүй) бол хэрэглэгч гарсан — нэвтрэх нүүр рүү.
      if (SupabaseService.currentUser == null) {
        context.go(AppRoutes.authLanding);
      } else {
        setState(() =>
            _error = tr('Гарч чадсангүй. Холболтоо шалгаад дахин оролдоорой.'));
      }
    } finally {
      if (mounted) setState(() => _signingOut = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        // Android has to know before Back is pressed whether it will ask.
        listenable: Listenable.merge([_nameCtrl, _usernameCtrl, _bioCtrl]),
        builder: (_, page) => PopScope(
          canPop: _mayLeave,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) _back();
          },
          child: page!,
        ),
        child: _page(context),
      );

  Widget _page(BuildContext context) {
    // Beside the keyboard the head left nothing of the field that is typed in.
    final short = MediaQuery.viewInsetsOf(context).bottom > 0 &&
        authRoom(context) < kGreetingRoom;
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      body: Stack(
        children: [
          // ── Futurist Nightscape aura — auth гэр бүлтэй ижил ──
          const AuthAura(),
          // The glass sheet docks to the screen edge; its scroll content pads
          // itself above the home indicator instead.
          SafeArea(
            bottom: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Дээд hero — гарчиг (edit mode-д back chip + h1) ──
                AuthHead(
                  alignment: Alignment.topLeft,
                  child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Зөвхөн-зөвшөөрөл: буцах товчгүй (router буцааж
                      // энд л авчирна) — шалтгааныг шууд хэлнэ.
                      if (_consentOnly) ...[
                        Text(tr('Дүрэм шинэчлэгдлээ'), style: AppTextStyles.h1),
                      ] else if (_isEditMode) ...[
                        Row(children: [
                          GlassBack(onTap: _back),
                          // 44px хүрэх талбартай тул гарчиг хуучин байрандаа,
                          // дискээс 12px (AppHeader-тэй ижил).
                          const SizedBox(width: 10),
                          if (!short)
                          Expanded(
                              child: Text(tr('Профайл засах'),
                                  style: AppTextStyles.h1)),
                        ]),
                      ] else if (!short) ...[
                        Text(tr('Өөрийгөө'), style: AppTextStyles.displayMd),
                        Text(tr('танилцуул'),
                            style: AppTextStyles.displayMd.copyWith(
                                fontStyle: FontStyle.italic,
                                foreground: Paint()
                                  ..shader = AppColors.accentGradient
                                      .createShader(
                                          const Rect.fromLTWH(0, 0, 200, 40)))),
                      ],
                      if (!short) ...[
                      const SizedBox(height: 6),
                      Text(
                          _consentOnly
                              ? tr('Үргэлжлүүлэхийн өмнө 18+ болон хамтын орчны дүрмийг зөвшөөрнө үү.')
                              : tr('Зураг, хэрэглэгчийн нэр, сонирхлоо нэмээрэй'),
                          style: AppTextStyles.bodyMd
                              .copyWith(color: AppColors.textSecondary)),
                      ],
                    ],
                  ),
                )),
                const SizedBox(height: 18),

                // ── Шилэн bottom-sheet — форм / skeleton ──
                Expanded(
                  child: _GlassSheet(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: _profileLoading
                          ? const _FormSkeleton()
                          : _accountChanged
                              ? _accountChangedView()
                              : _consentOnly
                                  ? _consentView()
                                  : _formView(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _accountChangedView() => Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          AuthErrorBox(
              tr('Нэвтэрсэн бүртгэл өөрчлөгдлөө. Профайлаа дахин нээгээрэй.')),
          const SizedBox(height: 18),
          TextButton(
              onPressed: () => context.go(SupabaseService.currentUser == null
                  ? AppRoutes.authLanding
                  : AppRoutes.profile),
              child: Text(tr('Буцах'))),
        ])),
      );

  // Профайл ачаалж чадаагүй анхааруулга + retry. AppColors.warning нь
  // Day-д бараан amber (#8A5A00) тул цайвар дэвсгэр дээр ч уншигдана.
  Widget _loadFailedBanner() => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.warning.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(AppRadii.md),
          border: Border.all(color: AppColors.warning.withValues(alpha: 0.3)),
        ),
        child: Row(children: [
          Icon(Icons.wifi_off_rounded, color: AppColors.warning, size: 16),
          const SizedBox(width: 8),
          Expanded(
              child: Text(tr('Профайл ачаалж чадсангүй'),
                  style: AppTextStyles.bodySm
                      .copyWith(color: AppColors.warning))),
          TextButton(
            onPressed: _loadExistingProfile,
            style: TextButton.styleFrom(
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 8)),
            child: Text(tr('Дахин оролдох'),
                style: AppTextStyles.labelSm
                    .copyWith(color: AppColors.neonCyan, letterSpacing: 0)),
          ),
        ]),
      );

  // 18+ / хамтын орчны дүрэм + заавал тэмдэглэх checkbox + бодлогын холбоос
  Widget _agreementCard({required bool enabled}) => Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: AppColors.bgElevated,
          boxShadow: AppColors.shadowSoft,
          borderRadius: BorderRadius.circular(AppRadii.lg)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr('18+ · Хүндэтгэлтэй хамтын орчин'), style: AppTextStyles.h3),
        const SizedBox(height: 8),
        Text(
            tr('Night Owl нь насанд хүрсэн хэрэглэгчдэд зориулагдсан. '
            'Дарамт, үзэн ядалт, бэлгийн ил тод болон хууль бус контент хориотой. '
            'Асуудалтай контентыг мэдээлж, хэрэглэгчийг блоклож болно.'),
            style: AppTextStyles.bodySm),
        const SizedBox(height: 8),
        Text(CommunityRules.autoCheck, style: AppTextStyles.bodySm),
        Material(
            color: Colors.transparent,
            child: CheckboxListTile(
                key: const ValueKey('setup-community-agreement'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(
                    tr('Би 18 нас хүрсэн бөгөөд нөхцөл, нууцлалын бодлого болон эдгээр дүрмийг зөвшөөрч байна.')),
                value: _agreedCommunity,
                onChanged: enabled
                    ? (value) =>
                        setState(() => _agreedCommunity = value == true)
                    : null)),
        const PolicyLinks(),
      ]));

  /// Хуучин хэрэглэгч — зөвхөн шинэчлэгдсэн дүрмийг зөвшөөрнө. Профайлын
  /// маягтгүй; гарах болон бүртгэл устгах үргэлж боломжтой (мухардалгүй).
  Widget _consentView() => SingleChildScrollView(
        key: const ValueKey('consent'),
        padding: EdgeInsets.fromLTRB(
            20, 24, 20, 20 + MediaQuery.paddingOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _agreementCard(enabled: _canAgree),
            if (_loadFailed) ...[
              const SizedBox(height: 16),
              _loadFailedBanner(),
            ],
            if (_error != null) ...[
              const SizedBox(height: 20),
              AuthErrorBox(_error!),
            ],
            const SizedBox(height: 28),
            GradientButton(
              key: const ValueKey('setup-save'),
              label: _loading ? tr('Хадгалж байна...') : tr('Зөвшөөрч үргэлжлүүлэх'),
              onPressed: _canAgree ? _agreeOnly : null,
              trailing: _loading ? const BtnSpinner() : null,
            ),
            const SizedBox(height: 8),
            Center(
              child: TextButton(
                key: const ValueKey('setup-sign-out'),
                onPressed: _loading || _signingOut ? null : _signOut,
                style: TextButton.styleFrom(minimumSize: const Size(88, 44)),
                child: Text(_signingOut ? tr('Гарч байна…') : tr('Гарах##Sign out'),
                    textAlign: TextAlign.center),
              ),
            ),
            const SizedBox(height: 16),
            Center(
              child: TextButton(
                key: const ValueKey('setup-delete-account'),
                onPressed: _loading || _signingOut || _accountChanged
                    ? null
                    : () => context.push(AppRoutes.deleteAccount),
                style: TextButton.styleFrom(
                    minimumSize: const Size(88, 44),
                    foregroundColor: AppColors.textTertiary,
                    textStyle: AppTextStyles.bodyXs),
                child: Text(tr('Бүртгэл устгах'),
                    textAlign: TextAlign.center),
              ),
            ),
          ],
        ),
      );

  Widget _avatarChoices() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
              child: TextButton.icon(
            key: const ValueKey('setup-upload-avatar'),
            onPressed: _canEdit ? _pickAvatar : null,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 20),
            label: Text(_pickingAvatar
                ? tr('Зураг сонгож байна...')
                : tr('Өөрийн зураг оруулах')),
          )),
          // Somebody with a photo came for the fields below: the owls wait
          // behind a button.
          if (_isEditMode &&
              !_owlsAsked &&
              (_avatarBytes != null ||
                  NightOwlAvatars.isNetworkPhoto(_avatarUrl)))
            Center(
                child: TextButton(
                    key: const ValueKey('setup-show-owls'),
                    onPressed: () => setState(() => _owlsAsked = true),
                    child: Text(tr('Шар шувууны дүрс сонгох'))))
          else ...[
          const SizedBox(height: 16),
          Text(tr('Өөртөө тохирох дүрээ сонго'), style: AppTextStyles.h3),
          const SizedBox(height: 6),
          Text(tr('Шар шувуунаас сонгох эсвэл өөрийн зургаа оруулаарай.'),
              style: AppTextStyles.bodySm
                  .copyWith(color: AppColors.textSecondary)),
          const SizedBox(height: 14),
          LayoutBuilder(builder: (context, constraints) {
            final columns = constraints.maxWidth >= 520 ? 4 : 2;
            final width = (constraints.maxWidth - 12 * (columns - 1)) / columns;
            return Wrap(spacing: 12, runSpacing: 12, children: [
              for (final preset in NightOwlAvatars.all)
                SizedBox(
                    width: width,
                    child: Semantics(
                      label: tr(preset.label),
                      button: true,
                      selected:
                          _avatarBytes == null && _avatarUrl == preset.value,
                      child: Material(
                        key: ValueKey('avatar-preset-${preset.id}'),
                        color:
                            _avatarBytes == null && _avatarUrl == preset.value
                                ? AppColors.accentStart.withValues(alpha: .14)
                                : AppColors.bgSurface,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadii.lg),
                            side: BorderSide(
                                color: _avatarBytes == null &&
                                        _avatarUrl == preset.value
                                    ? AppColors.accentStart
                                    : AppColors.hairline,
                                width: 1.5)),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: _canEdit ? () => _selectAvatar(preset) : null,
                          child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(10, 14, 10, 12),
                              child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Stack(clipBehavior: Clip.none, children: [
                                      AppAvatar(
                                          imageUrl: preset.value, size: 68),
                                      if (_avatarBytes == null &&
                                          _avatarUrl == preset.value)
                                        Positioned(
                                            right: -2,
                                            bottom: -2,
                                            child: Container(
                                                padding:
                                                    const EdgeInsets.all(3),
                                                decoration: BoxDecoration(
                                                    color:
                                                        AppColors.accentStart,
                                                    shape: BoxShape.circle,
                                                    border: Border.all(
                                                        color: AppColors
                                                            .bgElevated,
                                                        width: 2)),
                                                child: const Icon(
                                                    Icons.check_rounded,
                                                    color: Colors.white,
                                                    size: 14))),
                                    ]),
                                    const SizedBox(height: 10),
                                    Text(tr(preset.label),
                                        textAlign: TextAlign.center,
                                        style: AppTextStyles.labelMd.copyWith(
                                            color: AppColors.textPrimary,
                                            fontWeight: FontWeight.w600)),
                                  ])),
                        ),
                      ),
                    )),
            ]);
          }),
          ],
        ],
      );

  Widget _formView() => SingleChildScrollView(
        key: const ValueKey('form'),
        padding: EdgeInsets.fromLTRB(
            20, 24, 20, 20 + MediaQuery.paddingOf(context).bottom),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_draftLoadFailed || _reviewStatus != 'approved') ...[
                Semantics(
                  liveRegion: true,
                  child: Container(
                    key: const ValueKey('profile-review-state'),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.bgSurface,
                      borderRadius: BorderRadius.circular(AppRadii.md),
                    ),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                              _draftLoadFailed
                                  ? tr('Илгээсэн өөрчлөлтийг ачаалж чадсангүй')
                                  : _reviewStatus == 'rejected'
                                      ? tr('Профайлын өөрчлөлтийг зөвшөөрөөгүй')
                                      : tr('Профайлыг шалгаж байна'),
                              style: AppTextStyles.labelLg),
                          const SizedBox(height: 6),
                          Text(
                              _draftLoadFailed
                                  ? tr('Доорх нь өмнө баталсан мэдээлэл. Илгээсэн өөрчлөлтөө алдахгүй байхын тулд дахин ачаалаад засварлана уу.')
                                  : _draftCandidateLoaded
                                      ? tr('Доорх нь таны шалгалтад илгээсэн өөрчлөлт. Баталсны дараа нийтэд харагдана.')
                                      : _publicProfileReady
                                          ? tr('Доорх нь өмнө баталсан профайл. Шинэ өөрчлөлт оруулж дахин шалгуулж болно.')
                                          : tr('Доорх нь таны анхны профайл. Баталсны дараа бусдад харагдана.'),
                              style: AppTextStyles.bodySm),
                          if (_publicProfile != null) ...[
                            const SizedBox(height: 8),
                            Text(
                                tr('Одоо нийтэд харагдах: @{0} · {1}', [_publicProfile!['username'] ?? '', resolveSetupName(profile: _publicProfile)]),
                                style: AppTextStyles.bodyXs),
                          ],
                          if (_draftLoadFailed)
                            TextButton(
                                onPressed: _loadExistingProfile,
                                child: Text(
                                    tr('Илгээсэн өөрчлөлтөө дахин ачаалах'))),
                        ]),
                  ),
                ),
                const SizedBox(height: 20),
              ],
              // Профайл ачаалж чадаагүй анхааруулга + retry
              if (_loadFailed) ...[
                _loadFailedBanner(),
                const SizedBox(height: 20),
              ],

              // ── Avatar hero — 96, story-ring хүрээ + gradient edit badge ──
              Center(
                child: TapScale(
                  onTap: _canEdit ? _pickAvatar : null,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      // Story-ring gradient хүрээ
                      Container(
                        width: 96,
                        height: 96,
                        padding: const EdgeInsets.all(3),
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: AppColors.storyRingGradient,
                        ),
                        child: Container(
                          padding: const EdgeInsets.all(2.5),
                          // Cutout — цайвар горимд sheet-ийн цагаан өнгөтэй нийлнэ
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppColors.isDarkMode
                                ? AppColors.bgBase
                                : AppColors.bgElevated,
                          ),
                          child: _avatarBytes != null
                              ? ClipOval(
                                  child: Image.memory(_avatarBytes!,
                                      key: const ValueKey(
                                          'setup-upload-preview'),
                                      width: 85,
                                      height: 85,
                                      fit: BoxFit.cover))
                              : AppAvatar(
                                  key: const ValueKey('setup-avatar-preview'),
                                  imageUrl: _avatarUrl,
                                  size: 85),
                        ),
                      ),
                      // Gradient edit badge — glow-той, bgBase cutout хүрээ
                      Positioned(
                        bottom: -2,
                        right: -2,
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: AppColors.accentGradient,
                            border: Border.all(
                                color: AppColors.isDarkMode
                                    ? AppColors.bgBase
                                    : AppColors.bgElevated,
                                width: 2.5),
                            boxShadow:
                                AppColors.glowShadow(AppColors.accentStart),
                          ),
                          child: const Icon(Icons.camera_alt,
                              color: Colors.white, size: 15),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              _avatarChoices(),
              const SizedBox(height: 28),

              FieldLabel(tr('Нэр')),
              const SizedBox(height: 8),
              TextFormField(
                  enabled: _canEdit,
                  controller: _nameCtrl,
                  maxLength: 60,
                  style: authFieldStyle,
                  onChanged: (_) => _nameEdited = true,
                  decoration: authInputDec(
                      hint: tr('Таны нэр'), icon: Icons.person_outline_rounded)),
              const SizedBox(height: 18),
              // Username
              FieldLabel(tr('Хэрэглэгчийн нэр')),
              const SizedBox(height: 8),
              TextFormField(
                key: _usernameKey,
                enabled: _canEdit,
                controller: _usernameCtrl,
                focusNode: _usernameFocus,
                style: authFieldStyle,
                textInputAction: TextInputAction.next,
                onFieldSubmitted: (_) => _bioFocus.requestFocus(),
                decoration: authInputDec(
                    hint: '@username', icon: Icons.alternate_email_rounded),
                validator: _validateUsername,
              ),
              const SizedBox(height: 18),

              // Bio
              FieldLabel(tr('Танилцуулга')),
              const SizedBox(height: 8),
              TextFormField(
                enabled: _canEdit,
                controller: _bioCtrl,
                focusNode: _bioFocus,
                maxLines: 3,
                maxLength: 300,
                style: authFieldStyle,
                // Олон мөрт талбар — Enter нь шинэ мөр (илгээхгүй)
                textInputAction: TextInputAction.newline,
                decoration: authInputDec(
                    hint: tr('Шөнийн амьдралд дуртай...'),
                    icon: Icons.edit_note_rounded),
              ),
              const SizedBox(height: 24),

              // Interests
              Text(tr('СОНИРХОЛ'), style: AppTextStyles.sectionLabel),
              const SizedBox(height: 4),
              Text(tr('Хамгийн ихдээ 6-г сонгоно'),
                  style: AppTextStyles.bodyXs
                      .copyWith(color: AppColors.textTertiary)),
              // 6 + the chips' 6.5pt tap padding keeps the old ~12pt gap.
              const SizedBox(height: 6),
              // Rows touch (runSpacing 0): each chip carries 6.5pt vertical
              // padding inside its TapScale, so the 31pt chip gets a 44pt hit
              // area and a 13pt visible gap between rows.
              Wrap(
                spacing: 8,
                runSpacing: 0,
                children: AppConstants.interestOptions.map((tag) {
                  final active = _interests.contains(tag);
                  return TapScale(
                    onTap: () => _toggleInterest(tag),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6.5),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 8),
                        decoration: BoxDecoration(
                          color: active
                              ? AppColors.accentStart.withValues(alpha: 0.18)
                              : AppColors.bgSurface,
                          borderRadius: BorderRadius.circular(AppRadii.pill),
                          // The outline shows the chosen chip only.
                          border: Border.all(
                            color: active
                                ? AppColors.accentStart
                                : Colors.transparent,
                            width: 1.5,
                          ),
                          boxShadow: active
                              ? AppColors.glowShadow(AppColors.accentStart,
                                  alpha: 0.22, blur: 14)
                              : null,
                        ),
                        child: Text(tag,
                            style: AppTextStyles.labelSm.copyWith(
                              // Текстэд зориулсан accent — харанхуй дэвсгэр
                              // дээр сонгоогүй чипээс бүдэг харагдахгүй (DS-01)
                              color: active
                                  ? AppColors.accentText
                                  : AppColors.textSecondary,
                              letterSpacing: 0.2,
                            )),
                      ),
                    ),
                  );
                }).toList(),
              ),

              if (!_isEditMode) ...[
                const SizedBox(height: AppSpacing.x6),
                FieldLabel(tr('Хэн таныг урьсан бэ?')),
                Padding(
                  padding: const EdgeInsets.fromLTRB(2, AppSpacing.x1, 0, 0),
                  child: Text(
                      tr('Нэрийг нь бичвэл таныг нэгдсэнийг найзад тань мэдэгдэж, өд өгнө.'),
                      style: AppTextStyles.bodyXs
                          .copyWith(color: AppColors.textSecondary)),
                ),
                const SizedBox(height: AppSpacing.x2),
                TextField(
                  key: const ValueKey('setup-inviter'),
                  enabled: _canEdit,
                  controller: _inviterCtrl,
                  autocorrect: false,
                  enableSuggestions: false,
                  maxLength: 40,
                  textInputAction: TextInputAction.done,
                  // The names found stand under it, above the keyboard.
                  scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 90),
                  style: authFieldStyle,
                  decoration: authInputDec(
                          hint: tr('Найзын @нэр (заавал биш)'),
                          icon: Icons.waving_hand_outlined)
                      .copyWith(counterText: ''),
                ),
                TagSuggestions(
                    controller: _inviterCtrl,
                    nameOnly: true,
                    padding: const EdgeInsets.only(top: AppSpacing.x2)),
              ],

              // Шинэ хэрэглэгч: зөвшөөрлийн карт хадгалах товчны шууд дээр
              if (_needsAgreement) ...[
                const SizedBox(height: 24),
                _agreementCard(enabled: _canEdit),
              ],

              if (_error != null) ...[
                const SizedBox(height: 20),
                AuthErrorBox(_error!),
              ],

              const SizedBox(height: 32),
              GradientButton(
                key: const ValueKey('setup-save'),
                label: _loading
                    ? tr('Хадгалж байна...')
                    : (_isEditMode ? tr('Хадгалах') : tr('Эхлэх')),
                onPressed: _canEdit ? _save : null,
                trailing: _loading ? const BtnSpinner() : null,
              ),
              const SizedBox(height: 8),
              if (!widget.forceEdit) ...[
                // Буруу Google данс сонгосон хүн эндээс гарч чадна.
                TextButton(
                  key: const ValueKey('setup-sign-out'),
                  onPressed: _loading || _signingOut ? null : _signOut,
                  child: Text(_signingOut
                      ? tr('Гарч байна…')
                      : tr('Гарах, өөр бүртгэлээр нэвтрэх')),
                ),
                TextButton.icon(
                  onPressed: _loading || _accountChanged
                      ? null
                      : () => context.push(AppRoutes.deleteAccount),
                  icon: const Icon(Icons.person_remove_outlined),
                  label: Text(tr('Бүртгэл устгах')),
                ),
              ],
            ],
          ),
        ),
      );
}

// ───────────────────────── setup-only UI bits ─────────────────────────

/// Шилэн bottom-sheet бүрхүүл — дээд radius 28, bgElevated @0.85.
class _GlassSheet extends StatelessWidget {
  final Widget child;
  const _GlassSheet({required this.child});

  static const List<BoxShadow> _lightShadow = [
    BoxShadow(color: Color(0x1F1A0B2E), blurRadius: 30, offset: Offset(0, 12)),
    BoxShadow(color: Color(0x0F1A0B2E), blurRadius: 8, offset: Offset(0, 3)),
  ];

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: AppColors.bgElevated.withValues(alpha: 0.85),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(AppRadii.xl)),
          // Цайвар горимд хар 55% сүүдэр бохир харагдах тул зөөлөн ягаан сүүдэр
          boxShadow: AppColors.isDarkMode ? AppColors.shadowDock : _lightShadow,
        ),
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(AppRadii.xl)),
          child: child,
        ),
      );
}

// ── Профайл ачаалж байх үеийн хөнгөн skeleton — sheet дотор ──
class _FormSkeleton extends StatefulWidget {
  const _FormSkeleton();
  @override
  State<_FormSkeleton> createState() => _FormSkeletonState();
}

class _FormSkeletonState extends State<_FormSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;
  @override
  void initState() {
    super.initState();
    _c = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 900))
      ..repeat(reverse: true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Widget _box(double w, double h, {double r = 10}) => Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
          color: AppColors.bgSurface,
          borderRadius: BorderRadius.circular(r),
        ),
      );

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween<double>(begin: 0.45, end: 0.9)
            .animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut)),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
              20, 24, 20, 20 + MediaQuery.paddingOf(context).bottom),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: _box(96, 96, r: 48)),
              const SizedBox(height: 28),
              _box(120, 12),
              const SizedBox(height: 10),
              _box(double.infinity, 48, r: 14),
              const SizedBox(height: 20),
              _box(90, 12),
              const SizedBox(height: 10),
              _box(double.infinity, 84, r: 14),
              const SizedBox(height: 22),
              _box(80, 12),
              const SizedBox(height: 12),
              Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: List.generate(6, (_) => _box(84, 34, r: 17))),
            ],
          ),
        ),
      );
}
