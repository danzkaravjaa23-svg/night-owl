import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../admin/providers/admin_console_provider.dart';
import '../../admin/services/admin_venue_media.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/image_uploader.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/owl_loading.dart';
import '../services/discovery_service.dart';
import 'discovery_screen.dart';
import '../../../core/l10n/tr.dart';

class ReviewPlaceScreen extends ConsumerStatefulWidget {
  final String venueRef;
  const ReviewPlaceScreen({super.key, required this.venueRef});
  @override
  ConsumerState<ReviewPlaceScreen> createState() => _ReviewPlaceScreenState();
}

class _ReviewPlaceScreenState extends ConsumerState<ReviewPlaceScreen> {
  final _service = DiscoveryService();
  final _address = TextEditingController(),
      _hours = TextEditingController(),
      _min = TextEditingController(),
      _max = TextEditingController(),
      _menu = TextEditingController();
  late Future<JsonRow?> _data;
  String? _cover;
  final _vibes = <String>{};
  bool _busy = false;
  AdminConsoleAccess? _access;
  late final String? _owner;
  bool get _current =>
      mounted &&
      (_access?.session.isCurrent ?? (_owner != null && _owner == _service.me));
  @override
  void initState() {
    super.initState();
    _access = ref.read(adminConsoleAccessProvider);
    _owner = _service.me;
    _data = _load();
  }

  Future<JsonRow?> _load() async {
    final row = await _service.venue(widget.venueRef);
    if (row != null && _current) {
      _address.text = row['address'] as String? ?? '';
      _hours.text = row['hours'] as String? ?? '';
      _min.text = '${row['price_min'] ?? ''}';
      _max.text = '${row['price_max'] ?? ''}';
      _menu.text = row['menu_url'] as String? ?? '';
      _cover = row['cover_url'] as String?;
      _vibes.clear();
      _vibes.addAll((row['vibes'] as List? ?? []).cast<String>());
    }
    return row;
  }

  @override
  void dispose() {
    for (final c in [_address, _hours, _min, _max, _menu]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _photo() async {
    if (_busy || !_current) return;
    setState(() => _busy = true);
    try {
      final bytes = await ImageUploader.pickBytesFromGallery();
      if (bytes == null || !_current) return;
      final user = _service.me;
      if (user == null) throw StateError('auth');
      final access = _access;
      final url = access == null
          ? await ImageUploader.uploadBytes(
              bytes: bytes,
              bucket: 'venues',
              path: '$user/review_${DateTime.now().microsecondsSinceEpoch}.jpg')
          : await AdminVenueMedia().upload(access, bytes);
      if (url == null) throw StateError('upload');
      if (_current) setState(() => _cover = url);
    } catch (e) {
      if (mounted && _current) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(discoveryError(e))));
      }
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy || !_current) return;
    final low = int.tryParse(_min.text), high = int.tryParse(_max.text);
    if (_address.text.trim().isEmpty ||
        _hours.text.trim().isEmpty ||
        _cover == null ||
        low == null ||
        low < 0 ||
        (high != null && high < low)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Зураг, хаяг, цаг, үнийн хүрээг бүрэн бөглөөрэй'))));
      return;
    }
    setState(() => _busy = true);
    try {
      final payload = <String, dynamic>{
        'address': _address.text.trim(),
        'hours': _hours.text.trim(),
        'cover_url': _cover,
        'price_min': low,
        'price_max': high ?? low,
        'menu_url': _menu.text.trim(),
        'vibes': _vibes.toList()
      };
      final access = _access;
      if (access == null) {
        await _service.reviewVenue(widget.venueRef, payload);
      } else {
        await access.service.callRpc(access.session, 'review_venue',
            {'p_ref': widget.venueRef, 'p_details': payload});
      }
      if (mounted && _current) Navigator.pop(context);
    } catch (e) {
      if (mounted && _current) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(discoveryError(e))));
      }
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppHeader.title(
          title: tr('Газрын мэдээлэл засах'),
          compact: true,
          fallbackLocation: '/admin/pilot'),
      body: FutureBuilder<JsonRow?>(
          future: _data,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return DiscoveryProblem(
                  error: snapshot.error!,
                  retry: () => setState(() => _data = _load()));
            }
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: OwlLoading());
            }
            if (snapshot.data == null) {
              return EmptyState(
                  icon: AppIcons.venue, title: tr('Газар олдсонгүй'));
            }
            const gap = SizedBox(height: AppSpacing.x3);
            return ListView(
                padding: EdgeInsets.fromLTRB(
                    AppSpacing.page,
                    AppSpacing.page,
                    AppSpacing.page,
                    AppSpacing.page + MediaQuery.paddingOf(context).bottom),
                children: [
              Text(snapshot.data!['name'] as String,
                  style: AppTextStyles.title),
              const SizedBox(height: AppSpacing.x4),
              if (_cover != null) ...[
                ClipRRect(
                    borderRadius: AppRadii.lgR,
                    child: AspectRatio(
                        aspectRatio: 16 / 10,
                        // Decoded at screen size, not at the photo's own.
                        child: AuthorizedImage(
                            imageUrl: _cover!,
                            fit: BoxFit.cover,
                            memCacheWidth: 1440))),
                gap,
              ],
              OutlineButton(
                  size: GradientButtonSize.md,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: tr('Бодит зураг оруулах'),
                  onPressed: _busy ? null : _photo),
              const SizedBox(height: AppSpacing.x4),
              TextField(
                  controller: _address,
                  decoration: InputDecoration(labelText: tr('Хаяг')),
                  maxLines: 2),
              gap,
              TextField(
                  controller: _hours,
                  decoration: InputDecoration(labelText: tr('Ажиллах цаг')),
                  maxLines: 3),
              gap,
              TextField(
                  controller: _min,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                      labelText: tr('Нэг хүний төсөв · доод (₮)'))),
              gap,
              TextField(
                  controller: _max,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                      labelText: tr('Нэг хүний төсөв · дээд (₮)'))),
              gap,
              TextField(
                  controller: _menu,
                  keyboardType: TextInputType.url,
                  decoration:
                      InputDecoration(labelText: tr('Меню · HTTPS холбоос'))),
              const SizedBox(height: AppSpacing.x4),
              Wrap(spacing: AppSpacing.x2, runSpacing: AppSpacing.x2, children: [
                // These words are what the server keeps.
                for (final vibe in const [
                  'Болзоо',
                  'Найзууд',
                  'Тайван',
                  'Бүжиг',
                  'Live music',
                  'Ажиллах'
                ])
                  FilterChip(
                      label: Text(tr(vibe)),
                      selected: _vibes.contains(vibe),
                      onSelected: _busy
                          ? null
                          : (v) => setState(() {
                                if (v) {
                                  _vibes.add(vibe);
                                } else {
                                  _vibes.remove(vibe);
                                }
                              }))
              ]),
              const SizedBox(height: AppSpacing.page),
              // Primary action (DS-03); busy keeps the action name with the
              // owl, the convention of every GradientButton.
              GradientButton(
                  icon: const Icon(Icons.save_outlined),
                  label: tr('Хадгалах'),
                  busy: _busy,
                  onPressed: _save),
            ]);
          }));
}
