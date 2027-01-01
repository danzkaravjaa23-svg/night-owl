import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as image;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/constants/avatar_presets.dart';
import 'package:night_owl_ub/core/constants/community_rules.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/widgets/app_avatar.dart';
import 'package:night_owl_ub/core/widgets/gradient_button.dart';
import 'package:night_owl_ub/features/auth/screens/setup_screen.dart';
import 'package:night_owl_ub/features/auth/services/account_metadata_service.dart';
import 'package:night_owl_ub/features/auth/widgets/auth_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const me = 'fixture-user';
  var signInId = me;
  var setupComplete = true;
  var communityAccepted = true;
  Map<String, dynamic>? profile;
  late List<Map<String, dynamic>> writes;
  late List<http.Request> uploads;
  var metadataWrites = 0;
  late List<http.Request> metadataRequests;
  late http.Client transport;
  var rejectLoad = false;
  Future<http.Response> Function(http.Request)? saveReply;
  Future<http.Response> Function(http.Request)? uploadReply;
  Future<http.Response> Function(http.Request)? metadataReply;
  Future<http.Response> Function(http.Request)? draftReply;
  http.Response response(http.Request request, Object? body,
          [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json'}, request: request);
  Map<String, dynamic> user(String id) => {
        'id': id,
        'aud': 'authenticated',
        'created_at': '2026-10-07T00:00:00Z',
        'user_metadata': {
          'setup_complete': setupComplete,
          if (communityAccepted)
            ...CommunityRules.acceptance(DateTime.utc(2026, 11, 3)),
        },
      };
  http.Response metadataResponse(http.Request request) {
    final authorization = request.headers.entries
        .firstWhere((entry) => entry.key.toLowerCase() == 'authorization')
        .value;
    final payload = jsonDecode(utf8.decode(base64Url.decode(
        base64Url.normalize(authorization.substring(7).split('.')[1])))) as Map;
    final owner = user(payload['sub'] as String);
    return response(request, {
      ...owner,
      'user_metadata': {
        ...owner['user_metadata'] as Map<String, dynamic>,
        ...(jsonDecode(request.body) as Map)['data'] as Map<String, dynamic>,
      },
    });
  }

  Future<void> signIn([String id = me]) async {
    signInId = id;
    await Supabase.instance.client.auth.signInWithPassword(
        email: '$id@example.test', password: 'fixture-password');
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    signInId = me;
    profile = {
      'id': me,
      'username': 'fixture_user',
      'full_name': 'Fixture',
      'bio': 'Saved bio',
      'avatar_url': null,
      'interests': <String>[]
    };
    writes = [];
    uploads = [];
    metadataWrites = 0;
    metadataRequests = [];
    rejectLoad = false;
    saveReply = null;
    uploadReply = null;
    metadataReply = null;
    transport = MockClient((request) async {
      final path = request.url.path;
      if (path == '/auth/v1/token') {
        final payload = base64Url
            .encode(utf8.encode(jsonEncode({
              'sub': signInId,
              'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
            })))
            .replaceAll('=', '');
        return response(request, {
          'access_token': 'fixture.$payload.fixture',
          'refresh_token': 'fixture-refresh',
          'token_type': 'bearer',
          'expires_in': 3600,
          'user': user(signInId)
        });
      }
      if (path == '/rest/v1/rpc/get_own_profile_draft') {
        return draftReply != null
            ? await draftReply!(request)
            : response(request,
                {'code': 'PGRST202', 'message': 'fixture missing'}, 404);
      }
      if (path == '/rest/v1/profiles' && request.method == 'GET') {
        return rejectLoad
            ? response(request, {'message': 'offline', 'code': 'XX000'}, 400)
            : response(request, profile == null ? [] : [profile]);
      }
      if (path == '/rest/v1/profiles' && request.method == 'POST') {
        writes.add(Map<String, dynamic>.from(jsonDecode(request.body) as Map));
        if (saveReply != null) return await saveReply!(request);
        return response(request, {});
      }
      if (path.startsWith('/storage/v1/object/avatars/')) {
        uploads.add(request);
        if (uploadReply != null) return await uploadReply!(request);
        return response(request, {'Key': path});
      }
      if (path == '/auth/v1/user' && request.method == 'PUT') {
        metadataWrites++;
        metadataRequests.add(request);
        if (metadataReply != null) return await metadataReply!(request);
        return metadataResponse(request);
      }
      return response(request, []);
    });
    await Supabase.initialize(
        url: 'https://example.test',
        anonKey: 'fixture-public-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            localStorage: EmptyLocalStorage()),
        httpClient: transport);
  });
  setUp(() async {
    signInId = me;
    setupComplete = true;
    communityAccepted = true;
    profile = {
      'id': me,
      'username': 'fixture_user',
      'full_name': 'Fixture',
      'bio': 'Saved bio',
      'avatar_url': null,
      'interests': <String>[]
    };
    writes = [];
    uploads = [];
    metadataWrites = 0;
    metadataRequests = [];
    rejectLoad = false;
    saveReply = null;
    uploadReply = null;
    metadataReply = null;
    draftReply = null;
    await signIn();
  });
  tearDown(() => AppColors.isDarkMode = true);
  tearDownAll(() async => Supabase.instance.dispose());

  Future<void> render(WidgetTester tester,
      {bool edit = true,
      Future<Uint8List?> Function()? picker,
      double width = 390,
      double height = 1000,
      double textScale = 1,
      bool dark = true}) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    AppColors.isDarkMode = dark;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final router = GoRouter(initialLocation: '/setup', routes: [
      GoRoute(
          path: '/setup',
          builder: (_, __) => SetupScreen(
              forceEdit: edit,
              avatarPicker: picker,
              metadataService: AccountMetadataService(
                  client: Supabase.instance.client, httpClient: transport))),
      GoRoute(
          path: '/profile',
          builder: (_, __) =>
              const Scaffold(body: Text('Profile destination'))),
      GoRoute(
          path: '/feed',
          builder: (_, __) => const Scaffold(body: Text('Feed destination'))),
      GoRoute(
          path: '/auth',
          builder: (_, __) => const Scaffold(body: Text('Auth destination'))),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp.router(
      routerConfig: router,
      theme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: TextScaler.linear(textScale)),
          child: child!),
    )));
    await tester.pumpAndSettle();
  }

  AppAvatar preview(WidgetTester tester) => tester
      .widget<AppAvatar>(find.byKey(const ValueKey('setup-avatar-preview')));
  Future<void> select(WidgetTester tester, NightOwlAvatarPreset preset) async {
    final target = find.byKey(ValueKey('avatar-preset-${preset.id}'));
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pump();
  }

  Future<void> choosePhoto(WidgetTester tester) async {
    final target = find.byKey(const ValueKey('setup-upload-avatar'));
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    final target = find.byKey(const ValueKey('setup-save'));
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pump();
  }

  Future<void> settleSave(WidgetTester tester) async {
    await tester.pumpAndSettle();
    // The shared auth client was initialized outside the widget's FakeAsync
    // zone. Finish its stream cancellation before asserting route completion.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  Future<void> agree(WidgetTester tester) async {
    final checkbox = find.byKey(const ValueKey('setup-community-agreement'));
    await tester.ensureVisible(checkbox);
    await tester.pumpAndSettle();
    await tester.tap(checkbox);
    await tester.pump();
  }

  Future<void> flushUpload(WidgetTester tester) async {
    // Native JPEG compression uses an isolate; allow its real event loop to
    // finish without waiting for a deliberately held upload/server response.
    for (var i = 0; i < 40 && uploads.isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
  }

  Uint8List photo() =>
      Uint8List.fromList(image.encodePng(image.Image(width: 2, height: 2)));

  void pendingProfile() {
    profile!.addAll({
      'moderation_status': 'pending',
      'moderation_public_ready': true,
      'moderation_version': '20000000-0000-4000-8000-000000000001',
    });
  }

  Map<String, dynamic> draft() => {
        'candidate': {
          'username': 'candidate_owl',
          'full_name': 'Pending Owl',
          'bio': 'Waiting for review',
          'avatar_url': NightOwlAvatars.all.last.value,
          'cover_url': null,
          'interests': <String>[],
        },
        'moderation_status': 'pending',
        'moderation_public_ready': true,
        'moderation_version': profile!['moderation_version'],
        'moderation_submitted_at': '2026-11-03T00:00:00Z',
      };

  testWidgets(
      'owner editor loads pending candidate and labels approved identity',
      (tester) async {
    pendingProfile();
    draftReply = (request) async {
      expect(request.url.queryParameters, isEmpty);
      expect(request.body, isNot(contains(me)));
      return response(request, draft());
    };
    await render(tester);
    final fields =
        tester.widgetList<TextFormField>(find.byType(TextFormField)).toList();
    expect(fields[0].controller!.text, 'Pending Owl');
    expect(fields[1].controller!.text, 'candidate_owl');
    expect(fields[2].controller!.text, 'Waiting for review');
    expect(preview(tester).imageUrl, NightOwlAvatars.all.last.value);
    expect(find.textContaining('Одоо нийтэд харагдах: @fixture_user'),
        findsOneWidget);
    expect(find.textContaining('таны шалгалтад илгээсэн өөрчлөлт'),
        findsOneWidget);
    await save(tester);
    await settleSave(tester);
    expect(writes.single['username'], 'candidate_owl');
    expect(writes.single['bio'], 'Waiting for review');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'unavailable pending draft shows baseline read-only then retry restores it',
      (tester) async {
    pendingProfile();
    await render(tester);
    expect(find.text('Илгээсэн өөрчлөлтийг ачаалж чадсангүй'), findsOneWidget);
    expect(
        tester.widget<TextFormField>(find.byType(TextFormField).first).enabled,
        isFalse);
    expect(writes, isEmpty);
    draftReply = (request) async => response(request, draft());
    await tester.tap(find.text('Илгээсэн өөрчлөлтөө дахин ачаалах'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextFormField>(find.byType(TextFormField).first)
            .controller!
            .text,
        'Pending Owl');
    expect(
        tester.widget<TextFormField>(find.byType(TextFormField).first).enabled,
        isTrue);
    expect(writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('legacy nullable interests do not hide a valid pending candidate',
      (tester) async {
    pendingProfile();
    draftReply = (request) async {
      final value = draft();
      (value['candidate'] as Map)['interests'] = null;
      return response(request, value);
    };
    await render(tester);
    final name = tester.widget<TextFormField>(find.byType(TextFormField).first);
    expect(name.controller!.text, 'Pending Owl');
    expect(name.enabled, isTrue);
    expect(find.text('Илгээсэн өөрчлөлтийг ачаалж чадсангүй'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mismatched review version cannot overwrite an unknown candidate',
      (tester) async {
    pendingProfile();
    draftReply = (request) async => response(request, {
          ...draft(),
          'moderation_version': '20000000-0000-4000-8000-000000000002',
        });
    await render(tester);
    expect(find.text('Илгээсэн өөрчлөлтийг ачаалж чадсангүй'), findsOneWidget);
    expect(
        tester.widget<TextFormField>(find.byType(TextFormField).first).enabled,
        isFalse);
    expect(writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'rejected replacement clearly edits the retained approved baseline',
      (tester) async {
    pendingProfile();
    profile!['moderation_status'] = 'rejected';
    draftReply = (request) async => response(request, {
          ...draft(),
          'candidate': null,
          'moderation_status': 'rejected',
        });
    await render(tester);
    expect(find.text('Профайлын өөрчлөлтийг зөвшөөрөөгүй'), findsOneWidget);
    expect(
        find.textContaining('Доорх нь өмнө баталсан профайл'), findsOneWidget);
    expect(
        tester
            .widget<TextFormField>(find.byType(TextFormField).first)
            .controller!
            .text,
        'Fixture');
    expect(
        tester.widget<TextFormField>(find.byType(TextFormField).first).enabled,
        isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'first pending profile uses owner row and does not pretend to have public baseline',
      (tester) async {
    pendingProfile();
    profile!['moderation_public_ready'] = false;
    var fetched = false;
    draftReply = (request) async {
      fetched = true;
      return response(request, draft());
    };
    await render(tester);
    expect(fetched, isFalse);
    expect(find.textContaining('Доорх нь таны анхны профайл'), findsOneWidget);
    expect(find.textContaining('Одоо нийтэд харагдах:'), findsNothing);
    expect(
        tester.widget<TextFormField>(find.byType(TextFormField).first).enabled,
        isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late owner draft cannot enter the next account editor',
      (tester) async {
    pendingProfile();
    draftReply = (request) async {
      await signIn('another-user');
      return response(request, draft());
    };
    await render(tester);
    expect(find.text('Pending Owl'), findsNothing);
    expect(writes, isEmpty);
    expect(Supabase.instance.client.auth.currentUser!.id, 'another-user');
    expect(
        find.text('Нэвтэрсэн бүртгэл өөрчлөгдлөө. Профайлаа дахин нээгээрэй.'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [true, false]) {
    testWidgets(
        'invalid username is brought into view after save in ${dark ? 'night' : 'day'}',
        (tester) async {
      await render(tester, width: 320, height: 680, textScale: 1.5, dark: dark);
      final username = find.byType(TextFormField).at(1);
      await tester.ensureVisible(username);
      await tester.enterText(username, 'x');
      await save(tester);
      await tester.pumpAndSettle();
      expect(writes, isEmpty);
      expect(
          find.text('Хамгийн багадаа 3 тэмдэгт').hitTestable(), findsOneWidget);
      expect(username.hitTestable(), findsOneWidget);
    });
  }

  for (final (saved, message) in [
    ({'moderation_status': 'approved'}, 'Профайл хадгалагдлаа'),
    (
      {'moderation_status': 'pending'},
      'Шалгалтад байна. Модератор баталсны дараа бусдад харагдана.'
    ),
    (<String, Object>{}, 'Хадгалагдлаа'),
  ]) {
    testWidgets('profile edit reports the saved state $saved truthfully',
        (tester) async {
      saveReply = (request) async {
        expect(request.url.queryParameters['select'], 'moderation_status');
        return response(request, saved);
      };
      await render(tester);
      await save(tester);
      await settleSave(tester);
      expect(writes, hasLength(1));
      expect(find.text('Profile destination'), findsOneWidget);
      expect(find.text(message), findsOneWidget);
      expect(find.textContaining('шалгалтад илгээлээ'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  /// The editor over the profile it was opened from.
  Future<GoRouter> overProfile(WidgetTester tester) async {
    await render(tester);
    final router = GoRouter.of(tester.element(find.byType(SetupScreen)));
    router.go('/profile');
    await tester.pumpAndSettle();
    router.push('/setup').ignore();
    await tester.pumpAndSettle();
    expect(find.byType(SetupScreen), findsOneWidget);
    return router;
  }

  testWidgets('Back asks before an edit is thrown away', (tester) async {
    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    final router = await overProfile(tester);
    await back();
    expect(find.text('Profile destination'), findsOneWidget,
        reason: 'nothing was changed');

    router.push('/setup').ignore();
    await tester.pumpAndSettle();
    final bio = find.byType(TextFormField).at(2);
    await tester.ensureVisible(bio);
    await tester.enterText(bio, 'A new bio');
    await tester.pump();
    await back();
    expect(find.text('Хадгалахгүй гарах уу?'), findsOneWidget);
    await tester.tap(find.text('Үргэлжлүүлэх'));
    await tester.pumpAndSettle();
    expect(find.text('A new bio'), findsOneWidget);
    // The arrow asks as well.
    await tester.tap(find.byType(GlassBack));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Гарах'));
    await tester.pumpAndSettle();
    expect(find.text('Profile destination'), findsOneWidget);
    expect(writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Back waits for a save under way', (tester) async {
    await overProfile(tester);
    final pending = Completer<http.Response>();
    http.Request? held;
    saveReply = (request) {
      held = request;
      return pending.future;
    };
    await save(tester);
    expect(held, isNotNull);
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(SetupScreen), findsOneWidget);
    expect(find.text('Хадгалахгүй гарах уу?'), findsNothing);
    pending.complete(response(held!, {}));
    await settleSave(tester);
    expect(find.text('Profile destination'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the head makes room for the field that is typed in',
      (tester) async {
    addTearDown(tester.view.reset);
    await render(tester, width: 360, height: 640, textScale: 2);
    expect(find.text('Профайл засах'), findsOneWidget);
    final name = find.byType(EditableText).first;
    await tester.ensureVisible(name);
    await tester.pumpAndSettle();
    await tester.showKeyboard(name);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(find.text('Профайл засах'), findsNothing);
    expect(find.byType(GlassBack), findsOneWidget);
    expect(
        tester.getRect(name).top,
        greaterThan(
            tester.getRect(find.byKey(const ValueKey('form'))).top));
    expect(tester.getRect(name).bottom, lessThan(340));
    expect(tester.takeException(), isNull);
  });

  for (final preset in NightOwlAvatars.all) {
    testWidgets(
        'explicit ${preset.id} choice previews and persists without uploading',
        (tester) async {
      await render(tester);
      await select(tester, preset);
      expect(preview(tester).imageUrl, preset.value);
      await save(tester);
      await tester.pumpAndSettle();
      expect(writes.single['avatar_url'], preset.value);
      expect(writes.single['id'], me);
      expect(uploads, isEmpty);
      expect(metadataWrites, 0,
          reason:
              'Editing an already completed profile needs no auth mutation.');
      expect(find.text('Profile destination'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
      'new empty profile persists the default owl with no inferred demographic fields',
      (tester) async {
    profile = null;
    setupComplete = false;
    await signIn();
    await render(tester, edit: false);
    expect(preview(tester).imageUrl, NightOwlAvatars.defaultPreset.value);
    final username = find.byType(TextFormField).at(1);
    await tester.ensureVisible(username);
    await tester.enterText(username, 'new_user');
    await save(tester);
    await settleSave(tester);
    expect(writes.single['avatar_url'], NightOwlAvatars.defaultPreset.value);
    expect(writes.single.keys, isNot(contains('gender')));
    expect(writes.single.keys, isNot(contains('age')));
    expect(metadataWrites, 1);
    expect(
        Supabase
            .instance.client.auth.currentUser?.userMetadata?['setup_complete'],
        isTrue);
    expect(find.text('Хадгалахад алдаа гарлаа. Сүлжээгээ шалгана уу.'),
        findsNothing);
    expect(
        find.text('Нэвтэрсэн бүртгэл өөрчлөгдлөө. Профайлаа дахин нээгээрэй.'),
        findsNothing);
    expect(find.text('Feed destination'), findsOneWidget);
  });
  testWidgets('existing photo and cancelled photo picker remain unchanged',
      (tester) async {
    const url = 'https://media.test/existing.jpg';
    profile!['avatar_url'] = url;
    await render(tester, picker: () async => null);
    expect(preview(tester).imageUrl, url);
    await choosePhoto(tester);
    expect(preview(tester).imageUrl, url);
    await save(tester);
    await tester.pumpAndSettle();
    expect(writes.single.containsKey('avatar_url'), isFalse);
    expect(uploads, isEmpty);
  });
  testWidgets('preset remains selected when photo picker is cancelled',
      (tester) async {
    await render(tester, picker: () async => null);
    final preset = NightOwlAvatars.all.last;
    await select(tester, preset);
    await choosePhoto(tester);
    expect(preview(tester).imageUrl, preset.value);
    await save(tester);
    await tester.pumpAndSettle();
    expect(writes.single['avatar_url'], preset.value);
  });
  testWidgets('own photo uploads as JPEG and its URL replaces the selected owl',
      (tester) async {
    await render(tester, picker: () async => photo());
    await choosePhoto(tester);
    expect(find.byKey(const ValueKey('setup-upload-preview')), findsOneWidget);
    await save(tester);
    await flushUpload(tester);
    await tester.pumpAndSettle();
    expect(uploads, hasLength(1));
    expect(uploads.single.headers['content-type'],
        startsWith('multipart/form-data'));
    final multipart = uploads.single.bodyBytes;
    expect(latin1.decode(multipart).toLowerCase(),
        contains('content-type: image/jpeg'));
    final jpegStart = List.generate(multipart.length - 1, (i) => i)
        .firstWhere((i) => multipart[i] == 0xff && multipart[i + 1] == 0xd8);
    expect(image.decodeJpg(multipart.sublist(jpegStart)), isNotNull);
    expect(
        writes.single['avatar_url'],
        startsWith(
            'https://example.test/storage/v1/object/public/avatars/$me/avatar_'));
    expect(Uri.parse(writes.single['avatar_url'] as String).hasQuery, isFalse);
    expect(uploads.single.headers['x-upsert'], 'false');
    expect(find.text('Profile destination'), findsOneWidget);
  });
  testWidgets(
      'failed save keeps choice and a second press cannot duplicate an in-flight save',
      (tester) async {
    final pending = Completer<http.Response>();
    http.Request? held;
    saveReply = (request) {
      held = request;
      return pending.future;
    };
    await render(tester);
    final preset = NightOwlAvatars.all[1];
    await select(tester, preset);
    final target = find.byKey(const ValueKey('setup-save'));
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    final submit = tester.widget<GradientButton>(target).onPressed!;
    submit();
    submit();
    await tester.pump();
    expect(writes, hasLength(1));
    pending.complete(
        response(held!, {'message': 'write failed', 'code': 'XX000'}, 400));
    await tester.pumpAndSettle();
    expect(preview(tester).imageUrl, preset.value);
    expect(find.text('Хадгалахад алдаа гарлаа. Дахин оролдоно уу.'),
        findsOneWidget);
    saveReply = null;
    await save(tester);
    await tester.pumpAndSettle();
    expect(writes, hasLength(2));
    expect(writes.last['avatar_url'], preset.value);
  });
  testWidgets(
      'account switch during upload cannot save old profile to a new account',
      (tester) async {
    final pending = Completer<http.Response>();
    http.Request? held;
    uploadReply = (request) {
      held = request;
      return pending.future;
    };
    await render(tester, picker: () async => photo());
    await choosePhoto(tester);
    await save(tester);
    await flushUpload(tester);
    expect(held, isNotNull);
    await signIn('another-user');
    await tester.pump();
    pending.complete(response(held!, {'Key': held!.url.path}));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(metadataWrites, 0);
    expect(
        find.text('Нэвтэрсэн бүртгэл өөрчлөгдлөө. Профайлаа дахин нээгээрэй.'),
        findsOneWidget);
  });
  testWidgets('late profile save cannot update the new account auth metadata',
      (tester) async {
    final pending = Completer<http.Response>();
    http.Request? held;
    saveReply = (request) {
      held = request;
      return pending.future;
    };
    await render(tester);
    await save(tester);
    expect(writes.single['id'], me);
    await signIn('another-user');
    await tester.pump();
    pending.complete(response(held!, {}));
    await tester.pumpAndSettle();
    expect(metadataWrites, 0);
    expect(find.text('Profile destination'), findsNothing);
  });
  testWidgets('profile read failure disables save until a successful retry',
      (tester) async {
    rejectLoad = true;
    await render(tester);
    expect(
        tester
            .widget<GradientButton>(find.byKey(const ValueKey('setup-save')))
            .onPressed,
        isNull);
    rejectLoad = false;
    await tester.tap(find.text('Дахин оролдох'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<GradientButton>(find.byKey(const ValueKey('setup-save')))
            .onPressed,
        isNotNull);
  });

  for (final completedBefore in [true, false]) {
    for (final dark in [true, false]) {
      testWidgets(
          '${completedBefore ? 'legacy completed profile' : 'fresh OAuth profile'} requires explicit consent at 320px in ${dark ? 'night' : 'day'}',
          (tester) async {
        setupComplete = completedBefore;
        communityAccepted = false;
        if (!completedBefore) profile = null;
        await signIn();
        final pending = Completer<http.Response>();
        http.Request? held;
        metadataReply = (request) {
          held = request;
          return pending.future;
        };
        await render(tester,
            edit: false, width: 320, textScale: 1.5, dark: dark);
        if (!completedBefore) {
          final username = find.byType(TextFormField).at(1);
          await tester.ensureVisible(username);
          await tester.enterText(username, 'new_owl');
        }
        final checkbox =
            find.byKey(const ValueKey('setup-community-agreement'));
        expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse);
        expect(
            CommunityRules.isAccepted(
                Supabase.instance.client.auth.currentUser?.userMetadata),
            isFalse);
        await save(tester);
        await tester.pumpAndSettle();
        expect(writes, isEmpty);
        expect(uploads, isEmpty);
        expect(metadataWrites, 0);
        expect(
            find.text(
                '18 нас хүрсэн бөгөөд хамтын орчны дүрмийг зөвшөөрч байгаагаа баталгаажуулна уу.'),
            findsOneWidget);
        expect(find.text('Feed destination'), findsNothing);
        expect(tester.takeException(), isNull);

        await agree(tester);
        expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
        final before = DateTime.now().toUtc();
        await save(tester);
        if (completedBefore) {
          // Consent-only state records just the agreement: a legacy profile
          // is neither re-validated nor re-written.
          expect(writes, isEmpty);
        } else {
          expect(writes.single['id'], me);
        }
        expect(metadataWrites, 1);
        expect(metadataRequests, hasLength(1));
        expect(held, isNotNull);
        expect(find.text('Feed destination'), findsNothing,
            reason: 'Consent must finish persisting before navigation.');
        final data = (jsonDecode(held!.body) as Map)['data'] as Map;
        expect(data['setup_complete'], isTrue);
        expect(data['adult_confirmed'], isTrue);
        expect(data['community_rules_version'], CommunityRules.version);
        final acceptedAt =
            DateTime.parse(data['community_rules_accepted_at'] as String);
        expect(acceptedAt.isUtc, isTrue);
        expect(acceptedAt.isBefore(before), isFalse);
        expect(acceptedAt.isAfter(DateTime.now().toUtc()), isFalse);
        expect(held!.method, 'PUT');
        expect(held!.url.toString(), 'https://example.test/auth/v1/user');
        expect(held!.headers['content-type'], 'application/json');
        expect(held!.headers['authorization'], startsWith('Bearer fixture.'));
        pending.complete(metadataResponse(held!));
        await settleSave(tester);
        expect(
            CommunityRules.isAccepted(
                Supabase.instance.client.auth.currentUser?.userMetadata),
            isTrue);
        expect(
            Supabase.instance.client.auth.currentUser
                ?.userMetadata?['setup_complete'],
            isTrue);
        expect(find.text('Хадгалахад алдаа гарлаа. Сүлжээгээ шалгана уу.'),
            findsNothing);
        expect(
            find.text(
                'Нэвтэрсэн бүртгэл өөрчлөгдлөө. Профайлаа дахин нээгээрэй.'),
            findsNothing);
        expect(find.text('Feed destination'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
      'late consent response cannot replace the next account or navigate',
      (tester) async {
    setupComplete = false;
    communityAccepted = false;
    await signIn();
    final pending = Completer<http.Response>();
    http.Request? held;
    metadataReply = (request) {
      held = request;
      return pending.future;
    };
    await render(tester, edit: false);
    await agree(tester);
    await save(tester);
    expect(metadataWrites, 1);
    expect(writes.single['id'], me);
    await signIn('another-user');
    await tester.pump();
    pending.complete(metadataResponse(held!));
    await tester.pumpAndSettle();
    final current = Supabase.instance.client.auth.currentUser!;
    expect(current.id, 'another-user');
    expect(current.userMetadata?['setup_complete'], isFalse);
    expect(CommunityRules.isAccepted(current.userMetadata), isFalse);
    expect(find.text('Feed destination'), findsNothing);
    expect(
        find.text('Нэвтэрсэн бүртгэл өөрчлөгдлөө. Профайлаа дахин нээгээрэй.'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'late consent-only response cannot replace the next account or navigate',
      (tester) async {
    // Existing user who only needs to accept the rules (consent-only state).
    setupComplete = true;
    communityAccepted = false;
    await signIn();
    final pending = Completer<http.Response>();
    http.Request? held;
    metadataReply = (request) {
      held = request;
      return pending.future;
    };
    await render(tester, edit: false);
    expect(find.text('Дүрэм шинэчлэгдлээ'), findsOneWidget);
    await agree(tester);
    await save(tester);
    expect(metadataWrites, 1);
    expect(writes, isEmpty);
    await signIn('another-user');
    await tester.pump();
    pending.complete(metadataResponse(held!));
    await tester.pumpAndSettle();
    final current = Supabase.instance.client.auth.currentUser!;
    expect(current.id, 'another-user');
    expect(CommunityRules.isAccepted(current.userMetadata), isFalse);
    expect(find.text('Feed destination'), findsNothing);
    expect(
        find.text('Нэвтэрсэн бүртгэл өөрчлөгдлөө. Профайлаа дахин нээгээрэй.'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [true, false]) {
    testWidgets(
        'avatar choices fit 320px with large text in ${dark ? 'night' : 'day'} theme',
        (tester) async {
      await render(tester, width: 320, textScale: 1.5, dark: dark);
      await select(tester, NightOwlAvatars.all.last);
      expect(tester.takeException(), isNull);
      expect(preview(tester).imageUrl, NightOwlAvatars.all.last.value);
    });
  }
}
