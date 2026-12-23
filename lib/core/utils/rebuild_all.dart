import 'package:flutter/widgets.dart';

/// Builds every widget anew in the next frame. The colours (AppColors) and the
/// texts (tr) are read from global values, so a widget that depends on nothing
/// else would keep the old ones. State (scrolling, input, pages) stays.
void rebuildAll() {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    void visit(Element element) {
      element.markNeedsBuild();
      element.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
  });
  WidgetsBinding.instance.ensureVisualUpdate();
}
