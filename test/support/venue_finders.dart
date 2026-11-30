import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Venue names are also drawn as captions under the owl map pins (keyed
/// `venue-name-<id>` in `venue_map_view.dart`). Finds [text] everywhere except
/// inside those captions, so a test can target the selected card, the list or
/// the information sheet without matching the pin caption as well.
Finder venueTextOutsidePins(String text) => find.byElementPredicate(
      (element) {
        final widget = element.widget;
        if (widget is! Text || widget.data != text) return false;
        var onPin = false;
        element.visitAncestorElements((ancestor) {
          final key = ancestor.widget.key;
          if (key is ValueKey<String> && key.value.startsWith('venue-name-')) {
            onPin = true;
            return false;
          }
          return true;
        });
        return !onPin;
      },
      description: 'text "$text" outside map pin captions',
    );
