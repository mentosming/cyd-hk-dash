# HK CarDash — Android (Phase 1B)

Native Kotlin + Jetpack Compose + Jetpack Glance Android companion slice for **HK CarDash**, licensed under **MIT** (consistent with `ios-app/`).

## Scope of First Android Slice

- **Today Home Screen (Jetpack Compose)** styled with the approved warm off-white, dark ink, traffic blue, and vermilion bus card palette, featuring an original lightweight Compose vector double-decker bus illustration (no third-party logos or static UI mockups).
- **Live KMB ETA via official DATA.GOV.HK Open Data APIs**:
  - Route directory: `https://data.etabus.gov.hk/v1/transport/kmb/route/`
  - Route stop list: `https://data.etabus.gov.hk/v1/transport/kmb/route-stop/{route}/{outbound|inbound}/{service_type}`
  - Stop metadata: `https://data.etabus.gov.hk/v1/transport/kmb/stop/{stop_id}`
  - Live ETA: `https://data.etabus.gov.hk/v1/transport/kmb/eta/{stop_id}/{route}/{service_type}`
  - Filters rows by `dir` (`O`/`I`), `service_type`, and `route`, matching the iOS `TransitService` semantics.
- **Interactive Route / Direction / Service Type / Stop Picker** with DataStore persistence (`KmbPreferencesStore`).
- **Truthful Freshness & Expiry (`EtaEvaluator`)**:
  - Stores absolute arrival timestamps and true fetch timestamps (never freezes stale countdowns).
  - Explicitly surfaces `Loading`, `Live` (`< 90s`), `Stale` (`90s–5m`), `Expired` (`>= 5m` or all cached arrivals departed past the 60s grace window), `TimetableOnly` (`eta: null` scheduled rows), `Empty`, and `UnknownError`.
  - Includes a separate, clearly-labeled in-app `Demo Preview (示範數據 · 非實時)` that is never written to live cache or shown as live.
- **Native Jetpack Glance Home Screen Widget (`KmbEtaGlanceWidget`)**:
  - Registered in the Android widget picker (`KmbEtaWidgetReceiver` + `kmb_eta_widget_info.xml`).
  - Reads the persisted live snapshot from DataStore, evaluates live/stale/expired status truthfully against current time, supports one-tap live refresh (`RefreshKmbWidgetAction`), and deep-links into `MainActivity` via `hkcardash://today/kmb?...`.

Map, BLE hardware bridge, purchases, and additional traffic cards are deferred to subsequent phases.

## SDK & Toolchain Choices

- `applicationId` / `namespace`: `com.kmai.hkcardash`
- `compileSdk = 36` / `targetSdk = 36` (Android 16 — supported by the local Android SDK 36 toolchain and current Play target requirements)
- `minSdk = 26` (Android 8.0 — provides native `java.time` APIs without desugaring overhead, supports adaptive icons and Jetpack Glance, and covers modern active Android devices)
- Gradle Wrapper: `9.4.1`, Android Gradle Plugin: `9.2.1`, Kotlin: `2.2.21`, Jetpack Compose BOM: `2026.02.01`, Jetpack Glance: `1.1.1`
- JVM Bytecode Target: Java 17

## Build & Test

```bash
cd android-app
./gradlew testDebugUnitTest assembleDebug
```
