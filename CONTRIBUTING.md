# Contributing to Murmur

Thanks for wanting to help! Bug reports, ideas and pull requests are all welcome.

## Getting started

You need an Apple Silicon Mac with the Xcode Command Line Tools (Swift 6). Xcode itself is optional.

```bash
git clone https://github.com/sqweeet/murmur.git
cd murmur
./scripts/build.sh --install
```

The first build downloads the Swift packages (WhisperKit, FluidAudio) and takes a few minutes.

## Project layout

```
Sources/Murmur/        the app
  AppController.swift    state machine (hold / double-tap / hands-free), menu, model loading
  HotkeyMonitor.swift    global hotkey via a CGEvent tap on a dedicated thread
  AudioRecorder.swift    AVCaptureSession capture → 16 kHz mono, input device list
  Engines.swift          WhisperKit, FluidAudio (Parakeet) and Apple SpeechAnalyzer engines
  Overlay.swift          Liquid Glass pill, waveform styles, docking and dragging
  Paster.swift           clipboard + ⌘V insertion, hallucination filter
  Settings.swift         model catalog, hotkeys, persisted settings
  Showcase.swift         `--showcase` gallery of every pill state
  MicTest.swift          `--mic-test` capture diagnostics
Sources/ObjCSupport/   tiny Objective-C helper that turns NSExceptions into Swift errors
scripts/build.sh       builds, signs and optionally installs the app bundle
```

## Handy flags

| Command | Purpose |
|---|---|
| `Murmur --showcase` | Window with every pill state on live Liquid Glass and a fake voice |
| `MURMUR_SLOWMO=5 Murmur --showcase` | Same, with all animations slowed down |
| `MURMUR_HERO=1 Murmur --showcase` | The README cover scene (capture it from the screen at 2×) |
| `MURMUR_FILMSTRIP=1 MURMUR_SLOWMO=4 Murmur --showcase` | Eight staggered copies of one transition, to inspect it frame by frame |
| `Murmur --transcribe file.wav --model parakeet-ultra --lang ru` | Transcribe a file and print timings |
| `open -n Murmur.app --args --mic-test 2 --out report.txt` | Record 2 s and report capture stats (no audio is saved) |

`Murmur` here is `build/Murmur.app/Contents/MacOS/Murmur`. Liquid Glass is only rendered in real on-screen windows, so use `--showcase` rather than image snapshots to check visuals.

## Pull requests

- Keep changes focused; one feature or fix per PR.
- Describe how you tested it (which Mac, which model, which microphone).
- For UI changes, attach a screenshot or short recording of `--showcase`.
- Match the existing style: small types, comments that explain *why*, no force-unwrapping of anything that can fail at runtime.

## Reporting bugs

Please include your macOS version, Mac model, the selected model and microphone, and what you expected vs. what happened. Logs can be collected with:

```bash
log show --predicate 'process == "Murmur"' --last 10m
```
