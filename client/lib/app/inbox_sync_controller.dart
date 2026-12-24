import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:nouvella/features/e2ee/peer_trust_store.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';
import 'package:nouvella/features/widgets_sync/relay_sync_service.dart';

/// Focused state controller managing local decrypted inbox messages,
/// multi-circle realtime subscriptions, incremental sync, TTL pruning, and
/// native home-widget pinning.
class InboxSyncController extends ChangeNotifier {
  InboxSyncController({
    required this._localWidgetStore,
    required this._homeWidgetBridge,
    required this._onKeyChangeAlerts,
  });

  final LocalWidgetStore _localWidgetStore;
  final HomeWidgetBridge _homeWidgetBridge;
  final void Function(List<PeerTrustEvaluation> alerts) _onKeyChangeAlerts;

  BackendAdapter? _backend;
  RelaySyncService? _syncService;
  String? _localDeviceId;
  final Map<String, StreamSubscription<String>> _realtimeSubscriptions =
      <String, StreamSubscription<String>>{};

  List<StoredWidgetMessage> _inboxMessages = const <StoredWidgetMessage>[];
  SyncReport? _lastSyncReport;

  List<StoredWidgetMessage> get inboxMessages => _inboxMessages;
  SyncReport? get lastSyncReport => _lastSyncReport;
  bool get isRealtimeActive => _realtimeSubscriptions.isNotEmpty;

  Future<void> loadInitialLocalState() async {
    await _localWidgetStore.pruneExpired();
    _inboxMessages = await _localWidgetStore.listValid();
    notifyListeners();
  }

  Future<void> attachRuntime({
    required BackendAdapter backend,
    required RelaySyncService syncService,
    required String localDeviceId,
    required List<StoredWidgetMessage> initialInbox,
    required Iterable<String> circleIds,
  }) async {
    await _cancelAllRealtimeSubscriptions();
    _backend = backend;
    _syncService = syncService;
    _localDeviceId = localDeviceId;
    _inboxMessages = initialInbox;
    _lastSyncReport = null;
    await syncRealtimeSubscriptions(circleIds);
    notifyListeners();
  }

  /// Ensures active realtime subscriptions exist for ALL circles the user
  /// belongs to.
  Future<void> syncRealtimeSubscriptions(Iterable<String> circleIds) async {
    final backend = _backend;
    if (backend == null) {
      await _cancelAllRealtimeSubscriptions();
      return;
    }

    final targetIds = circleIds.toSet();
    final staleIds = _realtimeSubscriptions.keys
        .where((id) => !targetIds.contains(id))
        .toList(growable: false);
    for (final id in staleIds) {
      final sub = _realtimeSubscriptions.remove(id);
      await sub?.cancel();
    }

    for (final circleId in targetIds) {
      if (_realtimeSubscriptions.containsKey(circleId)) continue;
      _realtimeSubscriptions[circleId] =
          backend.subscribeToCircleMessages(circleId).listen(
        (_) {
          unawaited(syncCircle(circleId));
        },
        onError: (_) {
          _realtimeSubscriptions.remove(circleId);
          notifyListeners();
        },
      );
    }
    notifyListeners();
  }

  Future<SyncReport?> syncCircle(
    String circleId, {
    bool forceFullSync = false,
  }) async {
    final localDeviceId = _localDeviceId;
    final syncService = _syncService;
    if (localDeviceId == null || syncService == null) {
      return null;
    }

    final report = await syncService.syncCircle(
      circleId: circleId,
      localDeviceId: localDeviceId,
      forceFullSync: forceFullSync,
    );
    _lastSyncReport = report;
    if (report.keyChangeAlerts.isNotEmpty) {
      _onKeyChangeAlerts(report.keyChangeAlerts);
    }
    _inboxMessages = await syncService.loadValidLocalMessages();
    notifyListeners();
    return report;
  }

  void resetSyncCursors() {
    _syncService?.resetSyncCursor();
  }

  Future<int> pruneExpiredMessages() async {
    final removed = await _localWidgetStore.pruneExpired();
    if (removed > 0) {
      await _syncService?.refreshWidgetFromStore(clearIfEmpty: true);
    }
    _inboxMessages = await _localWidgetStore.listValid();
    notifyListeners();
    return removed;
  }

  Future<bool> requestPinHomeWidget() => _homeWidgetBridge.requestPinWidget();

  Future<void> detach() async {
    await _cancelAllRealtimeSubscriptions();
    _backend = null;
    _syncService = null;
    _localDeviceId = null;
    _lastSyncReport = null;
    notifyListeners();
  }

  Future<void> _cancelAllRealtimeSubscriptions() async {
    final subs = List<StreamSubscription<String>>.of(
      _realtimeSubscriptions.values,
    );
    _realtimeSubscriptions.clear();
    for (final sub in subs) {
      await sub.cancel();
    }
  }

  @override
  void dispose() {
    unawaited(_cancelAllRealtimeSubscriptions());
    super.dispose();
  }
}
