import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Exception thrown when a [ServerConfig] fails validation.
class ServerConfigValidationException implements Exception {
  const ServerConfigValidationException(this.message);

  final String message;

  @override
  String toString() => 'ServerConfigValidationException: $message';
}

/// Configuration pointing the Flutter client to either the default public
/// community instance or a user-provided self-hosted Supabase instance.
class ServerConfig {
  const ServerConfig({
    required this.serverUrl,
    required this.anonKey,
    this.isCustom = false,
  });

  /// Default public instance placeholder. Replace with your production community
  /// relay URL and publishable anon key before releasing official builds.
  static const String defaultServerUrl = String.fromEnvironment(
    'WIDGETSKETCH_SUPABASE_URL',
    defaultValue: 'https://relay.widgetsketch.example',
  );

  static const String defaultAnonKey = String.fromEnvironment(
    'WIDGETSKETCH_SUPABASE_ANON_KEY',
    defaultValue: 'public-demo-anon-key-replace-in-production',
  );

  factory ServerConfig.defaults() => const ServerConfig(
        serverUrl: defaultServerUrl,
        anonKey: defaultAnonKey,
        isCustom: false,
      );

  final String serverUrl;
  final String anonKey;
  final bool isCustom;

  /// Normalized base URL without trailing slash.
  String get normalizedUrl =>
      serverUrl.trim().replaceAll(RegExp(r'/+$'), '');

  /// Validates the URL and anon key.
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
      return 'Ungültige Server URL. Beispiel: https://supabase.example.org';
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
      return 'Supabase Anon Key darf nicht leer sein.';
    }

    if (trimmedKey.length < 16) {
      return 'Supabase Anon Key ist zu kurz (mindestens 16 Zeichen).';
    }

    if (trimmedKey.contains(RegExp(r'\s'))) {
      return 'Supabase Anon Key darf keine Leerzeichen enthalten.';
    }

    return null;
  }

  /// Creates a validated custom [ServerConfig] or throws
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

  /// True when the config still uses the placeholder demo URL.
  bool get isPlaceholderDemo =>
      normalizedUrl == 'https://relay.widgetsketch.example';

  Map<String, dynamic> toJson() => {
        'serverUrl': normalizedUrl,
        'anonKey': anonKey.trim(),
        'isCustom': isCustom,
      };

  factory ServerConfig.fromJson(Map<String, dynamic> json) {
    final url = json['serverUrl'] as String? ?? '';
    final key = json['anonKey'] as String? ?? '';
    final isCustom = json['isCustom'] as bool? ?? false;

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
  Future<ServerConfig> load();
  Future<void> save(ServerConfig config);
  Future<ServerConfig> resetToDefault();
}

/// Persists [ServerConfig] in [SharedPreferences].
class SharedPrefsServerConfigStore implements ServerConfigStore {
  SharedPrefsServerConfigStore({this._prefs});

  static const String _storageKey = 'widgetsketch_server_config_v1';

  SharedPreferences? _prefs;

  Future<SharedPreferences> _instance() async =>
      _prefs ??= await SharedPreferences.getInstance();

  @override
  Future<ServerConfig> load() async {
    final prefs = await _instance();
    final raw = prefs.getString(_storageKey);
    if (raw == null || raw.isEmpty) {
      return ServerConfig.defaults();
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return ServerConfig.fromJson(decoded);
    } catch (_) {
      return ServerConfig.defaults();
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
  Future<ServerConfig> resetToDefault() async {
    final prefs = await _instance();
    await prefs.remove(_storageKey);
    return ServerConfig.defaults();
  }
}

/// In-memory [ServerConfigStore] for unit tests and ephemeral sessions.
class InMemoryServerConfigStore implements ServerConfigStore {
  ServerConfig _current = ServerConfig.defaults();

  @override
  Future<ServerConfig> load() async => _current;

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
  Future<ServerConfig> resetToDefault() async {
    _current = ServerConfig.defaults();
    return _current;
  }
}
