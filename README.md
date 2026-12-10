# Vox

Omarchy voice dictation app and headless hotkey CLI powered by **Antigravity CLI (`agy`)** and **Codex CLI (`codex`)**, with built-in support for English and Swedish.

## Features

- **Zero local models required**: uses `agy` or direct **Google Gemini API** (`gemini`) / **OpenAI API** (`openai`) for fast audio transcription and combined formatting (or pairs OpenAI / `superwhisper` / custom STT with Gemini, `agy`, or `codex` for Stage 2 cleanup), with live API model probing in Settings.
- **Customizable storm border glow**: tune intensity, edge inset, corner rounding, border thickness, orbit speed, and dissolve fade-out with a live toggleable preview in Settings.
- **English & Swedish**: supports `Auto (EN / SV)` (including Swenglish), `English`, and `Swedish` with accurate `å`/`ä`/`ö` orthography.
- **Custom prompt modes**: Clean Dictation, Code Prompt, Casual Message, Formal Email, Translate to English, Translate to Swedish, Raw Verbatim, plus custom user modes.
- **Vocabulary & replacements**: passes recognized terms as prompt hints and applies deterministic word replacements.
- **History, usage & re-run**: browse past dictations, inspect raw vs. processed text, track per-model token usage, copy, or re-run with another mode or backend (`agy` / `codex`).
- **Headless global hotkey**: `vox start` / `vox stop` / `vox toggle` records via PipeWire (`pw-record`), copies to the Wayland clipboard (`wl-copy`), and auto-pastes into the focused window (`hyprctl dispatch o.universal_paste`).

## CLI Usage

```bash
vox                     # Open (or raise) the desktop window
vox start | stop        # Push-to-talk headless or GUI recording
vox toggle              # Start/stop dictation (headless or via open window)
vox cancel              # Cancel active recording or job
vox status --json       # Show current recording state and backend config
vox set <key> <value>   # Update config (stt, post, language, mode, glow, ...)
vox transcribe clip.wav --mode clean --language sv
vox process "hej pa dig" --mode clean --backend agy --language sv
vox modes               # List configured prompt modes
vox history --limit 10  # Print recent history entries
vox usage               # Show per-model token usage
vox worker              # Run persistent warm agy worker
vox glow                # Show border glow overlay
```

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `Right Cmd` (hold) | Instant global push-to-talk dictation |
| `Right Option` (hold) | AltGr-safe global push-to-talk dictation (via Omarchy dictation) |
| `Alt+Space` / `Ctrl+Alt+Space` | Global Hyprland dictation toggle |
| `Super+Alt+V` | Open or focus Vox window |
| `Space` / `Ctrl+R` | Start or stop dictation in window |
| `Escape` | Cancel active recording or job |
| `1` - `5` | Switch between History, Modes, Vocabulary, Settings, Usage |
| `Up` / `Down` | Select history entry |
| `C` | Copy selected history entry |
| `?` / `F1` | Show or hide keyboard shortcuts |
| `Q` / `Ctrl+Q` | Quit |

## Build & Test

```bash
./bin/build
./bin/test -V
cmake --install build --prefix ~/.local
```

## Windows Support

Vox runs natively on Windows 10/11 (Qt 6.8+ MSVC + D3D11) without MSYS/WSL at runtime:

- **Global shortcuts & tray**: primary + optional secondary hold-to-talk keys/mouse buttons (`rwin`, `apps`, `rctrl`, `ralt`, `capslock`, `mouse4`, `mouse5`, `mouse3`, `f13`–`f24`, or `none`) via **Settings → Push-to-talk key / Second push-to-talk key** (or `vox set ptt-key <key>` / `vox set ptt-key-2 <key>`), customizable **toggle** (`ctrl+alt+space` via `vox set toggle-hotkey <combo>`) and **open** (`win+alt+v` via `vox set open-hotkey <combo>`) global hotkeys with conflict warnings, and a system tray menu with optional sign-in autostart (`vox set launch-at-startup true`, available on Linux/XDG as well when built with Qt Widgets).
- **Native integration**: in-process WASAPI `QAudioSource` capture, DPAPI-encrypted stored API keys, pre-warmed D3D11 QRhi storm overlay (`SUBSYSTEM:WINDOWS` binary with parent-console attach for CLI commands), embedded multi-resolution `share\vox.ico`, and `SendInput` auto-paste.

```powershell
powershell -ExecutionPolicy Bypass -File bin\build.ps1
powershell -ExecutionPolicy Bypass -File bin\test.ps1
powershell -ExecutionPolicy Bypass -File bin\package.ps1 -Zip
# Optional per-user Windows install (creates Start Menu shortcut & ARP entry):
powershell -ExecutionPolicy Bypass -File bin\install.ps1
# Run packaged desktop app:
dist\vox\vox.exe
```

GitHub Actions (`.github/workflows/ci.yml`) runs builds and unit tests continuously on both `ubuntu-latest` and `windows-latest`.
