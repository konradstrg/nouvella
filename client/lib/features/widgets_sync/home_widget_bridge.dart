import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';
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
}

/// Concrete [HomeWidgetBridge] backed by `package:home_widget`.
class NativeHomeWidgetBridge implements HomeWidgetBridge {
  const NativeHomeWidgetBridge({
    this.iosAppGroupId = 'group.de.konradstrg.nouvella.widgetsketch',
    this.iosWidgetKind = 'WidgetSketchHomeWidget',
    this.androidProviderName = 'de.konradstrg.nouvella.widget.SketchWidgetReceiver',
  });

  final String iosAppGroupId;
  final String iosWidgetKind;
  final String androidProviderName;

  static const String keyMessageId = 'ws_latest_message_id';
  static const String keyCircleId = 'ws_latest_circle_id';
  static const String keyCaption = 'ws_latest_caption';
  static const String keyUpdatedAt = 'ws_latest_updated_at';
  static const String keyImagePath = 'ws_latest_image_path';

  bool get _isMobilePlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  @override
  Future<void> initialize() async {
    if (!_isMobilePlatform) return;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await HomeWidget.setAppGroupId(iosAppGroupId);
    }
  }

  @override
  Future<void> publishWidgetSnapshot(WidgetDisplayPayload payload) async {
    if (!_isMobilePlatform) return;

    String? imageFilePath;
    if (payload.imageBytes != null && payload.imageBytes!.isNotEmpty) {
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/latest_widget_sketch.png');
      await file.writeAsBytes(payload.imageBytes!, flush: true);
      imageFilePath = file.path;
    }

    await HomeWidget.saveWidgetData<String>(keyMessageId, payload.messageId);
    await HomeWidget.saveWidgetData<String>(keyCircleId, payload.circleId);
    await HomeWidget.saveWidgetData<String>(keyCaption, payload.caption);
    await HomeWidget.saveWidgetData<String>(keyUpdatedAt, payload.updatedAtIso);
    if (imageFilePath != null) {
      await HomeWidget.saveWidgetData<String>(keyImagePath, imageFilePath);
    }

    await HomeWidget.updateWidget(
      iOSName: iosWidgetKind,
      qualifiedAndroidName: androidProviderName,
    );
  }

  @override
  Future<void> clearWidget() async {
    if (!_isMobilePlatform) return;

    await HomeWidget.saveWidgetData<String?>(keyMessageId, null);
    await HomeWidget.saveWidgetData<String?>(keyCircleId, null);
    await HomeWidget.saveWidgetData<String?>(keyCaption, '');
    await HomeWidget.saveWidgetData<String?>(keyUpdatedAt, null);
    await HomeWidget.saveWidgetData<String?>(keyImagePath, null);

    await HomeWidget.updateWidget(
      iOSName: iosWidgetKind,
      qualifiedAndroidName: androidProviderName,
    );
  }
}

/// No-op [HomeWidgetBridge] for unit tests and desktop/web runs.
class NoopHomeWidgetBridge implements HomeWidgetBridge {
  WidgetDisplayPayload? lastPublished;
  int updateCount = 0;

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
}
