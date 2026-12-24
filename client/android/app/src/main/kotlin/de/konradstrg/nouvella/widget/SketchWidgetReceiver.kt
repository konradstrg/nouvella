package de.konradstrg.nouvella.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import de.konradstrg.nouvella.MainActivity
import de.konradstrg.nouvella.R
import es.antonborri.home_widget.HomeWidgetBackgroundReceiver
import es.antonborri.home_widget.HomeWidgetProvider
import java.io.File
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone

/**
 * WidgetSketch (Nouvella) - Android Home-Screen AppWidgetProvider.
 *
 * Reads ONLY locally decrypted preview snapshots stored by `package:home_widget`
 * in `HomeWidgetPreferences`. Private E2EE keys never enter SharedPreferences.
 *
 * Features:
 * - Safe Bitmap downscaling (<= 512px) and native bitmap recycling
 * - Local-timezone timestamp formatting for ISO-8601 UTC values
 * - Tap widget body to open MainActivity
 * - Tap refresh icon to trigger headless Dart E2EE background sync via HomeWidgetBackgroundReceiver
 */
class SketchWidgetReceiver : HomeWidgetProvider() {

    companion object {
        private const val KEY_CAPTION = "ws_latest_caption"
        private const val KEY_IMAGE_PATH = "ws_latest_image_path"
        private const val KEY_UPDATED_AT = "ws_latest_updated_at"
        private const val MAX_BITMAP_DIM_PX = 512
        private const val ACTION_BACKGROUND = "es.antonborri.home_widget.action.BACKGROUND"
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val caption = widgetData.getString(KEY_CAPTION, null)?.trim()
        val imagePath = widgetData.getString(KEY_IMAGE_PATH, null)
        val updatedAtRaw = widgetData.getString(KEY_UPDATED_AT, null)

        val bitmap = decodeDownscaledBitmap(imagePath)
        val hasCaption = !caption.isNullOrEmpty()
        val shortTime = formatShortLocalTimestamp(updatedAtRaw)
        val hasTimestamp = shortTime.isNotEmpty()
        val hasContent = bitmap != null || hasCaption

        try {
            for (widgetId in appWidgetIds) {
                val views = RemoteViews(context.packageName, R.layout.sketch_widget_layout)

                if (bitmap != null) {
                    views.setImageViewBitmap(R.id.widget_sketch_image, bitmap)
                    views.setViewVisibility(R.id.widget_sketch_image, View.VISIBLE)
                } else {
                    views.setViewVisibility(R.id.widget_sketch_image, View.GONE)
                }

                views.setViewVisibility(
                    R.id.widget_empty_text,
                    if (hasContent) View.GONE else View.VISIBLE,
                )

                val showFooter = hasCaption || (bitmap != null && hasTimestamp)
                if (showFooter) {
                    if (hasCaption) {
                        views.setTextViewText(R.id.widget_caption_text, caption)
                        views.setViewVisibility(R.id.widget_caption_text, View.VISIBLE)
                    } else {
                        views.setViewVisibility(R.id.widget_caption_text, View.GONE)
                    }

                    views.setTextViewText(R.id.widget_updated_text, shortTime)
                    views.setViewVisibility(
                        R.id.widget_updated_text,
                        if (hasTimestamp) View.VISIBLE else View.GONE,
                    )
                    views.setViewVisibility(R.id.widget_caption_container, View.VISIBLE)
                } else {
                    views.setViewVisibility(R.id.widget_caption_container, View.GONE)
                }

                // Tap widget body -> open app
                val launchIntent = Intent(context, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                }
                val launchPendingIntent = PendingIntent.getActivity(
                    context,
                    widgetId,
                    launchIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
                views.setOnClickPendingIntent(R.id.widget_root, launchPendingIntent)

                // Tap refresh button -> run headless Dart sync callback without opening app
                val refreshIntent = Intent(context, HomeWidgetBackgroundReceiver::class.java).apply {
                    action = ACTION_BACKGROUND
                    data = Uri.parse("nouvella://widget-refresh")
                }
                val refreshPendingIntent = PendingIntent.getBroadcast(
                    context,
                    widgetId + 10000,
                    refreshIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
                views.setOnClickPendingIntent(R.id.widget_refresh_button, refreshPendingIntent)

                appWidgetManager.updateAppWidget(widgetId, views)
            }
        } finally {
            if (bitmap != null && !bitmap.isRecycled) {
                bitmap.recycle()
            }
        }
    }

    private fun decodeDownscaledBitmap(path: String?): Bitmap? {
        if (path.isNullOrBlank()) return null
        val file = File(path)
        if (!file.exists() || !file.canRead()) return null

        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

            var sampleSize = 1
            while (
                bounds.outWidth / sampleSize > MAX_BITMAP_DIM_PX ||
                bounds.outHeight / sampleSize > MAX_BITMAP_DIM_PX
            ) {
                sampleSize *= 2
            }

            val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
            BitmapFactory.decodeFile(file.absolutePath, decodeOpts)
        } catch (_: Throwable) {
            null
        }
    }

    private fun formatShortLocalTimestamp(iso: String?): String {
        if (iso.isNullOrBlank()) return ""
        val trimmed = iso.trim()
        // Parse UTC ISO-8601 (with or without fractional seconds) into device local time
        val normalized = trimmed
            .replace(Regex("\\.\\d+"), "")
            .removeSuffix("Z")
        return try {
            val parser = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", Locale.US).apply {
                timeZone = TimeZone.getTimeZone("UTC")
            }
            val parsed = parser.parse(normalized) ?: return fallbackTimestamp(trimmed)
            val formatter = SimpleDateFormat("dd.MM.yyyy, HH:mm 'Uhr'", Locale.GERMANY).apply {
                timeZone = TimeZone.getDefault()
            }
            formatter.format(parsed)
        } catch (_: Throwable) {
            fallbackTimestamp(trimmed)
        }
    }

    private fun fallbackTimestamp(raw: String): String {
        if (raw.length < 16) return ""
        val y = raw.substring(0, 4)
        val m = raw.substring(5, 7)
        val d = raw.substring(8, 10)
        val time = raw.substring(11, 16)
        return "$d.$m.$y, $time Uhr"
    }
}
