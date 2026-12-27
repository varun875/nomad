<div align="center">

<img src="assets/icon/app_icon.png" width="96" alt="Nomad app icon">

# Nomad

**An offline-first AI assistant for Android. Runs on your phone. Not in a datacenter.**

[![Release](https://img.shields.io/github/v/release/varun875/nomad?display_name=tag&logo=github)](https://github.com/varun875/nomad/releases)
[![Build APK](https://img.shields.io/github/actions/workflow/status/varun875/nomad/build.yml?branch=master&logo=githubactions&logoColor=white&label=CI)](https://github.com/varun875/nomad/actions/workflows/build.yml)
[![License](https://img.shields.io/github/license/varun875/nomad)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-Android-3DDC84?logo=android&logoColor=white)](https://github.com/varun875/nomad/releases)
[![Flutter](https://img.shields.io/badge/made%20with-Flutter-02569B?logo=flutter&logoColor=white)](https://flutter.dev)

</div>

> **Derived from [Finn Technologies Flux](https://github.com/Finn-Technologies/flux)** — Nomad builds on Flux's offline-first architecture, retaining its llamadart engine, vision pipeline, and agentic search while adding P-core-aware threading, lazy vision loading, and low-RAM hardening for 4–6 GB devices.

Nomad runs quantized LLMs directly on your device using llamadart (llama.cpp bindings). No account, no cloud inference, no telemetry. When web search is on, Nomad can look something up and answer from live results.

Published releases are Android APKs. The same repository also builds a desktop app, including Windows CUDA.

## Why Nomad

| | |
|---|---|
| 🧠 **Local LLM chat** | Streaming responses from models that live on your device |
| 👁 **Vision** | Attach an image on Lite, Steady, or Pro. Smart is text only |
| 🌐 **Agentic web search** | DuckDuckGo by default, or TinyFish, self-hosted SearXNG, or Brave (BYOK) |
| 🎙 **Nomad Voice** | On-device Moonshine and Kokoro by default, with real turn-taking |
| 🛠 **App builder** | Describe a mini-app; the selected model writes, previews, and saves it |
| 🌍 **Localized** | Full UI in English, Spanish, French, German, Italian, Chinese |
| 📱 **Low-RAM first** | Engineered for 3–6 GB phones, not just flagships |

## Models

Four tiers, downloaded straight from Hugging Face inside the app via the public CDN (no token needed).

| Model | Base | Size | RAM | What it's good at |
|-------|------|------|-----|-------------------|
| **Nomad Lite** | Qwen 3.5 0.8B | 533 MB | 3 GB+ | Vision-capable, ultra-fast |
| **Nomad Steady** | Liquid Fusion VL 2B | 1.0 GB | 4 GB+ | Vision and tool use |
| **Nomad Smart** | Nanbeige 4.3 3B | 2.6 GB | 7 GB+ | Text chat and reasoning |
| **Nomad Pro** | Ternary Bonsai 2.5 27B | 7.1 GB | 16 GB | Vision, coding, and tool use |

Nomad itself uses a smaller context window than a model's advertised maximum: about 1536–4096 tokens on phones, and up to 8192 on desktop.

Steady downloads `Liquid-Fusion-VL-2B-Q4_K_M.gguf` (1,099,628,224 bytes) and its vision projector from [adriandj3/Liquid-Fusion-VL-2B](https://huggingface.co/adriandj3/Liquid-Fusion-VL-2B). That file is a community fusion of Liquid AI LFM3-1.7B and LFM3-VL-2B. Chat attachments are images. The published v0.3.0 APK still ships the earlier LFM3-VL-2B Steady weights. A phone that already has those weights keeps them after this catalog change, and Models shows an Update action for Liquid Fusion VL 2B. The harness and Liquid Fusion catalog on `master` are also newer than that APK.

## Install

Grab the latest arm64-v8a APK from [Releases](https://github.com/varun875/nomad/releases) and sideload it (`adb install -r app-arm64-v8a-release.apk`, or open it on your phone). The published APK is signed with the project's release keystore, so it upgrades an earlier release-signed install.

<details>
<summary><strong>Build from source</strong></summary>

```sh
git clone https://github.com/varun875/nomad.git
cd nomad
flutter pub get
flutter run   # on a connected device
flutter build apk --release --split-per-abi --target-platform android-arm64
```

A release build uses `android/key.properties` and a personal keystore when those files are present. Both are gitignored. Without them, Gradle signs with the debug key, and that APK cannot upgrade a release-signed install:

```sh
keytool -genkey -v -keystore android/app/nomad-release.jks -keyalg RSA \
  -keysize 2048 -validity 10000 -alias nomad
```

Create `android/key.properties` with `storePassword`, `keyPassword`,
`keyAlias=nomad`, and `storeFile=nomad-release.jks`. Losing the keystore means
existing installs can never be updated, so back it up.

Every push to `master` runs tests and builds the arm64 release APK via GitHub
Actions ([latest runs](https://github.com/varun875/nomad/actions)); tag pushes
draft a release with that APK attached. When the release signing secrets are
set, CI signs the APK with the project keystore. Without those secrets, the
build falls back to the debug key.

</details>

## Highlights

<details>
<summary><strong>Nomad Voice</strong></summary>

Tap **Nomad Voice** in the chat composer. Nomad shows its listening, processing, thinking, and speaking state, streams short spoken answers, and listens for a follow-up only after playback finishes. Tap the middle button to interrupt, **Pause voice** to pause, or **End voice** / **Type instead** to return to typing. Leaving the app or the screen closes the microphone; it does not silently restart on resume.

For the Android system shortcut, use **Settings → Digital Assistant** to select Nomad, then invoke your device's assistant gesture/button. Cold starts and repeated invocations use the same voice session. Complete onboarding first and grant microphone access when prompted. This is an explicitly invoked assistant, not an always-on wake-word listener.

- Questions use your selected downloaded model and are saved in conversation history. Enable **Web search** in the voice panel when you want the model to look up current information.
- Common English phone commands work without a model: "open YouTube", "set a timer for ten minutes", "set an alarm for 7:30 AM", "navigate to the nearest pharmacy", "open Wi-Fi settings", "call 555 123 4567", "text 555 123 4567 saying I'm running late", "play music", "turn it up", "mute", "how much battery do I have?", "open example.com", and "what time is it?". The same commands work when typed, and the model can request any of them through the `phone_action` tool for other phrasings.
- Timers/alarms open the device's Clock app with the requested details; calls open the dialer, texts open Messages with the number and body filled in, and settings commands open the relevant controls rather than claiming to toggle restricted Android settings. Media and volume commands send standard playback keys and change only the media stream, which some players or devices may ignore while Do Not Disturb is active.
- On-device voice is on by default. Moonshine listens and Kokoro speaks, both in English, and the words show up while you talk. The first use downloads those voice files. Turn **On-device voice** off in Settings to use the phone's system speech recognizer and system TTS voice instead.
- Permission, missing-provider, language, network, model, and playback errors have visible recovery controls. Voice uses temporary audio focus and never changes alarm, ringtone, or notification volume.

Automated tests exercise late recognition results, interruption, playback completion, permission recovery, navigation, and assistant launches. A real Android device is still needed to verify microphone acoustics, OEM assistant gestures, Bluetooth routing, and the device's recognition/Clock apps.

</details>

<details>
<summary><strong>Agentic web search</strong></summary>

Toggle the globe icon and Nomad can search. A skill switch that is off stays off. For an enabled tool, the wording of the message decides whether that tool is offered on the turn, and the model can then call it. Tool status shows as chips beside the reply. The bubble, saved history, and spoken answer keep the prose.

Search backends, highest priority first:

- **Brave Search API** — optional bring-your-own key in Settings; no API key is ever bundled in the APK
- **SearXNG** — self-host an instance, point Nomad at your URL (LAN instances like `http://192.168.1.10:8888` work. This build targets Android 16, and LAN access uses the internet permission. The manifest also declares `ACCESS_LOCAL_NETWORK` for a later Android 17 target.)
- **TinyFish** — used when a Monid key is saved in Settings
- **DuckDuckGo** — zero-config HTML scraper, and the default when no key or SearXNG URL is saved

When search is off, downloaded-model text inference runs locally. On-device voice stays on the phone after its first download. The system speech provider, if selected, may still require a connection.

</details>

<details>
<summary><strong>Built for 4 GB phones</strong></summary>

Smooth at the low end, not just on flagships: Nomad counts cores within 90% of the fastest core as performance cores. Decode uses 2 threads when there is 1 performance core, 4 threads when there are 2, and otherwise the performance-core count, capped at 8. Prompt reading uses every core, up to 16. The same rule runs on Snapdragon, MediaTek, and other Android chips. Decode stays on that smaller thread count because spilling onto slower cores can slow the reply, and on some MediaTek phones it can collapse throughput. Nomad sets the thread count and leaves core placement to the operating system. If Android does not expose core frequencies, Nomad falls back to a processor-count estimate that leaves headroom for the UI. Flash attention and a quantized KV cache cut RAM, vision loads on demand on phones with 8 GB RAM or less, streaming UI updates are throttled, and model loads are serialized to prevent native OOM spikes.

Phones with 4 GB RAM or less load models on demand rather than preloading them at startup. Onboarding shows the full lineup and pre-selects the highest model that fits the phone's RAM. The Models catalog stays visible, and the low-memory runtime rejects incompatible or oversized models without deleting their downloads.

- Android free-memory checks reserve 512 MiB beyond the model file size and 256 MiB beyond an additional vision projector. These are conservative estimates, not measured peak-memory guarantees.
- On a low-memory phone, vision takes one image at a time, with gallery inputs resized to at most 512 x 512. On phones with 6 GB RAM or less, the projector is released after a response, cancellation, or generation error, while the text model stays available.
- Model loads and disposal are serialized. A second response cannot race the current native decode. Backgrounding a low-memory phone or receiving a memory-pressure signal requests release once inference is idle.
- The image cache is capped at 24 MiB / 50 entries on low-memory phones, parsed-reply caches have a source-text budget, and streaming UI updates are coalesced to at most 10 per second during generation.

Real-device validation is still required: profile sustained chat, image requests, model switches, and background/resume on a 4 GB Android device. Use `adb shell dumpsys meminfo com.varun.nomad` alongside Flutter profile-mode frame timings; do not infer crash-free operation or tokens/second from desktop unit tests.

</details>

<details>
<summary><strong>Context management & long responses</strong></summary>

Nomad proactively monitors its context window. When it hits 70% capacity, older conversation turns are automatically summarized into a compact history. Text streams in live as it's generated. On desktop, and on phones with more than 8 GB RAM, a reply that looks cut off can continue from where it left off. On Android phones with 8 GB RAM or less, Nomad keeps the text already on screen.

</details>

<details>
<summary><strong>Nomad Code Server (desktop)</strong></summary>

Nomad's desktop app stores downloaded models in `Documents/Nomad/models`, which can also be served to coding tools through the standalone OpenAI-compatible API in [`server/`](server/README.md). Set `NOMAD_API_KEY`, start the server with Dart, and point OpenCode or another harness at `http://127.0.0.1:8787/v1`, using that key as the provider API key. The server exposes downloaded models through `/v1/models` and text chat through `/v1/chat/completions`.

</details>

<details>
<summary><strong>Architecture</strong></summary>

```
lib/
├── main.dart                    # Entry point, GoRouter, service bootstrap
├── core/
│   ├── constants/               # AppVersion, etc.
│   ├── models/                  # Model & conversation data structures
│   ├── services/
│   │   ├── inference_service.dart   # llama.cpp streaming inference, threading
│   │   ├── assistant_harness.dart   # Tool loop, chips, budgets, and Stop
│   │   ├── tool_router.dart         # Which tools a chat turn may offer
│   │   ├── model_service.dart       # Model catalog and download URLs
│   │   ├── search_service.dart      # DuckDuckGo, TinyFish, SearXNG, Brave
│   │   ├── performance_service.dart # Device-tier detection for effects/perf
│   │   ├── memory_service.dart      # Local recall store
│   │   ├── desktop_gpu_service.dart # Windows Vulkan default and optional CUDA
│   │   ├── voice_session_controller.dart # Voice turn-taking, cancellation, recovery
│   │   ├── assistant_platform_service.dart # Android launches and phone actions
│   │   ├── phone_actions.dart       # Device actions shared by voice and chat
│   │   ├── moonshine_speech_input.dart # On-device English listener
│   │   ├── kokoro_speech_output.dart   # On-device English speaker
│   │   ├── speech_input_service.dart # System speech-recognition adapter
│   │   └── tts_service.dart         # Locale-aware, cancellable spoken replies
│   ├── providers/               # Riverpod state (downloads, models, chats)
│   ├── theme/                   # NomadColors, light/dark themes (Instrument Sans)
│   └── widgets/                 # Shared UI, tier-aware animations
├── features/
│   ├── onboarding/              # Welcome flow + model selection
│   ├── chat/                    # Main chat, streaming, voice live mode
│   ├── code/                    # Local code editor and model help
│   ├── models/                  # Download library + storage info
│   ├── creations/               # App builder gallery and preview
│   ├── skills/                  # Tools & agent registry
│   ├── you/                     # Personalization
│   └── settings/                # Cache, search keys, voice, about, version
└── l10n/                        # ARB + generated Dart (6 languages)
assets/
├── images/                      # SVG icons
└── icon/                        # App icon (PNG)
```

| Layer       | Choice                          |
|-------------|---------------------------------|
| Framework   | Flutter 3.x                     |
| State       | Riverpod 2.x                    |
| Routing     | go_router                       |
| Local DB    | Hive + SharedPreferences        |
| AI Engine   | llama.cpp via llamadart         |
| Downloads   | background_downloader           |
| Search      | DuckDuckGo / TinyFish / SearXNG / Brave (BYOK) |
| Voice       | Moonshine + Kokoro, or the system voice |
| WebView     | webview_flutter, plus WebView2 on Windows |
| Fonts       | Instrument Sans (Google Fonts)  |
| Icons       | Custom SVGs + Material Symbols  |

</details>

## Privacy

- **No account** — download and start using immediately
- **Local inference** — model inference runs locally via llama.cpp
- **No telemetry** — zero analytics, zero tracking
- **Offline text chat** — downloaded-model text chat works without internet. Web search may send requests over the network. On-device voice downloads Moonshine and Kokoro on first use, then stays on the phone. The system speech provider, if selected, may also use the network.

## What's new in v0.3.0

The published APK is still v0.3.0. `master` also has Liquid Fusion VL 2B for Steady, and the chat harness that keeps tool status out of the reply.

- **On-device voice.** Moonshine listens and Kokoro speaks on the phone, and the words show up while you talk.
- **Chat speed.** The tok/s number counts the reply after the first word, so the wait while the model reads your prompt is left out.
- **Desktop CUDA.** Nomad can use an NVIDIA GPU, fits the model to free VRAM, and falls back to Vulkan or the CPU if CUDA cannot load.
- **Android system bars.** The app draws edge to edge for gesture navigation and for the three button bar.
- **Stop.** Stop cancels the model, including while it is still reading the prompt.
- **Downloads.** Android 14 no longer kills a model download as soon as it starts.
- **Nomad Smart.** Smart is Nanbeige 4.3 3B. It is text only.

## On master after v0.3.0

- **Nomad Steady.** Steady now downloads Liquid Fusion VL 2B. A phone with the earlier LFM3-VL-2B files can keep chatting offline, and Models offers an Update for the new weights.
- **Chat harness.** Tool chips stay beside the reply. Saved history and spoken answers keep the prose. Stop cancels a turn while a tool is running.

## License

[MIT](LICENSE) — derived from [Finn Technologies Flux](https://github.com/Finn-Technologies/flux).
