# Vox — Complete Architecture & Windows Porting Handover

> **Purpose of this document:** Self-contained engineering specification and Windows porting blueprint for **Vox**, a native C++17 / Qt 6 / QML push-to-talk voice dictation app, headless hotkey CLI, warm agent worker daemon, and GPU border-glow overlay. A Codex or Antigravity coding agent on Windows can use this document to recreate the exact feature set, UX, shaders, data schemas, protocols, and test invariants on Windows hardware.

---

## 1. Executive Overview & Measured Performance

### What Vox Does
Vox replaces local heavy dictation daemons (like Superwhisper on macOS) with a zero-local-model, ultra-responsive global hotkey workflow backed by cloud/CLI speech-to-text and LLM formatting:

1. **Instant push-to-talk & toggle dictation:** Hold a dedicated modifier key (on Linux/MacBook: **Right Command** `keycode 134`, unmapped from `SUPER` so holding+clicking doesn't drag windows) to record 16 kHz mono PCM WAV audio; release to silence-check, optionally compress with `ffmpeg`, transcribe/format, copy to clipboard, and auto-paste into the focused app.
2. **Pre-warmed GPU Storm Border Overlay (`vox glow`):** Frameless click-through overlay with a rounded screen-border plasma/lightning shader, integrated top storm cloud + HUD badge (`Listening` / `Transcribing...` / `Completed` / `Error`), connect → orbit → dissolve stop animation, live customization sliders, and live preview toggle.
3. **Flexible 1-stage or 2-stage AI pipeline:**
   - **Stage 1 (Speech-to-Text):** `agy` (Antigravity CLI, combined STT + mode formatting in 1 pass), `openai` (`/v1/audio/transcriptions`), `gemini` (`generativelanguage.googleapis.com/v1beta`), `superwhisper`, or `custom` shell command.
   - **Stage 2 (Post-Processing, optional):** `none`, `gemini`, `agy`, or `codex` (`codex exec`).
4. **Live Model Probing:** Editable model dropdowns in Settings with a **Probe** button that queries `/v1/models` (OpenAI) or `/v1beta/models` (Gemini), filters out incompatible Realtime/TTS/embedding/video models, and sorts STT/Flash models first.
5. **Bilingual EN / SV + Prompt Modes + Usage Ledger:** Native support for `Auto (EN / SV)` (Swenglish-aware), `English`, and `Swedish` (`å`/`ä`/`ö`), 7 built-in prompt modes + custom modes, vocabulary hints, deterministic find/replace rules, persistent history (copy raw/final, re-run with another mode/backend), and per-model token tracking.

### Measured Latency Benchmark (Head-to-Head on Same 9.0s 16 kHz Mono WAV, `288,078` Bytes)
Test prompt: *"Can you check the Hyprland keybindings for Omarchy and compare the transcription latency between Superwhisper, Antigravity, and Codex?"* (active mode: `Code Prompt`):

| Backend / Model | Config | Run 1 | Run 2 | Average | Est. Release → Paste* | Notes |
|---|---|---:|---:|---:|---:|---|
| **OpenAI `gpt-transcribe`** | `stt=openai`, `post=none` | `1027 ms` | `882 ms` | **`955 ms`** | **~1.25 s** | Raw STT only; spelled `Omarchy` & `Hyprland` accurately |
| **OpenAI `gpt-4o-mini-transcribe`** | `stt=openai`, `post=none` | `816 ms` | `1168 ms` | **`992 ms`** | **~1.30 s** | Raw STT only; misheard `Omarchy` → `Omarkey` |
| **Antigravity (`agy`, `gemini-4-hydrogen-low`) — Warm** | `stt=agy`, `post=none` | `4262 ms` | `3795 ms` | **`4029 ms`** | **~4.3–4.6 s** | Combined STT + `Code Prompt` rewrite; ~21k–26k tokens/turn |
| **Antigravity (`agy`, `gemini-4-hydrogen-low`) — Cold** | `stt=agy`, `post=none` | `9038 ms` | — | **`9038 ms`** | **~9.3 s** | Cold `agy` CLI spawn + inference (worker warmup itself is ~`6529 ms`) |

*\*Button-release overhead outside `vox transcribe`: `200 ms` `kStopTailGraceMs` + ~20 ms recorder exit + `80 ms` clipboard settle + paste dispatch (~500 ms combined). Local `ffmpeg` compression (included inside `vox transcribe` timings above): `61 ms` for 32k MP3 (`36,513 B`), `112 ms` for 24k VoIP Opus OGG (`24,623 B`).*

---

## 2. Repository Layout & Multi-Role Binary Architecture

### File Inventory (`~/Work/vox`)

| File | Role |
|---|---|
| `CMakeLists.txt` | CMake 3.21+ / C++17 build: `vox_core` static lib (`Qt6::Core Gui OpenGL Network Qml Quick QuickControls2` + optional `LayerShellQt`), `vox` executable, `vox_tests` (`Qt6::Test`, `QT_QPA_PLATFORM=offscreen`), install rules |
| `src/main.cpp` | Entry point routing `vox glow ...`, CLI commands, single-instance GUI IPC forwarder (`"open\n"`), QML engine boot, and offscreen screenshot harness (`OMARCHY_LOOK_SCREENSHOT`) |
| `src/store.h`, `src/store.cpp` | Persistent JSON config, modes, vocabulary, replacements, history, token usage, paths, atomic `QSaveFile` writes (`0600` when API keys exist) |
| `src/pipeline.h`, `src/pipeline.cpp` | Recording lifecycle, silence & hold-timeout detection, `ffmpeg` compression, Stage 1/2 execution (`openai`, `gemini`, `agy`, `codex`, `superwhisper`, `custom`), hallucination filter, model list filtering/sorting, clipboard + paste delivery |
| `src/agyworker.h`, `src/agyworker.cpp` | Persistent warm `agy --input-format stream-json --output-format stream-json` daemon listening on Unix socket (`vox-agy.sock`) |
| `src/backend.h`, `src/backend.cpp` | QML `QObject` bridge (`backend` context property): settings getters/setters, live glow preview push, model probing (`m_probeNam`), history/mode/usage actions, GUI IPC server (`vox.sock`), silence-watch auto-stop |
| `src/cli.h`, `src/cli.cpp` | CLI argument parser & command dispatcher (`start`, `stop`, `toggle`, `cancel`, `status`, `set`, `transcribe`, `process`, `modes`, `history`, `usage`, `worker`, `open`) |
| `src/glow.h`, `src/glow.cpp` | `GlowController` (`glow` QML context property) + `runGlowOverlay()` fullscreen Wayland LayerShell transparent overlay & IPC server (`vox-glow.sock`) |
| `src/stormitem.h`, `src/stormitem.cpp` | `StormItem` (`QQuickFramebufferObject`) + custom OpenGL GLSL fragment shader for screen border lightning + top storm cloud + connect/orbit/dissolve animations |
| `src/GlowOverlay.qml` | QML scene hosting `stormHost` (`StormItem`), phase/connect/fade `Behavior` animations, `FrameAnimation` clock integration, and top HUD badge (icon, phase text, mode label, 5-bar waveform, error wrap) |
| `src/Main.qml` | 5-tab Qt Quick Controls 2 (`Material` style) desktop window (`History`, `Modes`, `Vocabulary`, `Settings`, `Usage`), shortcuts, dialogs, model probe controls, glow tuner + preview toggle |
| `src/theme.h`, `src/theme.cpp` | Live Omarchy theme watcher + Hyprland corner rounding listener |
| `src/translator.h`, `src/translator.cpp` | Dynamic JSON `QTranslator` watching Omarchy language file + CLDR plural rules + QML `retranslate()` |
| `src/i18n/{en,sv,da}.json` | Flat English/Swedish/Danish translation catalogs (must keep identical keys & placeholders) |
| `src/resources.qrc` | Embeds `Main.qml`, `GlowOverlay.qml`, `vox.svg`, and `i18n/*.json` |
| `share/vox.desktop`, `share/vox.svg` | XDG desktop launcher entry and vector app icon |
| `bin/build`, `bin/test`, `.github/workflows/test.yml` | Release build helper, offscreen `ctest` runner, Arch Linux container CI |
| `tests/vox_tests.cpp` | Comprehensive QtTest suite (`37` test functions passing in ~5s) |

### Single-Binary Multi-Role Execution Model

One binary (`vox`) serves **4 runtime roles** depending on arguments:

```mermaid
flowchart LR
    Hotkey["Global Hotkey / Terminal"] -->|"vox start / stop / toggle / ..."| CLI["CLI Process (cli.cpp)"]
    CLI -->|"If vox.sock listening"| GUI["GUI App (main.cpp + backend.cpp + Main.qml)"]
    CLI -->|"Headless pw-record + pipeline"| Pipe["Pipeline (pipeline.cpp)"]
    GUI --> Pipe
    Pipe -->|"Stage 1/2 (agy)"| Worker["Warm Worker Daemon (vox worker / agyworker.cpp)"]
    Worker <-->|"stream-json"| AgyCLI["agy CLI"]
    Pipe -->|"Stage 1/2 HTTPS"| APIs["OpenAI / Gemini REST APIs"]
    GUI & CLI -->|"JSON over vox-glow.sock"| Glow["Warm Overlay Process (vox glow / glow.cpp + stormitem.cpp)"]
    Pipe -->|"wl-copy + hyprctl o.universal_paste"| Desktop["Active App Clipboard / Paste"]
```

- Notice a critical concurrency design: when the GUI window is **open**, `vox toggle` / `start` / `stop` / `cancel` forwards to the GUI over `vox.sock` so the UI stays in sync. When the GUI is **closed**, the CLI runs completely headless, spawns `pw-record` detached, stores PID/WAV metadata in `vox-recording.json`, and cleans up cleanly on `vox stop`.

---

## 3. Data Schemas & Persistence (`Store`)

### Storage Paths & Environment Overrides
Defaults on Linux (configurable via env vars):
- `VOX_CONFIG_DIR`: `~/.config/vox` → `config.json`
- `VOX_DATA_DIR`: `~/.local/share/vox` → `history.json`, `usage.json`
- `VOX_RUNTIME_DIR`: `$XDG_RUNTIME_DIR` (fallback `/tmp/vox-<uid>`, mode `0700`) → `vox.sock`, `vox-agy.sock`, `vox-glow.sock`, `vox-recording.json`, `vox-recording.lock`, `vox-glow.sock.desired`, `vox-*.ogg`, `vox-oai-*.mp3`, `vox-<uuid>.wav`

All JSON writes use `QSaveFile` (atomic rename). Whenever `openaiApiKey` or `geminiApiKey` is non-empty, `config.json` is written with `ownerOnly = true` (`chmod 0600`).

### `config.json` Schema & Exact Defaults

| Key | Type | Default | Valid Range / Sanitization |
|---|---|---|---|
| `transcriptionBackend` | string | `"agy"` | `"agy"`, `"openai"`, `"gemini"`, `"superwhisper"`, `"custom"` |
| `postProcessBackend` | string | `"none"` | `"none"`, `"agy"`, `"gemini"`, `"codex"` |
| `agyModel` | string | `"gemini-4-hydrogen-low"` | non-empty string |
| `codexModel` | string | `""` | optional override string (`-m` omitted when empty) |
| `openaiApiKey` | string | `""` | trimmed string; env fallback `OPENAI_API_KEY` |
| `openaiModel` | string | `"gpt-4o-mini-transcribe"` | non-empty string |
| `openaiBaseUrl` | string | `"https://api.openai.com/v1/audio/transcriptions"` | trimmed URL |
| `geminiApiKey` | string | `""` | trimmed string; env fallback `GEMINI_API_KEY` |
| `geminiModel` | string | `"gemini-2.5-flash"` | non-empty string |
| `customSttCommand` | string | `""` | shell command template (`{audio}` replaced with quoted path, else appended) |
| `language` | string | `"auto"` | `"auto"`, `"en"`, `"sv"` |
| `activeModeId` | string | `"clean"` | fallback `"clean"` if empty |
| `autoPaste` | bool | `true` | — |
| `notifyOnEvents` | bool | `true` | (desktop notifications suppressed when `borderGlow == true` for recording/transcribing/done/error) |
| `borderGlow` | bool | `true` | — |
| `glowIntensity` | double | `0.75` | `qBound(0.10, v, 1.00)` |
| `glowInset` | double | `12.0` | `qBound(0.0, v, 40.0)` |
| `glowCornerRadius` | double | `42.0` | `qBound(0.0, v, 120.0)` |
| `glowBorderScale` | double | `0.60` | `qBound(0.30, v, 1.30)` |
| `glowOrbitSpeed` | double | `0.30` | `qBound(0.05, v, 1.50)` |
| `glowFadeMs` | int | `1000` | `qBound(200, v, 2500)` |
| `modes` | array | 7 built-in modes | merged so all built-ins exist unless user customized same `id` (`builtin: true` preserved) |
| `vocabularyTerms` | string[] | `["Omarchy", "Superwhisper", "Antigravity", "Hyprland", "Codex"]` | only populated with defaults when key is absent in JSON |
| `replacements` | object[] | `[{"from":"super whisper","to":"Superwhisper","caseSensitive":false},{"from":"anti-gravity","to":"Antigravity","caseSensitive":false}]` | only populated with defaults when key is absent in JSON |

#### The 7 Built-In Modes (`Store::defaultModes()`)
1. `clean` — **Clean Dictation**: `"Fix punctuation, capitalization, and filler words while preserving the speaker's exact meaning and spoken language (English or Swedish)."`
2. `code-prompt` — **Code Prompt**: `"Turn the spoken dictation into a concise, clear prompt for a coding agent. Preserve technical terms, symbols, filenames, and CLI commands accurately."`
3. `casual` — **Casual Message**: `"Rewrite into a natural, concise chat message while keeping the speaker's language and intent."`
4. `formal` — **Formal Email**: `"Rewrite into clear, polite, well-structured professional prose suitable for an email or document."`
5. `translate-en` — **Translate to English**: `"Transcribe the speech (whether Swedish or English) and output natural, polished English."`
6. `translate-sv` — **Translate to Swedish**: `"Transcribe the speech (whether English or Swedish) and output natural, polished Swedish with accurate å/ä/ö spelling."`
7. `verbatim` — **Raw Verbatim**: `"Transcribe faithfully word-for-word with minimal editing."`

### `history.json`, `usage.json`, `vox-recording.json`
- **`history.json`**: Array of up to `500` `HistoryEntry` objects (`id` 12-hex UUID prefix, ISO timestamp, `durationMs`, `modeId`, `modeName`, `language`, `transcriptionBackend`, `postProcessBackend`, `rawText`, `finalText`, `error`, `usages[]`), newest at index `0`. Concurrent headless writes lock via `<historyPath>.lock`.
- **`usage.json`**: Array of `ModelUsageStats` aggregated by key `(backend, model)` (plus legacy fallback key match if existing entry's `backend` was empty), sorted by `totalTokens` descending, tracking `requests`, `inputTokens`, `audioInputTokens`, `textInputTokens`, `outputTokens`, `totalTokens`, `audioSeconds`, `lastUsed` (locked via `<usagePath>.lock`).
- **`vox-recording.json`**: Headless state `{ "pid": qint64, "wavPath": string, "startedAtMs": qint64 }`. Verified alive by checking `kill(pid, 0) == 0` **AND** `/proc/<pid>/cmdline` contains `wavPath` (guards against PID reuse).

---

## 4. Audio Pipeline, Guards, Backends & Prompt Engineering

### Capture & Recording Guards
- **Audio format:** `16,000 Hz`, `1` channel (mono), `16-bit signed little-endian` PCM WAV (`32,000 bytes/sec`, `44`-byte RIFF header, `kMinWavBytes = 44`).
- **Linux recorder args:** `pw-record --latency 20ms --format s16 --rate 16000 --channels 1 <wavPath>` (stops via `SIGINT` after `kStopTailGraceMs = 200ms` so final syllables flush; polls up to `60 * 20ms = 1.2s`, then `SIGTERM` → `SIGKILL`).
- **Hardware Hold-Timeout Guard (MacBook Pro / SPI keyboard ~9s firmware key-release quirk):**
  - If `8500 <= elapsedMs <= 9450` **and** `wavTailRms(wavPath, 600) >= 100.0`, Vox enters **silence-watch mode** instead of stopping mid-sentence: polls `wavTailRms(wavPath, 300)` every `150ms`, and auto-stops once tail RMS `< 90.0` for `1200ms` continuously (or hard-caps at `120,000ms` / 2 min). User can still press hotkey manually to stop immediately.
- **Pre-Flight WAV Silence Gate (`Pipeline::wavPeakWindowRms(wavPath, 100)`):**
  - Runs at the start of `Pipeline::runAudioPipeline` before any API/CLI call.
  - Parses RIFF chunks (`fmt ` and `data`, handling unfinalized `data chunkSize == 0` gracefully).
  - Returns `-1.0` if file is not `RIFF....WAVE` 16-bit PCM (`audioFormat == 1 && bitsPerSample == 16`), so `.mp3`/`.ogg` inputs passed to `vox transcribe` bypass the PCM check safely.
  - Scans PCM in `100ms` chunks; computes peak window RMS. If `0.0 <= peakRms < 85.0`, fails immediately with `"No speech detected in recording."` — **zero API calls, zero clipboard writes, zero pastes**.

### `ffmpeg` Audio Compression
When WAV size `> 4096 bytes` (`kCompressMinWavBytes`) and `ffmpeg` is available (15s timeout, automatic fallback to raw WAV on error/timeout):
- **OpenAI path:** `ffmpeg -y -loglevel error -i <wav> -c:a libmp3lame -b:a 32k -ac 1 -ar 16000 <out.mp3>`
- **Antigravity (`agy`) & Gemini (`gemini`) path:** `ffmpeg -y -loglevel error -i <wav> -c:a libopus -b:a 24k -application voip <out.ogg>`

### Prompts & Formatting Helpers (`pipeline.cpp`)
- **`buildLanguageDirective`:**
  - `"en"`: `"The speech/input is in English. Output in English."`
  - `"sv"`: `"The speech/input is in Swedish. Output in Swedish with accurate Swedish orthography (including å, ä, ö)."`
  - `"auto"`: `"The speaker may speak English, Swedish, or switch between both (Swenglish). Preserve accurate Swedish characters (å, ä, ö) when speaking Swedish, and keep the output in the spoken language unless the mode explicitly asks to translate."`
- **`buildVocabularySection`:** Formats `"Recognize and spell these domain terms accurately: <terms joined by ', '>."` and `"Preferred spellings/replacements: <from> -> <to>..."`.
- **Stage 1 Prompt (`buildAgyAudioPrompt` / `buildGeminiAudioPrompt`):**
  - When two-stage (`postProcessBackend != "none"`), asks for **verbatim word-for-word** transcription (`verbatimOnly = true`).
  - When single-stage (`postProcessBackend == "none"`), embeds mode name + prompt so STT + rewrite happen in one pass!
  - Always appends `"If the audio contains only silence or no intelligible speech, output exactly: [no speech]"` and `"Output ONLY the final text. Do not include commentary, labels, markdown code fences, or surrounding quotation marks."`
  - Outputs equal to `""` or `[no speech]` (case-insensitive) fail cleanly with `"No speech detected in recording."`.
- **Output cleanup & delivery:** `cleanModelOutput` strips outer markdown ``` code fences and matching outer `"..."`; `finishWithText` applies `Store::applyReplacements` (word-boundary `\b` regex when term starts/ends with `\w`, else literal `QString::replace`), then clipboard copy + `80ms` settle timer + paste dispatch. Checks `m_jobGeneration` before clipboard/paste so `cancel()` during delivery aborts paste cleanly!

### Stage 1 & Stage 2 Backend Protocols

1. **OpenAI (`openai`) — Stage 1 only:**
   - **Transcribe:** `POST <openaiBaseUrl>` (default `https://api.openai.com/v1/audio/transcriptions`), `multipart/form-data`, `Authorization: Bearer <key>`, 60s timeout. Fields: `model`, `response_format="json"`, `language` (only `"en"` or `"sv"`), `prompt` (vocabulary terms + replacement targets, **omitted when `model` contains `"diarize"`** because `gpt-4o-transcribe-diarize` rejects `prompt`), `file` (`audio.mp3` `audio/mpeg` or `audio.wav` `audio/wav`).
   - **Prompt-Echo Hallucination Filter (`isLikelyPromptEcho`):** If `prompt` was attached (`hints.size() >= 2`), tokenizes output (lowercase `\p{L}\p{N}+`) and rejects as `"No speech detected in recording."` if tokens equal `hintTokens` OR all output tokens are in `hintTokenSet` and count `>= min(3, hintTokens.size())`. Prevents silent-clip hallucinations like `"Omarchy, Superwhisper, Antigravity, Hyprland, Codex."`.
   - **Usage:** Parses `usage.{input_tokens|prompt_tokens}`, `output_tokens|completion_tokens`, `total_tokens`, `input_token_details.{audio_tokens,text_tokens}`, `usage.seconds` / `response.duration`.
   - **Model Probe:** `GET <openAiModelsEndpointFromBase(baseUrl)>` (strips `/audio/transcriptions`, `/audio/translations`, `/transcriptions`, appends `/models`). Filters out `realtime`, `live`, `tts`, `audio-preview`, `gpt-audio*`; ranks `gpt-transcribe` (0) → `gpt-4o-transcribe` (1) → `gpt-4o-mini-transcribe` (2) → `whisper-1` (3) → `gpt-4o-transcribe-diarize` (4) → other `transcribe`/`whisper`/`stt`/`asr`. Falls back to returning all IDs if none match STT keywords (preserves custom proxy compatibility).

2. **Google Gemini (`gemini`) — Stage 1 (combined or verbatim) & Stage 2:**
   - **Generate:** `POST https://generativelanguage.googleapis.com/v1beta/models/<model>:generateContent` (`Tools.geminiBaseUrl` overridable for tests), header `x-goog-api-key: <key>`, 60s timeout.
   - Stage 1 JSON: `{ "contents": [{ "parts": [{ "text": prompt }, { "inlineData": { "mimeType": "audio/ogg"|"audio/wav", "data": "<base64>" } }] }] }`. Note: for `.ogg`/`.wav` inline audio payload, keeps `<20MB` standard REST limit comfortably (a 2-min 24k Opus clip is ~360 KB).
   - Stage 2 JSON: text part only (`buildPostProcessPrompt`).
   - Concatenates non-thought text parts (`!part["thought"].toBool()`). Parses `usageMetadata.{promptTokenCount, candidatesTokenCount + thoughtsTokenCount, totalTokenCount, promptTokensDetails[AUDIO|TEXT]}` (supporting both camelCase & snake_case).
   - **Model Probe:** `GET https://generativelanguage.googleapis.com/v1beta/models`, keeps `gemini*` supporting `generateContent`, excludes `embedding`/`imagen`/`veo`/`-tts`, sorts `flash` (1) → `flash-lite` (2) → `pro` (3) → others (10).

3. **Antigravity CLI (`agy`) & Persistent Warm Worker (`vox worker`):**
   - **Worker (`AgyWorker`, socket `<runtimeDir>/vox-agy.sock`):**
     - Runs `agy --input-format stream-json --output-format stream-json --approval-mode yolo [--model <m>]` (adds `--workspace <runtimeDir>` when supported).
     - Waits for `{"type":"system","subtype":"init"}` before transitioning `Starting` → `Ready` (`kWarmupTimeoutMs = 20s`).
     - Sends newline-delimited `{"type":"user","message":{"role":"user","content":[{"type":"text","text":...}]}}`.
     - Accumulates assistant/result messages and `total_tokens` / `input_tokens` / `output_tokens` deltas (`kRequestTimeoutMs = 95s`).
     - Recycles `agy` after `maxTurns = 8` completed turns or on model change; shuts down cleanly after `idleTimeoutMs = 300,000ms` (5 minutes). Supports `{"ping":true}` and `{"shutdown":true}` over socket.
     - Automatically falls back to direct `agy -p --output-format json --approval-mode yolo [--model <m>] <prompt>` if socket isn't ready OR if `audioPath` isn't inside `sockDir` (`audioAccessible`).
     - **Parallel Warmup:** Both `Backend::toggleRecording()` and `cli.cpp` `start` call `Pipeline::ensureWarmWorker()` as soon as recording begins so `agy` finishes warming up (~6.5s) while the user speaks!

4. **Codex CLI (`codex`) — Stage 2 only:**
   - Runs `codex exec --ephemeral --skip-git-repo-check --sandbox read-only --color never --json -o <tempOutFile> -C <tempDir> [-m <codexModel>] <prompt>`.
   - Parses output file or JSONL `item.type == "agent_message"`, sums `usage.{input_tokens, cached_input_tokens, output_tokens, total_tokens}` across turns (also parses `"tokens used\n<N>"` from stderr fallback).

5. **Superwhisper & Custom STT (`superwhisper`, `custom`) — Stage 1 only:**
   - `superwhisper transcribe <wav>` (parses JSON `text` field or raw text).
   - `custom`: executes via `/bin/sh -c` substituting `{audio}` (replace with POSIX shell) or appending quoted audio path.

---

## 5. GPU Storm Border Glow Overlay (`StormItem`, `GlowController`, `GlowOverlay.qml`)

### Overlay Window Architecture (`glow.cpp`)
- Dedicated process launched detached as `vox glow ...` (or addressed via `<runtimeDir>/vox-glow.sock`).
- **Warm Standby Lifecycle:**
  - When recording finishes and transitions to `done` (`1100ms` hold) or `error` (`4500ms` hold), unless `--preview` is active, `autoHideTimer` triggers `beginHide()` → sets `glow.phase = "hidden"` → `GlowOverlay.qml` fades `opacity` smoothly over `glowFadeMs` (`1000ms` default, `Easing.InOutSine`) → calls `glow.notifyFadeOutFinished()` → calls `view.hide()` + `view.releaseResources()` (releases FBO/GPU textures while keeping process & QML warm!) → starts `idleExitTimer` (`600,000ms` / **10 minutes**).
  - Fallback timer `hideFallbackTimer` (`qMax(400, glowFadeMs + 250)`) ensures hide never gets stuck even if Wayland stops delivering frame callbacks.
  - **Race guard (`vox-glow.sock.desired`):** When `vox start` spawns `vox glow` and the user releases/cancels <200ms later before `vox-glow.sock` is listening, `setGlowState` writes a timestamped `.desired` JSON file; `vox glow` reads it on startup so it stays hidden instead of flashing.
- **Wayland LayerShell properties:** `LayerOverlay`, anchored Top+Bottom+Left+Right, `ExclusiveZone = -1` (draws over panel & notch), `KeyboardInteractivityNone`, `ActivateOnShow = false`, `WindowTransparentForInput | WindowDoesNotAcceptFocus | FramelessWindowHint`, `OpenGL` alpha-8 surface format, `Qt::transparent`.

### Custom Parameters & Shader Mechanics (`stormitem.cpp` + `GlowOverlay.qml`)

| Setting / CLI Flag | Uniform | Default | Bounds | Description |
|---|---|---|---|---|
| `glowIntensity` (`--intensity`) | `u_lightningStrength` | `0.75` | `0.10..1.00` | Bolt/corona brightness (`clamp(..., 0.05, 1.2) * u_borderEnergy`) |
| `glowInset` (`--inset`) | `u_inset` | `12.0 px` | `0.0..40.0` | Distance from screen edges inward to the rounded aperture center |
| `glowCornerRadius` (`--corner`) | `u_cornerRadius` | `42.0 px` | `0.0..120.0` | Corner rounding radius (clamped `<= 25%` of shorter screen dimension) |
| `glowBorderScale` (`--border-scale`) | `u_borderScale` | `0.60` | `0.30..1.30` | Thickness multiplier (`bs`) for rim mask, bolt offsets, and outer feather |
| `glowOrbitSpeed` (`--orbit-speed`) | `u_orbitAngle` (integrated) | `0.30 rev/s` | `0.05..1.50` | Speed of the sweeping energy wave after listening stops |
| `glowFadeMs` (`--fade-ms`) | QML `Behavior on opacity` | `1000 ms` | `200..2500` | Even whole-screen dissolve duration when transitioning to `"hidden"` |

Key shader details in `stormitem.cpp`:
1. **Unified SDF geometry:**
   - Screen aperture: `dAperture = -sdRoundedBox(px - logicalSize * 0.5, max(logicalSize * 0.5 - vec2(inset), vec2(24.0)), cornerR)`.
   - **Widened top storm cloud sweep** (`dCloud`): 8 overlapping `sdEllipsePx` lobes fused with `smin(..., 20..34)`, smoothly blended with `dAperture` via `dBase = smin(dAperture, dCloud, 38.0)`. Spreads gently across `~245px` half-width at the top bar so it wraps cleanly below `y=48` without forming a narrow "tongue".
   - **Upper notch contour** (`dTopPath`): `dNotchBar = sdRoundedBox(vec2(cp.x, px.y - 14.0), vec2(150.0 * cw, 18.0), 14.0)`, `dTopPath = smin(dAperture, dNotchBar, 20.0)`, `topArchMask = smoothstep(2.0, 14.0, dTopPath - dBase)`. Renders matching lightning bolts & bloom **above** the Listening HUD badge (`y=48`) as well as around the lower cloud belly, while staying `0.0` everywhere else along the screen edges (no double-bright border).
   - **HUD readability protection:** Centered ellipse `hudSafe = smoothstep(22.0, 34.0, length(vec2(cp.x * 0.24, (cp.y - 71.0) * 1.05)))` dims bolts (`0.28x`) behind the text/bars while keeping upper and lower arcs bright.
   - **Fast interior early-out:** `if (dBase > max(120.0, 165.0 * bs) && u_previewBackdrop < 0.5) { fragColor = vec4(0.0); return; }` skips >85% of screen pixels at zero cost.
2. **Smooth Phase, Connect & Orbit State Machine (`GlowOverlay.qml`):**
   - **CRITICAL:** Never multiply `u_time` by an animating speed uniform (`u_time * mix(0.85, 1.65, u_phase)`) — that causes a huge phase-jump flicker on transitions. Instead, `FrameAnimation` integrates per-frame `storm.elapsedTime += dt * noiseRate` (`0.85` listening, `0.32` transcribing/done, `0.35` error) and `storm.orbitAngle = (orbitAngle + dt * glowOrbitSpeed * 2π) % 2π` when `connectMix > 0.001`.
   - Transitions: `phaseMix` (360ms), `cloudExpand` (320ms), `borderEnergy` (420ms; `1.0` active → `0.82` done → `0.22` error), `errorMix` (280ms), `connectMix` (520ms `InOutCubic`: `0` listening → `1` transcribing/done, reducing noise wobble from `1.0` to `0.36` and blending surging noise into continuous cosine orbit waves).
3. **Color Palette:** Purple/blue (`listening`) → vivid violet/cyan (`transcribing`) → crimson/rose (`error`).
4. **Premultiplied Alpha Integrity:** `outRgb = min(outRgb, vec3(outAlpha))` is mandatory so Wayland/DWM compositors never draw dark fringes.

---

## 6. Desktop UI (`Main.qml`), `Backend` API, Theme & i18n

- **5 Tabs (`1`–`5` keys):**
  1. **History:** Master-detail list + raw/final view, Copy (`C`), Re-run with any mode or backend (`agy`, `gemini`, `codex`), Delete, Clear All.
  2. **Modes:** Create/edit/delete custom prompt modes, reset built-ins, set active mode, Test Prompt drawer (`processTestText`).
  3. **Vocabulary:** Add/remove domain hint terms + case-sensitive/insensitive replacement rules.
  4. **Settings:** Language (`auto`/`en`/`sv`), Transcription backend + Post-Processing backend + model selectors (`agyModel`, `codexModel`, editable `ComboBox` + **Probe** button for OpenAI and Gemini, `customSttCommand`), API key password fields (auto-disables when `OPENAI_API_KEY` / `GEMINI_API_KEY` env var is active), **Auto-paste**, **Notifications**, **Border glow** + **Lightning intensity** slider + expandable **Customize glow** panel (6 sliders, **Preview glow** toggle switch, `Listening`/`Transcribing`/`Completed` preview phase buttons, **Reset defaults**). Note: changing any glow slider/preview pushes live updates over `vox-glow.sock` via `Backend::pushGlowPreviewLive`! Closing the Settings/window or starting recording automatically closes any active preview.
  5. **Usage:** Per-model & aggregate requests, input (audio + text), output, total tokens, audio duration, and Reset button.
- **Shortcuts:** `Space` / `Ctrl+R` (record), `Escape` (cancel), `1`–`5` (tabs), `Up`/`Down` (select history), `C` (copy), `?`/`F1` (shortcuts modal), `Q`/`Ctrl+Q` (quit).
- **Theme (`Theme`):** Watches `~/.local/state/omarchy/current` (`colors.toml`), derives light/dark from background luminance, tracks compositor corner rounding, falls back to `#0e0e10` + `#FFD60A`.
- **Translator (`Translator`):** Flat JSON maps (`src/i18n/{en,sv,da}.json`). **Strict test invariants enforced in `vox_tests.cpp`:** every `qsTr(...)` / `tr(...)` string must appear in `en.json`, all catalogs must have identical keys and matching `%1`/`%n` placeholders, and `Window` must be loaded/verified cleanly.

---

## 7. CLI & Local IPC Reference

### CLI Commands (`cli.cpp`)
- `vox [open]` — launch GUI or send `"open\n"` to `vox.sock`.
- `vox start [--json]` / `vox stop [--mode ID] [--language auto|en|sv] [--paste|--no-paste] [--json]` / `vox toggle [options]` / `vox cancel [--json]`
- `vox status [--json]` — returns `activeModeId`, `activeModeName`, `language`, `transcriptionBackend`, `postProcessBackend`, `openaiModel`, `openaiKeyConfigured`, `geminiModel`, `geminiKeyConfigured`, `borderGlow`, `glowIntensity`, `glowInset`, `glowCornerRadius`, `glowBorderScale`, `glowOrbitSpeed`, `glowFadeMs`, `guiRunning`, `warmWorkerRunning`, `recording`, `pid`, `historyCount`, `autoPaste`.
- `vox set <key> <value> [--json]` — keys: `stt`, `post`, `language`, `mode`, `openai-key`, `openai-model`, `openai-url`, `gemini-key`, `gemini-model`, `agy-model`, `codex-model`, `glow`, `glow-intensity`, `glow-inset`, `glow-corner`, `glow-thickness`, `glow-orbit`, `glow-fade`, `auto-paste`.
- `vox transcribe <audio-file> [--mode ID] [--language ...] [--paste|--no-paste] [--json]`
- `vox process <text|-> [--mode ID] [--backend agy|gemini|codex|none] [--language ...] [--paste|--no-paste] [--json]`
- `vox modes [--json]` / `vox history [--limit N] [--json]` / `vox usage [--reset] [--json]`
- `vox worker` — run persistent `AgyWorker` until idle timeout (`5 min`) or `shutdown`.
- `vox glow [--phase listening|transcribing|done|error|hide] [--mode NAME] [--message TEXT] [--intensity ...] [--inset ...] [--corner ...] [--border-scale ...] [--orbit-speed ...] [--fade-ms ...] [--preview] [--timeout MS] [--idle-timeout MS]`

### IPC Socket Protocols
- **`vox.sock`** (GUI): single-line text commands `"open"`, `"toggle"`, `"start"`, `"stop"`, `"cancel"`; replies `"ok\n"`.
- **`vox-agy.sock`** (Warm Worker): request JSON `{"ping":true}` | `{"shutdown":true}` | `{"model":"...","prompt":"..."}`; reply JSON `{"ok":bool, "text":string, "error":string, "usage":{model, inputTokens, outputTokens, totalTokens}}`.
- **`vox-glow.sock`** (Glow Overlay): newline-delimited JSON `{phase, mode, message, intensity, inset, cornerRadius, borderScale, orbitSpeed, fadeMs, preview, timeoutMs}` (or legacy `phase[\tmode]`).

---

## 8. Current Linux / Hyprland Binding Setup

For reference on why Linux hardware behavior felt a specific way (to replicate 1:1 on Windows):
- `~/.config/hypr/input.lua`: `kb_options = "omarchy:shift_caps_compose,compose:rwin"` — strips `<RWIN>` (Right Command, keycode `134`) out of XKB `Mod4` (`SUPER`) so **Left Command** stays `SUPER` (window management + `Super+Click`), **Right Option** (`<RALT>`) keeps Swedish AltGr (`@`, `$`, `{`, `}`), and **Right Command** stops firing `Super+Click` mouse drags.
- `~/.config/hypr/bindings.lua`:
  - `Right Command` (`code:134`, `ignore_mods = true`): press → `vox start`, release → `vox stop` (zero delay).
  - `CTRL+ALT+SPACE`: `vox toggle`.
  - `SUPER+ALT+V`: open/focus `vox`.

---

## 9. Complete Windows Recreation & Porting Blueprint

### Recommended Strategy: Cross-Platform Qt 6 C++ / QML + Native Win32 Backend Layer
Keep Vox as a **single C++17 / Qt 6 / QML codebase** with clean `#ifdef Q_OS_WIN` platform implementations inside `store.cpp`, `pipeline.cpp`, `glow.cpp`, `stormitem.cpp`, `theme.cpp`, `translator.cpp`, plus a new `src/winhotkeys.{h,cpp}` and `src/wintray.{h,cpp}`. Roughly **85% of the application** (`Store` JSON logic, `Main.qml`, `GlowOverlay.qml`, OpenAI/Gemini REST + probing + usage + hallucination guard, `AgyWorker` IPC, prompts, i18n, and unit tests) transfers almost verbatim.

> **Key architectural shift on Windows:** On Linux, Hyprland owns the global keyboard hook and launches `vox start`/`vox stop` CLI subcommands. On Windows, Explorer has no external hotkey config that intercepts `VK_RWIN` push-to-talk cleanly without opening the Start Menu. Make the persistent tray/GUI process (`vox --tray` or main `vox` process with **System Tray** icon) own the Win32 low-level keyboard hook and **in-process audio capture**, while still keeping `vox.sock` (Named Pipe `\\.\pipe\vox-<username>`) so CLI scripts (`vox start`, `vox transcribe`, `vox status`, etc.) work identically!

### Linux → Windows Subsystem Porting Matrix

| Subsystem | Linux (Omarchy/Hyprland) | Windows Target Architecture |
|---|---|---|
| **Audio Capture** | Detached `pw-record` + `SIGINT` + `/proc/<pid>/cmdline` | **In-process `Qt6::Multimedia` (`QAudioSource` / WASAPI)** or `miniaudio`/WASAPI writing `16 kHz / 1ch / s16le` directly to WAV (0ms spawn overhead!). Keep `kStopTailGraceMs` (`200ms` timer before closing stream) and `100ms` RMS silence gate (`wavPeakWindowRms`). CLI `vox start`/`stop` sends IPC to the tray daemon or spawns hidden `vox --headless-rec`. |
| **Global Hotkeys (`VK_RWIN` instant PTT)** | Hyprland `bind_hold("code:134")` + `compose:rwin` | **Win32 `SetWindowsHookExW(WH_KEYBOARD_LL, ...)`** inside the tray/GUI process (see exact rules below). Keep `RegisterHotKey` for `Ctrl+Alt+Space` toggle and `Win+Alt+V` show/focus. |
| **Clipboard & Paste** | `wl-copy` + `80ms` + `hyprctl dispatch o.universal_paste` | **Win32 `OpenClipboard` (with 5x 10ms retry on `ERROR_ACCESS_DENIED`) + `CF_UNICODETEXT` (`SetClipboardData`) + `80ms` `QTimer` + `SendInput` paste** (`Ctrl+Shift+V` for terminal window classes like `CASCADIA_HOSTING_WINDOW_CLASS` / Windows Terminal, `ConsoleWindowClass`, `mintty`, `Alacritty`, `WezTerm`, `Ghostty`; `Ctrl+V` elsewhere). |
| **Border Overlay & Shader** | `LayerShellQt` fullscreen + `StormItem` OpenGL FBO | **Qt 6 ShaderEffect + `qsb` (QRhi/D3D11) OR `QQuickView` with Win32 extended styles** (details below — D3D11/QRhi `ShaderEffect` strongly recommended over raw OpenGL WGL on Windows for rock-solid per-pixel alpha transparency!). |
| **IPC & Locks** | Unix domain sockets in `$XDG_RUNTIME_DIR` | **`QLocalServer` / `QLocalSocket` using short pipe names** (`vox-ipc`, `vox-agy`, `vox-glow` — note Qt automatically maps non-path names to `\\.\pipe\<name>` on Windows! **Do NOT pass `C:\...\vox.sock` filesystem paths to `QLocalServer` on Windows** because Named Pipes don't live in arbitrary folders). `QFile::remove(sockPath)` cleanup is only needed on Unix. |
| **Process Liveness** | `kill(pid, 0)` + `/proc/<pid>/cmdline` | `OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid)` + `GetExitCodeProcess(...) == STILL_ACTIVE` + `QueryFullProcessImageNameW` (not needed if tray daemon owns WASAPI in-process!). |
| **Theme & Corner Radius** | Omarchy `colors.toml` + `hyprctl` socket | **Windows Registry (`HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize\AppsUseLightTheme`) + DWM `AccentColor`** (`HKCU\Software\Microsoft\Windows\DWM\AccentColor`), listening to `WM_SETTINGCHANGE` / `WM_DWMCOLORIZATIONCOLORCHANGED`. Corner radius: `8px` on Windows 11 (`DWM` rounded corners) or `0px` on Windows 10. |
| **Language & Notifications** | `~/.config/omarchy/language` + `notify-send` | Fallback to `QLocale::system().bcp47Name()` (or explicit language selector in Vox Settings) + `QSystemTrayIcon::showMessage` (when `!borderGlow && notifyOnEvents`). |
| **Paths & Secret Storage** | `~/.config/vox`, `~/.local/share/vox`, `0600` | `QStandardPaths::AppConfigLocation` (`%APPDATA%\vox`), `AppLocalDataLocation` (`%LOCALAPPDATA%\vox`), temp dir for runtime WAV/OGG/MP3. Optional bonus: encrypt `openaiApiKey` / `geminiApiKey` using Windows **DPAPI** (`CryptProtectData` / `CryptUnprotectData` prefixed with `"dpapi:"`) since `QFile::setPermissions(0600)` alone isn't user-private ACLs on NTFS unless wrapped or protected via DPAPI! |
| **CLI Tools (`ffmpeg`, `agy`, `codex`)** | Linux PATH (`/usr/bin/ffmpeg`, etc.) | Bundle `ffmpeg.exe` next to `vox.exe` (or find in PATH); resolve `agy.cmd` / `agy.exe` and `codex.cmd` / `codex.exe` via `QStandardPaths::findExecutable` (`QProcess` needs `"cmd.exe /c ..."` or `.cmd`/`.exe` discovery on Windows, and use `CREATE_NO_WINDOW` via `QProcess::setCreateProcessArgumentsModifier` so background `ffmpeg.exe`/`agy`/`codex` never flash console windows!). |

---

### Deep-Dive Win32 Implementation Details (Must-Haves for the Windows Agent)

#### 1. `VK_RWIN` Push-to-Talk Keyboard Hook Without Triggering Start Menu or `Win+Click`
This is subtle on Windows and must be engineered carefully:
- Install a low-level hook `SetWindowsHookExW(WH_KEYBOARD_LL, hookProc, GetModuleHandleW(nullptr), 0)` on the GUI/tray thread (must pump a Win32 message loop; **keep callback under <5ms** — ONLY post a queued `QMetaObject::invokeMethod` / `PostMessage` and return `1`, never run I/O or QML inside the hook!).
- On `WM_KEYDOWN` / `WM_SYSKEYDOWN` for `vkCode == VK_RWIN` (`0x5C`):
  - Track `rwinDown` state to ignore Windows key auto-repeat `WM_KEYDOWN` events while holding!
  - If `!rwinDown`: mark `rwinDown = true`, trigger `startRecording()`, and **return `1` (swallow the event)**!
  - Swallowing `VK_RWIN` down AND `VK_RWIN` up guarantees:
    1. Windows **Start Menu never pops open** on release.
    2. Windows **never sees `LWin/RWin` modifier state**, so **holding Right Win + Left/Right mouse clicking or pressing `E`/`D`/`L` will NEVER act as `Win+Click` or `Win+E`!** (Matches Linux `compose:rwin` behavior 100%.)
    3. Make sure your hook distinguishes `VK_LWIN` (`0x5B` — pass through untouched for `Win+E`, `Win+V`, etc.) from `VK_RWIN` (`0x5C`).
    4. **Swedish / European `AltGr` (`VK_RMENU`, `0xA5`) warning:** If you also bind Right Alt on Windows, note Windows injects a fake **`VK_LCONTROL` (`LLKHF_EXTENDED == 0` with identical timestamp)** immediately before `VK_RMENU`! Never mistake `VK_RMENU` + synthetic `VK_LCONTROL` for `Ctrl+Alt`, or Swedish `@`, `$`, `{`, `}` will break.
- Fallback on Windows laptops whose keyboard lacks a physical Right Win key (many ThinkPads / PCs have `Left Win`, `AltGr`, `Menu/Apps` `VK_APPS = 0x5D` or Right `Ctrl` `VK_RCONTROL = 0xA3` instead of `VK_RWIN`): **make the push-to-talk key selectable in Settings** (`VK_RWIN`, `VK_APPS` Menu key, `VK_RCONTROL`, `VK_RMENU`, plus `F13`–`F24` or Copilot key `Win+Shift+F23`) defaulting to `VK_RWIN` (or `VK_APPS` if preferred by user).

#### 2. Reliable Windows Universal Paste (`SendInput`)
- Copy UTF-8 → UTF-16 `CF_UNICODETEXT` to Win32 clipboard (`OpenClipboard` retry loop up to 5× with 10ms `Sleep`). Also consider **preserving/restoring nothing** (just like `wl-copy` on Linux).
- Wait `80ms` (`QTimer::singleShot(80, ...)`).
- Inspect `GetForegroundWindow()` + `GetClassNameW()` / process exe name:
  - If focused window is a terminal (`CASCADIA_HOSTING_WINDOW_CLASS` [Windows Terminal], `ConsoleWindowClass`, `mintty`, `org.wezfurlong.wezterm`, `Alacritty`, `ghostty`), send **`Ctrl+Shift+V`** (`VK_LCONTROL` down, `VK_LSHIFT` down, `'V'` down/up, `VK_LSHIFT` up, `VK_LCONTROL` up).
  - Otherwise send **`Ctrl+V`**.
- **Modifier release safety:** Check `GetAsyncKeyState` for any stuck/held `VK_LSHIFT`, `VK_RSHIFT`, `VK_LCONTROL`, `VK_RCONTROL`, `VK_LMENU`, `VK_RMENU`, `VK_LWIN`, `VK_RWIN` and send `KEYEVENTF_KEYUP` for any stray held modifier before sending the paste chord (not needed for swallowed `VK_RWIN` unless user is holding Shift/Alt). Also send `Ctrl`/`Shift`/`V` via `KEYEVENTF_SCANCODE` or virtual key + extended flags cleanly so Electron/Chromium/WPF/WinUI/games all accept it.

#### 3. Transparent Click-Through GPU Storm Overlay on Windows (D3D11 + Qt `qsb`)
On Windows, raw OpenGL `QQuickFramebufferObject` + `QQuickWindow::setGraphicsApi(OpenGL)` on a frameless `Qt::transparent` top-level window frequently suffers from **Desktop Window Manager (DWM) black-background flicker, broken per-pixel alpha, or Intel/NVIDIA swapchain issues** — whereas **Qt 6's default Direct3D 11 (`QRhi`) backend + Qt Shader Tools (`qsb` / `qt_add_shaders`) + QML `ShaderEffect`** has rock-solid transparent compositing on Windows 10/11!

- **Porting the Shader (`storm.frag`):**
  - Wrap the exact fragment shader from `src/stormitem.cpp` into Qt 6 Vulkan-style GLSL 440 (`layout(location = 0) in vec2 qt_TexCoord0; layout(location = 0) out vec4 fragColor; layout(std140, binding = 0) uniform buf { mat4 qt_Matrix; float qt_Opacity; vec2 u_resolution; float u_dpr; float u_time; float u_phase; float u_intensity; float u_lightningStrength; float u_cloudExpand; float u_borderEnergy; float u_errorMix; float u_previewBackdrop; float u_inset; float u_cornerRadius; float u_borderScale; float u_orbitAngle; float u_connectMix; };`).
  - **Flip note:** Check UV Y-direction carefully! On D3D11/QRhi `ShaderEffect`, `qt_TexCoord0.y == 0.0` is already at the **TOP** edge (`px = vec2(qt_TexCoord0.x, qt_TexCoord0.y) * logicalSize`), whereas our OpenGL FBO in `stormitem.cpp` used `vec2(v_uv.x, 1.0 - v_uv.y)`. Verify visually that the top cloud sits at the **top** of the screen (`px.y ≈ 0`)!
  - Compile at build time with CMake `qt_add_shaders(vox "vox_shaders" PREFIX "/shaders" FILES src/shaders/storm.frag)` → generates `.qsb` with HLSL (SM5.0 for D3D11) + SPIR-V + GLSL automatically.
  - Keep **premultiplied alpha** (`outRgb = min(outRgb, vec3(outAlpha)); fragColor = vec4(outRgb, outAlpha) * qt_Opacity;`).
- **Frameless Click-Through Multi-Monitor Win32 Overlay Window:**
  - Set Qt flags: `Qt::FramelessWindowHint | Qt::WindowStaysOnTopHint | Qt::Tool | Qt::WindowTransparentForInput | Qt::WindowDoesNotAcceptFocus`, `view.setColor(Qt::transparent)`.
  - In `show` / `WinEvent`, apply native Win32 extended style on `(HWND)view.winId()`:
    `GWL_EXSTYLE |= WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE`.
  - **Multi-monitor follow:** Before calling `view.show()` on `listening`, find the screen containing `QCursor::pos()` (or the foreground window center) via `QGuiApplication::screenAt(...)`, resize/move `view` to `screen->geometry()` (in device-independent pixels, watch fractional DPI scaling like 150%/160%!), and **subtract 1px from bottom OR avoid exact exclusive-fullscreen `WS_EX_TOPMOST` D3D swapchain hijacking** if DirectX games are running (actually Qt RHI borderless transparent window sizes cleanly when `height = screenGeometry.height()`, test on 160% DPI!).
  - **HUD Top Margin:** Notice Linux had `anchors.topMargin: 48` because MacBook Pro running Omarchy has a 35px top bar/notch. On Windows (with no Mac notch and taskbar typically at the bottom), `anchors.topMargin: 28` (or configurable / notch-less `24..32px` while keeping `dCloud` centered near `y = 24..64`) sits nicely right under the top border, or keep `48` if you want identical proportions and Windows taskbar at bottom.

#### 4. Preventing Console Window Flashes on Subprocesses
Every `QProcess` on Windows launching `ffmpeg.exe`, `agy.cmd`, or `codex.cmd` must use:
```cpp
#ifdef Q_OS_WIN
proc->setCreateProcessArgumentsModifier([](QProcess::CreateProcessArguments *args) {
    args->flags |= 0x08000000; // CREATE_NO_WINDOW
});
#endif
```
And resolve `.cmd` shims (`agy`, `codex`): either `QStandardPaths::findExecutable` + if suffix is `.cmd`/`.bat`, invoke via `cmd.exe /c <shim> ...` (note argument quoting nuances with `cmd.exe` — passing long prompts via stdin `--input-format stream-json` avoids Windows' 32 KB command-line length limit too!).

#### 5. Windows Build Toolchain & CI Checklist
- **Prerequisites:** Visual Studio 2022 (`MSVC v143` C++17), **Qt 6.8+ MSVC 64-bit** (including `Qt Quick`, `Qt Multimedia` for `QAudioSource`, `Qt Shader Tools` for `qsb`, `Qt SVG` for `vox.svg`), CMake 3.21+, `ffmpeg.exe` (`libmp3lame` + `libopus` builds, e.g. Gyan/BtbN essentials build).
- **Build & deploy:**
  ```powershell
  cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
  cmake --build build --parallel
  ctest --test-dir build --output-on-failure
  windeployqt --qmldir src build\vox.exe
  ```
- **Suggested Milestone Order for the Windows Agent:**
  1. **Core & Storage (`M1`):** Port `Store` paths (`%APPDATA%\vox`, `%LOCALAPPDATA%\vox`, Named Pipe names, DPAPI secret wrapping) + pass `Store`, `Translator`, `Backend`, `OpenAI`/`Gemini`/`PromptEcho`/`SilentWav` unit tests natively on `windows-latest`.
  2. **Theme & Tray + Hotkey Daemon (`M2`):** Add `Theme` Windows Registry + DWM accent watcher, `QSystemTrayIcon`, `WH_KEYBOARD_LL` push-to-talk hook (`VK_RWIN` swallowed + customizable fallback key), and `SendInput` paste.
  3. **In-Process WASAPI Recording (`M3`):** Implement `QAudioSource` 16 kHz mono s16le WAV writer in `Pipeline`, honoring `kStopTailGraceMs` (`200ms`), `wavPeakWindowRms` silence gate, and `ffmpeg.exe` (`CREATE_NO_WINDOW`) MP3/Opus compression.
  4. **D3D11 Transparent Border Overlay (`M4`):** Port `stormitem.cpp` fragment shader to `storm.frag` (`qsb`) + QML `ShaderEffect` inside click-through `WS_EX_LAYERED | WS_EX_TRANSPARENT` multi-monitor `QQuickView`; verify 60fps smooth `FrameAnimation`, connect → orbit → dissolve fade-out, live Settings sliders + Preview toggle, and idle resource release.
  5. **Warm Worker & Packaging (`M5`):** Verify `agy.cmd` / `codex.cmd` subprocess execution (`CREATE_NO_WINDOW`, stream-json stdin), NSIS/MSIX/portable zip via `windeployqt` bundling `ffmpeg.exe`, plus optional Startup registry toggle.

---

## 10. Hard-Won Bugs & Guardrails (Do Not Reintroduce!)

1. **Flicker on phase transitions:** Never multiply accumulated shader time `u_time * speed(phase)`. Integrate `elapsedTime += dt * noiseRate` frame-by-frame in `FrameAnimation`.
2. **Double-bright border with upper notch lightning:** `dTopPath` must subtract/mask outside the central top notch zone (`topArchMask = smoothstep(2.0, 14.0, dTopPath - dBase)`), otherwise `energy + topEnergy` doubles brightness around the entire monitor perimeter.
3. **Narrow "tongue" cloud shape:** Keep wide shoulder lobes (`sdEllipsePx(..., vec2(158..178, ...))`) and generous `smin` blend radii (`30..38`) with `hudSafe` text attenuation so the HUD badge never gets covered in unreadable white lightning cores.
4. **Silent recording pasting vocabulary hints:** Always run the `100ms`-window `wavPeakWindowRms < 85.0` pre-flight check **AND** `isLikelyPromptEcho()` on OpenAI transcripts before touching clipboard or paste.
5. **Incompatible OpenAI models in `/v1/models`:** Exclude `realtime`, `live`, `tts`, `audio-preview`, `gpt-audio*` from STT dropdown probing; never send `prompt` form field to `*diarize*` models.
6. **Hardware key-hold release (`~9s` cutoff):** Preserve the `8500–9450ms` + `wavTailRms >= 100.0` silence-watch continuation so laptops or hooks with max hold timers don't clip long dictations.
7. **Wayland / DWM premultiplied alpha halos:** Clamp `outRgb = min(outRgb, vec3(outAlpha))` at the end of the shader.
8. **i18n JSON catalog invariant:** Keep `src/i18n/{en,sv,da}.json` 100% synchronized in keys and `%1`/`%n` placeholders; every `qsTr`/`tr` string in source must exist in `en.json`.
9. **Test suite invariants (`tests/vox_tests.cpp`):** Mock WAVs must use split literals (`"\x10\x00" "data"`) so C++ hex escapes don't eat `'d'`/`'a'`; tests asserting `< 85.0` RMS must also assert `>= 0.0` (never accept `-1.0` non-PCM sentinel); keep GCC/MSVC lambda shared state in a single `struct` (`std::make_shared`) to stay warning-free.
