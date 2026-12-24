# Campus Royale AR

A `$0`, standalone outdoor **real-life campus Battle Royale** built with **Flutter**, **OpenStreetMap dark tactical radar (`flutter_map` — zero API key)**, **on-device TFLite person detection (`EfficientDet-Lite0 INT8`)**, **10 procedural gunshot/reload/UI sound effects**, **Hold-to-Revive HUD**, and a **live browser Referee / Spectator Dashboard**.

## Download APK (Android ARM64)
Grab the latest **`CampusRoyale_v1.1.0_arm64.apk`** (`44.7 MB`) from the **[Releases](https://github.com/rizunoteshelf-oss/campus-royale-ar/releases)** page.

## Features
- **`$0` Dark Tactical Radar (`flutter_map` + OpenStreetMap):** Zero API key, real streets & buildings, shrinking **Blue Zone**, white safe ring, red safety exclusion polygons, compass bearing cone, green loot crates, and red/gold airdrops.
- **On-Device ML Person Detection (`EfficientDet-Lite0 INT8`, Apache 2.0):** Throttled `~5 Hz` detection on live CameraX frames with real-time bounding boxes (`CYAN` = spotted, `YELLOW` = crosshair lock, `RED` = head zone).
- **Weapons, Recoil, Audio & Haptics:** 4 weapons (`M416 Tactical`, `UMP-45 Pulse`, `Kar98k Recon`, `S12K Breacher`), muzzle flash, recoil shake, headshot hit markers, directional incoming damage arc, **10 bundled WAV SFX**, and a top-bar mute toggle.
- **BGMI-Inspired Gameplay Loop:** Knockdown + **Hold-to-Revive HUD button** (`6m`), Medkits, Level 2/3 Armor, Airdrop crates, 1-tap tactical pings, Kill Feed, Mock-GPS + `25 km/h` speed-cap anti-cheat, and offline AI bots for instant solo testing.
- **Live Referee / Spectator Web Dashboard (`spectator-web/index.html`):** Zero-build-step `$0` static page running immediately in animated **DEMO MODE**, or paste a free Firebase RTDB URL + room code for live match telemetry.

## Run From Source
```bash
cd app
flutter pub get
flutter analyze
flutter test
flutter build apk --release --target-platform android-arm64
```
