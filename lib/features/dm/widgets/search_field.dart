import 'package:flutter/material.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/l10n/tr.dart';

/// Shared search input: a frameless capsule in a quiet tone. The only outline
/// is the focus ring. The clear action stays a 48 px target.
class SearchField extends StatefulWidget {
  final TextEditingController controller;
  final ValueChanged<String>? onChanged;
  final String hint;
  final IconData icon;
  final bool autofocus;
  final bool showClear;
  final VoidCallback? onClear;

  const SearchField({
    super.key,
    required this.controller,
    required this.hint,
    this.icon = AppIcons.search,
    this.onChanged,
    this.autofocus = false,
    this.showClear = true,
    this.onClear,
  });

  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  final _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_refresh);
    _focusNode.addListener(_refresh);
  }

  @override
  void didUpdateWidget(SearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_refresh);
      widget.controller.addListener(_refresh);
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_refresh);
    _focusNode.dispose();
    super.dispose();
  }

  void _clear() {
    widget.controller.clear();
    widget.onChanged?.call('');
    widget.onClear?.call();
    _focusNode.requestFocus();
  }

  // A dark sheet keeps its dark look in the Day theme, while the adaptive
  // colours follow the app mode.
  Color _tone(Color c) => Theme.of(context).brightness == Brightness.dark
      ? AppColors.toDark(c)!
      : c;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 160),
        constraints: const BoxConstraints(minHeight: 48),
        decoration: BoxDecoration(
          color: _tone(AppColors.bgSurface),
          borderRadius: AppRadii.pillR,
          // Same width in both states, so the text never shifts on focus.
          border: Border.all(
            color: _focusNode.hasFocus
                ? _tone(AppColors.neonCyan).withValues(alpha: .65)
                : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Row(children: [
          const SizedBox(width: 16),
          Icon(widget.icon,
              size: 21,
              color: _focusNode.hasFocus
                  ? _tone(AppColors.neonCyan)
                  : _tone(AppColors.textSecondary)),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: widget.controller,
              focusNode: _focusNode,
              onChanged: widget.onChanged,
              autofocus: widget.autofocus,
              // Names, places and Mongolian in Latin letters: the keyboard
              // "corrected" them into English words.
              autocorrect: false,
              textInputAction: TextInputAction.search,
              style: AppTextStyles.bodyMd.copyWith(
                  fontSize: 15, color: _tone(AppColors.textPrimary)),
              cursorColor: _tone(AppColors.neonCyan),
              decoration: InputDecoration(
                hintText: widget.hint,
                hintStyle: AppTextStyles.bodyMd
                    .copyWith(color: _tone(AppColors.textTertiary)),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
          if (widget.showClear && widget.controller.text.isNotEmpty)
            IconButton(
              tooltip: tr('Цэвэрлэх'),
              constraints: const BoxConstraints.tightFor(width: 48, height: 48),
              style: IconButton.styleFrom(
                minimumSize: const Size(48, 48),
                fixedSize: const Size(48, 48),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.standard,
              ),
              onPressed: _clear,
              icon: Icon(Icons.cancel_rounded,
                  size: 20, color: _tone(AppColors.textSecondary)),
            )
          else
            const SizedBox(width: 16),
        ]),
      );
}
