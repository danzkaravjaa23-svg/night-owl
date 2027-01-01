import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../map/services/location_service.dart';
import '../../map/services/nearby_places.dart';
import '../../../models/venue.dart';
import '../services/discovery_service.dart';
import '../../../core/l10n/tr.dart';

/// The places around a point, the nearest first, each with its `metres`.
typedef VenueNearLoader = Future<List<JsonRow>> Function(
    double lat, double lng);

typedef VenueCatalogLoader = Future<List<JsonRow>> Function({
  required String query,
  required int offset,
  required int limit,
});

/// Opens [DiscoveryVenuePicker] as an app sheet (DS-02). [dark] is only for a
/// sheet whose old background was forced dark (docs/DESIGN_SYSTEM.md §4). The
/// story and reel composers keep this picker theme-following on purpose. The
/// picker draws with the sheet's Theme only, so it also reads correctly when
/// dark is set.
Future<JsonRow?> pickDiscoveryVenue(
  BuildContext context, {
  String? selectedRef,
  String? title,
  String? helperText,
  VenueCatalogLoader? loader,
  VenueNearLoader? near,
  bool dark = false,
}) =>
    showAppSheet<JsonRow>(
        context: context,
        dark: dark,
        builder: (_) => DiscoveryVenuePicker(
            selectedRef: selectedRef,
            title: title,
            helperText: helperText,
            loader: loader,
            near: near));

/// Only server catalog rows may be attached to content. Bundled map records
/// alone do not establish a valid venue_ref foreign key.
class DiscoveryVenuePicker extends StatefulWidget {
  final String? selectedRef;
  final String? title;
  final String? helperText;
  final VenueCatalogLoader? loader;

  /// Tests that bring their own [loader] have nothing nearby unless they
  /// bring this too.
  final VenueNearLoader? near;
  const DiscoveryVenuePicker({
    super.key,
    this.near,
    this.selectedRef,
    this.title,
    this.helperText,
    this.loader,
  });
  @override
  State<DiscoveryVenuePicker> createState() => _DiscoveryVenuePickerState();
}

class _DiscoveryVenuePickerState extends State<DiscoveryVenuePicker> {
  static const _pageSize = 60;
  final _searchController = TextEditingController();
  final _rows = <JsonRow>[];
  Timer? _timer;
  String _query = '';
  Object? _error;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = false;
  int _nextOffset = 0;
  int _requestId = 0;

  /// The places around the phone; null until its place is known.
  List<JsonRow>? _near;
  bool _nearLoading = false;
  String? _nearError;

  /// The page of the phone's settings that helps against [_nearError].
  Future<bool> Function()? _nearSettings;
  late final VenueNearLoader? _nearLoader =
      widget.near ?? (widget.loader == null ? DiscoveryService().near : null);

  @override
  void initState() {
    super.initState();
    _loadPage(sequence: ++_requestId);
    if (_nearLoader != null) _loadNear();
  }

  /// What is close by, first in the list: somebody posts from where they are,
  /// and nine hundred names in the order of the alphabet hid that place.
  /// [ask]: the person tapped the row for it, so the phone may ask.
  Future<void> _loadNear({bool ask = false}) async {
    setState(() {
      _nearLoading = true;
      _nearError = _nearSettings = null;
    });
    try {
      final at = ask
          ? await LocationService.current()
          : await LocationService.ifAllowed();
      // Around a rough place the wrong ones would be called near.
      if (at != null && at.rough) {
        if (ask) throw LocationFailure.rough();
        return;
      }
      final near = at == null
          ? null
          : await _nearLoader!(at.latitude, at.longitude)
              .timeout(const Duration(seconds: 15));
      if (mounted) setState(() => _near = near);
    } on LocationFailure catch (error) {
      if (mounted) {
        setState(() {
          _nearError = error.message;
          _nearSettings = error.settings;
        });
      }
    } catch (error) {
      if (mounted && ask) setState(() => _nearError = discoveryError(error));
    } finally {
      if (mounted) setState(() => _nearLoading = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadPage({int? sequence, bool more = false}) async {
    if (more && _loadingMore) return;
    final request = sequence ?? ++_requestId;
    final query = _query;
    final offset = more ? _nextOffset : 0;
    if (sequence == null) {
      setState(() {
        _error = null;
        _loading = !more;
        _loadingMore = more;
      });
    }
    try {
      final loader = widget.loader ??
          ({required String query, required int offset, required int limit}) =>
              DiscoveryService()
                  .catalog(query: query, offset: offset, limit: limit);
      final page = await loader(query: query, offset: offset, limit: _pageSize)
          .timeout(const Duration(seconds: 15));
      if (!mounted || request != _requestId) return;
      setState(() {
        if (!more) _rows.clear();
        final seen = _rows.map((row) => row['ref']).toSet();
        for (final row in page) {
          final ref = row['ref'];
          final name = row['name'];
          if (ref is String &&
              ref.trim().isNotEmpty &&
              name is String &&
              name.trim().isNotEmpty &&
              seen.add(ref)) {
            _rows.add(row);
          }
        }
        _nextOffset = offset + page.length;
        _hasMore = page.length == _pageSize;
        _error = null;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted || request != _requestId) return;
      setState(() {
        _error = error;
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  void _search(String query) {
    _timer?.cancel();
    final sequence = ++_requestId;
    // Hide old choices immediately, including during the debounce. An older
    // request must never replace the current search or be selectable as it runs.
    setState(() {
      _query = query.trim();
      _rows.clear();
      _error = null;
      _loading = true;
      _loadingMore = false;
      _hasMore = false;
      _nextOffset = 0;
    });
    _timer = Timer(const Duration(milliseconds: 300), () {
      if (mounted) _loadPage(sequence: sequence);
    });
  }

  Widget _retry({bool more = false}) => Padding(
      padding: const EdgeInsets.all(AppSpacing.x4),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(discoveryError(_error!), textAlign: TextAlign.center),
        const SizedBox(height: AppSpacing.x2),
        TextButton.icon(
            onPressed: () => _loadPage(more: more),
            icon: const Icon(Icons.refresh_rounded),
            label: Text(tr('Дахин оролдох'))),
      ]));

  Widget _results() {
    if (_loading) {
      // Compact owl: image only, so it reads in a dark sheet over Day too.
      return const Center(child: OwlLoading(compact: true, size: 40));
    }
    if (_rows.isEmpty) {
      if (_error != null) return Center(child: _retry());
      return Center(
          child: Padding(
              padding: const EdgeInsets.all(AppSpacing.x6),
              child: Text(tr('Газар олдсонгүй. Өөр нэрээр хайгаарай.'),
                  textAlign: TextAlign.center)));
    }
    final near = _query.isEmpty ? _nearRows() : const <Widget>[];
    return ListView.builder(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemCount:
            near.length + _rows.length + (_hasMore || _error != null ? 1 : 0),
        itemBuilder: (context, at) {
          if (at < near.length) return near[at];
          final index = at - near.length;
          if (index == _rows.length) {
            if (_error != null) return _retry(more: true);
            return Padding(
                padding: const EdgeInsets.all(AppSpacing.x3),
                child: _loadingMore
                    ? const Center(child: OwlLoading(compact: true, size: 32))
                    : TextButton.icon(
                        onPressed: () => _loadPage(more: true),
                        icon: const Icon(Icons.expand_more_rounded),
                        label: Text(tr('Илүү олон газар'))));
          }
          return _row(_rows[index]);
        });
  }

  /// Above all places: the close ones, or a row that asks where the phone is.
  List<Widget> _nearRows() {
    if (_nearLoader == null) return const [];
    final near = _near;
    if (near == null) {
      final said = Text(_nearError ?? tr('Байгаа газраасаа сонгоно'));
      final settings = _nearSettings;
      return [
        ListTile(
            key: const ValueKey('venues-near-ask'),
            leading: _nearLoading
                ? const OwlLoading(compact: true, size: 24)
                : const Icon(Icons.near_me_outlined),
            title: Text(tr('Ойролцоох газрууд')),
            subtitle: settings == null
                ? said
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                        said,
                        PhoneSettingsButton(color: null, open: settings),
                      ]),
            onTap: _nearLoading ? null : () => _loadNear(ask: true)),
      ];
    }
    if (near.isEmpty) return const [];
    return [
      _heading(tr('Ойролцоох газрууд')),
      for (final row in near) _row(row),
      _heading(tr('Бүх газар')),
    ];
  }

  Widget _heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.page, AppSpacing.x3, AppSpacing.page, AppSpacing.x1),
      child: Text(text, style: Theme.of(context).textTheme.labelLarge));

  Widget _row(JsonRow row) {
    final selected = row['ref'] == widget.selectedRef;
    final address = (row['address'] as String?)?.trim();
    final description = address?.isNotEmpty == true
        ? address!
        : (row['district'] as String?)?.trim() ??
            Venue.typeLabelOf(row['venue_type'] as String?);
    return ListTile(
        selected: selected,
        leading: Icon(
            selected ? Icons.check_circle_rounded : AppIcons.venue),
        trailing: row['metres'] is double
              ? Text(distanceLabel(row['metres'] as double),
                  style: Theme.of(context).textTheme.bodySmall)
              : null,
          title: Text(row['name'] as String,
            maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: !selected && description.isEmpty
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                    if (selected)
                      Text(tr('Сонгосон'),
                          style: const TextStyle(
                              fontSize: 12, fontWeight: FontWeight.w700)),
                    if (description.isNotEmpty)
                      Text(description,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                  ]),
        // The sheet sits on the root navigator: pop with this (sheet)
        // context, never with the page that opened it.
        onTap: () => Navigator.of(context).pop(row));
  }

  @override
  Widget build(BuildContext context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .75,
          child: Column(children: [
            // Title row + "Хаах" (pops with the sheet's own context).
            AppSheetHeader(
                title: widget.title ?? tr('Газар сонгох'), showClose: true),
            if (widget.helperText != null &&
                MediaQuery.viewInsetsOf(context).bottom == 0)
              Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: AppSpacing.page),
                  child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(widget.helperText!,
                          style: Theme.of(context).textTheme.bodySmall))),
            Padding(
                // Named: when the line above left for the keyboard, this one
                // took its place in the tree, the field was made anew, lost
                // the focus, and the keyboard went away at once.
                key: const ValueKey('venue-search'),
                padding: const EdgeInsets.fromLTRB(AppSpacing.page,
                    AppSpacing.x3, AppSpacing.page, AppSpacing.x3),
                child: TextField(
                    controller: _searchController,
                    onChanged: _search,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                        labelText: tr('Газар хайх'),
                        hintText: tr('Газрын нэрээр хайх'),
                        prefixIcon: const Icon(AppIcons.search),
                        suffixIcon: _searchController.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: tr('Хайлтыг цэвэрлэх'),
                                onPressed: () {
                                  _searchController.clear();
                                  _search('');
                                },
                                icon: const Icon(AppIcons.close))))),
            Expanded(child: _results()),
          ])));
}
