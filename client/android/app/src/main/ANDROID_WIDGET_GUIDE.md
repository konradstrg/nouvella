# Android Home-Screen Widget (aktiv & einsatzbereit)

Das Android-Home-Screen-Widget ist vollständig verdrahtet und benötigt **keinen Google-/Firebase-Account**:

- **Provider:** `kotlin/de/konradstrg/nouvella/widget/SketchWidgetReceiver.kt`
- **Layout & Drawables:** `res/layout/sketch_widget_layout.xml`, `res/drawable/widget_background.xml`, `res/drawable/widget_caption_bg.xml`, `res/drawable/ic_widget_refresh.xml`
- **Widget-Metadaten:** `res/xml/sketch_widget_info.xml` (`2×2` Standardgröße, skalierbar, periodisches OS-Update alle 30 min)
- **Manifest:** `AndroidManifest.xml` registriert `SketchWidgetReceiver` und `HomeWidgetBackgroundReceiver` (Hintergrund-Sync läuft über WorkManager via `home_widget` ≥ 0.11).

## Funktionsweise

1. **Sicherheitsgrenze:** Nur bereits lokal entschlüsselte Vorschaubilder (max. 512×512 px, sicher heruntergesampelt via `BitmapFactory.Options.inSampleSize`) und Captions werden in `HomeWidgetPreferences` abgelegt. Private E2EE-Schlüssel verlassen niemals den Android Keystore.
2. **Sofort-Sync im Vordergrund:** Solange die App offen ist, sorgt Supabase Realtime (`20260101000003_enable_realtime.sql`) für sofortiges Abrufen, Entschlüsseln und Aktualisieren des Widgets.
3. **Refresh direkt auf dem Home-Screen:** Ein Tipp auf das Aktualisieren-Symbol oben rechts im Widget weckt im Hintergrund `widgetBackgroundCallback` (`client/lib/features/widgets_sync/background_widget_sync.dart`), holt neue Ciphertexte ab, entschlüsselt sie lokal und aktualisiert das Widget – ganz ohne FCM.
4. **Später optional:** Für sofortige Push-Zustellung im Tiefschlaf lässt sich UnifiedPush (FOSS) oder FCM v1 in `supabase/functions/push-notify/index.ts` ergänzen.
