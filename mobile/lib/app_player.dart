import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'app_identity.dart';
import 'app_theme.dart';
import 'screens/home_page.dart';
import 'services/appearance.dart';
import 'services/app_settings.dart';
import 'services/app_route_observer.dart';
import 'services/generic_site_api.dart';
import 'services/huangguo_api.dart';
import 'services/langmei_api.dart';
import 'services/layout_settings.dart';
import 'services/mitao_api.dart';
import 'services/phub_api.dart';
import 'services/player_chrome.dart';
import 'services/translator.dart';
import 'services/watch_history.dart';
import 'services/xvideos_api.dart';

/// Video player shell (home list + site feeds + search).
class PlayerApp extends StatelessWidget {
  const PlayerApp({
    super.key,
    required this.settings,
    required this.layout,
    required this.history,
  });

  final AppSettings settings;
  final LayoutSettings layout;
  final WatchHistory history;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppSettings>.value(value: settings),
        ChangeNotifierProvider<LayoutSettings>.value(value: layout),
        ChangeNotifierProvider<WatchHistory>.value(value: history),
        ChangeNotifierProvider(create: (_) => PlayerChrome()),
        Provider(create: (_) => PhubApi()),
        Provider(create: (_) => XvideosApi()),
        Provider(create: (_) => MitaoApi()),
        Provider(create: (_) => HuangGuoApi(settings: settings)),
        Provider(create: (_) => LangmeiApi()),
        Provider(create: (_) => GenericSiteApi()),
        Provider(create: (_) => Translator()),
      ],
      child: Selector<AppSettings, AppTone>(
        selector: (_, value) => value.appearance.tone,
        builder: (context, tone, _) => MaterialApp(
          title: appDisplayName,
          scrollBehavior: const MaterialScrollBehavior().copyWith(
            dragDevices: {
              ...const MaterialScrollBehavior().dragDevices,
              PointerDeviceKind.mouse,
            },
          ),
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light,
          darkTheme: tone == AppTone.orange ? AppTheme.orange : AppTheme.blue,
          themeMode: switch (tone) {
            AppTone.system => ThemeMode.system,
            AppTone.light => ThemeMode.light,
            AppTone.blue || AppTone.orange => ThemeMode.dark,
          },
          themeAnimationDuration: const Duration(milliseconds: 200),
          home: const HomePage(),
          navigatorObservers: [appRouteObserver],
        ),
      ),
    );
  }
}
