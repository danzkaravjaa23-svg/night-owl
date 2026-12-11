import 'package:flutter/widgets.dart';

/// Closes the keyboard when a new page opens and keeps it closed when the
/// person comes back.
///
/// Flutter hands a page's text field its focus back when the page above it
/// closes, so the keyboard rose by itself after looking at a profile, a post
/// or a photo (testers: "the keyboard comes out on transitions"). Clearing
/// the field's focus as the page is covered leaves nothing to hand back.
/// Dialogs and sheets are left alone: a field under them keeps its focus.
///
/// One instance per navigator (the root one and the tab shell's).
class KeyboardDismissObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! PageRoute) return;
    // The new page has not taken focus yet: what is focused now belongs to
    // the page being covered.
    final focused = FocusManager.instance.primaryFocus;
    if (focused == null || focused is FocusScopeNode) return;
    focused.unfocus();
  }
}
