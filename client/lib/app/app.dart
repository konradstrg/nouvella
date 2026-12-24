import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/features/canvas/canvas_screen.dart';
import 'package:nouvella/features/circles/circles_screen.dart';
import 'package:nouvella/features/settings/server_settings_screen.dart';
import 'package:nouvella/features/settings/server_setup_screen.dart';
import 'package:nouvella/features/widgets_sync/sync_inbox_screen.dart';

class NouvellaApp extends StatefulWidget {
  const NouvellaApp({super.key, this.controller});

  final AppController? controller;

  @override
  State<NouvellaApp> createState() => _NouvellaAppState();
}

class _NouvellaAppState extends State<NouvellaApp>
    with WidgetsBindingObserver {
  late final AppController _controller;
  late final bool _ownsController;
  int _currentIndex = 0;

  bool _lastInitialized = false;
  bool _lastHasWorkspace = false;
  bool _lastOfflinePreview = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? AppController();
    _syncShellSnapshot();
    _controller.addListener(_onControllerChanged);
    if (!_controller.isInitialized) {
      _controller.initialize();
    }
  }

  void _syncShellSnapshot() {
    _lastInitialized = _controller.isInitialized;
    _lastHasWorkspace = _controller.hasActiveWorkspace;
    _lastOfflinePreview = _controller.isOfflinePreview;
  }

  /// Rebuilds the top-level shell ONLY when root routing/workspace state
  /// changes; individual tab screens listen locally via [ListenableBuilder].
  void _onControllerChanged() {
    if (!mounted) return;
    final changed = _controller.isInitialized != _lastInitialized ||
        _controller.hasActiveWorkspace != _lastHasWorkspace ||
        _controller.isOfflinePreview != _lastOfflinePreview;
    if (changed) {
      setState(_syncShellSnapshot);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _controller.isInitialized &&
        _controller.hasActiveWorkspace) {
      unawaited(_controller.syncAllCircles());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.removeListener(_onControllerChanged);
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  static const String _displayFontFamily = 'DMSerifDisplay';

  static ThemeData _buildTheme(Brightness brightness) {
    final base = ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFFD97706),
        brightness: brightness,
      ),
      useMaterial3: true,
    );

    TextStyle? withDisplayFont(TextStyle? style) => style?.copyWith(
          fontFamily: _displayFontFamily,
          fontWeight: FontWeight.w400,
        );

    final textTheme = base.textTheme;
    return base.copyWith(
      textTheme: textTheme.copyWith(
        displayLarge: withDisplayFont(textTheme.displayLarge),
        displayMedium: withDisplayFont(textTheme.displayMedium),
        displaySmall: withDisplayFont(textTheme.displaySmall),
        headlineLarge: withDisplayFont(textTheme.headlineLarge),
        headlineMedium: withDisplayFont(textTheme.headlineMedium),
        headlineSmall: withDisplayFont(textTheme.headlineSmall),
        titleLarge: withDisplayFont(textTheme.titleLarge),
        titleMedium: withDisplayFont(
          textTheme.titleMedium?.copyWith(fontSize: 18),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Nouvella',
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      home: !_controller.isInitialized
          ? const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            )
          : !_controller.hasActiveWorkspace
              ? ServerSetupScreen(controller: _controller)
              : Scaffold(
                  appBar: AppBar(
                    title: const Text('Nouvella'),
                    actions: [
                      if (_controller.isOfflinePreview)
                        const Padding(
                          padding: EdgeInsets.only(right: 12),
                          child: Chip(label: Text('Offline-Vorschau')),
                        ),
                    ],
                  ),
                  body: IndexedStack(
                    index: _currentIndex,
                    children: [
                      CanvasScreen(controller: _controller),
                      CirclesScreen(controller: _controller),
                      SyncInboxScreen(controller: _controller),
                      ServerSettingsScreen(controller: _controller),
                    ],
                  ),
                  bottomNavigationBar: NavigationBar(
                    selectedIndex: _currentIndex,
                    onDestinationSelected: (index) =>
                        setState(() => _currentIndex = index),
                    destinations: const [
                      NavigationDestination(
                        icon: Icon(Icons.brush_outlined),
                        selectedIcon: Icon(Icons.brush),
                        label: 'Zeichnen',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.groups_outlined),
                        selectedIcon: Icon(Icons.groups),
                        label: 'Kreise',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.widgets_outlined),
                        selectedIcon: Icon(Icons.widgets),
                        label: 'Widget',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.settings_outlined),
                        selectedIcon: Icon(Icons.settings),
                        label: 'Einstellungen',
                      ),
                    ],
                  ),
                ),
    );
  }
}
