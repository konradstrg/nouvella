import 'dart:convert';

import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Trust state for a peer device's Ed25519 identity key (TOFU model).
enum PeerTrustStatus {
  /// First time seeing this device; pinned automatically via Trust-On-First-Use.
  trustedNew,

  /// Matches the previously pinned identity key (not yet manually verified).
  trustedMatching,

  /// Matches the pinned identity key AND was manually verified out-of-band.
  verified,

  /// WARNING: Identity public key differs from the pinned key!
  /// Could indicate a device reinstall OR an active MITM key substitution.
  keyChanged,
}

class PeerTrustRecord {
  const PeerTrustRecord({
    required this.deviceId,
    required this.userId,
    required this.identityPublicKeyBase64,
    required this.verified,
    required this.firstSeenAt,
    this.lastVerifiedAt,
  });

  final String deviceId;
  final String userId;
  final String identityPublicKeyBase64;
  final bool verified;
  final DateTime firstSeenAt;
  final DateTime? lastVerifiedAt;

  String get shortFingerprint =>
      PublicKeyBundle.formatShortFingerprint(identityPublicKeyBase64);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'device_id': deviceId,
        'user_id': userId,
        'identity_pub_key': identityPublicKeyBase64,
        'verified': verified,
        'first_seen_at': firstSeenAt.toUtc().toIso8601String(),
        if (lastVerifiedAt != null)
          'last_verified_at': lastVerifiedAt!.toUtc().toIso8601String(),
      };

  factory PeerTrustRecord.fromJson(Map<String, dynamic> json) =>
      PeerTrustRecord(
        deviceId: json['device_id'] as String,
        userId: json['user_id'] as String,
        identityPublicKeyBase64: json['identity_pub_key'] as String,
        verified: json['verified'] as bool? ?? false,
        firstSeenAt: DateTime.parse(json['first_seen_at'] as String).toUtc(),
        lastVerifiedAt: json['last_verified_at'] != null
            ? DateTime.parse(json['last_verified_at'] as String).toUtc()
            : null,
      );
}

class PeerTrustEvaluation {
  const PeerTrustEvaluation({
    required this.status,
    required this.bundle,
    this.previousIdentityPublicKeyBase64,
  });

  final PeerTrustStatus status;
  final PublicKeyBundle bundle;
  final String? previousIdentityPublicKeyBase64;

  bool get isTrusted => status != PeerTrustStatus.keyChanged;

  String? get previousFingerprint => previousIdentityPublicKeyBase64 == null
      ? null
      : PublicKeyBundle.formatShortFingerprint(previousIdentityPublicKeyBase64!);

  String get currentFingerprint => bundle.shortFingerprint;
}

/// Persists Trust-On-First-Use (TOFU) peer identity keys and detects unexpected
/// key changes (MITM / reinstall alerts).
abstract class PeerTrustStore {
  Future<PeerTrustEvaluation> evaluateAndPin(PublicKeyBundle bundle);
  Future<void> acceptKeyChange(PublicKeyBundle bundle);
  Future<void> markVerified(String deviceId);
  Future<PeerTrustRecord?> getRecord(String deviceId);
  Future<List<PeerTrustRecord>> listAll();
}

class InMemoryPeerTrustStore implements PeerTrustStore {
  final Map<String, PeerTrustRecord> _records = <String, PeerTrustRecord>{};

  @override
  Future<PeerTrustEvaluation> evaluateAndPin(PublicKeyBundle bundle) async {
    final existing = _records[bundle.deviceId];
    if (existing == null) {
      _records[bundle.deviceId] = PeerTrustRecord(
        deviceId: bundle.deviceId,
        userId: bundle.userId,
        identityPublicKeyBase64: bundle.identityPublicKeyBase64,
        verified: false,
        firstSeenAt: DateTime.now().toUtc(),
      );
      return PeerTrustEvaluation(
        status: PeerTrustStatus.trustedNew,
        bundle: bundle,
      );
    }

    if (existing.identityPublicKeyBase64 != bundle.identityPublicKeyBase64) {
      return PeerTrustEvaluation(
        status: PeerTrustStatus.keyChanged,
        bundle: bundle,
        previousIdentityPublicKeyBase64: existing.identityPublicKeyBase64,
      );
    }

    return PeerTrustEvaluation(
      status: existing.verified
          ? PeerTrustStatus.verified
          : PeerTrustStatus.trustedMatching,
      bundle: bundle,
    );
  }

  @override
  Future<void> acceptKeyChange(PublicKeyBundle bundle) async {
    _records[bundle.deviceId] = PeerTrustRecord(
      deviceId: bundle.deviceId,
      userId: bundle.userId,
      identityPublicKeyBase64: bundle.identityPublicKeyBase64,
      verified: false,
      firstSeenAt: DateTime.now().toUtc(),
    );
  }

  @override
  Future<void> markVerified(String deviceId) async {
    final existing = _records[deviceId];
    if (existing == null) return;
    _records[deviceId] = PeerTrustRecord(
      deviceId: existing.deviceId,
      userId: existing.userId,
      identityPublicKeyBase64: existing.identityPublicKeyBase64,
      verified: true,
      firstSeenAt: existing.firstSeenAt,
      lastVerifiedAt: DateTime.now().toUtc(),
    );
  }

  @override
  Future<PeerTrustRecord?> getRecord(String deviceId) async =>
      _records[deviceId];

  @override
  Future<List<PeerTrustRecord>> listAll() async =>
      List<PeerTrustRecord>.unmodifiable(_records.values);
}

class SharedPrefsPeerTrustStore implements PeerTrustStore {
  SharedPrefsPeerTrustStore({this._prefs});

  static const String _storageKey = 'widgetsketch_peer_trust_v1';

  SharedPreferences? _prefs;
  Map<String, PeerTrustRecord>? _cache;

  Future<Map<String, PeerTrustRecord>> _loadMap() async {
    if (_cache != null) return _cache!;
    final prefs = _prefs ??= await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    final map = <String, PeerTrustRecord>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List<dynamic>) {
          for (final item in decoded) {
            if (item is Map<String, dynamic>) {
              final record = PeerTrustRecord.fromJson(item);
              map[record.deviceId] = record;
            }
          }
        }
      } catch (_) {}
    }
    _cache = map;
    return map;
  }

  Future<void> _saveMap(Map<String, PeerTrustRecord> map) async {
    final prefs = _prefs ??= await SharedPreferences.getInstance();
    await prefs.setString(
      _storageKey,
      jsonEncode(map.values.map((r) => r.toJson()).toList(growable: false)),
    );
  }

  @override
  Future<PeerTrustEvaluation> evaluateAndPin(PublicKeyBundle bundle) async {
    final map = await _loadMap();
    final existing = map[bundle.deviceId];
    if (existing == null) {
      map[bundle.deviceId] = PeerTrustRecord(
        deviceId: bundle.deviceId,
        userId: bundle.userId,
        identityPublicKeyBase64: bundle.identityPublicKeyBase64,
        verified: false,
        firstSeenAt: DateTime.now().toUtc(),
      );
      await _saveMap(map);
      return PeerTrustEvaluation(
        status: PeerTrustStatus.trustedNew,
        bundle: bundle,
      );
    }

    if (existing.identityPublicKeyBase64 != bundle.identityPublicKeyBase64) {
      return PeerTrustEvaluation(
        status: PeerTrustStatus.keyChanged,
        bundle: bundle,
        previousIdentityPublicKeyBase64: existing.identityPublicKeyBase64,
      );
    }

    return PeerTrustEvaluation(
      status: existing.verified
          ? PeerTrustStatus.verified
          : PeerTrustStatus.trustedMatching,
      bundle: bundle,
    );
  }

  @override
  Future<void> acceptKeyChange(PublicKeyBundle bundle) async {
    final map = await _loadMap();
    map[bundle.deviceId] = PeerTrustRecord(
      deviceId: bundle.deviceId,
      userId: bundle.userId,
      identityPublicKeyBase64: bundle.identityPublicKeyBase64,
      verified: false,
      firstSeenAt: DateTime.now().toUtc(),
    );
    await _saveMap(map);
  }

  @override
  Future<void> markVerified(String deviceId) async {
    final map = await _loadMap();
    final existing = map[deviceId];
    if (existing == null) return;
    map[deviceId] = PeerTrustRecord(
      deviceId: existing.deviceId,
      userId: existing.userId,
      identityPublicKeyBase64: existing.identityPublicKeyBase64,
      verified: true,
      firstSeenAt: existing.firstSeenAt,
      lastVerifiedAt: DateTime.now().toUtc(),
    );
    await _saveMap(map);
  }

  @override
  Future<PeerTrustRecord?> getRecord(String deviceId) async {
    final map = await _loadMap();
    return map[deviceId];
  }

  @override
  Future<List<PeerTrustRecord>> listAll() async {
    final map = await _loadMap();
    return List<PeerTrustRecord>.unmodifiable(map.values);
  }
}
