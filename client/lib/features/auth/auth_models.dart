/// Supported mobile platforms registered in `public.devices`.
enum DevicePlatform {
  ios('ios'),
  android('android');

  const DevicePlatform(this.wireValue);
  final String wireValue;
}

/// Push delivery provider associated with a registered device.
enum PushProvider {
  apns('apns'),
  fcm('fcm');

  const PushProvider(this.wireValue);
  final String wireValue;
}

/// Pseudonymous or anonymous session returned by the backend adapter.
class AuthSession {
  const AuthSession({
    required this.userId,
    required this.isAnonymous,
    this.pseudonym,
  });

  final String userId;
  final bool isAnonymous;
  final String? pseudonym;
}

/// Device record synced with `public.devices`.
class DeviceRegistration {
  const DeviceRegistration({
    required this.id,
    required this.userId,
    required this.platform,
    this.pushProvider,
    this.pushToken,
    this.deviceLabel,
    required this.createdAt,
    required this.lastSeenAt,
  });

  final String id;
  final String userId;
  final DevicePlatform platform;
  final PushProvider? pushProvider;
  final String? pushToken;
  final String? deviceLabel;
  final DateTime createdAt;
  final DateTime lastSeenAt;

  Map<String, dynamic> toInsertMap() => {
        'id': id,
        'user_id': userId,
        'platform': platform.wireValue,
        'push_provider': pushProvider?.wireValue,
        'push_token': pushToken,
        'device_label': deviceLabel,
        'last_seen_at': lastSeenAt.toUtc().toIso8601String(),
      };
}
