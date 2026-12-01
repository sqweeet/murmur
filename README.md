<p align="center">
  <img src="docs/icon.png" width="128" alt="Murmur icon">
</p>

<h1 align="center">Murmur</h1>

<p align="center">
  Local, private push-to-talk dictation for macOS.<br>
  Hold a key, speak, let go — the text lands wherever your cursor is.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black.svg" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-required-black.svg" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-6-orange.svg" alt="Swift 6">
</p>

<p align="center">
  <img src="docs/hero.jpg" width="784" alt="Murmur dictating into a notes window: the dark Liquid Glass pill at the bottom shows the live waveform with ✕ and ✓">
</p>

Murmur is a free, open-source alternative to Wispr Flow. Speech recognition runs entirely on your Mac's Neural Engine — no cloud, no account, no subscription, and no audio ever leaves the machine.

[Русская версия →](README.ru.md)

## Features

- **Push-to-talk.** Hold <kbd>Fn</kbd> + <kbd>⌥</kbd>, speak, release — the text is pasted into the focused app.
- **Hands-free mode.** Double-tap the hotkey to keep listening; tap once (or click ✓) to finish, <kbd>Esc</kbd> or ✕ to cancel.
- **Fast on-device models.** Parakeet transcribes 15 seconds of speech in ~0.13 s on an M5. Whisper and Apple's built-in dictation are available too — download several and switch any time.
- **Russian, English and 20+ European languages.** Mixed Russian/English speech keeps English terms in Latin ("pull request", "TypeScript").
- **Liquid Glass pill.** Always on screen, never steals focus. Drag it to any screen edge: it lies horizontally at the top/bottom and vertically on the sides. In hands-free mode ✕ and ✓ split off as glass drops.
- **Four waveform styles:** bars, wave, dots, spindle.
- **Microphone picker.** Bluetooth mics (AirPods) are opened only while recording, so your headphones aren't stuck in low-quality call mode.
- **Polite pasting.** Your clipboard is restored afterwards, and the dictated text is marked transient so clipboard managers skip it.
- **Custom vocabulary** for names and jargon (Whisper), recent transcripts in the menu, sounds, launch at login.

## Requirements

- Apple Silicon Mac, macOS 14 or later (the Liquid Glass look needs macOS 26+)
- Xcode Command Line Tools with Swift 6 — the full Xcode app is **not** required

## Install

```bash
git clone https://github.com/sqweeet/murmur.git
cd murmur
./scripts/build.sh --install
```

This builds `Murmur.app`, copies it to `~/Applications` and launches it. On first launch:

1. Allow **Accessibility** (System Settings → Privacy & Security → Accessibility) — needed for the global hotkey and for pasting.
2. Allow **Microphone** when asked.
3. The default model (Parakeet Ultra, ~630 MB) downloads in the background; progress is shown in the pill and next to the menu bar icon.

> **Code signing.** The build script signs the app with a local self-signed certificate kept in its own keychain file at `~/Library/Application Support/Murmur/Signing` (your login keychain is not touched). Because the signature stays the same between builds, macOS keeps the Accessibility and Microphone permissions when you rebuild.

## Usage

| Action | How |
|---|---|
| Dictate | Hold <kbd>Fn</kbd> + <kbd>⌥</kbd>, speak, release |
| Hands-free | Double-tap the hotkey, then tap once or click ✓ to finish |
| Cancel | <kbd>Esc</kbd> or ✕ |
| Move the pill | Drag it to any screen edge |
| Settings | Menu bar icon, or right-click the pill |

The hotkey can be changed to <kbd>Fn</kbd> alone, right <kbd>⌥</kbd> or right <kbd>⌘</kbd>. If you use <kbd>Fn</kbd> alone, set *System Settings → Keyboard → Press 🌐 key to* → *Do Nothing*.

## Models

| Model | Size | 15 s of speech on M5 | Notes |
|---|---|---|---|
| **Parakeet Ultra** (default) | 630 MB | 0.13 s | Fastest and most accurate |
| Parakeet Redux | 220 MB | 0.3 s | Small and fast, slightly less accurate |
| Whisper Large v3 Turbo | 630 MB | 1.0 s | Very accurate, supports the custom vocabulary |
| Whisper Small | 220 MB | 0.9 s | Small, lower accuracy |
| Apple Dictation | built in | 0.3 s | No download; no punctuation for Russian (macOS 26+) |

Models are downloaded on first use into `~/Library/Application Support/Murmur/Models` and can be removed from the menu.

## Privacy

- Audio is captured only while you hold the hotkey (or in hands-free mode) and is kept in memory only until it's transcribed.
- Recognition runs locally. The only network access is downloading model files from Hugging Face the first time you pick a model.
- No analytics, no telemetry, no accounts.

## How it works

| File | What it does |
|---|---|
| `HotkeyMonitor.swift` | Global hotkey via a `CGEvent` tap on its own thread (hold / double-tap / Esc) |
| `AudioRecorder.swift` | Microphone capture with `AVCaptureSession`, converted to 16 kHz mono |
| `Engines.swift` | Speech engines: WhisperKit, FluidAudio (Parakeet) and Apple `SpeechAnalyzer` |
| `Overlay.swift` | The Liquid Glass pill: SwiftUI in a non-activating `NSPanel`, docking and dragging |
| `Paster.swift` | Clipboard + ⌘V insertion and clean-up of Whisper hallucinations |
| `AppController.swift` | State machine, menu bar menu, model loading |

## Development

```bash
swift build -c release                     # compile only
./scripts/build.sh                         # build build/Murmur.app
./scripts/build.sh --install               # build, install to ~/Applications and relaunch
```

Developer flags (run the binary inside the bundle):

```bash
build/Murmur.app/Contents/MacOS/Murmur --showcase                  # every pill state on live Liquid Glass
build/Murmur.app/Contents/MacOS/Murmur --transcribe speech.wav --model whisper-turbo
open -n build/Murmur.app --args --mic-test 2 --out /tmp/mic.txt    # capture check, numbers only
MURMUR_SLOWMO=5 build/Murmur.app/Contents/MacOS/Murmur --showcase  # slow-motion animations
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for more.

## Troubleshooting

- **Murmur is enabled in Accessibility but the hotkey does nothing.** The permission is tied to the app's signature; an old entry can go stale. Remove Murmur from the list with "−" (or run `tccutil reset Accessibility dev.murmur.app`) and enable it again.
- **Two apps react to <kbd>Fn</kbd> + <kbd>⌥</kbd>.** Quit Wispr Flow or any other dictation app using the same shortcut, or pick another hotkey in the menu.
- **Music in AirPods gets worse while dictating.** That happens only when the AirPods themselves are the microphone (Bluetooth call mode). Pick the Mac's built-in mic in *Microphone*.

## Acknowledgements

- [WhisperKit](https://github.com/argmaxinc/WhisperKit) by Argmax (MIT) and OpenAI's [Whisper](https://github.com/openai/whisper) models
- [FluidAudio](https://github.com/FluidInference/FluidAudio) by Fluid Inference (Apache 2.0) and NVIDIA's [Parakeet](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) models — see each model card for its license

## License

[MIT](LICENSE)
