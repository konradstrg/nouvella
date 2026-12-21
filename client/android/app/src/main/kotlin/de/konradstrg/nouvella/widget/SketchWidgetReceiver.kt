package de.konradstrg.nouvella.widget

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context

/**
 * WidgetSketch (Nouvella) - Android Home-Screen Widget Scaffold.
 *
 * This lightweight [AppWidgetProvider] compiles out of the box without extra
 * Gradle dependencies and matches `NativeHomeWidgetBridge.androidProviderName`
 * (`de.konradstrg.nouvella.widget.SketchWidgetReceiver`).
 *
 * HOW TO COMPLETE (see `ANDROID_WIDGET_GUIDE.md`):
 * 1. Register this receiver in `AndroidManifest.xml` with `APPWIDGET_UPDATE`.
 * 2. Add `res/xml/sketch_widget_info.xml` and either a RemoteViews layout OR
 *    migrate to Jetpack Glance (`androidx.glance:glance-appwidget`):
 *
 * ```kotlin
 * // Example Jetpack Glance migration once `androidx.glance:glance-appwidget` is added:
 * // class SketchGlanceWidget : GlanceAppWidget() {
 * //   override suspend fun provideGlance(context: Context, id: GlanceId) {
 * //     val prefs = context.getSharedPreferences("HomeWidgetPreferences", Context.MODE_PRIVATE)
 * //     val caption = prefs.getString("ws_latest_caption", "Noch keine Skizze") ?: ""
 * //     val imagePath = prefs.getString("ws_latest_image_path", null)
 * //     provideContent { /* Glance Image + Text UI */ }
 * //   }
 * // }
 * ```
 *
 * SECURITY NOTE:
 * Only locally decrypted preview snapshots are read from `HomeWidgetPreferences`
 * (written by `package:home_widget`). Private E2EE keys never enter SharedPreferences.
 */
class SketchWidgetReceiver : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val prefs = context.getSharedPreferences("HomeWidgetPreferences", Context.MODE_PRIVATE)
        val latestCaption = prefs.getString("ws_latest_caption", null)
        val latestImagePath = prefs.getString("ws_latest_image_path", null)

        // TODO(android-widget): Bind latestCaption & decoded Bitmap (downscaled!)
        // from latestImagePath into RemoteViews or a Jetpack Glance composable
        // and call `appWidgetManager.updateAppWidget(widgetId, views)`.
        if (latestCaption == null && latestImagePath == null) {
            return
        }
    }
}
