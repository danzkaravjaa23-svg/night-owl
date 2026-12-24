import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../services/auth_provider_settings.dart';
import '../services/last_sign_in.dart';
import 'auth_ui.dart' show AppleSignInButton, OrDivider;
import '../../../core/l10n/tr.dart';

/// Allows auth routes and their sign-in actions to share the same settings
/// source. Outside a supplied scope the app-wide public-settings cache is used.
class AuthProviderSettingsScope extends InheritedWidget {
  final AuthProviderSettings settings;
  const AuthProviderSettingsScope(
      {super.key, required this.settings, required super.child});

  static AuthProviderSettings of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<AuthProviderSettingsScope>()
          ?.settings ??
      AuthProviderSettings.shared;

  @override
  bool updateShouldNotify(AuthProviderSettingsScope oldWidget) =>
      settings != oldWidget.settings;
}

class AuthProviderOptions extends StatefulWidget {
  final Widget googleButton, appleButton;
  final bool showDivider, enabled;
  const AuthProviderOptions(
      {super.key,
      required this.googleButton,
      required this.appleButton,
      this.showDivider = false,
      this.enabled = true});

  @override
  State<AuthProviderOptions> createState() => _AuthProviderOptionsState();
}

class _AuthProviderOptionsState extends State<AuthProviderOptions> {
  AuthProviderSettings? _settings;
  late Future<AuthProviderAvailability> _availability;
  String? _last;

  @override
  void initState() {
    super.initState();
    LastSignIn.read().then((method) {
      if (mounted && method != null) setState(() => _last = method);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final settings = AuthProviderSettingsScope.of(context);
    if (!identical(settings, _settings)) {
      _settings = settings;
      _availability = settings.fetch();
    }
  }

  void _retry() {
    if (!widget.enabled) return;
    final next = _settings!.fetch(refresh: true);
    setState(() {
      _availability = next;
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<AuthProviderAvailability>(
      future: _availability,
      builder: (context, snapshot) {
        // Do not retain a previously enabled button while retrying a new check.
        if (snapshot.connectionState != ConnectionState.done) {
          // Parents may pass a loose width (e.g. a start-aligned Column), so
          // take the full width or the centred text hugs the left edge.
          return Padding(
              padding: const EdgeInsets.only(top: 12),
              // As high as the buttons that come: nothing may move under a
              // finger when they are there.
              child: ConstrainedBox(
                  constraints: BoxConstraints(
                      minWidth: double.infinity,
                      minHeight: AppleSignInButton.isAvailable ? 116 : 52),
                  child: Center(
                      child: Semantics(
                          liveRegion: true,
                          child: Text(
                              tr('Нэвтрэх нэмэлт аргуудыг шалгаж байна…'),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: Theme.of(context).brightness ==
                                          Brightness.dark
                                      ? AppColors.textSecondaryDark
                                      : AppColors.textSecondaryLight))))));
        }
        if (snapshot.hasError || !snapshot.hasData) {
          return Padding(
              padding: const EdgeInsets.only(top: 12),
              child: SizedBox(
                  width: double.infinity,
                  child: Column(children: [
                    Semantics(
                        liveRegion: true,
                        child: Text(
                            tr('Apple, Google нэвтрэлтийг шалгаж чадсангүй.'),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: Theme.of(context).brightness ==
                                        Brightness.dark
                                    ? AppColors.textSecondaryDark
                                    : AppColors.textSecondaryLight))),
                    TextButton.icon(
                        key: const ValueKey('auth-providers-retry'),
                        onPressed: widget.enabled ? _retry : null,
                        style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48)),
                        icon: const Icon(Icons.refresh),
                        label: Text(tr('Дахин шалгах'))),
                  ])));
        }
        final providers = snapshot.requireData;
        // Apple only where its button is allowed (native iOS; elsewhere once
        // AppleSignInButton.oauthOffIosEnabled is on), and only when the
        // server enables it.
        final apple = providers.apple && AppleSignInButton.isAvailable;
        if (!providers.google && !apple) return const SizedBox.shrink();
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: widget.showDivider ? 20 : 12),
              if (widget.showDivider) ...[
                const OrDivider(),
                const SizedBox(height: 20),
              ],
              if (providers.google)
                _LastUsed(shown: _last == 'google', child: widget.googleButton),
              // Apple's button carries its own 12 of space above it.
              if (apple)
                _LastUsed(
                    shown: _last == 'apple', top: 4, child: widget.appleButton),
            ]);
      });
}

/// A small mark on the upper edge of the button this phone last signed in with.
class _LastUsed extends StatelessWidget {
  final bool shown;
  final double top;
  final Widget child;
  const _LastUsed({required this.shown, this.top = -8, required this.child});

  @override
  Widget build(BuildContext context) => MergeSemantics(
          child: Stack(
              fit: StackFit.passthrough,
              clipBehavior: Clip.none,
              children: [
            child,
            if (shown)
              Positioned(
                  top: top,
                  right: 18,
                  child: IgnorePointer(
                      child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 3),
                          decoration: BoxDecoration(
                              color: AppColors.accentStart,
                              borderRadius:
                                  BorderRadius.circular(AppRadii.pill)),
                          child: Text(tr('Сүүлд ашигласан'),
                              textScaler: MediaQuery.textScalerOf(context)
                                  .clamp(maxScaleFactor: 1.2),
                              style: AppTextStyles.labelSm
                                  .copyWith(color: Colors.white))))),
          ]));
}
