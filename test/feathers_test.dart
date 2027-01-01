import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:night_owl_ub/core/services/screen_awake.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/features/admin/providers/admin_console_provider.dart';
import 'package:night_owl_ub/features/admin/screens/admin_feathers_screen.dart';
import 'package:night_owl_ub/features/admin/services/admin_console_service.dart';
import 'package:night_owl_ub/features/admin/widgets/admin_widgets.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/feathers/screens/feathers_screen.dart';
import 'package:night_owl_ub/features/feathers/screens/venue_code_screen.dart';
import 'package:night_owl_ub/features/feathers/services/feather_service.dart';
import 'package:night_owl_ub/features/feathers/widgets/feather_sheets.dart';
import 'package:night_owl_ub/features/profile/widgets/invite_sheet.dart';

import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import 'admin_console_fixture.dart';

const _place = 'seed:lounge';

Map<String, dynamic> _mine({
  bool enabled = true,
  bool visited = false,
  bool canName = false,
  bool staff = false,
  bool partner = true,
  List<Map<String, dynamic>> friends = const [],
  List<Map<String, dynamic>> entries = const [],
}) =>
    {
      'enabled': enabled,
      'rules': {
        'invite': 1000,
        'visit': 500,
        'content': 200,
        'friend_days': 3,
        'friend_window': 30,
        'claim_days': 14,
        'invites_per_month': 10,
        'hold_days': 14
      },
      'total': 12500,
      'waiting': 1500,
      'visited': visited,
      'can_name_inviter': canName,
      'partners': [
        if (partner) {'ref': _place, 'name': 'Lounge', 'staff': staff}
      ],
      'friends': friends,
      'entries': entries,
    };

Map<String, dynamic> _entry(String id, String kind,
        {int amount = 500, bool voided = false, int waitDays = 3}) =>
    {
      'id': id,
      'kind': kind,
      'amount': amount,
      'created_at': '2026-12-18T12:00:00Z',
      'available_at':
          DateTime.now().add(Duration(days: waitDays)).toIso8601String(),
      'voided': voided,
      'venue': kind == 'invite' ? null : 'Lounge',
      'friend': kind == 'invite' ? 'saruul' : null,
    };

class _Service extends FeatherService {
  Map<String, dynamic>? row;
  bool fail = false;
  InviterAnswer answer = InviterAnswer.ok;
  Map<String, dynamic> visit = {
    'status': 'ok',
    'amount': 500,
    'content': 0,
    'venue': 'Lounge'
  };
  final calls = <String>[];
  int codes = 0;
  _Service([this.row]);

  @override
  Future<Feathers?> mine() async {
    if (fail) throw StateError('offline');
    return row == null ? null : Feathers(row!);
  }

  @override
  Future<InviterAnswer> nameInviter(String username) async {
    calls.add('inviter $username');
    return answer;
  }

  @override
  Future<FeatherVisit> enterCode(String code) async {
    calls.add('code $code');
    return FeatherVisit(visit);
  }

  @override
  Future<FeatherCode> venueCode(String ref) async {
    if (fail) throw StateError('offline');
    if (over) throw const FeatherShiftOver();
    codes++;
    return (
      name: 'Lounge',
      code: codes == 1 ? '012345' : '678901',
      seconds: 3,
      until: until
    );
  }

  bool over = false;
  DateTime? until;
  String? login;
  bool taken = false; // another place has this login name

  @override
  Future<StaffSignIn> staffSignIn(String name, String password) async {
    calls.add('in $name $password');
    return StaffSignIn(password == 'right'
        ? {'status': 'ok', 'ref': _place}
        : {'status': 'wrong'});
  }

  @override
  Future<void> staffSignOut(String ref) async => calls.add('out $ref');
  @override
  Future<({String name, String password})> makeLogin(
      String ref, String name) async {
    calls.add('login $ref $name');
    if (taken) {
      throw const PostgrestException(message: 'duplicate key', code: '23505');
    }
    login = name;
    return (name: name, password: 'abcde-23456');
  }

  @override
  Future<void> dropLogin(String ref) async {
    calls.add('no login $ref');
    login = null;
  }

  @override
  Future<AdminFeathers> admin() async => AdminFeathers({
        'enabled': true,
        'month_budget': 1000000,
        'month_given': 4200,
        'people': 7,
        'venues': [
          {
            'ref': _place,
            'name': 'Lounge',
            'active': true,
            'tonight': 2,
            'month': 9,
            'login': login,
            'on_shift': 2,
            'staff': [
              {'id': 'staff-1', 'username': 'bataa'}
            ]
          }
        ],
        'entries': [
          {..._entry('e1', 'visit'), 'username': 'saruul'},
          {..._entry('e2', 'visit', voided: true), 'username': 'temuujin'},
        ],
      });
  @override
  Future<void> takeBack(String entry, String reason) async =>
      calls.add('void $entry $reason');
  @override
  Future<void> setVenue(String ref, bool active) async =>
      calls.add('venue $ref $active');
  @override
  Future<void> setStaff(String ref, String user, bool on) async =>
      calls.add('staff $ref $user $on');
  @override
  Future<void> setEnabled(bool enabled) async => calls.add('enabled $enabled');
}

class _Awake extends ScreenAwake {
  int held = 0;
  @override
  void hold() => held++;
  @override
  void release() => held--;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => GoogleFonts.config.allowRuntimeFetching = false);
  tearDown(() => AppColors.isDarkMode = true);

  Future<List<String>> show(
      WidgetTester tester, Widget screen, _Service service,
      {double width = 390,
      double height = 1600,
      double scale = 1,
      bool dark = true,
      List<Override> more = const []}) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    AppColors.isDarkMode = dark;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final opened = <String>[];
    Widget stop(GoRouterState state) {
      opened.add(state.uri.toString());
      return const Scaffold();
    }

    final router = GoRouter(initialLocation: '/start', routes: [
      GoRoute(path: '/start', builder: (_, __) => screen),
      GoRoute(path: '/feathers', builder: (_, s) => stop(s)),
      GoRoute(path: '/feathers/code/:ref', builder: (_, s) => stop(s)),
      GoRoute(path: '/creator/:id', builder: (_, s) => stop(s)),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          sessionUserIdProvider.overrideWithValue('me'),
          currentProfileProvider.overrideWith((_) async => null),
          featherServiceProvider.overrideWithValue(service),
          ...more
        ],
        child: MaterialApp.router(
            theme: dark ? ThemeData.dark() : ThemeData.light(),
            builder: (context, app) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: app!),
            routerConfig: router)));
    await tester.pumpAndSettle();
    return opened;
  }

  test('the log of the admins says what was done with a login', () {
    for (final action in ['feather_login_new', 'feather_login_off']) {
      expect(adminActionLabel(action), isNot(action));
    }
  });

  test('numbers, the night and the rules in words', () {
    expect(featherCount(0), '0');
    expect(featherCount(200), '200');
    expect(featherCount(1000), '1,000');
    expect(featherCount(1234567), '1,234,567');
    // 05:59 in Ulaanbaatar is still last night, 06:00 is the next one.
    expect(featherNight(DateTime.utc(2026, 12, 18, 21, 59)), '2026-12-18');
    expect(featherNight(DateTime.utc(2026, 12, 18, 22)), '2026-12-19');
    final words = [
      for (final (title, text) in featherRuleLines(Feathers(_mine()).rules))
        '$title $text'
    ].join(' ');
    for (final must in ['1,000', '500', '200', 'мөнгө биш', 'Apple']) {
      expect(words, contains(must));
    }
  });

  test('an invite names the person to write', () {
    expect(inviteMessage('@saruul'), contains('@saruul гэж бичээрэй'));
    expect(inviteMessage(''), isNot(contains('@')));
  });

  for (final dark in [true, false]) {
    testWidgets('my feathers on a narrow phone, large text, dark $dark',
        (tester) async {
      await show(
          tester,
          const FeathersScreen(),
          _Service(_mine(canName: true, staff: true, friends: [
            {'id': 'f1', 'username': 'saruul', 'done': true},
            {'id': 'f2', 'username': 'nomin', 'missed': true},
            {'id': 'f3', 'username': 'temuujin'},
          ], entries: [
            _entry('e1', 'visit'),
            _entry('e2', 'invite', amount: 1000, waitDays: -1),
            _entry('e3', 'content', amount: 200, voided: true),
          ])),
          width: 320,
          height: 3200,
          scale: 1.5,
          dark: dark);
      expect(tester.takeException(), isNull);
      expect(find.text('12,500'), findsOneWidget);
      expect(find.textContaining('1,500 нь баталгаажихыг'), findsOneWidget);
      expect(find.textContaining('мөнгө биш'), findsOneWidget);
      expect(find.text('Идэвхтэй болсон'), findsOneWidget);
      expect(find.text('Хугацаандаа идэвхтэй болоогүй'), findsOneWidget);
      expect(find.text('Найзаа урьсан: saruul'), findsOneWidget);
      expect(find.textContaining('Цуцлагдсан'), findsOneWidget);
      expect(find.textContaining('Баталгаажсан'), findsOneWidget);
    });
  }

  testWidgets('nothing to earn while the points are off', (tester) async {
    await show(tester, const FeathersScreen(), _Service(_mine(enabled: false)));
    expect(find.textContaining('түр зогссон'), findsOneWidget);
    expect(find.text('Өд цуглуулах'), findsNothing);
    expect(find.text('12,500'), findsOneWidget);
  });

  testWidgets('a server without feathers, and one that does not answer',
      (tester) async {
    await show(tester, const FeathersScreen(), _Service());
    expect(find.text('Өд удахгүй нээгдэнэ'), findsOneWidget);

    final service = _Service(_mine())..fail = true;
    await show(tester, const FeathersScreen(), service);
    expect(find.text('Өдийг ачаалж чадсангүй'), findsOneWidget);
  });

  testWidgets('the code of a place gives feathers', (tester) async {
    final service = _Service(_mine())..visit = {'status': 'wrong', 'amount': 0};
    await show(tester, const FeathersScreen(), service);
    await tester.tap(find.byKey(const ValueKey('feathers-visit')));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('feather-code'));
    await tester.enterText(field, '12a34');
    await tester.tap(find.byKey(const ValueKey('feather-code-send')));
    await tester.pumpAndSettle();
    expect(service.calls, isEmpty);
    expect(find.text('Код 6 оронтой тоо байна.'), findsOneWidget);

    // The sixth digit sends it; a wrong code empties the field.
    await tester.enterText(field, '111111');
    await tester.pumpAndSettle();
    expect(service.calls, ['code 111111']);
    expect(find.textContaining('Код буруу'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    // Still typing: the keyboard stays for the next try.
    expect(tester.testTextInput.isVisible, isTrue);
    expect(
        tester
            .state<EditableTextState>(
                find.descendant(of: field, matching: find.byType(EditableText)))
            .widget
            .focusNode
            .hasFocus,
        isTrue);

    service
      ..visit = {
        'status': 'ok',
        'amount': 500,
        'content': 200,
        'venue': 'Lounge'
      }
      ..row = _mine(visited: true);
    await tester.enterText(field, '222222');
    await tester.pumpAndSettle();
    expect(find.text('+700 өд'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('feather-code-done')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Өнөө шөнийн өдөө авсан'), findsOneWidget);
  });

  testWidgets('feathers that came are counted however the window is closed',
      (tester) async {
    final service = _Service(_mine());
    await show(tester, const FeathersScreen(), service);
    await tester.tap(find.byKey(const ValueKey('feathers-visit')));
    await tester.pumpAndSettle();
    service.row = _mine(visited: true);
    await tester.enterText(
        find.byKey(const ValueKey('feather-code')), '222222');
    await tester.pumpAndSettle();
    expect(find.text('+500 өд'), findsOneWidget);
    // Android's back instead of "Болсон".
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('+500 өд'), findsNothing);
    expect(find.textContaining('Өнөө шөнийн өдөө авсан'), findsOneWidget);
  });

  testWidgets('who invited me', (tester) async {
    final service = _Service(_mine(canName: true))
      ..answer = InviterAnswer.notFound;
    await show(tester, const FeathersScreen(), service);
    await tester.tap(find.byKey(const ValueKey('feathers-inviter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('inviter-send')));
    await tester.pumpAndSettle();
    expect(service.calls, isEmpty);

    await tester.enterText(
        find.byKey(const ValueKey('inviter-name')), '@saruul');
    await tester.tap(find.byKey(const ValueKey('inviter-send')));
    await tester.pumpAndSettle();
    expect(find.text(InviterAnswer.notFound.message), findsOneWidget);

    service
      ..answer = InviterAnswer.ok
      ..row = _mine();
    await tester.tap(find.byKey(const ValueKey('inviter-send')));
    await tester.pumpAndSettle();
    expect(service.calls, ['inviter @saruul', 'inviter @saruul']);
    expect(find.text(InviterAnswer.ok.message), findsOneWidget);
    expect(find.byKey(const ValueKey('feathers-inviter')), findsNothing);
  });

  testWidgets('the rules open from the header', (tester) async {
    await show(tester, const FeathersScreen(), _Service(_mine()));
    await tester.tap(find.byTooltip('Өдийн дүрэм'));
    await tester.pumpAndSettle();
    expect(find.text('Өд гэж юу вэ?'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('staff open the code of their place', (tester) async {
    final opened = await show(
        tester, const FeathersScreen(), _Service(_mine(staff: true)));
    await tester.tap(find.byKey(const ValueKey('feathers-show-$_place')));
    await tester.pumpAndSettle();
    expect(opened.single, startsWith('/feathers/code/seed'));
  });

  testWidgets('staff sign in with the name and password of their place',
      (tester) async {
    final service = _Service(_mine());
    final opened = await show(tester, const FeathersScreen(), service,
        width: 320, scale: 1.5);
    // A guest has no code to show, only the way in.
    expect(find.byKey(const ValueKey('feathers-show-$_place')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('feathers-staff-sign-in')));
    await tester.pumpAndSettle();
    final send = find.byKey(const ValueKey('staff-send'));
    final password = find.byKey(const ValueKey('staff-password'));
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(service.calls, isEmpty);
    expect(tester.widget<TextField>(password).obscureText, isTrue);
    await tester.enterText(find.byKey(const ValueKey('staff-name')), 'sugar');
    await tester.enterText(password, 'nope');
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(find.text('Нэвтрэх нэр эсвэл нууц үг буруу байна.'), findsOneWidget);
    expect(opened, isEmpty);
    await tester.enterText(password, 'right');
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(service.calls, ['in sugar nope', 'in sugar right']);
    expect(opened.single, startsWith('/feathers/code/seed'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a shift is left from the code, and says when it is over',
      (tester) async {
    final service = _Service(_mine())..until = DateTime(2026, 12, 26, 6, 5);
    final opened = await show(
        tester, const VenueCodeScreen(venueRef: _place), service,
        more: [screenAwakeProvider.overrideWithValue(_Awake())]);
    await tester.tap(find.text('Ажилтнаас гарах · 06:05 хүртэл'));
    await tester.pumpAndSettle();
    expect(service.calls, ['out $_place']);
    expect(opened, ['/feathers']);

    await show(tester, const VenueCodeScreen(venueRef: _place),
        _Service(_mine())..over = true,
        more: [screenAwakeProvider.overrideWithValue(_Awake())]);
    expect(find.textContaining('Нэвтрэлт дууссан байна'), findsOneWidget);
    expect(find.text('Дахин оролдох'), findsNothing);
    // Staff made by an admin have no shift to end.
    await show(tester, const VenueCodeScreen(venueRef: _place), _Service(),
        more: [screenAwakeProvider.overrideWithValue(_Awake())]);
    expect(find.byKey(const ValueKey('staff-leave')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the code changes by itself and the phone stays awake',
      (tester) async {
    final service = _Service(), awake = _Awake();
    await show(tester, const VenueCodeScreen(venueRef: _place), service,
        width: 320,
        height: 640,
        scale: 1.5,
        more: [screenAwakeProvider.overrideWithValue(awake)]);
    expect(find.text('012 345'), findsOneWidget);
    expect(awake.held, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(service.codes, 1);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('678 901'), findsOneWidget);
    // No network: the old code is not left on the screen.
    service.fail = true;
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.text('678 901'), findsNothing);
    expect(find.text('Дахин оролдох'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    expect(awake.held, 0);
  });

  testWidgets('the code comes back by itself, and is not asked for unseen',
      (tester) async {
    final service = _Service();
    await show(tester, const VenueCodeScreen(venueRef: _place), service,
        more: [screenAwakeProvider.overrideWithValue(_Awake())]);
    Future<void> seconds(int count) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pump();
    }

    service.fail = true;
    await seconds(3);
    expect(find.text('Дахин оролдох'), findsOneWidget);
    service.fail = false;
    await seconds(6);
    expect(find.byKey(const ValueKey('venue-code')), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final asked = service.codes;
    await seconds(60);
    expect(service.codes, asked);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(service.codes, asked + 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('with very large text staff can still sign out', (tester) async {
    final service = _Service()..until = DateTime(2026, 12, 26, 6, 5);
    await show(tester, const VenueCodeScreen(venueRef: _place), service,
        width: 360,
        height: 640,
        scale: 2,
        more: [screenAwakeProvider.overrideWithValue(_Awake())]);
    expect(tester.takeException(), isNull);
    final leave = find.byKey(const ValueKey('staff-leave'));
    await tester.ensureVisible(leave);
    await tester.pumpAndSettle();
    await tester.tap(leave);
    await tester.pumpAndSettle();
    expect(service.calls, ['out $_place']);
  });

  testWidgets('the cards on other pages', (tester) async {
    const page = Scaffold(
        body: Column(children: [
      FeatherCard(),
      PartnerPlaceCard(venueRef: _place),
      PartnerPlaceCard(venueRef: 'seed:other'),
    ]));
    final opened = await show(tester, page, _Service(_mine()));
    expect(find.text('12,500 өд'), findsOneWidget);
    expect(find.byKey(const ValueKey('partner-place')), findsOneWidget);
    expect(find.text('Энд ирээд 500 өд аваарай'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('feather-card')));
    await tester.pumpAndSettle();
    expect(opened, ['/feathers']);
  });

  testWidgets('no cards without feathers', (tester) async {
    for (final service in [_Service(), _Service(_mine())..fail = true]) {
      await show(
          tester,
          const Scaffold(
              body: Column(children: [
            FeatherCard(),
            PartnerPlaceCard(venueRef: _place),
          ])),
          service);
      expect(find.byKey(const ValueKey('feather-card')), findsNothing);
      expect(find.byKey(const ValueKey('partner-place')), findsNothing);
    }
  });

  testWidgets('admin: one login for a place, its password seen once',
      (tester) async {
    final service = _Service(_mine());
    final session = AdminFixtureSession();
    addTearDown(session.close);
    await show(tester, const AdminFeathersScreen(), service, more: [
      adminConsoleAccessProvider.overrideWithValue(AdminConsoleAccess(
          AdminConsoleFixtureService(),
          session,
          const AdminConsoleSummary(adminFixtureOwner, {})))
    ]);
    final row = find.byKey(const ValueKey('admin-feather-login-$_place'));
    await tester.tap(row);
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('admin-login-name'));
    expect(tester.widget<TextField>(field).controller!.text, 'lounge');
    final create = find.widgetWithText(FilledButton, 'Үүсгэх');
    await tester.enterText(field, 'шар');
    await tester.pump();
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    await tester.enterText(field, 'Lounge-1');
    await tester.pump();
    service.taken = true;
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(find.textContaining('аль хэдийн ашиглагдаж'), findsOneWidget);
    service
      ..taken = false
      ..calls.clear();
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.enterText(field, 'Lounge-1');
    await tester.pump();
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(find.text('abcde-23456'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('abcde-23456'), findsOneWidget,
        reason: 'back does not take away what is seen only once');
    await tester.tap(find.widgetWithText(FilledButton, 'Болсон'));
    await tester.pumpAndSettle();
    expect(find.text('abcde-23456'), findsNothing);
    expect(find.text('lounge-1'), findsOneWidget);

    // A new password ends the shifts, so it is asked first.
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.textContaining('Одоо нэвтэрсэн 2 утас'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Болих'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Нэвтрэлтийг хаах'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Хаах'));
    await tester.pumpAndSettle();
    expect(service.calls, ['login $_place lounge-1', 'no login $_place']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('admin: take feathers back, remove staff, stop everything',
      (tester) async {
    final service = _Service(_mine());
    final session = AdminFixtureSession();
    addTearDown(session.close);
    await show(tester, const AdminFeathersScreen(), service, more: [
      adminConsoleAccessProvider.overrideWithValue(AdminConsoleAccess(
          AdminConsoleFixtureService(),
          session,
          const AdminConsoleSummary(adminFixtureOwner, {})))
    ]);
    expect(find.text('4,200 өд'), findsOneWidget);
    expect(find.text('Өнөө шөнө 2, энэ сард 9 зочин'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('admin-feather-e1')));
    await tester.pumpAndSettle();
    final yes = find.widgetWithText(FilledButton, 'Цуцлах');
    expect(tester.widget<FilledButton>(yes).onPressed, isNull);
    await tester.enterText(
        find.byKey(const ValueKey('admin-feather-reason')), 'Хуурамч');
    await tester.pump();
    await tester.tap(yes);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Хасах'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Хасах'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Өд цуглуулах'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Болих'));
    await tester.pumpAndSettle();
    expect(service.calls, ['void e1 Хуурамч', 'staff $_place staff-1 false']);
    await tester.tap(find.text('Өд цуглуулах'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Зогсоох'));
    await tester.pumpAndSettle();
    expect(service.calls.last, 'enabled false');
    expect(tester.takeException(), isNull);
  });
}
