import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/notifications/activity_chime.dart';
import 'package:night_owl_ub/features/shell/main_shell.dart';

List<Map<String, dynamic>> _rows(int unread, {int read = 2}) => [
      for (var i = 0; i < unread; i++) {'id': 'u$i', 'is_read': false},
      for (var i = 0; i < read; i++) {'id': 'r$i', 'is_read': true},
    ];

Future<void> _pump(WidgetTester tester, List<Map<String, dynamic>> rows) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(initialLocation: '/feed', routes: [
    ShellRoute(builder: (_, __, child) => MainShell(child: child), routes: [
      for (final path in ['/feed', '/explore', '/dm', '/profile'])
        GoRoute(
            path: path,
            builder: (_, __) => Scaffold(body: Text('destination $path'))),
    ]),
  ]);
  addTearDown(router.dispose);
  await tester.pumpWidget(ProviderScope(overrides: [
    unreadDmCountProvider
        .overrideWithValue(rows.where((row) => row['is_read'] == false).length),
  ], child: MaterialApp.router(routerConfig: router)));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    await Supabase.initialize(
      url: 'https://example.test',
      anonKey: 'test-only-anon-key',
      debug: false,
      httpClient: MockClient((request) async => http.Response('[]', 200)),
      authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          detectSessionInUri: false,
          localStorage: EmptyLocalStorage()),
    );
  });
  tearDown(() async => Supabase.instance.dispose());

  testWidgets('Messages tab shows the unread count and announces it',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, _rows(3));
    expect(find.byKey(const ValueKey('nav-unread-badge')), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    final badge =
        tester.getRect(find.byKey(const ValueKey('nav-unread-badge')));
    final label = tester.getRect(find.text('Мессеж'));
    expect((badge.center.dx - label.center.dx).abs(), lessThan(40),
        reason: 'the badge sits on the Messages icon');
    expect(find.bySemanticsLabel(RegExp('Мессеж')), findsWidgets);
    final node = tester.getSemantics(find.text('Мессеж'));
    expect(node.value, '3 уншаагүй');
    semantics.dispose();
  });

  testWidgets('more than nine unread shows 9+', (tester) async {
    await _pump(tester, _rows(12));
    expect(find.text('9+'), findsOneWidget);
  });

  testWidgets('no badge when everything is read', (tester) async {
    await _pump(tester, _rows(0));
    expect(find.byKey(const ValueKey('nav-unread-badge')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  group('unreadDmCountProvider', () {
    ProviderContainer container(
        String? me, Stream<List<Map<String, dynamic>>> rows) {
      final c = ProviderContainer(overrides: [
        sessionUserIdProvider.overrideWithValue(me),
        incomingMessagesProvider.overrideWith((_) => rows),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    test('counts unread rows when the server count is unavailable', () async {
      final c = container('me', Stream.value(_rows(4)));
      c.listen(unreadDmCountProvider, (_, __) {});
      await c.read(incomingMessagesProvider.future);
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(c.read(unreadDmCountProvider), 4);
    });

    test('signed out or still loading shows no badge', () {
      expect(
          container(null, Stream.value(_rows(4))).read(unreadDmCountProvider),
          0);
      expect(
          container('me', const Stream.empty()).read(unreadDmCountProvider), 0);
    });
  });
}
