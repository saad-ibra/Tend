# Tend

An experimental Flutter project where I'm checking out possibilities around calm habit tracking paired with 100% on-device AI and local speech tools.

* **Repository:** [https://github.com/saad-ibra/Tend](https://github.com/saad-ibra/Tend)

## What I'm Exploring Here
- **Habit & Mood Tracking:** Daily rhythms, 7-day progress views, mood/energy check-ins, and a calendar ledger.
- **On-Device Speech-to-Text:** Fast local transcription using Moonshine v2 Base (`sherpa_onnx`) and optional `whisper.cpp` with live audio waveforms and Send-while-recording UX.
- **On-Device Local LLMs:** Running quantized `Q4_K_M` GGUF models (`llama.cpp` via C++ FFI) for habit coaching and optional transcript cleanup, plus an in-app model downloader (`SmolLM2`, `Qwen3`, `Gemma 3`, `Llama 3.2`) in Profile.
- **Local Privacy Setup:** Voice audio, transcripts, and habit conversations stay on the device; network access is used only when downloading model weights in Profile.

> Built to test what's possible locally on mobile hardware (`arm64-v8a`).
