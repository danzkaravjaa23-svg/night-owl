import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/owl_loading.dart';
import '../services/gif_search.dart';
import 'search_field.dart';

/// Chooses a GIF; null when closed without one.
Future<Gif?> showGifPicker(BuildContext context, String key) =>
    showAppSheet<Gif>(context: context, builder: (_) => GifPicker(apiKey: key));

class GifPicker extends StatefulWidget {
  final String apiKey;
  const GifPicker({super.key, required this.apiKey});

  @override
  State<GifPicker> createState() => _GifPickerState();
}

class _GifPickerState extends State<GifPicker> {
  final _words = TextEditingController();
  final _gifs = <Gif>[];
  Timer? _typing;
  int _ask = 0; // the answer to an older question is dropped
  bool _loading = false, _failed = false, _more = true;

  @override
  void initState() {
    super.initState();
    _find();
  }

  @override
  void dispose() {
    _typing?.cancel();
    _words.dispose();
    super.dispose();
  }

  void _typed(String _) {
    _typing?.cancel();
    _typing = Timer(const Duration(milliseconds: 450), _find);
  }

  Future<void> _find({bool more = false}) async {
    if (more && (_loading || _failed || !_more)) return;
    final ask = ++_ask;
    setState(() {
      _loading = true;
      _failed = false;
      if (!more) _gifs.clear();
    });
    try {
      final found =
          await findGifs(widget.apiKey, _words.text, offset: _gifs.length);
      if (!mounted || ask != _ask) return;
      final shown = {for (final gif in _gifs) gif.id};
      _gifs.addAll(found.where((gif) => shown.add(gif.id)));
      _more = found.isNotEmpty;
    } catch (_) {
      if (!mounted || ask != _ask) return;
      _failed = true;
    }
    setState(() => _loading = false);
  }

  Widget _found() {
    if (_gifs.isEmpty) {
      if (_loading) return const Center(child: OwlLoading(size: 40));
      return _failed
          ? EmptyState(
              icon: Icons.wifi_off_rounded,
              title: tr('Ачаалж чадсангүй'),
              action: TextButton(
                  onPressed: _find, child: Text(tr('Дахин оролдох'))))
          : EmptyState(
              icon: Icons.gif_box_outlined,
              title: tr('Илэрц олдсонгүй'),
              subtitle: tr('Англиар бичвэл илүү олон GIF олдоно'));
    }
    final still = AppMotion.reduced(context);
    return NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.extentAfter < 500) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _find(more: true);
            });
          }
          return false;
        },
        child: GridView.builder(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x3),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 140,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6),
            itemCount: _gifs.length,
            itemBuilder: (context, i) => PressFeedback(
                child: Semantics(
                    button: true,
                    label: tr('GIF илгээх'),
                    child: GestureDetector(
                        onTap: () => Navigator.of(context).pop(_gifs[i]),
                        child: _picture(
                            gifUrl(_gifs[i].id, width: 100, still: still),
                            radius: AppRadii.md))))));
  }

  @override
  Widget build(BuildContext context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .6,
          child: Column(children: [
            Padding(
                padding: const EdgeInsets.fromLTRB(
                    AppSpacing.x3, 0, AppSpacing.x3, AppSpacing.x3),
                child: SearchField(
                    controller: _words,
                    hint: tr('GIPHY-ээс хайх'),
                    onChanged: _typed)),
            Expanded(child: _found()),
            // Asked for by GIPHY wherever its GIFs are chosen.
            SafeArea(
                top: false,
                child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text('Powered by GIPHY',
                        style: AppTextStyles.caption
                            .copyWith(color: AppColors.textSecondary)))),
          ])));
}

/// A GIF in a chat, in its own shape.
class GifMessage extends StatelessWidget {
  final Gif gif;
  const GifMessage(this.gif, {super.key});

  static const width = 200.0;

  @override
  Widget build(BuildContext context) => SizedBox(
      width: width,
      // Nobody can make a message as long as the screen with a false size.
      height: (width * gif.height / gif.width).clamp(80.0, 320.0),
      child: Semantics(
          image: true,
          label: 'GIF',
          child: _picture(gifUrl(gif.id, still: AppMotion.reduced(context)),
              radius: AppRadii.lg)));
}

Widget _picture(String url, {required double radius}) => ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: ColoredBox(
        color: AppColors.bgSurface,
        child: Image.network(url,
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) => Icon(Icons.gif_rounded,
                size: 40, color: AppColors.textTertiary))));
