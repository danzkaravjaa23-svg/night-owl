import 'dart:async';

import 'package:flutter/material.dart';

import '../widgets/keyboard_dismiss_area.dart';

/// Closes the keyboard when a page opens or closes and keeps it closed when
/// the person comes back.
///
/// Flutter hands a page's text field its focus back when the page above it
/// closes, so the keyboard rose by itself after looking at a profile, a post
/// or a photo (testers: "the keyboard comes out on transitions"). Clearing
/// the field's focus as the page is covered leaves nothing to hand back.
/// A dialog is left alone: a field under it keeps its focus.
///
/// A sheet rises from the bottom, where the keyboard is, so a keyboard left
/// open covers it (testers: the options of a message opened behind the
/// keyboard, "the typing thing just won't go away"). The keyboard closes as
/// a sheet opens; a sheet with a field of its own raises it again by itself.
///
/// A page that closes takes its keyboard with it. On a tester's phone the
/// keyboard of a chat stayed over the feed after going back ("the typing
/// thing stays on the feed"), so closing is not left to the field being
/// thrown away: the keyboard is closed as the page goes, and once more after
/// the page underneath has taken the focus, in case it handed the focus to a
/// field of its own or of a hidden tab.
///
/// One instance per navigator (the root one and the tab shell's).
class KeyboardDismissObserver extends NavigatorObserver {
  /// Routes opened on any navigator, and whether one opened in this turn of
  /// the event loop. A page, sheet or dialog that opens as another page
  /// closes may raise its own keyboard (a field with autofocus); the late
  /// close below must not take that one away. Navigator reports what opened
  /// before what closed, so "in this turn" covers a page replacing another.
  static int _opened = 0;
  static bool _openedThisTurn = false;

  static void _noteOpened() {
    _opened++;
    if (_openedThisTurn) return;
    _openedThisTurn = true;
    scheduleMicrotask(() => _openedThisTurn = false);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _noteOpened();
    if (route is ModalBottomSheetRoute) return closeKeyboard();
    if (route is! PageRoute) return;
    // The new page has not taken focus yet: what is focused now belongs to
    // the page being covered.
    final focused = FocusManager.instance.primaryFocus;
    if (focused == null || focused is FocusScopeNode) return;
    focused.unfocus();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _pageClosed(route, previousRoute);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _pageClosed(route, previousRoute);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (newRoute != null) _noteOpened();
    if (oldRoute != null) _pageClosed(oldRoute, newRoute);
  }

  /// [closed] left the navigator and [shown] is what stands in its place.
  void _pageClosed(Route<dynamic> closed, Route<dynamic>? shown) {
    if (closed is! PageRoute) return;
    // A page taken out from under the one on screen leaves that one's
    // keyboard alone.
    if (shown == null || !shown.isCurrent) return;
    closeKeyboard();
    if (_openedThisTurn) return;
    final opened = _opened;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_opened == opened) closeKeyboard();
    });
  }
}
