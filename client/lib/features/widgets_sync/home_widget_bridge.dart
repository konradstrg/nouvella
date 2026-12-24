import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';
import 'package:nouvella/features/widgets_sync/background_widget_sync.dart';
import 'package:path_provider/path_provider.dart';

/// Data passed across the Flutter <-> Native Home-Screen Widget boundary
/// (iOS App Group UserDefaults / Android SharedPreferences).
///
/// NOTE: Only AFTER local decryption on the device are widget preview fields
/// written to the device-local App Group / SharedPreferences container.
class WidgetDisplayPayload {
  const WidgetDisplayPayload({
    required this.messageId,
    required this.circleId,
    required this.caption,
    required this.updatedAtIso,
    this.imageBytes,
  });

  final String messageId;
  final String circleId;
  final String caption;
  final String updatedAtIso;
  final Uint8List? imageBytes;
}

/// Bridge interface for pushing decrypted widget snapshots to iOS WidgetKit
/// and Android Glance/AppWidget.
abstract class HomeWidgetBridge {
  Future<void> initialize();
  Future<void> publishWidgetSnapshot(WidgetDisplayPayload payload);
  Future<void> clearWidget();

  /// Prompts the OS launcher to pin the home-screen widget (supported on
  /// Android API 26+ launchers). Returns `true` if the pin request was sent.
  Future<bool> requestPinWidget();
}

/// Concrete [HomeWidgetBridge] backed by `package:home_widget`.
class NativeHomeWidgetBridge implements HomeWidgetBridge {
  const NativeHomeWidgetBridge({
    this.iosAppGroupId = 'group.de.konradstrg.nouvella.widgetsketch',
    this.iosWidgetKind = 'WidgetSketchHomeWidget',
    this.androidProviderName = 'de.konradstrg.nouvella.widget.SketchWidgetReceiver',
    this.registerCallback = true,
  });

  final String iosAppGroupId;
  final String iosWidgetKind;
  final String androidProviderName;
  final bool registerCallback;

  static const String keyMessageId = 'ws_latest_message_id';
  static const String keyCircleId = 'ws_latest_circle_id';
  static const String keyCaption = 'ws_latest_caption';
  static const String keyUpdatedAt = 'ws_latest_updated_at';
  static const String keyImagePath = 'ws_latest_image_path';
  static const String keyImageBase64 = 'ws_latest_image_b64';
  static const String keyLastBgSyncMs = 'ws_last_bg_sync_ms';

  static const String _cachedImageFileName = 'latest_widget_sketch.png';

  /// Upper bound for storing a PNG snapshot inline inside iOS App Group
  /// `UserDefaults` so WidgetKit extensions can read it without extra native
  /// file-container plumbing.
  static const int _maxIosInlineImageBytes = 512 * 1024;

  bool get _isMobilePlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  Future<File> _cachedImageFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/$_cachedImageFileName');
  }

  Future<void> _deleteCachedImageFile() async {
    try {
      final file = await _cachedImageFile();
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  @override
  Future<void> initialize() async {
    if (!_isMobilePlatform) return;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await HomeWidget.setAppGroupId(iosAppGroupId);
    }
    if (registerCallback) {
      await HomeWidget.registerInteractivityCallback(widgetBackgroundCallback);
    }
  }

  @override
  Future<void> publishWidgetSnapshot(WidgetDisplayPayload payload) async {
    if (!_isMobilePlatform) return;

    String? imageFilePath;
    String? iosInlineImageBase64;
    final bytes = payload.imageBytes;

    if (bytes != null && bytes.isNotEmpty) {
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        if (bytes.length <= _maxIosInlineImageBytes) {
          iosInlineImageBase64 = base64Encode(bytes);
        }
        await _deleteCachedImageFile();
      } else {
        final file = await _cachedImageFile();
        await file.writeAsBytes(bytes, flush: true);
        imageFilePath = file.path;
      }
    } else {
      await _deleteCachedImageFile();
    }

    await HomeWidget.saveWidgetData<String>(keyMessageId, payload.messageId);
    await HomeWidget.saveWidgetData<String>(keyCircleId, payload.circleId);
    await HomeWidget.saveWidgetData<String>(keyCaption, payload.caption);
    await HomeWidget.saveWidgetData<String>(keyUpdatedAt, payload.updatedAtIso);
    await HomeWidget.saveWidgetData<String?>(keyImagePath, imageFilePath);
    await HomeWidget.saveWidgetData<String?>(
      keyImageBase64,
      iosInlineImageBase64,
    );
    await HomeWidget.saveWidgetData<String>(
      keyLastBgSyncMs,
      DateTime.now().millisecondsSinceEpoch.toString(),
    );

    await HomeWidget.updateWidget(
      iOSName: iosWidgetKind,
      qualifiedAndroidName: androidProviderName,
    );
  }

  @override
  Future<void> clearWidget() async {
    if (!_isMobilePlatform) return;

    await _deleteCachedImageFile();

    await HomeWidget.saveWidgetData<String?>(keyMessageId, null);
    await HomeWidget.saveWidgetData<String?>(keyCircleId, null);
    await HomeWidget.saveWidgetData<String?>(keyCaption, '');
    await HomeWidget.saveWidgetData<String?>(keyUpdatedAt, null);
    await HomeWidget.saveWidgetData<String?>(keyImagePath, null);
    await HomeWidget.saveWidgetData<String?>(keyImageBase64, null);
    await HomeWidget.saveWidgetData<String>(
      keyLastBgSyncMs,
      DateTime.now().millisecondsSinceEpoch.toString(),
    );

    await HomeWidget.updateWidget(
      iOSName: iosWidgetKind,
      qualifiedAndroidName: androidProviderName,
    );
  }

  @override
  Future<bool> requestPinWidget() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    final supported = await HomeWidget.isRequestPinWidgetSupported() ?? false;
    if (!supported) return false;
    await HomeWidget.requestPinWidget(
      qualifiedAndroidName: androidProviderName,
    );
    return true;
  }
}

/// No-op [HomeWidgetBridge] for unit tests and desktop/web runs.
class NoopHomeWidgetBridge implements HomeWidgetBridge {
  WidgetDisplayPayload? lastPublished;
  int updateCount = 0;
  int pinRequestCount = 0;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> publishWidgetSnapshot(WidgetDisplayPayload payload) async {
    lastPublished = payload;
    updateCount++;
  }

  @override
  Future<void> clearWidget() async {
    lastPublished = null;
    updateCount++;
  }

  @override
  Future<bool> requestPinWidget() async {
    pinRequestCount++;
    return true;
  }
}
