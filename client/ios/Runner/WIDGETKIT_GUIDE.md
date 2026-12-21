# iOS WidgetKit & App Group Setup Guide

Dieses Verzeichnis enthält ein kommentiertes Gerüst (`WidgetKitExtensionStub.swift.example`) für das iOS-Home-Screen-Widget.

## Schritte in Xcode

1. Öffne `client/ios/Runner.xcworkspace` in Xcode.
2. **App Group aktivieren (Runner Target):**
   - Signing & Capabilities -> `+ Capability` -> **App Groups**
   - Gruppe hinzufügen: `group.de.konradstrg.nouvella.widgetsketch` (muss mit `NativeHomeWidgetBridge.iosAppGroupId` übereinstimmen).
3. **Widget Extension Target anlegen:**
   - `File` -> `New` -> `Target` -> **Widget Extension** (ohne Live Activity / Configuration Intent für den Start).
   - Name z. B. `WidgetSketchWidget`, `kind = "WidgetSketchHomeWidget"`.
   - Auch für dieses Target exakt dieselbe **App Group** aktivieren.
4. **Shared Image Container beachten:**
   - `NativeHomeWidgetBridge` schreibt aktuell nach `getApplicationSupportDirectory()`. Für produktive iOS-Widgets muss das entschlüsselte PNG in den **App Group Container** (`FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:)`, z. B. via `home_widget` Datei-Helper) geschrieben werden, da die Widget Extension keinen Zugriff auf den privaten App-Container hat.
5. **Background Refresh & Silent Push:**
   - Aktiviere `Background Modes` -> `Remote notifications` & `Background fetch`.
   - Beachte Apples Strict Limits:
     - **RAM-Limit der Widget Extension (~30 MB):** Bilder vor dem Speichern auf max. ~512×512 px skalieren.
     - **Silent Push Throttling:** iOS drosselt Hintergrund-Pushes (typischerweise wenige pro Stunde und abhängig vom Akkustand). Für zeitnahe Zustellung ggf. eine *Notification Service Extension* evaluieren.
     - **Keychain Accessibility:** `KeychainAccessibility.first_unlock_this_device` verwenden, damit Hintergrund-Updates nach erstem Entsperren entschlüsseln können, Schlüssel aber nicht im unverschlüsselten iCloud-Backup landen.
