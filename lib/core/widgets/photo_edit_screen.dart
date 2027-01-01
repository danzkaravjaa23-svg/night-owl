import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';
import 'ask_leave.dart';
import 'photo_editor.dart';
import '../l10n/tr.dart';

/// Opens [photo] to be cropped, given a colour look, drawn and written on.
/// Returns the new JPEG, [photo] itself when nothing was changed, or null
/// when the person backs out.
Future<Uint8List?> editPhoto(BuildContext context, Uint8List photo) =>
    Navigator.of(context, rootNavigator: true).push<Uint8List>(
        MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => PhotoEditScreen(photo: photo)));

class PhotoEditScreen extends StatefulWidget {
  final Uint8List photo;
  const PhotoEditScreen({super.key, required this.photo});

  @override
  State<PhotoEditScreen> createState() => _PhotoEditScreenState();
}

class _PhotoEditScreenState extends State<PhotoEditScreen> {
  late final _edit = PhotoEditorController(widget.photo);
  bool _busy = false;

  @override
  void dispose() {
    _edit.dispose();
    super.dispose();
  }

  Future<void> _done() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final photo = await _edit.render(maxSide: 1920, quality: 90);
      if (mounted) Navigator.of(context).pop(photo);
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Зургийг засаж чадсангүй. Дахин оролдоно уу.'))));
    }
  }

  Future<void> _close() async {
    if (!_edit.untouched && !await askToLeave(context)) return;
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _busy) return;
        // Android's back, or a line drawn from the edge of the screen.
        _edit.tool == PhotoTool.draw ? _edit.use(PhotoTool.crop) : _close();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: Colors.black,
          resizeToAvoidBottomInset: false,
          body: SafeArea(
            // The keyboard for the words would make the picture taller, and
            // that starts the crop over.
            maintainBottomViewPadding: true,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.all(AppSpacing.x1),
                child: Row(children: [
                  IconButton(
                      tooltip: tr('Болих'),
                      onPressed: _busy ? null : _close,
                      icon: const Icon(Icons.close_rounded,
                          color: Colors.white, size: 28)),
                  const Spacer(),
                  PhotoEditorActions(controller: _edit, enabled: !_busy),
                  TextButton(
                      key: const ValueKey('photo-edit-done'),
                      onPressed: _busy ? null : _done,
                      child: _busy
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                          : Text(tr('Болсон'),
                              style: AppTextStyles.labelLg
                                  .copyWith(color: Colors.white))),
                ]),
              ),
              Expanded(
                child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.x3),
                    child: PhotoEditorCanvas(controller: _edit)),
              ),
              PhotoEditorTools(controller: _edit, enabled: !_busy),
              const SizedBox(height: AppSpacing.x3),
            ]),
          ),
        ),
      ));
}
