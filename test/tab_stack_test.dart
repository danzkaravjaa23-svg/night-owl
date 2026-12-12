import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:night_owl_ub/core/widgets/tab_stack.dart';

/// A tab page with state of its own (a counter) that also counts how often
/// it came back to the front.
class _Page extends StatefulWidget {
  final String name;
  const _Page(this.name);
  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> with TabShown {
  int taps = 0, shown = 0;

  @override
  void onTabShown() => setState(() => shown++);

  @override
  Widget build(BuildContext context) => Center(
      child: TextButton(
          onPressed: () => setState(() => taps++),
          child: Text('${widget.name} taps=$taps shown=$shown')));
}

GoRouter _router() => GoRouter(initialLocation: '/a', routes: [
      StatefulShellRoute(
          builder: (context, state, shell) => Scaffold(
              body: shell,
              bottomNavigationBar: Row(children: [
                TextButton(
                    onPressed: () => context.go('/a'),
                    child: const Text('tab a')),
                TextButton(
                    onPressed: () => context.go('/b'),
                    child: const Text('tab b')),
              ])),
          navigatorContainerBuilder: (context, shell, children) =>
              TabStack(index: shell.currentIndex, children: children),
          branches: [
            StatefulShellBranch(routes: [
              GoRoute(path: '/a', builder: (_, __) => const _Page('a')),
            ]),
            StatefulShellBranch(routes: [
              GoRoute(path: '/b', builder: (_, __) => const _Page('b')),
            ]),
          ]),
      GoRoute(
          path: '/detail',
          builder: (_, __) => const Scaffold(body: Text('detail'))),
    ]);

void main() {
  testWidgets('a tab is as it was left when you come back to it',
      (tester) async {
    final router = _router();
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    await tester.tap(find.text('a taps=0 shown=0'));
    await tester.tap(find.text('a taps=0 shown=0'));
    await tester.pumpAndSettle();
    expect(find.text('a taps=2 shown=0'), findsOneWidget);

    await tester.tap(find.text('tab b'));
    await tester.pumpAndSettle();
    expect(find.text('b taps=0 shown=0'), findsOneWidget);
    // Tab a is hidden, not thrown away.
    expect(find.text('a taps=2 shown=0'), findsNothing);
    expect(find.text('a taps=2 shown=0', skipOffstage: false), findsOneWidget);

    await tester.tap(find.text('tab a'));
    await tester.pumpAndSettle();
    // The same page (its taps are still there), told that it is back.
    expect(find.text('a taps=2 shown=1'), findsOneWidget);
    expect(find.text('b taps=0 shown=0'), findsNothing);
  });

  testWidgets('a hidden tab stops ticking; closing a page over a tab counts',
      (tester) async {
    final router = _router();
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    await tester.tap(find.text('tab b'));
    await tester.pumpAndSettle();
    final hidden =
        tester.element(find.text('a taps=0 shown=0', skipOffstage: false));
    expect(TickerMode.of(hidden), isFalse,
        reason: 'videos and animations of a hidden tab pause');
    expect(
        TickerMode.of(tester.element(find.text('b taps=0 shown=0'))), isTrue);

    router.push('/detail');
    await tester.pumpAndSettle();
    expect(find.text('detail'), findsOneWidget);
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('b taps=0 shown=1'), findsOneWidget,
        reason: 'back from a page opened over the tab');
  });
}
