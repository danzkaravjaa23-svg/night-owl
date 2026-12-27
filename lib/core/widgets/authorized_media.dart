import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cached_network_image/cached_network_image.dart' as cached;
import '../../features/auth/providers/auth_provider.dart';
import '../../features/discovery/services/discovery_service.dart';
import '../services/media_access.dart';
import '../l10n/tr.dart';

/// Signed addresses that are still good, shared by every picture on screen.
/// Without this a picture scrolled back into view, or a tab opened again,
/// asked the server anew and stayed blank meanwhile although the picture
/// itself was already on the phone.
///
/// An address is never used longer than the widget that asked for it would
/// have used it, and all are forgotten when the account or whom it blocks
/// changes.
class _SignedAddresses {
  static const _most = 500;
  final _known = <String, ({String source, DateTime expiresAt})>{};

  ({String source, DateTime expiresAt})? find(String url, DateTime goodUntil) {
    final known = _known[url];
    if (known == null || known.expiresAt.isAfter(goodUntil)) return known;
    _known.remove(url);
    return null;
  }

  void keep(String url, String source, DateTime expiresAt) {
    _known.remove(url);
    _known[url] = (source: source, expiresAt: expiresAt);
    if (_known.length > _most) _known.remove(_known.keys.first);
  }
}

final _signedAddressesProvider = Provider<_SignedAddresses>((ref) {
  ref.watch(sessionUserIdProvider);
  ref.watch(socialVersionProvider);
  ref.watch(authorizedMediaSignerProvider);
  return _SignedAddresses();
});

class AuthorizedMedia extends ConsumerStatefulWidget {
  final String url;
  final Widget Function(String) builder;
  final Widget Function()? placeholder, error;
  const AuthorizedMedia(
      {super.key,
      required this.url,
      required this.builder,
      this.placeholder,
      this.error});
  @override
  ConsumerState<AuthorizedMedia> createState() => _AuthorizedMediaState();
}

class _AuthorizedMediaState extends ConsumerState<AuthorizedMedia>
    with WidgetsBindingObserver {
  static const _lifetime = Duration(minutes: 5);
  static const _refreshEarly = Duration(seconds: 30);
  static const _requestDeadline = Duration(seconds: 12);
  Timer? _refreshTimer, _deadlineTimer;
  String? _identity, _owner, _source;
  int? _social;
  int _request = 0;
  int? _pending;
  DateTime? _expiresAt, _nextAttempt;
  Object? _error;
  bool _foreground = true, _onstage = true, _retryAvailable = true;
  Future<String> Function(String)? _signer;
  DateTime get _now => ref.read(authorizedMediaClockProvider)();
  bool get _active => _foreground && _onstage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final onstage = TickerMode.valuesOf(context).enabled;
    if (_onstage == onstage) return;
    _onstage = onstage;
    if (_active) {
      _resume();
    } else {
      _suspend();
    }
  }

  @override
  void didUpdateWidget(covariant AuthorizedMedia oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url == widget.url &&
        _expiresAt != null &&
        !_expiresAt!.isAfter(_now) &&
        (_nextAttempt == null || !_nextAttempt!.isAfter(_now))) {
      _resume();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_active) {
      _nextAttempt = null;
      _retryAvailable = true;
      _resume();
    } else {
      _suspend();
    }
  }

  void _suspend() {
    _refreshTimer?.cancel();
    _deadlineTimer?.cancel();
    _refreshTimer = _deadlineTimer = null;
    _pending = null;
    _request++;
  }

  void _resume() {
    if (!_active || _identity == null || _signer == null) return;
    if (_source == null ||
        _error != null ||
        _expiresAt == null ||
        !_expiresAt!.isAfter(_now)) {
      _sign();
    } else {
      _scheduleRefresh();
    }
  }

  bool _current(int request, String identity) =>
      mounted &&
      _pending == request &&
      _identity == identity &&
      ref.read(sessionUserIdProvider) == _owner &&
      ref.read(socialVersionProvider) == _social;

  void _scheduleRefresh() {
    _refreshTimer?.cancel();
    if (!_active || _expiresAt == null) return;
    final delay = _expiresAt!.subtract(_refreshEarly).difference(_now);
    _refreshTimer = Timer(delay.isNegative ? Duration.zero : delay, _sign);
  }

  void _sign({bool notify = true}) {
    if (!_active || _pending != null || _identity == null || _signer == null) {
      return;
    }
    _refreshTimer?.cancel();
    final request = ++_request;
    final identity = _identity!;
    final issuedAt = _now;
    _pending = request;
    if (_source == null) _error = null;
    if (notify && mounted) setState(() {});
    void failed(Object error) {
      if (!_current(request, identity)) return;
      _deadlineTimer?.cancel();
      _pending = null;
      _error = error;
      _nextAttempt = _now.add(const Duration(seconds: 30));
      // Keep already loaded media during a transient renewal failure. A single
      // bounded retry avoids turning an offline grid into a polling loop.
      if (_active && _retryAvailable) {
        _retryAvailable = false;
        _refreshTimer = Timer(const Duration(seconds: 30), _sign);
      }
      setState(() {});
    }

    _deadlineTimer = Timer(_requestDeadline,
        () => failed(TimeoutException('Media signing timed out')));
    Future<String>.sync(() => _signer!(widget.url)).then((source) {
      if (!_current(request, identity)) return;
      _deadlineTimer?.cancel();
      _pending = null;
      _source = source;
      _error = null;
      _nextAttempt = null;
      _retryAvailable = true;
      _expiresAt = issuedAt.add(_lifetime);
      ref.read(_signedAddressesProvider).keep(widget.url, source, _expiresAt!);
      _scheduleRefresh();
      setState(() {});
    }, onError: (Object error, StackTrace _) => failed(error));
  }

  @override
  Widget build(BuildContext context) {
    if (protectedStorageObject(widget.url) == null) {
      if (_identity != null) {
        _suspend();
        _identity = null;
        _source = null;
      }
      return widget.builder(widget.url);
    }
    final account = ref.watch(sessionUserIdProvider);
    final accessVersion = ref.watch(socialVersionProvider);
    final signer = ref.watch(authorizedMediaSignerProvider);
    final identity = '$account:$accessVersion:${widget.url}';
    if (_identity != identity || _signer != signer) {
      _suspend();
      _identity = identity;
      _owner = account;
      _social = accessVersion;
      _signer = signer;
      _source = null;
      _error = null;
      _expiresAt = _nextAttempt = null;
      _retryAvailable = true;
      final known = ref
          .read(_signedAddressesProvider)
          .find(widget.url, _now.add(_refreshEarly));
      if (known == null) {
        _sign(notify: false);
      } else {
        _source = known.source;
        _expiresAt = known.expiresAt;
        _scheduleRefresh();
      }
    }
    if (_source != null) return widget.builder(_source!);
    if (_error != null) {
      return widget.error?.call() ??
          IconButton(
              tooltip: tr('Медиа дахин ачаалах'),
              onPressed: () {
                _retryAvailable = true;
                _sign();
              },
              icon: const Icon(Icons.refresh));
    }
    return widget.placeholder?.call() ?? const SizedBox.shrink();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _suspend();
    super.dispose();
  }
}

class AuthorizedImage extends StatelessWidget {
  final String imageUrl;
  final double? width, height;
  final BoxFit? fit;
  final int? memCacheWidth;
  final Duration fadeInDuration;
  final Widget Function(BuildContext, String)? placeholder;
  final Widget Function(BuildContext, String, Object)? errorWidget;

  /// Reports the decoded image's pixel size once it is known (feed layout).
  final ValueChanged<Size>? onSize;
  const AuthorizedImage(
      {super.key,
      required this.imageUrl,
      this.width,
      this.height,
      this.fit,
      this.memCacheWidth,
      this.fadeInDuration = const Duration(milliseconds: 150),
      this.placeholder,
      this.errorWidget,
      this.onSize});
  @override
  Widget build(BuildContext context) {
    // Signed URLs change every few minutes; keying the disk cache on the
    // storage object keeps one download per picture instead of one per URL.
    final object = protectedStorageObject(imageUrl);
    final cacheKey = object == null ? null : '${object.bucket}/${object.path}';
    Widget image(String url) => cached.CachedNetworkImage(
        imageUrl: url,
        cacheKey: cacheKey,
        width: width,
        height: height,
        fit: fit,
        memCacheWidth: memCacheWidth,
        fadeInDuration: fadeInDuration,
        // Its own choice is a whole second: every picture looked washed out
        // until the grey over it had gone.
        fadeOutDuration: fadeInDuration,
        placeholder: placeholder,
        errorWidget: errorWidget,
        imageBuilder: onSize == null
            ? null
            : (_, provider) => SizeReportingImage(
                provider: provider,
                width: width,
                height: height,
                fit: fit,
                onSize: onSize!));
    if (object == null) return image(imageUrl);
    return AuthorizedMedia(
        url: imageUrl,
        placeholder: () =>
            placeholder?.call(context, imageUrl) ??
            SizedBox(width: width, height: height),
        error: () =>
            errorWidget?.call(
                context, imageUrl, StateError(tr('Медиа үзэх боломжгүй'))) ??
            const Icon(Icons.lock_outline),
        builder: image);
  }
}

/// Width over height of the photos and videos seen, by address: one shown
/// again, in the feed or on its own page, has its height at once.
final photoShapes = <String, double>{};

/// Keeps the shape of [url]; whether it is news.
bool learnShape(String url, Size size) {
  final shape = size.width / size.height;
  if (photoShapes[url] == shape) return false;
  photoShapes[url] = shape;
  return true;
}

/// Draws [provider] and reports its decoded size once per provider.
@visibleForTesting
class SizeReportingImage extends StatefulWidget {
  final ImageProvider provider;
  final double? width, height;
  final BoxFit? fit;
  final ValueChanged<Size> onSize;
  const SizeReportingImage(
      {super.key,
      required this.provider,
      required this.onSize,
      this.width,
      this.height,
      this.fit});
  @override
  State<SizeReportingImage> createState() => _SizeReportingImageState();
}

class _SizeReportingImageState extends State<SizeReportingImage> {
  ImageStream? _stream;
  ImageStreamListener? _listener;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant SizeReportingImage old) {
    super.didUpdateWidget(old);
    if (old.provider != widget.provider) _resolve();
  }

  void _resolve() {
    final stream =
        widget.provider.resolve(createLocalImageConfiguration(context));
    if (_stream?.key == stream.key) return;
    _stop();
    _listener = ImageStreamListener((info, atOnce) {
      final size =
          Size(info.image.width.toDouble(), info.image.height.toDouble());
      info.dispose();
      void tell() {
        if (mounted && size.width > 0 && size.height > 0) widget.onSize(size);
      }

      // A picture already in memory answers in the middle of the build, when
      // nobody may rebuild yet.
      atOnce
          ? WidgetsBinding.instance.addPostFrameCallback((_) => tell())
          : tell();
    });
    _stream = stream..addListener(_listener!);
  }

  void _stop() {
    if (_listener != null) _stream?.removeListener(_listener!);
    _stream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Image(
      image: widget.provider,
      width: widget.width,
      height: widget.height,
      fit: widget.fit);
}
