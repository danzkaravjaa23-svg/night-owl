import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/share/app_share.dart';
import 'package:night_owl_ub/core/share/share_sheet.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';

const _content = ShareContent(
    url: 'https://nightowl-ub.netlify.app/#/post/abc-1',
    title: '@anuka-ийн пост · Night Owl');

/// A 1x1 transparent PNG, as the Android channel returns app icons.
final _png = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

/// Records every call AppShare makes to the outside world.
class _Calls {
  final launched = <Uri>[];
  final windows = <String?>[];
  final channel = <MethodCall>[];
  final system = <ShareContent>[];
  final origins = <Rect?>[];
  final copied = <String>[];
  bool systemFails = false;
  bool launchResult = true;
  bool sendResult = true;
  bool clipboardFails = false;
  Map<String, Object?> installed = const {};
}

const _channel = MethodChannel('night_owl/share/test');

AppShare _share(_Calls calls,
    {bool web = false,
    TargetPlatform platform = TargetPlatform.android,
    bool webShare = true,
    String userAgent = 'Mozilla/5.0 (Linux; Android 16) Chrome/141 Mobile'}) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (call) async {
    calls.channel.add(call);
    return switch (call.method) {
      'installed' => calls.installed,
      'send' => calls.sendResult,
      _ => null,
    };
  });
  return AppShare(
    channel: _channel,
    web: web,
    platform: platform,
    webShareAvailable: () => webShare,
    userAgent: () => userAgent,
    launch: (uri, {String? window}) async {
      calls.launched.add(uri);
      calls.windows.add(window);
      return calls.launchResult;
    },
    systemShare: (content, origin) async {
      calls.system.add(content);
      calls.origins.add(origin);
      if (calls.systemFails) throw PlatformException(code: 'error');
    },
    setClipboard: (text) async {
      if (calls.clipboardFails) throw PlatformException(code: 'copy_fail');
      calls.copied.add(text);
    },
  );
}

void main() {
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  group('share links', () {
    test('keep the #/post/<id> part of the link percent-encoded', () {
      final telegram = shareLinkFor(ShareApp.telegram, _content)!;
      expect(telegram.toString(),
          startsWith('https://t.me/share/url?url=https%3A%2F%2Fnightowl-ub'));
      expect(telegram.toString(), contains('%23%2Fpost%2Fabc-1'));
      expect(telegram.queryParameters['url'], _content.url);
      expect(telegram.queryParameters['text'], _content.title);

      final facebook = shareLinkFor(ShareApp.facebook, _content)!;
      expect(facebook.host, 'www.facebook.com');
      expect(facebook.path, '/sharer/sharer.php');
      expect(facebook.queryParameters, {'u': _content.url});

      final whatsapp = shareLinkFor(ShareApp.whatsapp, _content)!;
      expect(whatsapp.host, 'wa.me');
      expect(whatsapp.queryParameters['text'], _content.text);

      final messenger = shareLinkFor(ShareApp.messenger, _content)!;
      expect(messenger.scheme, 'fb-messenger');
      expect(messenger.host, 'share');
      expect(messenger.queryParameters['link'], _content.url);

      final viber = shareLinkFor(ShareApp.viber, _content)!;
      expect(viber.toString(), startsWith('viber://forward?text='));
      expect(viber.queryParameters['text'], _content.text);

      expect(shareLinkFor(ShareApp.instagram, _content), isNull);
    });

    test('spaces travel as %20, never as "+"', () {
      for (final app in [ShareApp.telegram, ShareApp.whatsapp, ShareApp.viber]) {
        final link = shareLinkFor(app, _content).toString();
        expect(link, isNot(contains('+')), reason: app.name);
        expect(link, contains('%20'), reason: app.name);
      }
    });
  });

  group('AppShare on Android', () {
    test('shows installed apps with their icons, others only with a web link',
        () async {
      final calls = _Calls()
        ..installed = {
          'com.facebook.orca': _png,
          'com.instagram.android': _png,
          'org.telegram.messenger.web': null,
        };
      final options = await _share(calls).options();
      expect(options.map((o) => o.app), [
        ShareApp.messenger,
        ShareApp.facebook,
        ShareApp.instagram,
        ShareApp.telegram,
        ShareApp.whatsapp,
      ]);
      expect(options[0].package, 'com.facebook.orca');
      expect(options[0].icon, isNotNull);
      expect(options[1].package, isNull, reason: 'Facebook is not installed');
      expect(options[3].package, 'org.telegram.messenger.web');
      final query = calls.channel.single;
      expect(query.method, 'installed');
      expect((query.arguments as Map)['packages'],
          containsAll(['com.facebook.orca', 'com.whatsapp.w4b']));
    });

    test('falls back to the link apps when the channel is missing', () async {
      final calls = _Calls();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
      final share = AppShare(
          channel: _channel, web: false, platform: TargetPlatform.android);
      final options = await share.options();
      expect(options.map((o) => o.app),
          [ShareApp.facebook, ShareApp.telegram, ShareApp.whatsapp]);
      expect(calls.channel, isEmpty);
    });

    test('sends the text to the chosen app; Facebook gets only the link',
        () async {
      final calls = _Calls();
      final share = _share(calls);
      expect(
          await share.send(
              const ShareOption(ShareApp.messenger,
                  package: 'com.facebook.orca'),
              _content),
          isTrue);
      expect(calls.channel.last.method, 'send');
      expect(calls.channel.last.arguments, {
        'package': 'com.facebook.orca',
        'text': _content.text,
        'subject': _content.title,
      });
      await share.send(
          const ShareOption(ShareApp.facebook, package: 'com.facebook.katana'),
          _content);
      expect((calls.channel.last.arguments as Map)['text'], _content.url);
      expect(share.copiesToo(const ShareOption(ShareApp.messenger)), isFalse);
    });

    test('an app that is not installed opens its web link', () async {
      final calls = _Calls();
      final share = _share(calls);
      expect(await share.send(const ShareOption(ShareApp.telegram), _content),
          isTrue);
      expect(calls.launched.single.host, 't.me');
      expect(calls.windows.single, '_blank');
    });
  });

  group('AppShare on the web', () {
    test('desktop browsers get only the apps with a web link', () async {
      final share = _share(_Calls(),
          web: true, platform: TargetPlatform.windows, webShare: false);
      expect((await share.options()).map((o) => o.app),
          [ShareApp.facebook, ShareApp.telegram, ShareApp.whatsapp]);
      expect(share.systemShareAvailable, isFalse);
    });

    test('phone browsers also get the app links and Instagram', () async {
      final share = _share(_Calls(), web: true);
      expect((await share.options()).map((o) => o.app), ShareApp.values);
      expect(share.systemShareAvailable, isTrue);
      final noWebShare = _share(_Calls(), web: true, webShare: false);
      expect((await noWebShare.options()).map((o) => o.app),
          isNot(contains(ShareApp.instagram)));
    });

    test('Messenger opens in place and copies the link too', () async {
      final calls = _Calls();
      final share = _share(calls, web: true);
      const messenger = ShareOption(ShareApp.messenger);
      expect(share.copiesToo(messenger), isTrue);
      await share.send(messenger, _content);
      expect(calls.launched.single.scheme, 'fb-messenger');
      expect(calls.windows.single, '_self');
      expect(share.copiesToo(const ShareOption(ShareApp.telegram)), isFalse);
    });

    test('in-app browsers send Messenger through the share sheet', () async {
      const instagramBrowser = 'Mozilla/5.0 (Linux; Android 16; wv) '
          'Chrome/141 Mobile Instagram 400.0';
      final calls = _Calls();
      final share = _share(calls, web: true, userAgent: instagramBrowser);
      expect((await share.options()).map((o) => o.app),
          contains(ShareApp.messenger));
      await share.send(const ShareOption(ShareApp.messenger), _content);
      expect(calls.launched, isEmpty, reason: 'no fb-messenger:// navigation');
      expect(calls.system.single, same(_content));
      // Without a share sheet there, Messenger and Viber are not offered.
      final bare = _share(_Calls(),
          web: true, userAgent: instagramBrowser, webShare: false);
      final apps = (await bare.options()).map((o) => o.app);
      expect(apps, isNot(contains(ShareApp.messenger)));
      expect(apps, isNot(contains(ShareApp.viber)));
    });

    test('Instagram goes through the phone share sheet', () async {
      final calls = _Calls();
      await _share(calls, web: true)
          .send(const ShareOption(ShareApp.instagram), _content);
      expect(calls.system.single, same(_content));
      expect(calls.launched, isEmpty);
    });
  });

  group('share sheet', () {
    Future<_Calls> open(WidgetTester tester,
        {bool dark = true,
        double width = 390,
        double height = 800,
        double scale = 1,
        TargetPlatform platform = TargetPlatform.android}) async {
      AppColors.isDarkMode = dark;
      addTearDown(() => AppColors.isDarkMode = true);
      tester.view.physicalSize = Size(width, height);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final calls = _Calls()
        ..installed = {'com.facebook.orca': _png, 'com.instagram.android': _png};
      await tester.pumpWidget(ProviderScope(
        overrides: [
          appShareProvider.overrideWithValue(_share(calls, platform: platform))
        ],
        child: MaterialApp(
          theme: dark ? AppTheme.dark : AppTheme.light,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => showShareSheet(context, _content),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return calls;
    }

    testWidgets('lists the apps, copy link and the phone share sheet',
        (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      expect(find.text('Хуваалцах'), findsOneWidget);
      expect(find.text(_content.title), findsOneWidget);
      for (final label in [
        'Messenger',
        'Facebook',
        'Instagram',
        'Telegram',
        'WhatsApp',
        'Холбоос хуулах',
        'Бусад',
      ]) {
        expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
      }
      expect(find.text('Viber'), findsNothing, reason: 'not installed');
      final target = tester.getSize(find.byKey(const ValueKey('share-copy')));
      expect(target.width, greaterThanOrEqualTo(44));
      expect(target.height, greaterThanOrEqualTo(44));
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });

    testWidgets('copy link closes the sheet, then says it was copied',
        (tester) async {
      final calls = await open(tester);
      await tester.tap(find.byKey(const ValueKey('share-copy')));
      await tester.pumpAndSettle();
      expect(calls.copied, [_content.url]);
      expect(find.text('Хуваалцах'), findsNothing);
      expect(find.text(shareCopiedText), findsOneWidget);
    });

    testWidgets('a failed copy shows the link to copy by hand',
        (tester) async {
      final calls = await open(tester);
      calls.clipboardFails = true;
      await tester.tap(find.byKey(const ValueKey('share-copy')));
      await tester.pumpAndSettle();
      expect(find.text(shareCopyFailedText(_content.url)), findsOneWidget);
    });

    testWidgets('an app sends directly and closes without a message',
        (tester) async {
      final calls = await open(tester);
      await tester.tap(find.byKey(const ValueKey('share-messenger')));
      await tester.pumpAndSettle();
      expect(calls.channel.last.method, 'send');
      expect((calls.channel.last.arguments as Map)['package'],
          'com.facebook.orca');
      expect(find.text('Хуваалцах'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(calls.copied, isEmpty);
    });

    testWidgets('when the app cannot open, the link is copied instead',
        (tester) async {
      final calls = await open(tester);
      calls.launchResult = false;
      await tester.tap(find.byKey(const ValueKey('share-telegram')));
      await tester.pumpAndSettle();
      expect(calls.launched.single.host, 't.me');
      expect(calls.copied, [_content.url]);
      expect(find.text(shareCopiedText), findsOneWidget);
    });

    testWidgets('"Бусад" opens the phone share sheet, from its own button',
        (tester) async {
      final calls = await open(tester);
      final button =
          tester.getRect(find.byKey(const ValueKey('share-system')));
      await tester.tap(find.byKey(const ValueKey('share-system')));
      await tester.pumpAndSettle();
      expect(calls.system.single, same(_content));
      // An iPhone on iOS 26 opens nothing without a place on the screen: it
      // answered with an error, and the link was copied instead.
      expect(calls.origins.single, button);
      expect(button.isEmpty, isFalse);
      expect(find.byType(SnackBar), findsNothing);
      expect(calls.copied, isEmpty);
    });

    testWidgets('Instagram on an iPhone opens the phone share sheet too',
        (tester) async {
      final calls = await open(tester, platform: TargetPlatform.iOS);
      final button =
          tester.getRect(find.byKey(const ValueKey('share-instagram')));
      await tester.tap(find.byKey(const ValueKey('share-instagram')));
      await tester.pumpAndSettle();
      expect(calls.system.single, same(_content));
      expect(calls.origins.single, button);
      expect(find.byType(SnackBar), findsNothing);
      expect(calls.copied, isEmpty);
    });

    testWidgets('an iPhone shows the link as a QR code', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      const files = MethodChannel('night_owl/files');
      final asked = <Object?>[];
      final messenger = tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(files, (call) async {
          asked.add((call.method, (call.arguments as Map)['text']));
          return _png;
        });
      await open(tester, platform: TargetPlatform.iOS);
      await tester.tap(find.byKey(const ValueKey('share-qr')));
      await tester.pumpAndSettle();
      expect(asked, [('qr', _content.url)]);
      expect(find.byKey(const ValueKey('qr-picture')), findsOneWidget);
      expect(find.text('Хуваалцах'), findsNothing);
      messenger.setMockMethodCallHandler(files, null);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('only a phone share sheet that did not open copies the link',
        (tester) async {
      final calls = await open(tester);
      calls.systemFails = true;
      await tester.tap(find.byKey(const ValueKey('share-system')));
      await tester.pumpAndSettle();
      expect(calls.copied, [_content.url]);
      expect(find.text(shareCopiedText), findsOneWidget);
    });

    for (final dark in [true, false]) {
      testWidgets(
          'fits 320 px with 1.5x text (${dark ? 'Night' : 'Day'})',
          (tester) async {
        await open(tester, dark: dark, width: 320, scale: 1.5);
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('share-copy')), findsOneWidget);
      });
    }

    testWidgets('on a low screen with the largest text it scrolls',
        (tester) async {
      final calls = await open(tester, width: 360, height: 440, scale: 2);
      expect(tester.takeException(), isNull);
      final last = find.byKey(const ValueKey('share-system'));
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(calls.system.single, same(_content));
    });
  });

  group('where the phone share sheet comes from', () {
    const screen = Rect.fromLTWH(0, 0, 400, 800);

    Future<BuildContext> boxAt(WidgetTester tester, Rect at) async {
      tester.view.physicalSize = screen.size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late BuildContext box;
      await tester.pumpWidget(MaterialApp(
          home: Stack(children: [
        Positioned.fromRect(
            rect: at,
            child: Builder(builder: (context) {
              box = context;
              return const SizedBox.expand();
            })),
      ])));
      return box;
    }

    testWidgets('a button on the screen gives its own box', (tester) async {
      const at = Rect.fromLTWH(40, 600, 76, 90);
      expect(shareOriginOf(await boxAt(tester, at)), at);
    });

    testWidgets('a button half off the screen gives the half that is on it',
        (tester) async {
      final box = await boxAt(tester, const Rect.fromLTWH(350, 100, 100, 60));
      expect(shareOriginOf(box), const Rect.fromLTWH(350, 100, 50, 60));
    });

    testWidgets('a button off the screen gives the middle of the screen',
        (tester) async {
      final box = await boxAt(tester, const Rect.fromLTWH(500, 100, 100, 60));
      final origin = shareOriginOf(box);
      expect(origin.isEmpty, isFalse);
      expect(origin.center, screen.center);
      expect(screen.intersect(origin), origin, reason: 'inside the screen');
    });

    test('the phone is told the place with the text', () async {
      const plugin = MethodChannel('dev.fluttercommunity.plus/share');
      final sent = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(plugin, (call) async {
        sent.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(plugin, null));
      // No stand-in for the share sheet here: the plugin's own call.
      final share = AppShare(web: false, platform: TargetPlatform.iOS);
      expect(
          await share.system(_content,
              origin: const Rect.fromLTWH(158, 640, 76, 90)),
          isTrue);
      expect(sent.single.method, 'share');
      final sentWith = sent.single.arguments as Map;
      expect(sentWith['text'], _content.text);
      expect(sentWith['originX'], 158);
      expect(sentWith['originY'], 640);
      expect(sentWith['originWidth'], 76);
      expect(sentWith['originHeight'], 90);
    });
  });
}
