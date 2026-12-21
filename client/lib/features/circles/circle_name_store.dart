import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Persists human-readable local circle names on-device so they survive app
/// restarts while the relay server only ever sees opaque circle UUIDs.
abstract class CircleNameStore {
  Future<String?> getName(String circleId);
  Future<void> setName(String circleId, String name);
  Future<Map<String, String>> loadAll();
}

class InMemoryCircleNameStore implements CircleNameStore {
  final Map<String, String> _names = <String, String>{};

  @override
  Future<String?> getName(String circleId) async => _names[circleId];

  @override
  Future<void> setName(String circleId, String name) async {
    _names[circleId] = name;
  }

  @override
  Future<Map<String, String>> loadAll() async =>
      Map<String, String>.unmodifiable(_names);
}

class SharedPrefsCircleNameStore implements CircleNameStore {
  SharedPrefsCircleNameStore({this._prefs});

  static const String _storageKey = 'widgetsketch_circle_names_v1';

  SharedPreferences? _prefs;
  Map<String, String>? _cache;

  Future<Map<String, String>> _loadMap() async {
    if (_cache != null) return _cache!;
    final prefs = _prefs ??= await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    final map = <String, String>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          for (final entry in decoded.entries) {
            if (entry.value is String) {
              map[entry.key] = entry.value as String;
            }
          }
        }
      } catch (_) {}
    }
    _cache = map;
    return map;
  }

  @override
  Future<String?> getName(String circleId) async {
    final map = await _loadMap();
    return map[circleId];
  }

  @override
  Future<void> setName(String circleId, String name) async {
    final map = await _loadMap();
    map[circleId] = name;
    final prefs = _prefs ??= await SharedPreferences.getInstance();
    await prefs.setString(_storageKey, jsonEncode(map));
  }

  @override
  Future<Map<String, String>> loadAll() async {
    final map = await _loadMap();
    return Map<String, String>.unmodifiable(map);
  }
}
