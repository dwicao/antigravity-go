import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'state/performance_state.dart';
import 'state/settings_state.dart';
import 'theme/app_theme.dart';
import 'ui/shell/home_shell.dart';

class _NoTransitionsBuilder extends PageTransitionsBuilder {
  const _NoTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      child;
}

class AntigravityGoApp extends ConsumerStatefulWidget {
  const AntigravityGoApp({super.key});

  @override
  ConsumerState<AntigravityGoApp> createState() => _AntigravityGoAppState();
}

class _AntigravityGoAppState extends ConsumerState<AntigravityGoApp> {
  // Cache built themes: build() previously constructed BOTH light
  // and dark ThemeData on every root rebuild though only one is used.
  Object? _themeCacheKey;
  ThemeData? _lightTheme;
  ThemeData? _darkTheme;

  @override
  Widget build(BuildContext context) {
    final ref = this.ref;
    final themeSettings = ref.watch(
      settingsProvider.select(
        (s) => (
          localeCode: s.localeCode,
          themeMode: s.themeMode,
          accent: s.accent,
          followWallpaperColor: s.followWallpaperColor,
          dynamicAccentArgb: s.dynamicAccentArgb,
        ),
      ),
    );
    final reduceMotion =
        ref.watch(performanceProvider.select((p) => p.reduceMotion));
    final dynamicSeed = themeSettings.followWallpaperColor &&
            themeSettings.dynamicAccentArgb != null
        ? Color(themeSettings.dynamicAccentArgb!)
        : null;
    final transitionsTheme = reduceMotion
        ? const PageTransitionsTheme(
            builders: {
              TargetPlatform.android: _NoTransitionsBuilder(),
              TargetPlatform.linux: _NoTransitionsBuilder(),
            },
          )
        : null;

    ThemeData applyMotion(ThemeData base) => transitionsTheme == null
        ? base
        : base.copyWith(pageTransitionsTheme: transitionsTheme);

    final themeCacheKey = (
      themeSettings.accent,
      dynamicSeed,
      transitionsTheme != null,
    );
    if (_themeCacheKey != themeCacheKey) {
      _themeCacheKey = themeCacheKey;
      _lightTheme = applyMotion(AgyTheme.build(
        brightness: Brightness.light,
        accent: themeSettings.accent,
        customSeed: dynamicSeed,
      ));
      _darkTheme = applyMotion(AgyTheme.build(
        brightness: Brightness.dark,
        accent: themeSettings.accent,
        customSeed: dynamicSeed,
      ));
    }

    return MaterialApp(
      title: 'Antigravity Go',
      debugShowCheckedModeBanner: false,
      locale: Locale(themeSettings.localeCode),
      themeMode: themeSettings.themeMode,
      theme: _lightTheme,
      darkTheme: _darkTheme,
      supportedLocales: const [
        Locale('en'),
        Locale('id'),
        Locale('zh'),
        Locale('es'),
      ],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: const HomeShell(),
    );
  }
}
