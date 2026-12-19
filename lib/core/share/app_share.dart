/// Sharing a link to other apps: Messenger, Facebook, Instagram, Telegram,
/// Viber, WhatsApp, the phone's own share sheet, or the clipboard.
///
/// Android sends the text straight to the chosen app through the
/// `night_owl/share` channel in MainActivity.kt (share_plus can only open the
/// system chooser). The web and iOS builds use each app's share link where
/// one exists. Instagram has no link-sharing URL, so outside Android it goes
/// through the phone's share sheet.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../utils/web_share.dart';

/// What a share sends: an absolute link and a short title.
@immutable
class ShareContent {
  const ShareContent({required this.url, required this.title});

  final String url;
  final String title;

  /// Text for chat apps: the title, then the link on its own line.
  String get text => '$title\n$url';
}

/// Apps the share sheet can send to directly, in display order.
enum ShareApp { messenger, facebook, instagram, telegram, viber, whatsapp }

extension ShareAppInfo on ShareApp {
  String get label => switch (this) {
        ShareApp.messenger => 'Messenger',
        ShareApp.facebook => 'Facebook',
        ShareApp.instagram => 'Instagram',
        ShareApp.telegram => 'Telegram',
        ShareApp.viber => 'Viber',
        ShareApp.whatsapp => 'WhatsApp',
      };

  /// Android packages that can take the text, preferred first. They are
  /// listed in AndroidManifest.xml <queries> too.
  List<String> get androidPackages => switch (this) {
        ShareApp.messenger => const ['com.facebook.orca'],
        ShareApp.facebook => const ['com.facebook.katana', 'com.facebook.lite'],
        ShareApp.instagram => const [
            'com.instagram.android',
            'com.instagram.lite'
          ],
        ShareApp.telegram => const [
            'org.telegram.messenger',
            'org.telegram.messenger.web',
            'org.thunderdog.challegram'
          ],
        ShareApp.viber => const ['com.viber.voip'],
        ShareApp.whatsapp => const ['com.whatsapp', 'com.whatsapp.w4b'],
      };

  /// Opens in any browser, so it works without the app (Android falls back
  /// to it when the app is not installed).
  bool get hasHttpsLink => switch (this) {
        ShareApp.facebook || ShareApp.telegram || ShareApp.whatsapp => true,
        _ => false,
      };
}

String _q(String value) => Uri.encodeComponent(value);

/// The app's share link for [content], or null when the app has none
/// (Instagram). Every value is percent-encoded (spaces as %20, which every
/// app reads; some show '+' literally), so the `#/post/<id>` part of the
/// link survives.
Uri? shareLinkFor(ShareApp app, ShareContent content) => switch (app) {
      ShareApp.facebook => Uri.parse(
          'https://www.facebook.com/sharer/sharer.php?u=${_q(content.url)}'),
      ShareApp.telegram => Uri.parse('https://t.me/share/url'
          '?url=${_q(content.url)}&text=${_q(content.title)}'),
      ShareApp.whatsapp =>
        Uri.parse('https://wa.me/?text=${_q(content.text)}'),
      ShareApp.messenger =>
        Uri.parse('fb-messenger://share?link=${_q(content.url)}'),
      ShareApp.viber => Uri.parse('viber://forward?text=${_q(content.text)}'),
      ShareApp.instagram => null,
    };

/// In-app browsers (Facebook, Instagram, Line, WeChat), Android WebViews and
/// Firefox may replace the page with an error when an app link such as
/// fb-messenger:// has no app, which would unload Night Owl.
final _riskyBrowser = RegExp(
    r'; wv\)|FBAN|FBAV|FB_IAB|Instagram|Line/|MicroMessenger|Firefox|FxiOS');

/// One app button in the share sheet.
@immutable
class ShareOption {
  const ShareOption(this.app, {this.package, this.icon});

  final ShareApp app;

  /// Android: the installed package the text goes to. Null: the app's link.
  final String? package;

  /// Android: the app's own launcher icon (PNG).
  final Uint8List? icon;
}

/// Opens [uri]; false when nothing could open it.
typedef ShareUrlLauncher = Future<bool> Function(Uri uri, {String? window});

Future<bool> _launch(Uri uri, {String? window}) => launchUrl(uri,
    mode: kIsWeb ? LaunchMode.platformDefault : LaunchMode.externalApplication,
    webOnlyWindowName: window);

Future<void> _systemShare(ShareContent content, Rect? origin) =>
    Share.share(content.text,
        subject: content.title, sharePositionOrigin: origin);

/// Where on the screen the phone's share sheet comes from: the box of
/// [context], the button that was tapped, cut to the screen. An iPad hangs
/// the sheet there. Since iOS 26 an iPhone too refuses to open it without a
/// place that is on the screen and not empty, and the link was copied
/// instead, as if "Бусад" meant "copy". Read it before the sheet that holds
/// the button closes.
Rect shareOriginOf(BuildContext context) {
  final screen = Offset.zero & MediaQuery.sizeOf(context);
  final box = context.findRenderObject();
  if (box is RenderBox && box.attached && box.hasSize) {
    final seen = (box.localToGlobal(Offset.zero) & box.size).intersect(screen);
    if (seen.width >= 1 && seen.height >= 1) return seen;
  }
  return Rect.fromCenter(center: screen.center, width: 1, height: 1);
}

Future<void> _setClipboard(String text) =>
    Clipboard.setData(ClipboardData(text: text));

/// Finds the share targets and sends to them. Override [appShareProvider]
/// in tests.
class AppShare {
  AppShare({
    MethodChannel? channel,
    ShareUrlLauncher? launch,
    Future<void> Function(ShareContent content, Rect? origin)? systemShare,
    Future<void> Function(String)? setClipboard,
    bool? web,
    TargetPlatform? platform,
    bool Function()? webShareAvailable,
    String Function()? userAgent,
  })  : _channel = channel ?? const MethodChannel('night_owl/share'),
        _launchUrl = launch ?? _launch,
        _systemShareFn = systemShare ?? _systemShare,
        _setClipboardFn = setClipboard ?? _setClipboard,
        _web = web ?? kIsWeb,
        _platform = platform,
        _webShareAvailable = webShareAvailable ?? webShareSupported,
        _userAgent = userAgent ?? webUserAgent;

  final MethodChannel _channel;
  final ShareUrlLauncher _launchUrl;
  final Future<void> Function(ShareContent content, Rect? origin) _systemShareFn;
  final Future<void> Function(String) _setClipboardFn;
  final bool _web;
  final TargetPlatform? _platform;
  final bool Function() _webShareAvailable;
  final String Function() _userAgent;
  Future<List<ShareOption>>? _options;

  TargetPlatform get _os => _platform ?? defaultTargetPlatform;
  bool get _android => !_web && _os == TargetPlatform.android;
  bool get _mobileWeb =>
      _web && (_os == TargetPlatform.android || _os == TargetPlatform.iOS);

  /// App links (fb-messenger://, viber://) open in place only in a regular
  /// phone browser; elsewhere those apps go through the share sheet.
  bool get _appLinksSafe => _mobileWeb && !_riskyBrowser.hasMatch(_userAgent());

  /// "Бусад": the phone's or browser's own share sheet. Browsers without
  /// the Web Share API would turn it into a mailto: link, so it is hidden.
  bool get systemShareAvailable => !_web || _webShareAvailable();

  /// App buttons for the sheet, in [ShareApp] order. Installed apps rarely
  /// change, so the answer is kept for the session. [iconSize] is the icon
  /// width in physical pixels.
  Future<List<ShareOption>> options({int iconSize = 168}) {
    final cached = _options;
    if (cached != null) return cached;
    final loading = _loadOptions(iconSize);
    _options = loading;
    // A failure is not cached: the next sheet asks again.
    loading.then((_) {}, onError: (Object _) => _options = null);
    return loading;
  }

  Future<List<ShareOption>> _loadOptions(int iconSize) async {
    if (_android) {
      try {
        final found = await _channel.invokeMapMethod<String, Object?>(
            'installed', {
          'packages': [for (final app in ShareApp.values) ...app.androidPackages],
          'iconSize': iconSize,
        }).timeout(const Duration(seconds: 4));
        if (found != null) {
          return [
            for (final app in ShareApp.values)
              if (_installed(app, found) case final package?)
                ShareOption(app,
                    package: package, icon: _bytes(found[package]))
              else if (app.hasHttpsLink)
                ShareOption(app),
          ];
        }
      } on PlatformException {
        // Fall through to the link targets.
      } on MissingPluginException {
        // Fall through to the link targets.
      } on TimeoutException {
        // The phone did not answer: the link targets still work.
      }
      return [
        for (final app in ShareApp.values)
          if (app.hasHttpsLink) ShareOption(app)
      ];
    }
    final systemSheet = systemShareAvailable;
    return [
      for (final app in ShareApp.values)
        if (app.hasHttpsLink ||
            // Messenger and Viber: their app link in a phone browser, or the
            // phone's share sheet where app links are unsafe.
            (_mobileWeb &&
                app != ShareApp.instagram &&
                (_appLinksSafe || systemSheet)) ||
            // Instagram goes through the phone's share sheet.
            (app == ShareApp.instagram && systemSheet && (_mobileWeb || !_web)))
          ShareOption(app),
    ];
  }

  static String? _installed(ShareApp app, Map<String, Object?> found) {
    for (final package in app.androidPackages) {
      if (found.containsKey(package)) return package;
    }
    return null;
  }

  static Uint8List? _bytes(Object? value) => switch (value) {
        Uint8List bytes => bytes,
        List<int> list => Uint8List.fromList(list),
        _ => null,
      };

  /// True when the app cannot report whether it opened (a phone app link
  /// from the browser), so the link should be copied as well.
  bool copiesToo(ShareOption option) =>
      _web && !option.app.hasHttpsLink && option.app != ShareApp.instagram;

  /// Starts sharing [content] to [option] at once, with no await before the
  /// launch, so a browser keeps the tap that allows opening a window.
  /// Completes with false when the app could not be opened. [origin] is for
  /// an app that goes through the phone's share sheet: see [shareOriginOf].
  Future<bool> send(ShareOption option, ShareContent content,
      {Rect? origin}) {
    final package = option.package;
    if (package != null && _android) {
      return _channel.invokeMethod<bool>('send', {
        'package': package,
        // Facebook keeps only the link; the title would be lost text.
        'text': option.app == ShareApp.facebook ? content.url : content.text,
        'subject': content.title,
      }).then((sent) => sent ?? false, onError: (Object _) => false);
    }
    if (option.app == ShareApp.instagram ||
        (_web && !option.app.hasHttpsLink && !_appLinksSafe)) {
      return _systemShareFn(content, origin)
          .then((_) => true, onError: (Object _) => false);
    }
    final uri = shareLinkFor(option.app, content);
    if (uri == null) return Future.value(false);
    try {
      return _launchUrl(uri,
              window: uri.scheme == 'https' ? '_blank' : '_self')
          .then((opened) => opened, onError: (Object _) => false);
    } catch (_) {
      return Future.value(false);
    }
  }

  /// Opens the phone's or browser's share sheet, at [origin] on the screen
  /// (see [shareOriginOf]).
  Future<bool> system(ShareContent content, {Rect? origin}) {
    try {
      return _systemShareFn(content, origin)
          .then((_) => true, onError: (Object _) => false);
    } catch (_) {
      return Future.value(false);
    }
  }

  /// Copies [link]; false when the clipboard refused it.
  Future<bool> copy(String link) async {
    try {
      await _setClipboardFn(link);
      return true;
    } catch (_) {
      return false;
    }
  }
}

final appShareProvider = Provider<AppShare>((ref) => AppShare());
