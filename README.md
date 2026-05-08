# Bud — Offline AI

Private, on-device AI for iOS and Android. No cloud. No subscriptions. Nothing leaves your phone.

## Install

| Platform | Download |
|----------|----------|
| iOS (IPA) | [Bud-v1.0.3.ipa](https://github.com/KlyneChrysler/bud-prod/releases/latest/download/Bud-v1.0.3.ipa) |
| Android (APK) | [Bud-v1.0.3.apk](https://github.com/KlyneChrysler/bud-prod/releases/latest/download/Bud-v1.0.3.apk) |

**iOS:** Sideload with [AltStore](https://altstore.io) or [Sideloadly](https://sideloadly.io).  
**Android:** Enable "Install from unknown sources" and open the APK.

## What it does

- Runs GGUF models fully on-device via llama.cpp — no internet needed after download
- 20+ AI personas across productivity, code, education, healthcare, and lifestyle
- Built-in model browser — download any GGUF from Hugging Face directly in-app
- Chat history stored locally (SQLite)
- Metal GPU acceleration on iOS, voice mode, document scanning, audio classification
- Device tools (calendar, contacts, reminders, web search) via The Bud persona

## Models

8 curated models available in-app, from 500 MB to 2.2 GB. Any GGUF from Hugging Face also works — paste the repo ID or browse the built-in catalog.

## Build

```bash
git clone https://github.com/KlyneChrysler/bud-prod.git
cd bud-prod
flutter pub get
flutter run
```

Requires Flutter 3.x, Xcode 15+, iOS 13+.

## License

MIT
