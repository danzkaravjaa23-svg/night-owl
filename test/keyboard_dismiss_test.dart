import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/router/keyboard_observer.dart';
import 'package:night_owl_ub/core/widgets/keyboard_dismiss_area.dart';
import 'package:night_owl_ub/core/widgets/tab_stack.dart';

// Testers, build 17: "when I pull the chat down the typing part stays and I
// can't see the chat" and "the typing thing stays on the feed after I leave
// the chat".

/// A chat in miniature: messages above, the composer below.
Widget _chat({VoidCallback? onDismiss, int messages = 2}) => MaterialApp(
        home: Scaffold(
            body: Column(children: [
      Expanded(
          child: KeyboardDismissArea(
              onDismiss: onDismiss,
              child: Align(
                  alignment: Alignment.topCenter,
                  child: ListView(shrinkWrap: true, reverse: true, children: [
                    for (var i = 0; i < messages; i++)
                      SizedBox(height: 40, child: Text('message $i'))
                  ])))),
      const TextField(key: ValueKey('composer')),
    ])));

Future<void> _openKeyboard(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('composer')));
  await tester.pump();
  expect(tester.testTextInput.isVisible, isTrue);
  expect(textFieldHasFocus(), isTrue);
}

void _expectClosed(WidgetTester tester) {
  expect(tester.testTextInput.isVisible, isFalse);
  expect(textFieldHasFocus(), isFalse);
}

void main() {
  group('messages of a chat', () {
    testWidgets('pulling down closes the keyboard, even in a short chat',
        (tester) async {
      await tester.pumpWidget(_chat());
      await _openKeyboard(tester);

      // Empty space under two short messages: nothing scrolls here.
      await tester.dragFrom(const Offset(200, 250), const Offset(0, 80));
      await tester.pump();

      _expectClosed(tester);
    });

    testWidgets('pulling down closes it in a long chat too', (tester) async {
      await tester.pumpWidget(_chat(messages: 60));
      await _openKeyboard(tester);

      await tester.dragFrom(const Offset(200, 250), const Offset(0, 80));
      await tester.pump();

      _expectClosed(tester);
    });

    testWidgets('dragging up or sideways keeps the keyboard', (tester) async {
      await tester.pumpWidget(_chat(messages: 60));
      await _openKeyboard(tester);

      await tester.dragFrom(const Offset(200, 300), const Offset(0, -120));
      await tester.pump();
      await tester.dragFrom(const Offset(100, 300), const Offset(160, 40));
      await tester.pump();
      // Too short to be a pull.
      await tester.dragFrom(const Offset(200, 300),
          const Offset(0, KeyboardDismissArea.pullDistance - 8));
      await tester.pump();

      expect(tester.testTextInput.isVisible, isTrue);
      expect(textFieldHasFocus(), isTrue);
    });

    testWidgets('a tap between the messages closes it and the emoji panel',
        (tester) async {
      var dismissed = 0;
      await tester.pumpWidget(_chat(onDismiss: () => dismissed++));
      await _openKeyboard(tester);

      await tester.tapAt(const Offset(200, 300));
      await tester.pump();

      _expectClosed(tester);
      expect(dismissed, 1);

      // One pull reports once, however far the finger goes.
      await tester.dragFrom(const Offset(200, 200), const Offset(0, 300));
      await tester.pump();
      expect(dismissed, 2);
    });
  });

  group('leaving a page', () {
    Widget app(Widget Function(BuildContext) home) => MaterialApp(
        navigatorObservers: [KeyboardDismissObserver()],
        home: Builder(builder: home));

    Route<void> page(Widget child) =>
        MaterialPageRoute<void>(builder: (_) => Scaffold(body: child));

    testWidgets('a page that closes takes its keyboard with it',
        (tester) async {
      late BuildContext home;
      await tester.pumpWidget(app((context) {
        home = context;
        return const Scaffold(body: Text('feed'));
      }));
      Navigator.of(home).push(page(const TextField(key: ValueKey('composer'))));
      await tester.pumpAndSettle();
      await _openKeyboard(tester);

      Navigator.of(home).pop();
      await tester.pump(); // the page has only begun to leave
      _expectClosed(tester);

      await tester.pumpAndSettle();
      expect(find.text('feed'), findsOneWidget);
      _expectClosed(tester);
    });

    testWidgets('focus handed to a field underneath is dropped again',
        (tester) async {
      // What the tester's phone showed: back from the chat, and the keyboard
      // stays over a page whose field (or a hidden tab's) took the focus.
      final under = FocusNode();
      addTearDown(under.dispose);
      late BuildContext home;
      await tester.pumpWidget(app((context) {
        home = context;
        return Scaffold(body: TextField(focusNode: under));
      }));
      Navigator.of(home).push(page(const TextField(key: ValueKey('composer'))));
      await tester.pumpAndSettle();
      await _openKeyboard(tester);

      Navigator.of(home).pop();
      under.requestFocus(); // the page underneath grabs the focus as it shows
      await tester.pumpAndSettle();

      expect(under.hasFocus, isFalse);
      _expectClosed(tester);
    });

    testWidgets('a page that opens in its place keeps its own keyboard',
        (tester) async {
      late BuildContext home;
      await tester.pumpWidget(app((context) {
        home = context;
        return const Scaffold(body: Text('feed'));
      }));
      Navigator.of(home).push(page(const TextField(key: ValueKey('composer'))));
      await tester.pumpAndSettle();
      await _openKeyboard(tester);

      Navigator.of(home).pushReplacement(
          page(const TextField(key: ValueKey('search'), autofocus: true)));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('search')), findsOneWidget);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(textFieldHasFocus(), isTrue);

      // The same when one page is popped and another pushed in one go.
      Navigator.of(home).pop();
      Navigator.of(home)
          .push(page(const TextField(key: ValueKey('note'), autofocus: true)));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('note')), findsOneWidget);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(textFieldHasFocus(), isTrue);
    });

    testWidgets('a sheet that opens is not left behind the keyboard',
        (tester) async {
      // Tester: the options of a message opened under the keyboard.
      late BuildContext home;
      await tester.pumpWidget(app((context) {
        home = context;
        return const Scaffold(body: TextField(key: ValueKey('composer')));
      }));
      await _openKeyboard(tester);

      showModalBottomSheet<void>(
          context: home, builder: (_) => const Text('options'));
      await tester.pumpAndSettle();

      expect(find.text('options'), findsOneWidget);
      _expectClosed(tester);

      // It stays away once the sheet has closed.
      Navigator.of(home).pop();
      await tester.pumpAndSettle();
      expect(find.text('options'), findsNothing);
      _expectClosed(tester);
    });

    testWidgets('a sheet with a field of its own gets the keyboard',
        (tester) async {
      late BuildContext home;
      await tester.pumpWidget(app((context) {
        home = context;
        return const Scaffold(body: TextField(key: ValueKey('composer')));
      }));
      await _openKeyboard(tester);

      showModalBottomSheet<void>(
          context: home,
          builder: (_) =>
              const TextField(key: ValueKey('note'), autofocus: true));
      await tester.pumpAndSettle();

      expect(tester.testTextInput.isVisible, isTrue);
      final note = tester.widget<TextField>(find.byKey(const ValueKey('note')));
      expect(
          tester
              .widget<EditableText>(find.descendant(
                  of: find.byWidget(note), matching: find.byType(EditableText)))
              .focusNode
              .hasFocus,
          isTrue);
    });

    testWidgets('a dialog leaves the field under it alone', (tester) async {
      late BuildContext home;
      await tester.pumpWidget(app((context) {
        home = context;
        return const Scaffold(body: TextField(key: ValueKey('composer')));
      }));
      await _openKeyboard(tester);

      showDialog<void>(
          context: home,
          builder: (_) => const AlertDialog(title: Text('sure?')));
      await tester.pumpAndSettle();
      Navigator.of(home).pop();
      await tester.pumpAndSettle();

      expect(find.text('sure?'), findsNothing);
      expect(textFieldHasFocus(), isTrue);
    });
  });

  testWidgets('a tab that is hidden does not keep the keyboard up',
      (tester) async {
    Widget tabs(int index) => MaterialApp(
            home: Scaffold(
                body: TabStack(index: index, children: const [
          TextField(key: ValueKey('composer')),
          Text('feed'),
        ])));
    await tester.pumpWidget(tabs(0));
    await _openKeyboard(tester);

    await tester.pumpWidget(tabs(1));
    await tester.pump();

    _expectClosed(tester);
  });
}
