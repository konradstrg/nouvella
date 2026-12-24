# Android Home-Screen Widget

Das Android-Home-Screen-Widget ist vollständig eingebunden und funktioniert ohne Google-/Firebase-Account:

- **Provider:** `kotlin/de/konradstrg/nouvella/widget/SketchWidgetReceiver.kt`
- **Layout, Farben & Drawables:** `res/layout/sketch_widget_layout.xml`, `res/values/colors.xml`, `res/values-night/colors.xml`, `res/drawable/widget_*.xml`
- **Widget-Metadaten:** `res/xml/sketch_widget_info.xml` (`2×2` Standardgröße, skalierbar, periodisches OS-Update alle 30 min)
- **Manifest:** `AndroidManifest.xml` registriert `SketchWidgetReceiver` und `HomeWidgetBackgroundReceiver` (WorkManager via `home_widget`).

## Funktionsweise

1. **Vordergrund & App-Resume:** Bei geöffneter App liefert Supabase Realtime sofortige Updates; beim Start und Zurückkehren in die App werden automatisch alle Kreise synchronisiert.
2. **Automatischer Hintergrund-Sync (~30 min):** Bei periodischen `onUpdate`-Aufrufen des Launchers stößt `SketchWidgetReceiver` (mit Cooldown-Schutz) den Headless-Sync (`widgetBackgroundCallback`) an, entschlüsselt neue Skizzen lokal und aktualisiert das Widget.
3. **Manueller Refresh:** Ein Tipp auf das Aktualisieren-Symbol oben rechts im Widget startet denselben Hintergrund-Sync sofort, ohne die App zu öffnen.
