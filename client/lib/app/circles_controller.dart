import 'package:flutter/foundation.dart';
import 'package:nouvella/features/circles/circle_models.dart';
import 'package:nouvella/features/circles/circle_name_store.dart';
import 'package:nouvella/features/circles/invite_code_helper.dart';
import 'package:nouvella/features/e2ee/circle_key_store.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';

/// Focused state controller for circle membership, local circle names,
/// per-circle AES-256 keys, selection, and invite flows.
class CirclesController extends ChangeNotifier {
  CirclesController({
    required this._circleNameStore,
    required this._circleKeyStore,
  });

  final CircleNameStore _circleNameStore;
  final CircleKeyStore _circleKeyStore;

  List<Circle> _circles = const <Circle>[];
  String? _selectedCircleId;

  List<Circle> get circles => _circles;
  String? get selectedCircleId => _selectedCircleId;
  Circle? get selectedCircle =>
      _circles.where((c) => c.id == _selectedCircleId).firstOrNull;
  CircleKeyStore get circleKeyStore => _circleKeyStore;

  Future<List<Circle>> applyLocalNames(List<Circle> circles) async {
    final savedNames = await _circleNameStore.loadAll();
    return circles
        .map(
          (c) => savedNames.containsKey(c.id)
              ? c.copyWith(localName: savedNames[c.id])
              : c,
        )
        .toList(growable: false);
  }

  Future<List<Circle>> loadOrBootstrapCircles(
    BackendAdapter backend, {
    required bool offline,
  }) async {
    var loaded = await applyLocalNames(await backend.listCircles());
    if (loaded.isEmpty) {
      final defaultName = offline ? 'Offline-Kreis' : 'Mein Kreis';
      final defaultCircle = await backend.createCircle(localName: defaultName);
      await _circleNameStore.setName(defaultCircle.id, defaultName);
      await _circleKeyStore.generateAndSaveKey(defaultCircle.id);
      loaded = <Circle>[defaultCircle];
    }
    return loaded;
  }

  void setCircles(List<Circle> circles, {String? selectId}) {
    _circles = circles;
    _selectedCircleId =
        selectId ?? (circles.isNotEmpty ? circles.first.id : null);
    notifyListeners();
  }

  void selectCircle(String circleId) {
    if (_selectedCircleId == circleId) return;
    _selectedCircleId = circleId;
    notifyListeners();
  }

  Future<Circle> createCircle(BackendAdapter backend, String name) async {
    final trimmed = name.trim();
    final created = await backend.createCircle(localName: trimmed);
    await _circleNameStore.setName(created.id, trimmed);
    await _circleKeyStore.generateAndSaveKey(created.id);
    _circles = await applyLocalNames(await backend.listCircles());
    _selectedCircleId = created.id;
    notifyListeners();
    return created;
  }

  /// Creates a server-side invite and embeds the circle's local AES-256 key
  /// into [CircleInvite.shareableToken] (`CODE#<key>`).
  Future<CircleInvite> createInviteForSelectedCircle(
    BackendAdapter backend, {
    int ttlHours = 24,
    int maxUses = 5,
  }) async {
    final circleId = _selectedCircleId;
    if (circleId == null) {
      throw StateError('Bitte zuerst einen Kreis auswählen.');
    }
    final circleKey = await _circleKeyStore.getOrCreateKey(circleId);
    final invite = await backend.createCircleInvite(
      circleId: circleId,
      ttlHours: ttlHours,
      maxUses: maxUses,
    );
    final token = InviteCodeHelper.formatShareableToken(
      code: invite.code,
      circleKeyBytes: circleKey,
    );
    return invite.copyWith(shareableToken: token);
  }

  /// Parses a `CODE#<key>` invite token, redeems ONLY the invite code on the
  /// server, and saves the circle's AES-256 key locally in [CircleKeyStore].
  Future<String> joinCircleByInvite(
    BackendAdapter backend,
    String rawToken,
  ) async {
    final parsed = InviteCodeHelper.parseShareableToken(rawToken);
    final joinedCircleId = await backend.joinCircleByInvite(parsed.code);
    await _circleKeyStore.saveKey(joinedCircleId, parsed.circleKeyBytes);
    _circles = await applyLocalNames(await backend.listCircles());
    _selectedCircleId = joinedCircleId;
    notifyListeners();
    return joinedCircleId;
  }

  Future<void> renameCircle(String circleId, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    await _circleNameStore.setName(circleId, trimmed);
    _circles = _circles
        .map((c) => c.id == circleId ? c.copyWith(localName: trimmed) : c)
        .toList(growable: false);
    notifyListeners();
  }

  Future<void> leaveCircle(BackendAdapter backend, String circleId) async {
    await backend.leaveCircle(circleId);
    await _circleKeyStore.deleteKey(circleId);
    await _reloadAfterRemoval(backend, removedCircleId: circleId);
  }

  Future<void> deleteCircle(BackendAdapter backend, String circleId) async {
    await backend.deleteCircle(circleId);
    await _circleKeyStore.deleteKey(circleId);
    await _reloadAfterRemoval(backend, removedCircleId: circleId);
  }

  Future<void> _reloadAfterRemoval(
    BackendAdapter backend, {
    required String removedCircleId,
  }) async {
    _circles = await applyLocalNames(await backend.listCircles());
    if (_selectedCircleId == removedCircleId ||
        !_circles.any((c) => c.id == _selectedCircleId)) {
      _selectedCircleId = _circles.isNotEmpty ? _circles.first.id : null;
    }
    notifyListeners();
  }

  void reset() {
    _circles = const <Circle>[];
    _selectedCircleId = null;
    notifyListeners();
  }
}
