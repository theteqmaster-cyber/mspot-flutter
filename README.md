# MSpot Native (Flutter)

Offline-first local Wi-Fi music streaming, smart-cache, and **QLinker** recommendation companion for **Mphatic Gateway**.

## Highlights
- **Smart Playback Queue & Offline Cache (`lib/playback_queue_controller.dart`)** — deterministic queue management, persistent play state, and local audio caching via SQLite.
- **QLinker & Top-10 Analytics Engines (`lib/qlinker_engine.dart`, `lib/qlinker_screen.dart`, `lib/top10_engine.dart`)** — smart flow recommendations and local listening analytics.
- **QR Gateway Pairing & Feedback (`lib/qr_scan_screen.dart`, `lib/review_screen.dart`, `lib/review_service.dart`)** — instant Gateway pairing and in-app bug/rating reviews.

## Build & Test
```bash
flutter pub get
flutter test
flutter build apk --release
```

---

*Built by **Mphathisi Ndlovu** (`Teqmaster` / `Mphatic`) under **M.P.A.S** · [mphathisi.com](https://mphathisi.com) · [iDevMight29K](https://idevmight29k.vercel.app) · [@theteqmaster-cyber](https://github.com/theteqmaster-cyber)*
