# Bud — Offline AI Chat

A private, on-device AI assistant for iOS. No cloud, no subscriptions, no data leaving your phone.

---

## Download

| Platform | Link |
|----------|------|
| iOS (IPA) | [Bud-v1.0.0.ipa](https://github.com/KlyneChrysler/Bud/releases/download/v1.0.0/Bud-v1.0.0.ipa) |

> **iOS installation:** Use [AltStore](https://altstore.io) or [Sideloadly](https://sideloadly.io) to sideload the IPA onto your device.

---

## Features

- **Fully offline** — runs GGUF models on-device via llama.cpp. No internet required after setup.
- **20+ AI personas** — chat with specialized buds across Productivity, Technical, Education, Lifestyle, and Healthcare categories.
- **Model library** — browse and download models from Hugging Face directly in-app. Supports any GGUF file.
- **No guardrails** — every bud gives direct, unrestricted answers.
- **Chat history** — persistent conversations stored locally with SQLite.
- **CoreML support** — native Apple Neural Engine acceleration for compatible models.
- **The Bud** — a personal assistant with live device access: calendar, contacts, reminders, and web search.
- **Dark/light mode** — adaptive UI with per-bud accent colors.

---

## Bud Personas

| Category | Buds |
|----------|------|
| Productivity | Writer, Analyst, Business Advisor |
| Technical | Code Buddy, DevOps Helper |
| Education | Tutor, Math Wizard, Language Tutor |
| Lifestyle | Chef, Fitness Coach, Wellness Guide, Travel Planner |
| Healthcare | ICU Nurse, Pediatric Nurse, ER Nurse, Oncology Nurse, Mental Health Nurse, L&D Nurse, Surgical Nurse, Community Health Nurse |
| Personal | The Bud (device-aware assistant) |

---

## Supported Models

Any GGUF model from Hugging Face. Recommended starting points:

- **Llama-3.2-1B** — fast, runs on all devices (~800 MB)
- **Llama-3.2-3B** — better quality, needs ~2 GB RAM
- **Qwen2.5-7B** — high quality, needs ~5 GB RAM
- **Phi-4-mini** — excellent reasoning at 3B size

The app downloads the Q4_K_M quantization automatically when you tap a model.

---

## Build from Source

**Requirements:**
- Flutter 3.x
- Xcode 15+
- iOS 16+ device or simulator

```bash
git clone https://github.com/KlyneChrysler/Bud.git
cd Bud
flutter pub get
flutter run
```

For a release build:

```bash
flutter build ios --release
```

---

## Architecture

```
lib/
├── app/          # Constants, colors, bud catalog, Supabase config
├── models/       # BudPersona, LocalModel, ChatMessage
├── screens/      # ChatScreen, ModelsScreen, BudsScreen, SettingsScreen
├── services/     # LlmService, CoreMLService, BudRepository, ModelDownloader
├── state/        # ChatState, ModelsState, BudsState, SettingsState
└── widgets/      # GradientScaffold, FloatingCard, shared components
```

- **Inference:** llama.cpp via `flutter_llama_cpp` (GGUF), CoreML via `swift_coreml_transformers`
- **Storage:** SQLite for chat history, JSON for model metadata, SharedPreferences for settings
- **Catalog:** Supabase for live bud catalog sync; local fallback when offline
- **UI:** Flutter + Provider state management, Google Fonts (Poppins), HugeIcons

---

## License

MIT
