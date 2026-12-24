import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Exception thrown when a [ServerConfig] fails validation.
class ServerConfigValidationException implements Exception {
  const ServerConfigValidationException(this.message);

  final String message;

  @override
  String toString() => 'ServerConfigValidationException: $message';
}

/// Configuration pointing the Flutter client to a Supabase instance.
///
/// Self-Hosting-First design:
/// - By default [bundledDefault] returns `null`, so users connect to their own
///   self-hosted or cloud Supabase instance during first launch.
/// - If a distribution build explicitly supplies `NOUVELLA_SUPABASE_URL`
///   and `NOUVELLA_SUPABASE_ANON_KEY` (or the legacy `WIDGETSKETCH_*`
///   equivalents) via `--dart-define`, [bundledDefault] returns that
///   pre-configured instance (still overridable in Settings).
class ServerConfig {
  const ServerConfig({
    required this.serverUrl,
    required this.anonKey,
    this.isCustom = true,
  });

  static const String _nouvellaServerUrl = String.fromEnvironment(
    'NOUVELLA_SUPABASE_URL',
    defaultValue: '',
  );

  static const String _legacyServerUrl = String.fromEnvironment(
    'WIDGETSKETCH_SUPABASE_URL',
    defaultValue: '',
  );

  static const String _nouvellaAnonKey = String.fromEnvironment(
    'NOUVELLA_SUPABASE_ANON_KEY',
    defaultValue: '',
  );

  static const String _legacyAnonKey = String.fromEnvironment(
    'WIDGETSKETCH_SUPABASE_ANON_KEY',
    defaultValue: '',
  );

  static String get _bundledServerUrl =>
      _nouvellaServerUrl.isNotEmpty ? _nouvellaServerUrl : _legacyServerUrl;

  static String get _bundledAnonKey =>
      _nouvellaAnonKey.isNotEmpty ? _nouvellaAnonKey : _legacyAnonKey;

  /// Optional build-time default server configuration. Returns `null` for
  /// pure self-hosting (BYOS) builds.
  static ServerConfig? bundledDefault() {
    if (_bundledServerUrl.trim().isEmpty || _bundledAnonKey.trim().isEmpty) {
      return null;
    }
    final error = validate(
      serverUrl: _bundledServerUrl,
      anonKey: _bundledAnonKey,
    );
    if (error != null) {
      return null;
    }
    return ServerConfig(
      serverUrl: _bundledServerUrl.trim().replaceAll(RegExp(r'/+$'), ''),
      anonKey: _bundledAnonKey.trim(),
      isCustom: false,
    );
  }

  final String serverUrl;
  final String anonKey;
  final bool isCustom;

  /// Normalized base URL without trailing slash.
  String get normalizedUrl =>
      serverUrl.trim().replaceAll(RegExp(r'/+$'), '');

  /// Validates the URL and publishable/anon key.
  ///
  /// Enforces HTTPS for remote hosts, while allowing `http://localhost`,
  /// `http://127.0.0.1`, and `http://10.0.2.2` (Android emulator) for local
  /// self-hosting development.
  static String? validate({
    required String serverUrl,
    required String anonKey,
  }) {
    final trimmedUrl = serverUrl.trim();
    final trimmedKey = anonKey.trim();

    if (trimmedUrl.isEmpty) {
      return 'Server URL darf nicht leer sein.';
    }

    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return 'Ungültige Server URL. Beispiel: https://dein-projekt.supabase.co';
    }

    final isLocalHost = uri.host == 'localhost' ||
        uri.host == '127.0.0.1' ||
        uri.host == '10.0.2.2' ||
        uri.host == '::1';

    if (uri.scheme != 'https' && !(uri.scheme == 'http' && isLocalHost)) {
      return 'Für Remote-Instanzen ist HTTPS erforderlich (HTTP nur für localhost/127.0.0.1/10.0.2.2).';
    }

    if (uri.userInfo.isNotEmpty) {
      return 'Server URL darf keine eingebetteten Zugangsdaten enthalten.';
    }

    if (uri.host == 'supabase.com' || uri.path.contains('/dashboard/project/')) {
      return 'Das ist die Supabase-Dashboard-URL. Bitte verwende die Project API URL (z. B. https://<project-ref>.supabase.co).';
    }

    if (trimmedKey.isEmpty) {
      return 'Supabase Publishable / Anon Key darf nicht leer sein.';
    }

    if (trimmedKey.length < 16) {
      return 'Supabase Key ist zu kurz (mindestens 16 Zeichen).';
    }

    if (trimmedKey.contains(RegExp(r'\s'))) {
      return 'Supabase Key darf keine Leerzeichen enthalten.';
    }

    return null;
  }

  /// Creates a validated user-provided [ServerConfig] or throws
  /// [ServerConfigValidationException].
  factory ServerConfig.custom({
    required String serverUrl,
    required String anonKey,
  }) {
    final error = validate(serverUrl: serverUrl, anonKey: anonKey);
    if (error != null) {
      throw ServerConfigValidationException(error);
    }
    return ServerConfig(
      serverUrl: serverUrl.trim().replaceAll(RegExp(r'/+$'), ''),
      anonKey: anonKey.trim(),
      isCustom: true,
    );
  }

  /// Exports a shareable `nouvella://connect?url=...&key=...` link so family
  /// members or a second device can connect without typing URL and key manually.
  String toConnectionUri() {
    return Uri(
      scheme: 'nouvella',
      host: 'connect',
      queryParameters: <String, String>{
        'url': normalizedUrl,
        'key': anonKey.trim(),
      },
    ).toString();
  }

  /// Parses a `nouvella://connect?url=...&key=...` link into a validated
  /// [ServerConfig] or throws [ServerConfigValidationException].
  factory ServerConfig.fromConnectionUri(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme != 'nouvella' || uri.host != 'connect') {
      throw const ServerConfigValidationException(
        'Ungültiger Verbindungslink (erwartet: nouvella://connect?url=...&key=...).',
      );
    }
    final url = uri.queryParameters['url'] ?? '';
    final key = uri.queryParameters['key'] ?? '';
    return ServerConfig.custom(serverUrl: url, anonKey: key);
  }

  Map<String, dynamic> toJson() => {
        'serverUrl': normalizedUrl,
        'anonKey': anonKey.trim(),
        'isCustom': isCustom,
      };

  factory ServerConfig.fromJson(Map<String, dynamic> json) {
    final url = json['serverUrl'] as String? ?? '';
    final key = json['anonKey'] as String? ?? '';
    final isCustom = json['isCustom'] as bool? ?? true;

    final error = validate(serverUrl: url, anonKey: key);
    if (error != null) {
      throw ServerConfigValidationException(error);
    }

    return ServerConfig(
      serverUrl: url.trim().replaceAll(RegExp(r'/+$'), ''),
      anonKey: key.trim(),
      isCustom: isCustom,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ServerConfig &&
          normalizedUrl == other.normalizedUrl &&
          anonKey.trim() == other.anonKey.trim() &&
          isCustom == other.isCustom;

  @override
  int get hashCode => Object.hash(normalizedUrl, anonKey.trim(), isCustom);
}

/// Persistence abstraction for [ServerConfig].
abstract class ServerConfigStore {
  Future<ServerConfig?> load();
  Future<void> save(ServerConfig config);
  Future<ServerConfig?> clear();
}

/// Persists [ServerConfig] in [SharedPreferences].
class SharedPrefsServerConfigStore implements ServerConfigStore {
  SharedPrefsServerConfigStore({
    this._prefs,
    ServerConfig? Function()? bundledDefaultProvider,
  }) : _bundledDefaultProvider =
            bundledDefaultProvider ?? ServerConfig.bundledDefault;

  static const String _storageKey = 'widgetsketch_server_config_v1';

  SharedPreferences? _prefs;
  final ServerConfig? Function() _bundledDefaultProvider;

  Future<SharedPreferences> _instance() async =>
      _prefs ??= await SharedPreferences.getInstance();

  @override
  Future<ServerConfig?> load() async {
    final prefs = await _instance();
    final raw = prefs.getString(_storageKey);
    if (raw == null || raw.isEmpty) {
      return _bundledDefaultProvider();
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return ServerConfig.fromJson(decoded);
    } catch (_) {
      return _bundledDefaultProvider();
    }
  }

  @override
  Future<void> save(ServerConfig config) async {
    final error = ServerConfig.validate(
      serverUrl: config.serverUrl,
      anonKey: config.anonKey,
    );
    if (error != null) {
      throw ServerConfigValidationException(error);
    }
    final prefs = await _instance();
    await prefs.setString(_storageKey, jsonEncode(config.toJson()));
  }

  @override
  Future<ServerConfig?> clear() async {
    final prefs = await _instance();
    await prefs.remove(_storageKey);
    return _bundledDefaultProvider();
  }
}

/// In-memory [ServerConfigStore] for unit tests and ephemeral sessions.
class InMemoryServerConfigStore implements ServerConfigStore {
  InMemoryServerConfigStore({
    ServerConfig? initialConfig,
    ServerConfig? Function()? bundledDefaultProvider,
  })  : _current = initialConfig,
        _bundledDefaultProvider =
            bundledDefaultProvider ?? ServerConfig.bundledDefault;

  ServerConfig? _current;
  final ServerConfig? Function() _bundledDefaultProvider;

  @override
  Future<ServerConfig?> load() async => _current ?? _bundledDefaultProvider();

  @override
  Future<void> save(ServerConfig config) async {
    final error = ServerConfig.validate(
      serverUrl: config.serverUrl,
      anonKey: config.anonKey,
    );
    if (error != null) {
      throw ServerConfigValidationException(error);
    }
    _current = config;
  }

  @override
  Future<ServerConfig?> clear() async {
    _current = null;
    return _bundledDefaultProvider();
  }
}
