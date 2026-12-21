# Android Glance / AppWidget Setup Guide

Unter `kotlin/de/konradstrg/nouvella/widget/SketchWidgetReceiver.kt` liegt ein direkt kompilierbares `AppWidgetProvider`-Gerüst, das die von `home_widget` geschriebenen `HomeWidgetPreferences` liest.

## Aktivierungsschritte

1. **Receiver in `AndroidManifest.xml` (innerhalb `<application>`) registrieren:**
   ```xml
   <receiver
       android:name=".widget.SketchWidgetReceiver"
       android:exported="true">
       <intent-filter>
           <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />
       </intent-filter>
       <meta-data
           android:name="android.appwidget.provider"
           android:resource="@xml/sketch_widget_info" />
   </receiver>
   ```

2. **Widget-Metadaten `res/xml/sketch_widget_info.xml` anlegen:**
   ```xml
   <?xml version="1.0" encoding="utf-8"?>
   <appwidget-provider xmlns:android="http://schemas.android.com/apk/res/android"
       android:minWidth="140dp"
       android:minHeight="140dp"
       android:targetCellWidth="2"
       android:targetCellHeight="2"
       android:updatePeriodMillis="0"
       android:resizeMode="horizontal|vertical"
       android:widgetCategory="home_screen" />
   ```
   *(Updates werden ereignisbasiert nach FCM-Data-Push / App-Sync via `home_widget` ausgelöst.)*

3. **Optional: Migration auf Jetpack Glance:**
   - In `client/android/app/build.gradle.kts` Compose + `androidx.glance:glance-appwidget` hinzufügen.
   - `SketchWidgetReceiver` von `GlanceAppWidgetReceiver` erben lassen.
   - Bilddateien vor dem Laden als `Bitmap` per `BitmapFactory.Options.inSampleSize` begrenzen, um `TransactionTooLargeException` bei `RemoteViews` zu vermeiden.

4. **Hintergrund-Sync (FCM Data-Only Push / WorkManager):**
   - Ein FCM-Data-Push weckt einen Hintergrund-Worker, der das verschlüsselte Envelope abruft, lokal mit dem Android-Keystore-gesicherten Key entschlüsselt und das Widget aktualisiert.
   - Doze-Mode und OEM-Akkuoptimierungen (Samsung, Xiaomi, OnePlus) können Hintergrund-Updates verzögern; ein manueller Sync-Button im Widget/in der App bleibt als Fallback wichtig.
