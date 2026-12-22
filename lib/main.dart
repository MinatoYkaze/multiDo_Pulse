import 'dart:async';
import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'core/network/api_endpoints.dart';
import 'core/router/app_router.dart';
import 'core/storage/offline_cache.dart';
import 'core/sync/sync_service.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: Colors.transparent,
  ));

  await Hive.initFlutter();
  final box = await Hive.openBox(OfflineCache.boxName);
  final offlineCache = OfflineCache(box);

  final prefs = await SharedPreferences.getInstance();
  runApp(ProviderScope(
    overrides: [
      sharedPrefsProvider.overrideWithValue(prefs),
      offlineCacheProvider.overrideWithValue(offlineCache),
    ],
    child: const ObsidianApp(),
  ));
}

class ObsidianApp extends ConsumerStatefulWidget {
  const ObsidianApp({super.key});

  @override
  ConsumerState<ObsidianApp> createState() => _ObsidianAppState();
}

class _ObsidianAppState extends ConsumerState<ObsidianApp>
    with WidgetsBindingObserver {
  StreamSubscription<Uri>? _linkSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!kIsWeb) {
      _initDeepLinks();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final sync = ref.read(syncServiceProvider);
    switch (state) {
      case AppLifecycleState.resumed:
        unawaited(sync.onAppResumed());
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        sync.onAppPaused();
    }
  }

  Future<void> _initDeepLinks() async {
    final appLinks = AppLinks();
    try {
      final initial = await appLinks.getInitialLink();
      if (initial != null && mounted) {
        _handleDeepLink(initial);
      }
    } catch (_) {}
    _linkSub = appLinks.uriLinkStream.listen((uri) {
      if (!mounted) return;
      _handleDeepLink(uri);
    });
  }

  void _handleDeepLink(Uri uri) {
    // Google OAuth callbacks (multido://auth/callback) are owned exclusively
    // by flutter_web_auth_2.CallbackActivity; only route non-auth deep links.
    if (uri.scheme == Api.nativeCallbackScheme &&
        uri.host == 'groups' &&
        uri.path.startsWith('/invitations')) {
      ref.read(routerProvider).go(Routes.invitations);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _linkSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Keep the centralized sync service alive for the app's lifetime.
    ref.watch(syncServiceProvider);
    final variant = ref.watch(prefsProvider.select((s) => s.variant));
    final isDark = ref.watch(prefsProvider.select((s) => s.isDarkMode));
    return MaterialApp.router(
      title: 'Pulse',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.build(variant, isDark: isDark),
      themeAnimationDuration: const Duration(milliseconds: 300),
      routerConfig: ref.watch(routerProvider),
    );
  }
}
