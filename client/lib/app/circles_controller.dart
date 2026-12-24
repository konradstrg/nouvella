import 'package:flutter/foundation.dart';
import 'package:nouvella/features/circles/circle_models.dart';
import 'package:nouvella/features/circles/circle_name_store.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/e2ee/peer_trust_store.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';

/// Focused state controller for circle membership, local circle names,
/// circle selection, invite flows, and TOFU peer key-change alerts.
class CirclesController extends ChangeNotifier {
  CirclesController({
    required this._circleNameStore,
    required this._peerTrustStore,
  });

  final CircleNameStore _circleNameStore;
  final PeerTrustStore _peerTrustStore;

  List<Circle> _circles = const <Circle>[];
  String? _selectedCircleId;
  final Map<String, PeerTrustEvaluation> _keyChangeAlertsByDevice =
      <String, PeerTrustEvaluation>{};

  List<Circle> get circles => _circles;
  String? get selectedCircleId => _selectedCircleId;
  Circle? get selectedCircle =>
      _circles.where((c) => c.id == _selectedCircleId).firstOrNull;
  List<PeerTrustEvaluation> get keyChangeAlerts =>
      List<PeerTrustEvaluation>.unmodifiable(_keyChangeAlertsByDevice.values);
  PeerTrustStore get peerTrustStore => _peerTrustStore;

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
      loaded = <Circle>[defaultCircle];
    }
    return loaded;
  }

  void setCircles(List<Circle> circles, {String? selectId}) {
    _circles = circles;
    _selectedCircleId = selectId ?? (circles.isNotEmpty ? circles.first.id : null);
    _keyChangeAlertsByDevice.clear();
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
    _circles = await applyLocalNames(await backend.listCircles());
    _selectedCircleId = created.id;
    notifyListeners();
    return created;
  }

  Future<String> joinCircleByInvite(
    BackendAdapter backend,
    String rawCode,
  ) async {
    final joinedCircleId = await backend.joinCircleByInvite(rawCode);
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
    await _reloadAfterRemoval(backend, removedCircleId: circleId);
  }

  Future<void> deleteCircle(BackendAdapter backend, String circleId) async {
    await backend.deleteCircle(circleId);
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

  void recordKeyChangeAlerts(Iterable<PeerTrustEvaluation> alerts) {
    var changed = false;
    for (final alert in alerts) {
      _keyChangeAlertsByDevice[alert.bundle.deviceId] = alert;
      changed = true;
    }
    if (changed) {
      notifyListeners();
    }
  }

  Future<void> acceptPeerKeyChange(PublicKeyBundle bundle) async {
    await _peerTrustStore.acceptKeyChange(bundle);
    await _peerTrustStore.markVerified(bundle.deviceId);
    _keyChangeAlertsByDevice.remove(bundle.deviceId);
    notifyListeners();
  }

  void reset() {
    _circles = const <Circle>[];
    _selectedCircleId = null;
    _keyChangeAlertsByDevice.clear();
    notifyListeners();
  }
}
