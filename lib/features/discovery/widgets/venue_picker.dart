import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/owl_loading.dart';
import '../services/discovery_service.dart';
import '../../../core/l10n/tr.dart';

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
  bool dark = false,
}) =>
    showAppSheet<JsonRow>(
        context: context,
        dark: dark,
        builder: (_) => DiscoveryVenuePicker(
            selectedRef: selectedRef,
            title: title,
            helperText: helperText,
            loader: loader));

/// Only server catalog rows may be attached to content. Bundled map records
/// alone do not establish a valid venue_ref foreign key.
class DiscoveryVenuePicker extends StatefulWidget {
  final String? selectedRef;
  final String? title;
  final String? helperText;
  final VenueCatalogLoader? loader;
  const DiscoveryVenuePicker({
    super.key,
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

  @override
  void initState() {
    super.initState();
    _loadPage(sequence: ++_requestId);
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
    return ListView.builder(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemCount: _rows.length + (_hasMore || _error != null ? 1 : 0),
        itemBuilder: (context, index) {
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
          final row = _rows[index];
          final selected = row['ref'] == widget.selectedRef;
          final address = (row['address'] as String?)?.trim();
          final description = address?.isNotEmpty == true
              ? address!
              : (row['district'] as String?)?.trim() ??
                  (row['venue_type'] as String?)?.trim() ??
                  '';
          return ListTile(
              selected: selected,
              leading: Icon(
                  selected ? Icons.check_circle_rounded : AppIcons.venue),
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
        });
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
