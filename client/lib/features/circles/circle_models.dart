enum CircleRole {
  owner('owner'),
  member('member');

  const CircleRole(this.wireValue);
  final String wireValue;

  static CircleRole fromWire(String value) =>
      value == 'owner' ? CircleRole.owner : CircleRole.member;
}

class CircleMember {
  const CircleMember({
    required this.circleId,
    required this.userId,
    required this.role,
    required this.joinedAt,
    this.localNickname,
  });

  final String circleId;
  final String userId;
  final CircleRole role;
  final DateTime joinedAt;

  /// Purely local display label (never stored unencrypted on the relay server).
  final String? localNickname;
}

class Circle {
  const Circle({
    required this.id,
    required this.createdBy,
    required this.createdAt,
    required this.localName,
    this.members = const <CircleMember>[],
  });

  final String id;
  final String createdBy;
  final DateTime createdAt;

  /// Stored locally or E2EE-encrypted; the server table `public.circles` keeps
  /// only minimal metadata (`id`, `created_by`, `created_at`).
  final String localName;
  final List<CircleMember> members;

  Circle copyWith({
    String? localName,
    List<CircleMember>? members,
  }) {
    return Circle(
      id: id,
      createdBy: createdBy,
      createdAt: createdAt,
      localName: localName ?? this.localName,
      members: members ?? this.members,
    );
  }
}

/// Short-lived circle invite created by a circle owner.
/// [code] is ONLY shown locally to share out-of-band; the server stores only
/// its SHA-256 hash.
class CircleInvite {
  const CircleInvite({
    required this.inviteId,
    required this.circleId,
    required this.code,
    required this.expiresAt,
    required this.maxUses,
  });

  final String inviteId;
  final String circleId;
  final String code;
  final DateTime expiresAt;
  final int maxUses;
}
