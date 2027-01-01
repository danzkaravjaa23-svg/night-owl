import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/image_uploader.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/ask_leave.dart';
import '../../../core/widgets/content_review_notice.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/router/app_router.dart';
import 'package:latlong2/latlong.dart';
import '../../auth/providers/auth_provider.dart';
import '../../map/providers/venue_provider.dart';
import '../../map/widgets/location_picker.dart';
import '../../../models/venue.dart';
import '../../post/services/content_publication.dart';
import '../services/venue_editor_service.dart';
import '../../../core/l10n/tr.dart';
import '../widgets/place_request_note.dart';

/// Газрын төрөл — түлхүүр нь өгөгдлийн санд (venue_type) хэвээр англиар
/// хадгалагдана, харин дэлгэц дээр монголоор харагдана.
Map<String, String> get _kVenueTypes => <String, String>{
  'bar': tr('Бар'),
  'lounge': tr('Лаунж'),
  'nightclub': tr('Шөнийн клуб'),
  'pub': tr('Паб'),
  'restaurant': tr('Ресторан'),
  'cafe': tr('Кафе'),
  'rooftop': tr('Дээвэр бар'),
  'karaoke': tr('Караоке'),
  'jazz': tr('Жазз'),
};

class VenueEditScreen extends ConsumerStatefulWidget {
  final String? venueId;

  /// Opens an empty form for another place instead of the owner's first one.
  final bool createNew;
  final VenueEditorService? service;
  final Future<Uint8List?> Function()? coverPicker;
  const VenueEditScreen(
      {super.key,
      this.venueId,
      this.createNew = false,
      this.service,
      this.coverPicker});
  @override
  ConsumerState<VenueEditScreen> createState() => _VenueEditScreenState();
}

class _VenueEditScreenState extends ConsumerState<VenueEditScreen> {
  final _nameCtrl = TextEditingController();
  final _districtCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _latCtrl = TextEditingController();
  final _lngCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _openCtrl = TextEditingController();
  final _closeCtrl = TextEditingController();
  late final _fields = [
    _nameCtrl,
    _districtCtrl,
    _addressCtrl,
    _descCtrl,
    _latCtrl,
    _lngCtrl,
    _phoneCtrl,
    _openCtrl,
    _closeCtrl,
  ];
  String _type = 'bar';
  String? _venueId;
  String? _coverUrl;
  Uint8List? _coverBytes;
  bool _loading = true;
  bool _busy = false;
  bool _picking = false;
  bool _invalidated = false;
  bool _loadFailed =
      false; // ачаалал бүтэлгүйтвэл save-ийг хориглоно (давхар venue үүсэхээс сэргийлнэ)
  String? _error;

  late final VenueEditorService _service;
  late final PublicationSession _session;
  StreamSubscription<void>? _authSubscription;

  bool get _active => mounted && !_invalidated && _session.isCurrent;
  bool get _canEdit =>
      _active && !_loading && !_loadFailed && !_busy && !_picking;

  /// What the form says now, and what it said when it opened.
  String get _draft =>
      [_type, for (final field in _fields) field.text].join('\n');
  late String _opened = _draft;
  bool get _changed =>
      !_invalidated && (_coverBytes != null || _draft != _opened);

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? VenueEditorService();
    _session = _service.captureSession();
    void check([Object? _]) {
      if (!_session.isCurrent) _invalidateSession();
    }

    // A renewal that failed on a weak signal does not change who is signed in.
    _authSubscription = _service.sessionChanges.listen(check, onError: check);
    if (_session.isCurrent) {
      _load();
    } else {
      _invalidated = true;
    }
  }

  void _invalidateSession() {
    if (!mounted || _invalidated) return;
    setState(() {
      _invalidated = true;
      _loading = false;
      _busy = false;
      _picking = false;
      _coverBytes = null;
      _coverUrl = null;
      _venueId = null;
      _error = null;
      for (final controller in _fields) {
        controller.clear();
      }
    });
  }

  Future<void> _load() async {
    if (!_active) return;
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      final data = widget.createNew && widget.venueId == null
          ? null
          : await _service.load(_session, venueId: widget.venueId);
      if (!_active) return;
      if (data != null) {
        _venueId = data['id'] as String;
        _nameCtrl.text = data['name'] as String? ?? '';
        _districtCtrl.text = data['district'] as String? ?? '';
        _addressCtrl.text = data['address'] as String? ?? '';
        _descCtrl.text = data['description'] as String? ?? '';
        final location = Venue.fromJson(data);
        _latCtrl.text = location.lat?.toString() ?? '';
        _lngCtrl.text = location.lng?.toString() ?? '';
        // A kind this form does not know stays as it is.
        _type = data['venue_type'] as String? ?? 'bar';
        _coverUrl = data['cover_url'] as String?;
        _phoneCtrl.text = data['phone'] as String? ?? '';
        _openCtrl.text = data['open_time'] as String? ?? '';
        _closeCtrl.text = data['close_time'] as String? ?? '';
      } else {
        if (widget.venueId != null) {
          _loadFailed = true;
        }
        // New venues never receive a fabricated default coordinate.
        _latCtrl.clear();
        _lngCtrl.clear();
      }
    } catch (_) {
      // Ачаалал бүтэлгүйтвэл _venueId null хэвээр — save хийвэл давхар venue үүсэх
      // эрсдэлтэй тул save-ийг хориглож, дахин оролдох сонголт харуулна.
      if (!_session.isCurrent) _invalidateSession();
      if (_active) _loadFailed = true;
    }
    if (_active) {
      setState(() {
        _loading = false;
        _opened = _draft;
      });
    }
  }

  Future<void> _pickCover() async {
    if (!_canEdit) return;
    setState(() => _picking = true);
    try {
      final bytes =
          await (widget.coverPicker ?? ImageUploader.pickBytesFromGallery)();
      if (_active && bytes != null) setState(() => _coverBytes = bytes);
    } catch (_) {
      if (_active) {
        setState(() => _error = tr('Зураг сонгож чадсангүй. Дахин оролдоно уу'));
      }
    } finally {
      if (!_session.isCurrent) _invalidateSession();
      if (_active) setState(() => _picking = false);
    }
  }

  Future<void> _save() async {
    if (!_canEdit) return;
    if (_nameCtrl.text.trim().isEmpty) {
      setState(() => _error = tr('Газрын нэр шаардлагатай'));
      return;
    }
    final lat = double.tryParse(_latCtrl.text.trim());
    final lng = double.tryParse(_lngCtrl.text.trim());
    if ((_latCtrl.text.trim().isNotEmpty || _lngCtrl.text.trim().isNotEmpty) &&
        !Venue(
                id: '',
                name: '',
                type: '',
                lat: lat,
                lng: lng,
                createdAt: DateTime.now())
            .hasLocation) {
      setState(() => _error =
          tr('Өргөрөг -90…90, уртраг -180…180 хүрээнд хоёр координатыг зөв оруулна уу.'));
      return;
    }
    // Freeze the draft before any upload can yield to edits or a login change.
    final venueId = _venueId;
    final coverBytes =
        _coverBytes == null ? null : Uint8List.fromList(_coverBytes!);
    final address = _addressCtrl.text.trim();
    final row = <String, dynamic>{
      'owner_id': _session.ownerId,
      'name': _nameCtrl.text.trim(),
      'venue_type': _type,
      'district': _districtCtrl.text.trim(),
      // Null, not blank: the place's page then says that there is none.
      'address': address.isEmpty ? null : address,
      'description': _descCtrl.text.trim(),
      'lat': lat,
      'lng': lng,
      'phone': _phoneCtrl.text.trim(),
      'open_time': _openCtrl.text.trim(),
      'close_time': _closeCtrl.text.trim(),
      if (_coverUrl != null) 'cover_url': _coverUrl,
    };
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (coverBytes != null) {
        row['cover_url'] = await _service.uploadCover(_session, coverBytes);
        if (!_active) return;
      }
      final status = await _service.save(_session, row, venueId: venueId);
      if (!mounted || !_active) return;
      ref.read(refreshVenueCatalogProvider)();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(status == 'pending'
              ? ContentReviewStrings.inReview
              : tr('Хадгалагдлаа')),
          behavior: SnackBarBehavior.floating));
      _close();
    } catch (error) {
      if (!_session.isCurrent) _invalidateSession();
      if (_active) {
        setState(() {
          _busy = false;
          _error = error is PublicationFailure
              ? error.message
              : tr('Хадгалж чадсангүй. Дахин оролдоно уу');
        });
      }
    }
  }

  // Reload/deep link үед stack хоосон байж болно — бизнес самбар руу fallback
  void _close() =>
      context.canPop() ? context.pop() : context.go(AppRoutes.business);

  /// Back, and the button at the top. Leaving in the middle of a save would
  /// drop it: nothing of it is written before the cover has arrived.
  Future<void> _leave() async {
    if (_busy) return;
    if (_changed && !await askToLeave(context) || !mounted) return;
    _close();
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    _session.close();
    _nameCtrl.dispose();
    _districtCtrl.dispose();
    _addressCtrl.dispose();
    _descCtrl.dispose();
    _latCtrl.dispose();
    _lngCtrl.dispose();
    _phoneCtrl.dispose();
    _openCtrl.dispose();
    _closeCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge(_fields),
      builder: (_, page) => PopScope(
          canPop: !_busy && !_changed,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _leave();
          },
          child: page!),
      child: _page(context));

  Widget _page(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      // Нэгдсэн толгой (DS-06): pop хийх хуудасгүй бол Бизнес самбар руу
      appBar: AppHeader.title(
          title: _venueId != null ? tr('Газар засах') : tr('Газар үүсгэх'),
          onBack: _leave),
      body: _invalidated
          ? Center(
              child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(
                        tr('Нэвтрэх хаяг өөрчлөгдсөн байна. Газрын засварыг дахин нээнэ үү.'),
                        textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    TextButton(
                        onPressed: () => context.go(AppRoutes.business),
                        child: Text(tr('Бизнес самбар руу буцах'))),
                  ])))
          : _loading
              ? Center(
                  child: CircularProgressIndicator(
                      color: AppColors.accentText, strokeWidth: 2))
              : _loadFailed
                  ? _loadError()
                  // Not while the profile is still on its way to an admin.
                  : _venueId == null &&
                          !ref.watch(canAddPlacesProvider) &&
                          !ref.watch(currentProfileProvider).isLoading
                      ? const Center(
                          child: Padding(
                              padding: EdgeInsets.all(24),
                              child: PlaceRequestNote()))
                  : ListView(
                      padding: EdgeInsets.fromLTRB(20, 20, 20,
                          20 + MediaQuery.paddingOf(context).bottom),
                      children: [
                          // Cover
                          GestureDetector(
                            onTap: _canEdit ? _pickCover : null,
                            child: Container(
                                height: 150,
                                clipBehavior: Clip.antiAlias,
                                decoration: BoxDecoration(
                                    color: AppColors.bgElevated,
                                    boxShadow: AppColors.shadowSoft,
                                    borderRadius: BorderRadius.circular(AppRadii.md)),
                                child: _coverBytes != null
                                    ? Image.memory(_coverBytes!,
                                        fit: BoxFit.cover)
                                    : _coverUrl != null
                                        ? AuthorizedImage(
                                            imageUrl: _coverUrl!,
                                            fit: BoxFit.cover,
                                            memCacheWidth: 1200,
                                            errorWidget: (_, __, ___) =>
                                                const Center(
                                                    child: Icon(Icons
                                                        .broken_image_outlined)))
                                        : Center(
                                            child: Column(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                Icon(
                                                    Icons
                                                        .add_photo_alternate_outlined,
                                                    color:
                                                        AppColors.textTertiary,
                                                    size: 36),
                                                const SizedBox(height: 6),
                                                Text(tr('Cover зураг'),
                                                    style: TextStyle(
                                                        color: AppColors
                                                            .textTertiary)),
                                              ]))),
                          ),
                          const SizedBox(height: 16),
                          _field(_nameCtrl, tr('Газрын нэр')),
                          const SizedBox(height: 14),
                          Text(tr('ТӨРӨЛ'),
                              style: AppTextStyles.labelSm.copyWith(
                                  color: AppColors.textSecondary,
                                  letterSpacing: 0.8)),
                          const SizedBox(height: 8),
                          Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: _kVenueTypes.entries.map((e) {
                                final active = _type == e.key;
                                return GestureDetector(
                                  onTap: _canEdit
                                      ? () => setState(() => _type = e.key)
                                      : null,
                                  child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 14, vertical: 8),
                                      decoration: BoxDecoration(
                                          color: active
                                              ? AppColors.accentStart
                                              : AppColors.bgSurface,
                                          borderRadius:
                                              BorderRadius.circular(AppRadii.lg)),
                                      child: Text(e.value,
                                          style: AppTextStyles.bodyXs.copyWith(
                                              color: active
                                                  ? Colors.white
                                                  : AppColors.textSecondary,
                                              fontWeight: active
                                                  ? FontWeight.w700
                                                  : FontWeight.w500))),
                                );
                              }).toList()),
                          const SizedBox(height: 14),
                          _field(_districtCtrl, tr('Дүүрэг')),
                          const SizedBox(height: 14),
                          _field(_addressCtrl, tr('Хаяг')),
                          const SizedBox(height: 14),
                          _field(_descCtrl, tr('Тайлбар'), lines: 3),
                          const SizedBox(height: 14),
                          OutlinedButton.icon(
                            key: const ValueKey('pick-location'),
                            style: OutlinedButton.styleFrom(
                                minimumSize: const Size.fromHeight(48)),
                            onPressed: !_canEdit
                                ? null
                                : () async {
                                    final lat =
                                        double.tryParse(_latCtrl.text.trim());
                                    final lng =
                                        double.tryParse(_lngCtrl.text.trim());
                                    final picked = await pickLocation(context,
                                        initial: lat != null && lng != null
                                            ? LatLng(lat, lng)
                                            : null);
                                    if (picked == null || !mounted) return;
                                    setState(() {
                                      _latCtrl.text =
                                          picked.latitude.toStringAsFixed(6);
                                      _lngCtrl.text =
                                          picked.longitude.toStringAsFixed(6);
                                    });
                                  },
                            icon: const Icon(Icons.place_outlined),
                            label: Text(_latCtrl.text.trim().isEmpty
                                ? tr('Газрын зураг дээр байршил сонгох')
                                : tr('Байршил сонгогдсон · өөрчлөх')),
                          ),
                          const SizedBox(height: 10),
                          Row(children: [
                            Expanded(
                                child: _field(_latCtrl, tr('Өргөрөг (lat)'),
                                    keyboard: _decimals)),
                            const SizedBox(width: 12),
                            Expanded(
                                child: _field(_lngCtrl, tr('Уртраг (lng)'),
                                    keyboard: _decimals)),
                          ]),
                          const SizedBox(height: 14),
                          _field(_phoneCtrl, tr('Холбоо барих утас'),
                              keyboard: TextInputType.phone),
                          const SizedBox(height: 14),
                          Row(children: [
                            Expanded(
                                child:
                                    _field(_openCtrl, tr('Нээх цаг (ж: 18:00)'))),
                            const SizedBox(width: 12),
                            Expanded(
                                child:
                                    _field(_closeCtrl, tr('Хаах цаг (ж: 03:00)'))),
                          ]),
                          if (_error != null) ...[
                            const SizedBox(height: 12),
                            Text(_error!,
                                style: AppTextStyles.bodyXs
                                    .copyWith(color: AppColors.danger)),
                          ],
                          const SizedBox(height: 22),
                          GradientButton(
                            label: tr('Хадгалах'),
                            busy: _busy,
                            onPressed: _canEdit ? _save : null,
                          ),
                        ]),
    );
  }

  // Ачаалал бүтэлгүйтсэн үед — форм харуулахгүй (давхар venue үүсэхээс сэргийлнэ)
  Widget _loadError() => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.cloud_off_outlined,
              color: AppColors.textTertiary, size: 48),
          const SizedBox(height: 14),
          Text(tr('Ачаалж чадсангүй'), style: AppTextStyles.h3),
          const SizedBox(height: 6),
          Text(tr('Дахин оролдоно уу'),
              style:
                  AppTextStyles.bodySm.copyWith(color: AppColors.textTertiary)),
          const SizedBox(height: 18),
          // Гараар хийсэн gradient Container биш — primary pill (DS-03)
          GradientButton(
              label: tr('Дахин оролдох'),
              size: GradientButtonSize.md,
              fullWidth: false,
              onPressed: _load),
        ]),
      );

  static const _decimals = TextInputType.numberWithOptions(decimal: true);

  Widget _field(TextEditingController c, String hint,
          {int lines = 1, TextInputType keyboard = TextInputType.text}) =>
      TextField(
          controller: c,
          enabled: _canEdit,
          maxLines: lines,
          keyboardType: keyboard,
          style: AppTextStyles.bodyMd.copyWith(color: AppColors.textPrimary),
          // Дүрс/хүрээ/дүүргэлтийг апп даяарх InputDecorationTheme-ээс өвлөнө
          // A floating label keeps the field's name visible once filled.
          decoration: InputDecoration(labelText: hint));
}
