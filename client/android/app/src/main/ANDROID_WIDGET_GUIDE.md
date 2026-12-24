# Android Home-Screen Widget (aktiv & einsatzbereit)

Das Android-Home-Screen-Widget ist vollständig verdrahtet und benötigt **keinen Google-/Firebase-Account**:

- **Provider:** `kotlin/de/konradstrg/nouvella/widget/SketchWidgetReceiver.kt`
- **Layout & Drawables:** `res/layout/sketch_widget_layout.xml`, `res/drawable/widget_background.xml`, `res/drawable/widget_canvas_bg.xml`, `res/drawable/widget_refresh_bg.xml`, `res/drawable/ic_widget_refresh.xml`
- **Widget-Metadaten:** `res/xml/sketch_widget_info.xml` (`2×2` Standardgröße, skalierbar, periodisches OS-Update alle 30 min)
- **Manifest:** `AndroidManifest.xml` registriert `SketchWidgetReceiver` und `HomeWidgetBackgroundReceiver` (Hintergrund-Sync über WorkManager via `home_widget` ≥ 0.11).

## Funktionsweise

1. **Sofort-Sync im Vordergrund & bei App-Resume:** Solange die App offen ist, sorgt Supabase Realtime für sofortige Updates; beim Start und Zurückkehren in die App werden automatisch alle Kreise synchronisiert.
2. **Automatischer Hintergrund-Sync (ca. alle 30 min):** Bei jedem periodischen `onUpdate` des Launchers stößt `SketchWidgetReceiver` (mit Cooldown-Schutz gegen Endlosschleifen) den Headless-WorkManager-Sync (`widgetBackgroundCallback`) an, holt neue Skizzen ab, entschlüsselt sie lokal und aktualisiert das Widget – komplett ohne Firebase/FCM.
3. **Manueller Refresh auf dem Home-Screen:** Ein Tipp auf das Aktualisieren-Symbol oben rechts im Widget startet denselben Hintergrund-Sync sofort, ohne die App zu öffnen.
