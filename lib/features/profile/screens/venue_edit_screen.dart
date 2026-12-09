import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/image_uploader.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/router/app_router.dart';
import 'package:latlong2/latlong.dart';
import '../../map/providers/venue_provider.dart';
import '../../map/widgets/location_picker.dart';
import '../../../models/venue.dart';
import '../../post/services/content_publication.dart';
import '../services/venue_editor_service.dart';

/// Газрын төрөл — түлхүүр нь өгөгдлийн санд (venue_type) хэвээр англиар
/// хадгалагдана, харин дэлгэц дээр монголоор харагдана.
const _kVenueTypes = <String, String>{
  'bar': 'Бар',
  'lounge': 'Лаунж',
  'nightclub': 'Шөнийн клуб',
  'pub': 'Паб',
  'restaurant': 'Ресторан',
  'rooftop': 'Дээвэр бар',
  'karaoke': 'Караоке',
  'jazz': 'Жазз',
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
  final _descCtrl = TextEditingController();
  final _latCtrl = TextEditingController();
  final _lngCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _openCtrl = TextEditingController();
  final _closeCtrl = TextEditingController();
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

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? VenueEditorService();
    _session = _service.captureSession();
    _authSubscription = _service.sessionChanges.listen((_) {
      if (!_session.isCurrent) _invalidateSession();
    }, onError: (Object _) => _invalidateSession());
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
      for (final controller in [
        _nameCtrl,
        _districtCtrl,
        _descCtrl,
        _latCtrl,
        _lngCtrl,
        _phoneCtrl,
        _openCtrl,
        _closeCtrl,
      ]) {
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
        _descCtrl.text = data['description'] as String? ?? '';
        final location = Venue.fromJson(data);
        _latCtrl.text = location.lat?.toString() ?? '';
        _lngCtrl.text = location.lng?.toString() ?? '';
        final type = data['venue_type'] as String?;
        _type = _kVenueTypes.containsKey(type) ? type! : 'bar';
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
    if (_active) setState(() => _loading = false);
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
        setState(() => _error = 'Зураг сонгож чадсангүй. Дахин оролдоно уу');
      }
    } finally {
      if (!_session.isCurrent) _invalidateSession();
      if (_active) setState(() => _picking = false);
    }
  }

  Future<void> _save() async {
    if (!_canEdit) return;
    if (_nameCtrl.text.trim().isEmpty) {
      setState(() => _error = 'Газрын нэр шаардлагатай');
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
          'Өргөрөг -90…90, уртраг -180…180 хүрээнд хоёр координатыг зөв оруулна уу.');
      return;
    }
    // Freeze the draft before any upload can yield to edits or a login change.
    final venueId = _venueId;
    final coverBytes =
        _coverBytes == null ? null : Uint8List.fromList(_coverBytes!);
    final row = <String, dynamic>{
      'owner_id': _session.ownerId,
      'name': _nameCtrl.text.trim(),
      'venue_type': _type,
      'district': _districtCtrl.text.trim(),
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
      await _service.save(_session, row, venueId: venueId);
      if (!mounted || !_active) return;
      ref.read(refreshVenueCatalogProvider)();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Хадгалагдлаа ✓'),
          behavior: SnackBarBehavior.floating));
      // Reload/deep link үед stack хоосон байж болно — бизнес самбар руу fallback
      if (context.canPop()) {
        context.pop();
      } else {
        context.go(AppRoutes.business);
      }
    } catch (error) {
      if (!_session.isCurrent) _invalidateSession();
      if (_active) {
        setState(() {
          _busy = false;
          _error = error is PublicationFailure
              ? error.message
              : 'Хадгалж чадсангүй. Дахин оролдоно уу';
        });
      }
    }
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    _session.close();
    _nameCtrl.dispose();
    _districtCtrl.dispose();
    _descCtrl.dispose();
    _latCtrl.dispose();
    _lngCtrl.dispose();
    _phoneCtrl.dispose();
    _openCtrl.dispose();
    _closeCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        backgroundColor: AppColors.bgBase,
        elevation: 0,
        leading: IconButton(
            onPressed: () => context.canPop()
                ? context.pop()
                : context.go(AppRoutes.business),
            icon: const Icon(Icons.arrow_back_ios_new, size: 20)),
        title: Text(_venueId != null ? 'Газар засах' : 'Газар үүсгэх',
            style: AppTextStyles.h2),
      ),
      body: _invalidated
          ? Center(
              child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text(
                        'Нэвтрэх хаяг өөрчлөгдсөн байна. Газрын засварыг дахин нээнэ үү.',
                        textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    TextButton(
                        onPressed: () => context.go(AppRoutes.business),
                        child: const Text('Бизнес самбар руу буцах')),
                  ])))
          : _loading
              ? const Center(
                  child: CircularProgressIndicator(
                      color: AppColors.accentStart, strokeWidth: 2))
              : _loadFailed
                  ? _loadError()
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
                                    borderRadius: BorderRadius.circular(16),
                                    border:
                                        Border.all(color: AppColors.hairline)),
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
                                                Text('Cover зураг',
                                                    style: TextStyle(
                                                        color: AppColors
                                                            .textTertiary)),
                                              ]))),
                          ),
                          const SizedBox(height: 16),
                          _field(_nameCtrl, 'Газрын нэр'),
                          const SizedBox(height: 14),
                          Text('ТӨРӨЛ',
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
                                              : AppColors.bgElevated,
                                          borderRadius:
                                              BorderRadius.circular(20),
                                          border: Border.all(
                                              color: active
                                                  ? AppColors.accentStart
                                                  : AppColors.hairline)),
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
                          _field(_districtCtrl, 'Дүүрэг'),
                          const SizedBox(height: 14),
                          _field(_descCtrl, 'Тайлбар', lines: 3),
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
                                ? 'Газрын зураг дээр байршил сонгох'
                                : 'Байршил сонгогдсон · өөрчлөх'),
                          ),
                          const SizedBox(height: 10),
                          Row(children: [
                            Expanded(
                                child: _field(_latCtrl, 'Өргөрөг (lat)',
                                    number: true)),
                            const SizedBox(width: 12),
                            Expanded(
                                child: _field(_lngCtrl, 'Уртраг (lng)',
                                    number: true)),
                          ]),
                          const SizedBox(height: 14),
                          _field(_phoneCtrl, 'Холбоо барих утас', number: true),
                          const SizedBox(height: 14),
                          Row(children: [
                            Expanded(
                                child:
                                    _field(_openCtrl, 'Нээх цаг (ж: 18:00)')),
                            const SizedBox(width: 12),
                            Expanded(
                                child:
                                    _field(_closeCtrl, 'Хаах цаг (ж: 03:00)')),
                          ]),
                          if (_error != null) ...[
                            const SizedBox(height: 12),
                            Text(_error!,
                                style: AppTextStyles.bodyXs
                                    .copyWith(color: AppColors.error)),
                          ],
                          const SizedBox(height: 22),
                          GradientButton(
                            label: 'Хадгалах',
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
          Text('Ачаалж чадсангүй', style: AppTextStyles.h3),
          const SizedBox(height: 6),
          Text('Дахин оролдоно уу',
              style:
                  AppTextStyles.bodySm.copyWith(color: AppColors.textTertiary)),
          const SizedBox(height: 18),
          GestureDetector(
            onTap: _load,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 22, vertical: 11),
                decoration: BoxDecoration(
                    gradient: AppColors.accentGradient,
                    borderRadius: BorderRadius.circular(12)),
                child: Text('Дахин оролдох',
                    style: AppTextStyles.btn.copyWith(color: Colors.white)),
              ),
            ),
          ),
        ]),
      );

  Widget _field(TextEditingController c, String hint,
          {int lines = 1, bool number = false}) =>
      TextField(
          controller: c,
          enabled: _canEdit,
          maxLines: lines,
          keyboardType: number
              ? const TextInputType.numberWithOptions(decimal: true)
              : TextInputType.text,
          style: AppTextStyles.bodyMd.copyWith(color: AppColors.textPrimary),
          // Дүрс/хүрээ/дүүргэлтийг апп даяарх InputDecorationTheme-ээс өвлөнө
          // A floating label keeps the field's name visible once filled.
          decoration: InputDecoration(labelText: hint));
}
